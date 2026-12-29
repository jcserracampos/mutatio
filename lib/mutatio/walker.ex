defmodule Mutatio.Walker do
  @moduledoc false

  alias Mutatio.AST

  @ignored ~w(quote unquote unquote_splicing alias import require use @ ^ :: <<>> super
              def defp defmacro defmodule __aliases__ binding var! is_nil apply match?)a
  @opaque_guards ~w(is_binary is_integer is_atom is_list is_map is_float is_number is_boolean
                    is_pid is_function is_tuple is_bitstring is_reference is_port is_map_key
                    map_size tuple_size byte_size bit_size length hd tl)a
  @access_macros ~w(get_in put_in update_in get_and_update_in pop_in)a
  @structural [:if, :unless, :case, :cond, :with, :for, :try, :receive]

  @type span :: {pos_integer(), pos_integer()}
  @type site :: %{
          node: Macro.t(),
          path: AST.path(),
          position: atom(),
          line: pos_integer(),
          span: span()
        }

  @doc "Lists mutation sites inside an encoded expression."
  @spec sites(Macro.t(), AST.path(), atom(), span(), [atom() | {atom(), atom()}]) :: [site()]
  def sites(node, path, position, {first, _last} = span, log_calls \\ []) do
    walk(node, %{path: path, position: position, line: first, span: span, log_calls: log_calls})
  end

  @doc "Whether a statement is a call to one of the ignored log modules or functions."
  @spec log_call?(Macro.t(), [atom() | {atom(), atom()}]) :: boolean()
  def log_call?({:|>, _meta, [_input, stage]}, log_calls), do: log_call?(stage, log_calls)

  def log_call?({{:., _dot, [receiver, name]}, _meta, args}, log_calls) when is_list(args) do
    receiver
    |> module_name()
    |> ignored_call?(name, log_calls)
  end

  def log_call?(_node, _log_calls), do: false

  defp module_name({:__aliases__, _meta, parts}) do
    parts |> Enum.all?(&is_atom/1) |> concat_module(parts)
  end

  defp module_name({:__lit__, _meta, [module]}) when is_atom(module), do: module
  defp module_name(module) when is_atom(module), do: module
  defp module_name(_receiver), do: nil

  defp concat_module(true, parts), do: Module.concat(parts)
  defp concat_module(false, _parts), do: nil

  defp ignored_call?(nil, _name, _log_calls), do: false

  defp ignored_call?(module, name, log_calls),
    do: module in log_calls or {module, name} in log_calls

  defp site(node, ctx), do: Map.put(ctx, :node, node)

  defp at(ctx, node), do: %{ctx | line: AST.line(node) || ctx.line}
  defp down(%{path: path} = ctx, index), do: %{ctx | path: path ++ [index]}
  defp as(ctx, position), do: %{ctx | position: position}

  defp child(node, ctx, index), do: walk(node, down(ctx, index))

  defp each(nodes, ctx) when is_list(nodes) do
    nodes
    |> Enum.with_index()
    |> Enum.flat_map(fn {node, index} -> child(node, ctx, index) end)
  end

  defp walk(node, ctx), do: visit(node, at(ctx, node))

  defp visit({:__lit__, _meta, _args} = node, ctx), do: [site(node, ctx)]

  defp visit({:|>, _meta, [_input, _stage]} = node, %{log_calls: log_calls} = ctx) do
    node |> log_call?(log_calls) |> skip_log(node, ctx, &pipe_sites/2)
  end

  defp visit({{:., _dot, [_receiver, _name]}, _meta, args} = node, %{log_calls: log_calls} = ctx)
       when is_list(args) do
    node |> log_call?(log_calls) |> skip_log(node, ctx, &remote_call_sites/2)
  end

  defp visit({form, _meta, _args}, _ctx) when form in @ignored or form in @opaque_guards, do: []
  defp visit({_name, _meta, context}, _ctx) when is_atom(context), do: []

  defp visit({:__block__, _meta, statements}, %{position: :table} = ctx),
    do: each(statements, ctx)

  defp visit({:__block__, _meta, statements} = node, ctx),
    do: [site(node, ctx) | each(statements, ctx)]

  defp visit({:%, _meta, [_name, {:%{}, _m, fields}]}, ctx) do
    pair_sites(fields, down(ctx, 1), :values)
  end

  defp visit({:%, _meta, _args}, _ctx), do: []

  defp visit({:%{}, _meta, [{:|, _m, [base, fields]}]}, ctx) do
    child(base, down(ctx, 0), 0) ++ pair_sites(fields, ctx |> down(0) |> down(1), :values)
  end

  defp visit({:%{}, _meta, fields}, %{position: :table} = ctx) do
    pair_sites(fields, ctx, :values)
  end

  defp visit({:%{}, _meta, fields} = node, ctx) do
    [site(node, ctx) | pair_sites(fields, ctx, :both)]
  end

  defp visit({:|>, _meta, _args} = node, ctx), do: pipe_sites(node, ctx)

  defp visit({:&, _meta, [{:/, _m, _capture}]}, _ctx), do: []
  defp visit({:&, _meta, [index]}, _ctx) when is_integer(index), do: []
  defp visit({:&, _meta, [body]}, ctx), do: child(body, ctx, 0)

  defp visit({op, _meta, [{:__lit__, _m, [number]}]} = node, ctx)
       when op in [:-, :+] and is_number(number) do
    [site(node, ctx)]
  end

  defp visit({:=, _meta, [_pattern, value]}, ctx), do: child(value, ctx, 1)
  defp visit({match, _meta, [_pattern, value]}, ctx) when match == :<-, do: child(value, ctx, 1)
  defp visit({:|, _meta, args}, ctx), do: each(args, ctx)

  defp visit({:fn, _meta, clauses}, ctx), do: clause_sites(clauses, ctx)

  defp visit({:->, _meta, [conditions, body]} = node, ctx) when is_list(conditions) do
    [site(node, Map.delete(ctx, :form))] ++
      condition_sites(conditions, down(ctx, 0), Map.get(ctx, :form)) ++
      child(body, Map.delete(ctx, :form), 1)
  end

  defp visit({:case, _meta, [subject, branches]} = node, ctx) do
    [site(node, ctx)] ++
      child(subject, ctx, 0) ++ branch_sites(branches, ctx |> down(1) |> Map.put(:form, :case))
  end

  defp visit({form, _meta, [condition, branches]} = node, ctx)
       when form in [:if, :unless] and is_list(branches) do
    [site(node, ctx)] ++ child(condition, ctx, 0) ++ branch_sites(branches, down(ctx, 1))
  end

  defp visit({form, _meta, [branches]} = node, ctx)
       when form in [:cond, :try, :receive] and is_list(branches) do
    [site(node, ctx) | branch_sites(branches, ctx |> down(0) |> Map.put(:form, form))]
  end

  defp visit({form, _meta, [_ | _] = args} = node, ctx) when form in [:with, :for] do
    [site(node, ctx)] ++
      each(Enum.drop(args, -1), ctx) ++
      branch_sites(List.last(args), ctx |> down(length(args) - 1) |> Map.put(:form, form))
  end

  defp visit({form, _meta, _args}, _ctx) when form in @structural, do: []

  defp visit({:{}, _meta, items}, ctx), do: each(items, ctx)
  defp visit({_form, _meta, _args}, %{position: :table}), do: []

  defp visit({form, _meta, args}, ctx) when form in [:raise, :reraise] and is_list(args) do
    args
    |> Enum.with_index()
    |> Enum.flat_map(fn {arg, index} -> computed(arg, down(ctx, index)) end)
  end

  defp visit({form, _meta, args}, ctx) when form in [:throw, :exit] and is_list(args),
    do: each(args, ctx)

  defp visit({form, _meta, [root | _rest] = args}, ctx) when form in @access_macros do
    child(root, ctx, 0) ++ access_tail(args, ctx)
  end

  defp visit({:in, _meta, [left, _right]}, ctx), do: child(left, ctx, 0)
  defp visit({:to_string, _meta, args}, ctx) when is_list(args), do: each(args, ctx)

  defp visit({form, _meta, args}, ctx) when form in [:then, :tap] and is_list(args),
    do: each(args, inner(ctx))

  defp visit({form, _meta, args} = node, ctx) when is_atom(form) and is_list(args) do
    form |> AST.special_form?() |> call_sites(node, args, ctx)
  end

  defp visit({{:., _dot, [_receiver, _name]}, _meta, args} = node, ctx) when is_list(args),
    do: remote_call_sites(node, ctx)

  defp visit({{:., _dot, [_callee]}, _meta, args}, ctx) when is_list(args) do
    each(args, inner(ctx))
  end

  defp visit({_form, _meta, _args}, _ctx), do: []

  defp visit(list, ctx) when is_list(list), do: list |> keyword_like?() |> list_sites(list, ctx)

  defp visit({left, right} = pair, ctx) do
    [site(pair, ctx) | child(left, ctx, 0) ++ child(right, ctx, 1)]
  end

  defp visit(literal, ctx) when is_number(literal) or is_binary(literal) or is_atom(literal),
    do: [site(literal, ctx)]

  defp visit(_other, _ctx), do: []

  defp skip_log(true, _node, _ctx, _visit), do: []
  defp skip_log(false, node, ctx, visit), do: visit.(node, ctx)

  defp pipe_sites({:|>, _meta, [input, stage]} = node, ctx) do
    [site(node, ctx)] ++
      child(input, ctx, 0) ++ child(stage, as(ctx, :piped), 1)
  end

  defp remote_call_sites({{:., meta, [receiver, _name]}, _meta2, args} = node, ctx) do
    meta
    |> Keyword.get(:no_parens, false)
    |> remote_sites(receiver, node, args, ctx)
  end

  defp inner(%{position: :piped} = ctx), do: as(ctx, :expr)
  defp inner(ctx), do: ctx

  defp computed({:__lit__, _meta, _args}, _ctx), do: []
  defp computed(arg, ctx), do: walk(arg, ctx)

  defp access_tail([_root, _keys, value], ctx), do: child(value, ctx, 2)
  defp access_tail(_args, _ctx), do: []

  defp call_sites(true, _node, _args, _ctx), do: []
  defp call_sites(false, node, args, ctx), do: [site(node, ctx) | each(args, inner(ctx))]

  defp remote_sites(_no_parens, {:__lit__, _m, [module]}, node, args, ctx) when is_atom(module) do
    call_sites(false, node, args, ctx)
  end

  defp remote_sites(_no_parens, {:__aliases__, _m, _parts}, node, args, ctx) do
    call_sites(false, node, args, ctx)
  end

  defp remote_sites(_no_parens, {:__MODULE__, _m, _context}, node, args, ctx) do
    call_sites(false, node, args, ctx)
  end

  defp remote_sites(_no_parens, _receiver, _node, args, ctx), do: each(args, inner(ctx))

  defp keyword_like?([{key, _value} | _rest] = list) do
    is_atom(AST.plain(key)) and Enum.all?(list, &keyword_pair?/1)
  end

  defp keyword_like?(_list), do: false

  defp keyword_pair?({key, _value}), do: key |> AST.plain() |> is_atom()
  defp keyword_pair?(_other), do: false

  defp list_sites(true, list, ctx), do: pair_sites(list, ctx, :values)
  defp list_sites(false, list, %{position: :table} = ctx), do: each(list, ctx)
  defp list_sites(false, list, ctx), do: [site(list, ctx) | each(list, ctx)]

  defp pair_sites(pairs, ctx, mode) do
    pairs
    |> Enum.with_index()
    |> Enum.flat_map(fn {pair, index} ->
      pair_site(pair, ctx |> down(index) |> at(pair), mode)
    end)
  end

  defp pair_site({{:__lit__, _m, [key]}, value}, ctx, :both) when is_atom(key),
    do: child(value, ctx, 1)

  defp pair_site({key, value}, ctx, :both), do: child(key, ctx, 0) ++ child(value, ctx, 1)
  defp pair_site({_key, value}, ctx, :values), do: child(value, ctx, 1)

  defp pair_site({:|, _m, [base, fields]}, ctx, _mode) do
    child(base, ctx, 0) ++ pair_sites(fields, down(ctx, 1), :values)
  end

  defp branch_sites(branches, ctx) when is_list(branches) do
    branches
    |> Enum.with_index()
    |> Enum.flat_map(fn {pair, index} -> branch_site(pair, ctx |> down(index) |> down(1)) end)
  end

  defp branch_sites(_other, _ctx), do: []

  defp branch_site({key, value}, ctx), do: branch(AST.plain(key), value, ctx, Map.get(ctx, :form))

  defp branch(_key, [{:->, _m, _a} | _rest] = clauses, ctx, _form), do: clause_sites(clauses, ctx)
  defp branch(key, value, ctx, _form) when key in [:do, :else, :after], do: walk(value, ctx)
  defp branch(_key, _value, _ctx, _form), do: []

  defp clause_sites(clauses, ctx) do
    clauses
    |> Enum.with_index()
    |> Enum.flat_map(fn {clause, index} ->
      walk(clause, ctx |> down(index) |> narrow(clause, Enum.at(clauses, index + 1)))
    end)
  end

  defp narrow(%{span: {first, last}} = ctx, clause, next) do
    {max(AST.line(clause) || first, first), span_end(next, last)}
    |> branch_span()
    |> put_span(ctx)
  end

  defp branch_span({first, last}), do: {first, max(first, last)}
  defp put_span(span, ctx), do: %{ctx | span: span}

  defp span_end(nil, last), do: last
  defp span_end(next, last), do: (AST.line(next) || last + 1) - 1

  defp condition_sites(conditions, ctx, :cond), do: each(conditions, Map.delete(ctx, :form))

  defp condition_sites([{:when, _m, guarded}], ctx, _form) when is_list(guarded) do
    child(
      List.last(guarded),
      ctx |> Map.delete(:form) |> down(0) |> as(:guard),
      length(guarded) - 1
    )
  end

  defp condition_sites(_patterns, _ctx, _form), do: []
end
