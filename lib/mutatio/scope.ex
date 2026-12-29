defmodule Mutatio.Scope do
  @moduledoc false
  # Chooses which coverage to measure again and which mutants belong to a pull
  # request run.

  alias Mutatio.{CoverageMap, Footprint, Inventory, Mutant}

  @doc """
  Selection of tests to measure again: every test in an edited test file and
  every test that touched a changed source file.
  """
  def refresh(%{inventory: old, coverage: coverage}, %Inventory{} = new) do
    {:files,
     old
     |> Inventory.changed_tests(new)
     |> Enum.filter(&Map.has_key?(new.tests, &1))
     |> Enum.sort(),
     coverage |> tests_touching(affected(old, new)) |> MapSet.to_list() |> Enum.sort()}
  end

  defp affected(old, new), do: Inventory.changed_modules(old, new)

  defp tests_touching(%CoverageMap{index: index}, modules) do
    for {{module, _line}, ids} <- index,
        MapSet.member?(modules, module),
        id <- ids,
        into: MapSet.new(),
        do: id
  end

  @doc "Replaces the refreshed tests in the cached coverage."
  def merge(%{inventory: old, coverage: coverage}, %Inventory{} = new, {:files, _f, ids}, fresh) do
    coverage
    |> CoverageMap.records()
    |> kept(Inventory.changed_tests(old, new), MapSet.new(ids))
    |> Enum.concat(CoverageMap.records(fresh))
    |> CoverageMap.new(Map.merge(kept_lines(coverage.lines, old, new), fresh.lines))
    |> struct!(excluded: coverage.excluded)
  end

  defp kept(records, tests, ids),
    do: Enum.reject(records, fn {test, _hits} -> stale?(test, tests, ids) end)

  defp stale?(%{id: id, file: file}, tests, ids),
    do: MapSet.member?(ids, id) or MapSet.member?(tests, file)

  defp kept_lines(lines, old, new),
    do: Map.drop(lines, old |> affected(new) |> MapSet.to_list())

  @doc """
  Lines that tests in edited test files covered before the change, as
  `{locations, modules}`. Locations in changed modules cannot be mapped onto
  the new source, so those modules are taken whole.
  """
  def previously_covered(%{inventory: old, coverage: coverage}, new, edited) do
    previous(
      coverage,
      old |> Inventory.changed_tests(new) |> MapSet.union(edited),
      affected(old, new)
    )
  end

  defp previous(coverage, tests, changed) do
    for(
      {{module, _line} = location, ids} <- coverage.index,
      Enum.any?(ids, &MapSet.member?(tests, Map.fetch!(coverage.tests, &1).file)),
      do: {MapSet.member?(changed, module), location}
    )
    |> Enum.split_with(&elem(&1, 0))
    |> split_previous()
  end

  defp split_previous({whole, exact}) do
    %{
      whole: MapSet.new(whole, fn {_whole, {module, _line}} -> module end),
      exact: MapSet.new(exact, &elem(&1, 1))
    }
  end

  @doc "Lines currently covered by tests in `test_files`."
  def currently_covered(coverage, test_files) do
    %{
      whole: MapSet.new(),
      exact:
        for(
          {location, ids} <- coverage.index,
          Enum.any?(ids, &MapSet.member?(test_files, Map.fetch!(coverage.tests, &1).file)),
          into: MapSet.new(),
          do: location
        )
    }
  end

  @doc "Source files that may hold mutants for `covered`."
  def covered_files(%{whole: whole, exact: exact}, %Inventory{modules: modules}) do
    exact
    |> MapSet.new(&elem(&1, 0))
    |> MapSet.union(whole)
    |> Enum.flat_map(&file_of(Map.get(modules, &1)))
    |> Enum.uniq()
  end

  defp file_of(nil), do: []
  defp file_of(%{file: file}), do: [file]

  @doc "Mutants in scope, each with `:changed` or `:test`."
  def select(generated, changed_lines, covered, coverage) do
    for {source, mutants} <- generated,
        mutant <- mutants,
        scope <- [
          scope(mutant, source.ast, Map.get(changed_lines, source.file, []), covered, coverage)
        ],
        scope != nil,
        do: {mutant, scope}
  end

  defp scope(mutant, ast, ranges, covered, coverage) do
    (ranges != [] and changed?(Footprint.lines(mutant, ast), ranges))
    |> classify(mutant, covered, coverage)
  end

  defp classify(true, _mutant, _covered, _coverage), do: :changed

  defp classify(false, mutant, covered, coverage),
    do: covered |> covered?(mutant, coverage) |> label()

  defp label(true), do: :test
  defp label(false), do: nil

  defp changed?({first, last}, ranges),
    do: Enum.any?(ranges, fn {from, to} -> from <= last and to >= first end)

  defp covered?(%{whole: whole, exact: exact}, %Mutant{module: module} = mutant, coverage) do
    MapSet.member?(whole, module) or
      (MapSet.size(exact) > 0 and
         Enum.any?(CoverageMap.lines(coverage, mutant), &MapSet.member?(exact, {module, &1})))
  end
end
