defmodule Mutatio.PrTest do
  use ExUnit.Case, async: false

  import Mutatio.Builders

  alias Mix.Tasks.Mutatio.Pr
  alias Mutatio.{Cache, CLI, FixtureProject, Gate, Git, SampleProject}

  @moduletag timeout: 120_000
  @moduletag :capture_log

  setup_all do
    SampleProject.create!()
    |> SampleProject.init!()
    |> tap(fn root -> on_exit(fn -> File.rm_rf(root) end) end)
    |> tap(&(&1 |> baseline() |> unwrap!()))
    |> branch()
  end

  setup %{root: root, base: base} do
    root |> SampleProject.git!(["checkout", "-q", base]) |> FixtureProject.update!(%{}) |> head()
  end

  describe "pull_request/3 warm" do
    test "passes without measuring when no code changed", %{root: root, base: base} do
      assert %{
               gate: %Gate{status: :passed},
               results: [],
               warnings: [],
               coverage_tests: 0,
               base: ^base
             } =
               pr(root, %{"README.md" => "hi"}, base)
    end

    test "mutates only the changed line", %{root: root, base: base} do
      assert %{
               coverage_tests: 2,
               executed: 0,
               results: [%{verdict: :no_coverage, scope: :changed}],
               gate: gate
             } =
               pr(root, %{"lib/calc.ex" => SampleProject.calc("  def never(a), do: a\n")}, base)

      assert %Gate{status: :passed, warnings: [_warning]} = gate

      assert %{gate: %Gate{status: :failed}} =
               rerun(root, base, gate: [fail_on_uncovered_changed_line: true])
    end

    test "fails on a survivor", %{root: root, base: base} do
      assert %{gate: %Gate{status: :failed}, results: [%{verdict: :survived}], executed: 1} =
               pr(
                 root,
                 %{"lib/calc.ex" => String.replace(SampleProject.calc(), "a * 3", "a * 4")},
                 base
               )
    end

    test "reports a survivor reopened by a weakened test as information", %{
      root: root,
      base: base
    } do
      assert %{
               coverage_tests: 1,
               tests: 3,
               results: [%{verdict: :survived, scope: :test}],
               gate: %Gate{status: :passed, warnings: [warning]}
             } =
               pr(root, %{"test/other_test.exs" => other_test("Sample.Other.kind(5)")}, base)

      assert warning =~ "reopened by test changes"
    end

    test "still fails on a survivor on a changed line when a test is weakened too", %{
      root: root,
      base: base
    } do
      assert %{
               results: results,
               gate: %Gate{
                 status: :failed,
                 failures: ["1 surviving mutant(s)"],
                 warnings: [warning]
               }
             } =
               pr(
                 root,
                 %{
                   "lib/calc.ex" => String.replace(SampleProject.calc(), "a * 3", "a * 4"),
                   "test/other_test.exs" => other_test("Sample.Other.kind(5)")
                 },
                 base
               )

      assert Enum.sort(Enum.map(results, &{&1.verdict, &1.scope})) ==
               [survived: :changed, survived: :test]

      assert warning =~ "reopened by test changes"
    end

    test "reruns mutants when their test changes", %{root: root, base: base} do
      assert %{reused: 0, executed: 1, results: [%{verdict: :killed, scope: :test}]} =
               pr(
                 root,
                 %{"test/other_test.exs" => other_test("assert(Sample.Other.kind(6) == 6)")},
                 base
               )
    end

    test "reports lines left uncovered by a deleted test", %{root: root, base: base} do
      assert %{results: [%{verdict: :no_coverage, scope: :test}]} =
               root |> tap(&File.rm!(Path.join(&1, "test/other_test.exs"))) |> rerun(base, [])
    end

    test "follows covered lines that moved", %{root: root, base: base} do
      assert %{results: results} = root |> with_dead_code() |> moved_change()
      assert Enum.map(results, &{&1.mutant.line, &1.scope}) == [{3, :test}, {4, :test}]
    end

    test "cannot score when a test fails", %{root: root, base: base} do
      assert {:error, {:broken_tests, ["OtherTest test kind"]}} =
               root
               |> change(%{"test/other_test.exs" => other_test("flunk()")})
               |> start(base, [])
    end

    test "does not modify the cache", %{root: root, base: base} do
      assert %Cache{commit: ^base} =
               root
               |> tap(
                 &rerun(change(&1, %{"lib/calc.ex" => SampleProject.calc() <> "\n"}), base, [])
               )
               |> stored()
    end

    test "reuses kills and notes a cache from another commit", %{root: root, base: base} do
      assert %{reused: 1, executed: 0, coverage_tests: 0, warnings: [warning]} =
               root
               |> change(%{
                 "test/other_test.exs" => other_test("assert(Sample.Other.kind(7) == 7)")
               })
               |> tap(&baseline(&1, cache_dir: "out/head"))
               |> rerun(base, cache_dir: "out/head")

      assert warning =~ "not at the merge base"
    end

    test "checks stale baseline entries", %{root: root, base: base} do
      assert %{warnings: ["Stale baseline entry" <> _rest]} = rerun(root, base, stale(root))

      assert %{warnings: ["Stale baseline entry" <> _rest], results: [_one]} =
               pr(
                 root,
                 %{"test/other_test.exs" => other_test("Sample.Other.kind(5)")},
                 base,
                 stale(root)
               )
    end

    test "rejects a corrupt cache and an unknown ref", %{root: root, base: base} do
      assert {:error, {:corrupt_cache, _dir}} = start(root, base, corrupt(root))
      assert {:error, {:git_failed, _args, _out}} = start(root, "nope", [])
    end
  end

  describe "pull_request/3 cold" do
    test "measures everything without a cache", %{root: root, base: base} do
      assert %{
               coverage_tests: 3,
               results: [%{verdict: :killed, scope: :test}],
               warnings: [warning]
             } =
               pr(
                 root,
                 %{"test/other_test.exs" => other_test("assert(Sample.Other.kind(8) == 8)")},
                 base,
                 cache_dir: "out/none"
               )

      assert warning =~ "No cache found"
    end

    test "ignores a cache from another environment", %{root: root, base: base} do
      assert %{coverage_tests: 3, warnings: ["The environment" <> _rest]} =
               pr(
                 root,
                 %{
                   "lib/calc.ex" => SampleProject.calc("  def never(a), do: a\n"),
                   "config/config.exs" => "import Config\n"
                 },
                 base
               )
    end

    test "handles an empty change", %{root: root, base: base} do
      assert %{results: [], tests: 0} = rerun(root, base, cache_dir: "out/none")
    end
  end

  describe "mix mutatio.pr" do
    test "requires --since and exits with 1 on a failed gate" do
      assert {:shutdown, 2} = monitored(fn -> Pr.run([]) end)

      assert {:shutdown, 1} =
               monitored(fn -> CLI.invoke("t", ["--output", "/dev/null"], [], &failed/3) end)
    end
  end

  defp failed(_config, _options, _args),
    do: {:ok, Mutatio.Report.new([], %{gate: Gate.new(["no"], [], [])})}

  defp with_dead_code(root) do
    root
    |> change(%{"lib/calc.ex" => dead_code()})
    |> tap(&(&1 |> baseline(cache_dir: "out/moved") |> unwrap!()))
  end

  defp moved_change(root) do
    moved_from(root, Git.head(root))
  end

  defp moved_from(root, base) do
    pr(
      root,
      %{
        "lib/calc.ex" => String.replace(dead_code(), "  def add", "  # moved\n  def add"),
        "test/fixture_test.exs" => SampleProject.files()["test/fixture_test.exs"] <> "# edited\n"
      },
      base,
      cache_dir: "out/moved"
    )
  end

  defp dead_code, do: SampleProject.calc("  def never(a), do: a\n")

  defp settings(opts),
    do: config(Keyword.merge([mutators: [Mutatio.FixtureMutator], workers: 1], opts))

  defp baseline(root, opts \\ []), do: Mutatio.baseline(settings(opts), root: root)

  defp branch(root), do: %{root: root, base: Git.head(root)}
  defp head(_root), do: :ok

  defp change(root, files), do: root |> FixtureProject.update!(files) |> SampleProject.commit!()

  defp pr(root, files, base, opts \\ []), do: root |> change(files) |> rerun(base, opts)

  defp rerun(root, base, opts),
    do: root |> SampleProject.commit!() |> start(base, opts) |> unwrap!()

  defp start(root, base, opts), do: Mutatio.pull_request(base, settings(opts), root: root)

  defp stored(root), do: root |> Path.join("_build/mutatio_cache") |> Cache.read() |> unwrap!()

  defp corrupt(root) do
    tap([cache_dir: "out/bad"], fn _opts -> write!(root, "out/bad/manifest.json", "{") end)
  end

  defp stale(root) do
    tap([baseline: ".git/stale.exs"], fn _opts ->
      write!(
        root,
        ".git/stale.exs",
        inspect(%{
          schema_version: 1,
          entries: [
            %{id: "zz", location: "l", mutation: "m", reason: :equivalent, justification: "j"}
          ]
        })
      )
    end)
  end

  defp other_test(body),
    do: "defmodule OtherTest do\n  use ExUnit.Case\n  test \"kind\", do: #{body}\nend\n"

  defp monitored(fun), do: fun |> spawn_monitor() |> elem(1) |> awaited()

  defp awaited(ref) do
    receive do
      {:DOWN, ^ref, :process, _pid, reason} -> reason
    end
  end
end
