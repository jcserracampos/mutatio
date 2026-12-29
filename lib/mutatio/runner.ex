defmodule Mutatio.Runner do
  @moduledoc false
  # Drives N worker VMs, one mutant per worker at a time.

  alias Mutatio.{CoverageMap, Isolation, Planner}
  alias Mutatio.Runner.{Handle, Queue}

  @retries 1

  def context(config, sources, root) do
    %{
      config: config,
      root: root,
      code_paths: [:mutatio |> :code.lib_dir() |> to_string() |> Path.join("ebin")],
      sources: Enum.map(sources, &{&1.file, &1.ast, &1.modules})
    }
  end

  @spec coverage(map(), [module()]) :: {:ok, CoverageMap.t(), atom()} | {:error, term()}
  def coverage(%{config: config} = context, modules) do
    with :ok <- Isolation.ensure_started(),
         {:ok, handle} <- Handle.boot(1, context) do
      handle
      |> Handle.request(
        {:coverage,
         %{
           modules: modules,
           seed: config.seed,
           exclude: config.exclude_tags,
           backend: config.coverage_backend
         }},
        :infinity
      )
      |> tap(fn _reply -> Handle.stop(handle) end)
      |> coverage_result()
    end
  end

  @doc """
  Measures coverage of a whole project. With `verify?` the tests that passed run
  a second time in the same worker.
  """
  @spec survey(map(), [module()], term(), boolean()) ::
          {:ok, CoverageMap.t(), atom()} | {:error, term()}
  def survey(%{config: config} = context, modules, only, verify?) do
    with :ok <- Isolation.ensure_started(),
         {:ok, handle} <- Handle.boot(1, context) do
      handle
      |> Handle.request(
        {:survey,
         %{seed: config.seed, exclude: config.exclude_tags, backend: config.coverage_backend},
         modules, only},
        :infinity
      )
      |> coverage_result()
      |> verify(verify?, handle, config.seed)
      |> tap(fn _result -> Handle.stop(handle) end)
    end
  end

  defp verify({:ok, coverage, backend}, true, handle, seed) do
    handle
    |> Handle.request(
      {:verify, for({id, %{outcome: :passed}} <- coverage.tests, do: id), seed},
      :infinity
    )
    |> verified(coverage, backend)
  end

  defp verify(result, _verify?, _handle, _seed), do: result

  defp verified({:ok, failed}, coverage, backend),
    do: {:ok, CoverageMap.put_failed(coverage, Enum.uniq(failed)), backend}

  defp verified({:error, reason}, _coverage, _backend), do: {:error, {:coverage_failed, reason}}

  defp coverage_result({:ok, {:ok, %{records: records, lines: lines, backend: backend}}}) do
    {:ok, CoverageMap.new(records, lines), backend}
  end

  defp coverage_result({:ok, {:error, reason}}), do: {:error, {:coverage_failed, reason}}
  defp coverage_result({:error, reason}), do: {:error, {:coverage_failed, reason}}

  @spec execute(map(), [tuple()], (pos_integer() -> term()) | nil) ::
          {:ok, [map()], non_neg_integer()} | {:error, term()}
  def execute(_context, [], _progress), do: {:ok, [], 0}

  def execute(context, jobs, progress) do
    with :ok <- Isolation.ensure_started(),
         {:ok, queue} <- Queue.start_link(jobs, progress, Map.get(context, :deadline)) do
      1..min(context.config.workers, length(jobs))
      |> Enum.map(&slot(&1, context, queue))
      |> Task.await_many(:infinity)
      |> tap(fn _slots -> Queue.stop(queue) end)
      |> gather()
    end
  end

  defp slot(index, context, queue) do
    Task.Supervisor.async_nolink(Mutatio.TaskSupervisor, fn ->
      serve(%{
        index: index,
        context: context,
        queue: queue,
        handle: nil,
        results: [],
        recycled: 0
      })
    end)
  end

  defp gather(slots), do: slots |> Enum.find(&match?({:error, _reason}, &1)) |> combine(slots)

  defp combine({:error, reason}, _slots), do: {:error, reason}

  defp combine(nil, slots) do
    {:ok, Enum.flat_map(slots, & &1.results), slots |> Enum.map(& &1.recycled) |> Enum.sum()}
  end

  defp serve(state), do: state.queue |> Queue.next() |> dispatch(state)

  defp dispatch(:empty, state) do
    state |> tap(&Handle.stop(&1.handle)) |> Map.take([:results, :recycled])
  end

  defp dispatch({:ok, job}, state), do: state |> run_job(job, @retries) |> continue()

  defp continue({:error, reason}), do: {:error, reason}
  defp continue(state), do: state |> tap(&Queue.completed(&1.queue)) |> serve()

  defp run_job(state, entry, retries), do: state |> ensure_worker() |> with_worker(entry, retries)

  defp ensure_worker(%{handle: nil} = state),
    do: state.index |> Handle.boot(state.context) |> booted(state)

  defp ensure_worker(state), do: state

  defp booted({:ok, handle}, state), do: %{state | handle: handle}
  defp booted({:error, reason}, _state), do: {:error, reason}

  defp with_worker({:error, reason}, _entry, _retries), do: {:error, reason}

  defp with_worker(state, {mutant, job}, retries) do
    :timer.tc(fn ->
      Handle.request(state.handle, {:evaluate, mutant, job}, Handle.budget(job))
    end)
    |> to_ms()
    |> settle(state, {mutant, job}, retries)
  end

  @doc false
  def to_ms({microseconds, value}), do: {div(microseconds, 1000), value}

  defp settle({_elapsed, {:ok, %{verdict: :retry}}}, state, entry, retries) when retries > 0 do
    state |> recycle() |> run_job(entry, retries - 1)
  end

  defp settle({_elapsed, {:ok, %{verdict: :suspect}}}, state, entry, retries) when retries > 0 do
    state |> recycle() |> run_job(entry, retries - 1)
  end

  defp settle({elapsed, reply}, state, {mutant, job}, _retries) do
    reply
    |> outcome()
    |> record(state, base(mutant, job), elapsed)
  end

  defp base(mutant, job),
    do: mutant |> Planner.decided(nil, nil, job.covered_by) |> Map.put(:key, Map.get(job, :key))

  @doc false
  def outcome({:ok, %{verdict: :suspect, killer: killer, detail: detail}}),
    do: {%{verdict: :indeterminate, killer: killer, detail: detail}, true}

  def outcome({:ok, %{verdict: :retry}}),
    do: {%{verdict: :indeterminate, killer: nil, detail: "module could not be reloaded"}, true}

  def outcome({:ok, %{verdict: _verdict, recycle: recycle} = reply}),
    do: {Map.take(reply, [:verdict, :killer, :detail]), recycle}

  def outcome({:error, :timeout}),
    do: {%{verdict: :timeout, killer: nil, detail: "worker stopped responding"}, true}

  def outcome({:error, {:exited, status, _log}}),
    do: {%{verdict: :crashed, killer: nil, detail: "worker exited with status #{status}"}, true}

  defp record({fields, recycle}, state, base, elapsed) do
    state
    |> update_in([:results], &[base |> Map.merge(fields) |> Map.put(:duration_ms, elapsed) | &1])
    |> retire(recycle)
  end

  defp retire(state, true), do: recycle(state)
  defp retire(state, false), do: state

  defp recycle(state) do
    state
    |> tap(&Handle.stop(&1.handle))
    |> Map.merge(%{handle: nil, recycled: state.recycled + 1})
  end
end
