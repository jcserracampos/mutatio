defmodule Mutatio.CLI do
  @moduledoc false

  alias Mix.Tasks.Mutatio.Run
  alias Mutatio.{Config, Gate}
  alias Mutatio.Report.{JSON, Terminal}

  @connection_errors [
    "too many clients",
    "too_many_connections",
    "remaining connection slots",
    "connection not available"
  ]

  @common [
    workers: :integer,
    seed: :integer,
    format: :string,
    output: :string,
    config: :string,
    mutators: :string,
    test_paths: :string,
    literal_tables: :string,
    recycle_every: :integer
  ]

  @doc "Runs a Mix task body and exits with the matching status."
  def invoke(task, argv, extra, fun) do
    argv
    |> OptionParser.parse(strict: @common ++ extra ++ [budget: :float])
    |> start([:budget | Keyword.keys(extra)], fun)
    |> finish(task)
  end

  @doc "Options forwarded from a Mix task to the run."
  def run_options(options) do
    [
      progress: &Run.notify/1,
      compile_path: Mix.Project.compile_path(),
      budget: options[:budget]
    ]
  end

  def no_args([]), do: :ok
  def no_args(args), do: {:error, {:unexpected_arguments, args}}

  defp start({options, args, []}, own, fun) do
    with :ok <- require_test_env(Mix.env()),
         :ok <- check_budget(options[:budget]),
         _compiled <- Mix.Task.run("compile"),
         {:ok, overrides} <- options |> Keyword.drop(own) |> Run.parse_options(),
         {:ok, config} <- Config.load(options[:config], overrides),
         {:ok, report} <- fun.(config, options, args),
         :ok <- emit(report, config) do
      status(report)
    end
  end

  defp start({_options, _args, invalid}, _own, _fun), do: {:error, {:invalid_options, invalid}}

  defp require_test_env(:test), do: :ok
  defp require_test_env(env), do: {:error, {:wrong_env, env}}

  defp check_budget(nil), do: :ok
  defp check_budget(minutes) when minutes > 0, do: :ok
  defp check_budget(minutes), do: {:error, {:invalid_option, :budget, minutes}}

  defp status(%{gate: %Gate{status: :failed}}), do: :failed
  defp status(%{skipped: 0}), do: :ok
  defp status(%{skipped: skipped}), do: {:incomplete, skipped}

  defp emit(report, %Config{format: :terminal, output: output}),
    do: report |> Terminal.render() |> write(output)

  defp emit(report, %Config{format: :json, output: output}),
    do: report |> JSON.render() |> write(output)

  defp write(text, nil), do: IO.write(text)

  defp write(text, path) do
    with :ok <- path |> Path.dirname() |> File.mkdir_p() do
      File.write(path, text)
    end
  end

  defp finish(:ok, _task), do: :ok
  defp finish(:failed, _task), do: exit_code(:ok, 1)

  defp finish({:incomplete, skipped}, _task),
    do:
      :stderr
      |> IO.puts("#{skipped} mutants were not run within the time budget.")
      |> exit_code(2)

  defp finish({:error, reason}, task),
    do: :stderr |> IO.puts(message(reason, task)) |> exit_code(2)

  defp exit_code(:ok, code), do: exit({:shutdown, code})

  @doc false
  def message({:wrong_env, env}, task),
    do: "#{task} must run in the test environment (got #{env}). Use MIX_ENV=test mix #{task}."

  def message({:worker_boot_failed, index, {:error, {:exited, status, output}}}, _task) do
    "Worker #{index} failed to boot (status #{status}):
#{output}" <> connection_hint(output)
  end

  def message({:worker_boot_failed, index, {:error, :timeout}}, _task) do
    "Worker #{index} failed to boot: it did not become ready before boot_timeout_ms."
  end

  def message({:worker_boot_failed, index, reason}, _task) do
    "Worker #{index} failed to boot: #{inspect(reason)}"
  end

  def message({:coverage_failed, {:exited, status, output}}, _task) do
    "Coverage collection failed (status #{status}):\n#{output}"
  end

  def message({:no_tests, paths}, _task),
    do: "These test_paths entries match no test file: #{Enum.join(paths, ", ")}."

  def message(:no_passing_tests, _task), do: "No test passed on the original code."

  def message({:unhealthy_suite, failed, total}, _task) do
    "#{failed} of #{total} tests fail or are flaky on the original code, more than " <>
      "max_unhealthy_share allows. Fix the suite, check that the test helper is loaded " <>
      "(see test_paths and test_helper), or raise max_unhealthy_share."
  end

  def message({:corrupt_cache, dir}, _task),
    do: "The cache in #{dir} is corrupt. Remove it or run mix mutatio.baseline again."

  def message({:git_failed, args, output}, _task),
    do: "git #{Enum.join(args, " ")} failed. #{output}"

  def message(:missing_since, _task), do: "Pass the base ref with --since <ref>."

  def message({:broken_tests, tests}, _task),
    do: Enum.join(["These tests fail on the original code:" | tests], "\n  ")

  def message({:unreadable_report, path, reason}, _task),
    do: "Cannot read report #{path}: #{reason}"

  def message({:invalid_report, path, reason}, _task), do: "Invalid report #{path}: #{reason}"
  def message(reason, task), do: "#{task} failed: #{inspect(reason)}"

  defp connection_hint(output) do
    output |> String.contains?(@connection_errors) |> connection_hint(output)
  end

  defp connection_hint(true, _output) do
    "
The database refused or delayed connections. Reduce workers, lower the pool size " <>
      "of each repository, or raise max_connections on the database."
  end

  defp connection_hint(false, _output), do: ""
end
