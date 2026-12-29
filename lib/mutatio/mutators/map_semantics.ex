defmodule Mutatio.Mutators.MapSemantics do
  @moduledoc "Swaps Map functions with related semantics."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST

  @swaps [
    {:keys, :values, [1]},
    {:values, :keys, [1]},
    {:take, :drop, [2]},
    {:drop, :take, [2]},
    {:put, :put_new, [3]},
    {:put_new, :put, [3]},
    {:filter, :reject, [2]},
    {:reject, :filter, [2]},
    {:put_new_lazy, :replace_lazy, [3]}
  ]
  @impl true
  def id, do: "map_semantics"

  @impl true
  def positions, do: [:expr, :piped]

  @impl true
  def mutate(node, %{position: position}), do: AST.swap_remote_arity(node, position, :Map, @swaps)
end
