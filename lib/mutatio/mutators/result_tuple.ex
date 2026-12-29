defmodule Mutatio.Mutators.ResultTuple do
  @moduledoc "Swaps ok and error result tuples."

  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @impl true
  def id, do: "result_tuple"

  @impl true
  def positions, do: [:expr]

  @impl true
  def mutate({:ok, value}, _context),
    do: [Mutation.new("ok->error", "replace :ok tuple with :error", {:error, value})]

  def mutate({:error, value}, _context),
    do: [Mutation.new("error->ok", "replace :error tuple with :ok", {:ok, value})]

  def mutate(_node, _context), do: []
end
