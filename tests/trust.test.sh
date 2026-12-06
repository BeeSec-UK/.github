#!/usr/bin/env bash
# Tests for the tree the gate tests (#48). The gate on a pull_request tests
# refs/pull/<n>/merge, not the head, so pick records the tree it will check
# out and the gate jobs are named for it. trust_pr_gate, which matched those
# names, is retired (#80) and tests/trust-retired.test.sh covers that. The
# names are kept so that no caller's check names change.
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

# A stub curl on PATH. Both commits have tree $T1, and the merge commit
# $MERGE has tree $T2.
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url=$a; done
case "$url" in
  */commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/pulls)
    echo '[{"merged_at":"2026-11-30T00:00:00Z","head":{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}]' ;;
  */git/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|*/git/commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)
    echo '{"tree":{"sha":"1111111111111111111111111111111111111111"}}' ;;
  */git/commits/cccccccccccccccccccccccccccccccccccccccc)
    echo '{"tree":{"sha":"2222222222222222222222222222222222222222"}}' ;;
  */commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/check-runs*)
    cat "$STUB_RUNS" ;;
  *) echo '{"message":"Not Found"}' ;;
esac
EOF
chmod +x "$T/bin/curl"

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
