defmodule Mutatio.CoreTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Mutatio.Run

  alias Mutatio.{
    Config,
    CoverageMap,
    Isolation,
    Mutant,
    Planner,
    Report,
    Runner,
    SuiteEvent,
    Verdict,
    Wire,
    Worker
  }

  alias Mutatio.Coverage.Backend
  alias Mutatio.Report.{JSON, Terminal}
  alias Mutatio.Runner.Handle
  alias Mutatio.Worker.{Executor, Health}

  describe "Verdict" do
    test "classifies passes" do
      assert Verdict.pass([]) == :empty
      assert Verdict.pass(:timeout) == :timeout
      assert Verdict.pass([summary(:a, 1, :passed)]) == :passed

      assert Verdict.pass([summary(:a, 1, :passed), summary(:b, 1, :failed)]) ==
               {:failed, {T, :b}}

      assert Verdict.pass([summary(:a, 1, :timeout)]) == :timeout
    end

    test "only a confirmed failure kills" do
      assert Verdict.confirm({:failed, :a}) == :killed
      assert Verdict.confirm(:passed) == :indeterminate
      assert Verdict.confirm(:empty) == :indeterminate
      assert Verdict.confirm(:timeout) == :timeout
    end

    test "scores killed over killed plus survived" do
      assert [] |> Verdict.counts() |> Verdict.score() == nil

      assert [
               %{verdict: :killed},
               %{verdict: :crashed},
               %{verdict: :survived},
               %{verdict: :timeout}
             ]
             |> Verdict.counts()
             |> Verdict.score() == 66.67

      assert [] |> Verdict.counts() |> map_size() == 10
    end
  end

  describe "Config" do
    test "has the specified defaults" do
      assert {:ok, %Config{workers: workers, mutators: [_ | _]} = config} = Config.new([])
      assert workers == System.schedulers_online()
      assert Config.timeout_ms(config, 100_000) == 20_000
      assert Config.timeout_ms(config, 2_000_000) == 20_000
    end

    test "rejects invalid options" do
      assert {:error, {:invalid_config, :workers}} = Config.new(workers: 0)
      assert {:error, {:invalid_config, :seed}} = Config.new(seed: nil)
      assert {:error, {:unknown_config, [:nope]}} = Config.new(nope: 1)
      assert {:ok, %Config{reserved: [adapters: []]}} = Config.new(adapters: [])
      assert {:error, {:missing_config, "missing.exs"}} = Config.load("missing.exs")
      assert {:ok, %Config{seed: 3}} = Config.load(nil, seed: 3)
    end

    @tag :tmp_dir
    test "reads a file and applies overrides", %{tmp_dir: dir} do
      assert {:ok, %Config{seed: 2, workers: 4, timeout: [floor_ms: 20_000, factor: 5]}} =
               dir |> write("[workers: 4, seed: 1, timeout: [factor: 5]]") |> Config.load(seed: 2)

      assert {:error, {:unreadable_config, _path}} = dir |> write(":nope") |> Config.load()
      assert {:error, {:unreadable_config, _path}} = dir |> write("[1]") |> Config.load()
    end
  end

  describe "coverage and planning" do
    setup do
      %{
        coverage:
          CoverageMap.new(
            [
              {summary(:slow, 900, :passed), [{M, 10}]},
              {summary(:fast, 100, :passed), [{M, 10}, {M, 11}]},
              {summary(:broken, 100, :failed), [{M, 20}]},
              {summary(:out, 0, :excluded), []}
            ],
            %{M => [10, 11, 20, 30]}
          ),
        config: config([])
      }
    end

    test "finds covering tests", %{coverage: coverage} do
      assert CoverageMap.covering(coverage, mutant({10, 10})) == [{T, :slow}, {T, :fast}]
      assert CoverageMap.covering(coverage, mutant({30, 31})) == []
      assert length(CoverageMap.covering(coverage, mutant({50, 50}))) == 3

      assert CoverageMap.covering(coverage, %{mutant({15, 16}) | fallback_spans: [{11, 16}]}) == [
               {T, :fast}
             ]

      assert CoverageMap.failed(coverage) == [{T, :broken}]

      assert coverage
             |> CoverageMap.covering(%{mutant({20, 20}) | reach_spans: [{11, 20}]})
             |> Enum.sort() == [{T, :broken}, {T, :fast}]

      assert CoverageMap.covering(coverage, %{mutant({30, 30}) | reach_spans: [{10, 30}]}) == []
      assert CoverageMap.duration_us(coverage, [{T, :slow}, {T, :fast}]) == 1_000
      assert coverage.excluded == 1
      assert %{excluded: 1} = CoverageMap.to_term(coverage)
    end

    test "merges repeated records" do
      assert [{T, :a}] =
               [
                 {summary(:a, 1, :passed), []},
                 {summary(:a, 1, :failed), []},
                 {summary(:a, 1, :passed), []}
               ]
               |> CoverageMap.new(%{})
               |> CoverageMap.failed()
    end

    test "plans jobs", %{coverage: coverage, config: config} do
      assert {[%{verdict: :no_coverage}, %{verdict: :indeterminate}], [{_mutant, job}]} =
               Planner.plan(
                 [mutant({10, 10}), mutant({30, 30}), mutant({20, 20})],
                 coverage,
                 config
               )

      assert %{stages: [[{T, :fast}, {T, :slow}]], timeout_ms: 20_000, covered_by: 2} = job
    end

    test "honours configured flaky tests", %{coverage: coverage} do
      assert {[%{verdict: :indeterminate}], []} =
               Planner.plan([mutant({11, 11})], coverage, config(flaky: ["T fast"]))
    end
  end

  describe "runner internals" do
    test "maps worker replies" do
      assert {%{verdict: :crashed}, true} = Runner.outcome({:error, {:exited, 1, ""}})
      assert {%{verdict: :timeout}, true} = Runner.outcome({:error, :timeout})
      assert {%{verdict: :indeterminate}, true} = Runner.outcome({:ok, %{verdict: :retry}})

      assert {%{verdict: :killed}, false} =
               Runner.outcome({:ok, %{verdict: :killed, recycle: false}})
    end

    test "detects contamination" do
      refute Health.contaminated?(snapshot([], 1, 0), snapshot([self()], 1, 0), 2)
      assert Health.contaminated?(snapshot([], 0, 0), snapshot([1, 2, 3], 0, 0), 2)
      assert Health.contaminated?(snapshot([], 0, 0), snapshot([], 3, 0), 2)
      assert Health.contaminated?(snapshot([], 0, 0), snapshot([], 0, 3), 2)
      refute Health.due?(99, :infinity)
      assert Health.due?(2, 2)
    end

    @tag capture_log: true
    test "isolates crashes and timeouts" do
      assert {:ok, 2} = isolated(1, &(&1 + 1), 1_000)
      assert {:error, {:crashed, :boom}} = isolated(:boom, &exit/1, 1_000)
      assert {:error, :timeout} = isolated(1_000, &Process.sleep/1, 10)
      assert Executor.detail(:timeout) == ":timeout"
    end

    test "encodes frames" do
      assert {:ok, {:a, 1}} = {:a, 1} |> Wire.encode() |> IO.iodata_to_binary() |> Wire.decode()
      assert Wire.decode("noise") == :noise
    end

    test "prepares the worker environment" do
      assert Worker.setup_steps(["ecto.create", "test --trace"]) == ["ecto.create"]
      assert Worker.setup_steps(["other"]) == []
      assert Worker.setup_steps("test") == []
      assert {~c"MIX_TEST_PARTITION", ~c"2"} in Handle.env(2, config([]))
      refute List.keymember?(Handle.env(2, config(partition: false)), ~c"MIX_TEST_PARTITION", 0)
    end

    test "selects the coverage backend" do
      assert Backend.select("25") == :cover
      assert Backend.resolve(:cover) == :cover
    end

    test "summarizes ExUnit events" do
      assert %{outcome: :excluded} = event({:skipped, "x"})
      assert %{outcome: :failed} = event({:invalid, nil})
      assert %{outcome: :failed} = event({:failed, [{:error, :oops, []}]})
      assert %{outcome: :timeout} = event({:failed, [{:error, %ExUnit.TimeoutError{}, []}]})
    end
  end

  describe "reports" do
    setup do
      %{
        report:
          Report.new(
            [
              Planner.decided(mutant({10, 10}), :survived, nil, 2),
              Planner.decided(%{mutant({11, 11}) | id: "two"}, :invalid, "bad", 1),
              %{
                Planner.decided(%{mutant({12, 12}) | id: "three"}, :killed, nil, 1)
                | killer: {T, :a}
              },
              Planner.decided(%{mutant({13, 13}) | id: "four"}, :no_coverage, nil, 0)
            ],
            %{tests: 4, flaky_tests: [{T, :a}], coverage_backend: :native}
          )
      }
    end

    test "json", %{report: report} do
      assert %{
               "schema_version" => 1,
               "summary" => %{"total" => 4, "score" => 50.0, "flaky_rate" => 0.25},
               "mutants" => [_, _, %{"killed_by" => "T a"}, _]
             } =
               report |> JSON.render() |> IO.iodata_to_binary() |> Elixir.JSON.decode!()
    end

    test "terminal", %{report: report} do
      assert Terminal.render(report) =~ "survived (1):"
      assert Terminal.render(report) =~ "    - a + 1"
      assert Terminal.render(report) =~ "    + a - 1"
      assert Terminal.render(report) =~ "    ! bad"
      assert Terminal.render(report) =~ "Score: 50.0%"
      assert Terminal.render(Report.new([], %{})) =~ "Score: n/a"
    end
  end

  describe "mix mutatio.run" do
    test "parses options" do
      assert {:ok,
              [
                mutators: [:guard],
                test_paths: ["a", "b"],
                literal_tables: :all,
                format: :json,
                workers: 2
              ]} =
               Run.parse_options(
                 workers: 2,
                 format: "json",
                 literal_tables: "all",
                 test_paths: "a,b",
                 mutators: "guard",
                 config: "c"
               )

      assert {:error, {:invalid_option, :format, "xml"}} = Run.parse_options(format: "xml")
    end

    test "explains failures" do
      assert Run.message({:wrong_env, :dev}) =~ "MIX_ENV=test"
      assert Run.message(:no_passing_tests) =~ "No test passed"
      assert Run.message(:other) =~ ":other"
      assert Run.message({:worker_boot_failed, 1, {:error, {:exited, 1, "out"}}}) =~ "out"
      assert Run.message({:coverage_failed, {:exited, 1, "out"}}) =~ "out"
    end
  end

  defp config(opts), do: opts |> Config.new() |> elem(1)

  defp write(dir, content), do: dir |> Path.join("config.exs") |> tap(&File.write!(&1, content))

  defp summary(name, duration, outcome),
    do: %{id: {T, name}, file: "t.exs", outcome: outcome, duration_us: duration}

  defp event(state),
    do: SuiteEvent.summarize(%{module: T, name: :a, state: state, time: 1, tags: %{}})

  defp snapshot(pids, tables, queued),
    do: %{processes: MapSet.new(pids), tables: tables, queued: queued}

  defp isolated(arg, fun, timeout), do: Isolation.ensure_started() |> isolate(arg, fun, timeout)
  defp isolate(:ok, arg, fun, timeout), do: Isolation.call(arg, fun, timeout)

  defp mutant({line, _last} = span) do
    Mutant.new(%{
      id: "one",
      mutator_id: "arithmetic:+->-/2",
      module: M,
      function: {:f, 1},
      clause_index: 0,
      file: "lib/m.ex",
      line: line,
      description: "replace + with -",
      original: "a + 1",
      mutated: "a - 1",
      spans: [span],
      fallback_spans: [span]
    })
  end
end

defmodule Mutatio.TimeoutDefaultsTest do
  use ExUnit.Case, async: true

  alias Mutatio.Config

  describe "timeout defaults" do
    test "uses a floor that leaves room for setup_all, on_exit and worker contention" do
      assert {:ok, config} = Config.new([])
      assert config.timeout[:floor_ms] == 20_000
      assert Config.timeout_ms(config, 100_000) == 20_000
      assert Config.timeout_ms(config, 10_000_000) == 30_000
    end

    test "keeps the floor configurable" do
      assert {:ok, config} = Config.new(timeout: [floor_ms: 2_000])
      assert Config.timeout_ms(config, 100_000) == 2_000
    end
  end
end
