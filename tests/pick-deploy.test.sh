#!/usr/bin/env bash
# Tests for the pick job and the deploy jobs' gate clause in beesec-app.yml
# (#77). pick decides whether the gate runs at all, and the deploy jobs
# decide whether a red or skipped gate may deploy. A change to either has to
# fail here until this test is updated in the same PR, so a reviewer sees it
# twice. tests/gate-steps.test.sh pins the gate jobs themselves.
#
#   bash tests/pick-deploy.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/beesec-app.yml"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

[ -f "$WF" ] || { echo "FAIL  $WF is missing"; exit 1; }

# The checks, as a file, so the self-test below can run them on other copies.
cat > "$T/check.py" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
jobs = wf["jobs"]

def check(name, ok, why=""):
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else ": " + why))

check("the workflow has pick, deploy_frontend and deploy_api",
      all(j in jobs for j in ("pick", "deploy_frontend", "deploy_api")), repr(list(jobs)))
PY

python3 "$T/check.py" "$WF" > "$T/out" 2>&1
rc=$?
cat "$T/out"
fails=$(grep -c '^FAIL\|Error' "$T/out")
# A crash in the checker counts as a failure even if it printed no FAIL line.
[ "$rc" -eq 0 ] || { echo "FAIL  the checker exited $rc"; fails=$((fails + 1)); }

# Self-test. Each probe is a copy of the workflow changed in one way that
# would let the gate be skipped, or a red gate deploy, and must be refused on
# the check it targets. The control is an unchanged copy written the same
# way, and must pass.
python3 - "$WF" "$T" <<'PY' || { echo "FAIL  could not write the self-test copies"; fails=$((fails + 1)); }
import sys, yaml
wf_path, out = sys.argv[1], sys.argv[2]

def load():
    return yaml.safe_load(open(wf_path))

def norm(x):
    return " ".join(str(x).split())

targets = open(f"{out}/targets", "w")

def save(wf, probe, target):
    with open(f"{out}/copy-{probe}.yml", "w") as f:
        yaml.safe_dump(wf, f, sort_keys=False)
    targets.write(f"{probe}\t{target}\n")

GATE = "&& (needs.gate.result == 'success' || (needs.gate.result == 'skipped' && needs.pick.outputs.tests != 'true'))"
GATE_WEB = "&& (needs.gate_web.result == 'success' || needs.gate_web.result == 'skipped')"

def drop(wf, job, clause):
    c = norm(wf["jobs"][job]["if"])
    assert clause in c, (job, clause)
    wf["jobs"][job]["if"] = c.replace(clause, "", 1)

def scope(wf):
    return next(s for s in wf["jobs"]["pick"]["steps"] if s.get("id") == "scope")

save(load(), "control", "")

wf = load(); wf["jobs"]["pick"]["outputs"]["tests"] = "false"
save(wf, "pick-tests-false", "pick: output tests is as pinned")

wf = load(); drop(wf, "deploy_frontend", GATE)
save(wf, "frontend-no-gate", "deploy_frontend: the job if:")
wf = load(); drop(wf, "deploy_api", GATE)
save(wf, "api-no-gate", "deploy_api: the job if:")
wf = load(); drop(wf, "deploy_frontend", GATE_WEB)
save(wf, "frontend-no-gate-web", "deploy_frontend: the job if:")

wf = load(); wf["jobs"]["deploy_api"]["needs"] = [n for n in wf["jobs"]["deploy_api"]["needs"] if n != "gate"]
save(wf, "api-needs-no-gate", "deploy_api: the job needs:")

wf = load(); s = scope(wf); s["run"] = s["run"] + 'echo tests=false >> "$GITHUB_OUTPUT"\n'
save(wf, "scope-step-changed", "pick: step scope changed")

def flip(wf, name):
    d = wf[True]["workflow_call"]["inputs"][name]
    d["default"] = not d["default"]
wf = load(); flip(wf, "trust_pr_gate")
save(wf, "trust-pr-gate-default", "input trust_pr_gate is as pinned")
wf = load(); flip(wf, "path_gates")
save(wf, "path-gates-default", "input path_gates is as pinned")

wf = load(); scope(wf).setdefault("env", {})["SKIP"] = "${{ vars.SKIP_GATE }}"
save(wf, "pick-new-var", "pick: the vars and secrets it references are as pinned")
targets.close()
PY

if [ -f "$T/targets" ]; then
  while IFS=$'\t' read -r probe target; do
    python3 "$T/check.py" "$T/copy-$probe.yml" > "$T/probe.out" 2>&1
    prc=$?
    if [ "$probe" = control ]; then
      if [ "$prc" -eq 0 ] && ! grep -q '^FAIL' "$T/probe.out"; then
        echo "PASS  self-test: the unmutated control passes"
      else
        echo "FAIL  self-test: the unmutated control does not pass:"
        grep '^FAIL' "$T/probe.out" | head -5
        fails=$((fails + 1))
      fi
    elif grep -qF "FAIL  $target" "$T/probe.out"; then
      echo "PASS  self-test: probe $probe is refused on '$target'"
    else
      echo "FAIL  self-test: probe $probe is not refused on '$target'"; fails=$((fails + 1))
    fi
  done < "$T/targets"
  [ "$(grep -c . "$T/targets")" -eq 10 ] || { echo "FAIL  self-test: expected the control and 9 probes"; fails=$((fails + 1)); }
fi

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
