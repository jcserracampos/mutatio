defmodule Mutatio.BaselineTest do
  use ExUnit.Case, async: false

  import Mutatio.Builders

  alias Mix.Tasks.Mutatio.Baseline
  alias Mutatio.{Cache, CLI, Git, Inventory, SampleProject}
  alias Mutatio.Runner.Queue

  @moduletag timeout: 120_000
  @moduletag :capture_log

  setup_all do
    SampleProject.create!(%{"test/flaky_test.exs" => flaky_test()})
    |> SampleProject.init!()
    |> tap(fn root -> on_exit(fn -> File.rm_rf(root) end) end)
    |> run_twice()
  end

  describe "baseline/2" do
    test "runs the mutants and finds tests failing on the second pass", %{
      first: report,
      root: root
    } do
      assert %{mode: :baseline, executed: 3, reused: 0, tests: 4, coverage_tests: 4} = report
      assert %{killed: 2, survived: 1} = report.counts
      assert report.flaky_tests == [{FlakyTest, :"test second"}]
      assert report.commit == Git.head(root)
    end

    test "stores coverage of the project with relative paths", %{root: root} do
      assert {:ok, %Cache{coverage: coverage, verdicts: verdicts}} =
               Cache.read(Path.join(root, "_build/mutatio_cache"))

      assert map_size(verdicts) == 2
      assert coverage.tests[{CalcTest, :"test adds"}].file == "test/fixture_test.exs"
      assert Map.has_key?(coverage.lines, Sample.Other)
      assert File.exists?(Path.join(root, "_build/mutatio_cache/report.json"))
    end

    test "reuses kills from the previous baseline", %{second: report} do
      assert %{executed: 1, reused: 2, counts: %{killed: 2}} = report
    end

    test "fingerprints compiled modules", %{root: root} do
      assert %{modules: modules} =
               Inventory.new(root, settings(), Path.join(root, "_build/test/lib/fixture/ebin"))

      assert %{file: "lib/calc.ex"} = modules[Sample.Calc]
    end

    test "stops starting mutants after the budget", %{root: root} do
      assert {:ok, %{skipped: 3, executed: 0, counts: %{indeterminate: 3}}} =
               Mutatio.baseline(settings(cache_dir: "out/budget"), root: root, budget: 0.00001)
    end

    test "replaces a corrupt cache", %{root: root} do
      assert {:ok, %{warnings: [_warning]}} =
               Mutatio.baseline(damaged(root), root: root, budget: 0.00001)
    end

    test "needs a compiled project" do
      assert {:error, :no_compiled_modules} =
               Mutatio.baseline(settings(), root: System.tmp_dir!(), compile_path: "/nonexistent")
    end

    test "surveys with :cover and rejects failing suites" do
      assert {:error, :no_passing_tests} =
               %{"test/fixture_test.exs" => failing(), "test/other_test.exs" => ""}
               |> SampleProject.create!()
               |> tap(fn root -> on_exit(fn -> File.rm_rf(root) end) end)
               |> run_at(config(mutators: [Mutatio.FixtureMutator], coverage_backend: :cover))
    end
  end

  describe "CLI" do
    test "validates arguments" do
      assert :ok = CLI.no_args([])
      assert {:error, {:unexpected_arguments, ["x"]}} = CLI.no_args(["x"])
      assert [_progress, _path, {:budget, 2.0}] = CLI.run_options(budget: 2.0)
    end

    test "exits with 2 on errors" do
      assert {:shutdown, 2} = exit_reason(["--nope"])
      assert {:shutdown, 2} = exit_reason(["--budget", "0"])
      assert {:shutdown, 2} = exit_reason(["extra"])
    end

    test "exits with 2 when mutants were skipped" do
      assert {:shutdown, 2} =
               exit_with(Mutatio.Report.new([], %{skipped: 1}), ["--output", "/dev/null"])

      assert :normal =
               exit_with(Mutatio.Report.new([], %{}), [
                 "--format",
                 "json",
                 "--output",
                 "/dev/null"
               ])
    end

    test "explains errors" do
      assert CLI.message({:wrong_env, :dev}, "t") =~ "MIX_ENV=test"
      assert CLI.message(:no_passing_tests, "t") =~ "No test passed"
      assert CLI.message({:corrupt_cache, "d"}, "t") =~ "corrupt"
      assert CLI.message(:other, "t") == "t failed: :other"
      assert CLI.message({:worker_boot_failed, 1, {:error, {:exited, 1, "out"}}}, "t") =~ "out"
      assert CLI.message({:coverage_failed, {:exited, 1, "out"}}, "t") =~ "out"
    end
  end

  describe "support" do
    test "an expired queue hands out nothing" do
      assert expired_next() == :empty
    end

    test "has no head outside a repository" do
      assert Git.head("/") == nil
    end
  end

  defp settings(opts \\ []), do: config([mutators: [Mutatio.FixtureMutator], workers: 1] ++ opts)

  defp run_at(root, config), do: Mutatio.baseline(config, root: root)

  defp run_twice(root),
    do: %{
      root: root,
      first: root |> run_at(settings()) |> unwrap!(),
      second: root |> run_at(settings()) |> unwrap!()
    }

  defp damaged(root) do
    tap(settings(cache_dir: "out/damaged"), fn _config ->
      write!(root, "out/damaged/manifest.json", "{")
    end)
  end

  # Passes on the first run in a VM and fails afterwards.
  defp flaky_test,
    do:
      "defmodule FlakyTest do\n  use ExUnit.Case\n  test \"second\", do: assert(:ets.update_counter(:flips, :s, 1, {:s, 0}) == 1)\nend\n"

  defp failing,
    do:
      "defmodule FailTest do\n  use ExUnit.Case\n  test \"x\", do: assert(Sample.Calc.add(1) == 0)\nend\n"

  defp expired_next,
    do:
      [1]
      |> Queue.start_link(nil, System.monotonic_time(:millisecond) - 1)
      |> unwrap!()
      |> Queue.next()

  defp exit_reason(argv), do: monitored(fn -> Baseline.run(argv) end)

  defp exit_with(report, argv),
    do:
      monitored(fn ->
        CLI.invoke("t", argv, [], fn _config, _options, _args -> {:ok, report} end)
      end)

  defp monitored(fun), do: fun |> spawn_monitor() |> elem(1) |> awaited()

  defp awaited(ref) do
    receive do
      {:DOWN, ^ref, :process, _pid, reason} -> reason
    end
  end
end
