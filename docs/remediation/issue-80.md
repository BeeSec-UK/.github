# Remediation plan: trust_pr_gate trusts any passing check run with the gate's name (#80)

Raised by: beesec-factory-2 for pkcrisp, from beesec-audit-1's review 6135752656 on #79, at orchestrator-development's request. Investigated by: beesec-factory-2. Severity: Medium.

## Amendment, 1 December 2026: the option is retired

The operator chose to retire `trust_pr_gate` ("82 retire", recorded on #82). This replaces the Fix, Proving test, Proof on dev and Execution plan below, which are kept as the record of what was tried.

The binding in the Fix was built and reviewed in #82, and it cannot hold. A workflow run's `pull_requests` lists only open pull requests, so once a PR lands the list on its runs is empty. Read on BeeSec-UK/nectar on 1 December: runs 46520892681 and 46703664527, of landed PRs #457 and #458, list none, and run 46519351760, of open PR #455, lists `455:main`. While a PR is open, the list gives the PR's current base, not the base whose workflow the run used, so a retargeted PR defeats it. Nothing else in the runs or jobs API ties a `pull_request` run to its base after the PR lands, and a job named for the gate can be made by a plain job in another base's `pipeline.yml`. No binding could be proven, so the option goes.

- **The input is kept and ignored.** Callers pass `trust_pr_gate: true`, and removing a `workflow_call` input fails their runs. It stays a boolean defaulting to false, described as retired. The `scope` step makes no trust lookup, so every push to `main` runs the gate. With the input on, it logs that the option is retired.
- **The gate keeps its tree in its name (#48).** The names are what callers' required checks and history show, and changing them is not needed to retire the trust.
- **No caller change is needed.** The eight `actions: read` packages are dropped. Callers may remove `trust_pr_gate: true`, and the `pull-requests: read` and `checks: read` it needed, in their own time.
- **Still open.** A job in any workflow on a PR can make a passing check run with the gate's name. Where a branch-protection rule or ruleset requires a check by name alone, such a check run satisfies it. This is recorded on #80 and is outside this fix.

### Execution plan, as amended

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-80.1 | `tests/trust-retired.test.sh` committed, and red: with the input on, a push whose landed PR passed a gate named for its tree must run the gate and make no trust lookup. The scope cases of `tests/trust.test.sh` go, its tree cases stay | this amendment | beesec-factory-2 | Opus | 0.5 | 1 M | `pr-tests` red at the test commit on the retired-trust cases only |
| GH-fix-80.2 | The trust block removed from `scope`, the input described as retired, `README.md` and `docs/ci.md` updated, `PICK_STEP`'s `scope` hash updated | .1 | beesec-factory-2 | Opus | 0.5 | 1 M | `pr-tests` green at the PR head |
| GH-fix-80.3 | Security pass | .2 | beesec-audit-1 | Opus | 0.25 | 0.5 M | A COMMENT review with verdict approve at the PR head |
| GH-fix-80.4 | The operator's own approval, because every caller takes `beesec-app.yml@main` | .3 | pkcrisp, the operator | – | 0.25 | – | The operator approves at the current head |
| GH-fix-80.5 | Dev proof | .4 | beesec-factory-2 | Opus | 0.25 | 0.5 M | A caller with `trust_pr_gate: true` lands a PR, and its push run's `pick` logs the retirement and its gate job runs. Not prod |

#82 is closed unmerged in favour of this. #80 is closed by hand after GH-fix-80.5.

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

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-80.1 | `tests/trust-identity.test.sh` committed with the seven cases and its fixtures, and it is red | this plan in `main` | beesec-factory-2 | Opus | 1 | 2 M | `pr-tests` on the fix branch is red at the test commit on the four red cases in the table, and `tests/trust.test.sh` still passes |
| GH-fix-80.2 | `passed()` replaced by the run-and-jobs check in the `scope` step, the input's description and the `:301` comment say `actions: read`, and `PICK_STEP`'s `scope` hash is updated | .1 | beesec-factory-2 | Opus | 2 | 4 M | `pr-tests` is green at the fix PR's head, with all seven cases, `trust.test.sh` and `pick-deploy.test.sh` passing |
| GH-fix-80.3 | Security pass on the trust-gate code | .2 | beesec-audit-1 | Opus | 0.75 | 1.5 M | A COMMENT review with verdict approve at the fix PR's head |
| GH-fix-80.4 | The operator's own approval and the merge, because every caller takes `beesec-app.yml@main` | .3 | – pkcrisp, the operator | – | 0.25 | – | The operator approves at the current head. A bot or relayed approval does not count |
| GH-fix-80.5 | apiary's pipeline adds `actions: read` to its `permissions:`, one PR in apiary | .4 | apiary's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | apiary's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.6 | apiculture's pipeline adds `actions: read` to its `permissions:`, one PR in apiculture | .4 | apiculture's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | apiculture's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.7 | apitoxin's pipeline adds `actions: read` to its `permissions:`, one PR in apitoxin | .4 | apitoxin's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | apitoxin's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.8 | beehive's pipeline adds `actions: read` to its `permissions:`, one PR in beehive | .4 | beehive's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | beehive's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.9 | honeycomb's pipeline adds `actions: read` to its `permissions:`, one PR in honeycomb | .4 | honeycomb's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | honeycomb's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.10 | nectar's pipeline adds `actions: read` to its `permissions:`, one PR in nectar | .4 | nectar's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | nectar's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.11 | propolis's pipeline adds `actions: read` to its `permissions:`, one PR in propolis | .4 | propolis's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | propolis's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.12 | varroa's pipeline adds `actions: read` to its `permissions:`, one PR in varroa | .4 | varroa's own chat, as orchestrator-development names it | Haiku | 0.25 | 0.15 M | varroa's next merged PR logs `tree … already passed the gate on PR head …` in `pick`, and its gate job is skipped |
| GH-fix-80.13 | Dev proof on one opted-in caller with `actions: read`, and on one without | .4 and one of .5 to .12 | beesec-factory-2 | Opus | 0.5 | 1 M | On the caller with `actions: read`, a merged PR's push skips the gate with the trust line. On a caller without it, the push logs that the runs could not be read, and the gate runs. Neither is prod |

GH-fix-80.1 and .2 go in one fix PR in this repository, based on `main`, with the test commit first. It says `Refs #80` and names no closing keyword.

GH-fix-80.5 to .12 are one PR in each app, each `Refs BeeSec-UK/.github#80`, opened only after .4 is in `main`. Until then, the option goes on working as it does today. Each widens that app's CI token by `actions: read` alone. If the operator treats that as a permission change, each waits for the operator's own approval as well as the app's reviewer.

#80 is closed by hand after GH-fix-80.13, because this repository has no prod.
