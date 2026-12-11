# Remediation plan: pr-tests.yml runs on GitHub-hosted ubuntu-24.04 instead of self-hosted (#94)

Raised by: beesec-factory-1 for Tom Beeney. Investigated by: beesec-factory-1. Severity: Low.

## Root cause

The R2 and R3 comment on #94 has the details.

`pr-tests.yml:25` sets `runs-on: ubuntu-24.04`, and `tests/pr-tests.test.sh:28` enforces it. The comment at lines 6 to 9 explains the choice: the repository is public, so a fork's pull request runs whatever its branch holds, and the author chose GitHub-hosted runners to avoid exposing the self-hosted pool to arbitrary fork code. The job needs only bash, python3, PyYAML and a git checkout with `persist-credentials: false`.

The estate target is zero GitHub-hosted runner minutes. The 80 minutes in December cost nothing on a public repository, but every other CI job in the organisation runs on `beesec-linux` or `beesec-dev`.

## Fix

Change `runs-on` to `beesec-dev`. The `beesec-dev` runners are the PR slots on the GTX, which are persistent and shared with other PR jobs across the organisation. A fork PR running arbitrary code on them could read leftover files in `/tmp`, the tool cache, or probe the local network. Three controls close that:

1. **Fork PR approval.** GitHub's "Fork pull request workflows" setting for BeeSec-UK/.github must require approval for all outside collaborators, so a fork PR does not run automatically. This is a repository setting the operator checks. If the setting is already "Require approval for first-time contributors" or stricter, no change is needed.
2. **The job's own surface.** The workflow has `permissions: contents: read`, `persist-credentials: false` and no secrets. It runs bash tests that parse YAML files and check shell scripts. No test reads from the network, writes outside `/tmp` or needs elevated privileges. A fork PR that replaces the tests with something hostile gets the same surface as any other PR job on that runner, which is the class #269 is closing. Once #269's hardening lands, `ProtectProc=invisible` on the PR slots, `PrivateTmp` on the deploy slot and the writability sweep cover this job too.
3. **The test update.** `pr-tests.test.sh` is updated to require `beesec-dev` and refuse `ubuntu-*`, `beesec-linux` (which is on deploy runners too), and any deploy label (`beesec-deploy-dev`, `beesec-deploy-prod`). The test also checks that the workflow sets no `id-token` permission and uses no `actions/cache` step, since a fork PR could poison the cache.

The risk from a fork PR on `beesec-dev` is limited to whatever any other PR job on that runner can do, and that is what #269's hardening addresses. This plan does not wait for #269 to merge, because the approval gate on fork PRs is the primary control.

## Proving test

`tests/pr-tests.test.sh` updated:
- Require `runs-on` to be `beesec-dev`, not `ubuntu-*`.
- Refuse `beesec-linux`, `beesec-deploy-dev`, `beesec-deploy-prod` and any `ubuntu-*` label.
- Require no `id-token` in permissions.
- Require no `actions/cache` step.
- The existing checks stay: `contents: read`, `persist-credentials: false`, sha-pinned actions, no `pull_request_target`.

These fail on main today because the workflow uses `ubuntu-24.04`.

## Proof on dev

1. `bash tests/pr-tests.test.sh` passes at the fix.
2. A PR on the `.github` repo triggers `pr-tests` on `beesec-dev` and the tests pass on the self-hosted runner.
3. The fork PR approval setting is confirmed as "Require approval for all outside collaborators" or stricter.

## Risk and rollback

- **Risk: a test fails on the self-hosted runner.** The tests are pure bash and Python, with no runner-specific dependency beyond PyYAML. If PyYAML is missing on `beesec-dev`, the job fails loudly at the existing check on line 36. The fix is `pip install pyyaml` in the runner's Python, or adding a setup step.
- **Risk: fork PR runs without approval.** If the repository setting is weaker than expected, a hostile fork PR runs on the shared runner. The approval gate is checked before the workflow change, and `tests/pr-tests.test.sh` already tests `persist-credentials: false` and read-only permissions.
- **Rollback.** Revert the `runs-on` line and the test. The job goes back to GitHub-hosted. No data or state is at risk.

## Execution plan

Written by beesec-factory-1, which raised and investigated the issue, under the standing approval for plans.

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-94.1 | Updated `pr-tests.test.sh` committed alone, failing on main | this plan merged | beesec-factory-1 | Opus | 0.5 | 1 M | CI shows the new test red on the fix branch |
| GH-fix-94.2 | `pr-tests.yml` changed to `beesec-dev`, fork PR approval confirmed by the operator, all tests pass | .1 | beesec-factory-1, with Tom Beeney for the fork setting | Opus | 0.5 | 1 M | `bash tests/pr-tests.test.sh` green, and a PR triggers on `beesec-dev` |
| GH-fix-94.3 | Second-builder review | .2 | a review chat named by orchestrator-development | Opus | 0.5 | 1 M | A non-author builder approves the head |

The total is 1.5 hours and 3 M tokens of model time.
