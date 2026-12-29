defmodule Mutatio.Baseline do
  @moduledoc """
  Accepted survivors kept in the project repository. See `docs/baseline.md`.
  """

  alias __MODULE__
  alias Mutatio.{Fields, Isolation}

  @schema_version 1
  @reasons ~w(equivalent unreachable_defensive covered_outside_suite)
  @fields [:id, :location, :mutation, :reason, :justification, :expires_on, :ticket]
  @acceptable [:survived, :no_coverage]

  defstruct [:id, :location, :mutation, :reason, :justification, :expires_on, :ticket]

  @type t :: %Baseline{
          id: String.t(),
          location: String.t(),
          mutation: String.t(),
          reason: :equivalent | :unreachable_defensive | :covered_outside_suite,
          justification: String.t(),
          expires_on: Date.t() | nil,
          ticket: String.t() | nil
        }
  @type entries :: %{String.t() => t()}

  @doc "Loads the entries at `path`. A missing default file means no entries."
  @spec load(Path.t(), boolean()) ::
          {:ok, entries()} | {:error, {:invalid_baseline, Path.t(), term()}}
  def load(path, required? \\ false),
    do: path |> File.exists?() |> existing(path, required?) |> tagged(path)

  defp existing(false, _path, true), do: {:error, "file not found"}
  defp existing(false, _path, false), do: {:ok, %{}}

  defp existing(true, path, _required?) do
    with :ok <- Isolation.ensure_started(),
         {:ok, term} <- {Path.extname(path), path} |> Isolation.call(&parse/1) |> parsed() do
      new(term)
    end
  end

  @doc false
  def parse({".json", path}), do: path |> File.read!() |> JSON.decode!()
  def parse({".exs", path}), do: Isolation.eval_file([path])
  def parse({_ext, _path}), do: :unsupported

  defp parsed({:ok, term}), do: {:ok, term}
  defp parsed({:error, _reason}), do: {:error, "cannot parse file"}

  defp tagged({:ok, entries}, _path), do: {:ok, entries}
  defp tagged({:error, reason}, path), do: {:error, {:invalid_baseline, path, reason}}

  @doc "Validates the decoded content of a baseline file."
  @spec new(term()) :: {:ok, entries()} | {:error, String.t()}
  def new(term), do: term |> Fields.normalize([:schema_version, :entries]) |> content()

  defp content({:ok, %{schema_version: @schema_version, entries: entries}})
       when is_list(entries) do
    with {:ok, valid} <- Fields.map_ok(entries, &entry/1) do
      valid |> Enum.group_by(& &1.id) |> unique()
    end
  end

  defp content({:ok, %{schema_version: @schema_version}}), do: {:error, "entries must be a list"}
  defp content({:ok, _other}), do: {:error, "schema_version must be #{@schema_version}"}
  defp content(error), do: error

  defp unique(groups) do
    for({id, [_first, _second | _rest]} <- groups, do: id)
    |> indexed(groups)
  end

  defp indexed([], groups), do: {:ok, Map.new(groups, fn {id, [entry]} -> {id, entry} end)}
  defp indexed([id | _rest], _groups), do: {:error, "duplicate id #{id}"}

  defp entry(record) do
    with {:ok, fields} <- Fields.normalize(record, @fields) do
      fields |> build() |> at(Map.get(fields, :id))
    end
  end

  defp at({:error, reason}, id), do: {:error, "entry #{inspect(id)}: #{reason}"}
  defp at(ok, _id), do: ok

  defp build(fields) do
    with {:ok, id} <- Fields.text(fields, :id),
         {:ok, location} <- Fields.text(fields, :location),
         {:ok, mutation} <- Fields.text(fields, :mutation),
         {:ok, reason} <- reason(Map.get(fields, :reason)),
         {:ok, justification} <- Fields.text(fields, :justification),
         {:ok, expires_on} <- Fields.date(fields, :expires_on),
         {:ok, ticket} <- Fields.optional_text(fields, :ticket) do
      complete(%Baseline{
        id: id,
        location: location,
        mutation: mutation,
        reason: reason,
        justification: justification,
        expires_on: expires_on,
        ticket: ticket
      })
    end
  end

  defp reason(value) when is_atom(value) and value != nil,
    do: value |> Atom.to_string() |> reason()

  defp reason(value) when value in @reasons, do: {:ok, String.to_existing_atom(value)}
  defp reason(nil), do: {:error, "reason is required"}

  defp reason(value),
    do: {:error, "reason #{inspect(value)} is not one of #{Enum.join(@reasons, ", ")}"}

  defp complete(%Baseline{reason: :covered_outside_suite, expires_on: nil}),
    do: {:error, "covered_outside_suite requires expires_on"}

  defp complete(%Baseline{reason: :covered_outside_suite, ticket: nil}),
    do: {:error, "covered_outside_suite requires ticket"}

  defp complete(entry), do: {:ok, entry}

  @doc "Moves results accepted by a valid entry to their bucket."
  @spec accept([map()], entries(), Date.t()) :: [map()]
  def accept(results, entries, today),
    do: Enum.map(results, &accept_one(&1, Map.get(entries, &1.mutant.id), today))

  defp accept_one(%{verdict: verdict} = result, %Baseline{} = entry, today)
       when verdict in @acceptable,
       do: entry.expires_on |> Fields.expired?(today) |> accepted(result, entry)

  defp accept_one(result, _entry, _today), do: result

  defp accepted(true, result, _entry), do: result

  defp accepted(false, result, entry),
    do: %{
      result
      | verdict: bucket(entry.reason),
        detail: "#{entry.reason}: #{entry.justification}"
    }

  defp bucket(:covered_outside_suite), do: :covered_outside_suite
  defp bucket(_reason), do: :accepted

  @doc "Expired `covered_outside_suite` entries, which fail the gate."
  @spec blocking(entries(), Date.t()) :: [String.t()]
  def blocking(entries, today) do
    for %Baseline{reason: :covered_outside_suite} = entry <- sorted(entries),
        Fields.expired?(entry.expires_on, today),
        do: "#{describe(entry)} expired on #{entry.expires_on} (#{entry.ticket})"
  end

  @doc "Warnings for stale entries and for other expired entries."
  @spec warnings(entries(), MapSet.t(String.t()), Date.t()) :: [String.t()]
  def warnings(entries, known_ids, today) do
    Enum.flat_map(sorted(entries), &warn(&1, MapSet.member?(known_ids, &1.id), today))
  end

  defp warn(entry, false, _today), do: ["Stale baseline entry: #{describe(entry)}"]

  defp warn(%Baseline{reason: :covered_outside_suite}, true, _today), do: []

  defp warn(entry, true, today) do
    for true <- [Fields.expired?(entry.expires_on, today)],
        do: "Expired baseline entry: #{describe(entry)}"
  end

  defp sorted(entries), do: entries |> Map.values() |> Enum.sort_by(& &1.id)
  defp describe(entry), do: "#{entry.id} at #{entry.location}"
end
