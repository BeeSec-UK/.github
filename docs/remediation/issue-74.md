# Remediation plan: gate-steps.test.sh self-test has no control, and job ifs, pre-ready steps and step keys are unpinned (#74)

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

Each turns the gate off, or makes a suite green whatever it finds. The reviewer bot's review of this plan at 43c4a6c found four more that also give 0 `FAIL`, each checked the same way:

| Probe | Change |
|---|---|
| `pytest-shell` | pytest given `shell: true {0}` |
| `pytest-env` | pytest given `env: PYTEST_ADDOPTS: --collect-only` |
| `vitest-wd` | vitest's `working-directory` set to `web/empty` |
| `scan-env` | the secret scan given an `env:` entry |

So pinning `run:` and `if:` alone is not enough. Any key of a step can change what it does. An unmutated round-trip copy gives 0 `FAIL` today, but nothing asserts that.

## Fix

In `tests/gate-steps.test.sh`, in `check.py`:

1. **`JOB_IF`.** It pins the exact job `if:` of `gate` and `gate_web`, after whitespace is normalised, to their values on `main`:
   - `gate`: `needs.pick.outputs.tests == 'true'`;
   - `gate_web`: `inputs.has_web && inputs.parallel_web_gate && needs.pick.outputs.tests == 'true' && needs.pick.outputs.web == 'true'`.
2. **`BEFORE`.** It lists every step before `ready` in each job, in order, by label, with its exact `if:`, or none. A step before `ready` that is unknown, missing or out of order fails. So removing the secret scan or turning it off fails, and so does moving a setup step.
3. **`STEP`.** It pins the sha256 of every step in both jobs, before and after `ready`. The hash is taken over the whole step minus `name`, with every key included: `run`, `shell`, `env`, `working-directory`, `with`, `uses`, `if`, `id`, `timeout-minutes` and any other. The step is serialised as JSON with sorted keys, after whitespace inside strings is normalised. A key added, removed or changed on any step fails as "`<job>: <step>` changed: update its hash in this test if the change is meant". A hash keeps the long secret-scan script out of the test, while any edit to it still fails until the hash is updated in the same PR, where a reviewer sees it.
4. **Readable checks kept.** The exact `if:` checks from #71 stay, and each test step's `run:` is also checked as text, for example `python -m pytest ${{ inputs.pytest_args }}`. So the commonest weakenings fail with a message that says what moved, not only a hash mismatch.

In the self-test:

5. **A control.** An unmutated copy written by the same `yaml.safe_dump` must give 0 `FAIL`. If it does not, the self-test fails before any probe is counted.
6. **Targeted refusals.** Each probe names the check it targets, such as `gate: the job if:`, `gate: Backend tests (pytest) has the exact run:` or `gate: Backend tests (pytest) changed`. It passes only if that check prints `FAIL`. The three probes from #71 get targets too.
7. **The eight probes above** are added beside #71's three.

Alternatives considered:

- **Pinning the whole workflow file by hash.** Rejected. Every unrelated edit to `beesec-app.yml` would trip it, and the failure would not say what moved.
- **Pinning the secret scan's script as text.** Rejected. It is over 110 lines, so copying it into the test doubles the places it lives. The hash gives the same protection.
- **Pinning each key of each step in its own table.** Rejected. It would mean seven tables, and a key nobody listed, such as `shell:`, would still slip through. Hashing the whole step leaves no key out.
- **Leaving the job `if:` to the reviewer bot.** Rejected. The point of the test is that a weakening fails in CI without relying on a reviewer.

## Proving test

At the test commit, the self-test gains the control, the targets and the eight probes, and `check.py` is unchanged. The eight probes are not refused, so `pr-tests` is red, and the control passes. At the fix commit, `check.py` gains `JOB_IF`, `BEFORE`, `STEP` and the `run:` text checks. Every probe is then refused on its target, the control still passes, and the real workflow passes.

## Out of scope

This pins the `gate` and `gate_web` jobs. It does not pin the `pick` job, which has its own secret scan at `beesec-app.yml:706` for when `gate` is skipped, and computes `needs.pick.outputs.tests`, on which `gate` runs at all. Those are a separate surface with their own logic and tests, `tests/trust.test.sh` among them. If they need the same pinning, that is its own issue.

## Proof on dev

This repository has no dev deployment, and this changes a test only. The proof is `pr-tests`, red at the test commit and green at the fix head. `beesec-app.yml` is not changed, so no caller is affected.

## Risk and rollback

There is no runtime effect. A later, legitimate change to a pinned part of the gate fails this test until the test's tables are updated in the same PR. That is intended, because the reviewer sees the gate's change twice. Reverting the fix PR restores #73's test.

## Execution plan

Pending: written by the issue creator after peer review approves this plan.
