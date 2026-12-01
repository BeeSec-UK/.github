# Remediation plan: gate-steps.test.sh self-test has no control, and job ifs, pre-ready steps and run: bodies are unpinned (#74)

Raised by: beesec-factory-2 for pkcrisp, from beesec-audit-1's review 6133314078 on #73, at orchestrator-development's request. Investigated by: beesec-factory-2. Severity: Low.

## Root cause

This is the R3 comment on #74. `tests/gate-steps.test.sh` on `main` (4e27f69) has two gaps.

- **It pins only the steps after `ready`.** `KEEP` fixes the exact `if:` of each step after `ready`, and case 4 bans `continue-on-error` on every step. Nothing reads the jobs' own `if:`, the `if:` of a step before `ready`, or any `run:`.
- **The self-test has no control.** A probe counts as refused if `check.py` prints any `FAIL` line, and no unmutated copy is checked. So a round trip, or an unrelated check, that broke every copy would make every probe look refused.

`check.py` from 4e27f69, run on copies of 4e27f69's workflow, gives 0 `FAIL` for each of these:

| Probe | Change |
|---|---|
| `gate-job-off` | `jobs.gate.if` set to `false`, at `beesec-app.yml:826` |
| `web-job-off` | `jobs.gate_web.if` set to `false`, at `:1128` |
| `scan-off` | Secret scan (gitleaks) `if:` set to `false` |
| `pytest-true` | pytest's `run:` ending ` \|\| true` |

Each turns the gate off, or makes a suite green whatever it finds. An unmutated round-trip copy gives 0 `FAIL` today, but nothing asserts that.

## Fix

In `tests/gate-steps.test.sh`, in `check.py`:

1. **`JOB_IF`.** It pins the exact job `if:` of `gate` and `gate_web`, after whitespace is normalised, to their values on `main`:
   - `gate`: `needs.pick.outputs.tests == 'true'`;
   - `gate_web`: `inputs.has_web && inputs.parallel_web_gate && needs.pick.outputs.tests == 'true' && needs.pick.outputs.web == 'true'`.
2. **`BEFORE`.** It lists every step before `ready` in each job, in order, by label, with its exact `if:`, or none. A step before `ready` that is unknown, missing or out of order fails. So removing the secret scan or turning it off fails, and so does moving a setup step.
3. **`RUN`.** It pins the `run:` of each step after `ready` exactly, for example `python -m pytest ${{ inputs.pytest_args }}`. It also pins the sha256 of each step before `ready`, taken over its normalised `run:`, `uses:` and `with:`, so a changed action input such as `persist-credentials` fails too. A hash keeps the long secret-scan script out of the test, while any edit to it still fails until the hash is updated in the same PR, where a reviewer sees it.

In the self-test:

4. **A control.** An unmutated copy written by the same `yaml.safe_dump` must give 0 `FAIL`. If it does not, the self-test fails before any probe is counted.
5. **Targeted refusals.** Each probe names the check it targets, such as `gate: the job if:` or `gate: Backend tests (pytest) has the exact run:`. It passes only if that check prints `FAIL`. The three probes from #71 get targets too.
6. **The four probes above** are added beside #71's three.

Alternatives considered:

- **Pinning the whole workflow file by hash.** Rejected. Every unrelated edit to `beesec-app.yml` would trip it, and the failure would not say what moved.
- **Pinning the secret scan's script as text.** Rejected. It is over 110 lines, so copying it into the test doubles the places it lives. The hash gives the same protection.
- **Leaving the job `if:` to the reviewer bot.** Rejected. The point of the test is that a weakening fails in CI without relying on a reviewer.

## Proving test

At the test commit, the self-test gains the control, the targets and the four probes, and `check.py` is unchanged. The four probes are not refused, so `pr-tests` is red, and the control passes. At the fix commit, `check.py` gains `JOB_IF`, `BEFORE` and `RUN`. Every probe is then refused on its target, the control still passes, and the real workflow passes.

## Proof on dev

This repository has no dev deployment, and this changes a test only. The proof is `pr-tests`, red at the test commit and green at the fix head. `beesec-app.yml` is not changed, so no caller is affected.

## Risk and rollback

There is no runtime effect. A later, legitimate change to a pinned part of the gate fails this test until the test's tables are updated in the same PR. That is intended, because the reviewer sees the gate's change twice. Reverting the fix PR restores #73's test.

## Execution plan

Pending: written by the issue creator after peer review approves this plan.
