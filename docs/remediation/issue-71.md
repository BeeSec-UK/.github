# Remediation plan: gate-steps.test.sh misses an || in a suite condition and any step not named (#71)

Raised by: beesec-factory-2 for pkcrisp, from beesec-audit-2's review 6132101182 on #70, at orchestrator-development's request. Investigated by: beesec-factory-2. Severity: Low.

## Root cause

This is the R3 comment on #71. `tests/gate-steps.test.sh` comes from #70, which is not yet merged. It checks the guard on `gate`'s and `gate_web`'s test steps in two loose ways:

- **By substring.** Case 5 asks only that the old suite condition appears somewhere in the new `if:`. Case 3's `!cancelled()` and `ready` checks are substring checks too.
- **By a fixed list of names.** Cases 3 and 4 look only at the steps named in `TESTS`.

Three copies of #70's head 9d9848c each still print "all passed":

- one with ` || inputs.run_vitest` appended to vitest's `if:`;
- one with `!cancelled() ||` in place of `!cancelled() &&` on Repo-specific gates;
- one with a new unguarded `Lint` step after `ready`.

Each of these would let a suite run after a failed install, or skip after a red suite, and the test would not notice. The workflow at 9d9848c is correct. Only the test is weak.

## Fix

In `tests/gate-steps.test.sh`:

1. **The exact `if:`.** For each job, a table maps every step allowed after `ready` to its condition on `main` before #68, as `KEEP` holds today. The expected `if:` is `${{ !cancelled() && steps.ready.outcome == 'success' && (<condition>) }}`, or `${{ !cancelled() && steps.ready.outcome == 'success' }}` where the step had none, which is `gate_web`'s Typecheck. The test compares this with the step's `if:` exactly, after whitespace is normalised.
2. **Every step after `ready`.** The test walks every step after `ready` in each job, not just a list of names. A step it has no entry for fails with "unknown step after ready, add its expected if: to this test". So a new step has to be added to the table, guard and all, to pass.
3. **Cases 1, 2 and 4 are kept.** `ready` exists with no `if:`, setup comes before it, and nothing has `continue-on-error`.
4. **Self-test.** The test writes three mutated copies of the workflow to its temporary directory, the three probes above, and runs the same checks on each. It fails unless each copy is refused. So weakening the checker itself turns the test red.

Alternatives considered:

- **Parsing GitHub's expression grammar and checking the top-level `&&`.** Rejected. Exact comparison is simpler, and it is stricter, because no other form passes.
- **Leaving the name list and adding a check for `||`.** Rejected, because it misses the unknown step, and other operators would pass.

## Proving test

The self-test in step 4 is the proving test. Before the fix, run against the three mutated copies, the current checker passes each, so the self-test is red. After the fix, each copy is refused, the real workflow passes, and the test prints "all passed".

## Proof on dev

This repository has no dev deployment, and this changes a test only. The proof is `pr-tests`: red at the test commit, where the self-test is added and the old checks are kept, and green at the fix head. Nothing in `beesec-app.yml` changes, so no caller is affected.

## Risk and rollback

There is no runtime effect. The only risk is a test that refuses a later, legitimate change to the gate. That is intended: the change then updates the table in the same PR, which a reviewer sees. Reverting the fix PR restores #70's test.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-71.1 | The self-test is committed, with the three mutated copies run through today's checks, and it is red | #70 merged, this plan merged | beesec-factory-2 | Opus | 0.5 | 1 M | `pr-tests` on the fix branch is red at the test commit, and the self-test names each probe that was not refused |
| GH-fix-71.2 | Exact `if:` comparison and the unknown-step rule, so each probe is refused and the real workflow passes | .1 | beesec-factory-2 | Opus | 0.5 | 1 M | `pr-tests` is green at the fix PR's head |
| GH-fix-71.3 | Review on the fix PR by a chat other than the author. It is a guard on CI, so it is a security pass | .2 | beesec-audit-2, or a review chat named by orchestrator-development | Opus | 0.25 | 0.5 M | A COMMENT review with verdict approve at the fix PR's head |

GH-fix-71.1 and .2 go in one fix PR, based on `main` after #70 merges, with the self-test as its first commit. It says `Refs #71` and names no closing keyword. `beesec-app.yml` is not touched, so no caller is affected. #71 is closed by hand once the fix PR merges and `pr-tests` on `main` is green, because this repository has no prod.
