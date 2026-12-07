#!/usr/bin/env bash
# Tests for .github/workflows/pr-sections.yml, the check that every pull
# request has What it does, Try it on dev and a Claude test prompt. The
# step's own script is lifted out of the YAML and run here against event
# payloads in tests/fixtures/pr-sections/, so the test runs the code the
# runner runs (docs/remediation/issue-56.md, Proving test).
#
# Only a Dependabot pull request skips the sections, and only while every
# one of these holds: login dependabot[bot], id 49699333, type Bot, a head
# branch under dependabot/, a run triggered by dependabot[bot] itself, and
# no Claude test prompt heading in the body. Each fixture below breaks one.
#
#   bash tests/pr-sections.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/pr-sections.yml"
FX="$HERE/fixtures/pr-sections"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; fails=$((fails + 1)); }

python3 - "$WF" "$T" <<'PY' || { echo "FAIL  could not read $WF"; exit 1; }
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["sections"]["steps"]
assert len(steps) == 1 and steps[0].get("shell") == "python3 {0}", steps
open(sys.argv[2] + "/check.py", "w").write(steps[0]["run"])
PY

# expect: pass means exit 0. fail means exit 1 with at least one ::error
# line, so a crash on a missing field never counts as a refusal. Test 7
# also names the prod-host error, so it proves the bot body got the full
# check and not merely that its sections are missing.
check() { # fixture expect what [an error the refusal must name]
  local out rc
  out=$(GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$FX/$1" python3 "$T/check.py" 2>&1)
  rc=$?
  if [ "$2" = pass ]; then
    [ $rc -eq 0 ] && pass "$3" || fail "$3" "exit $rc: $(printf '%s' "$out" | head -3)"
  else
    if [ $rc -eq 1 ] && printf '%s' "$out" | grep -q '^::error' \
      && { [ -z "${4:-}" ] || printf '%s' "$out" | grep -qF "$4"; }; then
      pass "$3"
    else
      fail "$3" "exit $rc, expected a refusal: $(printf '%s' "$out" | head -3)"
    fi
  fi
}

check 01-dependabot.json               pass "1. a Dependabot PR on a dependabot/ branch skips the sections"
check 02-human-no-sections.json        fail "2. a person's PR with no sections fails"
check 03-human-dependabot-branch.json  fail "3. a person's PR on a dependabot/ branch fails"
check 04-bot-feature-branch.json       fail "4. dependabot[bot] on feature/x fails"
check 05-user-type.json                fail "5. a User-type dependabot[bot] fails"
check 06-human-sections.json           pass "6. a person's PR with all three sections passes"
check 07a-bot-prompt.json              fail "7a. a Claude test prompt heading in a bot body gets the full check" "names a host that is not dev"
check 07b-bot-prompt-tab.json          fail "7b. so does '##<tab>claude TEST prompt' after an HTML comment" "names a host that is not dev"
check 08a-synchronize.json             fail "8a. a person's synchronize on a Dependabot PR fails"
check 08b-edited.json                  fail "8b. a person's edit of a Dependabot PR fails"
check 08c-reopened.json                fail "8c. a person's reopen of a Dependabot PR fails"
check 09-wrong-id.json                 fail "9. a dependabot[bot] with another id fails"

# The phrase "Claude test prompt" in any markup takes the skip away, not
# only a column-0 '##' heading (#59, docs/remediation/issue-59.md). Each is
# fixture 1's body with a prod-host prompt under one more form.
check 10a-indented.json                fail "10a. an indented heading"
check 10b-level3.json                  fail "10b. a level-3 heading"
check 10c-html-heading.json            fail "10c. an <h2> heading"
check 10d-in-comment.json              fail "10d. a heading inside an HTML comment"
check 10e-setext.json                  fail "10e. a setext heading"
check 10f-bold.json                    fail "10f. bold text"
check 10g-bold-in-word.json            fail "10g. bold inside a word"
check 10h-comment-between.json         fail "10h. a comment between words"
check 10i-nbsp.json                    fail "10i. &nbsp; between words"
check 10j-zero-width.json              fail "10j. a zero-width space inside a word"
check 10k-inline-link.json             fail "10k. an inline link around a word"
check 10l-reference-link.json          fail "10l. a reference link around a word"
check 10m-entities.json                fail "10m. entities that decode to a tag-shaped phrase"
check 10n-full-width.json              fail "10n. full-width letters"
check 10o-cgj.json                     fail "10o. a combining grapheme joiner inside a word"
# A stray '<' in release notes is text, not a tag, so it must not swallow the
# phrase up to the next '>' (#62 review and security pass F1).
check 10p-stray-lt-in-item.json        fail "10p. a stray '<' before a split phrase in a list item"
check 10q-stray-lt-entity.json         fail "10q. a stray '<' and '->' around an entity-split heading"
check 10r-stray-lt-comment.json        fail "10r. a stray '<' and '->' around a comment-split heading"
# Punctuation between the words still reads as the phrase (#62 security pass, I1).
check 10s-hyphens.json                 fail "10s. 'Claude-test-prompt'"
check 10t-dots.json                    fail "10t. 'Claude.test.prompt'"
# A tag split over two lines is still a tag to a renderer (#62 security re-read).
check 10u-tag-split-by-newline.json    fail "10u. a <span> split by a newline inside a word"
check 10v-br-split-by-newline.json     fail "10v. a <br> split by a newline between words"
check 10w-tag-attr-newline.json        fail "10w. a <b> whose attribute is on the next line"
# '<!-->' and '<!--->' are whole empty comments to GitHub, so the text after
# them shows and must not be read as inside a comment (#62 review, F2).
check 10x-empty-comment.json           fail "10x. a heading after '<!-->'"
check 10y-empty-comment-dash.json      fail "10y. a heading after '<!--->'"

# A hostile body at GitHub's 65,536-character limit, all unmatched '[', '<a',
# '<!--', '<' or '&', must finish in seconds, not run into the job's 2-minute
# timeout (#62 security pass). Each is fixture 1 with the body replaced, so
# the skip still applies and the run passes.
for junk in '[' '<a' '<!--' '<' '&'; do
  python3 -I - "$FX/01-dependabot.json" "$T/big.json" "$junk" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); j = sys.argv[3]
d["pull_request"]["body"] = (j * (65536 // len(j)))[:65536]
json.dump(d, open(sys.argv[2], "w"))
PY
  start=$(date +%s)
  if GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$T/big.json" timeout 10 python3 "$T/check.py" >/dev/null 2>&1; then
    pass "a 65,536-character body of '$junk' is read in $(( $(date +%s) - start )) s"
  else
    fail "a 65,536-character body of '$junk' is read in under 10 s" "exit $? after $(( $(date +%s) - start )) s"
  fi
done
# The sender is tested in full, as the author is.
check 11-sender-wrong-id.json          fail "11. a dependabot[bot] sender with another id fails"
check 12-sender-user-type.json         fail "12. a User-type dependabot[bot] sender fails"

# The prompt checks read the fence as the reviewer does, comments and all,
# so a host or a credential inside '<!-- -->' is still refused (#62 review, F5).
check 13a-host-in-comment.json         fail "13a. a prod host inside a comment in the prompt" "names a host that is not dev"
check 13b-host-after-empty-comment.json fail "13b. a prod host after '<!-->' in the prompt" "names a host that is not dev"
check 13c-secret-in-comment.json       fail "13c. a password inside a comment in the prompt" "credential-shaped"
# The raw prompt is read from its first heading to the end, so a '## ' line,
# a decoy section or a fence line inside a comment cannot cut it short
# (#62 review, F7).
check 14a-host-heading-in-comment.json   fail "14a. a prod host after a '## ' line in a comment in the fence" "names a host that is not dev"
check 14b-host-decoy-section.json        fail "14b. a prod host after a decoy prompt section in a comment" "names a host that is not dev"
check 14c-host-fence-in-comment.json     fail "14c. a prod host after a fence line in a comment" "names a host that is not dev"
check 14a-secret-heading-in-comment.json fail "14a. a password after a '## ' line in a comment in the fence" "credential-shaped"
check 14b-secret-decoy-section.json      fail "14b. a password after a decoy prompt section in a comment" "credential-shaped"
check 14c-secret-fence-in-comment.json   fail "14c. a password after a fence line in a comment" "credential-shaped"
# Every authority is read, not only what follows 'https://' (#62 review, F6).
check 15a-userinfo.json                  fail "15a. a dev-looking userinfo before '@' and another host" "names a host that is not dev"
check 15b-protocol-relative.json         fail "15b. a '//host' with no scheme" "names a host that is not dev"
check 15c-backslashes.json               fail "15c. 'https:' and backslashes" "names a host that is not dev"
# The raw read starts no later than the heading the stripped body finds, so a
# heading split by a comment and a later plain mention cannot move it past
# the fence (#62 review, F8).
check 16a-host-split-heading.json        fail "16a. a prod host under a comment-split heading, with a later mention" "names a host that is not dev"
check 16b-secret-split-heading.json      fail "16b. a password under a comment-split heading, with a later mention" "credential-shaped"
# 'https:' with one slash or none still names a host (#62 review, F9).
check 17a-scheme-one-slash.json          fail "17a. 'https:/' and a host" "names a host that is not dev"
check 17b-scheme-no-slash.json           fail "17b. 'https:' and a host" "names a host that is not dev"
# Browsers drop a tab or line break inside a URL, so one after 'https:' still
# names the host that follows, and a scheme with nothing read after it is
# refused (#62 review, F10).
check 18a-scheme-tab.json                fail "18a. 'https:', a tab and a host" "names a host that is not dev"
check 18b-slash-tab-slash.json           fail "18b. 'https:/', a tab, '/' and a host" "names a host that is not dev"
check 18c-scheme-newline.json            fail "18c. 'https:', a line break and a host" "names a host that is not dev"
# A password anywhere in the body is refused, whatever its heading does
# (#62 review round four, honeycomb-11).
check 19a-secret-indented-heading-decoy.json fail "19a. a password under an indented, comment-split heading with a clean section after" "credential-shaped"

# A bare run of slashes is read whole, as browsers read it, so a third slash
# or a tab or line break among them cannot hide the host (#62 review, F11).
check 20a-triple-slash.json              fail "20a. '///' and a host" "names a host that is not dev"
check 20b-slashes-tab.json               fail "20b. '//', a tab and a host" "names a host that is not dev"
check 20c-slashes-newline.json           fail "20c. '//', a line break and a host" "names a host that is not dev"
check 20d-slash-tab-slash-tab-slash.json fail "20d. '/', a tab, '/', a tab, '/' and a host" "names a host that is not dev"
# Browsers drop a tab or line break inside the scheme too (#62 review, F12).
check 21a-tab-in-scheme.json             fail "21a. 'ht', a tab, 'tps:' and a host" "names a host that is not dev"
check 21b-newline-in-scheme.json         fail "21b. 'https', a line break, ':' and a host" "names a host that is not dev"
# The host read starts at the first line that says the phrase in any markup,
# at any heading level or indent, not only at a column-0 '## ' heading
# (#62 review, F8 host half, F13).
check 22a-host-indented-heading-decoy.json fail "22a. a prod host under an indented, comment-split heading with a clean section after" "names a host that is not dev"
check 22b-host-h3-heading-decoy.json     fail "22b. a prod host under a comment-split H3 heading with a clean section after" "names a host that is not dev"
check 22c-host-setext-heading-decoy.json fail "22c. a prod host under a comment-split setext heading with a clean section after" "names a host that is not dev"
# A placeholder holding a line break cannot start a workflow command of its
# own in the log (#62 security pass, note).
check 23a-placeholder-newline.json       fail "23a. a placeholder with a line break is refused" "template placeholder"
out=$(GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$FX/23a-placeholder-newline.json" python3 "$T/check.py" 2>&1)
if printf '%s\n' "$out" | grep -q '^::warning'; then
  fail "23b. the placeholder's line break starts no workflow command" "$(printf '%s' "$out" | grep '^::warning' | head -1)"
else
  pass "23b. the placeholder's line break starts no workflow command"
fi
# A '//' with a space after it, such as a code comment, names no host.
check 24a-line-comment-in-code.json      pass "24a. a '// comment' in code passes"

# The phrase in a setext heading whose text runs over three or more lines is
# found by searching per paragraph, not per pair of lines (#62 review, F14).
check 25a-host-setext-3-line-comment.json  fail "25a. a three-line setext heading, comment-split, with a prod host" "names a host that is not dev"
check 25b-host-setext-3-line-tag.json      fail "25b. a three-line setext heading, tag on third line, with a prod host" "names a host that is not dev"
check 25c-host-setext-3-line-entity.json   fail "25c. a three-line setext heading, entity on third line, with a prod host" "names a host that is not dev"
# A dot entity, a zero-width character or an ideographic full stop before
# '.beesec.co.uk' hides the host from the suffix regex (#62 review, F15).
check 26a-host-zwsp-dot.json              fail "26a. a bare BeeSec host with a zero-width space before the dot" "names a host that is not dev"
check 26b-host-entity-dot.json            fail "26b. a bare BeeSec host with an entity-encoded dot" "names a host that is not dev"
check 26c-host-ideographic-dot.json       fail "26c. a bare BeeSec host with an ideographic full stop" "names a host that is not dev"
# An entity-encoded colon in a scheme hides the authority from the literal
# regex (#62 review, F16).
check 27a-host-entity-colon-name.json     fail "27a. 'https' and an entity-name colon" "names a host that is not dev"
check 27b-host-entity-colon-number.json   fail "27b. 'https' and an entity-number colon" "names a host that is not dev"
# A Markdown backslash escape hides a colon or dot from the literal regex.
# Removing the backslash before ASCII punctuation recovers the rendered text
# (#62 review, F17).
check 28a-host-bslash-colon.json          fail "28a. 'https' and a backslash-escaped colon" "names a host that is not dev"
check 28b-host-bslash-dot.json            fail "28b. a bare BeeSec host with a backslash-escaped dot" "names a host that is not dev"
check 28c-host-entity-slash-slash.json    fail "28c. entity-encoded double slash and a host" "names a host that is not dev"
# An HTML-block heading split by a blank line cannot move the host read past
# a hidden fence, because hosts are read over the whole raw body (#62 review,
# F18).
check 29a-host-htmlblock-blankline.json   fail "29a. a prod host behind an HTML-block heading split by a blank line" "names a host that is not dev"
# Hosts are read over the whole body, so a non-dev link in 'Try it on dev'
# is also refused (#62 review, round eight).
check 30a-host-outside-prompt.json        fail "30a. a non-dev host in Try it on dev, not in the prompt" "names a host that is not dev"
# A GFM www. autolink renders as a link even without a scheme (#62 review,
# F19).
check 30b-www-autolink.json              fail "30b. a www. autolink with no scheme" "names a host that is not dev"
# Leading dots or a trailing hyphen do not hide a bare BeeSec host from the
# suffix scan (#62 review, round nine).
check 31a-host-leading-dots.json         fail "31a. a bare BeeSec host with leading dots" "names a host that is not dev"
check 31b-host-ellipsis.json             fail "31b. a bare BeeSec host after an ellipsis" "names a host that is not dev"
check 31c-host-trailing-hyphen.json      fail "31c. a bare BeeSec host with a trailing hyphen" "names a host that is not dev"
# A www. autolink with trailing markup, an underscore label or '@' is refused
# as an odd authority, not silently dropped (#62 review, F20).
check 32a-www-bold.json                  fail "32a. a www. autolink in bold" "names a host that is not dev"
check 32b-www-underscore.json            fail "32b. a www. autolink with an underscore label" "names a host that is not dev"
check 32c-www-at.json                    fail "32c. a www. autolink with '@'" "names a host that is not dev"
check 32d-www-github-bold.json           pass "32d. www.github.com in bold passes"
# claude.com is allowed like github.com, so the standard attribution line
# passes. A non-dev host alongside the attribution line is still refused.
check 33a-attribution-line.json          pass "33a. the attribution line with claude.com passes"
check 33b-nondev-with-attribution.json   fail "33b. a non-dev host alongside the attribution line" "names a host that is not dev"
check 33c-claude-lookalike.json          fail "33c. claude.com.evil.example is not claude.com" "names a host that is not dev"
check 33d-claude-subdomain.json          fail "33d. evil.claude.com is not claude.com" "names a host that is not dev"

# The first_line search reads per paragraph, so a non-Dependabot body of
# 65,536 line breaks must still finish in seconds (#62 security pass, timing
# note). Fixture 6 is a person's PR that passes, so the full code path runs.
python3 -I - "$FX/06-human-sections.json" "$T/big-person.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["pull_request"]["body"] = "\n" * 65000 + d["pull_request"]["body"]
json.dump(d, open(sys.argv[2], "w"))
PY
start=$(date +%s)
if GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$T/big-person.json" timeout 10 python3 "$T/check.py" >/dev/null 2>&1; then
  pass "a 65,536-line-break person body is read in $(( $(date +%s) - start )) s"
else
  fail "a 65,536-line-break person body is read in under 10 s" "exit $? after $(( $(date +%s) - start )) s"
fi

# The suffix scan must be linear, so a person body of 65,536 'a.' characters
# finishes in seconds despite being a worst case for the old quadratic regex
# (#62 review, W1).
python3 -I - "$T/big-suffix.json" <<'PY'
import json, sys
d = {
    "action": "opened",
    "sender": {"login": "octo-person", "id": 1000001, "type": "User"},
    "pull_request": {
        "user": {"login": "octo-person", "id": 1000001, "type": "User"},
        "head": {"ref": "feature/x"},
        "draft": False,
        "body": "a." * 32768
            + "\n\n## What it does\n\nAdds a retry.\n\n"
            + "## Try it on dev\n\nhttps://honeycomb-dev.beesec.co.uk\n\n"
            + "## Claude test prompt\n\n```\nOpen https://honeycomb-dev.beesec.co.uk.\n```"
    }
}
json.dump(d, open(sys.argv[1], "w"))
PY
start=$(date +%s)
if GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$T/big-suffix.json" timeout 10 python3 "$T/check.py" >/dev/null 2>&1; then
  pass "a 65,536-character person body of 'a.' is read in $(( $(date +%s) - start )) s"
else
  fail "a 65,536-character person body of 'a.' is read in under 10 s" "exit $? after $(( $(date +%s) - start )) s"
fi

[ "$fails" -eq 0 ] && echo "all pr-sections tests pass" || echo "$fails pr-sections test(s) failed"
[ "$fails" -eq 0 ]
