defmodule Mutatio.Isolation do
  @moduledoc false

  @doc "Runs `fun` in a supervised, unlinked task."
  @spec call(term(), (term() -> term()), timeout()) :: {:ok, term()} | {:error, term()}
  def call(argument, fun, timeout \\ 60_000) do
    Mutatio.TaskSupervisor
    |> Task.Supervisor.async_nolink(fn -> fun.(argument) end)
    |> await(timeout)
  end

  defp await(task, timeout), do: task |> Task.yield(timeout) |> outcome(task)

  defp outcome({:ok, value}, _task), do: {:ok, value}
  defp outcome({:exit, reason}, _task), do: {:error, {:crashed, reason}}
  defp outcome(nil, task), do: task |> Task.shutdown(:brutal_kill) |> timed_out()

  defp timed_out(_result), do: {:error, :timeout}

  @doc false
  def eval_file([path]), do: path |> Code.eval_file() |> elem(0)

  @doc "Starts the task supervisor used by `call/3` when it is not running."
  @spec ensure_started() :: :ok
  def ensure_started, do: Mutatio.TaskSupervisor |> Process.whereis() |> start()

  defp start(nil) do
    [name: Mutatio.TaskSupervisor]
    |> Task.Supervisor.start_link()
    |> started()
  end

  defp start(_pid), do: :ok

  defp started({:ok, pid}), do: pid |> Process.unlink() |> detached()
  defp started({:error, {:already_started, _pid}}), do: :ok

  defp detached(true), do: :ok
end
