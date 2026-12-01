#!/usr/bin/env bash
# Tests for the test steps of beesec-app.yml's gate and gate_web jobs (#68, #71).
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

# Self-test (#71). Each copy below breaks the guard in a way that would let a
# suite run after a failed install, or skip after a red suite. The checks must
# refuse every one, so weakening them turns this test red.
python3 - "$WF" "$T" <<'PY' || { echo "FAIL  could not write the mutated copies"; fails=$((fails + 1)); }
import sys, yaml
wf_path, out = sys.argv[1], sys.argv[2]

def load():
    return yaml.safe_load(open(wf_path))

def step(wf, job, name):
    return next(s for s in wf["jobs"][job]["steps"] if s.get("name") == name)

def save(wf, probe):
    with open(f"{out}/probe-{probe}.yml", "w") as f:
        yaml.safe_dump(wf, f, sort_keys=False)

# 1. An || after the suite condition, so vitest runs whatever ready says.
wf = load()
s = step(wf, "gate", "Frontend tests (vitest)")
s["if"] = s["if"].rstrip().removesuffix("}}").rstrip() + " || inputs.run_vitest }}"
save(wf, "or-run-vitest")

# 2. !cancelled() || in place of !cancelled() &&, so the gate runs unguarded.
wf = load()
s = step(wf, "gate", "Repo-specific gates")
s["if"] = s["if"].replace("!cancelled() &&", "!cancelled() ||", 1)
save(wf, "cancelled-or")

# 3. A new step after ready with no if:, so a red suite skips it.
wf = load()
steps = wf["jobs"]["gate"]["steps"]
r = next(i for i, s in enumerate(steps) if s.get("id") == "ready")
steps.insert(r + 1, {"name": "Lint", "run": "npm run lint"})
save(wf, "unguarded-lint")
PY
for probe in or-run-vitest cancelled-or unguarded-lint; do
  copy="$T/probe-$probe.yml"
  if [ ! -f "$copy" ]; then
    echo "FAIL  self-test: probe $probe was not written"; fails=$((fails + 1)); continue
  fi
  python3 "$T/check.py" "$copy" > "$T/probe.out" 2>&1
  if grep -q '^FAIL' "$T/probe.out"; then
    echo "PASS  self-test: probe $probe is refused"
  else
    echo "FAIL  self-test: probe $probe is not refused"; fails=$((fails + 1))
  fi
done

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
