defmodule Mutatio.LogCallsTest do
  use ExUnit.Case, async: false

  alias Mutatio.{Config, Generator}

  @source ~S"""
  defmodule Billing do
    require Logger

    def charge(amount) do
      Logger.info("charging", amount: amount + 1)
      amount |> Logger.debug()
      AuditLog.write("charged", amount * 2)
      AuditLog.record(amount - 1)
      amount + 3
    end
  end
  """

  describe "mutations inside log calls" do
    test "skips mutations inside Logger calls by default" do
      mutants = mutants([])
      refute Enum.any?(mutants, &inside_logger?/1)
      refute Enum.any?(mutants, &deleted_statement?(&1, "Logger."))
      assert Enum.any?(mutants, &(&1.line == 7))
      assert Enum.any?(mutants, &(&1.line == 9))
    end

    test "skips mutations inside configured modules and module functions" do
      mutants = mutants(ignore_log_calls: [Logger, {AuditLog, :write}])
      refute Enum.any?(mutants, &(&1.line == 7))
      refute Enum.any?(mutants, &deleted_statement?(&1, "AuditLog.write"))
      assert Enum.any?(mutants, &(&1.line == 8))
    end

    test "keeps Logger mutations when the list is empty" do
      mutants = mutants(ignore_log_calls: [])
      assert Enum.any?(mutants, &inside_logger?/1)
      assert Enum.any?(mutants, &deleted_statement?(&1, "Logger."))
    end

    test "rejects invalid entries" do
      assert {:error, {:invalid_config, :ignore_log_calls}} =
               Config.new(ignore_log_calls: ["Logger"])

      assert {:error, {:invalid_config, :ignore_log_calls}} =
               Config.new(ignore_log_calls: [{Logger, "info"}])
    end

    test "defaults to Logger" do
      assert {:ok, config} = Config.new([])
      assert Map.get(config, :ignore_log_calls) == [Logger]
    end
  end

  test "a run applies the configured log calls" do
    root =
      Mutatio.FixtureProject.create!(%{
        "lib/fixture.ex" => ~S"""
        defmodule Fixture do
          require Logger

          def add(a, b) do
            Logger.info("adding", a: a + 1)
            a + b
          end
        end
        """,
        "test/fixture_test.exs" => ~S"""
        defmodule FixtureTest do
          use ExUnit.Case
          test "adds", do: assert(Fixture.add(1, 2) == 3)
        end
        """
      })

    on_exit(fn -> File.rm_rf(root) end)

    assert {:ok, config} = Config.new(workers: 1)
    assert {:ok, report} = Mutatio.run(["lib"], config, root: root)
    refute Enum.any?(report.results, &(&1.mutant.line == 5))
    refute Enum.any?(report.results, &(&1.mutant.original == "1"))
  end

  defp inside_logger?(%{line: line, mutator_id: id}),
    do: line in [5, 6] and not String.starts_with?(id, "statement_deletion:")

  # Statement deletions are reported on the clause line and describe the whole block.
  defp deleted_statement?(%{mutator_id: "statement_deletion:statement_" <> index} = mutant, text) do
    mutant.original
    |> String.split("\n")
    |> Enum.at(String.to_integer(index))
    |> String.contains?(text)
  end

  defp deleted_statement?(_mutant, _text), do: false

  defp mutants(opts) do
    {:ok, _source, mutants} = Generator.generate(@source, "lib/billing.ex", opts)
    mutants
  end
end
