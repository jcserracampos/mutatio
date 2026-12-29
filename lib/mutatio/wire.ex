defmodule Mutatio.Wire do
  @moduledoc false

  @marker "@@mutatio:"

  @spec encode(term()) :: iodata()
  def encode(term), do: ["\n", @marker, term |> :erlang.term_to_binary() |> Base.encode64(), "\n"]

  @spec decode(binary()) :: {:ok, term()} | :noise
  def decode(@marker <> payload),
    do: {:ok, payload |> String.trim() |> Base.decode64!() |> :erlang.binary_to_term()}

  def decode(line), do: line |> :binary.match(@marker) |> split(line)

  defp split(:nomatch, _line), do: :noise

  defp split({offset, _size}, line),
    do: line |> binary_part(offset, byte_size(line) - offset) |> decode()
end
