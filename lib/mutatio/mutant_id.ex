defmodule Mutatio.MutantId do
  @moduledoc """
  Stable mutant identifiers, independent of line and column numbers.
  """

  alias Mutatio.AST
  alias Mutatio.Mutant

  @length 16

  @doc "Hash of an AST without metadata."
  @spec hash(Macro.t()) :: String.t()
  def hash(ast), do: ast |> AST.normalize() |> digest()

  @spec assign(Mutant.t(), String.t()) :: Mutant.t()
  def assign(%Mutant{} = mutant, clause_hash) do
    %{
      mutant
      | id:
          digest(
            {mutant.module, mutant.function, mutant.clause_index, mutant.path, mutant.mutator_id,
             clause_hash}
          )
    }
  end

  defp digest(term) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary(term))
    |> Base.encode32(case: :lower, padding: false)
    |> binary_part(0, @length)
  end
end
