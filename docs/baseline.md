# Accepted survivors (schema version 1)

Survivors a project has decided to accept live in `.mutatio/baseline.exs`,
`.mutatio/baseline.json`, or the path given by the `baseline` setting. Commit
this file, and consider protecting it with CODEOWNERS.

```elixir
%{
  schema_version: 1,
  entries: [
    %{
      id: "k3v9x2m7q1wd",
      location: "lib/my_app/pricing.ex:42 MyApp.Pricing.total/1#0",
      mutation: "replace >= with >",
      reason: :unreachable_defensive,
      justification: "Checkout rejects zero quantities in MyApp.Checkout.validate/1"
    },
    %{
      id: "p0d8s6a4f2gh",
      location: "lib/my_app/client.ex:17",
      mutation: "negate condition",
      reason: :covered_outside_suite,
      justification: "Only the sandbox suite reaches this branch",
      expires_on: "2030-06-30",
      ticket: "ISSUE-123"
    }
  ]
}
```

The JSON form has the same fields.

| field | required | meaning |
|---|---|---|
| `id` | yes | stable mutant id shown in reports |
| `location` | yes | human readable location |
| `mutation` | yes | human readable mutation |
| `reason` | yes | one of the reasons below |
| `justification` | yes | one line pointing to the test, rule or validation |
| `expires_on` | for `covered_outside_suite` | last valid day, `YYYY-MM-DD` |
| `ticket` | for `covered_outside_suite` | reference to follow up |

Reasons: `equivalent` (no observable change), `unreachable_defensive` (a guard
for a state an earlier boundary prevents), `covered_outside_suite` (only tests
outside the suite kill it). Any other reason, a missing field or a duplicate id
makes the run fail with exit code 2.

## Effect

- A valid entry moves `survived` and `no_coverage` results to `accepted`, or to
  `covered_outside_suite` for that reason. Killed mutants stay killed.
- An expired `covered_outside_suite` entry anywhere in the file fails the gate.
- Other expired entries stop applying and produce a warning.
- An entry whose id matches no mutant in the configured paths produces a stale
  warning.
