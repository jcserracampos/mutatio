# Mutatio: generic mutation testing for Elixir

Status: design closed on 2026-12-29.

## 1. Why

A pilot with an existing Elixir mutation testing tool on two modules of a first adopter project gave:

- 288 mutants: 186 killed, 41 survived, 39 invalid, 19 no coverage, 3 equivalent, 0 timeouts. Score 81.94%.
- 38.6 min total, of which ~20-24 min was per-test coverage collection over 311 test files, one at a time.
- That tool writes each mutant to disk, deletes the `.beam` and runs `mix test` in a subprocess per mutant. With `--since` over 57 files (1,694 mutants), 245 of 315 executed mutants timed out at 10 s, most likely `mix test` boot time, not loops.
- No way to accept known harmless survivors (no baseline/ignore file).

The survivors were real test gaps (9 entries of a constant table never tested, 3 removable guards, 3 clauses never executed). Mutation testing works; the tooling is too slow and has no CI story.

Goal: a generic Elixir library that makes mutation testing fast enough to run on every pull request, with reusable caches, persisted artifacts and a reviewable baseline.

## 2. Name

`mutatio` (Latin for "change, mutation"). Checked on 2026-12-29: not taken on Hex (`https://hex.pm/api/packages/mutatio` returns 404) and no Elixir repo with that name on GitHub. Fallbacks, all free on Hex on the same date: `mutasi`, `mutasjon`, `mutazione`, `mutacion`. (`mutare` is taken.)

## 3. Principles

1. **Generic.** The core knows only Elixir, ExUnit and Mix. It does not know Ecto, Oban, RabbitMQ, Phoenix, business domains or any specific project. The first adopter project is only the first consumer.
2. **No house rules baked in.** Team conventions (code style rules, domain mutators, domain invariants) are opt-in packs or project config, never defaults, so each project can choose.
3. **Same command locally and in CI.** All logic lives in Mix tasks that read and write one cache directory. CI integrations only restore/save that directory and render output.
4. **Never lie in the score.** Anything that did not produce a real verdict (invalid, timeout, crashed VM, flaky, no coverage, covered only by excluded tests) is reported in its own bucket, never counted as killed by accident and never hidden.
5. **Deterministic.** Fixed seed per run, kills confirmed twice, flaky tests tracked separately.

## 4. Non-goals (v1)

- Running mutants against external sandboxes or real services.
- Replacing property-based testing (StreamData/PropCheck) or end-to-end smoke tests. Mutatio measures how strong the deterministic suite is.
- Languages other than Elixir (Erlang support can come later through the same mutator API).
- Mutating `deps/`, generated code, or test files themselves.

## 5. Architecture

### 5.1 Runner: persistent worker VMs

- A coordinator spawns N worker VMs (default: number of schedulers, configurable). Each worker is a long-lived BEAM running the project's test environment, booted once per job.
- **One mutant per worker VM at a time.** `:code.load_binary/3` is global to the VM, so parallelism comes from multiple workers, not from ExUnit `async`.
- Each worker gets an isolated environment through adapters (see 5.5). The default partition key follows the `MIX_TEST_PARTITION` convention so database-backed projects get one database per worker.
- Mutant lifecycle inside a worker:
  1. Compile the mutated AST in memory to a binary (`Code.compile_quoted/2` or equivalent), never writing to disk.
  2. Load it with `:code.load_binary/3`.
  3. Run only the tests that cover the mutated location (see 5.2) through ExUnit, selecting them with `exclude: [:test], include: [test: name]` (every ExUnit test carries the `:test` tag). Validate on every supported Elixir version that `ExUnit.run/0` can be invoked repeatedly with modules already loaded; if not, implement an equivalent in-process runner.
  4. Restore the original module from the binary kept in memory, after `:code.soft_purge/1`. If `soft_purge` returns `false` (processes still running old code) or processes/ETS/queues grew unexpectedly, mark the worker as contaminated and recycle it.
- **Isolated mode (fallback, slower):** compile to disk and run in a fresh VM, recompiling compile-time dependents. Chosen by rule, not by a static list:
  - The module has compile-time dependents (`mix xref graph --label compile`): macros, `defguard`, structs, protocols/impls, `@compile :inline`.
  - The project marks a module or test file as isolated in config.
- Processes that are alive (GenServer, Supervisor, Broadway, Oban) can use in-memory mode: their callbacks are fully-qualified calls and pick up the new code. Contamination is detected afterwards (soft purge, leftover processes, message queue growth) and the worker is recycled.
- Test files that touch global state (`Application.put_env`, `:persistent_term`, `Mox.set_mox_global`, named `start_supervised`) run with `max_cases: 1` and the worker is recycled every K mutants (configurable). Detection can start as config and later be static analysis.
- **Timeout per mutant:** `k × measured duration of the covering tests on the baseline`, with a floor (defaults k=3, floor 2 s, configurable). A timeout leaves the worker contaminated, so recycle it.
- **Crashes:** a mutant that kills the VM (halt, atom table, ETS, `persistent_term` abuse) is caught by the external supervisor, the worker is restarted and the verdict is `crashed`, which counts as killed.
- **No `try/rescue` for isolation.** Use `Task.Supervisor.async_nolink/3` plus monitors, and supervised OS processes for workers.

### 5.2 Per-test coverage map

- Computed once on the baseline (default branch), serially (`max_cases: 1`), with a custom ExUnit formatter that resets counters on `test_started` and collects on `test_finished`.
- On OTP 27+, use native JIT coverage (`+JPcover`, `:code.get_coverage/2`, `:code.reset_coverage/1`). Fall back to `:cover` on older OTP.
- Lines executed in `setup_all` are attributed to every test in that module. Background processes (Oban, Broadway, timers) may attribute hits to whatever test is running; that only causes extra tests to run, which is safe.
- On a PR run, only recompute coverage for changed test files and for tests that cover changed source files.
- Output: `location -> [test_id]` plus per-test duration, stored in the cache.

### 5.3 Stable mutant id

Line/column break on any edit above them. Mutant id:

```
{module, function/arity, clause_index, child_path_in_clause, mutator_id, hash(normalized clause AST without meta)}
```

The id is serialized as a short stable string (e.g. base32 of a hash of the tuple) plus a human-readable form for reports.

### 5.4 Cache

- Verdict cache key: `mutant_id + hash(covering tests) + hash(modules those tests touch, from the coverage map) + hash(environment)`.
- Environment hash covers: Elixir/OTP versions, `.tool-versions`, `mix.exs`, `mix.lock`, `config/`, `test/test_helper.exs`, `test/support/`, `priv/` (migrations and seeds), every `@external_resource`, `Application.compile_env` reads, the mutatio version and the enabled mutator set.
- **Asymmetric trust:** a cached `killed` is reused when the key matches. `survived`, `timeout`, `no_coverage`, `indeterminate` and `crashed` are always re-run on a PR because they decide the gate and are few.
- Conservative invalidation: anything in the environment hash changes, or a compile-time dependent of a changed file changes, invalidates the affected entries (or everything, when unsure).
- The cache lives in one directory (default `_build/mutatio_cache` or configurable) with a versioned manifest. Format is documented.

### 5.5 Adapters (opt-in)

Behaviour `Mutatio.Adapter` with callbacks for worker setup/teardown, per-mutant reset and environment hash contributions. Shipped adapters, each in a separate optional package or behind an optional dependency:

- `ecto_sandbox`: one database per worker (partition), sandbox checkout per test, migrations at worker boot.
- `oban`: testing mode and drain helpers.
- Generic hooks: project-defined `setup_worker/1`, `teardown_worker/1`, `before_mutant/1`, `after_mutant/1` (for example, a RabbitMQ vhost per partition).

A project with only ExUnit needs no adapter.

### 5.6 Mutators

Behaviour `Mutatio.Mutator` (public, documented): receives an AST node plus context, returns zero or more mutated nodes with a stable `mutator_id` and description. Mutators must be testable without running anything (unit test on `quote`).

**Core pack (on by default):** arithmetic, comparison, boundary (`>` to `>=`), boolean, negate conditionals, literal (numbers, strings, lists, atoms), return value, statement deletion, function call removal/argument swap, pipe stage removal, guard removal, `case`/`cond`/`with` clause deletion, `{:ok, _}` to `{:error, _}` and back, map/Enum semantics, `rem`/`div`/bitwise.

**Optional packs (only load when the dependency exists):**
- `ecto`: remove `where` filters (e.g. `is_nil(deleted_at)`), remove `lock: "FOR UPDATE"`, remove `on_conflict` or swap `:nothing` for `:replace_all`, remove `unique_constraint`/`validate_*` from changesets, remove an `Ecto.Multi` operation, move an operation outside `Repo.transaction`.
- `oban`: `perform` returning `:ok` instead of `{:error, _}`, remove `unique:`, `{:snooze, n}` to `:discard`, remove `max_attempts`.
- `decimal`: `Decimal` arithmetic to float, `Decimal.compare/2` to `==`, rounding mode swap (`:half_up` to `:floor`/`:ceiling`).

**Project packs (not in mutatio, written by each team with the public API):** for example a payments pack: tenant filter removal (`company_id`/`partner_id`), status transition removal, residual cent adjustment removal in prorating, sign flip on debit/credit, webhook signature check removal, provider status mapping swap. This is the proof that the API is good enough.

**Literal tables** (maps/lists of constants like `@limits`) are sampled or weighted (configurable) so one table does not flood the report.

### 5.7 Equivalent mutants

- Drop mutants that compile to byte-identical BEAM (trivial compiler equivalence).
- Drop AST-identity cases (`a + 0` vs `a - 0`, etc.).
- Everything else goes through the baseline file (section 7).

## 6. CLI (Mix tasks)

- `mix mutatio.baseline`: on the default branch. Builds the coverage map, runs all mutants in scope, writes the cache and a full report. Only this task should write the shared CI cache.
- `mix mutatio.pr --since <ref>`: restores cache from the merge base, mutates only changed lines (new-file side of `git diff --unified=0 <ref>...HEAD`). If the PR changes test files, also mutates the `lib` lines those tests covered in the base coverage map, so a PR that weakens or deletes tests is caught. Supports `--shard i/n` (sharding by mutant id) and a time budget.
- `mix mutatio.report`: merges shard results, renders outputs, applies the gate, sets the exit code.
- `mix mutatio.run <files>`: local ad hoc run on chosen files (developer loop).
- Common flags: `--workers`, `--budget`, `--seed`, `--format terminal|json|markdown|github|sarif`, `--output`, `--config`.

Exit codes: 0 gate passed, 1 gate failed (new survivor, or uncovered changed line when configured to fail), 2 run could not be scored (baseline broken, tests fail on original code, config error).

## 7. Baseline file (accepted survivors)

Versioned in the project repo (default `.mutatio/baseline.exs` or `.json`), documented format with a schema version. Each entry:

- `id` (stable mutant id), human-readable location and mutation, `reason` (one of the three below), `justification` (one line, with a link to the test, rule or validation point), optional `expires_on`, optional `ticket`.

Allowed reasons (enforced by the tool):
1. `equivalent`: proven no observable behavior change (explain why).
2. `unreachable_defensive`: a guard protecting a state the boundary already prevents (cite where the boundary validates).
3. `covered_outside_suite`: only killed by integration/sandbox tests excluded from the deterministic suite. Requires `expires_on` and `ticket`.

"Missing test" is never a valid reason. Entries whose id no longer exists produce a warning (stale entry), not a failure. Expired type 3 entries fail the gate. Projects should protect this file with CODEOWNERS (a project decision, documented as a recommendation).

## 8. Outputs

- Terminal: summary plus survivors with diff-style snippets.
- JSON report (documented, versioned schema) for tools, automation and dashboards.
- Markdown summary (for `$GITHUB_STEP_SUMMARY` or any CI).
- GitHub annotations (`::warning file=,line=::`), respecting GitHub's per-step annotation limit (summarize the rest).
- SARIF (optional: on private repos it needs GitHub Advanced Security).
- Buckets always shown separately: killed, survived, invalid, timeout, crashed (counted as killed), equivalent, no coverage, covered only by excluded tests, indeterminate (only killed by a known flaky test), accepted (baseline).
- Score: killed / (killed + survived). Also report suite flaky rate (baseline runs the clean suite twice) and job time.

## 9. Determinism and flaky tests

- Fixed seed per run (also for StreamData), recorded in the report.
- A mutant is `killed` only if the covering test fails twice. Fail then pass = `indeterminate`.
- Tests failing on the original code during baseline are recorded as flaky and never count as kills.
- Projects can keep a flaky list in config with owner and expiry; expired entries warn loudly.

## 10. CI integration

- Reference GitHub Actions setup shipped as docs plus a reusable composite action (restore/save cache, run task, publish summary and annotations). Nothing in the core depends on GitHub.
- Default branch workflow: `mix mutatio.baseline` on every merge, saves cache keyed by commit SHA.
- PR workflow: skip drafts; run on `ready_for_review` and later pushes; `concurrency` cancels the previous run of the same PR; restore cache from the merge base (read only, never `pull_request_target`); `mix mutatio.pr --since origin/<base>`; optional matrix sharding plus a final `mix mutatio.report`.
- Default budget 10 min per PR job (configurable).
- Rollout recommendation (documented): start as a non-required check, make it required per project once stable.

## 11. Configuration

One project file (default `.mutatio.exs`), for example:

```elixir
[
  paths: ["lib"],
  ignore: ["lib/my_app_web/telemetry.ex"],
  adapters: [Mutatio.Adapters.EctoSandbox],
  mutators: [:core, :ecto, :oban, MyApp.Mutators.Domain],
  isolated: [modules: [MyApp.Macros], test_files: ["test/global_state_test.exs"]],
  exclude_tags: [:integration, :external],
  workers: :schedulers,
  budget_minutes: 10,
  timeout: [factor: 3, floor_ms: 2_000],
  literal_tables: :sample,
  gate: [fail_on_survivor: true, fail_on_uncovered_changed_line: false],
  baseline: ".mutatio/baseline.exs",
  cache_dir: "_build/mutatio_cache"
]
```

## 12. Compatibility

- Matrix: at least the last three Elixir minors and OTP 25 through the latest (native coverage only on OTP 27+).
- Umbrella projects supported (per-app scope, shared cache).
- Works without any adapter for plain ExUnit projects.

## 13. Delivery plan

Each phase is one or more small PRs, in sequence (no stacked PRs sent for review in parallel).

**Phase 0: repo and skeleton**
- Standalone Mix project `mutatio`. Begin with a local repo.
- CI for the library itself (format, credo, dialyzer, tests, Elixir/OTP matrix).

**Phase 1: correct core, local only**
- Core mutators + `Mutatio.Mutator` behaviour with unit tests.
- Persistent worker VM runner with in-memory load/restore, soft purge, recycling, timeouts, crash handling.
- Per-test coverage map (serial pass), stable ids.
- `mix mutatio.run` with terminal and JSON output.
- Acceptance: on two modules of the first adopter project, reproduce the pilot findings (same real survivors: the untested entries of a constant table, the removable guards and the uncovered clauses) with a total time of a few minutes instead of 38, and zero timeouts caused by boot time.

**Phase 2: cache, baseline and gate**
- Cache with asymmetric trust and conservative invalidation.
- `mix mutatio.baseline`, `mix mutatio.pr --since`, `mix mutatio.report`, baseline file with enforced reasons, exit codes.
- Test-file changes trigger mutation of previously covered `lib` lines.
- Acceptance: on the first adopter project, a PR-scoped run on a typical small change finishes under 10 min with a warm cache.

**Phase 3: adapters, optional packs, CI**
- `ecto_sandbox` and `oban` adapters, generic hooks, `ecto`/`oban`/`decimal` mutator packs.
- GitHub reference workflow and composite action, markdown summary, annotations, optional SARIF, sharding.
- Acceptance (gate validation, from QA): plant 5 known payment-style bugs without tests in a branch of the first adopter project (one each for idempotency, status transition, prorating conservation, lock/transaction, tenant filter) and confirm the PR check blocks all of them.

**Phase 4: prove it is generic**
- Run with zero code changes on a second project (another application or a small sample app) using only config.
- Write a domain mutator pack in a separate place using only the public API.
- Docs: README, configuration reference, mutator authoring guide, CI guide, report/baseline schemas.

**Required-check criteria per project (from QA, measured over 4 weeks or 30 PRs):** p95 job time under 10 min; false positives under 5% of reported survivors; invalid mutants under 10% (pilot: 13.5%); stable flaky rate with no PR blocked only by flakiness; at least one real test gap found and fixed thanks to the check; no expired `covered_outside_suite` entries.

## 14. Engineering rules for building mutatio

- Everything written in the repo (code, docs, commits, PR titles/bodies) in English. No tool attribution or signatures.
- The library's own code follows a fixed set of Elixir style rules. This applies to mutatio's code only; mutatio must not impose those rules on projects that use it.
- Isolation through supervision and monitors, no `try/rescue`.
- Small, reviewable PRs; squash and merge.

## 15. Decisions

1. The repository is public under `jcserracampos/mutatio`.
2. Publication on Hex is deferred and will be decided after phase 2.
3. In the first rollout an uncovered changed line only warns by default. `gate: [fail_on_uncovered_changed_line: true]` makes it fail.
