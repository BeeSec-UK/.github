#!/usr/bin/env bash
# Tests for whose gate trust_pr_gate trusts (#80). On a push to main the
# scope step may skip the tests when the merged PR's head already passed the
# gate on the same tree. Until #80 it trusted any passing check run with the
# gate's name, and a check run can be made by any job, or through the Checks
# API. Now it trusts only the gate job of the caller's own pull_request run
# on the PR head, a run that called beesec-app.yml at the sha this push run
# uses. Every other answer, and every API failure, runs the tests.
#
# The scope step is lifted out of pick and run against a stub curl, as in
# tests/trust.test.sh, which covers the tree matching.
#
#   bash tests/trust-identity.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/beesec-app.yml"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; fails=$((fails + 1)); }

python3 -I - "$WF" "$T" <<'EOF' || { echo "FAIL  could not read $WF"; exit 1; }
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = {s.get("id"): s for s in wf["jobs"]["pick"]["steps"] if s.get("id")}
open(sys.argv[2] + "/scope.sh", "w").write(steps["scope"]["run"])
EOF

T1=1111111111111111111111111111111111111111
PUSHED=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HEAD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
OTHER=dddddddddddddddddddddddddddddddddddddddd
GATE_SHA=5555555555555555555555555555555555555555
OLD_SHA=6666666666666666666666666666666666666666
RUN_ID=777
PY="Tests (pytest + web gate)"
WEB="Tests (web gate)"
OWN=.github/workflows/pipeline.yml
REUSABLE=BeeSec-UK/.github/.github/workflows/beesec-app.yml

# A stub curl on PATH. The pushed commit came from PR head $HEAD, and both
# have tree $T1. Every other answer is a file under $T/api, written by each
# case, and a file that is not there answers as GitHub does for a token that
# cannot read it.
mkdir -p "$T/bin" "$T/api"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url=$a; done
serve() { if [ -f "$STUB/$1" ]; then cat "$STUB/$1"; else echo '{"message":"Resource not accessible by integration","status":"403"}'; fi; }
case "$url" in
  */commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/pulls)
    echo '[{"number":12,"merged_at":"2026-12-01T00:00:00Z","base":{"ref":"main"},"head":{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}]' ;;
  */git/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|*/git/commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)
    echo '{"tree":{"sha":"1111111111111111111111111111111111111111"}}' ;;
  */commits/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/check-runs*) serve check-runs.json ;;
  */actions/runs/*/jobs*) id=${url%%/jobs*}; id=${id##*/}; serve "jobs-$id.json" ;;
  */actions/runs/[0-9]*) id=${url##*/}; id=${id%%\?*}; serve "run-$id.json" ;;
  */actions/runs\?*) serve runs.json ;;
  */check-suites/*) id=${url##*/}; id=${id%%\?*}; serve "suite-$id.json" ;;
  *) echo '{"message":"Not Found","status":"404"}' ;;
esac
EOF
chmod +x "$T/bin/curl"

# The fixtures, written by one python call per case from a short spec:
#   own SHA          this push run's own referenced beesec-app.yml sha
#   checks NAME:CON  the PR head's check runs, which a forger controls
#   run ID PATH SHA HEAD CON APP PRS EVENT   a run on the PR head. PRS is
#                    N:BASE,... the pull requests it ran for, or none, as for
#                    a fork's PR. EVENT is pull_request unless given otherwise
#   jobs ID NAME:CON ...           that run's jobs
fixtures() {
  rm -f "$T"/api/*
  python3 -I - "$T/api" "$@" <<'EOF'
import json, sys
out, args = sys.argv[1], sys.argv[2:]
REUSABLE = "BeeSec-UK/.github/.github/workflows/beesec-app.yml"
def w(name, obj):
    json.dump(obj, open(f"{out}/{name}", "w"))
runs, checks, i = [], [], 0
while i < len(args):
    a = args[i]
    if a == "own":
        w("run-777.json", {"id": 777, "referenced_workflows": [
            {"path": f"{REUSABLE}@main", "ref": "refs/heads/main", "sha": args[i + 1]}]})
        i += 2
    elif a == "checks":
        n, c = args[i + 1].rsplit(":", 1)
        checks.append({"name": n, "conclusion": c, "app": {"slug": "github-actions"}})
        w("check-runs.json", {"check_runs": checks})
        i += 2
    elif a == "run":
        rid, path, sha, head, con, app, prs, event = args[i + 1:i + 9]
        pulls = [] if prs == "none" else [
            {"number": int(x.split(":")[0]), "base": {"ref": x.split(":")[1]}, "head": {"sha": head}}
            for x in prs.split(",")]
        runs.append({"id": int(rid), "path": path, "event": event, "head_sha": head,
                     "conclusion": con, "check_suite_id": int(rid) * 10, "pull_requests": pulls,
                     "referenced_workflows": [{"path": f"{REUSABLE}@main", "ref": "refs/heads/main", "sha": sha}]})
        w(f"run-{rid}.json", runs[-1])
        w(f"suite-{int(rid) * 10}.json", {"id": int(rid) * 10, "app": {"slug": app}})
        i += 9
    elif a == "jobs":
        rid, j = args[i + 1], i + 2
        jobs = []
        while j < len(args) and ":" in args[j] and args[j] not in ("own", "checks", "run", "jobs"):
            n, c = args[j].rsplit(":", 1)
            jobs.append({"name": n, "conclusion": c})
            j += 1
        w(f"jobs-{rid}.json", {"total_count": len(jobs), "jobs": jobs})
        i = j
    elif a == "noruns":
        w("runs.json", {"message": "Server Error", "status": "500"})
        runs = None
        i += 1
    else:
        sys.exit(f"bad spec {a}")
if runs is not None:
    w("runs.json", {"total_count": len(runs), "workflow_runs": runs})
EOF
}

# scope [VAR=value ...]: the scope step on a push to main with the trust on,
# path gates off. Prints the tests output.
scope() {
  ( export PATH="$T/bin:$PATH" STUB="$T/api" PATH_GATES=false TRUST=true \
      HAS_WEB=false SWA_PATHS= PARALLEL_WEB=false TOKEN=x REPO=BeeSec-UK/app EVENT=push \
      SHA=$PUSHED BEFORE= PR_BASE= PR_HEAD= GITHUB_OUTPUT="$T/out" \
      RUN_ID=$RUN_ID WORKFLOW_REF="BeeSec-UK/app/$OWN@refs/heads/main" DEFAULT_BRANCH=main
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
  if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "tests=$got, wanted $want. $(tail -3 "$T/log")"; fi
}

GATE_JOB="pipeline / $PY tree $T1"
WEB_JOB="pipeline / $WEB tree $T1"

# --- the one run that is trusted --------------------------------------------------

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "pipeline / Pick a runner:success" "$GATE_JOB:success"
expect "the caller's own run on the PR head, calling this gate, with the gate job passed, skips the tests" false

fixtures own $GATE_SHA checks "$GATE_JOB:success" checks "$WEB_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success" "$WEB_JOB:success"
expect "with the parallel web gate, both gate jobs passed in the same run skips the tests" false HAS_WEB=true PARALLEL_WEB=true

# --- a check run with the gate's name is not enough --------------------------------

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 42 .github/workflows/other.yml $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 42 "$GATE_JOB:success"
expect "the gate's name from a second workflow does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "pipeline / Pick a runner:success"
expect "a check run with the gate's name and no such job in the run does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $OLD_SHA $HEAD success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success"
expect "a run that called beesec-app.yml at another sha does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $OTHER success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success"
expect "a run on another head does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success some-other-app 12:main pull_request jobs 41 "$GATE_JOB:success"
expect "a run whose check suite is not github-actions does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" checks "$WEB_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success"
expect "with the parallel web gate, a web gate check run with no web job does not skip the tests" true HAS_WEB=true PARALLEL_WEB=true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success" \
  run 43 $OWN $GATE_SHA $HEAD failure github-actions 12:main pull_request jobs 43 "$GATE_JOB:failure"
expect "two runs of the caller's pipeline on the head that disagree do not skip the tests" true

# --- the run must be for the merged PR, into the default branch --------------------

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 99:side pull_request jobs 41 "$GATE_JOB:success"
expect "a run for another PR from the same head, into a side branch, does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:side pull_request jobs 41 "$GATE_JOB:success"
expect "a run for the merged PR's number but another base does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions none pull_request jobs 41 "$GATE_JOB:success"
expect "a run with no pull requests, as for a fork's PR, does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 99:side,12:main pull_request jobs 41 "$GATE_JOB:success"
expect "a run that lists the merged PR into the default branch among others skips the tests" false

# --- audit-1's untested paths ---------------------------------------------------------

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request_target jobs 41 "$GATE_JOB:success"
expect "a pull_request_target run does not skip the tests" true

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success"
expect "a workflow_ref from another repository does not skip the tests" true \
  WORKFLOW_REF="BeeSec-UK/other/$OWN@refs/heads/main"
expect "a workflow_ref with no @ref does not skip the tests" true \
  WORKFLOW_REF="BeeSec-UK/app/$OWN"
expect "an empty workflow_ref does not skip the tests" true WORKFLOW_REF=

# --- every failure to read runs the tests --------------------------------------------

fixtures own $GATE_SHA checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request
rm -f "$T/api/jobs-41.json"
expect "a jobs list the token cannot read, as without actions: read, does not skip the tests" true

fixtures checks "$GATE_JOB:success" \
  run 41 $OWN $GATE_SHA $HEAD success github-actions 12:main pull_request jobs 41 "$GATE_JOB:success"
expect "a push run that cannot read its own run does not skip the tests" true

fixtures own $GATE_SHA noruns
rm -f "$T/api/check-runs.json"
expect "a runs list that errors does not skip the tests" true

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
