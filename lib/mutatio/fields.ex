defmodule Mutatio.Fields do
  @moduledoc false
  # Normalizes small records written as maps or keyword lists with atom or
  # string keys.

  @spec normalize(term(), [atom()]) :: {:ok, %{atom() => term()}} | {:error, String.t()}
  def normalize(record, allowed) when is_map(record) and not is_struct(record),
    do: record |> Map.to_list() |> pairs(allowed)

  def normalize([_ | _] = record, allowed),
    do: record |> Keyword.keyword?() |> keyword(record, allowed)

  def normalize(_record, _allowed), do: {:error, "expected a map"}

  defp keyword(true, record, allowed), do: pairs(record, allowed)
  defp keyword(false, _record, _allowed), do: {:error, "expected a map"}

  defp pairs(pairs, allowed) do
    pairs
    |> Enum.map(fn {key, value} -> {lookup(key, allowed), key, value} end)
    |> collect()
  end

  defp lookup(key, allowed), do: Enum.find(allowed, &(to_string(&1) == name(key)))

  defp name(key) when is_atom(key) or is_binary(key), do: to_string(key)
  defp name(_key), do: nil

  defp collect(entries), do: entries |> Enum.find(&(elem(&1, 0) == nil)) |> collected(entries)

  defp collected({nil, key, _value}, _entries), do: {:error, "unknown field #{inspect(key)}"}
  defp collected(nil, entries), do: {:ok, Map.new(entries, fn {field, _key, v} -> {field, v} end)}

  @spec text(%{atom() => term()}, atom()) :: {:ok, String.t()} | {:error, String.t()}
  def text(fields, key), do: fields |> Map.get(key) |> present(key)

  defp present(value, key) when is_binary(value),
    do: value |> String.trim() |> non_empty(value, key)

  defp present(_value, key), do: {:error, "#{key} is required"}

  defp non_empty("", _value, key), do: {:error, "#{key} is required"}
  defp non_empty(_trimmed, value, _key), do: {:ok, value}

  @spec optional_text(%{atom() => term()}, atom()) ::
          {:ok, String.t() | nil} | {:error, String.t()}
  def optional_text(fields, key), do: fields |> Map.get(key) |> optional(fields, key)

  defp optional(nil, _fields, _key), do: {:ok, nil}
  defp optional(_value, fields, key), do: text(fields, key)

  @spec date(%{atom() => term()}, atom()) :: {:ok, Date.t() | nil} | {:error, String.t()}
  def date(fields, key), do: fields |> Map.get(key) |> to_date(key)

  defp to_date(nil, _key), do: {:ok, nil}
  defp to_date(%Date{} = date, _key), do: {:ok, date}
  defp to_date(text, key) when is_binary(text), do: text |> Date.from_iso8601() |> parsed(key)
  defp to_date(_value, key), do: {:error, "#{key} must be a YYYY-MM-DD date"}

  defp parsed({:ok, date}, _key), do: {:ok, date}
  defp parsed({:error, _reason}, key), do: {:error, "#{key} must be a YYYY-MM-DD date"}

  @doc "A date is valid through its own day."
  @spec expired?(Date.t() | nil, Date.t()) :: boolean()
  def expired?(nil, _today), do: false
  def expired?(date, today), do: Date.compare(today, date) == :gt

  @doc "Applies `fun` to each item, stopping at the first error."
  @spec map_ok([term()], (term() -> {:ok, term()} | {:error, term()})) ::
          {:ok, [term()]} | {:error, term()}
  def map_ok(items, fun) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} -> item |> fun.() |> step(acc) end)
    |> reversed()
  end

  defp step({:ok, value}, acc), do: {:cont, {:ok, [value | acc]}}
  defp step(error, _acc), do: {:halt, error}

  defp reversed({:ok, acc}), do: {:ok, Enum.reverse(acc)}
  defp reversed(error), do: error
end
