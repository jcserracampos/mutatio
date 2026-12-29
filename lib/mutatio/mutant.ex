defmodule Mutatio.Mutant do
  @moduledoc "A concrete mutation of one source file."

  alias __MODULE__
  alias Mutatio.AST

  defstruct [
    :id,
    :mutator_id,
    :module,
    :function,
    :clause_index,
    :file,
    :line,
    :description,
    :original,
    :mutated,
    label: nil,
    path: [],
    spans: [],
    fallback_spans: [],
    reach_spans: [],
    edits: []
  ]

  @type span :: {pos_integer(), pos_integer()}
  @type t :: %Mutant{
          id: String.t() | nil,
          mutator_id: String.t(),
          module: module(),
          function: {atom(), arity()} | {:attribute, atom()},
          clause_index: non_neg_integer(),
          file: String.t(),
          line: pos_integer(),
          description: String.t(),
          original: String.t(),
          mutated: String.t(),
          path: [non_neg_integer()],
          spans: [span()],
          fallback_spans: [span()],
          reach_spans: [span()],
          edits: [{[non_neg_integer()], Macro.t()}],
          label: String.t() | nil
        }

  @spec new(map()) :: t()
  def new(attrs), do: struct!(Mutant, attrs)

  @doc "Applies the mutant's edits to the AST it was generated from."
  @spec apply(t(), Macro.t()) :: Macro.t()
  def apply(%Mutant{edits: edits}, ast) do
    Enum.reduce(edits, ast, fn {path, replacement}, acc -> AST.put(acc, path, replacement) end)
  end

  @doc "Human readable location."
  @spec location(t()) :: String.t()
  def location(%Mutant{label: label}) when is_binary(label), do: label

  def location(%Mutant{function: {:attribute, name}, module: module}),
    do: "#{inspect(module)}.@#{name}"

  def location(%Mutant{function: {name, arity}, module: module, clause_index: index}) do
    "#{inspect(module)}.#{name}/#{arity}##{index}"
  end
end
