defmodule Mutatio.Mutators.ExtendedMath do
  @moduledoc "Swaps integer division, remainder, min/max and bitwise operators."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST

  @division [div: :rem, rem: :div]
  @extrema [min: :max, max: :min]
  @bitwise [{:&&&, :|||}, {:|||, :&&&}, {:<<<, :>>>}, {:>>>, :<<<}, {:"^^^", :&&&}]
  @integer [{:floor_div, :mod, [2]}, {:mod, :floor_div, [2]}]
  @module_bitwise [
    {:band, :bor, [2]},
    {:bor, :band, [2]},
    {:bxor, :band, [2]},
    {:bsl, :bsr, [2]},
    {:bsr, :bsl, [2]}
  ]
  @impl true
  def id, do: "extended_math"

  @impl true
  def positions, do: [:expr, :guard, :piped]

  @impl true
  def mutate(node, %{position: position}) do
    AST.swap_binary(node, position, @bitwise) ++
      integer_division(node, position) ++
      extrema(node, position) ++
      AST.swap_remote_arity(node, position, :Integer, @integer) ++
      AST.swap_remote_arity(node, position, :Bitwise, @module_bitwise)
  end

  defp integer_division(_node, :piped), do: []
  defp integer_division(node, position), do: AST.swap_binary(node, position, @division)

  defp extrema(_node, :guard), do: []
  defp extrema(node, position), do: AST.swap_binary(node, position, @extrema)
end
