defmodule Mutatio.Digest do
  @moduledoc false

  @spec of(term()) :: String.t()
  def of(term), do: term |> :erlang.term_to_binary([:deterministic]) |> bytes()

  @spec bytes(iodata()) :: String.t()
  def bytes(data), do: :sha256 |> :crypto.hash(data) |> Base.encode16(case: :lower)

  @doc "Digest of a file's content, or nil when it does not exist."
  @spec file(Path.t()) :: String.t() | nil
  def file(path), do: path |> File.read() |> read()

  defp read({:ok, content}), do: bytes(content)
  defp read({:error, _reason}), do: nil

  @spec files(Path.t(), [Path.t()]) :: %{Path.t() => String.t() | nil}
  def files(root, paths), do: Map.new(paths, &{&1, root |> Path.join(&1) |> file()})
end
