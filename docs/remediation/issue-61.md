# Remediation plan: a PR can skip the security checks, by path or in its own caller file (#61)

Raised by: waggle-1 for pkcrisp, from honeycomb-8's note on #39. Investigated by: waggle-1. Severity: Medium once `security_enforce` is on, none in shadow mode. This blocks `security_enforce`.

## Root cause

This is the R3 comment on #61. There are two routes.

**Route 1, by path.** `pick` in `beesec-app.yml` sets `tests=false` when neither `api` nor `web` changed. The Ruff lint (#39) and the OSV check (#38) live only in `gate`, so a PR whose Python is outside `api/`, `web/`, `infra/`, `.github/` and `docs/templates/` is never linted or scanned. I reproduced this by running `pick`'s `scope` step on PRs that add only `scripts/x.py` or `tools/y.py`: both gave `api=false tests=false`. The client-data scrub has no such gap, because it already runs in `pick` when `gate` is skipped.

**Route 2, the caller file.** A `pull_request` run takes the caller's workflow from the PR head, so a PR can set `security_checks: false` for itself. The shared workflow only knows the inputs it is given, so nothing inside it can see past this.

## Fix

**Route 1.**

- **`pick` gains an output, `py`.** It is `true` when any changed file ends `.py`, or when the diff could not be read, which fails closed as `everything` does today. Nothing else in `pick` changes, so `api`, `web` and the deploy outputs are untouched, and a script-only PR neither runs pytest nor redeploys.
- **A new job, `security_fallback`.** It needs `pick` and runs when `inputs.security_checks && needs.pick.outputs.tests != 'true'`, which is exactly when `gate` is skipped. It runs the Ruff lint step when `py` is true and the OSV step when a lockfile or `osv-scanner.toml` changed, with `continue-on-error` tied to `security_enforce` as in `gate`. The steps are the same YAML as in `gate`, kept in step by a test that compares their `run:` scripts, because `uses:` cannot share a step between jobs.

Alternatives considered:

- **Counting a `*.py` change as `api`.** Rejected, because it runs pytest and redeploys the Function App for a script change.
- **Moving the checks out of `gate` altogether, into a job that always runs.** Rejected for now, because every PR would then pay a second checkout and tool fetch, against the plan's cost rule. The fallback costs nothing when `gate` runs.
- **Running the lint in `pick`, as the scrub does.** Rejected, because every later job waits on `pick`, which also chooses their runner. A Ruff and OSV download there would slow every run, and not only the ones that skip `gate`.

**Route 2: decision D1, answered (a).** The org is on GitHub Free, so CODEOWNERS and rulesets are not enforced on private repositories. The choices:

- **(a)** The local merge guard (`merge_guard.py`) refuses a merge whose caller workflow at the PR head does not pass `security_checks: true` to `beesec-app.yml`, for every repository on the security-gate list.
- **(b)** The reviewer bot flags any change to a caller's security inputs, and the human reviewer decides.
- **(c)** Accept it, because only staff with write access can push a branch.

The lean was (a), because the merge guard is where enforcement already lives on this estate, and it reads the head it merges. On 29 Nov 2026 the operator said "follow the leans on the canvas decisions", relayed by orchestrator-development, so D1 is (a): the merge guard refuses a PR that turns `security_checks` off in its own caller file. That guard is planned on its own issue under GH-fix-61.4. Until it is built, `security_enforce` stays off.

## Proving test

There is a new `tests/security-skip.test.sh`:

1. `pick`'s `scope` step, with the compare API stubbed, on a PR adding only `scripts/x.py`: `tests=false` and `py=true`. This fails today, because there is no `py` output.
2. The same PR adding only `README.md` gives `py=false`.
3. A diff that cannot be read gives `py=true`.
4. `security_fallback` exists, needs `pick` and has the `if` above. Its Ruff and OSV steps have the same `run:` as `gate`'s, and the same `continue-on-error`.
5. `gate` itself is unchanged.

## Proof on dev

This repository has no dev deployment. After the merge, a caller with `path_gates` and `security_checks` on opens a PR adding only `scripts/x.py` with `eval(input())`. Expect `gate` skipped, `security_fallback` run, and the lint reporting S307 in shadow mode. That will be one of the three IaC callers, chosen at the time.

## Risk and rollback

The new job runs only when `gate` is skipped, so a PR that runs `gate` is unchanged. The risk is a fallback that fails for a reason of its own, such as a missing tool on the runner. In shadow mode it reports and does not fail. Reverting the fix PR removes the job and the output. Callers take `beesec-app.yml` at `@main` or by pin, so they get the revert the same way they got the fix.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-61.1 | `tests/security-skip.test.sh` committed, cases 1, 3 and 4 red | #38 and #39 merged | waggle-1 | Opus | 0.5 | 1 M | `pr-tests` on the fix branch shows those cases red |
| GH-fix-61.2 | `py` output and `security_fallback` job, so all cases pass | .1 | waggle-1 | Opus | 1 | 2 M | `pr-tests` green, then the `scripts/x.py` PR on an IaC caller shows the fallback lint |
| GH-fix-61.3 | Security pass on the fix PR by a chat other than the author | .2 | honeycomb-8 | Opus | 0.5 | 1 M | A COMMENT review with verdict approve at the fix PR's head |
| GH-fix-61.4 | D1 answered (a): a merge-guard issue raised for route 2 | – | waggle-1 | Opus | 0.5 | 1 M | The issue exists with R0 to R3, and D1 is recorded on #61 |

GH-fix-61.1 and .2 go in one fix PR, with the failing test as its first commit. It says `Refs #61` and names no closing keyword. The issue stays open until route 2's merge guard is built.
