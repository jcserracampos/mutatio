defmodule Mutatio.Mutators.FunctionCall do
  @moduledoc "Removes function calls or swaps their arguments."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST
  alias Mutatio.Mutation

  @skipped [:raise, :throw, :exit, :halt, :exception, :start_link, :stop]
  @commutative [:max, :min, :union]
  @impl true
  def id, do: "function_call"

  @impl true
  def positions, do: [:expr]

  @impl true
  def mutate({{:., dot, [receiver, name]}, meta, args} = node, _context) when is_list(args) do
    node
    |> AST.remote()
    |> remote_mutations({{:., dot, [receiver, name]}, meta})
  end

  def mutate({name, meta, [_first, _second | _rest] = args}, _context) when is_atom(name) do
    name |> local_call?() |> local_swap({name, meta}, args)
  end

  def mutate(_node, _context), do: []

  defp remote_mutations({_module, name, [first | _rest] = args}, call)
       when name not in @skipped do
    unwrap(first, name) ++ swap(call, name, args)
  end

  defp remote_mutations(_other, _call), do: []

  defp unwrap(first, name), do: first |> option_or_fun?() |> keep_first(first, name)

  defp keep_first(true, _first, _name), do: []

  defp keep_first(false, first, name) do
    [Mutation.new("remove", "remove call to #{name}, keeping its first argument", first)]
  end

  defp local_swap(true, {name, _meta} = call, args), do: swap(call, name, args)
  defp local_swap(false, _call, _args), do: []

  # Forms such as __block__, __aliases__ and __MODULE__ are identifiers to the
  # parser but not calls, so swapping their arguments would rewrite statements.
  defp local_call?(name) do
    name not in @commutative and Macro.classify_atom(name) == :identifier and
      not AST.special_form?(name) and not reserved?(name)
  end

  defp reserved?(name), do: name |> Atom.to_string() |> String.starts_with?("__")

  defp swap(_call, name, _args) when name in @commutative, do: []

  defp swap({form, meta}, name, [first, second | rest]) do
    first
    |> swappable?(second, rest)
    |> swapped({form, meta}, name, [second, first | rest])
  end

  defp swap(_call, _name, _args), do: []

  defp swappable?(first, second, rest) do
    not AST.same?(first, second) and not Enum.any?([first, second | rest], &option_or_fun?/1)
  end

  defp option_or_fun?({form, _meta, _args}) when form in [:fn, :&], do: true
  defp option_or_fun?(arg), do: AST.keyword?(arg)

  defp swapped(true, {form, meta}, name, args) do
    [Mutation.new("swap", "swap first two arguments of #{name}", {form, meta, args})]
  end

  defp swapped(false, _call, _name, _args), do: []
end
