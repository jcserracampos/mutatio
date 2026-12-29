defmodule Mutatio.SampleProject do
  @moduledoc false

  alias Mutatio.FixtureProject

  def calc(extra \\ ""),
    do:
      "defmodule Sample.Calc do\n  def add(a), do: a + 1\n  def ignored(a), do: a * 3\n#{extra}end\n"

  def other,
    do:
      "defmodule Sample.Other do\n  def kind(a), do: a\nend\n\ndefmodule Sample.Protocol do\n  @callback run() :: :ok\nend\n"

  def files do
    %{
      "lib/calc.ex" => calc(),
      "lib/other.ex" => other(),
      "test/fixture_test.exs" =>
        "defmodule CalcTest do\n  use ExUnit.Case\n  test \"adds\", do: assert(Sample.Calc.add(1) == 2)\n  test \"ignores\", do: Sample.Calc.ignored(1)\nend\n",
      "test/other_test.exs" =>
        "defmodule OtherTest do\n  use ExUnit.Case\n  test \"kind\", do: assert(Sample.Other.kind(5) == 5)\nend\n"
    }
  end

  def create!(overrides \\ %{}), do: files() |> Map.merge(overrides) |> FixtureProject.create!()

  def git!(root, args),
    do:
      "git"
      |> System.cmd(
        [
          "-c",
          "user.name=t",
          "-c",
          "user.email=t@example.com",
          "-c",
          "commit.gpgsign=false" | args
        ],
        cd: root,
        stderr_to_stdout: true
      )
      |> ok!(root)

  def init!(root),
    do:
      root
      |> git!(["init", "-q"])
      |> FixtureProject.put!(%{".gitignore" => "/_build/\n/out/\n"})
      |> commit!()

  def commit!(root),
    do: root |> git!(["add", "-A"]) |> git!(["commit", "-q", "--allow-empty", "-m", "c"])

  defp ok!({_out, 0}, root), do: root
  defp ok!({out, _status}, _root), do: raise(out)
end
