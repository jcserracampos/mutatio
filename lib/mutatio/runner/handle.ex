defmodule Mutatio.Runner.Handle do
  @moduledoc false
  # The coordinator's end of a worker OS process. All calls must come from the
  # process that booted it.

  alias __MODULE__
  alias Mutatio.{Config, Wire}

  @line_bytes 4096
  @log_lines 40
  @grace_ms 30_000

  defstruct [:port, :os_pid, :index]

  @type t :: %Handle{port: port(), os_pid: String.t() | nil, index: pos_integer()}

  @spec boot(pos_integer(), map()) :: {:ok, t()} | {:error, term()}
  def boot(index, %{config: config, root: root, sources: sources, code_paths: code_paths}) do
    root
    |> open(code_paths, env(index, config))
    |> attach(index)
    |> send_frame({:init, worker_config(config), sources})
    |> await_ready(config.boot_timeout_ms)
  end

  defp worker_config(%Config{} = config) do
    Map.take(config, [
      :test_paths,
      :test_helper,
      :recycle_every,
      :contamination_slack,
      :worker_reset
    ])
  end

  defp open(root, code_paths, env) do
    Port.open({:spawn_executable, System.find_executable("elixir")}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      :use_stdio,
      :hide,
      {:line, @line_bytes},
      {:cd, root},
      {:env, env},
      {:args, args(code_paths)}
    ])
  end

  defp args(code_paths) do
    ["-S", "mix", "run", "--no-start", "--no-compile", "--no-deps-check", "-e", entry(code_paths)]
  end

  defp entry(code_paths) do
    "Enum.each(#{inspect(code_paths)}, &:code.add_pathz(String.to_charlist(&1))); Mutatio.Worker.main()"
  end

  @doc false
  @spec env(pos_integer(), Config.t()) :: [{charlist(), charlist() | false}]
  def env(index, %Config{partition: partition}) do
    [
      {~c"MIX_ENV", ~c"test"},
      {~c"ERL_CRASH_DUMP_SECONDS", ~c"0"} | partition_env(partition, index)
    ]
  end

  defp partition_env(false, _index), do: []

  defp partition_env(true, index),
    do: [{~c"MIX_TEST_PARTITION", String.to_charlist(partition(index))}]

  defp partition(index), do: System.get_env("MIX_TEST_PARTITION", "") <> Integer.to_string(index)

  defp attach(port, index) do
    %Handle{port: port, index: index, os_pid: port |> Port.info(:os_pid) |> os_pid()}
  end

  defp os_pid({:os_pid, pid}), do: Integer.to_string(pid)
  defp os_pid(nil), do: nil

  defp send_frame(%Handle{port: port} = handle, term) do
    handle |> tap(fn _handle -> command(port, Wire.encode(term)) end)
  end

  defp command(port, data), do: port |> Port.info() |> command_open(port, data)
  defp command_open(nil, _port, _data), do: :closed
  defp command_open(_info, port, data), do: port |> Port.command(data) |> sent()

  defp sent(true), do: :sent

  defp await_ready(handle, timeout), do: handle |> await(deadline(timeout)) |> ready(handle)

  defp ready({:ok, {:ready, %{os_pid: pid}}}, handle), do: {:ok, %{handle | os_pid: pid}}
  defp ready(other, handle), do: handle |> stop() |> boot_failed(other, handle.index)

  defp boot_failed(:ok, reason, index), do: {:error, {:worker_boot_failed, index, reason}}

  @doc "Sends a request and waits for the reply."
  @spec request(t(), term(), timeout()) :: {:ok, term()} | {:error, term()}
  def request(handle, term, timeout), do: handle |> send_frame(term) |> await(deadline(timeout))

  @doc "Upper bound kept by the coordinator for one mutant evaluation."
  @spec budget(map()) :: pos_integer()
  def budget(job),
    do: job.compile_timeout_ms + job.timeout_ms * (length(job.stages) + 1) + @grace_ms

  defp deadline(:infinity), do: :infinity
  defp deadline(timeout), do: System.monotonic_time(:millisecond) + timeout

  defp remaining(:infinity), do: :infinity
  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  defp await(%Handle{port: port}, deadline), do: listen(port, deadline, %{partial: [], log: []})

  defp listen(port, deadline, acc) do
    receive do
      {^port, {:data, {:noeol, chunk}}} ->
        listen(port, deadline, %{acc | partial: [chunk | acc.partial]})

      {^port, {:data, {:eol, chunk}}} ->
        acc.partial |> line(chunk) |> Wire.decode() |> received(port, deadline, acc, chunk)

      {^port, {:exit_status, status}} ->
        {:error, {:exited, status, acc.log |> Enum.reverse() |> Enum.join("\n")}}
    after
      remaining(deadline) -> {:error, :timeout}
    end
  end

  defp line(partial, chunk), do: [chunk | partial] |> Enum.reverse() |> IO.iodata_to_binary()

  defp received({:ok, term}, _port, _deadline, _acc, _chunk), do: {:ok, term}

  defp received(:noise, port, deadline, acc, chunk) do
    listen(port, deadline, %{partial: [], log: [chunk | Enum.take(acc.log, @log_lines - 1)]})
  end

  @spec stop(t() | nil) :: :ok
  def stop(nil), do: :ok

  def stop(%Handle{port: port, os_pid: pid}) do
    pid |> kill() |> close(port) |> drain(port)
  end

  defp kill(nil), do: :ok
  defp kill(pid), do: "kill" |> System.cmd(["-9", pid], stderr_to_stdout: true) |> ignored()

  defp ignored(_result), do: :ok

  defp close(:ok, port), do: port |> Port.info() |> close_open(port)
  defp close_open(nil, _port), do: :ok
  defp close_open(_info, port), do: port |> Port.close() |> ignored()

  defp drain(:ok, port) do
    receive do
      {^port, _message} -> drain(:ok, port)
    after
      0 -> :ok
    end
  end
end
