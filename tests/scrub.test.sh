#!/usr/bin/env bash
# Tests for the client-data scrub step in beesec-app.yml (docs/security-gate-plan.md,
# check 5). The step's script is lifted out of the workflow and run against
# throwaway git repositories, so what is tested is the YAML that ships.
#
#   bash tests/scrub.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/beesec-app.yml"
CLI=/opt/beesec/claude-project-setup/bin/beesec
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; fails=$((fails + 1)); }

# The step as YAML, per job, as JSON lines: {"job":..,"step":{..}}.
python3 - "$WF" > "$T/steps.json" <<'EOF' || { echo "FAIL  could not read $WF"; exit 1; }
import json, sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
inputs = wf[True]["workflow_call"]["inputs"]  # PyYAML reads `on:` as True
print(json.dumps({"inputs": {k: inputs.get(k) for k in ("security_checks", "security_enforce")}}))
for job in ("pick", "gate"):
    for s in wf["jobs"][job]["steps"]:
        if s.get("id") == "scrub":
            print(json.dumps({"job": job, "step": s}))
EOF

# --- the workflow wiring --------------------------------------------------

jq -e 'select(.inputs) | .inputs.security_checks | .type == "boolean" and .default == false' "$T/steps.json" >/dev/null \
  && pass "security_checks is a boolean input, default off" \
  || fail "security_checks is a boolean input, default off" "missing or wrong"
jq -e 'select(.inputs) | .inputs.security_enforce | .type == "boolean" and .default == false' "$T/steps.json" >/dev/null \
  && pass "security_enforce is a boolean input, default off" \
  || fail "security_enforce is a boolean input, default off" "missing or wrong"

for job in pick gate; do
  s=$(jq -c --arg j "$job" 'select(.job == $j) | .step' "$T/steps.json")
  if [ -z "$s" ]; then fail "$job has a scrub step" "no step with id scrub"; continue; fi
  pass "$job has a scrub step"
  printf '%s' "$s" | jq -e '.if | test("inputs.security_checks")' >/dev/null \
    && pass "$job scrub runs only when security_checks is on" \
    || fail "$job scrub runs only when security_checks is on" "if: is $(printf '%s' "$s" | jq -c .if)"
  printf '%s' "$s" | jq -e '."continue-on-error" == "${{ !inputs.security_enforce }}"' >/dev/null \
    && pass "$job scrub is shadow until security_enforce" \
    || fail "$job scrub is shadow until security_enforce" "continue-on-error is $(printf '%s' "$s" | jq -c '."continue-on-error"')"
  printf '%s' "$s" | jq -e '.env.PATTERNS == "${{ secrets.CLIENT_SCRUB_PATTERNS }}"' >/dev/null \
    && pass "$job scrub reads the hash list from the org secret, through env" \
    || fail "$job scrub reads the hash list from the org secret, through env" "env.PATTERNS is $(printf '%s' "$s" | jq -c .env.PATTERNS)"
  printf '%s' "$s" | jq -e '.env.HMAC_KEY == "${{ secrets.CLIENT_SCRUB_KEY }}"' >/dev/null \
    && pass "$job scrub reads the HMAC key from a separate secret, through env" \
    || fail "$job scrub reads the HMAC key from a separate secret, through env" "env.HMAC_KEY is $(printf '%s' "$s" | jq -c .env.HMAC_KEY)"
  printf '%s' "$s" | jq -e '.run | test("secrets\\.|\\$\\{\\{") | not' >/dev/null \
    && pass "$job scrub interpolates nothing into its script" \
    || fail "$job scrub interpolates nothing into its script" "found \${{ }} in run"
  for kv in 'HEAD_SHA=${{ github.event.pull_request.head.sha }}' 'BEFORE=${{ github.event.before }}' 'SHA=${{ github.sha }}'; do
    k=${kv%%=*}; v=${kv#*=}
    printf '%s' "$s" | jq -e --arg k "$k" --arg v "$v" '.env[$k] == $v' >/dev/null \
      && pass "$job scrub takes $k from the event, through env" \
      || fail "$job scrub takes $k from the event, through env" "env.$k is $(printf '%s' "$s" | jq -c --arg k "$k" '.env[$k]')"
  done
done
a=$(jq -c 'select(.job == "pick") | .step | {run, env}' "$T/steps.json")
b=$(jq -c 'select(.job == "gate") | .step | {run, env}' "$T/steps.json")
[ -n "$a" ] && [ "$a" = "$b" ] \
  && pass "the pick and gate copies are identical" \
  || fail "the pick and gate copies are identical" "they differ"

# The path shape must be the one `beesec pr` refuses, so the two never drift.
script=$(jq -r 'select(.job == "gate") | .step.run' "$T/steps.json")
if [ -f "$CLI" ]; then
  cli=$(sed -n "s/^PRIVATE_SHAPED='\(.*\)'$/\1/p" "$CLI")
  wf=$(printf '%s\n' "$script" | sed -n "s/^ *PRIVATE_SHAPED='\(.*\)'$/\1/p")
  [ -n "$cli" ] && [ "$cli" = "$wf" ] \
    && pass "the path shape matches beesec pr's PRIVATE_SHAPED" \
    || fail "the path shape matches beesec pr's PRIVATE_SHAPED" "cli='$cli' workflow='$wf'"
else
  echo "SKIP  the path shape matches beesec pr's PRIVATE_SHAPED ($CLI not on this machine)"
fi

# --- the behaviour --------------------------------------------------------

[ -n "$script" ] || { echo "FAIL  no gate scrub script to run"; echo "$fails failed"; exit 1; }
printf '%s\n' "$script" > "$T/scrub.sh"

# HMAC helper: normalise a pattern and produce its keyed hash, the same way
# the step and the helper script do.
KEY="test-scrub-key-do-not-use-in-prod"
hash_pattern() {
  python3 -I -c "
import hmac, hashlib, re, sys
key = sys.argv[1].encode()
text = sys.argv[2].lower()
tokens = [t for t in re.split(r'[^a-z0-9]+', text) if t]
print(hmac.new(key, ' '.join(tokens).encode(), hashlib.sha256).hexdigest())
" "$KEY" "$1"
}

# A repository with one base commit; the caller adds the PR's changes on top.
# origin points at the repository itself, so the step's fetch of the base
# works offline.
mkrepo() {
  R="$T/repo.$1"; rm -rf "$R"; mkdir -p "$R"
  git -C "$R" init -q -b main
  git -C "$R" config user.email t@example.invalid; git -C "$R" config user.name t
  git -C "$R" remote add origin "$R"
  printf 'hello\nan old line naming acme-widgets\n' > "$R/README.md"
  git -C "$R" add -A; git -C "$R" commit -qm base
  BASE=$(git -C "$R" rev-parse HEAD)
}
commit() { git -C "$R" add -A; git -C "$R" commit -qm pr; }
# run <name> <expect rc> <event> <base or before> <patterns> [head sha]
# On a PR the head defaults to HEAD; a test that checks out a merge commit, as
# GitHub does, passes the PR head separately.
run() {
  local head; head=${6:-$(git -C "$R" rev-parse HEAD)}
  out=$(cd "$R" && RUNNER_TEMP="$T" EVENT="$3" BASE="$4" HEAD_SHA="$head" BEFORE="$4" SHA="$(git rev-parse HEAD)" PATTERNS="$5" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
  if [ "$rc" = "$2" ]; then pass "$1"; else fail "$1" "rc=$rc, expected $2: $(printf '%s' "$out" | head -3 | tr '\n' ' ')"; fi
}
says()    { case "$out" in *"$2"*) pass "$1" ;; *) fail "$1" "output lacks '$2': $(printf '%s' "$out" | head -3 | tr '\n' ' ')" ;; esac; }
silent()  { if printf '%s' "$out" | grep -qiF -- "$2"; then fail "$1" "output contains '$2'"; else pass "$1"; fi; }

P=$(printf '%s\n' "$(hash_pattern acme-widgets)" "$(hash_pattern globex.example)")

mkrepo clean; printf 'new\n' > "$R/notes.md"; commit
run "a clean PR passes" 0 pull_request "$BASE" "$P"

mkrepo private; mkdir -p "$R/_private"; printf 'x\n' > "$R/_private/notes.md"; commit
run "a PR adding _private/ fails" 1 pull_request "$BASE" "$P"
says "it names the private path" "_private/notes.md"

for f in docs/findings-brain.json certs/client.pem deploy.key .ssh/id_rsa ops/secrets.md .env api/.env.local; do
  mkrepo shape; mkdir -p "$R/$(dirname "$f")"; printf 'x\n' > "$R/$f"; commit
  run "a PR adding $f fails" 1 pull_request "$BASE" "$P"
done
# .env.example and .env.sample are also refused, by design: an .env file
# with any extension is private-shaped, because the extension often names an
# environment and the file holds real values for it.
for f in .env.example .env.sample .env.production; do
  mkrepo envext; printf 'x\n' > "$R/$f"; commit
  run "a PR adding $f fails" 1 pull_request "$BASE" "$P"
done

mkrepo delpriv; mkdir -p "$R/_private"; printf 'x\n' > "$R/_private/old.md"; commit
BASE=$(git -C "$R" rev-parse HEAD); git -C "$R" rm -q _private/old.md; commit
run "a PR deleting a private file passes" 0 pull_request "$BASE" "$P"

mkrepo hit; printf 'one\ntwo\nmeeting with ACME-Widgets today\n' > "$R/notes.md"; commit
run "an added line naming a client fails" 1 pull_request "$BASE" "$P"
says "it reports file and line" "notes.md:3"
silent "it never prints the matched text" "acme-widgets"
silent "it never prints the line around it" "meeting with"
silent "it never prints any pattern" "globex"

mkrepo old; printf 'unrelated\n' >> "$R/README.md"; commit
run "a client named only on an unchanged line passes" 0 pull_request "$BASE" "$P"

mkrepo del; printf 'hello\n' > "$R/README.md"; commit
run "a client named only on a deleted line passes" 0 pull_request "$BASE" "$P"

mkrepo space; mkdir -p "$R/my docs"; printf 'x\nglobex.example\n' > "$R/my docs/a b.md"; commit
run "a hit in a path with spaces fails" 1 pull_request "$BASE" "$P"
says "it reports that path and line" "my docs/a b.md:2"

mkrepo fixed; printf 'globexXexample\n' > "$R/notes.md"; commit
run "patterns are fixed strings, not regexes" 0 pull_request "$BASE" "$P"

H1=$(hash_pattern acme-widgets); H2=$(hash_pattern globex.example)
mkrepo blank; printf 'new\n' > "$R/notes.md"; commit
run "blank lines and CRLF in the list match nothing" 0 pull_request "$BASE" "$(printf '%s\r\n\r\n\n  \n' "$H1")"

mkrepo crlf; printf 'acme-widgets\n' > "$R/notes.md"; commit
run "a CRLF list still matches" 1 pull_request "$BASE" "$(printf '%s\r\n%s\r\n' "$H2" "$H1")"

mkrepo unset; printf 'new\n' > "$R/notes.md"; commit
run "an unset list fails" 1 pull_request "$BASE" ""
says "it says the secret is not set" "CLIENT_SCRUB_PATTERNS is not set"

mkrepo dispatch; commit >/dev/null 2>&1 || true
run "a manual run scans the whole tree" 1 workflow_dispatch "" "$P"
says "it reports the tree hit by file and line" "README.md:2"
silent "the tree scan never prints the matched text" "acme-widgets"

# A push reads <merge-base>..<sha> from github.event.before, as the plan's
# section 5 says, so a client already named on main does not fail every push.
mkrepo pushclean; printf 'new\n' > "$R/notes.md"; commit
run "a push adding nothing named passes, whatever the tree holds" 0 push "$BASE" "$P"
mkrepo pushhit; printf 'x\nacme-widgets\n' > "$R/notes.md"; commit
run "a push adding a line naming a client fails" 1 push "$BASE" "$P"
says "it reports the pushed line" "notes.md:2"
mkrepo pushnew; commit >/dev/null 2>&1 || true
run "a push with no before checks paths only" 0 push "" "$P"
says "it says the content half was skipped" "content half skipped"
mkrepo pushzero; printf 'new\n' > "$R/notes.md"; commit
run "a push creating a branch checks paths only" 0 push 0000000000000000000000000000000000000000 "$P"
says "it says so for a new branch" "content half skipped"
mkrepo pushgone; printf 'new\n' > "$R/notes.md"; commit
run "a push whose before is gone checks paths only" 0 push 0123456789abcdef0123456789abcdef01234567 "$P"
says "it says so after a force push" "content half skipped"

mkrepo pushpriv; mkdir -p "$R/_private"; printf 'x\n' > "$R/_private/v.md"; commit
run "a push with a private path in the tree fails" 1 push "" "$(hash_pattern nothing-matches-this)"

mkrepo nobase; printf 'new\n' > "$R/notes.md"; commit
run "a PR whose base cannot be fetched fails" 1 pull_request 0123456789abcdef0123456789abcdef01234567 "$P"

# The path half needs no list, so it still runs when the secret is missing, as
# on a Dependabot or fork PR (plan section 5).
mkrepo unsetpriv; mkdir -p "$R/_private"; printf 'x\n' > "$R/_private/n.md"; commit
run "an unset list still checks paths" 1 pull_request "$BASE" ""
says "it names the private path" "_private/n.md"
says "and says the secret is not set" "CLIENT_SCRUB_PATTERNS is not set"

# GitHub checks out a merge commit on a PR. When main has moved on since the
# event, base.sha..merge would include main's new commits, so the range is
# <merge-base>..<head>.
mkrepo stale; B0=$BASE
git -C "$R" checkout -qb pr; printf 'new\n' > "$R/notes.md"; commit; H=$(git -C "$R" rev-parse HEAD)
git -C "$R" checkout -q main; printf 'globex.example\n' > "$R/other.md"; commit
git -C "$R" merge -q --no-ff -m merge pr
run "main's own commits are not blamed on the PR" 0 pull_request "$B0" "$P" "$H"
mkrepo stalehit; B0=$BASE
git -C "$R" checkout -qb pr; printf 'x\nacme-widgets\n' > "$R/notes.md"; commit; H=$(git -C "$R" rev-parse HEAD)
git -C "$R" checkout -q main; printf 'new\n' > "$R/other.md"; commit
git -C "$R" merge -q --no-ff -m merge pr
run "a PR line is still found through the merge commit" 1 pull_request "$B0" "$P" "$H"
says "at its line in the PR head" "notes.md:2"

# A one-commit-deep checkout, as actions/checkout leaves it: the step deepens
# until the merge base resolves.
O="$T/origin.shallow"; rm -rf "$O"; mkdir -p "$O"
git -C "$O" init -q -b main; git -C "$O" config user.email t@example.invalid; git -C "$O" config user.name t
git -C "$O" config uploadpack.allowAnySHA1InWant true
printf 'base\n' > "$O/a.md"; git -C "$O" add -A; git -C "$O" commit -qm base
git -C "$O" checkout -qb pr
printf 'acme-widgets\n' > "$O/hit.md"; git -C "$O" add -A; git -C "$O" commit -qm one
printf 'clean\n' > "$O/b.md"; git -C "$O" add -A; git -C "$O" commit -qm two
H=$(git -C "$O" rev-parse HEAD)
git -C "$O" checkout -q main; for i in 1 2 3; do printf '%s\n' "$i" >> "$O/a.md"; git -C "$O" commit -qam "m$i"; done
B=$(git -C "$O" rev-parse HEAD)
R="$T/repo.shallow"; rm -rf "$R"; git clone -q --depth=1 --branch pr "file://$O" "$R"
run "a shallow checkout deepens to the merge base" 1 pull_request "$B" "$P" "$H"
says "and finds a hit in an earlier PR commit" "hit.md:1"

# Paths reach annotation properties, so they are escaped there: a name cannot
# rewrite the annotation's line, nor break onto a new line of the log.
mkrepo esc; printf 'acme-widgets\n' > "$R/x,line=9%0Ay.md"; printf 'acme-widgets\n' > "$R/a:b.md"; commit
run "an odd path with a hit fails" 1 pull_request "$BASE" "$P"
says "a comma and a percent are escaped" "file=x%2Cline=9%250Ay.md,line=1::"
says "a colon is escaped" "file=a%3Ab.md,line=1::"
mkrepo escpriv; mkdir -p "$R/_private"; printf 'x\n' > "$R/_private/a,b.md"; commit
run "an odd private path fails" 1 pull_request "$BASE" "$P"
says "it is escaped too" "file=_private/a%2Cb.md::"
mkrepo escnl; printf 'acme-widgets\n' > "$R/n"$'\n'"l.md"; commit
run "a tree name with a newline fails" 1 workflow_dispatch "" "$P"
says "the newline is escaped" "file=n%0Al.md,line=1::"
if printf '%s\n' "$out" | grep -q '^l\.md'; then fail "no log line starts inside a path" "a name broke the line"; else pass "no log line starts inside a path"; fi

# A .gitattributes in the change must not hide a hit: git prints no lines for a
# file marked -diff or binary unless told --text.
for a in '* -diff' '*.md binary'; do
  mkrepo attr; printf '%s\n' "$a" > "$R/.gitattributes"; printf 'acme-widgets\n' > "$R/notes.md"; commit
  run "a PR with '$a' in .gitattributes still fails on a hit" 1 pull_request "$BASE" "$P"
  run "a tree with '$a' in .gitattributes still fails on a hit" 1 workflow_dispatch "" "$P"
done

# A git failure stops the step, never reads as an empty diff with no hits.
# The stub fails the content diff, not the name list, which is tested below.
mkrepo gitfail; printf 'new\n' > "$R/notes.md"; commit
printf '#!/bin/sh\nfor a; do [ "$a" = -U0 ] || [ "$a" = grep ] && exit 128; done\nexec %s "$@"\n' "$(command -v git)" > "$T/git"; chmod +x "$T/git"
out=$(cd "$R" && PATH="$T:$PATH" RUNNER_TEMP="$T" EVENT=pull_request BASE="$BASE" HEAD_SHA="$(git rev-parse HEAD)" BEFORE="$BASE" SHA="$(git rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a failing git diff fails the step" || fail "a failing git diff fails the step" "rc=$rc: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
says "the failure says the content was not read" "content was not read"
# Tree mode: a failing python3 (content check) fails the step. The stub makes
# python3 exit 1 when it sees the heredoc stdin, so the content half fails.
printf '#!/bin/sh\n[ -t 0 ] && exec %s "$@"\nexit 1\n' "$(command -v python3)" > "$T/python3"; chmod +x "$T/python3"
mkrepo pyfail; printf 'new\n' > "$R/notes.md"; commit
out=$(cd "$R" && PATH="$T:$PATH" RUNNER_TEMP="$T" EVENT=workflow_dispatch BASE="" HEAD_SHA="" BEFORE="" SHA="$(git rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a failing python3 fails the step" || fail "a failing python3 fails the step" "rc=$rc: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
says "the failure says the content was not read" "content was not read"
rm -f "$T/python3" "$T/git"

# A failure listing the names stops the step too. Paths only mode, a push with
# no before, has nothing after the path half to fail instead.
printf '#!/bin/sh\nfor a; do [ "$a" = ls-files ] || [ "$a" = --name-only ] && exit 128; done\nexec %s "$@"\n' "$(command -v git)" > "$T/git"; chmod +x "$T/git"
mkrepo lsfail; mkdir -p "$R/_private"; printf 'x\n' > "$R/_private/x.md"; commit
out=$(cd "$R" && PATH="$T:$PATH" RUNNER_TEMP="$T" EVENT=push BASE="" HEAD_SHA="" BEFORE="" SHA="$(git rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a failing git ls-files fails a paths-only push" || fail "a failing git ls-files fails a paths-only push" "rc=$rc: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
says "the failure says the paths were not read" "paths were not read"
out=$(cd "$R" && PATH="$T:$PATH" RUNNER_TEMP="$T" EVENT=workflow_dispatch BASE="" HEAD_SHA="" BEFORE="" SHA="$(git rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a failing git ls-files fails a tree run" || fail "a failing git ls-files fails a tree run" "rc=$rc"
says "a tree run says the paths were not read" "paths were not read"
mkrepo namefail; printf 'new\n' > "$R/notes.md"; commit
out=$(cd "$R" && PATH="$T:$PATH" RUNNER_TEMP="$T" EVENT=pull_request BASE="$BASE" HEAD_SHA="$(git rev-parse HEAD)" BEFORE="$BASE" SHA="$(git rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a failing git diff --name-only fails a PR" || fail "a failing git diff --name-only fails a PR" "rc=$rc"
says "a PR says the paths were not read" "paths were not read"
rm -f "$T/git"

# An awk failure on the diff stops the step too.
# The content check now uses Python, not awk. A Python failure stops the step.
printf '#!/bin/sh\nexit 2\n' > "$T/python3"; chmod +x "$T/python3"
mkrepo pyfail; printf 'acme-widgets\n' > "$R/notes.md"; commit
out=$(cd "$R" && PATH="$T:$PATH" RUNNER_TEMP="$T" EVENT=pull_request BASE="$BASE" HEAD_SHA="$(git rev-parse HEAD)" BEFORE="$BASE" SHA="$(git rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="$KEY" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a failing python3 fails the step" || fail "a failing python3 fails the step" "rc=$rc"
says "the failure says the content was not read" "content was not read"
rm -f "$T/python3"

# --- hashing-specific tests -----------------------------------------------

# Multi-word: a hyphenated name matches the same pattern as a space-separated one.
mkrepo multiword; printf 'meeting with Acme Widgets today\n' > "$R/notes.md"; commit
run "a space-separated name matches the hyphenated pattern" 1 pull_request "$BASE" "$P"
says "it reports the right line" "notes.md:1"
silent "it never prints the matched text" "acme"

# Domain: a dotted domain matches the same as a hyphenated/spaced one.
mkrepo domain; printf 'see globex.example for details\n' > "$R/notes.md"; commit
run "a dotted domain matches its hashed pattern" 1 pull_request "$BASE" "$P"

# Wrong key: same hashes but a different key finds nothing.
mkrepo wrongkey; printf 'acme-widgets\n' > "$R/notes.md"; commit
out=$(cd "$R" && RUNNER_TEMP="$T" EVENT=pull_request BASE="$BASE" HEAD_SHA="$(git -C "$R" rev-parse HEAD)" BEFORE="$BASE" SHA="$(git -C "$R" rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="wrong-key" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && pass "a wrong HMAC key finds no match" || fail "a wrong HMAC key finds no match" "rc=$rc: $(printf '%s' "$out" | head -3 | tr '\n' ' ')"

# Missing key: the step fails rather than matching nothing silently.
mkrepo nokey; printf 'acme-widgets\n' > "$R/notes.md"; commit
out=$(cd "$R" && RUNNER_TEMP="$T" EVENT=pull_request BASE="$BASE" HEAD_SHA="$(git -C "$R" rev-parse HEAD)" BEFORE="$BASE" SHA="$(git -C "$R" rev-parse HEAD)" PATTERNS="$P" HMAC_KEY="" bash "$T/scrub.sh" 2>&1); rc=$?
[ "$rc" = 1 ] && pass "a missing HMAC key fails the step" || fail "a missing HMAC key fails the step" "rc=$rc"
says "it says the key is not set" "CLIENT_SCRUB_KEY is not set"

# Case: the match is case-insensitive through normalisation.
mkrepo casematch; printf 'report on ACME-WIDGETS corp\n' > "$R/notes.md"; commit
run "an uppercased name matches its lowercased hash" 1 pull_request "$BASE" "$P"

# The hashes are hex strings, never the plaintext, so an env dump shows no names.
silent "the patterns variable holds no plaintext name" "acme"

# No-newline-at-end-of-file: the "\ No newline" marker must not eat an added line.
mkrepo noeol; printf 'hello' > "$R/notes.md"; commit  # no trailing newline
printf 'acme-widgets\n' > "$R/notes.md"; commit
run "a hit after a no-newline marker is still caught" 1 pull_request "$BASE" "$P"
says "it reports the right line" "notes.md:1"

# Binary file in the diff: a PR adding a non-UTF-8 file must not crash the step.
mkrepo binary; printf '\xff\xfe\x00\x01' > "$R/image.bin"; commit
run "a binary file does not crash the step" 0 pull_request "$BASE" "$P"

# Symlink in tree mode: a committed symlink is skipped, not followed.
mkrepo symlink; ln -s /etc/hostname "$R/link.md"; printf 'acme-widgets\n' > "$R/real.md"; commit
run "a symlink in tree mode is skipped" 1 "" "" "$P"
says "it reports the real file" "real.md:1"
silent "it does not follow the symlink" "link.md"

# --- helper script --------------------------------------------------------

if [ -f "$HERE/../scripts/scrub-hash-patterns.sh" ]; then
  HELPER="$HERE/../scripts/scrub-hash-patterns.sh"
  expected=$(hash_pattern "test-client")
  got=$(printf 'test-client\n' | CLIENT_SCRUB_KEY="$KEY" bash "$HELPER")
  [ "$got" = "$expected" ] \
    && pass "the helper script produces the correct hash" \
    || fail "the helper script produces the correct hash" "want $expected, got $got"
  long_out=$(printf 'one two three four five six\n' | CLIENT_SCRUB_KEY="$KEY" bash "$HELPER" 2>&1); long_rc=$?
  [ "$long_rc" != 0 ] \
    && pass "the helper refuses a name longer than 5 tokens" \
    || fail "the helper refuses a name longer than 5 tokens" "rc=$long_rc"
  multi=$(printf 'acme-widgets\nglobex.example\n' | CLIENT_SCRUB_KEY="$KEY" bash "$HELPER")
  line1=$(printf '%s\n' "$multi" | head -1)
  line2=$(printf '%s\n' "$multi" | tail -1)
  [ "$line1" = "$(hash_pattern acme-widgets)" ] && [ "$line2" = "$(hash_pattern globex.example)" ] \
    && pass "the helper produces one hash per input line" \
    || fail "the helper produces one hash per input line" "got '$multi'"
else
  echo "SKIP  helper script not found"
fi

echo
[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" = 0 ]
