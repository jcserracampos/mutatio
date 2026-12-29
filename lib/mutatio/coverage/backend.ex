defmodule Mutatio.Coverage.Backend do
  @moduledoc false

  alias Mutatio.Beam

  @type t :: :native | :cover

  @doc "Native JIT coverage on OTP 27 and newer, else `:cover`."
  @spec select(String.t()) :: t()
  def select(release \\ System.otp_release()), do: release |> String.to_integer() |> choose()

  @spec resolve(:auto | t()) :: t()
  def resolve(:auto), do: select()
  def resolve(:cover), do: :cover

  defp choose(release) when release >= 27, do: native?() |> chosen()
  defp choose(_release), do: :cover

  defp native?,
    do: function_exported?(:code, :coverage_support, 0) and code_call(:coverage_support, [])

  defp chosen(true), do: :native
  defp chosen(false), do: :cover

  defp cover_call(function, args), do: apply(:cover, function, args)

  defp code_call(function, args), do: apply(:code, function, args)

  @spec instrument(t(), [module()]) :: :ok
  def instrument(:native, modules) do
    modules
    |> Enum.map(&{&1, native_binary(&1)})
    |> load_native()
  end

  def instrument(:cover, modules) do
    :tools
    |> Mix.ensure_application!()
    |> then(fn :ok -> cover_call(:start, []) end)
    |> tap(fn _started -> Enum.each(modules, &cover!/1) end)
    |> ok()
  end

  defp cover!(module), do: :compile_beam |> cover_call([:code.which(module)]) |> covered!(module)

  defp covered!({:ok, module}, module), do: :ok

  defp ok(_value), do: :ok

  defp native_binary(module) do
    with {:ok, forms} <- Beam.forms(module),
         {:ok, ^module, binary} <-
           :compile.forms(forms, [:line_coverage, :binary, :debug_info, :return_errors]) do
      binary
    else
      error -> raise "cannot instrument #{inspect(module)} for coverage: #{inspect(error)}"
    end
  end

  defp load_native(binaries) do
    binaries
    |> tap(fn _binaries -> code_call(:set_coverage_mode, [:line]) end)
    |> Enum.each(fn {module, binary} -> Beam.load(module, :code.which(module), binary) end)
    |> tap(fn :ok -> code_call(:set_coverage_mode, [:none]) end)
  end

  @doc "Lines instrumented for `module`."
  @spec lines(t(), module()) :: [pos_integer()]
  def lines(backend, module), do: backend |> read(module) |> Enum.map(&elem(&1, 0))

  @doc "Lines executed since the last reset, clearing the counters."
  @spec take(t(), [module()]) :: [{module(), pos_integer()}]
  def take(backend, modules), do: Enum.flat_map(modules, &take_module(backend, &1))

  @spec reset(t(), [module()]) :: :ok
  def reset(:native, modules), do: Enum.each(modules, &code_call(:reset_coverage, [&1]))
  def reset(:cover, modules), do: Enum.each(modules, &cover_call(:reset, [&1]))

  defp take_module(backend, module) do
    backend
    |> read(module)
    |> Enum.flat_map(&hit(module, &1))
    |> cleared(backend, module)
  end

  defp hit(_module, {_line, missed}) when missed in [false, 0], do: []
  defp hit(module, {line, _hit}), do: [{module, line}]

  defp cleared([], _backend, _module), do: []
  defp cleared(hits, backend, module), do: tap(hits, fn _hits -> reset(backend, [module]) end)

  defp read(:native, module), do: code_call(:get_coverage, [:line, module])

  defp read(:cover, module),
    do: module |> cover_calls() |> Enum.map(fn {{_m, line}, calls} -> {line, calls} end)

  defp cover_calls(module), do: cover_call(:analyse, [module, :calls, :line]) |> elem(1)
end
