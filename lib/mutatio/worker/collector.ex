defmodule Mutatio.Worker.Collector do
  @moduledoc false
  # ExUnit formatter that forwards the outcome of every executed test.

  use GenServer

  alias __MODULE__
  alias Mutatio.SuiteEvent

  defstruct [:sink]

  @impl true
  def init(opts), do: {:ok, %Collector{sink: Keyword.fetch!(opts, :mutatio_sink)}}

  @impl true
  def handle_cast({:test_finished, test}, %Collector{sink: sink} = state) do
    test |> SuiteEvent.ran?() |> forward(test, sink) |> noreply(state)
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp forward(true, test, sink), do: send(sink, {:mutatio_result, SuiteEvent.summarize(test)})
  defp forward(false, _test, _sink), do: :ignored

  defp noreply(_message, state), do: {:noreply, state}
end
