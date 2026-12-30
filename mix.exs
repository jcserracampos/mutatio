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
      preferred_cli_env: preferred_envs(),
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      package: package(),
      source_url: "https://github.com/jcserracampos/mutatio",
      docs: docs(),
      dialyzer: [plt_add_apps: [:mix, :ex_unit], plt_local_path: "priv/plts"]
    ]
  end

  def cli, do: [preferred_envs: preferred_envs()]

  def application, do: [extra_applications: [:logger, :crypto, :mix, :ex_unit]]

  defp preferred_envs,
    do: [
      "mutatio.run": :test,
      "mutatio.baseline": :test,
      "mutatio.pr": :test,
      "mutatio.report": :test
    ]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => "https://github.com/jcserracampos/mutatio"},
      files: ~w(lib docs .formatter.exs mix.exs README.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: [
        "README.md",
        "docs/SPEC.md",
        "docs/report.md",
        "docs/cache.md",
        "docs/baseline.md",
        "LICENSE"
      ]
    ]
  end

  defp deps do
    [
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end
end
