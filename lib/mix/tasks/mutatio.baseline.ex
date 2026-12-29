defmodule Mix.Tasks.Mutatio.Baseline do
  @shortdoc "Builds the mutation cache and a full report"

  @moduledoc """
  Measures per-test coverage of the whole project, runs every mutant in scope
  and stores the result in `cache_dir`.

      MIX_ENV=test mix mutatio.baseline

  Run it on the default branch. It is the only task that writes the cache, and
  it also saves the full report as `report.json` inside that directory. The
  clean suite runs twice; tests failing either time are treated as flaky.
  Kills cached by a previous baseline are reused.

  Accepts the options of `mix mutatio.run` and `--budget MINUTES` (unlimited by
  default). Exits with 0 on success and 2 when the run could not complete.
  """

  use Mix.Task

  alias Elixir.Mutatio, as: Core
  alias Mutatio.CLI

  @impl Mix.Task
  def run(argv), do: CLI.invoke("mutatio.baseline", argv, [], &build/3)

  defp build(config, options, args) do
    with :ok <- CLI.no_args(args), do: Core.baseline(config, CLI.run_options(options))
  end
end
