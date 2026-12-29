defmodule Mutatio.Mutators.StatementDeletion do
  @moduledoc "Deletes statements from blocks and clauses from multi-clause functions."

  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @impl true
  def id, do: "statement_deletion"

  @impl true
  def positions, do: [:expr, :clauses]

  @impl true
  def mutate(clauses, %{position: :clauses, clause_index: index}) when is_list(clauses) do
    [
      Mutation.new(
        "clause",
        "delete function clause #{index + 1}",
        List.delete_at(clauses, index)
      )
    ]
  end

  def mutate({:__block__, meta, [_first, _second | _rest] = statements}, %{position: :expr}) do
    statements
    |> Enum.with_index()
    |> Enum.filter(fn {statement, index} -> deletable?(statement, index, length(statements)) end)
    |> Enum.map(fn {_statement, index} ->
      Mutation.new(
        "statement_#{index}",
        "delete statement #{index + 1} of #{length(statements)}",
        {:__block__, meta, List.delete_at(statements, index)}
      )
    end)
  end

  def mutate(_node, _context), do: []

  defp deletable?(_statement, index, count) when index == count - 1, do: false
  defp deletable?(statement, _index, _count), do: not binds?(statement)

  defp binds?(statement) do
    statement
    |> Macro.prewalk(false, fn
      {:=, _meta, _args} = node, _found ->
        {node, true}

      {form, _meta, _args} = node, _found when form in [:import, :require, :alias, :use] ->
        {node, true}

      node, found ->
        {node, found}
    end)
    |> elem(1)
  end
end
