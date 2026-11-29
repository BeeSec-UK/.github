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

[ "$fails" -eq 0 ] && echo "all pr-sections tests pass" || echo "$fails pr-sections test(s) failed"
[ "$fails" -eq 0 ]
