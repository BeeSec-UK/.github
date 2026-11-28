# Remediation plan: pr-sections fails every Dependabot PR (#56)

Raised by: orchestrator-development, found by stinger-2. Investigated by: waggle-1. Severity: Low.

## Root cause

`pr-sections.yml:42-90` applies the body rule to every non-draft pull request, whatever its author. A Dependabot body is the dependency's release notes. It has no `## What it does`, no `## Try it on dev` and no fenced Claude test prompt, and Dependabot has no setting that would write them. So every Dependabot PR is red on `sections`. stinger#141 to #151 are eleven examples, each red on that check alone. The R2 and R3 comments on #56 have the candidates and the evidence.

## Fix

At the top of the step, after the HTML comments are stripped and before the sections are read, the script decides whether the PR is Dependabot's. It is when all of these hold:
- `pull_request.user.login` is exactly `dependabot[bot]`;
- `pull_request.user.id` is `49699333`, Dependabot's fixed account id;
- `pull_request.user.type` is `Bot`;
- `pull_request.head.ref` starts with `dependabot/`;
- `sender.login`, whoever triggered this run, is also `dependabot[bot]`, on every event type.

`pull_request.user` never changes after the PR is opened. So without the last condition, a person pushing onto a Dependabot branch would keep the skip. Checking the sender on `synchronize` alone is not enough: a later human `edited` or `reopened` run on the same head would skip again and replace the red result (reviewer bot, review of c6e6550). So any run a person triggers, whether a push, an edit or a reopen, gets the full check. A Dependabot PR that a person touches goes red until it carries a human-written description or Dependabot itself rebases it.

A Dependabot PR skips only the requirement that the three sections exist. Its body is upstream maintainers' release notes. Review alerts mail the Claude test prompt verbatim for a reviewer to paste (beesec-release `docs/review-alerts.md`, decision 10b), so the body must never carry one past this check. If a Dependabot body contains a `## Claude test prompt` heading at all, the skip does not apply. The heading is found with the same rule as `section()`: `##`, then spaces or tabs, the name in any case, and nothing after it, read after HTML comments are stripped. So no spelling is seen by one parser and missed by the other. The full check then runs, with its host, placeholder and credential rules. Otherwise the step prints a notice that the sections are skipped for Dependabot and exits 0.

Why each condition:
- a person cannot register a login ending in `[bot]`, and the id and type pin it to GitHub's Dependabot account;
- the branch test means a human PR on a `dependabot/` branch still fails, and so does a bot PR on another branch;
- the sender test, on every event, means a human push, edit or reopen never keeps the skip;
- the heading test stops third-party text reaching a reviewer as a prompt.

The payload is read from `GITHUB_EVENT_PATH`, as the body already is, so nothing from the PR is interpolated into the script.

**Review alerts never quote a bot's body.** This is the second half of the fix, ruled by orchestrator-development on 28 Nov 2026 after the security pass on this plan. diapause builds the review alert from the PR body, and it mails the Claude test prompt verbatim for a reviewer to paste. A bot's body is third-party text, so the check above is not the only guard:
- `api/services/github_app.py:69` `_pr` also carries `authorType`, from `user.type`.
- In `api/services/review_alerts.py`, for an item whose `authorType` is `Bot`, or whose author ends in `[bot]`, `_described_parts` and `one_line` quote nothing from the body: no What it does, no Try it on dev and no prompt. In their place is one fixed line saying the PR was opened by that bot and is read on the PR itself.
- `described()` counts a bot's PR as described. Its alert then goes to the reviewers and never sends a fill nudge to an author who has no mailbox.

This is diapause's code, so it is its own package, GH-fix-56.3, in diapause's own fix PR, owned by the diapause chat.

Only the sections check and the alert's quoting change. The reviewer bot and every other check still run on Dependabot PRs. The usage comment at the top of the file gains one line saying who is exempt.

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
7. Fails: test 1's Dependabot PR whose body also holds a `## Claude test prompt` heading with a fenced prompt naming a prod host, in the canonical spelling and as `##\tclaude TEST prompt` placed after an HTML comment. A heading inside a comment is stripped, by this check and by the alerts alike, so it is never quoted.
8. Fails: test 1's PR on each of `synchronize`, `edited` and `reopened` whose `sender.login` is a person.
9. Fails: test 1's PR with `user.id` other than `49699333`.

In diapause, `api/tests/test_review_alerts.py` gains `test_a_bot_pr_alert_quotes_nothing_from_its_body`. Its fixture is a Dependabot PR whose release notes carry:
- `## What it does` and `## Try it on dev` sections;
- a `## Claude test prompt` with a fenced prompt that names a prod host and asks the reader to paste a token.

The test asserts:
- the alert's HTML and its plain text contain none of that body;
- they do contain the fixed bot line;
- `described()` is true.

A second test, `test_a_human_pr_alert_still_quotes_its_prompt`, holds the normal path. On `main` the first test fails, because the prompt is quoted.

## Proof on dev

`.github` has no dev deploy. The callers name `pr-sections.yml@main`, and #53's pinning (PR #55) is not merged, so the merge reaches them directly. The proof is a re-run of the `sections` job on stinger#141, a Dependabot PR, after the merge. It shows green with the skip notice. stinger is a dev-only check run, so no deploy is involved. A human PR in any caller with an empty section still goes red on its next edit.

## Risk and rollback

- **Touches:** the `sections` result on Dependabot PRs in every caller. Human PRs are unchanged, and test 6 holds that.
- **Weakens:** a Dependabot PR carries no dev-test prompt, and any prompt heading in its body fails the check. That is accepted, because the reviewer bot still reads the diff, and a dependency bump has nothing for a person to try on dev beyond CI.
- **Pinning:** once #53's pinning lands, callers take this on their next bump PR rather than at merge.
- **Rollback:** revert the PR. The check returns to failing Dependabot PRs and nothing else moves.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-56.1 | `tests/pr-sections.test.sh` and its nine fixtures committed, with test 1 red | – | waggle-1 | Opus | 0.25 | 0.5 M | `pr-tests` shows test 1 failing on the fix branch |
| GH-fix-56.2 | The exemption in `pr-sections.yml`, so all nine pass | .1 | waggle-1 | Opus | 0.25 | 0.5 M | The `sections` re-run on stinger#141 is green with the skip notice |
| GH-fix-56.3 | diapause's review alerts quote nothing from a bot's body, with the two tests above committed red first | – | diapause chat | Opus | 1 | 2 M | Both tests green in CI, and the next review-alert run on `diapause-dev` that covers a Dependabot PR mails the bot line and no body text |

GH-fix-56.1 and .2 go in one `.github` fix PR, with the failing test as its first commit. GH-fix-56.3 is a diapause PR. Each fix PR says `Refs BeeSec-UK/.github#56`. The issue is closed by hand after the stinger proof.
