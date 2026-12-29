defmodule Mutatio.CommittedStateTest do
  use ExUnit.Case, async: false

  alias Mutatio.{Config, FixtureMutator, FixtureProject}

  @moduletag timeout: 180_000

  @lib ~S"""
  defmodule Fixture do
    def hang(a), do: a + 1
    def ignored(a), do: a * 3
    def shared(a), do: a * 3
  end
  """

  @residue ~S"""

  defmodule Residue do
    def clean, do: File.rm(Path.expand("residue"))
  end
  """

  @helper ~S"""
  ExUnit.start()
  """

  @tests ~S"""
  defmodule ResidueTest do
    use ExUnit.Case

    @marker Path.expand("residue")

    test "hang" do
      File.write!(@marker, "committed")
      on_exit(fn -> File.rm(@marker) end)
      Process.sleep(60)
      assert Fixture.hang(1) == 2
    end

    test "ignored" do
      Fixture.ignored(2)
      refute File.exists?(@marker)
    end

    test "shared" do
      Fixture.shared(2)
      refute File.exists?(@marker)
    end
  end
  """

  setup do
    root =
      FixtureProject.create!(%{
        "lib/fixture.ex" => @lib,
        "test/test_helper.exs" => @helper,
        "test/fixture_test.exs" => @tests
      })

    on_exit(fn -> File.rm_rf(root) end)
    %{root: root}
  end

  test "does not count kills caused by state committed by an interrupted test", %{root: root} do
    config =
      [mutators: [FixtureMutator], workers: 1, timeout: [factor: 3, floor_ms: 400]]
      |> Config.new()
      |> elem(1)

    assert {:ok, report} = Mutatio.run(["lib"], config, root: root)

    assert [{:timeout, nil}] = verdicts(report, :hang)

    assert [{:indeterminate, "killer test fails on the original code in the same worker"}] =
             verdicts(report, :ignored)

    assert [{:indeterminate, "killer test fails on the original code in the same worker"}] =
             verdicts(report, :shared)

    assert report.counts.killed == 0
  end

  test "recovers the real verdict when worker_reset cleans committed state", %{root: root} do
    FixtureProject.put!(root, %{
      "test/test_helper.exs" =>
        @helper <>
          @residue
    })

    config =
      [
        mutators: [FixtureMutator],
        workers: 1,
        timeout: [factor: 3, floor_ms: 400],
        worker_reset: {Residue, :clean}
      ]
      |> Config.new()
      |> elem(1)

    assert {:ok, report} = Mutatio.run(["lib"], config, root: root)
    assert [{:timeout, nil}] = verdicts(report, :hang)
    assert [{:survived, nil}] = verdicts(report, :ignored)
    assert [{:survived, nil}] = verdicts(report, :shared)
  end

  test "keeps genuine kills", %{root: root} do
    FixtureProject.put!(root, %{
      "test/test_helper.exs" =>
        @helper <>
          @residue
    })

    FixtureProject.put!(root, %{
      "test/fixture_test.exs" => String.replace(@tests, "Fixture.ignored(2)
", "assert Fixture.ignored(2) == 6
")
    })

    config =
      [
        mutators: [FixtureMutator],
        workers: 1,
        timeout: [factor: 3, floor_ms: 400],
        worker_reset: {Residue, :clean}
      ]
      |> Config.new()
      |> elem(1)

    assert {:ok, report} = Mutatio.run(["lib"], config, root: root)
    assert [{:killed, nil}] = verdicts(report, :ignored)
  end

  test "rejects a worker_reset that is not a module and function" do
    assert {:error, {:invalid_config, :worker_reset}} = Config.new(worker_reset: "clean")
  end

  defp verdicts(report, name) do
    report.results
    |> Enum.filter(&(elem(&1.mutant.function, 0) == name))
    |> Enum.map(&{&1.verdict, &1.detail})
  end
end
