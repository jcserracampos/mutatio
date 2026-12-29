defmodule Mutatio do
  @moduledoc """
  Mutatio is a mutation testing library for Elixir.

  It instruments the code under test, loads each mutant in memory inside
  long-lived worker VMs and runs only the ExUnit tests that cover it.
  """

  @doc "Returns the library version."
  @spec version() :: String.t()
  def version, do: :mutatio |> Application.spec(:vsn) |> to_string()
end
