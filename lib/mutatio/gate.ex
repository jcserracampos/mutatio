defmodule Mutatio.Gate do
  @moduledoc false
  # Decides whether a run passes.
  #
  # A run only contains the mutants in its scope, so the gate only ever looks at
  # those.

  alias __MODULE__

  @defaults [fail_on_survivor: true, fail_on_uncovered_changed_line: false]

  defstruct status: :passed, failures: [], warnings: [], blockers: []

  @type t :: %Gate{
          status: :passed | :failed,
          failures: [String.t()],
          warnings: [String.t()],
          blockers: [String.t()]
        }

  @spec defaults() :: keyword(boolean())
  def defaults, do: @defaults

  @spec valid?(term()) :: boolean()
  def valid?([]), do: true
  def valid?(settings) when is_list(settings), do: Enum.all?(settings, &setting?/1)
  def valid?(_settings), do: false

  defp setting?({key, value}) when is_boolean(value), do: Keyword.has_key?(@defaults, key)
  defp setting?(_other), do: false

  @doc "Evaluates results. `blockers` are failures independent of the results."
  @spec evaluate([map()], keyword(boolean()), [String.t()]) :: t()
  def evaluate(results, settings, blockers \\ []) do
    @defaults
    |> Keyword.merge(settings)
    |> checks(results)
    |> verdict(blockers)
  end

  defp checks(settings, results) do
    [
      {settings[:fail_on_survivor], check(survivors(results, :changed), "surviving mutant(s)"),
       false},
      {false,
       check(
         survivors(results, :test),
         "surviving mutant(s) on unchanged lines reopened by test changes"
       ), true},
      {settings[:fail_on_uncovered_changed_line],
       check(uncovered(results, :changed), "uncovered changed line(s)"), true},
      {false, check(uncovered(results, :test), "line(s) no longer covered after test changes"),
       true}
    ]
  end

  # Scope `:test` marks mutants pulled in by an edited test rather than by an
  # edit of the line itself.
  defp survivors(results, scope) do
    for(
      %{verdict: :survived} = result <- results,
      Map.get(result, :scope, :changed) == scope,
      do: result
    )
  end

  defp uncovered(results, scope) do
    for(
      %{verdict: :no_coverage, mutant: mutant} = result <- results,
      Map.get(result, :scope, :changed) == scope,
      do: {mutant.file, mutant.line}
    )
    |> Enum.uniq()
  end

  defp check([], _what), do: []
  defp check(items, what), do: ["#{length(items)} #{what}"]

  defp verdict(checks, blockers) do
    blockers
    |> Enum.concat(for {true, messages, _warn?} <- checks, message <- messages, do: message)
    |> new(for({false, messages, true} <- checks, message <- messages, do: message), blockers)
  end

  @doc false
  def new([], warnings, blockers),
    do: %Gate{status: :passed, failures: [], warnings: warnings, blockers: blockers}

  def new(failures, warnings, blockers),
    do: %Gate{status: :failed, failures: failures, warnings: warnings, blockers: blockers}

  @doc "0 when the gate passed, 1 when it failed, 2 when mutants were left unrun."
  @spec exit_code(t(), non_neg_integer()) :: 0 | 1 | 2
  def exit_code(%Gate{status: :failed}, _skipped), do: 1
  def exit_code(%Gate{status: :passed}, 0), do: 0
  def exit_code(%Gate{status: :passed}, _skipped), do: 2
end
