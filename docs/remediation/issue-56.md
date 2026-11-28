# Remediation plan: pr-sections fails every Dependabot PR (#56)

Raised by: orchestrator-development, found by stinger-2. Investigated by: waggle-1. Severity: Low.

## Root cause

`pr-sections.yml:42-90` applies the body rule to every non-draft pull request, whatever its author. A Dependabot body is the dependency's release notes. It has no `## What it does`, no `## Try it on dev` and no fenced Claude test prompt, and Dependabot has no setting that would write them. So every Dependabot PR is red on `sections`. stinger#141 to #151 are eleven examples, each red on that check alone. The R2 and R3 comments on #56 have the candidates and the evidence.

## Fix

At the top of the step, before the body is read, the script reads three fields from the event payload:
- `pull_request.user.login`;
- `pull_request.user.type`;
- `pull_request.head.ref`.

If the login is exactly `dependabot[bot]`, the type is `Bot` and the branch starts with `dependabot/`, it prints a notice that the check is skipped for Dependabot and exits 0. Otherwise nothing changes.

All three conditions must hold:
- a person cannot register a login ending in `[bot]`;
- the type confirms the account is GitHub's bot account;
- the branch test means a human PR on a `dependabot/` branch still fails, and so does a bot PR on another branch.

The payload is read from `GITHUB_EVENT_PATH`, as the body already is, so nothing from the PR is interpolated into the script.

Only the sections check changes. The reviewer bot and every other check still run on Dependabot PRs. The usage comment at the top of the file gains one line saying who is exempt.

Alternatives considered:
- **A job-level `if:` in each caller.** Rejected: that is one copy per repository. `github.actor` is whoever triggered the run, so a human edit or re-run changes it. A skipped required check also shows as passing.
- **Exempt on the login alone.** Rejected, because the issue asks for both login and branch.
- **Exempt any `[bot]` author.** Rejected: other GitHub Apps, such as this organisation's reviewer bot, should not skip the rule by default.

## Proving test

`tests/pr-sections.test.sh`. It is picked up by `pr-tests.yml`, which runs every `tests/*.test.sh`. It parses `.github/workflows/pr-sections.yml` and extracts the step's `run:` script. It then runs that script with `python3` against fixture event payloads in `tests/fixtures/pr-sections/`, and asserts the exit status.

1. Passes: a `dependabot[bot]` PR of type `Bot` on `dependabot/npm_and_yarn/web/x-1.2.3`, with a release-notes body. This fails on `main`.
2. Fails: a human PR with no sections.
3. Fails: a human PR on a `dependabot/` branch with no sections.
4. Fails: a `dependabot[bot]` PR of type `Bot` on `feature/x` with no sections.
5. Fails: a PR whose login is `dependabot[bot]` but whose type is `User`, on a `dependabot/` branch.
6. Passes: a human PR with all three sections filled in, so the exemption leaves the normal path unchanged.

## Proof on dev

`.github` has no dev deploy. The callers name `pr-sections.yml@main`, and #55's pinning is not merged, so the merge reaches them directly. The proof is a re-run of the `sections` job on stinger#141, a Dependabot PR, after the merge. It shows green with the skip notice. stinger is a dev-only check run, so no deploy is involved. A human PR in any caller with an empty section still goes red on its next edit.

## Risk and rollback

- **Touches:** the `sections` result on Dependabot PRs in every caller. Human PRs are unchanged, and test 6 holds that.
- **Weakens:** a Dependabot PR carries no dev-test prompt. That is accepted, because the reviewer bot still reads the diff, and a dependency bump has nothing for a person to try on dev beyond CI.
- **Pinning:** once #53's pinning lands, callers take this on their next bump PR rather than at merge.
- **Rollback:** revert the PR. The check returns to failing Dependabot PRs and nothing else moves.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-56.1 | `tests/pr-sections.test.sh` and its six fixtures committed, with test 1 red | – | waggle-1 | Opus | 0.25 | 0.5 M | `pr-tests` shows test 1 failing on the fix branch |
| GH-fix-56.2 | The exemption in `pr-sections.yml`, so all six pass | .1 | waggle-1 | Opus | 0.25 | 0.5 M | The `sections` re-run on stinger#141 is green with the skip notice |

Both packages go in one fix PR, with the failing test as its first commit. The fix PR says `Refs #56`. The issue is closed by hand after the stinger proof.
