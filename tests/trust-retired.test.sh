#!/usr/bin/env bash
# trust_pr_gate is retired (#80). It let a push to main skip the gate when
# the landed PR's head had passed it on the same tree. Nothing the API
# returns after a PR lands binds a pull_request run to the base whose
# workflow it ran, and a check run is only a name, so the trust could be
# forged. The input is kept so that callers passing it do not break, and it
# is ignored: every push to main runs the gate.
#
# The scope step is lifted out of pick and run against a stub curl that
# records every URL and answers as a forger would want: a landed PR whose
# head shares the pushed tree, and a passing gate check named for it.
#
#   bash tests/trust-retired.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/beesec-app.yml"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; fails=$((fails + 1)); }

python3 -I - "$WF" "$T" <<'EOF' || { echo "FAIL  could not read $WF"; exit 1; }
import json, sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = {s.get("id"): s for s in wf["jobs"]["pick"]["steps"] if s.get("id")}
open(sys.argv[2] + "/scope.sh", "w").write(steps["scope"]["run"])
inp = wf[True]["workflow_call"]["inputs"].get("trust_pr_gate")
json.dump({"input": inp}, open(sys.argv[2] + "/shape.json", "w"))
EOF

T1=1111111111111111111111111111111111111111
PUSHED=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
PY="Tests (pytest + web gate)"
WEB="Tests (web gate)"

mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url=$a; done
echo "$url" >> "$STUB_CALLS"
case "$url" in
  */commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/pulls)
    echo '[{"number":12,"merged_at":"2026-12-01T00:00:00Z","merge_commit_sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","base":{"ref":"main"},"head":{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}]' ;;
  */git/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|*/git/commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)
    echo '{"tree":{"sha":"1111111111111111111111111111111111111111"}}' ;;
  */commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/check-runs*)
    echo '{"check_runs":[{"name":"build / Tests (pytest + web gate) tree 1111111111111111111111111111111111111111","conclusion":"success"},{"name":"build / Tests (web gate) tree 1111111111111111111111111111111111111111","conclusion":"success"}]}' ;;
  *) echo '{"message":"Not Found"}' ;;
esac
EOF
chmod +x "$T/bin/curl"

# scope [VAR=value ...]: the scope step on a push to main, path gates off.
scope() {
  ( export PATH="$T/bin:$PATH" STUB_CALLS="$T/calls" PATH_GATES=false TRUST=true \
      HAS_WEB=false SWA_PATHS= PARALLEL_WEB=false TOKEN=x REPO=BeeSec-UK/app EVENT=push \
      SHA=$PUSHED BEFORE= PR_BASE= PR_HEAD= IAC_PARAMS_FILE= GITHUB_OUTPUT="$T/out"
    for kv in "$@"; do export "${kv?}"; done
    : > "$T/out"; : > "$T/calls"
    bash "$T/scope.sh" > "$T/log" 2>&1
    sed -n 's/^tests=//p' "$T/out" )
}

# expect NAME [VAR=value ...]: the gate runs, and no trust lookup is made.
expect_runs() {
  local name=$1; shift
  local got
  got=$(scope "$@")
  if [ "$got" != "true" ]; then
    fail "$name" "tests=$got, wanted true. $(tail -2 "$T/log")"
  elif grep -qE '/pulls$|/check-runs|/actions/runs' "$T/calls"; then
    fail "$name" "the retired trust still reads $(grep -E '/pulls$|/check-runs|/actions/runs' "$T/calls" | head -1)"
  else
    pass "$name"
  fi
}

expect_runs "with trust_pr_gate on, a push whose landed PR passed a gate named for its tree still runs the gate"
expect_runs "the same with the parallel web gate" HAS_WEB=true PARALLEL_WEB=true
expect_runs "with trust_pr_gate off, a push runs the gate" TRUST=false
grep -q 'trust_pr_gate is retired' "$T/log" && fail "the log names the retirement only when the input is on" "it did with the input off" \
  || pass "the log names the retirement only when the input is on"
scope >/dev/null
grep -q 'trust_pr_gate is retired (#80)' "$T/log" \
  && pass "with the input on, the log says it is retired and ignored" || fail "with the input on, the log says it is retired and ignored" "$(cat "$T/log")"

python3 -I - "$T/shape.json" <<'EOF' || fails=$((fails + 1))
import json, sys
s = json.load(open(sys.argv[1]))["input"]
ok = bool(s) and s.get("type") == "boolean" and s.get("default") is False and "retired" in s.get("description", "").lower()
print(("PASS  " if ok else "FAIL  ") + "the input is kept, boolean, default false, and described as retired")
sys.exit(0 if ok else 1)
EOF

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
