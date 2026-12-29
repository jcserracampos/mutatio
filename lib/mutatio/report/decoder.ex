defmodule Mutatio.Report.Decoder do
  @moduledoc false

  alias Mutatio.{Fields, Gate, Mutant, Report, Verdict}

  @counts [
    :seed,
    :workers,
    :recycled_workers,
    :tests,
    :excluded_tests,
    :coverage_ms,
    :duration_ms
  ]
  @optional [:reused, :executed, :skipped, :coverage_tests]
  @modes %{"run" => :run, "baseline" => :baseline, "pr" => :pr}
  @backends %{"native" => :native, "cover" => :cover}
  @scopes %{"changed" => :changed, "test" => :test}
  @texts [:id, :mutator_id, :description, :file, :module, :original, :mutated]

  @spec read(Path.t()) :: {:ok, Report.t()} | {:error, term()}
  def read(path) do
    with {:ok, content} <- path |> File.read() |> found(path) do
      content |> JSON.decode() |> decoded() |> tagged(path)
    end
  end

  defp found({:ok, content}, _path), do: {:ok, content}
  defp found({:error, reason}, path), do: {:error, {:unreadable_report, path, reason}}

  defp tagged({:ok, report}, _path), do: {:ok, report}
  defp tagged({:error, reason}, path), do: {:error, {:invalid_report, path, reason}}

  defp decoded(
         {:ok,
          %{"schema_version" => version, "summary" => %{} = summary, "mutants" => mutants} = map}
       )
       when is_list(mutants) do
    with :ok <- check(version == Report.schema_version(), "unsupported schema_version"),
         {:ok, results} <- Fields.map_ok(mutants, &result/1),
         {:ok, attrs} <- summary(summary),
         {:ok, warnings} <- strings(Map.get(map, "warnings", [])),
         {:ok, gate} <- gate(Map.get(map, "gate")) do
      {:ok, Report.new(results, Map.merge(attrs, %{warnings: warnings, gate: gate}))}
    end
  end

  defp decoded({:ok, _other}), do: {:error, "not a report"}
  defp decoded({:error, _reason}), do: {:error, "invalid JSON"}

  defp check(true, _reason), do: :ok
  defp check(false, reason), do: {:error, reason}

  defp summary(summary) do
    with {:ok, counts} <- integers(summary, @counts, :missing),
         {:ok, optional} <- integers(summary, @optional, 0),
         {:ok, mode} <- lookup(@modes, Map.get(summary, "mode", "run")),
         {:ok, flaky} <- strings(Map.get(summary, "flaky_tests", [])),
         {:ok, commit} <- nullable(summary["commit"]),
         {:ok, base} <- nullable(summary["base"]) do
      {:ok,
       Map.merge(Map.merge(counts, optional), %{
         mode: mode,
         flaky_tests: flaky,
         commit: commit,
         base: base,
         coverage_backend: Map.get(@backends, summary["coverage_backend"])
       })}
    end
  end

  defp result(%{} = map) do
    with {:ok, attrs} <- mutant(map),
         {:ok, fields} <- outcome(map) do
      {:ok, Map.put(fields, :mutant, Mutant.new(attrs))}
    end
  end

  defp result(_other), do: {:error, "mutant must be an object"}

  defp mutant(map) do
    with {:ok, texts} <- texts(map),
         {:ok, numbers} <- integers(map, [:line], :missing),
         {:ok, label} <- text(map["location"]) do
      {:ok, texts |> Map.merge(numbers) |> Map.put(:label, label)}
    end
  end

  defp texts(map), do: @texts |> Fields.map_ok(&pair(map, &1)) |> mapped()

  defp pair(map, key) do
    with {:ok, value} <- text(map[Atom.to_string(key)]), do: {:ok, {key, value}}
  end

  defp outcome(map) do
    with {:ok, verdict} <-
           lookup(Map.new(Verdict.buckets(), &{Atom.to_string(&1), &1}), map["verdict"]),
         {:ok, scope} <- lookup(@scopes, Map.get(map, "scope", "changed")),
         {:ok, numbers} <- integers(map, [:covered_by, :duration_ms], :missing),
         {:ok, killer} <- nullable(map["killed_by"]),
         {:ok, detail} <- nullable(map["detail"]) do
      {:ok,
       Map.merge(numbers, %{
         verdict: verdict,
         scope: scope,
         killer: killer,
         detail: detail,
         cached: map["cached"] == true
       })}
    end
  end

  defp gate(nil), do: {:ok, nil}

  defp gate(%{"failures" => failures, "warnings" => warnings} = map) do
    with {:ok, failed} <- strings(failures),
         {:ok, warned} <- strings(warnings),
         {:ok, blockers} <- strings(Map.get(map, "blockers", [])) do
      {:ok, Gate.new(failed, warned, blockers)}
    end
  end

  defp gate(_other), do: {:error, "invalid gate"}

  defp integers(map, keys, default),
    do: keys |> Fields.map_ok(&integer(&1, Map.get(map, Atom.to_string(&1), default))) |> mapped()

  defp integer(key, value) when is_integer(value), do: {:ok, {key, value}}
  defp integer(key, _value), do: {:error, "#{key} must be an integer"}

  defp mapped({:ok, pairs}), do: {:ok, Map.new(pairs)}
  defp mapped(error), do: error

  defp lookup(table, key), do: table |> Map.fetch(key) |> known(key)
  defp known({:ok, value}, _key), do: {:ok, value}
  defp known(:error, key), do: {:error, "unknown value #{inspect(key)}"}

  defp text(value) when is_binary(value), do: {:ok, value}
  defp text(value), do: {:error, "expected a string, got #{inspect(value)}"}

  defp nullable(nil), do: {:ok, nil}
  defp nullable(value), do: text(value)

  defp strings(list) when is_list(list), do: Fields.map_ok(list, &text/1)
  defp strings(value), do: {:error, "expected a list, got #{inspect(value)}"}

  @doc "Merges reports produced from parts of one run."
  @spec merge([Report.t()]) :: {:ok, Report.t()} | {:error, term()}
  def merge([report]), do: {:ok, report}

  def merge(reports) do
    with :ok <- check(uniform?(reports), :reports_from_different_runs),
         {:ok, results} <- reports |> Enum.flat_map(& &1.results) |> distinct() do
      {:ok, Report.new(results, merged(reports))}
    end
  end

  defp uniform?(reports),
    do: reports |> Enum.uniq_by(&{&1.mode, &1.commit, &1.base}) |> length() == 1

  defp distinct(results) do
    with :ok <- check(Enum.uniq_by(results, & &1.mutant.id) == results, :overlapping_reports),
         do: {:ok, results}
  end

  defp merged([first | _rest] = reports) do
    first
    |> Map.from_struct()
    |> Map.merge(
      aggregate(reports, [:reused, :executed, :skipped, :recycled_workers], &Enum.sum/1)
    )
    |> Map.merge(
      aggregate(
        reports,
        [:workers, :tests, :excluded_tests, :coverage_ms, :duration_ms, :coverage_tests],
        &Enum.max/1
      )
    )
    |> Map.merge(%{
      flaky_tests: union(reports, :flaky_tests),
      warnings: union(reports, :warnings),
      coverage_backend: Enum.find_value(reports, & &1.coverage_backend),
      gate: reports |> Enum.map(& &1.gate) |> Enum.reject(&is_nil/1) |> gates()
    })
  end

  defp aggregate(reports, keys, fun),
    do: Map.new(keys, fn key -> {key, reports |> Enum.map(&Map.fetch!(&1, key)) |> fun.()} end)

  defp union(reports, key), do: reports |> Enum.flat_map(&Map.fetch!(&1, key)) |> Enum.uniq()

  defp gates([]), do: nil

  defp gates(gates),
    do: Gate.new(union(gates, :failures), union(gates, :warnings), union(gates, :blockers))
end
