defmodule Mutatio.WorkerBootTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Mutatio.Run
  alias Mutatio.{CLI, Config, FixtureProject}

  @moduletag timeout: 180_000

  @pool_error ~S"""
  ** (Mix) Could not start application shop: exited in: Shop.Application.start(:normal, [])
      ** (EXIT) an exception was raised:
          ** (DBConnection.ConnectionError) connection not available and request was dropped from queue after 4978ms
  """

  describe "boot failure messages" do
    test "names the worker and the exit status" do
      message = CLI.message({:worker_boot_failed, 3, {:error, {:exited, 1, "boom"}}}, "t")

      assert message =~ "Worker 3 failed to boot (status 1)"
      assert message =~ "boom"
      assert Run.message({:worker_boot_failed, 3, {:error, {:exited, 1, "boom"}}}) == message
    end

    test "suggests fewer workers or more connections when the database refuses connections" do
      for output <- [
            @pool_error,
            "** (Postgrex.Error) FATAL 53300 (too_many_connections) too many clients already",
            "** (Postgrex.Error) FATAL 53300 (too_many_connections) remaining connection slots are reserved",
            "** (Postgrex.Error) FATAL 53300 (too_many_connections)"
          ] do
        message = CLI.message({:worker_boot_failed, 2, {:error, {:exited, 1, output}}}, "t")

        assert message =~ "Worker 2 failed to boot"
        assert message =~ "database"
        assert message =~ "Reduce workers"
        assert message =~ "max_connections"
      end
    end

    test "does not mention connections for unrelated boot failures" do
      message = CLI.message({:worker_boot_failed, 1, {:error, {:exited, 1, "boom"}}}, "t")

      refute message =~ "max_connections"
    end

    test "names a worker that does not become ready in time" do
      message = CLI.message({:worker_boot_failed, 4, {:error, :timeout}}, "t")

      assert message =~ "Worker 4 failed to boot"
      assert message =~ "boot_timeout_ms"
    end
  end

  describe "boot failures" do
    test "reports which worker failed to boot" do
      root =
        FixtureProject.create!(%{"test/test_helper.exs" => "raise \"boom\"\n"})

      on_exit(fn -> File.rm_rf(root) end)
      config = [workers: 2] |> Config.new() |> elem(1)

      assert {:error, {:worker_boot_failed, index, {:error, {:exited, _status, output}}}} =
               Mutatio.run(["lib"], config, root: root)

      assert index in [1, 2]
      assert output =~ "boom"
    end
  end
end
