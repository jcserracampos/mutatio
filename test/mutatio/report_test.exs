defmodule Mutatio.ReportTest do
  use ExUnit.Case, async: true

  import Mutatio.Builders

  alias Mix.Tasks.Mutatio.Report, as: ReportTask
  alias Mutatio.{CLI, Gate, Planner}
  alias Mutatio.Report
  alias Mutatio.Report.{Decoder, JSON, Terminal}

  @moduletag :tmp_dir

  describe "Decoder.read/1" do
    test "round trips a report", %{tmp_dir: dir} do
      assert {:ok, decoded} =
               dir
               |> save("a", report(["a", "b"], :killed, gate: Gate.new(["x"], ["w"], ["x"])))
               |> Decoder.read()

      assert decoded |> encoded() ==
               dir |> Path.join("a") |> File.read!() |> Elixir.JSON.decode!()

      assert Terminal.render(%{
               decoded
               | results: Enum.map(decoded.results, &%{&1 | verdict: :survived})
             }) =~ "Sample.f/1#0"
    end

    test "rejects bad input", %{tmp_dir: dir} do
      assert {:error, {:unreadable_report, _path, :enoent}} = Decoder.read(Path.join(dir, "none"))
    end

    test "rejects invalid content", %{tmp_dir: dir} do
      assert invalid(dir, "{") == "invalid JSON"
      assert invalid(dir, "{}") == "not a report"
      assert altered(dir, &Map.put(&1, "schema_version", 9)) =~ "unsupported"
      assert altered(dir, &put_in(&1, ["summary", "seed"], "x")) =~ "integer"
      assert altered(dir, &put_in(&1, ["summary", "mode"], "x")) =~ "unknown"
      assert altered(dir, &Map.put(&1, "mutants", [1])) =~ "object"
      assert altered(dir, &Map.put(&1, "gate", 1)) =~ "gate"
      assert altered(dir, &Map.put(&1, "warnings", 1)) =~ "list"
      assert altered(dir, &Map.put(&1, "warnings", [1])) =~ "string"
    end
  end

  describe "Decoder.merge/1" do
    test "combines parts" do
      assert {:ok,
              %{
                counts: %{killed: 1, survived: 2},
                score: 33.33,
                executed: 3,
                tests: 4,
                gate: %Gate{status: :failed}
              }} =
               Decoder.merge([
                 report(["a"], :killed, executed: 1, gate: Gate.new([], [], [])),
                 report(["b", "c"], :survived, executed: 2, gate: Gate.new(["x"], [], []))
               ])

      assert {:ok, %{gate: nil}} = Decoder.merge([report(["a"], :killed), report(["b"], :killed)])
    end

    test "refuses inconsistent parts" do
      assert {:error, :overlapping_reports} =
               Decoder.merge([report(["a"], :killed), report(["a"], :killed)])

      assert {:error, :reports_from_different_runs} =
               Decoder.merge([report(["a"], :killed), report(["b"], :killed, commit: "other")])
    end
  end

  describe "Mutatio.report/3" do
    test "gates merged reports", %{tmp_dir: dir} do
      assert {:ok, %{gate: %Gate{status: :failed}}} =
               Mutatio.report(
                 [
                   save(dir, "a", report(["a"], :killed)),
                   save(dir, "b", report(["b"], :survived))
                 ],
                 config(),
                 root: dir
               )
    end

    test "applies the current settings to the saved baseline", %{tmp_dir: dir} do
      assert {:ok, %{counts: %{accepted: 1}, gate: %Gate{status: :passed}}} =
               dir
               |> tap(&save(&1, "_build/mutatio_cache/report.json", report(["a"], :survived)))
               |> tap(&accept/1)
               |> load(config())
    end

    test "keeps recorded blockers", %{tmp_dir: dir} do
      assert {:ok, %{gate: %Gate{failures: ["old"]}}} =
               dir
               |> tap(
                 &save(
                   &1,
                   "_build/mutatio_cache/report.json",
                   report(["a"], :killed, gate: Gate.new(["old"], [], ["old"]))
                 )
               )
               |> load(config())
    end
  end

  describe "mix mutatio.report" do
    test "exits with the gate status", %{tmp_dir: dir} do
      assert :normal = run_task([save(dir, "a", report(["a"], :killed)), "--output", "/dev/null"])

      assert {:shutdown, 1} =
               run_task([save(dir, "b", report(["b"], :survived)), "--output", "/dev/null"])

      assert {:shutdown, 2} = run_task([Path.join(dir, "none")])
      assert CLI.message({:invalid_report, "p", "r"}, "t") =~ "Invalid report p"
    end
  end

  defp load(root, config), do: Mutatio.report([], config, root: root)

  defp accept(root),
    do:
      write!(
        root,
        ".mutatio/baseline.json",
        Elixir.JSON.encode!(%{
          schema_version: 1,
          entries: [
            %{id: "a", location: "l", mutation: "m", reason: "equivalent", justification: "j"}
          ]
        })
      )

  defp report(ids, verdict, attrs \\ []) do
    ids
    |> Enum.map(&%{Planner.decided(mutant(%{id: &1}), verdict, "d", 1) | killer: killer(verdict)})
    |> Report.new(
      Map.merge(
        %{
          mode: :pr,
          commit: "c",
          base: "b",
          tests: 4,
          flaky_tests: [{T, :t}],
          coverage_backend: :cover,
          warnings: ["w"]
        },
        Map.new(attrs)
      )
    )
  end

  defp killer(:killed), do: {T, :k}
  defp killer(_verdict), do: nil

  defp save(root, name, report), do: raw(root, name, render(report))

  defp raw(root, name, content), do: root |> tap(&write!(&1, name, content)) |> Path.join(name)

  defp render(report), do: report |> JSON.render() |> IO.iodata_to_binary()
  defp encoded(report), do: report |> render() |> Elixir.JSON.decode!()

  defp invalid(root, content),
    do: root |> raw("bad", content) |> Decoder.read() |> elem(1) |> elem(2)

  defp altered(root, fun),
    do: invalid(root, ["a"] |> report(:killed) |> encoded() |> fun.() |> Elixir.JSON.encode!())

  defp run_task(argv), do: monitored(fn -> ReportTask.run(argv) end)
  defp monitored(fun), do: fun |> spawn_monitor() |> elem(1) |> awaited()

  defp awaited(ref) do
    receive do
      {:DOWN, ^ref, :process, _pid, reason} -> reason
    end
  end
end
