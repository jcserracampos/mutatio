defmodule Mutatio.Workflow do
  @moduledoc false

  alias Mutatio.{Cache, Git, Session}
  alias Mutatio.Report.JSON

  @report "report.json"

  @doc "Where the last baseline report is kept."
  def report_path(cache_dir), do: Path.join(cache_dir, @report)

  def baseline(config, opts) do
    with {:ok, session} <- :baseline |> Session.new(config, opts) |> Session.inventory(),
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
      measured.coverage |> Session.healthy?() |> health(measured)
    end
  end

  defp health(true, measured), do: {:ok, measured}
  defp health(false, _measured), do: {:error, :no_passing_tests}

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
end
