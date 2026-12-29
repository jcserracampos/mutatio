defmodule Mutatio.Coverage.Barrier do
  @moduledoc false
  # ExUnit delivers formatter events asynchronously. During the coverage pass the
  # delivery inside ExUnit's event manager is redirected here, so the suite waits
  # until the coverage formatter has handled each boundary event.

  alias Mutatio.Beam
  alias Mutatio.Coverage.Formatter

  @manager ExUnit.EventManager
  @key {__MODULE__, :formatter}

  @spec install() :: {:ok, {charlist(), binary()}} | {:error, term()}
  def install do
    with {:ok, original} <- Beam.original(@manager),
         {:ok, forms} <- Beam.forms(@manager),
         {:ok, patched} <- patch(forms, rewrite(forms)),
         {:ok, @manager, binary} <- :compile.forms(patched, [:binary, :return_errors]) do
      {original, binary} |> swap()
    end
  end

  @spec remove({charlist(), binary()}) :: :ok
  def remove({path, binary}) do
    @manager |> Beam.load(path, binary) |> tap(fn :ok -> :persistent_term.erase(@key) end)
  end

  defp swap({{path, _original} = original, binary}),
    do: loaded(Beam.load(@manager, path, binary), original)

  defp loaded(:ok, original), do: {:ok, original}

  defp patch(forms, forms), do: {:error, :unsupported_ex_unit}
  defp patch(_forms, patched), do: {:ok, patched}

  defp rewrite({:remote, meta, {:atom, m1, GenServer}, {:atom, m2, :cast}}) do
    {:remote, meta, {:atom, m1, __MODULE__}, {:atom, m2, :deliver}}
  end

  defp rewrite(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> rewrite() |> List.to_tuple()

  defp rewrite(list) when is_list(list), do: Enum.map(list, &rewrite/1)
  defp rewrite(other), do: other

  @doc false
  def register(pid), do: :persistent_term.put(@key, pid)

  @doc false
  def registered?(pid), do: :persistent_term.get(@key, nil) == pid

  @doc false
  def deliver(pid, event), do: pid |> registered?() |> forward(pid, event)

  defp forward(true, pid, event), do: Formatter.deliver(pid, event)
  defp forward(false, pid, event), do: GenServer.cast(pid, event)
end
