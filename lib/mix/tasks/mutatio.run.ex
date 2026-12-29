defmodule Mix.Tasks.Mutatio.Run do
  @shortdoc "Runs mutation testing on the given files"

  @moduledoc """
  Runs mutation testing on the given files or directories.

      MIX_ENV=test mix mutatio.run lib/my_app/pricing.ex

  Without arguments every file under the configured `paths` is used.

  ## Options

    * `--workers N` - number of worker VMs (default: number of schedulers)
    * `--seed N` - fixed seed of the run (default: 0)
    * `--format terminal|json` - output format
    * `--output PATH` - write the report to a file
    * `--config PATH` - configuration file (default: `.mutatio.exs`)
    * `--mutators LIST` - comma separated mutator ids or `core`
    * `--test-paths LIST` - comma separated directories with tests
    * `--literal-tables all|sample|none` - how literal tables are sampled
    * `--recycle-every K` - recycle each worker after K mutants

  Exits with 0 when the run was scored and 2 when it could not be.
  """

  use Mix.Task

  alias Mutatio.Config
  alias Mutatio.Report.{JSON, Terminal}

  @switches [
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

  @formats %{"terminal" => :terminal, "json" => :json}
  @tables %{"all" => :all, "sample" => :sample, "none" => :none}

  @impl Mix.Task
  def run(argv) do
    argv
    |> OptionParser.parse(strict: @switches)
    |> invoke()
    |> finish()
  end

  @doc false
  def parse_options(options) do
    options
    |> Keyword.delete(:config)
    |> Enum.reduce_while({:ok, []}, &convert/2)
  end

  defp convert({:format, value}, {:ok, acc}),
    do: choice(:format, Map.get(@formats, value), value, acc)

  defp convert({:literal_tables, value}, {:ok, acc}),
    do: choice(:literal_tables, Map.get(@tables, value), value, acc)

  defp convert({:test_paths, value}, {:ok, acc}),
    do: {:cont, {:ok, [{:test_paths, split(value)} | acc]}}

  defp convert({:mutators, value}, {:ok, acc}),
    do: {:cont, {:ok, [{:mutators, value |> split() |> Enum.map(&String.to_atom/1)} | acc]}}

  defp convert(option, {:ok, acc}), do: {:cont, {:ok, [option | acc]}}

  defp choice(key, nil, value, _acc), do: {:halt, {:error, {:invalid_option, key, value}}}
  defp choice(key, atom, _value, acc), do: {:cont, {:ok, [{key, atom} | acc]}}

  defp split(value), do: String.split(value, ",", trim: true)

  defp invoke({options, paths, []}) do
    with :ok <- require_test_env(Mix.env()),
         _compiled <- Mix.Task.run("compile"),
         {:ok, overrides} <- parse_options(options),
         {:ok, config} <- Config.load(options[:config], overrides),
         {:ok, report} <- Mutatio.run(paths, config, progress: &progress/1) do
      emit(report, config)
    end
  end

  defp invoke({_options, _paths, invalid}), do: {:error, {:invalid_options, invalid}}

  defp require_test_env(:test), do: :ok
  defp require_test_env(env), do: {:error, {:wrong_env, env}}

  @doc false
  def notify(event), do: progress(event)

  defp progress({:coverage, count}),
    do: log("Collecting per-test coverage for #{count} mutants...")

  defp progress({:refresh, :all}), do: log("Collecting coverage of the whole suite...")

  defp progress({:refresh, {:files, files, ids}}),
    do: log("Refreshing coverage of #{length(ids)} tests and #{length(files)} test files...")

  defp progress({:mutants, count}), do: log("Running #{count} mutants...")

  defp progress({:done, done, total}) when rem(done, 25) == 0 or done == total,
    do: log("  #{done}/#{total}")

  defp progress(_event), do: :ok

  defp log(message), do: IO.puts(:stderr, message)

  defp emit(report, %Config{format: format, output: output}) do
    format |> render(report) |> IO.iodata_to_binary() |> write(output)
  end

  defp render(:terminal, report), do: Terminal.render(report)
  defp render(:json, report), do: JSON.render(report)

  defp write(text, nil), do: IO.write(text)

  defp write(text, path) do
    with :ok <- path |> Path.dirname() |> File.mkdir_p() do
      File.write(path, text)
    end
  end

  defp finish(:ok), do: :ok

  defp finish({:error, reason}) do
    reason |> message() |> log() |> abort()
  end

  defp abort(:ok), do: exit({:shutdown, 2})

  @doc false
  def message({:wrong_env, env}) do
    "mutatio.run must run in the test environment (got #{env}). Use MIX_ENV=test mix mutatio.run or add \"mutatio.run\": :test to preferred_envs in mix.exs."
  end

  def message({:worker_boot_failed, {:error, {:exited, status, output}}}) do
    "A worker failed to boot (status #{status}):\n#{output}"
  end

  def message({:coverage_failed, {:exited, status, output}}) do
    "Coverage collection failed (status #{status}):\n#{output}"
  end

  def message(:no_passing_tests), do: "No test passed on the original code."

  def message({:no_tests, _paths} = reason), do: Mutatio.CLI.message(reason, "mutatio.run")

  def message({:unhealthy_suite, _failed, _total} = reason),
    do: Mutatio.CLI.message(reason, "mutatio.run")

  def message(reason), do: "mutatio.run failed: #{inspect(reason)}"
end
