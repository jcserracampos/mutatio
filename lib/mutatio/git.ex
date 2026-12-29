defmodule Mutatio.Git do
  @moduledoc false

  @doc "The commit a ref points to."
  @spec commit(Path.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def commit(root, ref),
    do: root |> run(["rev-parse", "--verify", "--quiet", ref <> "^{commit}"]) |> trimmed()

  @doc "The current commit, or nil outside a repository."
  @spec head(Path.t()) :: String.t() | nil
  def head(root), do: root |> commit("HEAD") |> or_nil()

  @spec merge_base(Path.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def merge_base(root, ref) do
    with {:ok, sha} <- commit(root, ref) do
      root |> run(["merge-base", sha, "HEAD"]) |> trimmed()
    end
  end

  @doc "Every file touched since `ref`, including deleted ones."
  @spec changed_files(Path.t(), String.t()) :: {:ok, [String.t()]} | {:error, term()}
  def changed_files(root, ref) do
    with {:ok, base} <- merge_base(root, ref),
         {:ok, names} <-
           run(root, ~w(diff --name-only -z --no-renames --relative) ++ [base, "HEAD", "--"]) do
      {:ok, String.split(names, <<0>>, trim: true)}
    end
  end

  @doc "Lines added or modified on the new side of each file since `ref`."
  @spec changed_lines(Path.t(), String.t()) ::
          {:ok, %{String.t() => [{pos_integer(), pos_integer()}]}} | {:error, term()}
  def changed_lines(root, ref) do
    with {:ok, sha} <- commit(root, ref),
         {:ok, diff} <- run(root, diff_args(sha)) do
      {:ok, parse(diff)}
    end
  end

  defp diff_args(sha) do
    ~w(diff --unified=0 --no-color --no-ext-diff --no-renames --relative --dst-prefix=b/ --src-prefix=a/) ++
      [sha <> "...HEAD", "--"]
  end

  @doc false
  def parse(diff) do
    diff
    |> String.split("\n")
    |> Enum.reduce({nil, :header, %{}}, &parse_line/2)
    |> elem(2)
  end

  defp parse_line("diff --git " <> _rest, {_file, _mode, acc}), do: {nil, :header, acc}

  defp parse_line("+++ b/" <> file, {_old, :header, acc}) do
    add(String.trim_trailing(file, "\t"), acc)
  end

  defp parse_line("@@ " <> hunk, {file, _mode, acc}) when is_binary(file),
    do: {file, :hunk, acc |> Map.update!(file, &(hunk_range(hunk) ++ &1))}

  defp parse_line(_line, state), do: state

  defp add(file, acc), do: {file, :header, Map.put(acc, file, [])}

  defp hunk_range(hunk) do
    ~r/^-[\d,]+ \+(\d+)(?:,(\d+))? @@/
    |> Regex.run(hunk, capture: :all_but_first)
    |> Kernel.||([])
    |> Enum.map(&String.to_integer/1)
    |> range()
  end

  defp range([start]), do: [{start, start}]
  defp range([_start, 0]), do: []
  defp range([start, count]), do: [{start, start + count - 1}]
  defp range([]), do: []

  @doc "Hunks `{old_start, old_count, new_start, new_count}` per file between a commit and HEAD."
  @spec hunks(Path.t(), String.t()) :: {:ok, %{String.t() => [tuple()]}} | {:error, term()}
  def hunks(root, sha) do
    with {:ok, _sha} <- commit(root, sha),
         {:ok, diff} <- run(root, List.replace_at(diff_args(sha), -2, sha <> "..HEAD")) do
      {:ok, parse_hunks(diff)}
    end
  end

  @doc false
  def parse_hunks(diff) do
    diff
    |> String.split("\n")
    |> Enum.reduce({:header, %{}}, &parse_hunk/2)
    |> elem(1)
  end

  defp parse_hunk("diff --git " <> _rest, {_file, acc}), do: {{:header, nil}, acc}

  defp parse_hunk("+++ b/" <> file, {{:header, nil}, acc}),
    do: {{:body, String.trim_trailing(file, "\t")}, acc}

  defp parse_hunk("@@ -" <> hunk, {{:body, file}, acc}),
    do: {{:body, file}, Map.update(acc, file, [hunk_sides(hunk)], &(&1 ++ [hunk_sides(hunk)]))}

  defp parse_hunk(_line, state), do: state

  defp hunk_sides(hunk) do
    hunk
    |> String.split(" ", parts: 3)
    |> Enum.take(2)
    |> Enum.flat_map(&side/1)
    |> List.to_tuple()
  end

  defp side("+" <> new), do: side(new)

  defp side(text), do: text |> String.split(",") |> Enum.map(&String.to_integer/1) |> counted()

  defp counted([start]), do: [start, 1]
  defp counted(both), do: both

  defp or_nil({:ok, sha}), do: sha
  defp or_nil({:error, _reason}), do: nil

  defp trimmed({:ok, output}), do: {:ok, String.trim(output)}
  defp trimmed(error), do: error

  defp run(root, args), do: "git" |> System.find_executable() |> run(root, args)

  defp run(nil, _root, _args), do: {:error, :git_not_found}

  defp run(git, root, args) do
    git
    |> System.cmd(["-c", "core.quotepath=off" | args],
      cd: root,
      stderr_to_stdout: true,
      env: [{"GIT_DIR", nil}, {"GIT_WORK_TREE", nil}, {"GIT_INDEX_FILE", nil}]
    )
    |> output(args)
  end

  defp output({out, 0}, _args), do: {:ok, out}
  defp output({out, _status}, args), do: {:error, {:git_failed, args, String.trim(out)}}
end
