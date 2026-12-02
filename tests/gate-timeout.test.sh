#!/usr/bin/env bash
# The gate jobs' timeout is a caller input, default 30 minutes (orchestrator#190).
# A cold self-hosted slot spends most of a fixed 15 minutes on setup, so a
# whole suite could lose every run. The cap stays, because it is what stops a
# hang costing six hours, so it must be a bounded number and never unset.
#
#   bash tests/gate-timeout.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/beesec-app.yml"
[ -f "$WF" ] || { echo "FAIL  $WF is missing"; exit 1; }

python3 - "$WF" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
on = wf.get("on", wf.get(True))
inputs = on["workflow_call"]["inputs"]
jobs = wf["jobs"]
bad = 0

def check(name, ok, why=""):
    global bad
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else ": " + why))
    bad += 0 if ok else 1

inp = inputs.get("gate_timeout_minutes")
check("gate_timeout_minutes is an input", inp is not None, "no such input")
if inp is not None:
    check("it is a number", inp.get("type") == "number", f"type {inp.get('type')!r}")
    check("its default is 30", inp.get("default") == 30, f"default {inp.get('default')!r}")

# The clamp lives in the expression itself (audit-1, .github#85 F1): a caller
# value outside 5 to 60 gets 30, so no input can unbound the cap or zero it.
# Pinned exactly, so dropping or loosening the clamp later fails here.
CLAMPED = ("${{ (inputs.gate_timeout_minutes >= 5 && inputs.gate_timeout_minutes <= 60)"
           " && inputs.gate_timeout_minutes || 30 }}")
for job in ("gate", "gate_web"):
    t = jobs[job].get("timeout-minutes")
    check(f"{job} takes its timeout from the input, clamped to 5..60 with 30 outside",
          t == CLAMPED, f"timeout-minutes {t!r}")

for job in ("deploy_frontend", "deploy_api"):
    check(f"{job} keeps its own fixed cap", jobs[job].get("timeout-minutes") == 15,
          f"timeout-minutes {jobs[job].get('timeout-minutes')!r}")

sys.exit(1 if bad else 0)
PY
