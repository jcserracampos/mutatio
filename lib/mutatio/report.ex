defmodule Mutatio.Report do
  @moduledoc "Result of a mutation run."

  alias __MODULE__
  alias Mutatio.{Mutant, Planner, Verdict}

  @schema_version 1

  defstruct results: [],
            counts: %{},
            score: nil,
            seed: 0,
            workers: 0,
            recycled_workers: 0,
            tests: 0,
            excluded_tests: 0,
            flaky_tests: [],
            coverage_backend: nil,
            coverage_ms: 0,
            duration_ms: 0,
            mode: :run,
            commit: nil,
            base: nil,
            reused: 0,
            executed: 0,
            skipped: 0,
            coverage_tests: 0,
            warnings: [],
            gate: nil

  @type t :: %Report{}

  @spec schema_version() :: pos_integer()
  def schema_version, do: @schema_version

  @spec new([map()], map()) :: t()
  def new(results, attrs) do
    Report
    |> struct!(attrs)
    |> Map.merge(%{
      results: Enum.sort_by(results, &{&1.mutant.file, &1.mutant.line, &1.mutant.id}),
      counts: Verdict.counts(results),
      score: results |> Verdict.counts() |> Verdict.score()
    })
  end

  @spec flaky_rate(t()) :: float()
  def flaky_rate(%Report{tests: 0}), do: 0.0

  def flaky_rate(%Report{tests: tests, flaky_tests: flaky}),
    do: Float.round(length(flaky) / tests, 4)

  @spec with_verdict(t(), Verdict.t()) :: [map()]
  def with_verdict(%Report{results: results}, verdict),
    do: Enum.filter(results, &(&1.verdict == verdict))

  @doc "Plain, JSON encodable representation. See `docs/report.md`."
  @spec to_map(t()) :: map()
  def to_map(%Report{} = report) do
    %{
      schema_version: @schema_version,
      mutatio_version: Mutatio.version(),
      summary: %{
        total: length(report.results),
        score: report.score,
        counts: report.counts,
        seed: report.seed,
        workers: report.workers,
        recycled_workers: report.recycled_workers,
        tests: report.tests,
        excluded_tests: report.excluded_tests,
        flaky_rate: flaky_rate(report),
        flaky_tests: Enum.map(report.flaky_tests, &Planner.label/1),
        coverage_backend: report.coverage_backend,
        coverage_ms: report.coverage_ms,
        duration_ms: report.duration_ms,
        mode: report.mode,
        commit: report.commit,
        base: report.base,
        reused: report.reused,
        executed: report.executed,
        skipped: report.skipped,
        coverage_tests: report.coverage_tests
      },
      warnings: report.warnings,
      gate: gate(report.gate),
      mutants: Enum.map(report.results, &result_map/1)
    }
  end

  defp gate(nil), do: nil
  defp gate(gate), do: Map.from_struct(gate)

  defp result_map(%{mutant: %Mutant{} = mutant} = result) do
    %{
      id: mutant.id,
      verdict: result.verdict,
      mutator_id: mutant.mutator_id,
      description: mutant.description,
      file: mutant.file,
      line: mutant.line,
      module: module_name(mutant.module),
      location: Mutant.location(mutant),
      original: mutant.original,
      mutated: mutant.mutated,
      covered_by: result.covered_by,
      killed_by: killer(result.killer),
      detail: result.detail,
      duration_ms: result.duration_ms,
      cached: Map.get(result, :cached, false),
      scope: Map.get(result, :scope, :changed)
    }
  end

  defp module_name(name) when is_binary(name), do: name
  defp module_name(module), do: inspect(module)

  defp killer(nil), do: nil
  defp killer(id), do: Planner.label(id)
end
