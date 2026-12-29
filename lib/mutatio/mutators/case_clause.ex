defmodule Mutatio.Mutators.CaseClause do
  @moduledoc "Deletes one clause of a case expression."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST

  @impl true
  def id, do: "case_clause"

  @impl true
  def positions, do: [:expr]

  @impl true
  def mutate({:case, meta, args}, _context) when is_list(args) do
    args |> List.last() |> deletions({:case, meta, Enum.drop(args, -1)})
  end

  def mutate(_node, _context), do: []

  defp deletions([{:do, clauses}], {form, meta, leading}) when is_list(clauses) do
    AST.clause_deletions(clauses, &{form, meta, leading ++ [[do: &1]]}, "case")
  end

  defp deletions(_other, _call), do: []
end
