defmodule Mutatio.Git do
  @moduledoc false

  @doc "The commit a ref points to."
  @spec commit(Path.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def commit(root, ref),
    do: root |> run(["rev-parse", "--verify", "--quiet", ref <> "^{commit}"]) |> trimmed()

  @doc "The current commit, or nil outside a repository."
  @spec head(Path.t()) :: String.t() | nil
  def head(root), do: root |> commit("HEAD") |> or_nil()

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
