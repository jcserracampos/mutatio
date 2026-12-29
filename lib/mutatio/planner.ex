defmodule Mutatio.Planner do
  @moduledoc false

  alias Mutatio.{Config, CoverageMap, Flaky, Mutant}

  @first_stage 5

  @doc "Splits mutants into those decided without running and jobs to run."
  @spec plan([Mutant.t()], CoverageMap.t(), Config.t()) :: {[map()], [{Mutant.t(), map()}]}
  def plan(mutants, coverage, config),
    do: plan(mutants, coverage, config, flaky(coverage, config))

  defp plan(mutants, coverage, config, flaky) do
    mutants
    |> Enum.map(&plan_one(&1, coverage, config, flaky))
    |> Enum.split_with(&is_map/1)
    |> expensive_first()
  end

  @spec flaky(CoverageMap.t(), Config.t()) :: MapSet.t()
  def flaky(coverage, config) do
    coverage
    |> CoverageMap.failed()
    |> Enum.concat(listed_flaky(coverage, config.flaky))
    |> MapSet.new()
  end

  defp listed_flaky(_coverage, []), do: []

  defp listed_flaky(%CoverageMap{tests: tests}, listed) do
    listed |> MapSet.new(&Flaky.label/1) |> matching(tests)
  end

  defp matching(labels, tests) do
    for id <- Map.keys(tests), MapSet.member?(labels, label(id)), do: id
  end

  @spec label({module(), atom()} | String.t()) :: String.t()
  def label({module, name}), do: "#{inspect(module)} #{name}"
  def label(text) when is_binary(text), do: text

  defp expensive_first({decided, jobs}),
    do: {decided, Enum.sort_by(jobs, fn {_mutant, job} -> -job.duration_us end)}

  defp plan_one(mutant, coverage, config, flaky) do
    coverage
    |> CoverageMap.covering(mutant)
    |> decide(mutant, coverage, config, flaky)
  end

  defp decide([], mutant, _coverage, _config, _flaky), do: decided(mutant, :no_coverage, nil, 0)

  defp decide(ids, mutant, coverage, config, flaky) do
    ids
    |> Enum.reject(&MapSet.member?(flaky, &1))
    |> job(mutant, coverage, config, length(ids))
  end

  defp job([], mutant, _coverage, _config, covered) do
    decided(mutant, :indeterminate, "covered only by flaky tests", covered)
  end

  defp job(ids, mutant, coverage, config, covered) do
    {mutant,
     build_job(ids, CoverageMap.duration_us(coverage, ids), mutant, coverage, config, covered)}
  end

  defp build_job(ids, duration_us, mutant, coverage, config, covered) do
    %{
      seed: config.seed,
      stages: stages(ids, mutant, coverage),
      duration_us: duration_us,
      timeout_ms: Config.timeout_ms(config, duration_us),
      compile_timeout_ms: config.compile_timeout_ms,
      confirm_kills: config.confirm_kills,
      covered_by: covered
    }
  end

  @doc false
  def stages(ids, %Mutant{file: file}, %CoverageMap{tests: tests}) do
    ids
    |> Enum.sort_by(&rank(Map.fetch!(tests, &1), Path.basename(file, ".ex") <> "_test.exs"))
    |> Enum.split(@first_stage)
    |> Tuple.to_list()
    |> Enum.reject(&(&1 == []))
  end

  defp rank(%{file: file, duration_us: duration, id: id}, expected) do
    {Path.basename(file) != expected, duration, id}
  end

  @spec decided(Mutant.t(), atom(), String.t() | nil, non_neg_integer()) :: map()
  def decided(mutant, verdict, detail, covered) do
    %{
      mutant: mutant,
      verdict: verdict,
      killer: nil,
      detail: detail,
      covered_by: covered,
      duration_ms: 0
    }
  end
end
