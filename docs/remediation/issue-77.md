# Remediation plan: a changed pick output or deploy-job gate clause fails no test (#77)

Raised by: beesec-factory-2 for pkcrisp, from beesec-audit-1's reviews on #76, at orchestrator-development's request. Investigated by: beesec-factory-2. Severity: High for the deploy jobs' gate clause, Medium for `pick`.

## Root cause

This is the R3 comment on #77. #74 pinned the `gate` and `gate_web` jobs and left `pick` to its own issue. The deploy jobs were never in scope. So no test pins:

- `jobs.pick`: its outputs, its steps, the inputs it reads and the variables and secrets it references;
- `jobs.deploy_frontend` and `jobs.deploy_api`: their `if:` and `needs`.

`tests/trust.test.sh` runs `pick`'s `scope` and `tree` steps against a stub for the trust case, but it does not read the outputs' wiring or the deploy jobs.

With `check.py` from #76 (now `main` 248c7ca), each of these copies gives 0 `FAIL`:

| Probe | Change |
|---|---|
| `pick-tests-false` | `pick.outputs.tests` set to `"false"`, so the gate is skipped and the deploy jobs accept the skip |
| `frontend-no-gate` | `deploy_frontend`'s `if:` without `&& (needs.gate.result == 'success' \|\| (needs.gate.result == 'skipped' && needs.pick.outputs.tests != 'true'))` |
| `api-no-gate` | the same clause removed from `deploy_api` |

A red gate could then deploy to the app's dev environment. Prod is promoted only through beesec-release.

## Fix

A new `tests/pick-deploy.test.sh`, in the shape of `tests/gate-steps.test.sh`: a `check.py` written to a temporary directory, run on the real workflow, then on a control copy and on each probe. It pins, every value being `main`'s:

1. **`PICK_OUTPUTS`.** Each of `pick`'s outputs as exact text, for example `tests: ${{ steps.scope.outputs.tests }}`. An added or removed output fails.
2. **`PICK_JOB`.** A sha256 of `pick` minus `steps` and `name`, which covers `runs-on`, `timeout-minutes` and `outputs`. It also asserts that `pick` has no `if:`, `needs:`, `env:` or `defaults:`, which it has none of today.
3. **`PICK_STEP`.** Every step of `pick`, in order, labelled by `id` where it has one and otherwise by name or `uses`, each with a sha256 of the whole step minus `name`. It is hashed exactly as parsed, with no whitespace normalisation, as in #74. This covers the `scope` script that computes `tests`, `api` and `web`, the runner choice, and the fallback secret scan.
4. **`PICK_INPUTS`.** Every `workflow_call` input that `pick` or either deploy job's `if:` reads, as defined minus its description. An input those jobs read that is not listed fails. On `main` that is ten inputs read by `pick`. Three of them, `has_web`, `parallel_web_gate` and `ref`, are also in #76's `INPUTS`, and seven are new: `deploy_api`, `deploy_swa`, `path_gates`, `prefer_runner`, `runner`, `swa_paths` and `trust_pr_gate`. The deploy jobs' `if:` reads `deploy_swa` and `deploy_api`, which `pick` also reads.
5. **`PICK_REFS`.** The set of `vars.*` and `secrets.*` names `pick` references: `vars.RUNNER_STATUS_APP_ID`, `secrets.RUNNER_STATUS_APP_KEY` and `secrets.GITHUB_TOKEN`. A new name fails. A test in this repository cannot read a variable's value, which lives in each caller's settings, so only the reference is pinned.
6. **`DEPLOY`.** For `deploy_frontend` and `deploy_api`: the exact `if:`, after whitespace is normalised, which is harmless in an expression, and the exact `needs: [pick, gate, gate_web]`. Each job's steps, which do the deploying, are out of scope.

The self-test is #74's design:

- the control, an unmutated round-trip copy, must give 0 `FAIL`;
- each probe must fail on the check it names.

There are nine probes:

- the three in the table above;
- `frontend-no-gate-web`, which removes `deploy_frontend`'s `gate_web` clause;
- `api-needs-no-gate`, which drops `gate` from `deploy_api`'s `needs`;
- `scope-step-changed`, which appends `echo tests=false >> "$GITHUB_OUTPUT"` to the `scope` step's `run:`;
- `trust-pr-gate-default`, which flips that input's default;
- `path-gates-default`, which flips that input's default;
- `pick-new-var`, which adds a `vars.SKIP_GATE` reference to a `pick` step.

Alternatives considered:

- **Adding these checks to `tests/gate-steps.test.sh`.** Rejected. That file is about the gate jobs, and its tables are already long. A separate file keeps each test's failure messages about one part of the workflow.
- **Hashing the whole workflow file.** Rejected for the same reason as in #74: any edit trips it, and the failure does not say what moved.
- **Pinning the deploy jobs' steps.** Rejected here. They deploy, and they do not decide whether a red gate deploys. They are a separate surface with their own tests.

## Proving test

At the test commit, `tests/pick-deploy.test.sh` holds the self-test with its nine probes and a `check.py` that only parses the workflow and pins nothing yet. The control passes, the nine probes are not refused, and `pr-tests` is red. At the fix commit, `check.py` gains the six tables. Each probe is then refused on its target, the control still passes, and the real workflow passes.

## Proof on dev

This repository has no dev deployment, and this adds a test only. The proof is `pr-tests`, red at the test commit and green at the fix head. `beesec-app.yml` is not changed, so no caller is affected.

## Risk and rollback

There is no runtime effect. A legitimate change to `pick` or to a deploy job's gating then has to update this test in the same PR, which is intended, and a change to `pick`'s `scope` or `tree` step also has to keep `tests/trust.test.sh` passing, as it does today. Reverting the fix PR removes the new test.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-77.1 | `tests/pick-deploy.test.sh` committed with the control, the nine targeted probes and a `check.py` that pins nothing yet, and it is red | this plan merged | beesec-factory-2 | Opus | 0.75 | 1.5 M | `pr-tests` on the fix branch is red at the test commit: the control passes, and each of the nine probes is "not refused" |
| GH-fix-77.2 | `PICK_OUTPUTS`, `PICK_JOB`, `PICK_STEP`, `PICK_INPUTS`, `PICK_REFS` and `DEPLOY` in `check.py`, so every probe is refused on its target | .1 | beesec-factory-2 | Opus | 1 | 2 M | `pr-tests` is green at the fix PR's head, and the self-test shows each probe refused on its named target |
| GH-fix-77.3 | Security pass on the fix PR, because the test guards whether a red gate can deploy | .2 | beesec-audit-1 | Opus | 0.5 | 1 M | A COMMENT review with verdict approve at the fix PR's head |

GH-fix-77.1 and .2 go in one fix PR, based on `main`, with the test commit first. It says `Refs #77` and names no closing keyword. `beesec-app.yml` is not touched, so no caller is affected. #77 is closed by hand once the fix PR is in `main` and `pr-tests` on `main` is green, because this repository has no prod.
