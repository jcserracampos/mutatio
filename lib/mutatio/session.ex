defmodule Mutatio.Session do
  @moduledoc false
  # Shared steps of the runs that read or write the cache.

  alias Mutatio.{
    Baseline,
    Cache,
    Config,
    CoverageMap,
    Flaky,
    Gate,
    Inventory,
    Isolation,
    Planner,
    Report,
    Runner
  }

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
      attrs: %{},
      accepted: %{},
      scopes: %{},
      known: MapSet.new(),
      today: Keyword.get_lazy(opts, :today, &Date.utc_today/0)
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

  def accepted(%{config: config, root: root} = session),
    do: config |> Config.baseline_file(root) |> accepted(session)

  defp accepted({path, required?}, session) do
    with {:ok, entries} <- Baseline.load(path, required?) do
      {:ok, %{session | accepted: entries}}
    end
  end

  def known(session, generated),
    do: %{session | known: generated |> mutants() |> MapSet.new(& &1.id)}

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

  @doc """
  Checks that the original suite is usable: at least one test passes and the
  share of tests failing or flaky on the original code stays within
  `max_unhealthy_share`.
  """
  def usable(coverage, %Config{} = config) do
    coverage
    |> healthy?()
    |> usable(coverage, config)
  end

  defp usable(false, _coverage, _config), do: {:error, :no_passing_tests}

  defp usable(true, coverage, config) do
    coverage
    |> CoverageMap.failed()
    |> length()
    |> unhealthy(map_size(coverage.tests), config.max_unhealthy_share)
  end

  defp unhealthy(failed, total, share) when failed > total * share,
    do: {:error, {:unhealthy_suite, failed, total}}

  defp unhealthy(_failed, _total, _share), do: :ok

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

  defp report(session, results, stats) do
    results
    |> Enum.map(&scoped(&1, session.scopes))
    |> Baseline.accept(session.accepted, session.today)
    |> gated(Map.merge(Map.merge(attrs(session), stats), session.attrs), session)
    |> wrapped()
  end

  defp scoped(result, scopes),
    do: Map.put(result, :scope, Map.get(scopes, result.mutant.id, :changed))

  defp wrapped(report), do: {:ok, report}

  defp gated(results, attrs, %{mode: :pr} = session) do
    Report.new(
      results,
      Map.put(
        attrs,
        :gate,
        Gate.evaluate(
          results,
          session.config.gate,
          Baseline.blocking(session.accepted, session.today)
        )
      )
    )
  end

  defp gated(results, attrs, session) do
    Report.new(results, %{
      attrs
      | warnings: attrs.warnings ++ Baseline.blocking(session.accepted, session.today)
    })
  end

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
      warnings:
        session.warnings ++
          Baseline.warnings(session.accepted, session.known, session.today) ++
          Flaky.warnings(config.flaky, session.today)
    }
  end
end
