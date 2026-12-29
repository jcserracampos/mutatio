defmodule Mutatio.Discovery do
  @moduledoc false

  alias Mutatio.AST

  @builtin ~w(moduledoc doc shortdoc typedoc spec type typep opaque callback macrocallback
              optional_callbacks behaviour impl compile external_resource on_load on_definition
              before_compile after_compile after_verify derive dialyzer enforce_keys
              deprecated since file vsn nifs protocol tag moduletag)a

  @last_line 10_000_000

  @doc "Describes every module defined in an encoded AST."
  @spec modules(Macro.t()) :: [map()]
  def modules(ast) do
    ast
    |> statements([])
    |> Enum.flat_map(&modules_in(&1, nil))
  end

  defp statements({:__block__, _meta, list}, path) do
    list
    |> Enum.with_index()
    |> Enum.zip(tl(list_tail(list)))
    |> Enum.map(fn {{node, index}, next} -> entry(node, path ++ [index], next) end)
  end

  defp statements(node, path), do: [entry(node, path, nil)]

  defp list_tail(list), do: list ++ [nil]

  defp entry(node, path, next) do
    %{node: node, path: path, line: AST.line(node) || 1, next: next_line(next)}
  end

  defp next_line(nil), do: @last_line
  defp next_line(next), do: (AST.line(next) || @last_line + 1) - 1

  defp modules_in(%{node: {:defmodule, _meta, [name, body]}, path: path}, parent) do
    {module_name(name, parent), AST.option(body_options(body), :do), path ++ [1]}
    |> describe()
  end

  defp modules_in(_statement, _parent), do: []

  defp body_options(options) when is_list(options), do: options
  defp body_options(_other), do: []

  defp module_name({:__aliases__, _meta, parts}, nil), do: concat(parts)
  defp module_name({:__aliases__, _meta, parts}, parent), do: concat([parent | parts])
  defp module_name({:__lit__, _meta, [name]}, _parent) when is_atom(name), do: name
  defp module_name(_name, _parent), do: nil

  defp concat(parts), do: parts |> Enum.all?(&is_atom/1) |> concat_parts(parts)

  defp concat_parts(true, parts), do: Module.concat(parts)
  defp concat_parts(false, _parts), do: nil

  defp describe({nil, _body, _path}), do: []
  defp describe({_module, nil, _path}), do: []

  defp describe({module, {body, index}, path}) do
    body
    |> statements(path ++ [index, 1])
    |> module_description(module)
  end

  defp module_description(entries, module) do
    [collect(entries, module) | Enum.flat_map(entries, &modules_in(&1, module))]
  end

  defp collect(entries, module) do
    %{
      module: module,
      clauses: entries |> Enum.flat_map(&clause/1) |> index_clauses(),
      attributes: Enum.flat_map(entries, &attribute/1),
      other: Enum.flat_map(entries, &opaque_references/1)
    }
  end

  defp index_clauses(clauses) do
    clauses
    |> Enum.group_by(& &1.function)
    |> Enum.flat_map(fn {_function, group} ->
      Enum.with_index(group, fn clause, index -> Map.put(clause, :index, index) end)
    end)
    |> Enum.sort_by(& &1.path)
  end

  defp clause(%{node: {kind, _meta, [head | rest]}, path: path} = entry)
       when kind in [:def, :defp] and length(rest) in [1, 2] do
    {AST.signature(head), rest |> List.last() |> body_options() |> AST.option(:do)}
    |> clause_entry(entry, head, [length(rest)])
    |> put_base(path)
  end

  defp clause(_entry), do: []

  defp put_base([], _path), do: []
  defp put_base([clause], path), do: [Map.update!(clause, :body_path, &(path ++ &1))]

  defp clause_entry({nil, _body}, _entry, _head, _base), do: []
  defp clause_entry({_function, nil}, _entry, _head, _base), do: []

  defp clause_entry({function, {body, index}}, entry, head, base) do
    [
      %{
        function: function,
        node: entry.node,
        path: entry.path,
        head: head,
        body: body,
        body_path: base ++ [index, 1],
        line: entry.line,
        span: {entry.line, max(entry.line, entry.next)},
        references: references(entry.node)
      }
    ]
  end

  defp attribute(%{node: {:@, _meta, [{name, _m, [value]}]}, path: path, line: line})
       when is_atom(name) and name not in @builtin do
    [%{name: name, value: value, path: path ++ [0, 0], line: line, references: references(value)}]
  end

  defp attribute(_entry), do: []

  defp opaque_references(%{node: {kind, _meta, _args}})
       when kind in [:def, :defp, :defmodule, :@], do: []

  defp opaque_references(%{node: node}), do: references(node)

  @doc "Runtime spans of the clauses that read an attribute."
  @spec attribute_spans(map(), atom()) :: [{pos_integer(), pos_integer()}]
  def attribute_spans(%{attributes: attributes, clauses: clauses, other: other}, name) do
    [name]
    |> close(attributes)
    |> reading_spans(clauses, other)
  end

  defp close(names, attributes) do
    attributes
    |> Enum.filter(fn attribute -> Enum.any?(attribute.references, &(&1 in names)) end)
    |> Enum.map(& &1.name)
    |> Enum.concat(names)
    |> Enum.uniq()
    |> Enum.sort()
    |> settle(Enum.sort(names), attributes)
  end

  defp settle(names, names, _attributes), do: names
  defp settle(grown, _names, attributes), do: close(grown, attributes)

  defp reading_spans(names, clauses, other) do
    other
    |> Enum.any?(&(&1 in names))
    |> scoped_spans(names, clauses)
  end

  defp scoped_spans(true, _names, clauses), do: Enum.map(clauses, & &1.span)

  defp scoped_spans(false, names, clauses) do
    for clause <- clauses, Enum.any?(clause.references, &(&1 in names)), do: clause.span
  end

  defp references(node) do
    node
    |> Macro.prewalk([], &reference/2)
    |> elem(1)
    |> Enum.uniq()
  end

  defp reference({:@, _meta, [{name, _m, context}]} = node, acc)
       when is_atom(name) and is_atom(context) do
    {node, [name | acc]}
  end

  defp reference(node, acc), do: {node, acc}
end
