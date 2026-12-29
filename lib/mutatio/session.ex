defmodule Mutatio.Session do
  @moduledoc false
  # Shared steps of the runs that read or write the cache.

  alias Mutatio.{Cache, Inventory, Isolation, Planner, Report, Runner}

  @skipped "not run: time budget exhausted"

  def new(mode, config, opts) do
    %{
      mode: mode,
      config: config,
      opts: opts,
      paths: [],
      root: opts |> Keyword.get_lazy(:root, &File.cwd!/0) |> Path.expand(),
      progress: Keyword.get(opts, :progress, fn _event -> :ok end),
      started: now(),
      budget: Keyword.get(opts, :budget),
      warnings: [],
      attrs: %{}
    }
    |> put_deadline()
    |> tap(fn _session -> Isolation.ensure_started() end)
  end

  defp put_deadline(%{budget: nil} = session), do: Map.put(session, :deadline, nil)

  defp put_deadline(%{budget: minutes, started: started} = session),
    do: Map.put(session, :deadline, started + round(minutes * 60_000))

  def now, do: System.monotonic_time(:millisecond)

  def cache_dir(%{root: root, config: config}), do: Path.expand(config.cache_dir, root)

  def inventory(%{root: root, config: config, opts: opts} = session),
    do: root |> Inventory.new(config, opts[:compile_path]) |> inventoried(session)

  defp inventoried(%Inventory{modules: modules}, _session) when map_size(modules) == 0,
    do: {:error, :no_compiled_modules}

  defp inventoried(inventory, session), do: {:ok, Map.put(session, :inventory, inventory)}

  def generate(session, files), do: Mutatio.generate(files, session)

  def mutants(generated), do: Enum.flat_map(generated, &elem(&1, 1))

  def warn(session, warning), do: %{session | warnings: session.warnings ++ [warning]}

  @doc "Measures coverage of every project module."
  def survey(session, only, verify?) do
    :timer.tc(fn ->
      session.config
      |> Runner.context([], session.root)
      |> Runner.survey(Map.keys(session.inventory.modules), only, verify?)
    end)
    |> Runner.to_ms()
    |> surveyed()
  end

  defp surveyed({_ms, {:error, reason}}), do: {:error, reason}

  defp surveyed({ms, {:ok, coverage, backend}}),
    do: {:ok, %{coverage: coverage, backend: backend, coverage_ms: ms}}

  def healthy?(coverage),
    do: Enum.any?(coverage.tests, fn {_id, test} -> test.outcome == :passed end)

  @doc "Runs `mutants` against the coverage in `session`, reusing cached kills."
  def evaluate(%{config: config, coverage: coverage} = session, generated, mutants, cached) do
    mutants
    |> Planner.plan(coverage, config)
    |> reuse(cached, Cache.keys(session.inventory, coverage))
    |> execute(session, context(session, generated))
  end

  defp reuse({decided, jobs}, cached, keys) do
    cached |> Cache.split(jobs, keys) |> tupled(decided)
  end

  defp tupled({reused, jobs}, decided), do: {decided ++ reused, length(reused), jobs}

  defp context(session, generated),
    do:
      session.config
      |> Runner.context(Enum.map(generated, &elem(&1, 0)), session.root)
      |> Map.put(:deadline, session.deadline)

  defp execute({decided, reused, jobs}, %{progress: progress} = session, context) do
    with {:ok, results, recycled} <-
           context
           |> tap(fn _context -> progress.({:mutants, length(jobs)}) end)
           |> Runner.execute(jobs, &progress.({:done, &1, length(jobs)})) do
      report(session, decided ++ results ++ skipped(jobs, results), %{
        reused: reused,
        executed: length(results),
        skipped: length(jobs) - length(results),
        recycled_workers: recycled
      })
    end
  end

  defp skipped(jobs, results) when length(jobs) == length(results), do: []

  defp skipped(jobs, results) do
    results
    |> MapSet.new(& &1.key)
    |> pending(jobs)
    |> Enum.map(&skip/1)
  end

  defp pending(done, jobs), do: Enum.reject(jobs, &finished?(&1, done))

  defp finished?({_mutant, job}, done), do: MapSet.member?(done, job.key)

  defp skip({mutant, job}), do: Planner.decided(mutant, :indeterminate, @skipped, job.covered_by)

  defp report(session, results, stats),
    do:
      {:ok,
       Report.new(results, session |> attrs() |> Map.merge(stats) |> Map.merge(session.attrs))}

  defp attrs(%{config: config, coverage: coverage} = session) do
    %{
      mode: session.mode,
      seed: config.seed,
      workers: config.workers,
      tests: map_size(coverage.tests),
      excluded_tests: coverage.excluded,
      flaky_tests: coverage |> Planner.flaky(config) |> Enum.sort(),
      coverage_backend: session.backend,
      coverage_ms: session.coverage_ms,
      duration_ms: now() - session.started,
      warnings: session.warnings
    }
  end
end
