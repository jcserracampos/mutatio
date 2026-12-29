defmodule Mutatio.Mutators.Boolean do
  @moduledoc "Flips boolean literals and connective operators."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST
  alias Mutatio.Mutation

  @strict [and: :or, or: :and]
  @relaxed [{:&&, :||}, {:||, :&&}]
  @impl true
  def id, do: "boolean"

  @impl true
  def positions, do: [:expr, :guard, :piped, :table]

  @impl true
  def mutate(value, _context) when is_boolean(value) do
    [Mutation.new("flip", "replace #{value} with #{!value}", !value)]
  end

  def mutate({operator, _meta, [operand]}, %{position: position})
      when operator in [:not, :!] and position in [:expr, :guard] do
    [Mutation.new("drop_#{operator}", "remove #{operator}", operand)]
  end

  def mutate(node, %{position: :guard}), do: AST.swap_binary(node, :guard, @strict)

  def mutate(node, %{position: position}),
    do: AST.swap_binary(node, position, @strict ++ @relaxed)
end
