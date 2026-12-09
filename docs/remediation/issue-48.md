# Remediation plan: trust_pr_gate compares the PR head tree, but the gate tested the merge ref (#48)

Raised by: pkcrisp. Investigated by: the .github chat for pkcrisp. Severity: Low.

## Root cause

`pick`'s `scope` step, `.github/workflows/beesec-app.yml:588-600` on `main` at 9f1799a, skips the tests on a push to `main` when the pushed tree equals the merged PR's head tree and a `Tests (pytest` check run on that head passed. On `pull_request` the gate's checkouts at `:783` and `:980` pass `ref: ''`, so they fetch `refs/pull/<n>/merge` and test `merge(head, base)`. The check run is recorded against the head sha, and nothing records the tree that was tested. When the base carried a commit that `main` never ends up with, such as a stack sibling's commit or a commit later reverted, the trust fires on a tree that ran no tests. The run log still says the tree already passed the gate. The R2 and R3 comments on #48 have the evidence.

The run object cannot supply the missing tree after the fact. On apitoxin, `actions/runs?head_sha=6871e24` returns both `pull_request` runs with an empty `pull_requests` array once the PR is merged, and the merge commit exists only as `github.sha` inside the run.

## Fix

The gate's check run carries the tree it tested, and the trust matches on that tree.

- `pick` gains an output, `tested_tree`: the tree of the commit the gate will check out. That is `ref_sha` when `inputs.ref` is set, and `github.sha` otherwise, which on `pull_request` is the merge commit. It is read with the `git/commits` API that the trust block already uses, and it is empty when the lookup fails.
- `gate` and `gate_web` put it in their job names: `Tests (pytest + web gate) tree <sha>` and `Tests (web gate) tree <sha>`. Their check runs carry the name, so the tested tree outlives the run with no new permission and no new action.
- On `push`, the trust looks for a successful check run on the head whose name ends with the gate's own name followed by `tree <t1>`. A reusable workflow's check runs carry the caller's job name in front, as `<caller job> / Tests (pytest + web gate) tree <sha>`, so the match is anchored at the end of the name, never an equality. The trust selects a successful run for that tree, in place of today's `first`, which takes whichever gate run is listed first. If none matches, the tests run. The comparison of `t1` with the head's tree stays as a cheap first filter.
- A check run named without a tree, from before this change, never matches. Every caller re-tests on its first push after taking the change, once, and the trust then works as before.

Nothing in the estate reads these job names except the trust block. A search of `/opt/beesec` finds them only in two capability maps, as prose.

Alternatives considered:
- **Record the merge commit in a check-run output or an annotation on the head.** Rejected. It needs `checks: write`, and a fork PR's token has no write permission.
- **Upload the tree as an artifact.** Rejected. It adds a third-party action and needs `actions: read` on the push side, which the callers do not grant today.
- **Pin the gate's checkout to `pull_request.head.sha`.** Rejected. It makes the existing comparison exactly true, but the gate would stop testing the merge result. That changes what the gate is for, and the issue leaves it as the bigger decision.
- **Require the pushed commit's first parent to be an ancestor of the head.** Rejected. It catches the revert shape, but not the stack sibling shape, where the check run on the head came from a run against the old base branch.

## Proving test

`tests/trust.test.sh`, new. It lifts the trust block out of the parsed `beesec-app.yml`, the way `tests/dispatch-ref.test.sh` lifts its step, and runs it against a stubbed `gh_api`:

1. A head whose tree equals `t1`, with a passing check run named for a different tree, must leave the tests on. This fails on `main` today and is committed first. The stubbed check runs use the caller-prefixed form, `<caller job> / Tests (pytest + web gate) tree <sha>`.
2. A passing check run named `tree <t1>` must skip the tests.
3. A failing check run named `tree <t1>`, and a check run with no tree in its name, must leave the tests on.
4. `gate` and `gate_web` name the tree from `needs.pick.outputs.tested_tree`, and `pick` sets it from `ref_sha` when `inputs.ref` is set.

## Proof on dev

There is no -dev host for `.github`. The proof is on a caller that sets `trust_pr_gate`, on the `beesec-dev` runners, after the merge:
1. A PR's gate check run is named `Tests (pytest + web gate) tree <sha>`, and that sha is the tree of the run's `refs/pull/<n>/merge`.
2. A PR merged while up to date with `main` skips the tests on its push to `main`, and the log names the matching check run.
3. A PR merged behind `main` re-tests on its push.

## Risk and rollback

This touches `pick`, the names of `gate` and `gate_web`, and the trust block in `beesec-app.yml`. A branch protection rule that requires the gate by name would stop matching, but the org is on GitHub Free and no caller has one. Callers lose the skip for one push each, which costs one test run. Rollback is reverting the fix commit. Old check runs then match the old head-tree rule again, so nothing is stranded.

The fix waits for #55, which rewrites `beesec-app.yml` heavily for #53. Starting it before #55 merges would mean a conflicting rebase of the same file.

## Execution plan

Written by the issue creator, the .github chat for pkcrisp, after the reviewer bot approved the plan at f2b3df0. This is under the standing approval for plans. The bot's two implementation points are folded into Fix and Proving test above. The fix PR is based on `main`, says `Refs #48`, and commits its failing test first.

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-48.1 | `tests/trust.test.sh` committed failing first, then `pick`'s `tested_tree`, the tree in both gate job names and the anchored trust match, in one PR | #55 merged | github-1 | Opus | 2 | 4 M | The new test is red, then green on the branch. pr-tests on `main` is green after the merge |
| GH-fix-48.2 | The dev proof on the next ordinary merge of a `trust_pr_gate` caller that runs `beesec-app.yml` at `@main` or at a pin taking .1 | .1 | github-1 checks, that app's chat merges | Opus | 0.5 | 1 M | The three points under Proof on dev, each captured on #48 |

That is about 2.5 hours and 5 M tokens. No dedicated caller merge is made for the proof.
