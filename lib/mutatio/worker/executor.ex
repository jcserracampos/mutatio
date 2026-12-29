defmodule Mutatio.Worker.Executor do
  @moduledoc false

  alias Mutatio.{AST, Isolation, Mutant, Verdict}
  alias Mutatio.Worker.Suite

  @type job :: %{
          seed: non_neg_integer(),
          stages: [[Suite.selection()]],
          timeout_ms: pos_integer(),
          compile_timeout_ms: pos_integer(),
          confirm_kills: boolean()
        }

  @spec compile(Macro.t(), String.t(), pos_integer()) ::
          {:ok, [{module(), binary()}]} | {:error, term()}
  def compile(ast, file, timeout) do
    {ast, Path.expand(file)} |> Isolation.call(&compile_quietly/1, timeout)
  end

  defp compile_quietly({ast, file}) do
    ast
    |> AST.plain()
    |> then(&Code.compile_quoted(&1, file))
  end

  @doc "Compiles, loads, runs and unloads one mutant."
  @spec evaluate(Macro.t(), Mutant.t(), job(), %{module() => {charlist(), binary()}}) :: map()
  def evaluate(ast, mutant, job, originals) do
    mutant
    |> Mutant.apply(ast)
    |> compile(mutant.file, job.compile_timeout_ms)
    |> restrict(Map.keys(originals))
    |> evaluated(job, originals)
  end

  defp restrict({:ok, binaries}, modules),
    do: {:ok, Enum.filter(binaries, fn {module, _bin} -> module in modules end)}

  defp restrict({:error, reason}, _modules), do: {:error, reason}

  defp evaluated({:error, reason}, _job, _originals), do: invalid(reason)
  defp evaluated({:ok, []}, _job, _originals), do: invalid(:module_not_compiled)

  defp evaluated({:ok, binaries}, job, originals),
    do: binaries |> load(originals) |> loaded(binaries, job, originals)

  defp invalid(reason), do: %{verdict: :invalid, killer: nil, detail: detail(reason), clean: true}

  @spec detail(term()) :: String.t()
  def detail({:crashed, {%{__exception__: true} = exception, _stack}}),
    do: exception |> Exception.message() |> clip()

  def detail(reason), do: reason |> inspect(limit: 10, printable_limit: 300) |> clip()

  defp clip(text), do: String.slice(text, 0, 500)

  defp load(binaries, originals),
    do: binaries |> Enum.map(&with_path(&1, originals)) |> swapped?()

  defp with_path({module, binary}, originals),
    do: {module, originals |> Map.fetch!(module) |> elem(0), binary}

  defp swapped?(entries), do: entries |> Enum.map(&swapped_one?/1) |> Enum.all?()

  defp swapped_one?({module, path, binary}) do
    module |> :code.soft_purge() |> replaced?(module, path, binary)
  end

  defp replaced?(true, module, path, binary),
    do: match?({:module, ^module}, :code.load_binary(module, path, binary))

  defp replaced?(false, _module, _path, _binary), do: false

  defp loaded(false, _binaries, _job, _originals),
    do: %{verdict: :retry, killer: nil, detail: nil, clean: false}

  defp loaded(true, binaries, job, originals) do
    job
    |> judge()
    |> unload(binaries, originals, job)
  end

  defp unload(%{verdict: :timeout} = result, _binaries, _originals, _job),
    do: Map.put(result, :clean, false)

  defp unload(result, binaries, originals, job) do
    binaries
    |> Enum.map(fn {module, _binary} -> restore_entry(module, Map.fetch!(originals, module)) end)
    |> Enum.map(&swapped_one?/1)
    |> Enum.all?()
    |> put_clean(result)
    |> verify_kill(job)
  end

  # A kill counts only when the killer test passes on the original code in the
  # same worker and state. Otherwise committed leftovers may have caused it.
  defp verify_kill(%{verdict: :killed, clean: true, killer: killer} = result, job) do
    [killer]
    |> bounded(job, 1)
    |> Verdict.pass()
    |> original_pass(result)
  end

  defp verify_kill(%{verdict: :killed} = result, _job), do: suspect(result)
  defp verify_kill(result, _job), do: result

  defp original_pass(:passed, result), do: result
  defp original_pass(_outcome, result), do: suspect(result)

  defp suspect(result) do
    %{
      result
      | verdict: :suspect,
        detail: "killer test fails on the original code in the same worker"
    }
  end

  defp put_clean(clean, result), do: Map.put(result, :clean, clean)

  defp restore_entry(module, {path, binary}), do: {module, path, binary}

  defp judge(job), do: job |> stages(job.stages) |> decided(job)

  defp stages(_job, []), do: :passed

  defp stages(job, [selection | rest]),
    do: selection |> bounded(job, 1) |> Verdict.pass() |> next(job, rest)

  defp next(:passed, job, rest), do: stages(job, rest)
  defp next(other, _job, _rest), do: other

  defp decided(:passed, _job), do: %{verdict: :survived, killer: nil, detail: nil}
  defp decided(:timeout, _job), do: %{verdict: :timeout, killer: nil, detail: nil}

  defp decided(:empty, _job),
    do: %{verdict: :indeterminate, killer: nil, detail: "no selected test ran"}

  defp decided({:failed, id}, %{confirm_kills: false}),
    do: %{verdict: :killed, killer: id, detail: nil}

  defp decided({:failed, id}, job),
    do: [id] |> bounded(job, 1) |> Verdict.pass() |> Verdict.confirm() |> confirmed(id)

  defp confirmed(verdict, id), do: %{verdict: verdict, killer: id, detail: nil}

  defp bounded(selection, job, max_failures) do
    selection
    |> Isolation.call(&Suite.run(&1, job.seed, max_failures), job.timeout_ms)
    |> finished()
  end

  defp finished({:ok, results}), do: results
  defp finished({:error, :timeout}), do: :timeout
  # A runner that dies under the mutant took the VM's test harness down with it.
  defp finished({:error, {:crashed, _reason}}), do: System.halt(70)
end
