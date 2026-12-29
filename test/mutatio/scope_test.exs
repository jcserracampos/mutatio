defmodule Mutatio.ScopeTest do
  use ExUnit.Case, async: true

  import Mutatio.Builders

  alias Mutatio.{CLI, CoverageMap, Footprint, Generator, Git, Scope}

  @code """
  defmodule Foot do
    def f(a, b) do
      log(a)
      log(b)
      if a do
        a +
          b
      end
    end

    def g(a) when a > 0 do
      a
      |> Enum.map(&log/1)
      |> Enum.sum()
    end

    def g(_a), do: 0
  end
  """

  describe "Git.parse/1" do
    test "reads hunks on the new side" do
      assert Git.parse("""
             diff --git a/lib/a.ex b/lib/a.ex
             --- a/lib/a.ex
             +++ b/lib/a.ex
             @@ -3 +3 @@ def x
             -old
             +++ b/fake
             @@ -10,0 +11,3 @@
             @@ -20,2 +22,0 @@
             @@ odd @@
             diff --git a/lib/gone.ex b/lib/gone.ex
             --- a/lib/gone.ex
             +++ /dev/null
             @@ -1 +0,0 @@
             """) == %{"lib/a.ex" => [{11, 13}, {3, 3}]}
    end
  end

  describe "Footprint.lines/2" do
    setup do
      %{generated: generate()}
    end

    test "descends into the changed subtree", %{generated: generated} do
      assert footprints(generated, "statement_deletion:statement_1") == [{4, 4}]
      assert footprints(generated, "negate_conditional") == [{5, 5}]
      assert footprints(generated, "arithmetic") == [{6, 7}]
      assert {11, 11} in footprints(generated, "guard")
      assert {14, 14} in footprints(generated, "pipe")
      assert {17, 17} in footprints(generated, "statement_deletion:clause")
    end

    test "falls back to the mutant line" do
      assert Footprint.lines(mutant(%{edits: [{[], nil}]}), nil) == {2, 2}
    end
  end

  describe "refresh/2 and merge/4" do
    test "selects tests touching changed modules and edited test files" do
      assert Scope.refresh(cache(), inventory()) == {:files, [], []}
      assert Scope.refresh(cache(), touched(Other)) == {:files, [], [{SampleTest, :one}]}

      assert Scope.refresh(cache(), edited("test/new_test.exs")) ==
               {:files, ["test/new_test.exs"], []}
    end

    test "replaces refreshed tests" do
      assert merged = merge(touched(Other), [{summary(:one), [{Sample, 3}]}])
      assert Map.keys(merged.index) |> Enum.sort() == [{Sample, 3}, {Unrelated, 7}]
      refute Map.has_key?(merged.lines, Other)
    end

    test "drops tests of a deleted file" do
      assert merge(deleted("test/sample_test.exs"), []).tests |> Map.keys() == [
               {SampleTest, :two}
             ]
    end
  end

  describe "select/4" do
    test "selects only mutants on changed lines" do
      assert select(%{"lib/sample.ex" => [{2, 2}]}, none()) == [{"m1", :changed}]
      assert select(%{"lib/sample.ex" => [{3, 9}]}, none()) == [{"m2", :changed}]
    end

    test "selects lines covered by an edited test" do
      assert select(%{}, previous(cache(), edited("test/sample_test.exs"))) ==
               [{"m1", :test}]

      assert select(
               %{},
               Scope.currently_covered(coverage(), MapSet.new(["test/sample_test.exs"]))
             ) ==
               [{"m1", :test}]
    end

    test "takes a changed module whole without hunks" do
      assert select(%{}, previous(cache(), both())) == [{"m1", :test}, {"m2", :test}]
    end

    test "moves previously covered lines through the diff" do
      assert select(%{}, moved(%{"lib/sample.ex" => [{1, 0, 2, 1}]})) == [{"m2", :test}]
      assert select(%{}, moved(%{})) == [{"m1", :test}]
      assert select(%{}, moved(%{"lib/sample.ex" => [{2, 1, 2, 1}]})) == []
      assert select(%{}, moved(nil)) == [{"m1", :test}, {"m2", :test}]
    end

    test "translates line numbers" do
      assert Scope.translate(5, [{2, 3, 2, 0}]) == 2
      assert Scope.translate(3, [{2, 3, 2, 0}]) == nil
      assert Scope.translate(1, [{2, 3, 2, 0}]) == 1
      assert Scope.translate(2, [{2, 0, 3, 4}]) == 2
      assert Scope.translate(9, [{2, 0, 3, 4}, {8, 1, 12, 2}]) == 14
    end

    test "parses both sides of hunks" do
      assert Git.parse_hunks(
               "x\ndiff --git a b\n+++ b/a.ex\n@@ -3 +3 @@\n+++ b/z\n@@ -5,0 +6,2 @@ ctx\n"
             ) ==
               %{"a.ex" => [{3, 1, 3, 1}, {5, 0, 6, 2}]}
    end

    test "lists covered files" do
      assert coverage()
             |> Scope.currently_covered(MapSet.new(["test/sample_test.exs", "x"]))
             |> Scope.covered_files(inventory())
             |> Enum.sort() == ["lib/other.ex", "lib/sample.ex"]

      assert Scope.covered_files(%{whole: MapSet.new([Gone]), exact: MapSet.new()}, inventory()) ==
               []
    end
  end

  describe "CLI" do
    test "explains pull request errors" do
      assert CLI.message(:missing_since, "t") =~ "--since"
      assert CLI.message({:broken_tests, ["T a"]}, "t") =~ "T a"
      assert CLI.message({:git_failed, ["x"], ""}, "t") =~ "git x"
    end
  end

  defp previous(cache, new), do: Scope.previously_covered(cache, new, MapSet.new())

  defp moved(hunks), do: Scope.previously_covered(cache(), both(), MapSet.new(), hunks)

  defp none, do: %{whole: MapSet.new(), exact: MapSet.new()}

  defp select(lines, covered) do
    [
      {%{file: "lib/sample.ex", ast: nil},
       [mutant(), mutant(%{id: "m2", line: 3, spans: [{3, 3}], fallback_spans: [{3, 3}]})]}
    ]
    |> Scope.select(lines, covered, coverage())
    |> Enum.map(fn {mutant, scope} -> {mutant.id, scope} end)
  end

  defp merge(new, records),
    do:
      Scope.merge(
        cache(),
        new,
        Scope.refresh(cache(), new),
        CoverageMap.new(records, %{Sample => [2, 3]})
      )

  defp touched(module), do: put_in(inventory().modules[module].digest, "changed")
  defp edited(file), do: put_in(inventory().tests[file], "changed")
  defp both, do: put_in(edited("test/sample_test.exs").modules[Sample].digest, "changed")

  defp deleted(file), do: update_in(inventory().tests, &Map.delete(&1, file))

  defp generate do
    with {:ok, source, mutants} <- Generator.generate(@code, "lib/foot.ex"),
         do: {source.ast, mutants}
  end

  defp footprints({ast, mutants}, prefix) do
    for mutant <- mutants,
        String.starts_with?(mutant.mutator_id, prefix),
        do: Footprint.lines(mutant, ast)
  end
end
