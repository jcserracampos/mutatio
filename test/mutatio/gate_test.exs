defmodule Mutatio.GateTest do
  use ExUnit.Case, async: true

  import Mutatio.Builders

  alias Mutatio.{Baseline, Config, Fields, Flaky, Gate, Planner, Report, Session}
  alias Mutatio.Report.Terminal

  @today ~D[2030-06-01]

  describe "Baseline.new/1" do
    test "accepts the three reasons" do
      assert {:ok, entries} =
               file([
                 entry(),
                 entry(id: "m2", reason: "unreachable_defensive"),
                 outside("m3", "2030-06-01")
               ])

      assert %Baseline{reason: :equivalent} = entries["m1"]
      assert %Baseline{reason: :unreachable_defensive} = entries["m2"]
      assert %Baseline{expires_on: @today, ticket: "T-1"} = entries["m3"]
    end

    test "requires a valid reason and justification" do
      assert {:error, "entry \"m1\": reason is required"} = file([Map.delete(entry(), :reason)])
      assert {:error, reason} = file([entry(reason: "missing test")])
      assert reason =~ "is not one of"
      assert {:error, _} = file([entry(reason: 3)])

      assert {:error, "entry \"m1\": justification is required"} =
               file([entry(justification: " ")])

      assert {:error, _} = file([entry(location: nil)])
    end

    test "requires expiry and ticket for covered_outside_suite" do
      assert {:error, reason} = file([Map.delete(outside("m1", "2030-01-01"), :expires_on)])
      assert reason =~ "requires expires_on"
      assert {:error, reason2} = file([Map.delete(outside("m1", "2030-01-01"), :ticket)])
      assert reason2 =~ "requires ticket"
      assert {:error, _} = file([entry(expires_on: "soon")])
      assert {:error, _} = file([entry(expires_on: 5)])
    end

    test "rejects malformed files" do
      assert {:error, _} = Baseline.new([])
      assert {:error, _} = Baseline.new([1])
      assert {:error, "schema_version must be 1"} = Baseline.new(%{schema_version: 2})
      assert {:error, "entries must be a list"} = Baseline.new(schema_version: 1)
      assert {:error, "duplicate id m1"} = file([entry(), entry()])
      assert {:error, _} = file([entry(extra: 1)])
      assert {:error, _} = Fields.normalize(%{1 => 2}, [:id])
    end

    @tag :tmp_dir
    test "loads exs and json files", %{tmp_dir: dir} do
      assert {:ok, %{"m1" => _entry}} =
               load(dir, "b.exs", inspect(%{schema_version: 1, entries: [entry()]}))

      assert {:ok, %{"m1" => _entry}} =
               load(dir, "b.json", JSON.encode!(%{schema_version: 1, entries: [entry()]}))

      assert {:error, {:invalid_baseline, _path, _reason}} = load(dir, "bad.json", "{")
      assert {:error, {:invalid_baseline, _path, _reason}} = load(dir, "b.txt", "x")
      assert {:ok, empty} = Baseline.load(Path.join(dir, "none.exs"))
      assert empty == %{}

      assert {:error, {:invalid_baseline, _path, _reason}} =
               Baseline.load(Path.join(dir, "none.exs"), true)
    end
  end

  describe "Baseline.accept/3" do
    setup do
      %{
        entries:
          entries!([
            entry(),
            entry(id: "m2", expires_on: ~D[2030-05-31]),
            outside("m3", "2030-06-01"),
            outside("m4", "2030-05-31")
          ])
      }
    end

    test "reclassifies valid survivors", %{entries: entries} do
      assert [
               %{verdict: :accepted, detail: "equivalent: same"},
               %{verdict: :accepted},
               %{verdict: :killed},
               %{verdict: :survived},
               %{verdict: :covered_outside_suite},
               %{verdict: :survived},
               %{verdict: :survived}
             ] =
               Baseline.accept(
                 [
                   r("m1", :survived),
                   r("m1", :no_coverage),
                   r("m1", :killed),
                   r("m2", :survived),
                   r("m3", :survived),
                   r("m4", :survived),
                   r("m9", :survived)
                 ],
                 entries,
                 @today
               )
    end

    test "only expired covered_outside_suite entries block", %{entries: entries} do
      assert [message] = Baseline.blocking(entries, @today)
      assert message =~ "m4"
      assert message =~ "T-1"
    end

    test "warns about stale and expired entries", %{entries: entries} do
      assert ["Stale baseline entry: m1" <> _, "Expired baseline entry: m2" <> _] =
               Baseline.warnings(entries, MapSet.new(["m2", "m3", "m4"]), @today)
    end
  end

  describe "Flaky" do
    test "keeps the owner and warns after expiry" do
      assert {:ok, [_, %{owner: "team"}] = entries} =
               Flaky.new(["T a", [test: "T b", owner: "team", expires_on: "2030-05-31"]])

      assert ["EXPIRED FLAKY TEST: T b (owner team)" <> _] = Flaky.warnings(entries, @today)
      assert Flaky.warnings(entries, ~D[2030-05-01]) == []
      assert Flaky.label("T a") == "T a"
    end

    test "rejects incomplete entries" do
      assert {:error, _} = Flaky.new(test: 1)
      assert {:error, _} = Flaky.new([%{test: "T", owner: "o"}])
      assert {:error, {:invalid_config, :flaky}} = Config.new(flaky: :none)
    end

    test "feeds the planner" do
      assert Planner.flaky(coverage(), config(flaky: ["SampleTest one"])) ==
               MapSet.new([{SampleTest, :one}])
    end
  end

  describe "Gate" do
    test "passes kills" do
      assert %Gate{status: :passed, warnings: []} =
               gate = Gate.evaluate([r("a", :killed), r("b", :accepted)], [])

      assert Gate.exit_code(gate, 0) == 0
      assert Gate.exit_code(gate, 2) == 2
    end

    test "fails on survivors unless disabled" do
      assert %Gate{status: :failed, failures: ["1 surviving mutant(s)"]} =
               gate = Gate.evaluate([r("a", :survived)], [])

      assert Gate.exit_code(gate, 2) == 1

      assert %Gate{status: :passed, warnings: []} =
               Gate.evaluate([r("a", :survived)], fail_on_survivor: false)
    end

    test "reports survivors reopened by test changes as information" do
      assert %Gate{status: :passed, failures: [], warnings: [warning]} =
               gate =
               Gate.evaluate(
                 [
                   Map.put(r("a", :survived), :scope, :test),
                   Map.put(r("b", :survived), :scope, :test)
                 ],
                 []
               )

      assert warning =~ "reopened by test changes"
      assert Gate.exit_code(gate, 0) == 0
    end

    test "still fails on a survivor on a changed line next to reopened ones" do
      assert %Gate{status: :failed, failures: ["1 surviving mutant(s)"], warnings: [warning]} =
               Gate.evaluate(
                 [r("a", :survived), Map.put(r("b", :survived), :scope, :test)],
                 []
               )

      assert warning =~ "reopened by test changes"
    end

    test "warns once per uncovered line by default" do
      assert %Gate{status: :passed, warnings: ["1 uncovered changed line(s)"]} =
               Gate.evaluate([r("a", :no_coverage), r("b", :no_coverage)], Gate.defaults())
    end

    test "fails on uncovered changed lines when configured" do
      assert %Gate{status: :failed} =
               Gate.evaluate([r("a", :no_coverage)], fail_on_uncovered_changed_line: true)

      assert %Gate{status: :passed, warnings: [_message]} =
               Gate.evaluate([Map.put(r("a", :no_coverage), :scope, :test)],
                 fail_on_uncovered_changed_line: true
               )
    end

    test "fails on blockers" do
      assert %Gate{status: :failed, failures: ["expired"]} = Gate.evaluate([], [], ["expired"])
    end
  end

  describe "config" do
    test "has gate defaults and validates them" do
      assert config().gate[:fail_on_uncovered_changed_line] == false

      assert config(gate: [fail_on_survivor: false]).gate[:fail_on_uncovered_changed_line] ==
               false

      assert {:error, {:invalid_config, :gate}} = Config.new(gate: [other: true])
      assert {:error, {:invalid_config, :gate}} = Config.new(gate: [fail_on_survivor: 1])
      assert {:error, {:invalid_config, :gate}} = Config.new(gate: true)
      assert {:error, {:invalid_config, :baseline}} = Config.new(baseline: 1)
    end

    @tag :tmp_dir
    test "locates the baseline file", %{tmp_dir: dir} do
      assert {_path, false} = Config.baseline_file(config(), dir)
      assert {_path2, true} = Config.baseline_file(config(baseline: "x.json"), dir)
      assert found_json(dir) == {Path.join(dir, ".mutatio/baseline.json"), false}
    end
  end

  describe "Session" do
    @tag :tmp_dir
    test "loads entries and evaluates the gate", %{tmp_dir: dir} do
      assert {:ok, %{gate: %Gate{status: :failed}, warnings: [_stale]} = report} =
               dir |> session(:pr) |> Session.evaluate([], [], %{})

      assert Terminal.render(report) =~ "Gate: failed"
      assert %{gate: %{status: :failed, failures: [_blocker]}} = Report.to_map(report)
    end

    @tag :tmp_dir
    test "only warns in a baseline run", %{tmp_dir: dir} do
      assert {:ok, %{gate: nil, warnings: [_stale, _expired]}} =
               dir |> session(:baseline) |> Session.evaluate([], [], %{})
    end
  end

  defp session(root, mode) do
    root
    |> tap(
      &write!(
        &1,
        ".mutatio/baseline.exs",
        inspect(%{schema_version: 1, entries: [outside("m4", "2030-01-01")]})
      )
    )
    |> start(mode)
  end

  defp start(root, mode) do
    mode
    |> Session.new(config(), root: root, today: @today)
    |> Session.accepted()
    |> unwrap!()
    |> Session.known([])
    |> Map.merge(%{
      inventory: inventory(),
      coverage: coverage(),
      backend: :native,
      coverage_ms: 0
    })
  end

  defp found_json(root),
    do:
      config()
      |> tap(fn _config -> write!(root, ".mutatio/baseline.json", "{}") end)
      |> Config.baseline_file(root)

  defp entry(attrs \\ []),
    do:
      Map.merge(
        %{
          id: "m1",
          location: "lib/sample.ex:2",
          mutation: "-",
          reason: :equivalent,
          justification: "same"
        },
        Map.new(attrs)
      )

  defp outside(id, date),
    do: entry(id: id, reason: :covered_outside_suite, expires_on: date, ticket: "T-1")

  defp file(entries), do: Baseline.new(%{schema_version: 1, entries: entries})
  defp entries!(entries), do: entries |> file() |> unwrap!()
  defp r(id, verdict), do: Planner.decided(mutant(%{id: id}), verdict, nil, 1)

  defp load(root, name, content),
    do: root |> Path.join(name) |> tap(&File.write!(&1, content)) |> Baseline.load(true)
end
