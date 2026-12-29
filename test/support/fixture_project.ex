defmodule Mutatio.FixtureProject do
  @moduledoc false

  @mix ~S"""
  defmodule Fixture.MixProject do
    use Mix.Project
    def project, do: [app: :fixture, version: "0.1.0", deps: []]
  end
  """

  @lib ~S"""
  defmodule Fixture do
    def add(a, b), do: a + b
    def ignored(a), do: a * 3
    def shared, do: 10
    def hang(a), do: a + 1
    def die(a), do: a + 1
    def broken(a), do: a + 1
    def flaky(a), do: a + 1
    def leak(a), do: a + 1
    def never(a), do: a - 1

    def kind(1), do: :one
    def kind(_other), do: :other
  end
  """

  @helper ~S"""
  ExUnit.start(exclude: [:external])
  :ets.new(:flips, [:named_table, :public])
  """

  @test ~S"""
  defmodule FixtureTest do
    use ExUnit.Case, async: true

    setup_all do
      %{shared: Fixture.shared()}
    end

    test "adds" do
      assert Fixture.add(1, 2) == 3
      assert Fixture.add(2, 2) == 4
    end

    test "ignores result" do
      Fixture.ignored(2)
    end

    test "shared", %{shared: shared} do
      assert shared == 10
    end

    test "hang", do: Fixture.hang(1)
    test "die", do: Fixture.die(1)
    test "broken", do: Fixture.broken(1)
    test "flaky", do: assert(Fixture.flaky(1) == 2)
    test "leak", do: Fixture.leak(1)
    test "kind", do: assert(Fixture.kind(1) == :one)

    @tag :external
    test "excluded", do: flunk("must not run")
  end
  """

  def create!(overrides \\ %{}) do
    System.tmp_dir!()
    |> Path.join("mutatio_fixture_#{System.unique_integer([:positive])}")
    |> populate(Map.merge(files(), overrides))
    |> compile!()
  end

  defp files do
    %{
      "mix.exs" => @mix,
      "lib/fixture.ex" => @lib,
      "test/test_helper.exs" => @helper,
      "test/fixture_test.exs" => @test
    }
  end

  def put!(root, files), do: populate(root, files)

  def update!(root, files), do: root |> populate(files) |> compile!()

  defp populate(root, files) do
    tap(root, fn dir ->
      Enum.each(files, fn {path, content} -> write!(Path.join(dir, path), content) end)
    end)
  end

  defp write!(path, content),
    do: path |> Path.dirname() |> File.mkdir_p!() |> put_file(path, content)

  defp put_file(:ok, path, content), do: File.write!(path, content)

  defp compile!(root) do
    "mix"
    |> System.cmd(["compile"], cd: root, env: [{"MIX_ENV", "test"}], stderr_to_stdout: true)
    |> compiled!(root)
  end

  defp compiled!({_output, 0}, root), do: root
  defp compiled!({output, _status}, _root), do: raise(output)
end

defmodule Mutatio.FixtureMutator do
  @moduledoc false
  @behaviour Mutatio.Mutator

  alias Mutatio.Mutation

  @impl true
  def id, do: "fixture"

  @impl true
  def positions, do: [:body]

  @impl true
  def mutate(_body, %{function: {name, _arity}}) do
    [Mutation.new("test", "mutate #{name}", name |> replacement() |> elem(1))]
  end

  defp replacement(:add), do: {:ok, 0}
  defp replacement(:ignored), do: {:ok, 0}
  defp replacement(:shared), do: {:ok, 11}
  defp replacement(:never), do: {:ok, 0}
  defp replacement(:kind), do: {:ok, 0}
  defp replacement(:hang), do: code("Process.sleep(:infinity)")
  defp replacement(:die), do: code("System.halt(3)")
  defp replacement(:broken), do: code("undefined_function_here()")

  defp replacement(:flaky),
    do: code("2 - (1 - min(:ets.update_counter(:flips, :n, 1, {:n, 0}) - 1, 1))")

  defp replacement(:leak) do
    code("Enum.each(1..5, fn _ -> spawn(fn -> Process.sleep(:infinity) end) end)")
  end

  defp code(source), do: {:ok, Code.string_to_quoted!(source)}
end
