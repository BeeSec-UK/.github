# Remediation plan: a failing pytest step skips typecheck, vitest and extra_gate_script in the gate job (#68)

Raised by: beesec-factory-2 for pkcrisp, at orchestrator-development's request, from BeeSec-UK/hivemind#282. Investigated by: beesec-factory-2. Severity: Medium.

## Root cause

This is the R3 comment on #68. In `beesec-app.yml`, the `gate` job's test steps run in this order: pytest, Typecheck, vitest, then `extra_gate_script`. None of their `if:` conditions carries a status function, so GitHub adds `success()`, and the first failing suite skips every later one. The setup steps Set up Node and Install web dependencies sit between pytest and Typecheck, so they are skipped too.

hivemind job 142646439866 shows this. pytest has the conclusion `failure`, and the five steps after it are `skipped`. The opt-in `gate_web` job has the same shape, because a failing Typecheck skips vitest. That matters most on a tests-first TypeScript commit, where `tsc -b` usually fails on an import the fix has not yet written.

## Fix

In `.github/workflows/beesec-app.yml`, job `gate`:

1. **Setup first.** Move Set up Node and Install web dependencies up, after Install API dependencies, so every setup step comes before any test step. Their conditions are unchanged.
2. **A `ready` step.** Add a no-op step after the last setup step: `id: ready` and `run: "true"`, with no `if:`. It runs only if the checkout, the secret scan and every setup step succeeded, or were skipped by their own condition.
3. **The test steps.** Each of Backend tests (pytest), Typecheck, Frontend tests (vitest) and Repo-specific gates becomes `if: ${{ !cancelled() && steps.ready.outcome == 'success' && (<its current condition>) }}`.

In job `gate_web`, the same `ready` step goes after Install web dependencies, and Typecheck and vitest take the same guard.

What this keeps:

- No step gains `continue-on-error`, so any failing test step still fails the job, and the check stays red.
- A failed checkout, secret scan or install still stops the tests, as today, because `ready` is then skipped. A test run on a half-installed tree would only add noise.
- `!cancelled()` keeps a cancelled run, such as a newer push in the concurrency group, from running the suites anyway.
- The conditions that choose a suite, such as `pick.outputs.api`, `web`, `run_vitest` and `parallel_web_gate`, are unchanged. So no caller runs a suite it did not run before.

Alternatives considered:

- **`continue-on-error: true` on each test step, then a final step that fails if any outcome was `failure`.** Rejected. The step shows green in the UI, `steps.x.conclusion` hides the failure, and a final step that is forgotten or skipped turns a red commit green.
- **`always()` in place of `!cancelled()`.** Rejected, because a cancelled run would still spend minutes on the suites.
- **Each suite as its own job.** Rejected, under the org's cost rule. That is a second checkout and toolchain for each suite. `parallel_web_gate` already offers the split to callers who want it.
- **Only `!cancelled()`, without `ready`.** Rejected. A failed `pip install` would then run pytest anyway and bury the cause under import errors. A failed secret scan would run untrusted tests after it.

## Proving test

There is a new `tests/gate-steps.test.sh`, in the shape of `tests/pr-tests.test.sh`. It is Python with PyYAML over the workflow file, and `pr-tests` runs it on every PR. For each of `gate` and `gate_web`:

1. A step with `id: ready` exists and has no `if:`. This fails on main, because there is no `ready`.
2. Every setup step, that is any `uses:` setup action or an install step, comes before `ready`. This fails on main for `gate`, because Set up Node comes after pytest.
3. Each test step, that is pytest, Typecheck, vitest and Repo-specific gates, comes after `ready`, and its `if:` contains `!cancelled()` and `steps.ready.outcome == 'success'`. This fails on main.
4. No test step has `continue-on-error`. This passes on main, and the test keeps it that way.

## Proof on dev

This repository has no dev deployment. After the merge, a scratch branch in hivemind adds one failing pytest test and one failing vitest case. Its caller still takes `beesec-app.yml@main`. In the gate job, pytest, Typecheck, vitest and Repo-specific gates should each show `failure` or `success`, none should be `skipped`, and the job should be `failure`. Then a green commit on the same branch should give a green job, which shows that nothing turns red that was green. The scratch branch is deleted afterwards and never merged.

## Risk and rollback

Every caller of `beesec-app.yml@main` gets this at once. A green commit runs the same steps as today, in a new order. Setup now comes before pytest, so a broken web install fails before pytest runs, where today it failed after. The job is red either way. On a red commit the job takes longer, because the later suites now run. That is the point of the change.

Reverting the fix PR restores today's behaviour. Callers that pin a commit are unaffected until they move the pin.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-68.1 | `tests/gate-steps.test.sh` committed, with cases 1 to 3 red | this plan merged | beesec-factory-2 | Opus | 0.5 | 1 M | `pr-tests` on the fix branch shows cases 1 to 3 red at the test commit |
| GH-fix-68.2 | `ready` step, setup moved ahead, and the test steps guarded in `gate` and `gate_web`, so every case passes | .1 | beesec-factory-2 | Opus | 1 | 2 M | `pr-tests` green at the fix PR's head |
| GH-fix-68.3 | Security pass on the fix PR by a chat other than the author, because it is a CI change every caller takes | .2 | review chat named by orchestrator-development | Opus | 0.5 | 1 M | A COMMENT review with verdict approve at the fix PR's head |
| GH-fix-68.4 | The operator's own approval and the merge | .3 | – pkcrisp, the operator | – | 0.25 | – | The operator approves at the current head. Every app's CI takes `beesec-app.yml@main`, so a bot or relayed approval does not count |
| GH-fix-68.5 | Dev proof on a hivemind scratch branch, then the branch deleted | .4 | beesec-factory-2 | Opus | 0.5 | 1 M | A red commit shows pytest, Typecheck, vitest and Repo-specific gates all run, none `skipped`, and the job `failure`. A green commit shows the job green |

GH-fix-68.1 and .2 go in one fix PR, with the failing test as its first commit. It says `Refs #68` and names no closing keyword. #68 is closed by hand after the .5 proof, because this repository has no prod.
