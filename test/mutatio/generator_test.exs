defmodule Mutatio.GeneratorTest do
  use ExUnit.Case, async: true

  alias Mutatio.{AST, Generator, Mutant, MutantId, Sampler}

  @source ~S"""
  defmodule Sample do
    @table %{"a" => 1, "b" => 2}
    @unused 9
    @doc "docs"

    defmodule Inner do
      def twice(x), do: x * 2
    end

    defstruct count: 0

    def get(key) when is_binary(key) do
      Map.get(@table, key)
    end

    def get(_key), do: {:error, :bad}

    def pick(x) do
      Logger.info("picking")

      case x do
        1 when x > 0 -> :one
        _other -> [x | [2]] |> Enum.map(&(&1 + 1))
      end
    end

    def misc(%{a: a} = map, pid) do
      total = a
      updated = %{map | a: total}
      fun = fn v when v > 1 -> v end
      make = %URI{path: "p"}
      more = %URI{make | path: "q"}

      with {:ok, v} <- fun.(total),
           do: for(i <- [v], i > 0, into: [], do: {i, updated, more}),
           else: (_ -> :erlang.node())

      cond do
        pid -> if a, do: 1, else: 2
        true -> [x: 1, y: -3]
      end
    rescue
      _error -> nil
    end

    def shapes(a) do
      quote(do: 1)
      with {:ok, v} <- a, do: v
      for i <- [1], do: i
      try do
        :ok
      after
        cleanup()
      end
      receive do
        msg -> msg
      after
        10 -> {1, 2, 3}
      end
      get_in(a, [:b])
      put_in(a, [:b], 5)
      a in [1]
      "text #{a}"
      <<a::8>>
      &String.trim/1
      &Enum.max(&1.list)
      __MODULE__.get("k")
      raise ArgumentError, "no"
      raise boom(a)
      a |> to_string() |> then(& &1)
    end

    def stop(nil), do: nil
  end
  """

  setup do
    %{generated: Generator.generate(@source, "lib/sample.ex")}
  end

  describe "generate/3" do
    test "finds nested modules and uniquely identified mutants", %{generated: generated} do
      assert {:ok, %{modules: [Sample, Sample.Inner]}, mutants} = generated
      assert mutants |> Enum.map(& &1.id) |> Enum.uniq() |> length() == length(mutants)
    end

    test "attributes keep their line and the spans of their readers", %{
      generated: {:ok, _source, mutants}
    } do
      assert [
               %Mutant{
                 line: 2,
                 spans: [{12, 15}],
                 module: Sample,
                 function: {:attribute, :table}
               },
               %Mutant{line: 2}
             ] =
               Enum.filter(mutants, &match?({:attribute, _name}, &1.function))
    end

    test "decodes literals nested in tuples and lists" do
      assert {{:ok, [1, {:a, "b"}]}, []} |> decoded?("{ {:ok, [1, {:a, \"b\"}]}, []}")
    end

    test "guards are reached by tests of later clauses" do
      assert [{2, 2}, {3, _last}] =
               "defmodule A do\n  def f(x) when x > 0, do: x\n  def f(_x), do: 0\nend"
               |> Generator.generate("a.ex", mutators: [Mutatio.Mutators.Guard])
               |> elem(2)
               |> Enum.flat_map(& &1.reach_spans)
    end

    test "every mutant changes the source", %{generated: {:ok, source, mutants}} do
      assert Enum.all?(mutants, &(not AST.same?(Mutant.apply(&1, source.ast), source.ast)))
    end

    test "reports parse errors" do
      assert {:error, {:parse_error, "bad.ex", _reason}} =
               Generator.generate("defmodule (", "bad.ex")
    end

    test "handles a single statement file" do
      assert {:ok, %{modules: [One]}, [%Mutant{}]} =
               Generator.generate("defmodule One do\n  def f, do: g()\nend", "one.ex")
    end
  end

  describe "stable ids" do
    test "ignore added lines and comments" do
      assert ids("defmodule A do\n  def f(x), do: x + 1\nend") ==
               ids("# moved\n\ndefmodule A do\n\n  # doc\n  def f(x), do: x + 1\nend")
    end

    test "change when the clause changes" do
      refute ids("defmodule A do\n  def f(x), do: x + 1\nend") ==
               ids("defmodule A do\n  def f(x), do: x + 2\nend")
    end

    test "hash ignores metadata" do
      assert MutantId.hash(Code.string_to_quoted!("a + 1")) ==
               MutantId.hash(Code.string_to_quoted!("\n\na + 1"))
    end
  end

  describe "Mutant.location/1" do
    test "describes functions and attributes" do
      assert Mutant.location(Mutant.new(%{module: A, function: {:f, 1}, clause_index: 0})) ==
               "A.f/1#0"

      assert Mutant.location(Mutant.new(%{module: A, function: {:attribute, :t}})) == "A.@t"
    end
  end

  describe "Sampler.sample/3" do
    test "keeps small tables" do
      assert Sampler.sample([1, 2, 3], :sample, 0) == [1, 2, 3]
      assert Sampler.sample([1, 2, 3], :all, 0) == [1, 2, 3]
      assert Sampler.sample([1, 2, 3], :none, 0) == []
    end

    test "samples large tables deterministically" do
      assert 1..100 |> Enum.to_list() |> Sampler.sample(:sample, 7) |> length() == 16

      assert Sampler.sample(Enum.to_list(1..50), [above: 10, size: 5], 7) ==
               Sampler.sample(Enum.to_list(1..50), [above: 10, size: 5], 7)
    end
  end

  defp decoded?(expected, source),
    do: source |> AST.parse("a.ex") |> elem(1) |> AST.plain() === expected

  defp ids(source) do
    source |> Generator.generate("a.ex") |> elem(2) |> Enum.map(& &1.id)
  end
end

defmodule Mutatio.LiteralInFormPositionTest do
  use ExUnit.Case, async: true

  alias Mutatio.{AST, Generator, Mutant}

  @source ~S"""
  defmodule Ledger do
    def total(rows), do: rows |> lookup(:rates).factor |> Kernel.+(1)

    def label(rows), do: rows |> lookup(:names).title |> String.upcase()

    def lookup(key), do: %{factor: key, title: "t"}

    def plain(a, b), do: a + b
  end
  """

  describe "literals in function position" do
    test "plain/1 decodes literals inside the called expression" do
      assert {:ok, ast} = AST.parse("lookup(:rates).factor", "a.ex")

      assert {{:., _, [{:lookup, _, [:rates]}, :factor]}, [no_parens: true, line: 1], []} =
               AST.plain(ast)
    end

    test "normalize/1 decodes literals inside the called expression" do
      assert {:ok, ast} = AST.parse("lookup(:rates).factor", "a.ex")

      assert {{:., [], [{:lookup, [], [:rates]}, :factor]}, [], []} = AST.normalize(ast)
    end

    test "every mutant of a module calling a field of a call compiles" do
      assert {:ok, source, [_ | _] = mutants} = Generator.generate(@source, "lib/ledger.ex")

      failures =
        for mutant <- mutants,
            {:error, reason} <- [compile(Mutant.apply(mutant, source.ast))],
            do: {mutant.mutator_id, mutant.original, reason}

      assert failures == []
    end
  end

  defp compile(ast) do
    ast
    |> AST.plain()
    |> then(
      &spawn_monitor(fn -> &1 |> Code.compile_quoted("lib/ledger.ex") |> purged() |> exit() end)
    )
    |> await_compile()
  end

  defp await_compile({_pid, ref}) do
    receive do
      {:DOWN, ^ref, :process, _pid, :ok} -> :ok
      {:DOWN, ^ref, :process, _pid, reason} -> {:error, inspect(reason)}
    end
  end

  defp purged(modules) do
    Enum.each(modules, fn {module, _binary} -> purge(module) end)
    :ok
  end

  defp purge(module) do
    :code.purge(module)
    :code.delete(module)
  end
end
