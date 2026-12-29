defmodule Mutatio.Mutators.EnumSemantics do
  @moduledoc "Swaps Enum functions with related semantics."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST

  @swaps [
    {:any?, :all?, [1, 2]},
    {:all?, :any?, [1, 2]},
    {:filter, :reject, [2]},
    {:reject, :filter, [2]},
    {:take, :drop, [2]},
    {:drop, :take, [2]},
    {:take_while, :drop_while, [2]},
    {:drop_while, :take_while, [2]},
    {:min, :max, [1]},
    {:max, :min, [1]},
    {:min_by, :max_by, [2]},
    {:max_by, :min_by, [2]},
    {:reverse, :uniq, [1]},
    {:uniq, :dedup, [1]},
    {:sort, :reverse, [1]}
  ]
  @impl true
  def id, do: "enum_semantics"

  @impl true
  def positions, do: [:expr, :piped]

  @impl true
  def mutate(node, %{position: position}),
    do: AST.swap_remote_arity(node, position, :Enum, @swaps)
end
