defmodule Mix.Tasks.Mutatio.Report do
  @shortdoc "Merges JSON reports and applies the gate"

  @moduledoc """
  Merges one or more JSON reports, renders the result and applies the gate.

      MIX_ENV=test mix mutatio.report part1.json part2.json

  Without paths it reads `report.json` from `cache_dir`. The gate and accepted
  survivors of the current configuration are applied.

  Accepts `--format`, `--output` and `--config`. Uses the exit codes of
  `mix mutatio.pr`.
  """

  use Mix.Task

  alias Elixir.Mutatio, as: Core
  alias Mutatio.CLI

  @impl Mix.Task
  def run(argv), do: CLI.invoke("mutatio.report", argv, [], &render/3)

  defp render(config, _options, paths), do: Core.report(paths, config)
end
