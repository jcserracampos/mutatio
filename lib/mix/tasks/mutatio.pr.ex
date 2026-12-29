defmodule Mix.Tasks.Mutatio.Pr do
  @shortdoc "Runs mutation testing on the changes since a git ref"

  @moduledoc """
  Runs mutation testing on the committed changes since a git ref.

      MIX_ENV=test mix mutatio.pr --since origin/main

  `--since` is required. Lines changed in `git diff --unified=0 <ref>...HEAD`
  are mutated. When a test file changed, the lines its tests covered before are
  mutated too. The cache written by `mix mutatio.baseline` is read but never
  modified.

  Accepts the options of `mix mutatio.run` and `--budget MINUTES` (default:
  `budget_minutes`, 10).

  Exits with 0 when the gate passes, 1 when it fails and 2 when the run could
  not be scored.
  """

  use Mix.Task

  alias Elixir.Mutatio, as: Core
  alias Mutatio.CLI

  @impl Mix.Task
  def run(argv), do: CLI.invoke("mutatio.pr", argv, [since: :string], &check/3)

  defp check(config, options, args) do
    with :ok <- CLI.no_args(args),
         {:ok, ref} <- since(options[:since]) do
      Core.pull_request(ref, config, CLI.run_options(options))
    end
  end

  defp since(nil), do: {:error, :missing_since}
  defp since(ref), do: {:ok, ref}
end
