defmodule Mutatio.Mutators.WithClause do
  @moduledoc "Deletes clauses from with expressions."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST
  alias Mutatio.Mutation

  @impl true
  def id, do: "with_clause"

  @impl true
  def positions, do: [:expr]

  @impl true
  def mutate({:with, meta, [_first, _second | _rest] = args}, _context) do
    (args |> Enum.drop(-1) |> generators(meta, List.last(args))) ++ branches(meta, args)
  end

  def mutate(_node, _context), do: []

  defp generators(clauses, meta, branches) do
    clauses
    |> Enum.with_index()
    |> Enum.reject(fn {clause, _index} -> AST.binds?(clause) end)
    |> Enum.map(fn {_clause, index} ->
      Mutation.new(
        "step_#{index}",
        "delete with step #{index + 1} of #{length(clauses)}",
        {:with, meta, List.delete_at(clauses, index) ++ [branches]}
      )
    end)
  end

  defp branches(meta, args) do
    args |> List.last() |> else_deletions(meta, Enum.drop(args, -1))
  end

  defp else_deletions([do: body, else: clauses], meta, leading) when is_list(clauses) do
    AST.clause_deletions(clauses, &{:with, meta, leading ++ [[do: body, else: &1]]}, "with else")
  end

  defp else_deletions(_other, _meta, _leading), do: []
end
