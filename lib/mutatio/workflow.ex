defmodule Mutatio.Workflow do
  @moduledoc false

  alias Mutatio.{
    Baseline,
    Cache,
    CoverageMap,
    Fields,
    Flaky,
    Gate,
    Git,
    Planner,
    Report,
    Scope,
    Session
  }

  alias Mutatio.Report.{Decoder, JSON}

  @report "report.json"

  @doc "Where the last baseline report is kept."
  def report_path(cache_dir), do: Path.join(cache_dir, @report)

  def baseline(config, opts) do
    with {:ok, session} <-
           :baseline |> Session.new(config, opts) |> Session.inventory() |> checked_test_paths(),
         {:ok, ready} <- Session.accepted(session),
         {:ok, files} <- Mutatio.files(ready),
         {:ok, generated} <- Session.generate(ready, files),
         {:ok, measured} <- measure(ready, generated) do
      ready
      |> Session.known(generated)
      |> Map.merge(measured)
      |> Map.put(:attrs, %{
        commit: Git.head(ready.root),
        coverage_tests: map_size(measured.coverage.tests)
      })
      |> restore()
      |> build(generated)
    end
  end

  defp measure(session, generated) do
    with {:ok, measured} <-
           session
           |> tap(& &1.progress.({:coverage, length(Session.mutants(generated))}))
           |> Session.survey(nil, true) do
      measured.coverage |> Session.usable(session.config) |> health(measured)
    end
  end

  defp health(:ok, measured), do: {:ok, measured}
  defp health(error, _measured), do: error

  # A baseline always rebuilds, so an unreadable previous cache is only noted.
  defp restore(session), do: session |> Session.cache_dir() |> Cache.read() |> restored(session)

  defp restored({:ok, nil}, session), do: {session, %{}}

  # Every key includes the environment, so a changed one simply misses.
  defp restored({:ok, cache}, session), do: {session, cache.verdicts}

  defp restored({:error, _corrupt}, session),
    do: {Session.warn(session, "The previous cache was unreadable and has been replaced."), %{}}

  defp build({session, cached}, generated) do
    with {:ok, report} <- Session.evaluate(session, generated, Session.mutants(generated), cached),
         :ok <- save(session, report) do
      {:ok, report}
    end
  end

  def pull_request(ref, config, opts) do
    with {:ok, session} <-
           :pr
           |> Session.new(config, opts)
           |> Map.put(:deadline, deadline(opts[:budget] || config.budget_minutes))
           |> Session.inventory()
           |> checked_test_paths(),
         {:ok, ready} <- Session.accepted(session),
         {:ok, scoped} <- diff(ready, ref),
         {:ok, cache} <- scoped |> Session.cache_dir() |> Cache.read() do
      scoped |> source(cache, Cache.usable?(cache, scoped.inventory)) |> check()
    end
  end

  defp deadline(minutes), do: Session.now() + round(minutes * 60_000)

  defp diff(%{root: root} = session, ref) do
    with {:ok, base} <- Git.merge_base(root, ref),
         {:ok, lines} <- Git.changed_lines(root, ref),
         {:ok, files} <- Git.changed_files(root, ref),
         {:ok, in_scope} <- Mutatio.files(session) do
      {:ok, Map.merge(session, %{base: base, lines: lines, changed: files, in_scope: in_scope})}
    end
  end

  defp source(session, nil, false) do
    {Session.warn(
       session,
       "No cache found; measuring all coverage. Run mix mutatio.baseline on the base branch."
     ), nil}
  end

  defp source(session, _cache, false) do
    {Session.warn(
       session,
       "The environment or shared code changed since the cache was built; ignoring it."
     ), nil}
  end

  defp source(%{base: base} = session, %{commit: base} = cache, true), do: {session, cache}

  defp source(session, cache, true) do
    {Session.warn(
       session,
       "The cache was built at #{cache.commit || "an unknown commit"}, not at the merge base."
     ), cache}
  end

  defp touches?(session, files),
    do:
      Enum.any?(Map.keys(session.lines), &(&1 in session.in_scope)) or
        Enum.any?(files, &test_file?(&1, session.config.test_paths))

  defp test_file?(file, test_paths),
    do:
      String.ends_with?(file, "_test.exs") and
        Enum.any?(test_paths, &List.starts_with?(Path.split(file), Path.split(&1)))

  defp check({session, cache}), do: session |> touches?(session.changed) |> check(session, cache)

  defp check(false, session, cache) do
    session
    |> idle(cache)
    |> finish([], [], %{})
  end

  defp check(true, session, cache) do
    with {:ok, measured} <- cover(session, cache),
         :ok <- intact(measured.fresh, session, cache),
         :ok <- measured |> Map.fetch!(:coverage) |> Session.usable(session.config) do
      session |> idle_attrs() |> covered(measured) |> evaluate(cache)
    end
  end

  defp idle(session, nil),
    do:
      session
      |> idle_attrs()
      |> Map.merge(%{coverage: CoverageMap.new([], %{}), backend: nil, coverage_ms: 0})

  defp idle(session, cache),
    do:
      session
      |> idle_attrs()
      |> Map.merge(%{coverage: cache.coverage, backend: cache.backend, coverage_ms: 0})

  defp idle_attrs(session),
    do: %{session | attrs: %{base: session.base, commit: Git.head(session.root)}}

  defp cover(session, nil) do
    with {:ok, measured} <-
           session
           |> tap(& &1.progress.({:refresh, :all}))
           |> Session.survey(nil, false) do
      {:ok, Map.put(measured, :fresh, measured.coverage)}
    end
  end

  defp cover(session, cache),
    do: cache |> Scope.refresh(session.inventory) |> refresh(session, cache)

  defp refresh({:files, [], []} = selection, session, cache) do
    {:ok,
     refreshed(cache, session, selection, %{
       coverage: CoverageMap.new([], %{}),
       backend: cache.backend,
       coverage_ms: 0
     })}
  end

  defp refresh(selection, session, cache) do
    with {:ok, measured} <-
           session
           |> tap(& &1.progress.({:refresh, selection}))
           |> Session.survey(selection, false) do
      {:ok, refreshed(cache, session, selection, measured)}
    end
  end

  defp refreshed(cache, session, selection, measured) do
    measured
    |> Map.put(:fresh, measured.coverage)
    |> Map.put(:coverage, Scope.merge(cache, session.inventory, selection, measured.coverage))
  end

  defp intact(fresh, session, cache) do
    fresh
    |> CoverageMap.failed()
    |> unexpected(known_flaky(cache), MapSet.new(session.config.flaky, &Flaky.label/1))
    |> Enum.map(&Planner.label/1)
    |> Enum.sort()
    |> broken()
  end

  defp known_flaky(nil), do: MapSet.new()
  defp known_flaky(cache), do: cache.coverage |> CoverageMap.failed() |> MapSet.new()

  defp unexpected(failed, known, listed),
    do:
      Enum.reject(
        failed,
        &(MapSet.member?(known, &1) or MapSet.member?(listed, Planner.label(&1)))
      )

  defp broken([]), do: :ok
  defp broken(tests), do: {:error, {:broken_tests, tests}}

  defp covered(session, measured) do
    session
    |> Map.merge(measured)
    |> Map.update!(:attrs, &Map.put(&1, :coverage_tests, map_size(measured.fresh.tests)))
  end

  defp evaluate(session, cache), do: evaluate(session, cache, before(session, cache))

  defp before(session, nil),
    do: Scope.currently_covered(session.coverage, MapSet.new(session.changed))

  defp before(session, cache) do
    Scope.previously_covered(
      cache,
      session.inventory,
      MapSet.new(session.changed),
      cache.commit |> hunks(session.root)
    )
  end

  defp hunks(nil, _root), do: nil
  defp hunks(commit, root), do: root |> Git.hunks(commit) |> known_hunks()

  defp known_hunks({:ok, hunks}), do: hunks
  defp known_hunks({:error, _reason}), do: nil

  defp evaluate(session, cache, before) do
    with {:ok, generated} <- Session.generate(session, targets(session, before)) do
      finish(
        session,
        generated,
        Scope.select(generated, session.lines, before, session.coverage),
        verdicts(cache)
      )
    end
  end

  # Stale baseline entries can only be detected against every mutant.
  defp targets(%{accepted: accepted, in_scope: all}, _before) when map_size(accepted) > 0, do: all

  defp targets(session, before) do
    before
    |> Scope.covered_files(session.inventory)
    |> Enum.concat(Map.keys(session.lines))
    |> MapSet.new()
    |> only(session.in_scope)
  end

  defp only(wanted, all), do: Enum.filter(all, &MapSet.member?(wanted, &1))

  defp verdicts(nil), do: %{}
  defp verdicts(cache), do: cache.verdicts

  defp finish(%{accepted: accepted} = session, [], selected, cached)
       when map_size(accepted) > 0 do
    with {:ok, generated} <- Session.generate(session, session.in_scope) do
      conclude(session, generated, selected, cached)
    end
  end

  defp finish(session, generated, selected, cached),
    do: conclude(session, generated, selected, cached)

  defp conclude(session, generated, selected, cached) do
    session
    |> Session.known(generated)
    |> Map.put(:scopes, Map.new(selected, fn {mutant, scope} -> {mutant.id, scope} end))
    |> run_selected(Enum.map(selected, &elem(&1, 0)), generated, cached)
  end

  defp run_selected(session, mutants, generated, cached),
    do: mutants |> MapSet.new(& &1.file) |> used(generated) |> run_used(session, mutants, cached)

  defp used(files, generated),
    do: Enum.filter(generated, fn {source, _mutants} -> MapSet.member?(files, source.file) end)

  defp run_used(generated, session, mutants, cached),
    do: Session.evaluate(session, generated, mutants, cached)

  def report(paths, config, opts) do
    with {:ok, session} <- :report |> Session.new(config, opts) |> Session.accepted(),
         {:ok, reports} <- session |> inputs(paths) |> Fields.map_ok(&Decoder.read/1),
         {:ok, merged} <- Decoder.merge(reports) do
      {:ok,
       regate(merged, merged.results |> Baseline.accept(session.accepted, session.today), session)}
    end
  end

  defp inputs(session, []), do: [session |> Session.cache_dir() |> report_path()]
  defp inputs(_session, paths), do: paths

  defp regate(report, results, session) do
    Report.new(
      results,
      report
      |> Map.from_struct()
      |> Map.put(
        :gate,
        Gate.evaluate(results, session.config.gate, blockers(report.gate, session))
      )
      |> Map.update!(
        :warnings,
        &Enum.uniq(&1 ++ Flaky.warnings(session.config.flaky, session.today))
      )
    )
  end

  defp blockers(nil, session), do: Baseline.blocking(session.accepted, session.today)

  defp blockers(%{blockers: recorded}, session),
    do: Enum.uniq(recorded ++ Baseline.blocking(session.accepted, session.today))

  defp save(session, report) do
    with :ok <- session |> cache(report) |> Cache.write(Session.cache_dir(session)) do
      session |> Session.cache_dir() |> report_path() |> File.write(JSON.render(report))
    end
  end

  defp cache(session, report) do
    Cache.new(%{
      commit: report.commit,
      backend: session.backend,
      inventory: session.inventory,
      coverage: session.coverage,
      verdicts: Cache.verdicts(report.results)
    })
  end

  defp checked_test_paths({:ok, session}) do
    with :ok <- Mutatio.test_paths(session), do: {:ok, session}
  end

  defp checked_test_paths({:error, _reason} = error), do: error
end
