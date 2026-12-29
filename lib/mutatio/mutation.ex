defmodule Mutatio.Mutation do
  @moduledoc """
  A single replacement proposed by a mutator for one AST node.
  """

  alias __MODULE__

  @enforce_keys [:variant, :description, :ast]
  defstruct [:variant, :description, :ast]

  @type t :: %Mutation{variant: String.t(), description: String.t(), ast: Macro.t()}

  @doc """
  Builds a mutation.

  `variant` tells apart several replacements of the same node by the same
  mutator and is part of the stable mutant id.
  """
  @spec new(String.t() | atom(), String.t(), Macro.t()) :: t()
  def new(variant, description, ast) when is_binary(description) do
    %Mutation{variant: to_string(variant), description: description, ast: ast}
  end
end
