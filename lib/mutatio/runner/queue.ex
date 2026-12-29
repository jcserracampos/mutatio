defmodule Mutatio.Runner.Queue do
  @moduledoc false

  use GenServer

  alias __MODULE__

  defstruct items: :queue.new(), done: 0, progress: nil

  def start_link(jobs, progress), do: GenServer.start_link(Queue, {jobs, progress})
  def next(queue), do: GenServer.call(queue, :next)
  def completed(queue), do: GenServer.call(queue, :completed)
  def stop(queue), do: GenServer.stop(queue)

  @impl true
  def init({jobs, progress}), do: {:ok, %Queue{items: :queue.from_list(jobs), progress: progress}}

  @impl true
  def handle_call(:next, _from, state), do: state.items |> :queue.out() |> taken(state)

  def handle_call(:completed, _from, %Queue{done: done} = state) do
    {:reply, :ok, %{state | done: done + 1} |> tap(&report/1)}
  end

  defp taken({:empty, _items}, state), do: {:reply, :empty, state}
  defp taken({{:value, job}, items}, state), do: {:reply, {:ok, job}, %{state | items: items}}

  defp report(%Queue{progress: nil}), do: :ok
  defp report(%Queue{progress: progress, done: done}), do: progress.(done)
end
