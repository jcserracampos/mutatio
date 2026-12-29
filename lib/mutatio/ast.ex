defmodule Mutatio.AST do
  @moduledoc false

  alias Mutatio.Mutation

  @special_forms ~w(alias import require use quote unquote unquote_splicing super def defp defmodule
    defmacro defguard if unless case cond with for try receive raise reraise throw fn in match?
    binding dbg then tap to_string is_nil apply put_in update_in get_in get_and_update_in pop_in
    destructure defstruct defexception defdelegate when var! alias!)a

  @type path :: [non_neg_integer()]

  @doc "Parses source keeping line metadata on literals."
  @spec parse(String.t(), String.t()) :: {:ok, Macro.t()} | {:error, term()}
  def parse(source, file) do
    Code.string_to_quoted(source, file: file, emit_warnings: false, literal_encoder: &encode/2)
  end

  defp encode({_left, _right} = pair, _meta), do: {:ok, pair}
  defp encode(list, _meta) when is_list(list), do: {:ok, list}
  defp encode(literal, meta), do: {:ok, {:__lit__, meta, [literal]}}

  @doc "Turns encoded literals back into plain literals."
  @spec plain(Macro.t()) :: Macro.t()
  def plain({:__lit__, _meta, [literal]}), do: literal
  def plain({form, meta, args}), do: {plain(form), meta, plain(args)}
  def plain({left, right}), do: {plain(left), plain(right)}
  def plain(list) when is_list(list), do: Enum.map(list, &plain/1)
  def plain(other), do: other

  @doc "Strips all metadata."
  @spec normalize(Macro.t()) :: Macro.t()
  def normalize({:__lit__, _meta, [literal]}), do: literal
  def normalize({form, _meta, args}), do: {normalize(form), [], normalize(args)}
  def normalize({left, right}), do: {normalize(left), normalize(right)}
  def normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)
  def normalize(other), do: other

  @spec same?(Macro.t(), Macro.t()) :: boolean()
  def same?(left, right), do: normalize(left) === normalize(right)

  @spec render(Macro.t()) :: String.t()
  def render(ast), do: ast |> plain() |> Macro.to_string()

  @spec line(Macro.t()) :: pos_integer() | nil
  def line({form, meta, args})
      when (is_atom(form) or tuple_size(form) == 3) and is_list(meta) and
             (is_list(args) or is_atom(args)) do
    meta |> line_meta() |> Kernel.||(line(args))
  end

  def line({left, right}), do: line(left) || line(right)
  def line(list) when is_list(list), do: Enum.find_value(list, &line/1)
  def line(_other), do: nil

  defp line_meta(meta), do: meta |> List.keyfind(:line, 0) |> line_value()
  defp line_value({:line, line}) when is_integer(line), do: line
  defp line_value(_other), do: nil

  @spec fetch(Macro.t(), path()) :: Macro.t()
  def fetch(node, []), do: node
  def fetch({_form, _meta, args}, [index | rest]), do: args |> Enum.at(index) |> fetch(rest)
  def fetch({left, _right}, [0 | rest]), do: fetch(left, rest)
  def fetch({_left, right}, [1 | rest]), do: fetch(right, rest)
  def fetch(list, [index | rest]) when is_list(list), do: list |> Enum.at(index) |> fetch(rest)

  @spec put(Macro.t(), path(), Macro.t()) :: Macro.t()
  def put(_node, [], replacement), do: replacement

  def put({form, meta, args}, [index | rest], replacement) do
    {form, meta, List.update_at(args, index, &put(&1, rest, replacement))}
  end

  def put({left, right}, [0 | rest], replacement), do: {put(left, rest, replacement), right}
  def put({left, right}, [1 | rest], replacement), do: {left, put(right, rest, replacement)}

  def put(list, [index | rest], replacement) when is_list(list) do
    List.update_at(list, index, &put(&1, rest, replacement))
  end

  @doc "Top-level statements of a block."
  @spec statements(Macro.t()) :: [Macro.t()]
  def statements({:__block__, _meta, statements}), do: statements
  def statements(node), do: [node]

  @spec statement_path(Macro.t(), non_neg_integer()) :: path()
  def statement_path({:__block__, _meta, _statements}, index), do: [index]
  def statement_path(_node, 0), do: []

  @doc "Value under a `do`/`else`/`after` key of an encoded keyword list."
  @spec option([term()], atom()) :: {Macro.t(), non_neg_integer()} | nil
  def option(options, key) when is_list(options) do
    options
    |> Enum.with_index()
    |> Enum.find_value(&option_at(&1, key))
  end

  defp option_at({{{:__lit__, _meta, [key]}, value}, index}, key), do: {value, index}
  defp option_at({{key, value}, index}, key), do: {value, index}
  defp option_at(_pair, _key), do: nil

  @spec signature(Macro.t()) :: {atom(), arity()} | nil
  def signature({:when, _meta, [head, _guard]}), do: signature(head)

  def signature({name, _meta, args}) when is_atom(name) and is_list(args),
    do: {name, length(args)}

  def signature({name, _meta, context}) when is_atom(name) and is_atom(context), do: {name, 0}
  def signature(_head), do: nil

  @spec arity([term()], atom()) :: non_neg_integer()
  def arity(args, :piped), do: length(args) + 1
  def arity(args, _position), do: length(args)

  @spec swap_binary(Macro.t(), atom(), [{atom(), atom()}]) :: [Mutation.t()]
  def swap_binary({_operator, _meta, args} = node, position, swaps) when is_list(args) do
    args |> arity(position) |> binary_swaps(node, swaps)
  end

  def swap_binary(_node, _position, _swaps), do: []

  defp binary_swaps(2, node, swaps), do: swap_operator(node, swaps)
  defp binary_swaps(_arity, _node, _swaps), do: []

  @spec swap_operator(Macro.t(), [{atom(), atom()}]) :: [Mutation.t()]
  def swap_operator({operator, meta, args}, swaps) when is_atom(operator) and is_list(args) do
    swaps
    |> Enum.filter(fn {from, _to} -> from == operator end)
    |> Enum.map(fn {from, to} ->
      Mutation.new(
        "#{from}->#{to}/#{length(args)}",
        "replace #{from} with #{to}",
        {to, meta, args}
      )
    end)
  end

  def swap_operator(_node, _swaps), do: []

  @spec swap_remote(Macro.t(), atom(), [{atom(), atom()}]) :: [Mutation.t()]
  def swap_remote({{:., dot, [{_a, _m, [module]}, name]}, _meta, args} = node, module, swaps)
      when is_list(dot) and is_list(args) do
    remote_swaps(node, module, name, swaps)
  end

  def swap_remote(_node, _module, _swaps), do: []

  @spec remote_swaps(Macro.t(), atom() | String.t(), atom(), [{atom(), atom()}]) :: [Mutation.t()]
  def remote_swaps({{:., dot, [receiver, _name]}, meta, args}, module, name, swaps) do
    swaps
    |> Enum.filter(fn {from, _to} -> from == name end)
    |> Enum.map(fn {from, to} ->
      Mutation.new(
        "#{module}.#{from}->#{to}",
        "replace #{module}.#{from} with #{module}.#{to}",
        {{:., dot, [receiver, to]}, meta, args}
      )
    end)
  end

  @spec special_form?(atom()) :: boolean()
  def special_form?(name),
    do: name in @special_forms or String.starts_with?(Atom.to_string(name), "sigil_")

  @spec keyword?(term()) :: boolean()
  def keyword?([{key, _value} | _rest] = list) when is_atom(key), do: Keyword.keyword?(list)
  def keyword?(_term), do: false

  @spec clause_deletions([Macro.t()], (Macro.t() -> Macro.t()), String.t()) :: [Mutation.t()]
  def clause_deletions([_first, _second | _rest] = clauses, rebuild, label) do
    clauses
    |> Enum.with_index()
    |> Enum.map(fn {_clause, index} ->
      clauses
      |> List.delete_at(index)
      |> rebuild.()
      |> then_mutation(
        "clause_#{index}",
        "delete #{label} clause #{index + 1} of #{length(clauses)}"
      )
    end)
  end

  def clause_deletions(_clauses, _rebuild, _label), do: []

  defp then_mutation(ast, variant, description), do: Mutation.new(variant, description, ast)

  @spec binds?(Macro.t()) :: boolean()
  def binds?({:=, _meta, [pattern, _value]}), do: variables?(pattern)
  def binds?({:<-, _meta, [pattern, _value]}), do: variables?(pattern)
  def binds?(_node), do: false

  @spec variables?(Macro.t()) :: boolean()
  def variables?({:^, _meta, _args}), do: false
  def variables?({:@, _meta, _args}), do: false
  def variables?({:__lit__, _meta, _args}), do: false

  def variables?({name, _meta, context}) when is_atom(name) and is_atom(context) do
    name != :_ and not String.starts_with?(Atom.to_string(name), "_")
  end

  def variables?({_form, _meta, args}), do: variables?(args)
  def variables?({left, right}), do: variables?(left) or variables?(right)
  def variables?(list) when is_list(list), do: Enum.any?(list, &variables?/1)
  def variables?(_other), do: false

  @spec swap_remote_arity(Macro.t(), atom(), atom(), [{atom(), atom(), [arity()]}]) :: [
          Mutation.t()
        ]
  def swap_remote_arity(
        {{:., _dot, [_receiver, name]}, _meta, args} = node,
        position,
        module,
        table
      )
      when is_list(args) do
    node
    |> swap_remote(
      module,
      for({^name, to, arities} <- table, arity(args, position) in arities, do: {name, to})
    )
  end

  def swap_remote_arity(_node, _position, _module, _table), do: []

  @doc "Remote call `{module, name, args}` when the receiver is a plain module."
  @spec remote(Macro.t()) :: {atom(), atom(), [Macro.t()]} | nil
  def remote({{:., _dot, [{:__aliases__, _, parts}, name]}, _meta, args})
      when is_atom(name) and is_list(args) do
    {List.last(parts), name, args}
  end

  def remote({{:., _dot, [module, name]}, _meta, args})
      when is_atom(module) and is_atom(name) and is_list(args) do
    {module, name, args}
  end

  def remote(_node), do: nil
end
