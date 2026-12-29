defmodule Mutatio.Flaky do
  @moduledoc false
  # Known flaky tests from the `flaky` setting.

  alias Mutatio.Fields

  @type t :: %{test: String.t(), owner: String.t() | nil, expires_on: Date.t() | nil}

  @spec new(term()) :: {:ok, [t()]} | {:error, String.t()}
  def new(entries) when is_list(entries), do: Fields.map_ok(entries, &entry/1)
  def new(_other), do: {:error, "flaky must be a list"}

  defp entry(test) when is_binary(test), do: {:ok, %{test: test, owner: nil, expires_on: nil}}

  defp entry(record) do
    with {:ok, fields} <- Fields.normalize(record, [:test, :owner, :expires_on]),
         {:ok, test} <- Fields.text(fields, :test),
         {:ok, owner} <- Fields.text(fields, :owner),
         {:ok, date} <- Fields.date(fields, :expires_on) do
      dated(%{test: test, owner: owner, expires_on: date})
    end
  end

  defp dated(%{expires_on: nil}), do: {:error, "expires_on is required"}
  defp dated(entry), do: {:ok, entry}

  @spec label(t() | String.t()) :: String.t()
  def label(%{test: test}), do: test
  def label(test) when is_binary(test), do: test

  @spec warnings([t()], Date.t()) :: [String.t()]
  def warnings(entries, today) do
    for %{test: test, owner: owner, expires_on: date} <- entries,
        Fields.expired?(date, today),
        do: "EXPIRED FLAKY TEST: #{test} (owner #{owner}) expired on #{date}"
  end
end
