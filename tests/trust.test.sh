#!/usr/bin/env bash
# Tests for trust_pr_gate (#48). On a push to main the scope step may skip
# the tests when a merged PR already passed the gate on the same tree. The
# gate on a pull_request tests refs/pull/<n>/merge, not the head, so the
# check run has to name the tree it tested, and the trust has to match that
# tree, never the head's. The scope step and the tree step are lifted out of
# pick and run against a stub curl.
#
#   bash tests/trust.test.sh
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
jobs = wf["jobs"]
steps = {s.get("id"): s for s in jobs["pick"]["steps"] if s.get("id")}
open(sys.argv[2] + "/scope.sh", "w").write(steps["scope"]["run"])
tree = steps.get("tree")
open(sys.argv[2] + "/tree.sh", "w").write(tree["run"] if tree else "exit 3\n")
json.dump({
    "tree_env": (tree or {}).get("env", {}),
    "tree_index": [s.get("id") for s in jobs["pick"]["steps"]].index("tree") if tree else -1,
    "target_index": [s.get("id") for s in jobs["pick"]["steps"]].index("target"),
    "pick_outputs": jobs["pick"].get("outputs", {}),
    "gate_name": jobs["gate"].get("name", ""),
    "gate_web_name": jobs["gate_web"].get("name", ""),
}, open(sys.argv[2] + "/shape.json", "w"))
EOF

T1=1111111111111111111111111111111111111111
T2=2222222222222222222222222222222222222222
PUSHED=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HEAD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
MERGE=cccccccccccccccccccccccccccccccccccccccc
PY="Tests (pytest + web gate)"
WEB="Tests (web gate)"

# A stub curl on PATH. The pushed commit came from PR head $HEAD, both
# commits have tree $T1, the merge commit $MERGE has tree $T2, and the head's
# check runs are whatever $T/runs.json holds.
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url=$a; done
case "$url" in
  */commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/pulls)
    echo '[{"number":12,"merged_at":"2026-11-30T00:00:00Z","base":{"ref":"main"},"head":{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}]' ;;
  */git/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|*/git/commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)
    echo '{"tree":{"sha":"1111111111111111111111111111111111111111"}}' ;;
  */git/commits/cccccccccccccccccccccccccccccccccccccccc)
    echo '{"tree":{"sha":"2222222222222222222222222222222222222222"}}' ;;
  */commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/check-runs*)
    cat "$STUB_RUNS" ;;
  # Since #80 the trust reads the caller's own PR run and its jobs, not
  # check runs. Here that run is genuine, and its jobs are the names and
  # conclusions in $STUB_RUNS, so the cases below test the tree matching.
  # tests/trust-identity.test.sh tests which run is trusted.
  */actions/runs/777)
    echo '{"id":777,"referenced_workflows":[{"path":"BeeSec-UK/.github/.github/workflows/beesec-app.yml@main","sha":"5555555555555555555555555555555555555555"}]}' ;;
  */actions/runs/41/jobs*)
    jq '{jobs: .check_runs}' "$STUB_RUNS" ;;
  */actions/runs\?*)
    echo '{"workflow_runs":[{"id":41,"path":".github/workflows/pipeline.yml","event":"pull_request","head_sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","conclusion":"success","check_suite_id":410,"pull_requests":[{"number":12,"base":{"ref":"main"}}],"referenced_workflows":[{"path":"BeeSec-UK/.github/.github/workflows/beesec-app.yml@main","sha":"5555555555555555555555555555555555555555"}]}]}' ;;
  */check-suites/410)
    echo '{"id":410,"app":{"slug":"github-actions"}}' ;;
  *) echo '{"message":"Not Found"}' ;;
esac
EOF
chmod +x "$T/bin/curl"

# runs NAME:CONCLUSION ...: the head's check runs, in the order listed.
runs() {
  python3 -I -c 'import json, sys
print(json.dumps({"check_runs": [{"name": a.rsplit(":", 1)[0], "conclusion": a.rsplit(":", 1)[1]} for a in sys.argv[1:]]}))' "$@" > "$T/runs.json"
}

# scope [VAR=value ...]: the scope step on a push to main with the trust on,
# path gates off and no web half. Prints the tests output.
scope() {
  ( export PATH="$T/bin:$PATH" STUB_RUNS="$T/runs.json" PATH_GATES=false TRUST=true \
      HAS_WEB=false SWA_PATHS= PARALLEL_WEB=false TOKEN=x REPO=BeeSec-UK/app EVENT=push \
      SHA=$PUSHED BEFORE= PR_BASE= PR_HEAD= GITHUB_OUTPUT="$T/out" \
      RUN_ID=777 WORKFLOW_REF=BeeSec-UK/app/.github/workflows/pipeline.yml@refs/heads/main DEFAULT_BRANCH=main
    for kv in "$@"; do export "${kv?}"; done
    : > "$T/out"
    bash "$T/scope.sh" > "$T/log" 2>&1
    sed -n 's/^tests=//p' "$T/out" )
}

# expect NAME WANT [VAR=value ...]
expect() {
  local name=$1 want=$2; shift 2
  local got
  got=$(scope "$@")
  if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "tests=$got, wanted $want. $(cat "$T/log")"; fi
}

# --- the trust matches the tree the gate tested -------------------------------

runs "build / $PY tree $T2:success"
expect "a passing gate that tested another tree does not skip the tests" true

runs "build / $PY tree $T1:success"
expect "a passing gate named for the pushed tree skips the tests" false
grep -q "tree $T1 already passed the gate" "$T/log" \
  && pass "the log names the tree that passed" || fail "the log names the tree that passed" "$(cat "$T/log")"

runs "$PY tree $T1:success"
expect "a gate check with no caller prefix also matches" false

runs "build / $PY tree $T1:failure"
expect "a failed gate on the pushed tree does not skip the tests" true

runs "build / $PY:success"
expect "a gate check that names no tree does not skip the tests" true

runs "build / $PY tree $T2:failure" "build / $PY tree $T1:success"
expect "a passing run for the pushed tree counts, wherever it is listed" false

runs "build / X$PY tree $T1:success"
expect "a name that only ends like the gate's does not match" true

runs "build / $PY tree ${T1}0:success"
expect "a longer tree does not match" true

# --- the parallel web gate must match the same tree -------------------------------

runs "build / $PY tree $T1:success" "build / $WEB tree $T2:success"
expect "a web gate that tested another tree does not skip the tests" true HAS_WEB=true PARALLEL_WEB=true

runs "build / $PY tree $T1:success" "build / $WEB tree $T1:success"
expect "both gates named for the pushed tree skip the tests" false HAS_WEB=true PARALLEL_WEB=true

# --- the tree step records the tree the gate will check out ----------------------

tree_of() {
  ( export PATH="$T/bin:$PATH" TOKEN=x REPO=BeeSec-UK/app GITHUB_OUTPUT="$T/tout"
    for kv in "$@"; do export "${kv?}"; done
    : > "$T/tout"
    bash "$T/tree.sh" > "$T/tlog" 2>&1
    echo "rc=$? $(sed -n 's/^tested_tree=//p' "$T/tout")" )
}

[ "$(tree_of SHA=$MERGE REF_SHA=)" = "rc=0 $T2" ] \
  && pass "with no ref, the tree is github.sha's, the merge commit on a pull_request" || fail "with no ref, the tree is github.sha's" "$(tree_of SHA=$MERGE REF_SHA=) $(cat "$T/tlog")"
[ "$(tree_of SHA=$MERGE REF_SHA=$HEAD)" = "rc=0 $T1" ] \
  && pass "with ref, the tree is ref_sha's" || fail "with ref, the tree is ref_sha's" "$(tree_of SHA=$MERGE REF_SHA=$HEAD) $(cat "$T/tlog")"
[ "$(tree_of SHA=dddddddddddddddddddddddddddddddddddddddd REF_SHA=)" = "rc=0 " ] \
  && pass "a failed lookup sets no tree and does not fail the run" || fail "a failed lookup sets no tree and does not fail the run" "$(tree_of SHA=dddddddddddddddddddddddddddddddddddddddd REF_SHA=) $(cat "$T/tlog")"
[ "$(tree_of 'SHA=x$(id)' REF_SHA=)" = "rc=0 " ] && ! grep -q 'uid=' "$T/tlog" \
  && pass "a commit that is not 40 hex is never looked up" || fail "a commit that is not 40 hex is never looked up" "$(cat "$T/tlog")"

# --- the shape of the workflow -----------------------------------------------------

python3 -I - "$T/shape.json" <<'EOF' || fails=$((fails + 1))
import json, sys
s = json.load(open(sys.argv[1]))
bad = 0
def check(name, ok):
    global bad
    print(("PASS  " if ok else "FAIL  ") + name)
    bad += not ok
check("pick runs the tree step after the target step", s["tree_index"] > s["target_index"])
check("the tree step reads ref_sha and github.sha through env",
      s["tree_env"].get("REF_SHA") == "${{ steps.target.outputs.ref_sha }}" and s["tree_env"].get("SHA") == "${{ github.sha }}")
check("pick outputs tested_tree", s["pick_outputs"].get("tested_tree") == "${{ steps.tree.outputs.tested_tree }}")
for job, base in (("gate", "Tests (pytest + web gate)"), ("gate_web", "Tests (web gate)")):
    n = s[job + "_name"]
    check(f"{job} is named for the tree it tests",
          "needs.pick.outputs.tested_tree" in n and f"'{base} tree {{0}}'" in n and f"|| '{base}'" in n)
sys.exit(1 if bad else 0)
EOF

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
