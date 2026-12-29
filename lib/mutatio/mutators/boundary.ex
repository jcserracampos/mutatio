defmodule Mutatio.Mutators.Boundary do
  @moduledoc "Shifts the boundary of ordering comparisons."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST

  @swaps [{:>, :>=}, {:>=, :>}, {:<, :<=}, {:<=, :<}]
  @impl true
  def id, do: "boundary"

  @impl true
  def positions, do: [:expr, :guard, :piped]

  @impl true
  def mutate(node, %{position: position}), do: AST.swap_binary(node, position, @swaps)
end
