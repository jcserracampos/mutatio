defmodule Mutatio.Mutators.NegateConditional do
  @moduledoc "Negates the condition of conditionals."

  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @impl true
  def id, do: "negate_conditional"

  @impl true
  def positions, do: [:expr]

  @impl true
  def mutate({form, meta, [condition, branches]}, _context)
      when form in [:if, :unless] and is_list(branches) do
    [
      Mutation.new(
        "negate",
        "negate #{form} condition",
        {form, meta, [{:!, meta, [condition]}, branches]}
      )
    ]
  end

  def mutate({:cond, meta, [[do: [{:->, arrow, [[condition], body]} | rest]]]}, _context)
      when condition != true do
    [
      Mutation.new(
        "negate_cond",
        "negate first cond condition",
        {:cond, meta, [[do: [{:->, arrow, [[{:!, meta, [condition]}], body]} | rest]]]}
      )
    ]
  end

  def mutate(_node, _context), do: []
end
