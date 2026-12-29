defmodule Mutatio.Verdict do
  @moduledoc "Turns test outcomes into a mutant verdict and computes the score."

  @buckets [
    :killed,
    :survived,
    :invalid,
    :timeout,
    :crashed,
    :equivalent,
    :no_coverage,
    :covered_outside_suite,
    :indeterminate,
    :accepted
  ]

  @type t ::
          :killed
          | :survived
          | :invalid
          | :timeout
          | :crashed
          | :equivalent
          | :no_coverage
          | :covered_outside_suite
          | :indeterminate
          | :accepted

  @type pass :: :passed | :timeout | :empty | {:failed, term()}

  @spec buckets() :: [t()]
  def buckets, do: @buckets

  @doc "Classifies one execution of a test selection."
  @spec pass([map()] | :timeout) :: pass()
  def pass(:timeout), do: :timeout
  def pass([]), do: :empty
  def pass(results), do: results |> Enum.find(&(&1.outcome != :passed)) |> first_failure()

  defp first_failure(nil), do: :passed
  defp first_failure(%{outcome: :timeout}), do: :timeout
  defp first_failure(%{id: id}), do: {:failed, id}

  @doc "Verdict after confirming a failure with a second execution."
  @spec confirm(pass()) :: t()
  def confirm({:failed, _id}), do: :killed
  def confirm(:passed), do: :indeterminate
  def confirm(:timeout), do: :timeout
  def confirm(:empty), do: :indeterminate

  @spec counts([%{verdict: t()}]) :: %{t() => non_neg_integer()}
  def counts(results),
    do: Map.merge(Map.new(@buckets, &{&1, 0}), Enum.frequencies_by(results, & &1.verdict))

  @doc "killed / (killed + survived), with crashed mutants counted as killed."
  @spec score(map()) :: float() | nil
  def score(%{killed: killed, crashed: crashed, survived: survived}),
    do: ratio(killed + crashed, survived)

  defp ratio(0, 0), do: nil
  defp ratio(killed, survived), do: Float.round(killed * 100 / (killed + survived), 2)
end
