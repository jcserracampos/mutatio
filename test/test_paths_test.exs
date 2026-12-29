defmodule Mutatio.TestPathsTest do
  use ExUnit.Case, async: false

  alias Mutatio.{Config, FixtureProject}

  @moduletag timeout: 180_000

  @lib ~S"""
  defmodule Shop do
    def price(units), do: units * 10
    def units(amount), do: div(amount, 10)
  end
  """

  @shop ~S"""
  defmodule ShopTest do
    use ExUnit.Case

    test "one unit", do: assert(Shop.price(1) == 10)
    test "two units", do: assert(Shop.price(2) == 20)
    test "units", do: assert(Shop.units(30) == 3)
  end
  """

  @other ~S"""
  defmodule OtherShopTest do
    use ExUnit.Case

    test "no units", do: assert(Shop.units(0) == 0)
  end
  """

  setup do
    root =
      FixtureProject.create!(%{
        "lib/fixture.ex" => @lib,
        "test/shop/shop_test.exs" => @shop,
        "test/shop/other_shop_test.exs" => @other,
        "test/fixture_test.exs" => ""
      })

    on_exit(fn -> File.rm_rf(root) end)
    %{root: root}
  end

  describe "test_paths" do
    test "accepts a single test file", %{root: root} do
      assert {:ok, report} =
               Mutatio.run(["lib"], config(test_paths: ["test/shop/shop_test.exs"]), root: root)

      assert report.tests == 3
    end

    test "accepts files and directories together", %{root: root} do
      assert {:ok, report} =
               Mutatio.run(
                 ["lib"],
                 config(test_paths: ["test/shop/other_shop_test.exs", "test/shop"]),
                 root: root
               )

      assert report.tests == 4
    end

    test "refuses a path that matches no test", %{root: root} do
      assert {:error, {:no_tests, ["test/missing"]}} =
               Mutatio.run(["lib"], config(test_paths: ["test/missing"]), root: root)
    end

    test "refuses a file that is not a test file", %{root: root} do
      assert {:error, {:no_tests, ["test/test_helper.exs"]}} =
               Mutatio.run(["lib"], config(test_paths: ["test/test_helper.exs"]), root: root)
    end

    test "refuses the baseline when a path matches no test", %{root: root} do
      assert {:error, {:no_tests, ["test/shop/none_test.exs"]}} =
               Mutatio.baseline(config(test_paths: ["test/shop/none_test.exs"]), root: root)
    end
  end

  defp config(overrides) do
    [workers: 1, timeout: [floor_ms: 400]]
    |> Keyword.merge(overrides)
    |> Config.new()
    |> elem(1)
  end
end
