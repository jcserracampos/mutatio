# Mutatio

Generic mutation testing for Elixir. The core only knows Elixir, ExUnit and Mix.

Mutants are compiled and loaded in memory inside long-lived worker VMs. Each
mutant runs only against the tests that covered the changed code during a
serial coverage pass.

The design is in [docs/SPEC.md](docs/SPEC.md). This repository currently
implements the local core: mutators, worker VMs, per-test coverage, stable ids
`mix mutatio.run`, a cache, `mix mutatio.baseline`,
`mix mutatio.pr` and `mix mutatio.report`.

## Requirements

Elixir 1.18 or newer and OTP 25 or newer. OTP 27+ uses native JIT coverage;
older releases use `:cover`.

## Usage

    defp deps do
      [{:mutatio, path: "../mutatio", only: [:dev, :test], runtime: false}]
    end

    # mix.exs
    def cli, do: [preferred_envs: ["mutatio.run": :test, "mutatio.baseline": :test, "mutatio.pr": :test, "mutatio.report": :test]]

Run it on one or more files or directories:

    MIX_ENV=test mix mutatio.run lib/my_app/pricing.ex
    MIX_ENV=test mix mutatio.run lib --workers 4 --format json --output tmp/mutatio.json

Build the cache and a full report for the project:

    MIX_ENV=test mix mutatio.baseline

The report is saved as `report.json` in `cache_dir`. Coverage is measured for
every compiled module, including those outside `paths`. `--budget MINUTES`
stops starting new mutants after that time; the remaining ones are reported as
indeterminate and the command exits with 2.

Check the committed changes of a branch:

    MIX_ENV=test mix mutatio.pr --since origin/main

Only mutants touching lines changed since the merge base are evaluated. Lines
that edited or deleted test files covered in the cached coverage are evaluated
too, following those lines through the diff when their file also changed. Without a usable cache the whole suite's coverage is measured and the
current coverage of edited test files is used. The cache is never written by
this command. Save `_build/mutatio_cache` on the default branch and restore it
for pull request builds.

Merge and evaluate saved JSON reports:

    MIX_ENV=test mix mutatio.report part1.json part2.json

Without paths it evaluates the report of the last baseline.

| exit code | meaning |
|---|---|
| 0 | gate passed |
| 1 | gate failed: a new survivor, an expired `covered_outside_suite` entry, or an uncovered changed line when configured to fail |
| 2 | could not score: invalid settings, corrupt cache, tests failing on the original code, or mutants left out by the budget |

Surviving mutants on changed lines fail the gate. Surviving mutants on
unchanged lines that were only re-evaluated because a test file changed are
reported as warnings, so a pull request that only edits tests does not fail
because of survivors that already existed. Uncovered changed lines only warn
unless `fail_on_uncovered_changed_line` is true.

## Configuration

Optional `.mutatio.exs`:

    [
      paths: ["lib"],
      ignore: [],
      test_paths: ["test"],
      ignore_log_calls: [Logger], # modules, or {module, function}, whose calls are not mutated
      test_helper: nil,         # default: the closest test_helper.exs at or above each test path
      max_unhealthy_share: 0.25, # refuse the run when more tests fail or are flaky on the original code
      mutators: [:core],
      exclude_tags: [:integration],
      workers: :schedulers,
      seed: 0,
      timeout: [factor: 3, floor_ms: 20_000],
      literal_tables: :sample,   # or :all, :none, [above: 32, size: 16]
      recycle_every: :infinity,
      contamination_slack: 20,
      partition: true,           # sets MIX_TEST_PARTITION to the worker number
      coverage_backend: :auto,   # or :cover
      confirm_kills: true,
      worker_reset: nil,         # optional {module, function} run whenever a worker boots
      cache_dir: "_build/mutatio_cache",
      gate: [fail_on_survivor: true, fail_on_uncovered_changed_line: false],
      budget_minutes: 10,        # limit for mix mutatio.pr
      baseline: ".mutatio/baseline.exs",
      flaky: ["MyAppTest test name",
              %{test: "MyAppTest test other", owner: "team", expires_on: "2030-06-30"}]
    ]

Keys reserved for later phases (`adapters`, `isolated`) are accepted and ignored.

Each entry of `test_paths` is a directory, searched recursively, or a single
`*_test.exs` file. A run, baseline or pull request check stops with exit code 2
when an entry selects no test file, instead of silently running fewer tests.

When `test_paths` points to a subdirectory such as `test/billing`, the closest
`test_helper.exs` in that directory or one of its parents, up to the project
root, is loaded. Set `test_helper` to load a specific file instead; a missing
file stops the run.

Calls to `Logger` and everything inside them, including piped calls and the
deletion of a log statement, are not mutated. `ignore_log_calls` takes modules
and `{module, function}` pairs, and `[]` mutates log calls like any other code.

A run stops with exit code 2 when no test passes on the original code, or when
more than `max_unhealthy_share` of the tests fail or are flaky on it. Set it to
`1.0` to disable that check.

Steps placed before `test` in the project's `test` alias (for example creating
a database) run when each worker boots.

## Database connections

Each worker is a separate VM that starts the application, so it opens its own
database connections. Coverage runs in one more worker. Size the database so it
accepts every worker at once:

    max_connections >= (workers + 1) * connections per worker + reserved connections

`connections per worker` is the sum of the pool sizes of every repository the
application starts, including replicas, plus connections opened outside the
pools, such as `Ecto.Adapters.SQL.Sandbox.unboxed_run/2`. With the PostgreSQL
default of `max_connections = 100`, 8 workers and two repositories with pools of
10 already exceed the limit. When a worker cannot boot because the database
refuses or delays connections, the error names the worker and suggests reducing
`workers` or raising `max_connections`.

## How verdicts are produced

- A failure must happen twice to count as `killed`; otherwise it is `indeterminate`.
- A kill also requires the killer test to pass on the original code, in the same
  worker and the same state, after the original modules are restored. Tests that
  commit data outside a sandbox and clean it up in `on_exit` can leave that data
  behind when a worker is killed by a timeout or a crash, and a later test that
  counts rows then fails for any mutant. When the killer test fails on the
  original code, the mutant runs once more in a fresh worker. If the killer test
  still fails on the original code, the mutant is `indeterminate`, never `killed`.
- `worker_reset` names a `{module, function}` that runs with no arguments every
  time a worker boots, after the test helper is loaded. Use it to remove state
  committed outside the sandbox, for example rows left by tests that use
  `Ecto.Adapters.SQL.Sandbox.unboxed_run/2`, so the rerun of a suspect kill can
  recover the real verdict. Without it, such mutants stay `indeterminate`.
- Each pass over the covering tests gets `max(floor_ms, factor * baseline duration)`.
  The baseline duration only counts the tests themselves, so the default floor of
  20 seconds leaves room for `setup_all`, `on_exit` and contention between workers.
  Lower `floor_ms` to detect endless loops sooner.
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

## License

Mutatio is released under the MIT License. See [LICENSE](LICENSE).
