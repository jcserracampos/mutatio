defmodule Mutatio.Worker.Health do
  @moduledoc false

  @grace_ms 200

  @spec snapshot() :: %{
          processes: MapSet.t(pid()),
          tables: non_neg_integer(),
          queued: non_neg_integer()
        }
  def snapshot, do: measure(MapSet.new(Process.list()))

  defp measure(processes) do
    %{
      processes: processes,
      tables: length(:ets.all()),
      queued: processes |> Enum.map(&queued/1) |> Enum.sum()
    }
  end

  defp queued(pid), do: pid |> Process.info(:message_queue_len) |> length_of()
  defp length_of({:message_queue_len, length}), do: length
  defp length_of(nil), do: 0

  @doc "Whether the VM drifted from `baseline` beyond `slack`."
  @spec contaminated?(map(), map(), non_neg_integer()) :: boolean()
  def contaminated?(baseline, current, slack) do
    MapSet.size(MapSet.difference(current.processes, baseline.processes)) > slack or
      current.tables - baseline.tables > slack or
      current.queued - baseline.queued > slack
  end

  @doc "Checks contamination, giving asynchronous clean-up a moment to finish."
  @spec drifted?(map(), non_neg_integer()) :: boolean()
  def drifted?(baseline, slack),
    do: baseline |> contaminated?(snapshot(), slack) |> rechecked?(baseline, slack)

  defp rechecked?(false, _baseline, _slack), do: false

  defp rechecked?(true, baseline, slack) do
    @grace_ms |> Process.sleep() |> settled(baseline, slack)
  end

  defp settled(:ok, baseline, slack), do: contaminated?(baseline, snapshot(), slack)

  @spec due?(non_neg_integer(), pos_integer() | :infinity) :: boolean()
  def due?(_served, :infinity), do: false
  def due?(served, every), do: served >= every
end
