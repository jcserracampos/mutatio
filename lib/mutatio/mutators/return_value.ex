defmodule Mutatio.Mutators.ReturnValue do
  @moduledoc "Replaces the value returned by a function clause."

  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @skipped [
    :raise,
    :reraise,
    :throw,
    :exit,
    :case,
    :cond,
    :if,
    :unless,
    :with,
    :receive,
    :try,
    :=
  ]
  @impl true
  def id, do: "return_value"

  @impl true
  def positions, do: [:body]

  @impl true
  def mutate({:__block__, meta, statements}, _context)
      when is_list(statements) and statements != [] do
    statements
    |> List.last()
    |> replacement()
    |> Enum.map(fn {value, label} ->
      Mutation.new(
        "replace",
        "return #{label}",
        {:__block__, meta, List.replace_at(statements, -1, value)}
      )
    end)
  end

  def mutate(body, _context) do
    body
    |> replacement()
    |> Enum.map(fn {value, label} -> Mutation.new("replace", "return #{label}", value) end)
  end

  defp replacement(nil), do: [{true, "true"}]
  defp replacement(value) when is_boolean(value), do: [{!value, "#{!value}"}]
  defp replacement({form, _meta, _args}) when form in @skipped, do: []
  defp replacement(_body), do: [{nil, "nil"}]
end
