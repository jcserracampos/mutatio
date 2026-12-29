defmodule Mutatio.Mutators.Literal do
  @moduledoc "Alters number, string, list and atom literals."

  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @suffix "x"
  @impl true
  def id, do: "literal"

  @impl true
  def positions, do: [:expr, :guard, :table]

  @impl true
  def mutate(value, %{position: :table}) when is_integer(value),
    do: [replace("incr", value, value + 1)]

  def mutate(value, %{position: :table}) when is_float(value),
    do: [replace("incr", value, value + 1.0)]

  def mutate(value, %{position: :table}) when is_binary(value),
    do: [replace("suffix", value, value <> @suffix)]

  def mutate(value, %{position: :table}) when is_atom(value), do: atom_mutation(value)
  def mutate(_node, %{position: :table}), do: []

  def mutate(value, _context) when is_integer(value) do
    [replace("incr", value, value + 1), replace("decr", value, value - 1)]
  end

  def mutate(value, _context) when is_float(value) do
    [replace("incr", value, value + 1.0), replace("decr", value, value - 1.0)]
  end

  def mutate("", _context), do: [replace("suffix", "", @suffix)]

  def mutate(value, _context) when is_binary(value) do
    [replace("empty", value, ""), replace("suffix", value, value <> @suffix)]
  end

  def mutate([head | tail] = list, %{position: :expr}) do
    list |> plain_list?() |> list_mutation(head, tail)
  end

  def mutate({:-, _meta, [number]}, _context) when is_number(number) do
    [Mutation.new("drop_sign", "replace -#{number} with #{number}", number)]
  end

  def mutate(value, %{position: :expr}) when is_atom(value), do: atom_mutation(value)
  def mutate(_node, _context), do: []

  defp replace(variant, from, to) do
    Mutation.new(variant, "replace #{short(from)} with #{short(to)}", to)
  end

  defp short(value), do: inspect(value, printable_limit: 40, structs: false)

  defp plain_list?(list),
    do: not Keyword.keyword?(list) and not match?([{:|, _, _}], Enum.take(list, -1))

  defp list_mutation(true, _head, tail),
    do: [Mutation.new("drop_head", "drop first element of list", tail)]

  defp list_mutation(false, _head, _tail), do: []

  defp atom_mutation(value) when value in [nil, true, false, :ok, :error], do: []

  defp atom_mutation(value) do
    value |> Atom.to_string() |> app_atom_mutation(value)
  end

  defp app_atom_mutation("Elixir." <> _rest, _value), do: []
  defp app_atom_mutation("__" <> _rest, _value), do: []

  defp app_atom_mutation(name, value) do
    [replace("other_atom", value, String.to_atom(name <> "_" <> @suffix))]
  end
end
