defmodule Mutatio.Mutator do
  @moduledoc """
  Behaviour for mutation operators.

  Mutatio walks every function clause and calls `c:mutate/2` for each node.
  The mutator returns the replacements it proposes for that node. The result
  must be a pure function of its arguments so mutators can be unit tested
  with `quote/1`.

      defmodule MyApp.Mutators.Lock do
        @behaviour Mutatio.Mutator

        alias Mutatio.Mutation

        @impl true
        def id, do: "lock"

        @impl true
        def mutate({{:., _, [{:__aliases__, _, [:Repo]}, :lock!]}, meta, [query]}, _context) do
          [Mutation.new(:drop, "drop lock", {{:., meta, [{:__aliases__, meta, [:Repo]}, :all]}, [query]})]
        end

        def mutate(_node, _context), do: []
      end

  Enable a custom mutator in `.mutatio.exs` with
  `mutators: [:core, MyApp.Mutators.Lock]`.
  """

  @typedoc """
  Where the node sits:

    * `:expr` - an ordinary expression
    * `:guard` - inside a guard
    * `:piped` - the call on the right side of `|>` (its first argument is implicit)
    * `:table` - a literal inside a module attribute
    * `:head` - a guarded function head `head when guard`
    * `:body` - the whole body of a function clause
    * `:clauses` - the list of all clauses of a function with more than one clause
  """
  @type position :: :expr | :guard | :piped | :table | :head | :body | :clauses

  @type context :: %{
          required(:position) => position(),
          optional(:module) => module(),
          optional(:function) => {atom(), arity()},
          optional(:clause_index) => non_neg_integer(),
          optional(:file) => String.t()
        }

  @doc "Stable identifier of this mutator."
  @callback id() :: String.t()

  @doc "Returns the replacements proposed for `node`."
  @callback mutate(node :: Macro.t(), context()) :: [Mutatio.Mutation.t()]

  @doc "Positions this mutator handles. Defaults to `[:expr]`."
  @callback positions() :: [position()]

  @optional_callbacks positions: 0

  @doc false
  @spec positions(module()) :: [position()]
  def positions(mutator) do
    mutator
    |> Code.ensure_loaded!()
    |> function_exported?(:positions, 0)
    |> declared_positions(mutator)
  end

  defp declared_positions(true, mutator), do: mutator.positions()
  defp declared_positions(false, _mutator), do: [:expr]
end
