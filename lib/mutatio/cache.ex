defmodule Mutatio.Cache do
  @moduledoc false
  # Persistent results of a baseline run. See `docs/cache.md`.
  #
  # Only `killed` verdicts are stored and reused. Every other verdict is produced
  # again, because it may decide the gate.

  alias __MODULE__
  alias Mutatio.{CoverageMap, Digest, Inventory, Isolation, Mutant, Planner}

  @format 1
  @manifest "manifest.json"
  @payload "data.etf"

  defstruct [:inventory, :coverage, commit: nil, backend: nil, verdicts: %{}]

  @type verdicts :: %{String.t() => CoverageMap.test_id() | nil}
  @type t :: %Cache{
          commit: String.t() | nil,
          backend: atom() | nil,
          inventory: Inventory.t(),
          coverage: CoverageMap.t(),
          verdicts: verdicts()
        }

  @spec new(map()) :: t()
  def new(attrs), do: struct!(Cache, attrs)

  @doc "Whether verdicts and coverage in the cache can be trusted for `inventory`."
  @spec usable?(t() | nil, Inventory.t()) :: boolean()
  def usable?(nil, _inventory), do: false

  def usable?(%Cache{inventory: old}, %Inventory{} = new),
    do: old.environment == new.environment and old.shared == new.shared

  @doc "Precomputes the per-test parts of the verdict keys."
  @spec keys(Inventory.t(), CoverageMap.t()) :: map()
  def keys(%Inventory{} = inventory, %CoverageMap{} = coverage) do
    %{
      inventory: inventory,
      base: Digest.of({inventory.environment, inventory.shared, unobserved(inventory, coverage)}),
      tests: test_keys(coverage.tests, CoverageMap.hits(coverage), inventory)
    }
  end

  # Modules without an instrumented line leave no trace in coverage, so they
  # are assumed to affect every verdict.
  defp unobserved(%Inventory{modules: modules}, %CoverageMap{lines: lines}) do
    for({module, %{digest: digest}} <- modules, Map.get(lines, module, []) == [], do: digest)
    |> Enum.sort()
  end

  defp test_keys(tests, hits, inventory) do
    Map.new(tests, fn {id, %{file: file}} ->
      {id,
       {Digest.of({id, file, Map.get(inventory.tests, file)}),
        hits |> Map.get(id, []) |> Enum.map(&elem(&1, 0)) |> MapSet.new()}}
    end)
  end

  @doc "Verdict key of a job produced by the planner."
  @spec key(map(), {Mutant.t(), map()}) :: String.t()
  def key(keys, {%Mutant{} = mutant, %{stages: stages}}),
    do: key(keys, mutant, stages |> Enum.concat() |> Enum.sort())

  defp key(keys, %Mutant{id: id, module: module}, ids) do
    ids
    |> Enum.map(&Map.fetch!(keys.tests, &1))
    |> parts(module)
    |> combined(id, keys)
  end

  defp parts(parts, module) do
    {Enum.map(parts, &elem(&1, 0)),
     parts
     |> Enum.reduce(MapSet.new([module]), &MapSet.union(elem(&1, 1), &2))
     |> Enum.sort()}
  end

  defp combined({tests, modules}, id, %{base: base, inventory: %{modules: known}}) do
    Digest.of({base, id, tests, Enum.map(modules, &{&1, Map.get(known, &1)})})
  end

  @doc "Splits jobs into verdicts reused from the cache and annotated jobs to run."
  @spec split(verdicts(), [{Mutant.t(), map()}], map()) :: {[map()], [{Mutant.t(), map()}]}
  def split(verdicts, jobs, keys) do
    jobs
    |> Enum.map(&annotate(&1, keys))
    |> Enum.map(&lookup(&1, Map.fetch(verdicts, elem(&1, 1).key)))
    |> Enum.split_with(&is_map/1)
  end

  defp annotate({mutant, job}, keys),
    do: {mutant, Map.put(job, :key, key(keys, {mutant, job}))}

  defp lookup(entry, :error), do: entry

  defp lookup({mutant, job}, {:ok, killer}) do
    mutant
    |> Planner.decided(:killed, nil, job.covered_by)
    |> Map.merge(%{killer: killer, cached: true, key: job.key})
  end

  @doc "The verdicts of `results` that may be cached."
  @spec verdicts([map()]) :: verdicts()
  def verdicts(results) do
    for %{verdict: :killed, killer: killer, key: key} <- results, into: %{}, do: {key, killer}
  end

  @doc "Writes the cache to `dir`."
  @spec write(t(), Path.t()) :: :ok | {:error, term()}
  def write(%Cache{} = cache, dir) do
    with :ok <- File.mkdir_p(dir) do
      cache |> encode() |> persist(cache, dir)
    end
  end

  defp encode(%Cache{} = cache) do
    %{
      inventory: Inventory.to_term(cache.inventory),
      coverage: CoverageMap.to_term(cache.coverage),
      verdicts: cache.verdicts
    }
    |> :erlang.term_to_binary([:compressed])
  end

  # The manifest goes last, so an interrupted write is detected as corrupt.
  defp persist(payload, cache, dir) do
    with :ok <- File.write(Path.join(dir, @payload), payload) do
      File.write(
        Path.join(dir, @manifest),
        cache |> manifest(payload) |> JSON.encode_to_iodata!()
      )
    end
  end

  defp manifest(cache, payload) do
    %{
      format: @format,
      mutatio_version: Mutatio.version(),
      commit: cache.commit,
      environment: cache.inventory.environment,
      coverage_backend: cache.backend,
      tests: map_size(cache.coverage.tests),
      verdicts: map_size(cache.verdicts),
      sha256: Digest.bytes(payload)
    }
  end

  @doc "Reads the cache in `dir`. Returns `{:ok, nil}` when there is none."
  @spec read(Path.t()) :: {:ok, t() | nil} | {:error, {:corrupt_cache, Path.t()}}
  def read(dir) do
    dir
    |> Path.join(@manifest)
    |> File.exists?()
    |> read_present(dir)
  end

  defp read_present(false, _dir), do: {:ok, nil}

  defp read_present(true, dir) do
    dir
    |> tap(fn _dir -> Isolation.ensure_started() end)
    |> Isolation.call(&decode/1)
    |> decoded(dir)
  end

  defp decoded({:ok, %Cache{} = cache}, _dir), do: {:ok, cache}
  defp decoded(_failure, dir), do: {:error, {:corrupt_cache, dir}}

  @doc false
  def decode(dir) do
    decode(
      dir |> Path.join(@manifest) |> File.read!() |> JSON.decode!(),
      dir |> Path.join(@payload) |> File.read!()
    )
  end

  defp decode(%{"format" => @format, "sha256" => sha} = manifest, payload),
    do: payload |> Digest.bytes() |> verified(sha, manifest, payload)

  defp verified(sha, sha, manifest, payload),
    do: restore(manifest, :erlang.binary_to_term(payload))

  defp restore(manifest, %{inventory: inventory, coverage: coverage, verdicts: verdicts}) do
    %Cache{
      commit: manifest["commit"],
      backend: backend(manifest["coverage_backend"]),
      inventory: Inventory.from_term(inventory),
      coverage: CoverageMap.from_term(coverage),
      verdicts: verdicts
    }
  end

  defp backend("native"), do: :native
  defp backend("cover"), do: :cover
end
