defmodule Mutatio.Report.Terminal do
  @moduledoc false
  # Renders a report as plain text.

  alias Mutatio.{Mutant, Report, Verdict}

  @listed [:survived, :timeout, :indeterminate, :no_coverage, :invalid]

  @spec render(Report.t()) :: String.t()
  def render(report) do
    @listed
    |> Enum.map(&section(&1, Report.with_verdict(report, &1)))
    |> Enum.concat([
      summary(report),
      run_details(report),
      warnings(report.warnings),
      gate(report.gate)
    ])
    |> IO.iodata_to_binary()
  end

  defp section(_verdict, []), do: []

  defp section(verdict, results) do
    [
      label(verdict),
      " (",
      Integer.to_string(length(results)),
      "):\n",
      Enum.map(results, &entry(verdict, &1)),
      "\n"
    ]
  end

  defp heading(%{mutant: mutant, covered_by: covered}) do
    "  #{mutant.file}:#{mutant.line} #{Mutant.location(mutant)} [#{mutant.id}]\n    #{mutant.mutator_id}: #{mutant.description} (tests: #{covered})\n"
  end

  defp entry(:survived, %{mutant: mutant} = result) do
    [heading(result), diff(mutant.original, "    - "), diff(mutant.mutated, "    + ")]
  end

  defp entry(_verdict, %{detail: nil} = result), do: heading(result)

  defp entry(_verdict, %{detail: detail} = result),
    do: [heading(result), diff(String.slice(detail, 0, 200), "    ! ")]

  defp diff("", _prefix), do: []
  defp diff(text, prefix), do: text |> String.split("\n") |> Enum.map(&[prefix, &1, "\n"])

  defp summary(report) do
    [
      "Mutants: #{length(report.results)}\n",
      Enum.map(
        Verdict.buckets(),
        &"  #{String.pad_trailing(label(&1), 24)}#{Map.fetch!(report.counts, &1)}\n"
      ),
      "Score: #{score(report.score)}\n",
      "Tests: #{report.tests} (flaky rate #{Float.round(Report.flaky_rate(report) * 100, 2)}%)\n",
      "Workers: #{report.workers} (recycled #{report.recycled_workers}), seed #{report.seed}\n",
      "Time: #{seconds(report.duration_ms)} (coverage #{seconds(report.coverage_ms)})\n"
    ]
  end

  defp run_details(%Report{mode: :run}), do: []

  defp run_details(report) do
    [
      "Cache: #{report.reused} reused, #{report.executed} executed, #{report.skipped} skipped\n",
      "Coverage measured for #{report.coverage_tests} tests\n"
    ]
  end

  defp warnings([]), do: []
  defp warnings(warnings), do: ["\nWarnings:\n", Enum.map(warnings, &["  ! ", &1, "\n"])]

  defp gate(nil), do: []

  defp gate(%{status: status, failures: failures, warnings: warnings}) do
    [
      "\nGate: #{status}\n",
      Enum.map(failures, &["  x ", &1, "\n"]),
      Enum.map(warnings, &["  ! ", &1, "\n"])
    ]
  end

  defp label(verdict), do: verdict |> Atom.to_string() |> String.replace("_", " ")

  defp score(nil), do: "n/a"
  defp score(score), do: "#{score}%"

  defp seconds(ms), do: "#{Float.round(ms / 1000, 1)}s"
end
