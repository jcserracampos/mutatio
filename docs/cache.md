# Cache (format 1)

The cache lives in `cache_dir` (default `_build/mutatio_cache`).

| file | content |
|---|---|
| `manifest.json` | `format`, `mutatio_version`, `commit`, `environment`, `coverage_backend`, `tests`, `verdicts`, `sha256` of the payload |
| `report.json` | full report of the baseline |
| `data.etf` | compressed Erlang term with the inventory, the per-test coverage map and the verdicts |

Test file paths in the coverage map are relative to the project root. The
payload is decoded as is, so only restore caches written by a trusted run.

## Trust

Only `killed` verdicts are stored. Survivors, timeouts, crashes, invalid and
indeterminate verdicts are always computed again.

## Key

Each verdict is stored under a digest of:

- the mutant id;
- the covering tests and the content of their test files;
- the fingerprint of the mutated module and of every module those tests touched.

A module fingerprint combines its source file and the digest of its compiled
code, so a change that reaches a module at compile time invalidates it too.

## Invalidation

The whole cache is ignored when the environment or shared code changes.

- Environment: Elixir and OTP versions, `.tool-versions`, `mix.exs`,
  `mix.lock`, `config/`, `priv/`, every file under the test paths that is not a
  `*_test.exs` file (helpers, support, fixtures), every `@external_resource`,
  the Mutatio build, and the settings that shape verdicts (mutators, seed,
  excluded tags, test paths, literal tables, kill confirmation, coverage backend).
  Values read with `Application.compile_env` come from `config/`.
- Shared code: compiled test support and any source that defines a public macro
  or guard.

Modules that expose no instrumented line are part of every key.
