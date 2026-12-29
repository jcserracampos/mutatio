defmodule Mutatio do
  @moduledoc """
  Mutatio is a mutation testing library for Elixir.

  It loads each mutant in memory inside long-lived worker VMs and runs only the
  ExUnit tests that cover it. Use `mix mutatio.run` from the command line.
  """

  alias Mutatio.{Config, Generator, Isolation, Planner, Report, Runner, Session, Workflow}
  alias Mutatio.Worker.Suite

  @doc "Returns the library version."
  @spec version() :: String.t()
  def version, do: :mutatio |> Application.spec(:vsn) |> to_string()

  @doc """
  Runs the mutants of the given files or directories.

  The Mix project at `:root` (default: current directory) must be compiled in
  the test environment. `:progress` receives `{:coverage, count}`,
  `{:mutants, count}` and `{:done, count, total}` events.
  """
  @spec run([String.t()], Config.t(), keyword()) :: {:ok, Report.t()} | {:error, term()}
  def run(paths, %Config{} = config, opts \\ []) do
    paths
    |> request(config, opts)
    |> execute()
  end

  @doc """
  Measures coverage of the whole project, runs every mutant in scope and writes
  the cache and the full report to the configured `cache_dir`.

  The clean suite runs twice, and tests failing either time count as flaky.
  Accepts the options of `run/3` plus `:budget` in minutes.
  """
  @spec baseline(Config.t(), keyword()) :: {:ok, Report.t()} | {:error, term()}
  def baseline(%Config{} = config, opts \\ []), do: Workflow.baseline(config, opts)

  @doc """
  Evaluates the lines changed since `ref`, plus the lines covered by edited
  test files, and applies the gate. Reads the cache without writing to it.

  Accepts the options of `baseline/2`. The budget defaults to `budget_minutes`.
  """
  @spec pull_request(String.t(), Config.t(), keyword()) :: {:ok, Report.t()} | {:error, term()}
  def pull_request(ref, %Config{} = config, opts \\ []),
    do: Workflow.pull_request(ref, config, opts)

  @doc """
  Merges JSON reports and applies the gate with the given settings. Without
  paths the report of the last baseline is used.
  """
  @spec report([Path.t()], Config.t(), keyword()) :: {:ok, Report.t()} | {:error, term()}
  def report(paths, %Config{} = config, opts \\ []), do: Workflow.report(paths, config, opts)

  defp request(paths, config, opts) do
    %{
      paths: paths,
      config: config,
      root: opts |> Keyword.get_lazy(:root, &File.cwd!/0) |> Path.expand(),
      progress: Keyword.get(opts, :progress, fn _event -> :ok end),
      started: now()
    }
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp execute(request) do
    with :ok <- Isolation.ensure_started(),
         :ok <- test_paths(request),
         {:ok, files} <- files(request),
         {:ok, generated} <- generate(files, request) do
      mutate(generated, request)
    end
  end

  @doc false
  def test_paths(%{root: root, config: config}) do
    root
    |> Suite.unmatched_paths(config.test_paths)
    |> matched_paths()
  end

  defp matched_paths([]), do: :ok
  defp matched_paths(paths), do: {:error, {:no_tests, paths}}

  @doc false
  def files(%{paths: [], config: config} = request), do: files(%{request | paths: config.paths})

  def files(%{paths: paths, root: root, config: config}) do
    paths
    |> Enum.flat_map(&expand(&1, root))
    |> Enum.uniq()
    |> Kernel.--(Enum.flat_map(config.ignore, &expand(&1, root)))
    |> Enum.sort()
    |> found(paths)
  end

  defp expand(path, root) do
    path
    |> Path.expand(root)
    |> listed()
    |> Enum.map(&Path.relative_to(&1, root))
  end

  defp listed(full), do: full |> File.dir?() |> listing(full)
  defp listing(true, full), do: Path.wildcard(Path.join(full, "**/*.ex"))
  defp listing(false, full), do: Path.wildcard(full)

  defp found([], paths), do: {:error, {:no_files, paths}}
  defp found(files, _paths), do: {:ok, files}

  @doc false
  def generate(files, request) do
    files
    |> Enum.reduce_while({:ok, []}, &generate_one(&1, &2, request))
    |> reversed()
  end

  defp reversed({:ok, acc}), do: {:ok, Enum.reverse(acc)}
  defp reversed(error), do: error

  defp generate_one(file, {:ok, acc}, %{root: root, config: config}) do
    root
    |> Path.join(file)
    |> File.read!()
    |> Generator.generate(file,
      mutators: config.mutators,
      seed: config.seed,
      literal_tables: config.literal_tables,
      ignore_log_calls: config.ignore_log_calls
    )
    |> collected(acc)
  end

  defp collected({:ok, source, mutants}, acc), do: {:cont, {:ok, [{source, mutants} | acc]}}
  defp collected(error, _acc), do: {:halt, error}

  defp mutate(generated, request) do
    request.config
    |> Runner.context(Enum.map(generated, &elem(&1, 0)), request.root)
    |> measured(Enum.flat_map(generated, &elem(&1, 1)), request)
  end

  defp measured(_context, [], request), do: {:ok, Report.new([], attrs(request, %{}))}

  defp measured(context, mutants, request) do
    context
    |> tap(fn _context -> request.progress.({:coverage, length(mutants)}) end)
    |> measure_coverage(mutants |> Enum.map(& &1.module) |> Enum.uniq())
    |> run_planned(context, mutants, request)
  end

  defp measure_coverage(context, modules),
    do: :timer.tc(fn -> Runner.coverage(context, modules) end) |> Runner.to_ms()

  defp run_planned({_ms, {:error, reason}}, _context, _mutants, _request), do: {:error, reason}

  defp run_planned({coverage_ms, {:ok, coverage, backend}}, context, mutants, request) do
    coverage
    |> Session.usable(request.config)
    |> planned(
      %{
        coverage: coverage,
        coverage_ms: coverage_ms,
        backend: backend,
        flaky: Planner.flaky(coverage, request.config)
      },
      context,
      mutants,
      request
    )
  end

  defp planned({:error, _reason} = error, _baseline, _context, _mutants, _request), do: error

  defp planned(:ok, baseline, context, mutants, request) do
    mutants
    |> Planner.plan(baseline.coverage, request.config)
    |> execute_plan(context, baseline, request)
  end

  defp execute_plan({decided, jobs}, context, baseline, %{progress: progress} = request) do
    with {:ok, results, recycled} <-
           context
           |> tap(fn _context -> progress.({:mutants, length(jobs)}) end)
           |> Runner.execute(jobs, &progress.({:done, &1, length(jobs)})) do
      decided
      |> Enum.concat(results)
      |> Report.new(attrs(request, stats(baseline, recycled)))
      |> wrap()
    end
  end

  defp wrap(report), do: {:ok, report}

  defp stats(baseline, recycled) do
    %{
      recycled_workers: recycled,
      tests: map_size(baseline.coverage.tests),
      excluded_tests: baseline.coverage.excluded,
      flaky_tests: baseline.flaky |> MapSet.to_list() |> Enum.sort(),
      coverage_backend: baseline.backend,
      coverage_ms: baseline.coverage_ms
    }
  end

  defp attrs(%{config: config, started: started}, extra) do
    Map.merge(%{seed: config.seed, workers: config.workers, duration_ms: now() - started}, extra)
  end
end
