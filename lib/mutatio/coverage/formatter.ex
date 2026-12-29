defmodule Mutatio.Coverage.Formatter do
  @moduledoc false
  # Collects per-test coverage during a serial pass. Hits recorded between the
  # start of a test module and its first test, and after its last test, come
  # from setup_all and are attributed to every test of the module.

  use GenServer

  alias __MODULE__
  alias Mutatio.Coverage.{Backend, Barrier}
  alias Mutatio.SuiteEvent

  defstruct [:backend, :sink, modules: [], shared: [], finished: []]

  @spec deliver(pid(), term()) :: :ok
  def deliver(pid, event), do: GenServer.call(pid, event, :infinity)

  @impl true
  def init(opts) do
    opts
    |> Keyword.fetch!(:mutatio_coverage)
    |> new()
    |> tap(fn _state -> Barrier.register(self()) end)
    |> reply_init()
  end

  defp new({backend, modules, sink}),
    do: %Formatter{backend: backend, modules: modules, sink: sink}

  defp reply_init(state), do: {:ok, state}

  @impl true
  def handle_call(event, _from, state), do: {:reply, :ok, handle(event, state)}

  defp handle({:module_started, _module}, state) do
    state
    |> tap(&reset/1)
    |> struct!(shared: [], finished: [])
  end

  defp handle({:test_started, test}, state), do: test |> SuiteEvent.ran?() |> started(state)

  defp handle({:test_finished, test}, state),
    do: test |> SuiteEvent.ran?() |> finished(test, state)

  defp handle({:module_finished, _module}, state), do: state |> absorb() |> flush()
  defp handle(_event, state), do: state

  defp started(true, state), do: absorb(state)
  defp started(false, state), do: state

  defp finished(true, test, state) do
    %{state | finished: [{SuiteEvent.summarize(test), take(state)} | state.finished]}
  end

  defp finished(false, test, state) do
    tap(state, fn _state -> send(state.sink, {:mutatio_test, SuiteEvent.summarize(test), []}) end)
  end

  defp absorb(state), do: %{state | shared: Enum.uniq(take(state) ++ state.shared)}

  defp flush(%Formatter{finished: finished, shared: shared, sink: sink} = state) do
    tap(state, fn _state ->
      Enum.each(finished, fn {summary, hits} ->
        send(sink, {:mutatio_test, summary, Enum.uniq(shared ++ hits)})
      end)
    end)
  end

  defp take(state), do: Backend.take(state.backend, state.modules)
  defp reset(state), do: Backend.reset(state.backend, state.modules)
end
