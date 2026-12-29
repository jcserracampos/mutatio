defmodule Mutatio.Config do
  @moduledoc """
  Settings of a mutation run, read from `.mutatio.exs` and command line flags.
  """

  alias __MODULE__
  alias Mutatio.{Flaky, Gate, Isolation, Mutators}

  @default_file ".mutatio.exs"
  @default_baseline ".mutatio/baseline.exs"
  @future_keys [:adapters, :isolated]

  defstruct paths: ["lib"],
            ignore: [],
            test_paths: ["test"],
            ignore_log_calls: [Logger],
            test_helper: nil,
            max_unhealthy_share: 0.25,
            mutators: [:core],
            exclude_tags: [],
            workers: :schedulers,
            seed: 0,
            timeout: [factor: 3, floor_ms: 20_000],
            literal_tables: :sample,
            recycle_every: :infinity,
            contamination_slack: 20,
            partition: true,
            coverage_backend: :auto,
            confirm_kills: true,
            worker_reset: nil,
            flaky: [],
            cache_dir: "_build/mutatio_cache",
            gate: [fail_on_survivor: true, fail_on_uncovered_changed_line: false],
            baseline: nil,
            budget_minutes: 10,
            boot_timeout_ms: 300_000,
            compile_timeout_ms: 60_000,
            format: :terminal,
            output: nil,
            reserved: []

  @type t :: %Config{}

  @doc "Loads a configuration file, if present, and applies overrides."
  @spec load(String.t() | nil, keyword()) :: {:ok, t()} | {:error, term()}
  def load(path, overrides \\ []) do
    with :ok <- Isolation.ensure_started(),
         {:ok, file_options} <- read(path) do
      new(Keyword.merge(file_options, overrides))
    end
  end

  defp read(nil), do: @default_file |> File.exists?() |> read_default()
  defp read(path), do: path |> File.exists?() |> read_explicit(path)

  defp read_default(true), do: read_explicit(true, @default_file)
  defp read_default(false), do: {:ok, []}

  defp read_explicit(true, path) do
    [path] |> Isolation.call(&Isolation.eval_file/1) |> evaluated(path)
  end

  defp read_explicit(false, path), do: {:error, {:missing_config, path}}

  defp evaluated({:ok, options}, path) when is_list(options) do
    options |> Keyword.keyword?() |> keyword_options(options, path)
  end

  defp evaluated(_other, path), do: {:error, {:unreadable_config, path}}

  defp keyword_options(true, options, _path), do: {:ok, options}
  defp keyword_options(false, _options, path), do: {:error, {:unreadable_config, path}}

  @doc "Validates options and builds a configuration."
  @spec new(keyword()) :: {:ok, t()} | {:error, term()}
  def new(options) do
    with :ok <- known(options),
         {:ok, mutators} <- Mutators.resolve(Keyword.get(options, :mutators, [:core])),
         {:ok, flaky} <- options |> Keyword.get(:flaky, []) |> Flaky.new() |> flaky() do
      options |> Keyword.put(:flaky, flaky) |> build(mutators) |> validate()
    end
  end

  defp flaky({:ok, entries}), do: {:ok, entries}
  defp flaky({:error, _reason}), do: {:error, {:invalid_config, :flaky}}

  @doc "Path of the accepted survivors file and whether it must exist."
  @spec baseline_file(t(), Path.t()) :: {Path.t(), boolean()}
  def baseline_file(%Config{baseline: nil}, root) do
    {[@default_baseline, ".mutatio/baseline.json"]
     |> Enum.map(&Path.join(root, &1))
     |> Enum.find(Path.join(root, @default_baseline), &File.exists?/1), false}
  end

  def baseline_file(%Config{baseline: path}, root), do: {Path.expand(path, root), true}

  defp known(options) do
    options
    |> Keyword.keys()
    |> Enum.reject(&(&1 in @future_keys or (&1 != :reserved and Map.has_key?(%Config{}, &1))))
    |> unknown_keys()
  end

  defp unknown_keys([]), do: :ok
  defp unknown_keys(keys), do: {:error, {:unknown_config, keys}}

  defp build(options, mutators) do
    options
    |> Keyword.drop(@future_keys)
    |> Keyword.put(:mutators, mutators)
    |> Keyword.put(:reserved, Keyword.take(options, @future_keys))
    |> Keyword.update(:timeout, %Config{}.timeout, &Keyword.merge(%Config{}.timeout, &1))
    |> finalize()
  end

  defp finalize(options), do: options |> to_struct() |> with_workers() |> with_gate()

  defp with_gate(%Config{gate: gate} = config), do: gate |> Gate.valid?() |> with_gate(config)

  defp with_gate(true, config), do: %{config | gate: Keyword.merge(Gate.defaults(), config.gate)}
  defp with_gate(false, config), do: config

  defp to_struct(options), do: struct!(Config, options)

  defp with_workers(%Config{workers: :schedulers} = config),
    do: %{config | workers: System.schedulers_online()}

  defp with_workers(config), do: config

  defp validate(%Config{} = config) do
    [
      workers: positive?(config.workers),
      seed: is_integer(config.seed) and config.seed >= 0,
      recycle_every: config.recycle_every == :infinity or positive?(config.recycle_every),
      timeout: positive_number?(config.timeout[:factor]) and positive?(config.timeout[:floor_ms]),
      literal_tables:
        config.literal_tables in [:all, :sample, :none] or is_list(config.literal_tables),
      coverage_backend: config.coverage_backend in [:auto, :cover],
      format: config.format in [:terminal, :json],
      paths: is_list(config.paths),
      ignore: is_list(config.ignore),
      test_paths: is_list(config.test_paths),
      ignore_log_calls: log_calls?(config.ignore_log_calls),
      test_helper: config.test_helper == nil or is_binary(config.test_helper),
      worker_reset: reset?(config.worker_reset),
      max_unhealthy_share: share?(config.max_unhealthy_share),
      exclude_tags: is_list(config.exclude_tags),
      gate: Gate.valid?(config.gate),
      budget_minutes: positive_number?(config.budget_minutes),
      baseline: config.baseline == nil or is_binary(config.baseline),
      cache_dir: is_binary(config.cache_dir) and config.cache_dir != ""
    ]
    |> Enum.find(fn {_key, valid} -> not valid end)
    |> validated(config)
  end

  defp validated(nil, config), do: {:ok, config}
  defp validated({key, false}, _config), do: {:error, {:invalid_config, key}}

  defp log_calls?(entries) when is_list(entries), do: Enum.all?(entries, &log_call?/1)
  defp log_calls?(_entries), do: false

  defp log_call?(module) when is_atom(module), do: not is_nil(module)
  defp log_call?({module, name}), do: is_atom(module) and is_atom(name)
  defp log_call?(_entry), do: false

  defp reset?(nil), do: true
  defp reset?({module, function}), do: is_atom(module) and is_atom(function)
  defp reset?(_reset), do: false

  defp share?(value), do: is_number(value) and value >= 0 and value <= 1

  defp positive?(value), do: is_integer(value) and value > 0
  defp positive_number?(value), do: is_number(value) and value > 0

  @doc "Time limit in milliseconds for one pass over tests that take `duration_us`."
  @spec timeout_ms(t(), non_neg_integer()) :: pos_integer()
  def timeout_ms(%Config{timeout: timeout}, duration_us) do
    max(timeout[:floor_ms], ceil(timeout[:factor] * duration_us / 1000))
  end
end
