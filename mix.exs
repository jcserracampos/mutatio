defmodule Mutatio.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :mutatio,
      version: @version,
      elixir: "~> 1.18",
      description: "Fast, generic mutation testing for Elixir projects.",
      start_permanent: false,
      preferred_cli_env: ["mutatio.run": :test],
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      dialyzer: [plt_add_apps: [:mix, :ex_unit, :tools], plt_local_path: "priv/plts"]
    ]
  end

  def cli, do: [preferred_envs: ["mutatio.run": :test]]

  def application, do: [extra_applications: [:logger, :crypto, :mix, :ex_unit]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end
end
