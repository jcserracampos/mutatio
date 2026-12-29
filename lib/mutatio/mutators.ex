defmodule Mutatio.Mutators do
  @moduledoc "Registry of the core mutators."

  @core [
    Mutatio.Mutators.Guard,
    Mutatio.Mutators.Arithmetic,
    Mutatio.Mutators.Comparison,
    Mutatio.Mutators.Boundary,
    Mutatio.Mutators.Boolean,
    Mutatio.Mutators.NegateConditional,
    Mutatio.Mutators.ResultTuple,
    Mutatio.Mutators.Literal,
    Mutatio.Mutators.StatementDeletion,
    Mutatio.Mutators.FunctionCall,
    Mutatio.Mutators.Pipe,
    Mutatio.Mutators.CaseClause,
    Mutatio.Mutators.CondClause,
    Mutatio.Mutators.WithClause,
    Mutatio.Mutators.MapSemantics,
    Mutatio.Mutators.EnumSemantics,
    Mutatio.Mutators.ExtendedMath,
    Mutatio.Mutators.ReturnValue
  ]

  @doc "Mutators enabled by default."
  @spec core() :: [module()]
  def core, do: @core

  @doc "Expands a list of pack names and mutator modules."
  @spec resolve([atom()]) :: {:ok, [module()]} | {:error, {:unknown_mutator, term()}}
  def resolve(selection) when is_list(selection) do
    selection
    |> Enum.reduce_while({:ok, []}, &expand/2)
    |> finish()
  end

  defp expand(:core, {:ok, acc}), do: {:cont, {:ok, acc ++ @core}}

  defp expand(selection, {:ok, acc}) when is_atom(selection) do
    Enum.find(@core, &named?(&1, selection))
    |> expanded(selection, acc)
  end

  defp expand(selection, _acc), do: {:halt, {:error, {:unknown_mutator, selection}}}

  defp named?(mutator, selection), do: mutator.id() == Atom.to_string(selection)

  defp expanded(nil, selection, acc) do
    (Code.ensure_loaded?(selection) and function_exported?(selection, :mutate, 2))
    |> custom(selection, acc)
  end

  defp expanded(mutator, _selection, acc), do: {:cont, {:ok, acc ++ [mutator]}}

  defp custom(true, selection, acc), do: {:cont, {:ok, acc ++ [selection]}}
  defp custom(false, selection, _acc), do: {:halt, {:error, {:unknown_mutator, selection}}}

  defp finish({:ok, mutators}), do: {:ok, Enum.uniq(mutators)}
  defp finish(error), do: error
end
