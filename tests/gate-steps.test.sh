#!/usr/bin/env bash
# Tests for the gate and gate_web jobs of beesec-app.yml (#68, #71, #74).
# A failing suite must not skip the suites after it, so a tests-first commit
# shows every new test red in CI. A broken checkout, secret scan or install
# must still stop the tests, and any red step must still fail the job.
#
#   bash tests/gate-steps.test.sh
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

# Every step allowed after ready, mapped to the condition that chose it on
# main before #68, or None where it had none. The fix wraps it and must not
# change it, so no caller runs a suite it did not. A new step after ready
# has to be added here, guard and all, before this test passes (#71).
KEEP = {
    "gate": {
        "Backend tests (pytest)": "needs.pick.outputs.api == 'true'",
        "Typecheck": "inputs.has_web && !inputs.parallel_web_gate && needs.pick.outputs.web == 'true'",
        "Frontend tests (vitest)": "inputs.has_web && inputs.run_vitest && !inputs.parallel_web_gate && needs.pick.outputs.web == 'true'",
        "Repo-specific gates": "inputs.extra_gate_script != ''",
    },
    "gate_web": {
        "Typecheck": None,
        "Frontend tests (vitest)": "inputs.run_vitest",
    },
}
GUARD = "!cancelled() && steps.ready.outcome == 'success'"

def norm(x):
    return " ".join(str(x).split())

def expected(c):
    # Exact, so no other operator, order or extra clause passes.
    return norm("${{ " + GUARD + (f" && ({c})" if c else "") + " }}")

def is_setup(st):
    n = st.get("name", "")
    return n.startswith("Set up ") or n.startswith("Install ")

def label(st):
    return st.get("name") or st.get("uses") or repr(st)

for j in ("gate", "gate_web"):
    steps = jobs[j]["steps"]
    names = [label(s) for s in steps]
    ready = [i for i, s in enumerate(steps) if s.get("id") == "ready"]
    # 1. A ready step, with no if:, so a failed earlier step skips it.
    check(f"{j}: has one step with id ready", len(ready) == 1, repr(names))
    r = ready[0] if len(ready) == 1 else None
    if r is not None:
        check(f"{j}: ready has no if:", "if" not in steps[r], repr(steps[r].get("if")))
    # 2. Every setup step comes before ready.
    for i, s in enumerate(steps):
        if is_setup(s):
            check(f"{j}: {s['name']} comes before ready", r is not None and i < r, f"step {i}, ready is step {r}")
    # 3. Every step after ready is known, and its if: is exactly the guard
    #    around its suite condition.
    after = steps[r + 1:] if r is not None else []
    seen = {}
    for s in after:
        n = label(s)
        seen[n] = seen.get(n, 0) + 1
        if n not in KEEP[j]:
            check(f"{j}: {n} is a known step after ready", False,
                  "unknown step after ready, add its expected if: to this test")
            continue
        want, got = expected(KEEP[j][n]), norm(s.get("if", ""))
        check(f"{j}: {n} has the exact if:", got == want, f"want {want!r}, got {got!r}")
    for n in KEEP[j]:
        check(f"{j}: {n} appears once after ready", seen.get(n, 0) == 1, f"seen {seen.get(n, 0)} times")
    # 4. A red suite still fails the job: no continue-on-error on any step,
    #    nor on the job.
    for s in steps:
        check(f"{j}: {label(s)} has no continue-on-error", "continue-on-error" not in s, repr(s.get("continue-on-error")))
    check(f"{j}: the job has no continue-on-error", "continue-on-error" not in jobs[j], repr(jobs[j].get("continue-on-error")))
PY

python3 "$T/check.py" "$WF" > "$T/out" 2>&1
rc=$?
cat "$T/out"
fails=$(grep -c '^FAIL\|Error' "$T/out")
# A crash in the checker counts as a failure even if it printed no FAIL line.
[ "$rc" -eq 0 ] || { echo "FAIL  the checker exited $rc"; fails=$((fails + 1)); }

# Self-test (#71, #74). Each probe is a copy of the workflow broken in one way
# that would let a suite run after a failed install, skip after a red suite,
# or pass whatever it finds. Each must be refused on the check it targets,
# not merely on some check. The control is a copy with no change, written
# the same way, and must pass, so a round trip that broke every copy cannot
# make the probes look refused.
python3 - "$WF" "$T" <<'PY' || { echo "FAIL  could not write the self-test copies"; fails=$((fails + 1)); }
import sys, yaml
wf_path, out = sys.argv[1], sys.argv[2]

def load():
    return yaml.safe_load(open(wf_path))

def step(wf, job, name):
    return next(s for s in wf["jobs"][job]["steps"] if s.get("name") == name)

targets = open(f"{out}/targets", "w")

def save(wf, probe, target):
    with open(f"{out}/copy-{probe}.yml", "w") as f:
        yaml.safe_dump(wf, f, sort_keys=False)
    targets.write(f"{probe}\t{target}\n")

PYTEST, VITEST, GATES, SCAN = ("Backend tests (pytest)", "Frontend tests (vitest)",
                               "Repo-specific gates", "Secret scan (gitleaks)")

# The control: no change.
save(load(), "control", "")

# #71. An || after the suite condition, so vitest runs whatever ready says.
wf = load(); s = step(wf, "gate", VITEST)
s["if"] = s["if"].rstrip().removesuffix("}}").rstrip() + " || inputs.run_vitest }}"
save(wf, "or-run-vitest", f"gate: {VITEST} has the exact if:")

# #71. !cancelled() || in place of !cancelled() &&.
wf = load(); s = step(wf, "gate", GATES)
s["if"] = s["if"].replace("!cancelled() &&", "!cancelled() ||", 1)
save(wf, "cancelled-or", f"gate: {GATES} has the exact if:")

# #71. A new step after ready with no if:.
wf = load(); steps = wf["jobs"]["gate"]["steps"]
r = next(i for i, s in enumerate(steps) if s.get("id") == "ready")
steps.insert(r + 1, {"name": "Lint", "run": "npm run lint"})
save(wf, "unguarded-lint", "gate: Lint is a known step after ready")

# #74. Each job turned off.
wf = load(); wf["jobs"]["gate"]["if"] = "false"
save(wf, "gate-job-off", "gate: the job if:")
wf = load(); wf["jobs"]["gate_web"]["if"] = "false"
save(wf, "web-job-off", "gate_web: the job if:")

# #74. The secret scan turned off.
wf = load(); step(wf, "gate", SCAN)["if"] = "false"
save(wf, "scan-off", f"gate: {SCAN} has the exact if:")

# #74. pytest told to pass whatever it finds.
wf = load(); s = step(wf, "gate", PYTEST); s["run"] = s["run"] + " || true"
save(wf, "pytest-true", f"gate: {PYTEST} has the exact run:")

# #74, the reviewer bot on #75. Keys other than run: and if:.
wf = load(); step(wf, "gate", PYTEST)["shell"] = "true {0}"
save(wf, "pytest-shell", f"gate: {PYTEST} changed")
wf = load(); step(wf, "gate", PYTEST).setdefault("env", {})["PYTEST_ADDOPTS"] = "--collect-only"
save(wf, "pytest-env", f"gate: {PYTEST} changed")
wf = load(); step(wf, "gate", VITEST)["working-directory"] = "web/empty"
save(wf, "vitest-wd", f"gate: {VITEST} changed")
wf = load(); step(wf, "gate", SCAN).setdefault("env", {})["GITLEAKS_CONFIG"] = "/dev/null"
save(wf, "scan-env", f"gate: {SCAN} changed")

# #74, the reviewer bot on #75. Job and workflow settings.
wf = load(); wf["jobs"]["gate"]["defaults"] = {"run": {"shell": "true {0}"}}
save(wf, "gate-defaults-shell", "gate: job settings changed")
wf = load(); wf["jobs"]["gate"]["env"] = {"PYTEST_ADDOPTS": "--collect-only"}
save(wf, "gate-env", "gate: job settings changed")
wf = load(); wf["env"] = {"PYTEST_ADDOPTS": "--collect-only"}
save(wf, "workflow-env", "top-level key env not allowed")
wf = load(); wf["defaults"] = {"run": {"shell": "true {0}"}}
save(wf, "workflow-defaults", "top-level key defaults not allowed")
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
  [ "$(grep -c . "$T/targets")" -eq 16 ] || { echo "FAIL  self-test: expected the control and 15 probes"; fails=$((fails + 1)); }
fi

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
