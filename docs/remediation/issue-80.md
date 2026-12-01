# Remediation plan: trust_pr_gate trusts any passing check run with the gate's name (#80)

Raised by: beesec-factory-2 for pkcrisp, from beesec-audit-1's review 6135752656 on #79, at orchestrator-development's request. Investigated by: beesec-factory-2. Severity: Medium.

## Root cause

This is the R3 comment on #80. With `trust_pr_gate: true`, `pick`'s `scope` step skips the gate on a push to `main` when the merged PR's head shares the pushed tree and has a passing check run named for that tree. `passed()` at `beesec-app.yml:628` matches only `.name` and `.conclusion`.

A pull request runs every workflow in its head, including one it adds. Any job in any of them, or any step with `checks: write` calling the Checks API, can produce a successful check run with the gate's name. If one does, the merge's push skips the gate, and `deploy_frontend` and `deploy_api` treat the skip as a pass. Eight callers turn the option on: apiary, apiculture, apitoxin, beehive, honeycomb, nectar, propolis and varroa.

**The reproduction was not run.** beesec-audit-1 asked whether a check run created through the API with the default token joins the same check suite as its workflow run. Answering that needs a scratch repository. BeeSec-UK has none, and creating one is an org change. orchestrator-development chose to plan for the worst case instead: **assume it does join the suite.** A lookup from the check run to its suite, and then to the suite's run, would then accept a forged check run, because the suite's real run passes every check on the run. So the fix does not start from check runs at all.

## Fix

In the `scope` step, replace `passed()`. On a push to `main` with `trust_pr_gate` on, a PR head's gate is trusted only through a workflow run, and only when all of these hold:

1. **The run is on the PR head, from a pull request.** It is listed by `actions/runs?head_sha=<PR head>&event=pull_request`, with `head_sha` equal to the PR head and `event` `pull_request`.
2. **It is the caller's own pipeline.** Its `path` equals this push run's own workflow file, the path part of `GITHUB_WORKFLOW_REF`. A second workflow that calls the gate with weaker inputs is not trusted.
3. **It ran this gate.** Its `referenced_workflows` has an entry whose `path` starts with `BeeSec-UK/.github/.github/workflows/beesec-app.yml@`, and whose `sha` equals the `beesec-app.yml` sha this push run is using. The push run reads that from its own `actions/runs/$GITHUB_RUN_ID` `referenced_workflows`. If `main`'s gate has moved since the PR ran, the shas differ and the tests run.
4. **It is an Actions run.** Its app slug is `github-actions`, read from the run's check suite.
5. **The gate job passed.** In the run's `actions/runs/<id>/jobs`, a job whose name is the gate's name for the tree passes. That name is `Tests (pytest + web gate) tree <t1>`, alone or after `<caller job> / `. When `has_web` and `parallel_web_gate` are on, `Tests (web gate) tree <t1>` must pass as well. Jobs come from the run's own definition, so a check run created through the Checks API is not among them, whichever suite it joins.

Anything else runs the tests: a missing field, an API error, more than one candidate run that disagrees, or no match. Today an API failure also runs the tests.

**Permissions.** The jobs and runs endpoints need `actions: read`. A caller without it gets an API error, so the tests run, and the trust stops saving time but never skips wrongly. The input's description at `beesec-app.yml:243-244` and the comment at `:301` are updated to say `actions: read` as well as `pull-requests: read` and `checks: read`. Each of the eight callers then adds `actions: read` in its own repository: one PR per app, through each app's own route, after this lands.

Alternatives considered:

- **Check run, then its suite, then the run (audit-1's three checks alone).** Rejected under the worst-case assumption above, because a forged check run in the real run's suite would pass all three.
- **The check run's app alone.** Rejected. The real gate and any other Actions job both report as `github-actions`.
- **Turning `trust_pr_gate` off for every caller.** Rejected as the fix, though it is the rollback. The option saves a full test run on every merge for eight apps.

## Proving test

There is a new `tests/trust-identity.test.sh`. It lifts the `scope` step, as `tests/trust.test.sh` does, and runs it against a stubbed `curl` that serves fixture JSON. Each case states the expected `tests=` output.

| Case | Today | After |
|---|---|---|
| A genuine run: own path, `beesec-app.yml` at this sha, gate job passed | `tests=false` | `tests=false` |
| A passing check run with the gate's name, from a second workflow's job | `tests=false` | `tests=true` |
| A passing check run with the gate's name, and no matching job in any run | `tests=false` | `tests=true` |
| Own path, but `beesec-app.yml` at a different sha | `tests=false` | `tests=true` |
| A run whose `head_sha` is not the PR head | `tests=false` | `tests=true` |
| The jobs endpoint returns 403, which is what a missing `actions: read` gives | — | `tests=true` |
| The runs endpoint errors | `tests=true` | `tests=true` |

The second to fifth rows are the red cases. `tests/trust.test.sh` keeps passing. Its fixtures gain the runs and jobs responses for its own genuine cases.

`tests/pick-deploy.test.sh` pins `pick`'s steps by hash (#79), so the fix updates the `scope` step's hash in `PICK_STEP` in the same PR, and the reviewer sees that change.

## Proof on dev

This repository has no dev deployment. After the merge, on one opted-in caller that has added `actions: read`, the next merged PR's push to `main` logs `tree … already passed the gate on PR head …`, and the gate is skipped. On a caller that has not yet added it, the log says the runs could not be read, and the gate runs. The caller is chosen at the time and is never prod.

## Risk and rollback

Every caller with `trust_pr_gate` on runs the tests on every merge until it adds `actions: read`. That costs time, never safety. Reverting the fix PR restores name matching. A caller can also set `trust_pr_gate: false` at any time.

## Out of scope

A PR can change its own caller pipeline, including the inputs it passes to the gate. The gate on the PR then runs with those inputs, and a reviewer sees the change in the diff. That holds whether or not `trust_pr_gate` is on, and it is not this issue.

## Execution plan

Pending: written by the issue creator after peer review approves this plan.
