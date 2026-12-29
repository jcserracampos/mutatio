defmodule Mutatio.Worker do
  @moduledoc false
  # Entry point of a worker VM, started by the coordinator through Mix.

  alias __MODULE__
  alias Mutatio.{Beam, Isolation, Wire}
  alias Mutatio.Worker.{Executor, Health, Suite}

  defstruct [:suite, :config, sources: %{}, baseline: nil, served: 0]

  @spec main() :: no_return()
  def main do
    receive_frame()
    |> boot()
    |> announce()
    |> loop()
  end

  defp receive_frame, do: :line |> read_line() |> frame()

  defp read_line(mode), do: IO.read(:stdio, mode)

  defp frame(:eof), do: System.halt(0)
  defp frame({:error, _reason}), do: System.halt(0)
  defp frame(line), do: line |> Wire.decode() |> accepted()

  defp accepted(:noise), do: receive_frame()
  defp accepted({:ok, term}), do: term

  defp reply(term), do: term |> Wire.encode() |> IO.write()

  defp boot({:init, config, sources}) do
    config
    |> tap(fn _config -> prepare() end)
    |> start_suite(sources)
    |> tap(&reset(&1.config))
  end

  defp prepare do
    Mix.Project.config()
    |> Keyword.get(:aliases, [])
    |> Keyword.get(:test, [])
    |> setup_steps()
    |> Enum.each(&run_step/1)
    |> tap(fn :ok -> Mix.Task.run("app.start") end)
    |> tap(fn _started -> Code.put_compiler_option(:ignore_module_conflict, true) end)
    |> tap(fn _previous -> Isolation.ensure_started() end)
  end

  defp reset(config) do
    config |> Map.get(:worker_reset) |> run_reset()
  end

  defp run_reset(nil), do: :ok
  defp run_reset({module, function}), do: apply(module, function, [])

  @doc "Project setup steps that precede `test` in its alias."
  @spec setup_steps(String.t() | list()) :: list()
  def setup_steps(step) when is_binary(step), do: setup_steps([step])

  def setup_steps(steps) when is_list(steps) do
    steps |> Enum.any?(&test_step?/1) |> leading(steps)
  end

  defp leading(true, steps), do: Enum.take_while(steps, &(not test_step?(&1)))
  defp leading(false, _steps), do: []

  defp test_step?(step) when is_binary(step), do: step |> String.split() |> hd_step() == "test"
  defp test_step?(_step), do: false

  defp hd_step([name | _args]), do: name
  defp hd_step([]), do: ""

  defp run_step(step) when is_binary(step), do: step |> OptionParser.split() |> run_task()
  defp run_step(step) when is_function(step, 1), do: step.([])

  defp run_task([task | args]), do: task |> tap(&Mix.Task.reenable/1) |> Mix.Task.run(args)
  defp run_task([]), do: :ok

  defp start_suite(config, sources) do
    %Worker{
      config: config,
      suite: Suite.load(config.test_paths, Map.get(config, :test_helper)),
      sources: Map.new(sources, &prepare_source/1)
    }
  end

  defp prepare_source({file, ast, modules}) do
    {file, %{ast: ast, originals: originals(modules)}}
  end

  defp originals(modules) do
    modules
    |> Enum.uniq()
    |> Enum.flat_map(fn module ->
      module |> tap(&:code.ensure_loaded/1) |> Beam.original() |> entry(module)
    end)
    |> Map.new()
  end

  defp entry({:ok, original}, module), do: [{module, original}]
  defp entry({:error, :not_found}, _module), do: []

  defp announce(state), do: tap(state, fn _state -> reply({:ready, %{os_pid: System.pid()}}) end)

  defp loop(state), do: receive_frame() |> handle(state) |> loop()

  defp handle(
         {:coverage, %{modules: modules, seed: seed, exclude: exclude, backend: backend}},
         state
       ) do
    state.suite
    |> Suite.coverage(Enum.filter(modules, &known?(state, &1)), seed, exclude, backend)
    |> reply()
    |> keep(state)
  end

  defp handle({:survey, request, modules, only}, state) do
    state.suite
    |> Suite.survey(Enum.filter(modules, &is_list(:code.which(&1))), request, only)
    |> reply()
    |> keep(state)
  end

  defp handle({:verify, ids, seed}, state) do
    ids
    |> Suite.run(seed, :infinity)
    |> Enum.reject(&(&1.outcome == :passed))
    |> Enum.map(& &1.id)
    |> reply()
    |> keep(state)
  end

  defp handle({:evaluate, mutant, job}, state) do
    state
    |> warm()
    |> evaluate(Map.fetch!(state.sources, mutant.file), mutant, job)
  end

  defp handle(:stop, _state), do: System.halt(0)

  defp keep(:ok, state), do: state

  defp known?(state, module),
    do: Enum.any?(state.sources, fn {_file, source} -> Map.has_key?(source.originals, module) end)

  defp warm(%Worker{baseline: nil} = state), do: %{state | baseline: Health.snapshot()}
  defp warm(state), do: state

  defp evaluate(state, source, mutant, job) do
    source.ast
    |> Executor.evaluate(mutant, job, source.originals)
    |> recycle_flag(%{state | served: state.served + 1})
  end

  defp recycle_flag(result, state) do
    result
    |> Map.put(:recycle, recycle?(result, state))
    |> reply()
    |> keep(state)
  end

  defp recycle?(%{clean: false}, _state), do: true

  defp recycle?(_result, %Worker{config: config} = state) do
    Health.due?(state.served, config.recycle_every) or
      Health.drifted?(state.baseline, config.contamination_slack)
  end
end
