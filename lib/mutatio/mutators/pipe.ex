defmodule Mutatio.Mutators.Pipe do
  @moduledoc "Removes a stage from a pipeline."

  @behaviour Mutatio.Mutator

  alias Mutatio.AST
  alias Mutatio.Mutation

  @impl true
  def id, do: "pipe"

  @impl true
  def positions, do: [:expr]

  @impl true
  def mutate({:|>, _meta, [input, stage]}, _context) do
    [Mutation.new("remove", "remove pipe stage #{stage_name(stage)}", input)]
  end

  def mutate(_node, _context), do: []

  defp stage_name({{:., _dot, [_receiver, name]}, _meta, _args}) when is_atom(name), do: "#{name}"
  defp stage_name({name, _meta, _args}) when is_atom(name), do: "#{name}"
  defp stage_name(stage), do: stage |> AST.render() |> String.slice(0, 40)
end
