defmodule Mutatio.CoverageMap do
  @moduledoc """
  Maps each covered `{module, line}` to the tests that executed it.
  """

  alias __MODULE__
  alias Mutatio.Mutant

  defstruct tests: %{}, index: %{}, lines: %{}, excluded: 0

  @type test_id :: {module(), atom()}
  @type t :: %CoverageMap{
          tests: %{test_id() => map()},
          index: %{{module(), pos_integer()} => [test_id()]},
          lines: %{module() => [pos_integer()]},
          excluded: non_neg_integer()
        }

  @spec new([map()], %{module() => [pos_integer()]}) :: t()
  def new(records, lines) do
    records
    |> Enum.reduce(%CoverageMap{lines: lines}, &add/2)
    |> sort_index()
  end

  defp add({%{outcome: :excluded}, _hits}, map), do: %{map | excluded: map.excluded + 1}

  defp add({%{id: id} = summary, hits}, map) do
    %{
      map
      | tests: Map.update(map.tests, id, summary, &merge(&1, summary)),
        index: Enum.reduce(hits, map.index, &index(&1, &2, id))
    }
  end

  defp merge(previous, next) do
    %{
      previous
      | duration_us: previous.duration_us + next.duration_us,
        outcome: worst(previous.outcome, next.outcome)
    }
  end

  defp worst(:passed, outcome), do: outcome
  defp worst(outcome, _next), do: outcome

  defp index(location, acc, id), do: Map.update(acc, location, [id], &[id | &1])

  defp sort_index(map),
    do: %{
      map
      | index: Map.new(map.index, fn {key, ids} -> {key, Enum.uniq(Enum.reverse(ids))} end)
    }

  @doc "Tests that executed the code a mutant changes."
  @spec covering(t(), Mutant.t()) :: [test_id()]
  def covering(%CoverageMap{} = map, %Mutant{module: module} = mutant) do
    map.lines
    |> Map.get(module, [])
    |> mapped_lines(mutant)
    |> tests_at(map, module)
    |> widen(map, mutant)
  end

  defp tests_at(lines, map, module) do
    lines |> Enum.flat_map(&Map.get(map.index, {module, &1}, [])) |> Enum.uniq()
  end

  defp widen([], _map, _mutant), do: []
  defp widen(ids, _map, %Mutant{reach_spans: []}), do: ids

  defp widen(ids, map, %Mutant{module: module, reach_spans: reach}) do
    map.lines
    |> Map.get(module, [])
    |> within(reach)
    |> tests_at(map, module)
    |> Enum.concat(ids)
    |> Enum.uniq()
  end

  defp mapped_lines(lines, mutant) do
    lines
    |> within(mutant.spans)
    |> fallback(lines, mutant.fallback_spans)
  end

  defp within(lines, spans),
    do: Enum.filter(lines, fn line -> Enum.any?(spans, &inside?(&1, line)) end)

  defp inside?({first, last}, line), do: line >= first and line <= last

  defp fallback([], lines, spans), do: lines |> within(spans) |> unmapped(lines, spans)
  defp fallback(found, _lines, _spans), do: found

  # The compiler may drop or move the lines of a one-line clause. When a span has
  # no instrumented line at all, the whole module is the safe assumption.
  defp unmapped([], lines, [_ | _]), do: lines
  defp unmapped(found, _lines, _spans), do: found

  @doc "Instrumented lines that stand for the code a mutant changes."
  @spec lines(t(), Mutant.t()) :: [pos_integer()]
  def lines(%CoverageMap{lines: lines}, %Mutant{module: module} = mutant),
    do: lines |> Map.get(module, []) |> mapped_lines(mutant)

  @spec failed(t()) :: [test_id()]
  def failed(%CoverageMap{tests: tests}),
    do: for({id, %{outcome: outcome}} <- tests, outcome != :passed, do: id)

  @spec duration_us(t(), [test_id()]) :: non_neg_integer()
  def duration_us(%CoverageMap{tests: tests}, ids),
    do: ids |> Enum.map(&Map.fetch!(tests, &1).duration_us) |> Enum.sum()

  @doc "Every `{module, line}` each test executed."
  @spec hits(t()) :: %{test_id() => [{module(), pos_integer()}]}
  def hits(%CoverageMap{index: index}) do
    for({location, ids} <- index, id <- ids, do: {id, location})
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc "Records accepted by `new/2`."
  @spec records(t()) :: [{map(), [{module(), pos_integer()}]}]
  def records(%CoverageMap{tests: tests} = map) do
    map |> hits() |> records(tests)
  end

  defp records(hits, tests),
    do: Enum.map(tests, fn {id, summary} -> {summary, Map.get(hits, id, [])} end)

  @doc "Marks tests that failed on a later clean run."
  @spec put_failed(t(), [test_id()]) :: t()
  def put_failed(%CoverageMap{tests: tests} = map, ids) do
    %{map | tests: Map.new(tests, fn {id, summary} -> {id, fail(summary, id in ids)} end)}
  end

  defp fail(%{outcome: :passed} = summary, true), do: %{summary | outcome: :failed}
  defp fail(summary, _failed), do: summary

  @doc "Compact serializable form."
  @spec to_term(t()) :: map()
  def to_term(%CoverageMap{} = map), do: Map.from_struct(map)

  @spec from_term(map()) :: t()
  def from_term(term), do: struct!(CoverageMap, term)
end
