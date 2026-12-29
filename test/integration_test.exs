defmodule Mutatio.IntegrationTest do
  use ExUnit.Case, async: false

  alias Mutatio.{Config, FixtureMutator, FixtureProject}

  @moduletag timeout: 180_000

  @defaults [
    mutators: [FixtureMutator],
    workers: 1,
    contamination_slack: 3,
    timeout: [factor: 3, floor_ms: 400]
  ]

  setup_all do
    FixtureProject.create!() |> tap(&remove_on_exit/1) |> run_fixture()
  end

  describe "run/3" do
    test "kills a mutant whose tests fail twice", %{report: report} do
      assert [%{verdict: :killed, killer: {FixtureTest, :"test adds"}}] = results(report, :add)
    end

    test "keeps a mutant no test observes", %{report: report} do
      assert [%{verdict: :survived, covered_by: 1}] = results(report, :ignored)
    end

    test "attributes setup_all coverage to every test", %{report: report} do
      assert [%{verdict: :killed, covered_by: 9}] = results(report, :shared)
    end

    test "reports uncovered clauses", %{report: report} do
      assert [%{verdict: :no_coverage}] = results(report, :never)
      assert [%{verdict: :killed}, %{verdict: :no_coverage}] = results(report, :kind)
    end

    test "times out runaway mutants", %{report: report} do
      assert [%{verdict: :timeout}] = results(report, :hang)
    end

    test "counts a dead worker as crashed", %{report: report} do
      assert [%{verdict: :crashed}] = results(report, :die)
    end

    test "reports compile errors as invalid", %{report: report} do
      assert [%{verdict: :invalid, detail: detail}] = results(report, :broken)
      assert detail =~ "fixture.ex"
    end

    test "reports an unconfirmed kill as indeterminate", %{report: report} do
      assert [%{verdict: :indeterminate}] = results(report, :flaky)
    end

    test "recycles workers after timeout, crash and leaks", %{report: report} do
      assert [%{verdict: :survived}] = results(report, :leak)
      assert report.recycled_workers == 3
    end

    test "summarizes the run", %{report: report} do
      assert %{
               killed: 3,
               crashed: 1,
               survived: 2,
               timeout: 1,
               invalid: 1,
               no_coverage: 2,
               indeterminate: 1
             } = report.counts

      assert report.score == 66.67
      assert report.tests == 9
      assert report.excluded_tests == 1
    end
  end

  describe "run/3 variants" do
    test "supports :cover, parallel workers and periodic recycling" do
      assert {:ok,
              %{coverage_backend: :cover, recycled_workers: 4, counts: %{killed: 2, survived: 2}}} =
               variant(passing_tests(passing_lib()),
                 coverage_backend: :cover,
                 recycle_every: 1,
                 workers: 2,
                 confirm_kills: false
               )
    end

    test "never counts flaky tests as kills" do
      assert {:ok,
              %{
                flaky_tests: [{BrokenTest, :"test broken"}],
                counts: %{indeterminate: 1, killed: 0}
              }} =
               variant(flaky_tests(), [])
    end

    test "cannot score a suite without passing tests" do
      assert {:error, :no_passing_tests} =
               variant(
                 %{
                   "test/fixture_test.exs" =>
                     "defmodule EmptyTest do\n  use ExUnit.Case\n  test \"x\", do: flunk()\nend\n"
                 },
                 []
               )
    end

    test "reports a worker that fails to boot" do
      assert {:error, {:worker_boot_failed, _index, _reason}} =
               variant(%{"test/test_helper.exs" => "raise \"boom\"\n"}, [])
    end

    test "requires files", %{root: root} do
      assert {:error, {:no_files, _paths}} = Mutatio.run(["missing.ex"], config([]), root: root)
    end
  end

  defp config(overrides) do
    @defaults |> Keyword.merge(overrides) |> Config.new() |> elem(1)
  end

  defp remove_on_exit(root), do: on_exit(fn -> File.rm_rf(root) end)

  defp run_fixture(root) do
    %{root: root, report: ["lib"] |> Mutatio.run(config([]), root: root) |> unwrap!()}
  end

  defp unwrap!({:ok, report}), do: report

  defp results(report, name) do
    report.results
    |> Enum.filter(&(elem(&1.mutant.function, 0) == name))
    |> Enum.sort_by(& &1.mutant.clause_index)
  end

  defp variant(files, overrides) do
    files |> FixtureProject.create!() |> tap(&remove_on_exit/1) |> run_at(config(overrides))
  end

  defp run_at(root, config), do: Mutatio.run([], config, root: root)

  defp passing_lib do
    "defmodule Fixture do\n  def add(a), do: a + 1\n  def never(a), do: a + 1\n  def ignored(a), do: a\n  def shared(a), do: a\nend\n"
  end

  defp passing_tests(lib) do
    %{
      "lib/fixture.ex" => lib,
      "test/fixture_test.exs" =>
        "defmodule VariantTest do\n  use ExUnit.Case\n  test \"a\", do: assert(Fixture.add(1) == 2)\n  test \"b\", do: assert(Fixture.never(1) == 2)\n  test \"c\", do: {Fixture.ignored(1), Fixture.shared(1)}\nend\n"
    }
  end

  defp flaky_tests do
    %{
      "lib/fixture.ex" =>
        "defmodule Fixture do\n  def add(a), do: a + 1\n  def ignored(a), do: a\nend\n",
      "test/fixture_test.exs" =>
        "defmodule BrokenTest do\n  use ExUnit.Case\n  test \"broken\", do: assert(Fixture.add(1) == 5)\n  test \"fine\", do: Fixture.ignored(1)\n  test \"ignores again\", do: Fixture.ignored(2)\n  test \"ignores once more\", do: Fixture.ignored(3)\nend\n"
    }
  end
end
