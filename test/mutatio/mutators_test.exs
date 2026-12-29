defmodule Mutatio.MutatorsTest do
  use ExUnit.Case, async: true

  alias Mutatio.{AST, Mutation, Mutator, Mutators}

  alias Mutatio.Mutators.{
    Arithmetic,
    Boolean,
    Boundary,
    CaseClause,
    Comparison,
    CondClause,
    EnumSemantics,
    ExtendedMath,
    FunctionCall,
    Guard,
    Literal,
    MapSemantics,
    NegateConditional,
    Pipe,
    ResultTuple,
    ReturnValue,
    StatementDeletion,
    WithClause
  }

  describe "Arithmetic" do
    test "Arithmetic rewrites a + b" do
      assert "a - b" |> canon() |> produced?(Arithmetic, :expr, "a + b")
    end

    test "Arithmetic rewrites a * b" do
      assert "a / b" |> canon() |> produced?(Arithmetic, :expr, "a * b")
    end

    test "Arithmetic rewrites +(b)" do
      assert "-(b)" |> canon() |> produced?(Arithmetic, :piped, "+(b)")
    end
  end

  describe "Comparison" do
    test "Comparison rewrites a == b" do
      assert "a != b" |> canon() |> produced?(Comparison, :expr, "a == b")
    end

    test "Comparison rewrites a >= b" do
      assert "a < b" |> canon() |> produced?(Comparison, :guard, "a >= b")
    end
  end

  describe "Boundary" do
    test "Boundary rewrites a > b" do
      assert "a >= b" |> canon() |> produced?(Boundary, :expr, "a > b")
    end

    test "Boundary rewrites a <= b" do
      assert "a < b" |> canon() |> produced?(Boundary, :guard, "a <= b")
    end
  end

  describe "Boolean" do
    test "Boolean rewrites true" do
      assert "false" |> canon() |> produced?(Boolean, :expr, "true")
    end

    test "Boolean rewrites a and b" do
      assert "a or b" |> canon() |> produced?(Boolean, :guard, "a and b")
    end

    test "Boolean rewrites a || b" do
      assert "a && b" |> canon() |> produced?(Boolean, :expr, "a || b")
    end

    test "Boolean rewrites not a" do
      assert "a" |> canon() |> produced?(Boolean, :expr, "not a")
    end
  end

  describe "NegateConditional" do
    test "NegateConditional rewrites if(a, do: b)" do
      assert "if(!a, do: b)" |> canon() |> produced?(NegateConditional, :expr, "if(a, do: b)")
    end

    test "NegateConditional rewrites cond do" do
      assert "cond do\n !a -> b\n true -> c\nend"
             |> canon()
             |> produced?(NegateConditional, :expr, "cond do\n a -> b\n true -> c\nend")
    end
  end

  describe "Literal" do
    test "Literal rewrites 3" do
      assert "4" |> canon() |> produced?(Literal, :expr, "3")
    end

    test "Literal rewrites 1.5" do
      assert "2.5" |> canon() |> produced?(Literal, :expr, "1.5")
    end

    test "Literal rewrites \"ab\"" do
      assert "\"\"" |> canon() |> produced?(Literal, :expr, "\"ab\"")
    end

    test "Literal rewrites \"\"" do
      assert "\"x\"" |> canon() |> produced?(Literal, :expr, "\"\"")
    end

    test "Literal rewrites [a, b]" do
      assert "[b]" |> canon() |> produced?(Literal, :expr, "[a, b]")
    end

    test "Literal rewrites :ok_ish" do
      assert ":ok_ish_x" |> canon() |> produced?(Literal, :expr, ":ok_ish")
    end

    test "Literal rewrites -2" do
      assert "2" |> canon() |> produced?(Literal, :expr, "-2")
    end

    test "Literal rewrites \"AB\"" do
      assert "\"ABx\"" |> canon() |> produced?(Literal, :table, "\"AB\"")
    end

    test "leaves reserved atoms alone" do
      assert Literal.mutate(:ok, %{position: :expr}) == []
      assert Literal.mutate(String, %{position: :expr}) == []
      assert Literal.mutate(nil, %{position: :expr}) == []
    end
  end

  describe "ReturnValue" do
    test "ReturnValue rewrites a + b" do
      assert "nil" |> canon() |> produced?(ReturnValue, :body, "a + b")
    end

    test "ReturnValue rewrites do_it()" do
      assert "do_it()\nnil" |> canon() |> produced?(ReturnValue, :body, "do_it()\na")
    end

    test "ReturnValue rewrites nil" do
      assert "true" |> canon() |> produced?(ReturnValue, :body, "nil")
    end
  end

  describe "StatementDeletion" do
    test "StatementDeletion rewrites log()" do
      assert "a" |> canon() |> produced?(StatementDeletion, :expr, "log()\na")
    end

    test "keeps binding statements" do
      assert StatementDeletion.mutate(parse("x = f()\nx"), %{position: :expr}) == []
    end

    test "deletes one function clause" do
      assert [%Mutation{ast: [2]}] =
               StatementDeletion.mutate([1, 2], %{position: :clauses, clause_index: 0})
    end
  end

  describe "FunctionCall" do
    test "FunctionCall rewrites String.trim(a)" do
      assert "a" |> canon() |> produced?(FunctionCall, :expr, "String.trim(a)")
    end

    test "FunctionCall rewrites a call whose name starts with one underscore" do
      assert "_combine(b, a)" |> canon() |> produced?(FunctionCall, :expr, "_combine(a, b)")
    end

    test "FunctionCall rewrites combine(a, b)" do
      assert "combine(b, a)" |> canon() |> produced?(FunctionCall, :expr, "combine(a, b)")
    end

    test "FunctionCall ignores blocks of statements" do
      assert {:ok, block} = AST.parse("x = a + 1\ny = a * 2\nx + y", "b.ex")
      assert [] = FunctionCall.mutate(block, %{position: :expr})
    end

    test "FunctionCall ignores module aliases" do
      assert {:ok, aliases} = AST.parse("Billing.Invoices.Line", "b.ex")
      assert [] = FunctionCall.mutate(aliases, %{position: :expr})
    end

    test "FunctionCall ignores the current module" do
      assert [] =
               FunctionCall.mutate({:__MODULE__, [], [{:a, [], nil}, {:b, [], nil}]}, %{
                 position: :expr
               })
    end
  end

  describe "Pipe" do
    test "Pipe rewrites a |> b()" do
      assert "a" |> canon() |> produced?(Pipe, :expr, "a |> b()")
    end
  end

  describe "Guard" do
    test "Guard rewrites f(a) when a > 0" do
      assert "f(a)" |> canon() |> produced?(Guard, :head, "f(a) when a > 0")
    end
  end

  describe "CaseClause" do
    test "CaseClause rewrites case a do" do
      assert "case a do\n _ -> 3\nend"
             |> canon()
             |> produced?(CaseClause, :expr, "case a do\n 1 -> 2\n _ -> 3\nend")
    end
  end

  describe "CondClause" do
    test "CondClause rewrites cond do" do
      assert "cond do\n true -> 3\nend"
             |> canon()
             |> produced?(CondClause, :expr, "cond do\n a -> 2\n true -> 3\nend")
    end
  end

  describe "WithClause" do
    test "WithClause rewrites with :ok <- a(), {:ok, b} <- b(), do: b" do
      assert "with {:ok, b} <- b(), do: b"
             |> canon()
             |> produced?(WithClause, :expr, "with :ok <- a(), {:ok, b} <- b(), do: b")
    end

    test "WithClause rewrites with {:ok, b} <- b() do" do
      assert "with {:ok, b} <- b() do\n b\nelse\n :b -> 2\nend"
             |> canon()
             |> produced?(
               WithClause,
               :expr,
               "with {:ok, b} <- b() do\n b\nelse\n :a -> 1\n :b -> 2\nend"
             )
    end
  end

  describe "ResultTuple" do
    test "ResultTuple rewrites {:ok, a}" do
      assert "{:error, a}" |> canon() |> produced?(ResultTuple, :expr, "{:ok, a}")
    end

    test "ResultTuple rewrites {:error, a}" do
      assert "{:ok, a}" |> canon() |> produced?(ResultTuple, :expr, "{:error, a}")
    end
  end

  describe "MapSemantics" do
    test "MapSemantics rewrites Map.take(a, k)" do
      assert "Map.drop(a, k)" |> canon() |> produced?(MapSemantics, :expr, "Map.take(a, k)")
    end
  end

  describe "EnumSemantics" do
    test "EnumSemantics rewrites Enum.any?(f)" do
      assert "Enum.all?(f)" |> canon() |> produced?(EnumSemantics, :piped, "Enum.any?(f)")
    end
  end

  describe "ExtendedMath" do
    test "ExtendedMath rewrites rem(a, 2)" do
      assert "div(a, 2)" |> canon() |> produced?(ExtendedMath, :guard, "rem(a, 2)")
    end

    test "ExtendedMath rewrites a <<< 1" do
      assert "a >>> 1" |> canon() |> produced?(ExtendedMath, :expr, "a <<< 1")
    end

    test "ExtendedMath rewrites min(a, b)" do
      assert "max(a, b)" |> canon() |> produced?(ExtendedMath, :expr, "min(a, b)")
    end

    test "ExtendedMath rewrites Integer.mod(a, b)" do
      assert "Integer.floor_div(a, b)"
             |> canon()
             |> produced?(ExtendedMath, :expr, "Integer.mod(a, b)")
    end
  end

  describe "core pack" do
    test "every mutator has a unique id and ignores unknown nodes" do
      assert Mutators.core() |> Enum.map(& &1.id()) |> Enum.uniq() |> length() ==
               length(Mutators.core())

      for mutator <- Mutators.core(),
          position <- Mutator.positions(mutator),
          position != :clauses do
        assert mutator |> outputs(position) |> Enum.all?(&expected?(&1, position))
      end
    end

    test "resolves selections" do
      assert Mutators.resolve([:core]) == {:ok, Mutators.core()}
      assert Mutators.resolve([:guard]) == {:ok, [Guard]}
      assert {:error, {:unknown_mutator, :nope}} = Mutators.resolve([:nope])
      assert {:error, {:unknown_mutator, "guard"}} = Mutators.resolve(["guard"])
    end
  end

  defmodule Custom do
    @moduledoc false
    @behaviour Mutatio.Mutator

    @impl true
    def id, do: "custom"
    @impl true
    def mutate(_node, _context), do: []
  end

  describe "custom mutators" do
    test "default to expressions and can be selected" do
      assert Mutator.positions(Custom) == [:expr]
      assert Mutators.resolve([Custom]) == {:ok, [Custom]}
    end
  end

  defp parse(source), do: Code.string_to_quoted!(source)
  defp canon(source), do: source |> parse() |> AST.render()

  defp produced?(expected, mutator, position, source) do
    source
    |> parse()
    |> mutator.mutate(%{position: position})
    |> Enum.any?(&(AST.render(&1.ast) == expected))
  end

  defp outputs(mutator, position), do: {:var, [], nil} |> mutator.mutate(%{position: position})
  defp expected?(%Mutation{}, :body), do: true
  defp expected?(_mutation, _position), do: false
end
