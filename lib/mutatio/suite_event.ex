defmodule Mutatio.SuiteEvent do
  @moduledoc false

  @type summary :: %{
          id: {module(), atom()},
          file: String.t(),
          outcome: atom(),
          duration_us: non_neg_integer()
        }

  @spec summarize(map()) :: summary()
  def summarize(%{module: module, name: name, state: state, time: time, tags: tags}) do
    %{
      id: {module, name},
      file: Map.get(tags, :file, ""),
      outcome: outcome(state),
      duration_us: time
    }
  end

  @spec ran?(map()) :: boolean()
  def ran?(%{state: {kind, _reason}}) when kind in [:excluded, :skipped], do: false
  def ran?(_test), do: true

  defp outcome(nil), do: :passed
  defp outcome({:excluded, _reason}), do: :excluded
  defp outcome({:skipped, _reason}), do: :excluded
  defp outcome({:failed, failures}), do: failures |> Enum.any?(&timeout?/1) |> failure()
  defp outcome({:invalid, _module}), do: :failed

  defp timeout?({_kind, %ExUnit.TimeoutError{}, _stack}), do: true
  defp timeout?(_failure), do: false

  defp failure(true), do: :timeout
  defp failure(false), do: :failed
end
