# Mutatio

Generic mutation testing for Elixir. The core only knows Elixir, ExUnit and Mix.

Mutants are compiled and loaded in memory inside long-lived worker VMs. Each
mutant runs only against the tests that covered the changed code during a
serial coverage pass.

The design is in [docs/SPEC.md](docs/SPEC.md). This repository currently
implements the local core: mutators, worker VMs, per-test coverage, stable ids
`mix mutatio.run`, a cache and `mix mutatio.baseline`.

## Requirements

Elixir 1.18 or newer and OTP 25 or newer. OTP 27+ uses native JIT coverage;
older releases use `:cover`.

## Usage

    defp deps do
      [{:mutatio, path: "../mutatio", only: [:dev, :test], runtime: false}]
    end

    # mix.exs
    def cli, do: [preferred_envs: ["mutatio.run": :test, "mutatio.baseline": :test]]

Run it on one or more files or directories:

    MIX_ENV=test mix mutatio.run lib/my_app/pricing.ex
    MIX_ENV=test mix mutatio.run lib --workers 4 --format json --output tmp/mutatio.json

Build the cache and a full report for the project:

    MIX_ENV=test mix mutatio.baseline

The report is saved as `report.json` in `cache_dir`. Coverage is measured for
every compiled module, including those outside `paths`. `--budget MINUTES`
stops starting new mutants after that time; the remaining ones are reported as
indeterminate and the command exits with 2.

## Configuration

Optional `.mutatio.exs`:

    [
      paths: ["lib"],
      ignore: [],
      test_paths: ["test"],
      mutators: [:core],
      exclude_tags: [:integration],
      workers: :schedulers,
      seed: 0,
      timeout: [factor: 3, floor_ms: 2_000],
      literal_tables: :sample,   # or :all, :none, [above: 32, size: 16]
      recycle_every: :infinity,
      contamination_slack: 20,
      partition: true,           # sets MIX_TEST_PARTITION to the worker number
      coverage_backend: :auto,   # or :cover
      confirm_kills: true,
      cache_dir: "_build/mutatio_cache",
      gate: [fail_on_survivor: true, fail_on_uncovered_changed_line: false],
      baseline: ".mutatio/baseline.exs",
      flaky: ["MyAppTest test name",
              %{test: "MyAppTest test other", owner: "team", expires_on: "2030-06-30"}]
    ]

Keys reserved for later phases (`adapters`, `isolated`, `budget_minutes`) are accepted and ignored.

Steps placed before `test` in the project's `test` alias (for example creating
a database) run when each worker boots.

## How verdicts are produced

- A failure must happen twice to count as `killed`; otherwise it is `indeterminate`.
- Each pass over the covering tests gets `max(floor_ms, factor * baseline duration)`.
- A mutant that takes the worker VM down is `crashed` and counts as killed.
- Tests that fail on the original code are listed as flaky and never kill mutants.
  Configured flaky tests stay excluded after `expires_on` and raise a warning.
- Score is `(killed + crashed) / (killed + crashed + survived)`.

See [docs/report.md](docs/report.md) for the JSON format and
[docs/cache.md](docs/cache.md) for the cache, and [docs/baseline.md](docs/baseline.md) for accepted survivors, and
`Mutatio.Mutator` for writing custom mutators.

## Current limitations

- No isolated mode: modules with compile-time dependents (macros, guards,
  structs, protocols) are recompiled in memory only.
- No equivalent-mutant detection yet.
- Literals inside patterns are not mutated.
- Umbrella projects are not handled yet.
- Coverage attribution relies on a synchronous hook installed in ExUnit's event
  delivery inside the worker VM, because formatter events are asynchronous.

## Development

    mix deps.get
    mix format --check-formatted
    mix credo --strict
    mix dialyzer
    mix test
