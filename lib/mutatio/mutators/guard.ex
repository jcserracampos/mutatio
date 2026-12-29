defmodule Mutatio.Mutators.Guard do
  @moduledoc "Removes guards from function heads and clauses."

  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @impl true
  def id, do: "guard"

  @impl true
  def positions, do: [:head, :expr]

  @impl true
  def mutate({:when, _meta, [head, _guard]}, %{position: :head}) do
    [Mutation.new("remove", "remove guard", head)]
  end

  def mutate({:->, meta, [[{:when, _when_meta, conditions}], body]}, %{position: :expr}) do
    [
      Mutation.new(
        "remove",
        "remove guard from clause",
        {:->, meta, [Enum.drop(conditions, -1), body]}
      )
    ]
  end

  def mutate(_node, _context), do: []
end
