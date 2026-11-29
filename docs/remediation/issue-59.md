# Remediation plan: the Dependabot skip misses an indented, other-level or HTML prompt heading (#59)

Raised by: waggle-1 for pkcrisp, from honeycomb-11's security pass on #58 (review 6101911442, L1 and I1). Investigated by: waggle-1. Severity: Low.

## Root cause

This is the R3 comment on #59. In #58, the Dependabot skip in `.github/workflows/pr-sections.yml` is dropped only when `re.search(r"^##[ \t]+Claude test prompt[ \t]*$", body, re.I | re.M)` matches the body after HTML comments are stripped. That catches one heading form. Four other forms still skip, each probed at a7c814f with exit 0:

- a heading indented up to three spaces;
- `###`, or any other level;
- `<h2>`;
- a heading inside a comment.

Only column-0 `##` exits 1.

A Dependabot body quotes upstream release notes, so a dependency's maintainer writes it. A reviewer on GitHub can then be shown a rendered "Claude test prompt" that the host, placeholder and credential checks never read. diapause's alerts use the same `section()` rule and do not quote these forms. GH-fix-56.3 stops the alerts quoting a bot body at all. That is why this is Low.

The sender test checks `sender.login` only (I1). A login ending `[bot]` is reserved for apps, so this is hardening, not a hole.

## Fix

In the skip condition only:

- **The phrase, not the heading.** The skip is dropped when the body says "Claude test prompt" anywhere, case-insensitive. Any body that says it carries a Claude test prompt then gets the full check, whatever markup it uses. The phrase is tested on two copies of the body:
  - the raw body, before comment stripping;
  - a normalised copy, made by `html.unescape`, then stripping HTML comments and tags, dropping `*`, `_`, `` ` ``, `~` and backslashes, dropping Unicode category `Cf` characters such as U+200B, and collapsing whitespace.

  The normalised test is `claude\s*test\s*prompt`. The `\s*` covers words joined once a comment or tag between them is gone, and Python's `\s` also matches the U+00A0 that `&nbsp;` becomes. This closes markup that renders as the plain words while splitting them in the source, from honeycomb-11's read of this plan.
- **The sender in full.** The sender test also requires `sender.id == 49699333` and `sender.type == "Bot"`, as the author test does.

Nothing else in the check changes. A body that loses the skip gets the full check, which fails a Dependabot body on its missing sections anyway.

Alternatives considered:

- **Enumerating heading forms.** This means `^ {0,3}#{1,6}` plus `<h[1-6]>`, as L1 suggests. Rejected, because it still misses a setext heading (`Claude test prompt` over `===`), bold text, a table cell and any form a renderer adds later. A list of forms is the same mistake one level wider.
- **Dropping the skip whenever the body has a fenced block.** Rejected, because Dependabot release notes routinely carry code blocks. Every Dependabot PR would then fail, which is #56 again.
- **Rendering the body and reading the headings out of the HTML.** Rejected, because it needs a Markdown renderer on the preflight runner for a check that reads a string.

The over-refusal cost of the phrase rule is a Dependabot body that mentions "Claude test prompt" in prose. The person who merges it then adds the sections. That is the safe direction.

## Proving test

These go in `tests/pr-sections.test.sh`, each a copy of fixture 1 with one change, each expected to fail, and each passing on #58's head today:

- 10a: `   ## Claude test prompt`, indented three spaces;
- 10b: `### Claude test prompt`;
- 10c: `<h2>Claude test prompt</h2>`;
- 10d: `## Claude test prompt` inside an HTML comment;
- 10e: a setext heading, `Claude test prompt` over `===`;
- 10f: `**Claude test prompt**`;
- 10g: `Claude te**s**t prompt`, bold inside a word;
- 10h: `Claude test<!-- -->prompt`, a comment between words;
- 10i: `Claude&nbsp;test prompt`;
- 10j: `Claude te\u200bst prompt`, a zero-width space inside a word;
- 11: the sender login is `dependabot[bot]` but its id is not `49699333`;
- 12: the sender login is `dependabot[bot]` but its type is `User`.

Fixtures 1 to 9 stay as they are, and test 1 must still pass. The red commit goes first, against #58's merged check.

## Proof on dev

This repository has no dev deployment. After the merge, re-run `sections` on stinger#141. It must stay green with the skip notice, which shows the phrase rule does not refuse a real Dependabot body.

## Risk and rollback

The change touches only the skip condition, so the normal path for a person's PR is unchanged, and fixtures 2 and 6 hold that. If the phrase rule refuses a real Dependabot PR, reverting the fix PR restores #58's rule. Callers take the shared workflow at `@main` today, so a revert reaches them on their next run. If #53's pinning (PR #55) lands first, the revert reaches them by the same pin bump as the fix.

## Execution plan

| ID | Outcome | Depends on | Owner | Model | h | Forecast tokens | Gate on dev |
|---|---|---|---|---|---|---|---|
| GH-fix-59.1 | Fixtures 10a to 10j, 11 and 12 committed, red against #58's check | #58 merged | waggle-1 | Opus | 0.25 | 0.5 M | `pr-tests` on the fix branch shows exactly those twelve red |
| GH-fix-59.2 | The phrase rule and the full sender test, so all twenty-four pass | .1 | waggle-1 | Opus | 0.25 | 0.5 M | `pr-tests` green, then the `sections` re-run on stinger#141 green with the skip notice |
| GH-fix-59.3 | Security pass on the fix PR by a chat other than the author | .2 | honeycomb-11 | Opus | 0.25 | 0.5 M | A COMMENT review with verdict approve at the fix PR's head |

GH-fix-59.1 and .2 go in one fix PR, with the failing test as its first commit. It says `Refs #59` and names no closing keyword. The issue is closed by hand after the stinger proof.
