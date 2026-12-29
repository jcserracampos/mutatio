defmodule Mutatio.Inventory do
  @moduledoc false
  # Snapshot of everything a verdict depends on: one digest for the environment
  # and one fingerprint per compiled module and per test file.

  alias __MODULE__
  alias Mutatio.{Config, Digest}
  alias Mutatio.Worker.Suite

  @environment_files [".tool-versions", "mix.exs", "mix.lock"]
  @environment_dirs ["config", "priv"]
  @settings [
    :mutators,
    :exclude_tags,
    :test_paths,
    :seed,
    :confirm_kills,
    :literal_tables,
    :coverage_backend
  ]

  defstruct environment: "", shared: "", modules: %{}, tests: %{}

  @type compiled :: %{file: String.t(), digest: String.t()}
  @type t :: %Inventory{
          environment: String.t(),
          shared: String.t(),
          modules: %{module() => compiled()},
          tests: %{String.t() => String.t()}
        }

  @doc "Reads the compiled modules of the project at `root`."
  @spec new(Path.t(), Config.t(), Path.t() | nil) :: t()
  def new(root, %Config{} = config, compile_path \\ nil) do
    root
    |> beams(compile_path)
    |> Enum.flat_map(&describe/1)
    |> build(root, config)
  end

  @spec to_term(t()) :: map()
  def to_term(%Inventory{} = inventory), do: Map.from_struct(inventory)

  @spec from_term(map()) :: t()
  def from_term(term), do: struct!(Inventory, term)

  defp beams(_root, path) when is_binary(path), do: Path.wildcard(Path.join(path, "*.beam"))

  defp beams(root, nil) do
    root
    |> Path.join("_build/test/lib/*")
    |> Path.wildcard()
    |> Enum.reject(&File.exists?(Path.join([root, "deps", Path.basename(&1)])))
    |> Enum.flat_map(&beams(root, Path.join(&1, "ebin")))
  end

  defp describe(beam) do
    beam
    |> String.to_charlist()
    |> chunks()
    |> described()
  end

  defp chunks(beam), do: {:beam_lib.chunks(beam, [:debug_info]), beam}

  defp described({{:ok, {module, [debug_info: {:debug_info_v1, :elixir_erl, info}]}}, beam}),
    do: entry(info, module, beam)

  defp described(_other), do: []

  defp entry({_version, %{file: absolute, relative_file: file} = details, _stubs}, module, beam)
       when is_binary(file) do
    file
    |> project_file?()
    |> entry(module, beam, %{file: file, resources: resources(details, absolute, file)})
  end

  defp entry(_info, _module, _beam), do: []

  defp entry(false, _module, _beam, _source), do: []

  defp entry(true, module, beam, source) do
    with {:ok, {_module, md5}} <- :beam_lib.md5(beam) do
      [Map.merge(source, %{module: module, md5: md5})]
    end
  end

  defp project_file?(file),
    do: Path.type(file) == :relative and not String.starts_with?(file, ["deps/", "_build/", ".."])

  # The absolute prefix recorded by the compiler is kept only to relativize
  # resource paths, so checkouts in different directories agree.
  defp resources(details, absolute, file) do
    details
    |> Map.get(:attributes, [])
    |> Keyword.get(:external_resource, [])
    |> List.wrap()
    |> Enum.map(&relative(to_string(&1), String.replace_suffix(to_string(absolute), file, "")))
  end

  defp relative(path, ""), do: path
  defp relative(path, prefix), do: String.replace_prefix(path, prefix, "")

  defp build(entries, root, config) do
    %Inventory{
      environment: environment(entries, root, config),
      shared: shared(entries, root, config),
      modules: modules(entries, root, config),
      tests:
        Digest.files(root, Enum.flat_map(config.test_paths, &list(root, &1, "**/*_test.exs")))
    }
  end

  defp environment(entries, root, %Config{} = config) do
    Digest.of({
      System.version(),
      otp_version(),
      Mutatio.version(),
      mutatio_digest(),
      config |> Map.take(@settings) |> Enum.sort(),
      root |> contents(environment_files(entries, root, config))
    })
  end

  defp otp_version do
    [:code.root_dir(), "releases", System.otp_release(), "OTP_VERSION"]
    |> Enum.map(&to_string/1)
    |> Path.join()
    |> File.read()
    |> version(System.otp_release())
  end

  defp version({:ok, full}, _release), do: String.trim(full)
  defp version({:error, _reason}, release), do: release

  defp mutatio_digest do
    :mutatio
    |> :code.lib_dir()
    |> to_string()
    |> Path.join("ebin/*.beam")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&(&1 |> String.to_charlist() |> :beam_lib.md5()))
  end

  defp contents(root, files), do: Digest.files(root, Enum.uniq(files))

  defp environment_files(entries, root, config) do
    Enum.concat([
      @environment_files,
      Enum.flat_map(@environment_dirs ++ config.test_paths, &support(root, &1)),
      Enum.flat_map(entries, & &1.resources)
    ])
    |> Enum.reject(&under?(&1, Path.split(config.cache_dir)))
  end

  # Any file under a test path that is not a test file is shared support.
  defp support(root, dir) do
    root |> list(dir, "**/*") |> Enum.reject(&String.ends_with?(&1, "_test.exs"))
  end

  defp list(root, dir, "**/*_test.exs" = pattern) do
    root |> Path.join(dir) |> File.dir?() |> list_tests(root, dir, pattern)
  end

  defp list(root, dir, pattern), do: list_dir(root, dir, pattern)

  defp list_tests(true, root, dir, pattern), do: list_dir(root, dir, pattern)

  defp list_tests(false, root, file, _pattern) do
    root
    |> Path.join(file)
    |> Suite.test_files()
    |> Enum.map(&Path.relative_to(&1, root))
  end

  defp list_dir(root, dir, pattern) do
    Path.join(root, dir)
    |> Path.join(pattern)
    |> Path.wildcard(match_dot: true)
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, root))
  end

  defp under?(file, dir), do: List.starts_with?(Path.split(file), dir)

  defp test_side?(%{file: file}, config),
    do: Enum.any?(config.test_paths, &under?(file, Path.split(&1)))

  # Compiled test support, and sources that export macros, can affect any
  # verdict in ways coverage does not show, so every key includes them.
  defp shared(entries, root, config) do
    entries
    |> sources(root)
    |> shared_entries(entries, config)
    |> Enum.map(&{&1.module, &1.md5})
    |> Enum.sort()
    |> Digest.of()
  end

  defp shared_entries(macros, entries, config),
    do: Enum.filter(entries, &shared?(&1, macros, config))

  defp shared?(entry, macros, config),
    do: test_side?(entry, config) or MapSet.member?(macros, entry.file)

  defp sources(entries, root) do
    for file <- entries |> Enum.map(& &1.file) |> Enum.uniq(),
        macros?(File.read(Path.join(root, file))),
        into: MapSet.new(),
        do: file
  end

  defp macros?({:ok, source}), do: source =~ ~r/^\s*(defmacro|defguard)\s/m
  defp macros?({:error, _reason}), do: false

  defp modules(entries, root, config) do
    entries
    |> Enum.reject(&test_side?(&1, config))
    |> Enum.group_by(& &1.file)
    |> Enum.flat_map(&fingerprints(&1, root))
    |> Map.new()
  end

  defp fingerprints({file, entries}, root),
    do: root |> Path.join(file) |> Digest.file() |> fingerprint(file, entries)

  defp fingerprint(source, file, entries),
    do: Enum.map(entries, &{&1.module, %{file: file, digest: Digest.of({file, source, &1.md5})}})

  @doc "Modules whose fingerprint differs between two inventories."
  @spec changed_modules(t(), t()) :: MapSet.t(module())
  def changed_modules(%Inventory{modules: old}, %Inventory{modules: new}), do: changed(old, new)

  @doc "Test files added, removed or edited between two inventories."
  @spec changed_tests(t(), t()) :: MapSet.t(String.t())
  def changed_tests(%Inventory{tests: old}, %Inventory{tests: new}), do: changed(old, new)

  defp changed(old, new) do
    for key <- Map.keys(old) ++ Map.keys(new),
        Map.get(old, key) != Map.get(new, key),
        into: MapSet.new(),
        do: key
  end
end
