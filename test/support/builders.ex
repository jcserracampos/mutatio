defmodule Mutatio.Builders do
  @moduledoc false

  alias Mutatio.{Cache, Config, CoverageMap, Inventory, Mutant, Planner}

  def config(opts \\ []), do: opts |> Config.new() |> unwrap!()

  def unwrap!({:ok, value}), do: value

  def summary(name, opts \\ []) do
    %{
      id: {Keyword.get(opts, :module, SampleTest), name},
      file: Keyword.get(opts, :file, "test/sample_test.exs"),
      outcome: Keyword.get(opts, :outcome, :passed),
      duration_us: 100
    }
  end

  def mutant(attrs \\ %{}) do
    %{
      id: "m1",
      mutator_id: "arithmetic",
      module: Sample,
      function: {:f, 1},
      clause_index: 0,
      file: "lib/sample.ex",
      line: 2,
      description: "replace + with -",
      original: "a + 1",
      mutated: "a - 1",
      spans: [{2, 2}],
      fallback_spans: [{2, 2}]
    }
    |> Map.merge(attrs)
    |> Mutant.new()
  end

  def inventory(attrs \\ %{}) do
    Inventory.from_term(
      Map.merge(
        %{
          environment: "env",
          shared: "shared",
          modules: %{
            Sample => %{file: "lib/sample.ex", digest: "s1"},
            Other => %{file: "lib/other.ex", digest: "o1"},
            Unrelated => %{file: "lib/unrelated.ex", digest: "u1"}
          },
          tests: %{"test/sample_test.exs" => "t1", "test/other_test.exs" => "t2"}
        },
        attrs
      )
    )
  end

  def coverage do
    CoverageMap.new(
      [
        {summary(:one), [{Sample, 2}, {Other, 5}]},
        {summary(:two, file: "test/other_test.exs"), [{Unrelated, 7}]}
      ],
      %{Sample => [2, 3], Other => [5], Unrelated => [7]}
    )
  end

  def jobs(mutants \\ [mutant()], coverage \\ coverage()),
    do: mutants |> Planner.plan(coverage, config()) |> elem(1)

  def cache(attrs \\ %{}) do
    Cache.new(
      Map.merge(
        %{
          commit: "abc",
          backend: :native,
          inventory: inventory(),
          coverage: coverage(),
          verdicts: %{"k" => {SampleTest, :one}}
        },
        attrs
      )
    )
  end

  def write!(root, file, content),
    do:
      root
      |> Path.join(file)
      |> tap(&(&1 |> Path.dirname() |> File.mkdir_p!()))
      |> File.write!(content)
end
