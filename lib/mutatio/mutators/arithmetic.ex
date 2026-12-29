defmodule Mutatio.Mutators.Arithmetic do
  @moduledoc "Swaps arithmetic operators."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST

  @swaps [{:+, :-}, {:-, :+}, {:*, :/}, {:/, :*}]
  @impl true
  def id, do: "arithmetic"

  @impl true
  def positions, do: [:expr, :guard, :piped]

  @impl true
  def mutate(node, %{position: position}), do: AST.swap_binary(node, position, @swaps)
end
