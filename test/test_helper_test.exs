defmodule Mutatio.TestHelperTest do
  use ExUnit.Case, async: false

  alias Mutatio.{Config, FixtureProject}

  @moduletag timeout: 180_000

  @lib ~S"""
  defmodule Shop do
    def price(units), do: units * 10 + bonus()
  def units(amount), do: div(amount, 10)
    def bonus, do: Application.get_env(:fixture, :bonus, 0)
  end
  """

  @helper ~S"""
  ExUnit.start()
  Application.put_env(:fixture, :bonus, 1)
  """

  @tests ~S"""
  defmodule ShopTest do
    use ExUnit.Case

    test "one unit", do: assert(Shop.price(1) == 11)
    test "two units", do: assert(Shop.price(2) == 21)
    test "three units", do: assert(Shop.price(3) == 31)
    test "bonus", do: assert(Shop.bonus() == 1)
    test "units", do: assert(Shop.units(30) == 3)
    test "no units", do: assert(Shop.units(0) == 0)
  end
  """

  setup do
    root =
      FixtureProject.create!(%{
        "lib/fixture.ex" => @lib,
        "test/test_helper.exs" => @helper,
        "test/shop/shop_test.exs" => @tests,
        "test/fixture_test.exs" => ""
      })

    on_exit(fn -> File.rm_rf(root) end)
    %{root: root}
  end

  describe "test helpers" do
    test "loads the helper of the test root when test_paths is a subdirectory", %{root: root} do
      assert {:ok, report} = Mutatio.run(["lib"], config(test_paths: ["test/shop"]), root: root)
      assert report.tests == 6
      assert report.flaky_tests == []
      assert %{killed: killed} = report.counts
      assert killed > 0
    end

    test "loads an explicitly configured helper", %{root: root} do
      FixtureProject.put!(root, %{
        "support/custom_helper.exs" => @helper,
        "test/test_helper.exs" => "ExUnit.start()\n"
      })

      assert {:ok, report} =
               Mutatio.run(
                 ["lib"],
                 config(test_paths: ["test/shop"], test_helper: "support/custom_helper.exs"),
                 root: root
               )

      assert report.flaky_tests == []
    end

    test "refuses a configured helper that does not exist", %{root: root} do
      assert {:error, {:worker_boot_failed, _index, {:error, {:exited, _status, output}}}} =
               Mutatio.run(["lib"], config(test_helper: "test/missing_helper.exs"), root: root)

      assert output =~ "test/missing_helper.exs"
    end
  end

  describe "unhealthy original suite" do
    test "refuses the run when many tests fail on the original code", %{root: root} do
      FixtureProject.put!(root, %{"test/test_helper.exs" => "ExUnit.start()\n"})

      assert {:error, {:unhealthy_suite, 4, 6}} =
               Mutatio.run(["lib"], config(test_paths: ["test/shop"]), root: root)
    end

    test "refuses the baseline when many tests fail on the original code", %{root: root} do
      FixtureProject.put!(root, %{"test/test_helper.exs" => "ExUnit.start()\n"})

      assert {:error, {:unhealthy_suite, 4, 6}} =
               Mutatio.baseline(config(test_paths: ["test/shop"]), root: root)
    end

    test "accepts a higher tolerated share", %{root: root} do
      FixtureProject.put!(root, %{"test/test_helper.exs" => "ExUnit.start()\n"})

      assert {:ok, _report} =
               Mutatio.run(["lib"], config(max_unhealthy_share: 1.0), root: root)
    end

    test "keeps tolerating a single failing test", %{root: root} do
      FixtureProject.put!(root, %{
        "test/shop/broken_test.exs" =>
          "defmodule BrokenShopTest do\n  use ExUnit.Case\n  test \"broken\", do: flunk()\nend\n"
      })

      assert {:ok, report} = Mutatio.run(["lib"], config([]), root: root)
      assert report.flaky_tests == [{BrokenShopTest, :"test broken"}]
    end
  end

  defp config(overrides) do
    [workers: 1, timeout: [floor_ms: 400]]
    |> Keyword.merge(overrides)
    |> Config.new()
    |> elem(1)
  end
end
