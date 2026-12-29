# JSON report (schema version 1)

Top level: `schema_version`, `mutatio_version`, `summary`, `mutants`.

## summary

| field | meaning |
|---|---|
| total | number of mutants |
| score | percentage, or null when nothing was killed or survived |
| counts | one entry per bucket: killed, survived, invalid, timeout, crashed, equivalent, no_coverage, covered_outside_suite, indeterminate, accepted |
| seed, workers, recycled_workers | run parameters and worker churn |
| tests, excluded_tests | tests run and skipped during the coverage pass |
| flaky_tests, flaky_rate | tests that failed on the original code or are configured as flaky |
| coverage_backend | native or cover |
| coverage_ms, duration_ms | wall time |

## mutants

`id` (stable id), `verdict`, `mutator_id`, `description`, `file`, `line`,
`module`, `location` (Module.fun/arity#clause), `original`, `mutated`,
`covered_by` (number of tests), `killed_by`, `detail`, `duration_ms`.
