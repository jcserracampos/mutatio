defmodule Mutatio.Generator do
  @moduledoc false
  # Finds the mutants of an Elixir source file.

  alias Mutatio.{AST, Discovery, Mutant, MutantId, Mutation, Mutator, Sampler, Walker}
  alias Mutatio.Mutators

  @snippet_limit 400

  @type source :: %{file: String.t(), ast: Macro.t(), modules: [module()]}

  @doc """
  Returns the parsed source and its mutants.

  Options: \`:mutators\`, \`:seed\`, \`:literal_tables\`.
  """
  @spec generate(String.t(), String.t(), keyword()) ::
          {:ok, source(), [Mutant.t()]} | {:error, {:parse_error, String.t(), term()}}
  def generate(source, file, opts \\ []) do
    source
    |> AST.parse(file)
    |> generated(file, settings(file, opts))
  end

  defp settings(file, opts) do
    %{
      file: file,
      seed: Keyword.get(opts, :seed, 0),
      tables: Keyword.get(opts, :literal_tables, :sample),
      mutators: opts |> Keyword.get(:mutators, Mutators.core()) |> by_position(),
      log_calls: Keyword.get(opts, :ignore_log_calls, [Logger])
    }
  end

  defp by_position(mutators) do
    Enum.group_by(
      for(
        mutator <- mutators,
        position <- Mutator.positions(mutator),
        do: {position, {mutator.id(), mutator}}
      ),
      &elem(&1, 0),
      &elem(&1, 1)
    )
  end

  defp generated({:error, reason}, file, _settings), do: {:error, {:parse_error, file, reason}}

  defp generated({:ok, ast}, file, settings),
    do: build(ast, file, Discovery.modules(ast), settings)

  defp build(ast, file, descriptions, settings) do
    {:ok, %{file: file, ast: ast, modules: Enum.map(descriptions, & &1.module)},
     descriptions |> Enum.flat_map(&module_mutants(&1, settings)) |> Enum.uniq_by(& &1.id)}
  end

  defp module_mutants(%{clauses: clauses, attributes: attributes} = description, settings) do
    Enum.flat_map(attributes, &attribute_mutants(&1, description, settings)) ++
      function_mutants(
        Enum.group_by(clauses, & &1.function),
        clauses,
        description.module,
        settings
      )
  end

  defp attribute_mutants(attribute, description, settings) do
    description
    |> Discovery.attribute_spans(attribute.name)
    |> attribute_unit(attribute, description.module, settings)
  end

  defp attribute_unit([], _attribute, _module, _settings), do: []

  defp attribute_unit(spans, attribute, module, settings) do
    attribute.value
    |> Walker.sites(attribute.path, :table, {attribute.line, attribute.line}, settings.log_calls)
    |> Sampler.sample(settings.tables, settings.seed)
    |> Enum.map(&Map.put(&1, :spans, spans))
    |> mutants(
      unit(module, {:attribute, attribute.name}, 0, attribute.path, attribute.value, spans),
      settings
    )
  end

  defp unit(module, function, index, base, node, spans) do
    %{
      module: module,
      function: function,
      clause_index: index,
      base: base,
      hash: MutantId.hash(node),
      spans: spans
    }
  end

  defp function_mutants(groups, clauses, module, settings) do
    Enum.flat_map(clauses, &clause_mutants(&1, Map.fetch!(groups, &1.function), module, settings))
  end

  defp clause_mutants(clause, group, module, settings) do
    clause_unit(
      clause,
      group,
      unit(module, clause.function, clause.index, clause.path, clause.node, [clause.span]),
      settings
    )
  end

  defp clause_unit(clause, group, unit, settings) do
    clause
    |> clause_sites(settings)
    |> Enum.map(&reachable(&1, reach(clause, group), clause.span))
    |> mutants(unit, settings)
    |> Enum.concat(deletion_mutants(clause, group, unit, settings))
    |> Enum.uniq_by(&edit_key/1)
  end

  defp edit_key(%Mutant{edits: edits}),
    do: Enum.map(edits, fn {path, ast} -> {path, AST.normalize(ast)} end)

  # Tests rejected by a guard end up in a later clause of the same function, so
  # they also count for the guard of a clause that was entered.
  defp reach(clause, group),
    do: for(%{index: index, span: span} <- group, index >= clause.index, do: span)

  defp reachable(%{reach: true} = site, reach, _outer), do: Map.put(site, :reach_spans, reach)

  defp reachable(%{position: :head} = site, reach, _outer) do
    Map.put(site, :reach_spans, reach)
  end

  defp reachable(%{position: :guard} = site, _reach, outer),
    do: Map.put(site, :reach_spans, [outer])

  defp reachable(%{node: {:->, _meta, _args}} = site, _reach, outer),
    do: Map.put(site, :reach_spans, [outer])

  defp reachable(site, _reach, _outer), do: site

  defp clause_sites(clause, %{mutators: mutators} = settings) do
    head_sites(clause, settings) ++
      Walker.sites(clause.body, clause.body_path, :expr, clause.span, settings.log_calls) ++
      body_sites(clause, Map.has_key?(mutators, :body))
  end

  defp body_sites(_clause, false), do: []

  defp body_sites(clause, true) do
    [
      %{
        node: clause.body,
        path: clause.body_path,
        position: :body,
        line: clause.line,
        span: clause.span
      }
    ]
  end

  defp head_sites(%{head: {:when, _meta, [_head, guard]} = head} = clause, settings) do
    [
      %{
        node: head,
        path: clause.path ++ [0],
        position: :head,
        line: clause.line,
        span: clause.span
      }
    ] ++
      (guard
       |> Walker.sites(clause.path ++ [0, 1], :guard, clause.span, settings.log_calls)
       |> Enum.map(&Map.put(&1, :reach, true)))
  end

  defp head_sites(_clause, _settings), do: []

  defp mutants(sites, unit, settings) do
    Enum.flat_map(sites, fn site ->
      site.node
      |> AST.plain()
      |> site_mutants(site, Map.get(settings.mutators, site.position, []), unit, settings)
    end)
  end

  defp site_mutants(plain, site, mutators, unit, settings) do
    for {id, mutator} <- mutators,
        %Mutation{} = mutation <- mutator.mutate(plain, context(site.position, unit, settings)),
        not AST.same?(plain, mutation.ast),
        not deletes_log_call?(id, mutation, plain, settings.log_calls) do
      mutant(unit, site, plain, {id, mutation}, [{site.path, mutation.ast}], settings)
    end
  end

  # Deleting a log statement only removes logging, so it follows the log call setting.
  defp deletes_log_call?(
         "statement_deletion",
         %Mutation{variant: "statement_" <> index},
         {:__block__, _meta, statements},
         log_calls
       ) do
    statements
    |> Enum.at(String.to_integer(index))
    |> Walker.log_call?(log_calls)
  end

  defp deletes_log_call?(_id, _mutation, _plain, _log_calls), do: false

  defp context(position, unit, settings) do
    unit
    |> Map.take([:module, :function, :clause_index])
    |> Map.merge(%{position: position, file: settings.file})
  end

  defp deletion_mutants(clause, [_first, _second | _rest] = group, unit, settings) do
    for {id, mutator} <- Map.get(settings.mutators, :clauses, []),
        %Mutation{ast: remaining} = mutation <-
          mutator.mutate(Enum.map(group, &AST.plain(&1.node)), context(:clauses, unit, settings)),
        is_list(remaining) and length(remaining) <= length(group) do
      unit
      |> mutant(clause, AST.plain(clause.node), {id, mutation}, refit(group, remaining), settings)
      |> struct!(mutated: "")
    end
  end

  defp deletion_mutants(_clause, _group, _unit, _settings), do: []

  defp refit(group, remaining) do
    group
    |> Enum.with_index()
    |> Enum.map(fn {clause, index} ->
      {clause.path, Enum.at(remaining, index, {:__block__, [], []})}
    end)
  end

  defp mutant(unit, site, plain, {id, %Mutation{} = mutation}, edits, settings) do
    %{
      mutator_id: id <> ":" <> mutation.variant,
      module: unit.module,
      function: unit.function,
      clause_index: unit.clause_index,
      file: settings.file,
      line: site.line,
      description: mutation.description,
      original: snippet(plain),
      mutated: snippet(mutation.ast),
      path: Enum.drop(site.path, length(unit.base)),
      spans: Map.get_lazy(site, :spans, fn -> [site.span] end),
      fallback_spans: unit.spans,
      reach_spans: Map.get(site, :reach_spans, []),
      edits: edits
    }
    |> Mutant.new()
    |> MutantId.assign(unit.hash)
  end

  defp snippet(ast), do: ast |> AST.render() |> String.slice(0, @snippet_limit)
end
