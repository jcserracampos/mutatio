defmodule Mutatio.Beam do
  @moduledoc false

  @spec forms(module()) :: {:ok, [tuple()]} | {:error, term()}
  def forms(module), do: module |> :code.which() |> chunk(module)

  defp chunk(path, module) when is_list(path) do
    path |> :beam_lib.chunks([:debug_info]) |> abstract(module)
  end

  defp chunk(other, _module), do: {:error, {:no_beam_file, other}}

  defp abstract({:ok, {module, [debug_info: {:debug_info_v1, backend, data}]}}, module) do
    backend.debug_info(:erlang_v1, module, data, [])
  end

  defp abstract(other, module), do: {:error, {:no_debug_info, module, other}}

  @spec load(module(), charlist(), binary()) :: :ok
  def load(module, path, binary) do
    module
    |> :code.purge()
    |> replace(module, path, binary)
  end

  defp replace(_purged, module, path, binary) do
    module |> :code.load_binary(path, binary) |> loaded()
  end

  defp loaded({:module, _module}), do: :ok

  @spec original(module()) :: {:ok, {charlist(), binary()}} | {:error, :not_found}
  def original(module), do: module |> :code.get_object_code() |> object()

  defp object({_module, binary, path}), do: {:ok, {path, binary}}
  defp object(:error), do: {:error, :not_found}
end
