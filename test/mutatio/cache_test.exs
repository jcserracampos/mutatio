defmodule Mutatio.CacheTest do
  use ExUnit.Case, async: true

  import Mutatio.Builders

  alias Mutatio.{Cache, CoverageMap, Inventory, Planner, Verdict}

  describe "usable?/2" do
    test "accepts a cache built in the same environment" do
      assert Cache.usable?(cache(), inventory(%{tests: %{}}))
    end

    test "rejects a missing cache and environment changes" do
      refute Cache.usable?(nil, inventory())
      refute Cache.usable?(cache(), inventory(%{environment: "other"}))
      refute Cache.usable?(cache(), inventory(%{shared: "other"}))
    end
  end

  describe "key/2" do
    test "is stable" do
      assert key(inventory()) == key(inventory())
    end

    test "changes with the mutant, the environment and the covering test" do
      refute key(inventory()) == key(inventory(), mutant(%{id: "m2"}))
      refute key(inventory()) == key(inventory(%{environment: "other"}))
      refute key(inventory()) == key(test_changed("test/sample_test.exs"))
    end

    test "changes with any module the covering tests touch" do
      refute key(inventory()) == key(module_changed(Sample))
      refute key(inventory()) == key(module_changed(Other))
    end

    test "changes when a module coverage cannot observe changes" do
      refute key(put_module(Hidden, "h1")) == key(put_module(Hidden, "h2"))
    end

    test "ignores unrelated changes" do
      assert key(inventory()) == key(module_changed(Unrelated))
      assert key(inventory()) == key(test_changed("test/other_test.exs"))
    end
  end

  describe "split/3" do
    test "reuses a cached kill" do
      assert {[%{verdict: :killed, cached: true, killer: {SampleTest, :one}, covered_by: 1}], []} =
               Cache.split(%{key(inventory()) => {SampleTest, :one}}, jobs(), keys(inventory()))
    end

    test "keeps unknown jobs and annotates them" do
      assert {[], [{_mutant, %{key: key}}]} = Cache.split(%{}, jobs(), keys(inventory()))
      assert key == key(inventory())
    end
  end

  describe "verdicts/1" do
    test "stores only killed verdicts" do
      assert Cache.verdicts(for(verdict <- Verdict.buckets(), do: result(verdict))) ==
               %{"killed" => nil}
    end
  end

  describe "write/2 and read/1" do
    @describetag :tmp_dir

    test "round trips the cache", %{tmp_dir: dir} do
      assert :ok = Cache.write(cache(), Path.join(dir, "cache"))
      assert Cache.read(Path.join(dir, "cache")) == {:ok, cache()}
      assert :ok = Cache.write(cache(%{backend: :cover}), dir)
      assert {:ok, %Cache{backend: :cover}} = Cache.read(dir)
    end

    test "records a versioned manifest", %{tmp_dir: dir} do
      assert %{"format" => 1, "commit" => "abc", "tests" => 2, "verdicts" => 1} =
               dir |> written() |> Path.join("manifest.json") |> File.read!() |> JSON.decode!()
    end

    test "returns nil without a cache", %{tmp_dir: dir} do
      assert {:ok, nil} = Cache.read(dir)
    end

    test "detects corruption", %{tmp_dir: dir} do
      assert {:error, {:corrupt_cache, ^dir}} =
               dir |> written() |> damaged("data.etf") |> Cache.read()

      assert {:error, {:corrupt_cache, ^dir}} = dir |> damaged("manifest.json") |> Cache.read()
    end
  end

  describe "Inventory" do
    test "lists differences" do
      assert Inventory.changed_modules(inventory(), module_changed(Other)) == MapSet.new([Other])

      assert Inventory.changed_tests(inventory(), test_changed("test/new_test.exs")) ==
               MapSet.new(["test/new_test.exs"])
    end

    @tag :tmp_dir
    test "hashes the environment and the test files", %{tmp_dir: dir} do
      assert snapshot(dir, "README.md") == Inventory.new(dir, config(), nil).environment
      assert snapshot(dir, "test/a_test.exs") == Inventory.new(dir, config()).environment
      refute snapshot(dir, "config/config.exs") == Inventory.new(dir, config()).environment
      refute snapshot(dir, "test/support/a.ex") == Inventory.new(dir, config()).environment

      refute Inventory.new(dir, config(seed: 1)).environment ==
               Inventory.new(dir, config()).environment

      assert %{"test/a_test.exs" => _digest} =
               Inventory.new(dir, config(cache_dir: "priv/cache")).tests
    end
  end

  describe "CoverageMap persistence helpers" do
    test "rebuilds an equivalent map" do
      assert rebuilt(coverage()).index == coverage().index
      assert CoverageMap.lines(coverage(), mutant()) == [2]
    end

    test "marks later failures" do
      assert coverage() |> CoverageMap.put_failed([{SampleTest, :one}]) |> CoverageMap.failed() ==
               [{SampleTest, :one}]
    end
  end

  defp rebuilt(map), do: map |> CoverageMap.records() |> CoverageMap.new(map.lines)

  defp keys(inventory), do: Cache.keys(inventory, coverage())

  defp key(inventory, mutant \\ mutant()), do: Cache.key(keys(inventory), hd(jobs([mutant])))

  defp test_changed(file), do: put_in(inventory().tests[file], "changed")
  defp module_changed(module), do: put_in(inventory().modules[module].digest, "changed")

  defp put_module(module, digest),
    do: put_in(inventory().modules[module], %{file: "lib/hidden.ex", digest: digest})

  defp result(verdict),
    do: mutant() |> Planner.decided(verdict, nil, 1) |> Map.put(:key, Atom.to_string(verdict))

  defp written(dir), do: tap(dir, &Cache.write(cache(), &1))
  defp damaged(dir, file), do: tap(dir, &write!(&1, file, "damaged"))

  # Returns the environment digest from before the file was added.
  defp snapshot(dir, file),
    do:
      dir
      |> Inventory.new(config())
      |> Map.fetch!(:environment)
      |> tap(fn _before -> write!(dir, file, "x") end)
end
