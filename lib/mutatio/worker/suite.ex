defmodule Mutatio.Worker.Suite do
  @moduledoc false

  alias Mutatio.Coverage.{Backend, Barrier, Formatter}
  alias Mutatio.SuiteEvent
  alias Mutatio.Worker.Collector

  @type selection :: {module(), atom()}

  @doc "Loads the test helper and test files. Returns the test modules and project filters."
  @spec load([String.t()], String.t() | nil) :: %{
          modules: [module()],
          exclude: list(),
          include: list(),
          timeout: timeout()
        }
  def load(test_paths, test_helper \\ nil) do
    test_paths
    |> tap(fn _paths -> ExUnit.start(autorun: false) end)
    |> helpers(test_helper)
    |> Enum.each(&Code.require_file/1)
    |> loaded(filters())
    |> load_modules(test_paths)
  end

  @doc """
  Helper files to load: the configured one, or for each test path the closest
  `test_helper.exs` in the path or one of its parents, up to the project root.
  """
  @spec helpers([String.t()], String.t() | nil) :: [String.t()]
  def helpers(_test_paths, helper) when is_binary(helper) do
    helper |> File.exists?() |> existing_helper(helper)
  end

  def helpers(test_paths, nil) do
    test_paths
    |> Enum.flat_map(&nearest_helper(Path.expand(&1), File.cwd!()))
    |> Enum.uniq()
  end

  defp existing_helper(true, helper), do: [helper]
  defp existing_helper(false, helper), do: raise("test helper #{helper} does not exist")

  defp nearest_helper(path, root) do
    path |> File.regular?() |> helper_dir(path) |> nearest_helper_dir(root)
  end

  defp helper_dir(true, path), do: Path.dirname(path)
  defp helper_dir(false, path), do: path

  defp nearest_helper_dir(dir, root) do
    dir
    |> Path.join("test_helper.exs")
    |> File.exists?()
    |> found_helper(dir, root)
  end

  defp found_helper(true, dir, _root), do: [Path.join(dir, "test_helper.exs")]
  defp found_helper(false, root, root), do: []

  defp found_helper(false, dir, root) do
    dir |> Path.dirname() |> within(dir, root) |> nearest_parent(root)
  end

  defp within(parent, dir, _root) when parent == dir, do: nil
  defp within(parent, _dir, root), do: parent |> String.starts_with?(root) |> keep(parent)

  defp keep(true, parent), do: parent
  defp keep(false, _parent), do: nil

  defp nearest_parent(nil, _root), do: []
  defp nearest_parent(parent, root), do: nearest_helper(parent, root)

  defp filters do
    ExUnit.configuration() |> Map.new() |> Map.take([:exclude, :include, :timeout])
  end

  defp loaded(:ok, filters), do: filters

  defp load_modules(filters, test_paths) do
    test_paths
    |> Enum.flat_map(&test_files/1)
    |> Enum.uniq()
    |> Kernel.ParallelCompiler.require(return_diagnostics: true)
    |> compiled()
    |> drain(filters)
  end

  @doc "Test files selected by one test path, which may be a directory or a test file."
  @spec test_files(String.t()) :: [String.t()]
  def test_files(path) do
    path |> File.dir?() |> listed(path)
  end

  defp listed(true, dir), do: Path.wildcard(Path.join(dir, "**/*_test.exs"))

  defp listed(false, path),
    do: path |> String.ends_with?("_test.exs") |> test_file(path)

  defp test_file(true, path), do: path |> File.regular?() |> existing(path)
  defp test_file(false, _path), do: []

  defp existing(true, path), do: [path]
  defp existing(false, _path), do: []

  @doc "Test paths that select no test file, relative to `root`."
  @spec unmatched_paths(String.t(), [String.t()]) :: [String.t()]
  def unmatched_paths(root, test_paths) do
    Enum.filter(test_paths, &(root |> Path.join(&1) |> test_files() == []))
  end

  defp compiled({:ok, modules, _diagnostics}),
    do: Enum.filter(modules, &function_exported?(&1, :__ex_unit__, 1))

  defp compiled({:error, errors, _diagnostics}),
    do: raise("cannot load tests: #{inspect(errors, limit: 5)}")

  defp drain(modules, filters) do
    filters
    |> Map.put(:modules, Enum.sort(modules))
    |> tap(fn _suite -> ExUnit.configure(formatters: [], exclude: [:test], include: []) end)
    |> tap(fn _suite -> ExUnit.run() end)
  end

  @doc "Runs the whole suite serially recording coverage."
  @spec coverage(map(), [module()], non_neg_integer(), list(), atom()) ::
          {:ok, map()} | {:error, term()}
  def coverage(suite, modules, seed, exclude_tags, backend) do
    with {:ok, original} <- Barrier.install() do
      suite
      |> record(Backend.resolve(backend), modules, seed, exclude_tags)
      |> tap(fn _coverage -> Barrier.remove(original) end)
      |> wrap()
    end
  end

  @doc """
  Records coverage over the modules of a whole project, optionally for a
  selection of tests. `{:files, files, ids}` runs every test in `files` plus
  the listed tests; `nil` runs everything.
  """
  @spec survey(map(), [module()], map(), term()) :: {:ok, map()} | {:error, term()}
  def survey(suite, modules, %{seed: seed, exclude: exclude, backend: backend}, only) do
    with {:ok, original} <- Barrier.install() do
      suite
      |> Map.put(:only, selection(suite, only))
      |> survey(Backend.resolve(backend), modules, seed, exclude)
      |> tap(fn _coverage -> Barrier.remove(original) end)
      |> wrap()
    end
  end

  defp survey(suite, backend, modules, seed, exclude),
    do: recorded(:ok, suite, backend, Backend.instrument_all(backend, modules), seed, exclude)

  defp selection(_suite, nil), do: nil

  defp selection(suite, {:files, files, ids}) do
    for module <- suite.modules,
        test <- test_cases(module),
        SuiteEvent.relative(SuiteEvent.summarize(test)).file in files,
        into: MapSet.new(ids),
        do: {module, test.name}
  end

  defp test_cases(module), do: module.__ex_unit__().tests

  defp wrap(value), do: {:ok, value}

  defp record(suite, backend, modules, seed, exclude_tags) do
    backend
    |> Backend.instrument(modules)
    |> recorded(suite, backend, modules, seed, exclude_tags)
  end

  defp recorded(:ok, suite, backend, modules, seed, exclude_tags) do
    %{
      backend: backend,
      lines: Map.new(modules, &{&1, backend |> Backend.lines(&1) |> Enum.uniq() |> Enum.sort()}),
      records: run_recorded(suite, backend, modules, seed, exclude_tags)
    }
  end

  defp run_recorded(suite, backend, modules, seed, exclude_tags) do
    suite.modules
    |> chosen(Map.get(suite, :only))
    |> tap(fn _modules ->
      ExUnit.configure(
        formatters: [Formatter],
        mutatio_coverage: {backend, modules, self()},
        exclude: suite.exclude ++ exclude_tags,
        include: suite.include,
        only_test_ids: Map.get(suite, :only),
        max_cases: 1,
        max_failures: :infinity,
        repeat_until_failure: 0,
        timeout: suite.timeout,
        seed: seed
      )
    end)
    |> run_modules()
    |> collect(:mutatio_test, [])
    |> Enum.map(fn {summary, hits} -> {SuiteEvent.relative(summary), hits} end)
  end

  defp chosen(modules, nil), do: modules

  defp chosen(modules, only) do
    only |> MapSet.new(&elem(&1, 0)) |> keep_modules(modules)
  end

  defp keep_modules(wanted, modules), do: Enum.filter(modules, &MapSet.member?(wanted, &1))

  # ExUnit.run([]) would wait for nothing new; an empty selection is a no-op.
  defp run_modules([]), do: %{total: 0}
  defp run_modules(modules), do: ExUnit.run(modules)

  @doc "Runs the selected tests and returns one summary per executed test."
  @spec run([selection()], non_neg_integer(), pos_integer() | :infinity) :: [map()]
  def run(selection, seed, max_failures) do
    selection
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> tap(fn _modules -> select(selection, seed, max_failures) end)
    |> run_modules()
    |> collect(:mutatio_result, [])
  end

  defp select(selection, seed, max_failures) do
    ExUnit.configure(
      formatters: [Collector],
      mutatio_sink: self(),
      exclude: [:test],
      include: Enum.map(selection, fn {_module, name} -> {:test, name} end),
      only_test_ids: MapSet.new(selection),
      max_cases: 1,
      max_failures: max_failures,
      seed: seed
    )
  end

  defp collect(tag_source, tag, acc) do
    receive do
      {^tag, summary, hits} when tag == :mutatio_test ->
        collect(tag_source, tag, [{summary, hits} | acc])

      {^tag, summary} when tag == :mutatio_result ->
        collect(tag_source, tag, [summary | acc])
    after
      0 -> acc
    end
  end
end
