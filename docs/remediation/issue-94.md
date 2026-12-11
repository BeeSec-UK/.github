# Remediation plan: pr-tests.yml runs on GitHub-hosted ubuntu-24.04 instead of self-hosted (#94)

Raised by: beesec-factory-1 for Tom Beeney. Investigated by: beesec-factory-1. Severity: Low.

## Root cause

The R2 and R3 comment on #94 has the details.

`pr-tests.yml:25` sets `runs-on: ubuntu-24.04`, and `tests/pr-tests.test.sh:28` enforces it. The comment at lines 6 to 9 explains the choice: the repository is public, so a fork's pull request runs whatever its branch holds, and the author chose GitHub-hosted runners to avoid exposing the self-hosted pool to arbitrary fork code. The job needs only bash, python3, PyYAML and a git checkout with `persist-credentials: false`.

The estate target is zero GitHub-hosted runner minutes. The 80 minutes in December cost nothing on a public repository, but every other CI job in the organisation runs on `beesec-linux` or `beesec-dev`.

## Fix

Change `runs-on` to `beesec-dev`, after #269's runner hardening is in place. The `beesec-dev` runners are the PR slots on the GTX, which are persistent and shared with other PR jobs across the organisation. Unlike those other jobs, which run trusted organisation code, a fork PR on a public repository runs untrusted code from an outside contributor. On a persistent shared runner, that code could plant files in the tool cache or `/tmp`, start background processes that survive the job, tamper with the runner's configuration, or probe the local network. Any of those could then affect later jobs from the organisation's private repositories, some of which hold secrets or id-token permissions. GitHub's own guidance is not to run public-repository fork PRs on persistent self-hosted runners without hardening.

Two controls address this:

1. **Fork PR approval.** GitHub's "Fork pull request workflows" setting for BeeSec-UK/.github must be set to "Require approval for all outside collaborators", so no fork PR runs without a maintainer's approval. The "first-time contributors" setting is not sufficient: once someone has had one contribution merged, their later fork PRs would run without approval. This is a human control and the primary barrier.
2. **Runner hardening from #269.** The `beesec-dev` slots run under #269's systemd sandboxing: `ProtectProc=invisible`, `PrivateTmp`, `PrivateDevices`, `PrivateIPC` and the writability sweep. This limits what a mistakenly approved fork PR can reach. The workflow change in this plan lands only after #269's hardening is merged and deployed, so there is no window where untrusted fork code runs on unhardened runners.

The workflow has `permissions: contents: read`, `persist-credentials: false` and no secrets. It runs bash tests that parse YAML files and check shell scripts. No test reads from the network or needs elevated privileges.

A third measure, the test update, stops honest mistakes but not hostile forks, since on a `pull_request` event the tests that run come from the fork's own branch and a hostile fork can rewrite them:

3. **Drift guard.** `pr-tests.test.sh` is updated to require `beesec-dev` and refuse `ubuntu-*`, `beesec-linux` (which is on deploy runners too), and any deploy label (`beesec-deploy-dev`, `beesec-deploy-prod`). The test also checks that the workflow sets no `id-token` permission and uses no `actions/cache` step, since a fork PR could poison the cache. This catches accidental regressions, not hostile rewrites.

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
3. The fork PR approval setting is confirmed as "Require approval for all outside collaborators".

## Risk and rollback

- **Risk: a test fails on the self-hosted runner.** The tests are pure bash and Python, with no runner-specific dependency beyond PyYAML. If PyYAML is missing on `beesec-dev`, the job fails loudly at the existing check on line 36. The fix is `pip install pyyaml` in the runner's Python, or adding a setup step.
- **Risk: fork PR runs without approval.** If the repository setting is weaker than "all outside collaborators", or if a maintainer approves a hostile fork PR by mistake, untrusted code runs on the shared persistent runner. The approval setting is checked before the workflow change, and #269's hardening limits what such code can reach. The workflow change does not land until both gates are in place.
- **Rollback.** Revert the `runs-on` line and the test. The job goes back to GitHub-hosted. No data or state is at risk.

## Execution plan

Written by beesec-factory-1, which raised and investigated the issue, under the standing approval for plans.

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-94.1 | Updated `pr-tests.test.sh` committed alone, failing on main | this plan merged, #269 merged and deployed | beesec-factory-1 | Opus | 0.5 | 1 M | CI shows the new test red on the fix branch |
| GH-fix-94.2 | `pr-tests.yml` changed to `beesec-dev`, fork PR approval confirmed as "all outside collaborators" by the operator, all tests pass | .1 | beesec-factory-1, with Tom Beeney for the fork setting | Opus | 0.5 | 1 M | `bash tests/pr-tests.test.sh` green, and a PR triggers on `beesec-dev` |
| GH-fix-94.3 | Second-builder review | .2 | a review chat named by orchestrator-development | Opus | 0.5 | 1 M | A non-author builder approves the head |

The total is 1.5 hours and 3 M tokens of model time.
