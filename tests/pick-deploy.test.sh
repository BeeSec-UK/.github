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

# The job set, exactly and in order (audit-1 on #79). A new job could
# deploy with no gate clause, so adding one has to update this test, and
# then this test or gate-steps.test.sh has to pin its gating.
JOBS = ["pick", "gate", "gate_web", "deploy_frontend", "deploy_api"]
check("the workflow's jobs are exactly as pinned", list(jobs) == JOBS,
      f"want {JOBS!r}, got {list(jobs)!r}")
# Every value below is main's at the time of #77.
PICK_OUTPUTS = {
    'labels': '${{ steps.pick.outputs.labels }}',
    'api': '${{ steps.scope.outputs.api }}',
    'web': '${{ steps.scope.outputs.web }}',
    'tests': '${{ steps.scope.outputs.tests }}',
    'deploy_api': '${{ steps.scope.outputs.deploy_api }}',
    'deploy_web': '${{ steps.scope.outputs.deploy_web }}',
    'infra': '${{ steps.scope.outputs.infra }}',
    'sha': '${{ github.sha }}',
    'ref_sha': '${{ steps.target.outputs.ref_sha }}',
    'ref_run': "${{ inputs.ref != '' }}",
    'tested_tree': '${{ steps.tree.outputs.tested_tree }}',
}
PICK_JOB = '5a43ff38d365da9444af5da305a450372e669133f70b6293d850ed7726cacf82'
# Every step of pick, in order, by id, else name, else uses, with a
# sha256 of the whole step minus name, hashed exactly as parsed.
PICK_STEP = [
    ('target', '493d6a3920166462d08ca2cf264b24d08269a00a5d1ee716d4e4f41395b1456e'),
    ('tree', '05514fcb5127645c98ffc41c5177f546f65de9722d90a9b1cb9ca872470dc1fa'),
    ('status-token', '2c9952373298974a7d6cafcffd18bdb0a0de05e20abcc21911e482d54362f5d9'),
    ('pick', 'ea485f7e9aeaf4a02ce7dd2d4dcf4beaa7950c88c8627a6726902a3f7a04a0a7'),
    ('scope', '17a3106ffaf80fd7144c09a91b58681f805c6752d835ad8b76e4b1bc92b51ef5'),
    ('Reclaim the workspace from a root-owned build', '68857b5e4ee82a2940665dd3ce6df1c9e18f31a3589fea19bbd1121df2a17c8e'),
    ('actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1', 'e908cd48bf49a9c692739d8de03e4e11f9d465b3adb23f997a7c427c12315717'),
    ('Secret scan (gitleaks), because the gate is skipped', 'db1eca49938c11a4d5aafc4bef2ca7b15f92ae461ddbc867e484681841b76918'),
    ('gitleaks_pr', '8d4c8ae550599726ba437106decff3f17d068e75fb28442e7d5ec90b3d827ab4'),
    ('scrub', 'eb5e6534e858ede96b8e1c8ca98cb2c7c998dc05ae180cd55b209dae216c23ec'),
]
# Every input pick or a deploy job's if: reads, as defined minus its description.
PICK_INPUTS = {
    'deploy_api': {'type': 'boolean', 'default': True},
    'deploy_swa': {'type': 'boolean', 'default': True},
    'has_web': {'type': 'boolean', 'default': True},
    'iac_params_file': {'type': 'string', 'default': ''},
    'parallel_web_gate': {'type': 'boolean', 'default': False},
    'path_gates': {'type': 'boolean', 'default': False},
    'prefer_runner': {'type': 'string', 'default': ''},
    'ref': {'type': 'string', 'default': ''},
    'runner': {'type': 'string', 'default': '["beesec-dev"]'},
    'security_checks': {'type': 'boolean', 'default': False},
    'security_enforce': {'type': 'boolean', 'default': False},
    'swa_paths': {'type': 'string', 'default': ''},
    'trust_pr_gate': {'type': 'boolean', 'default': False},
}
# The vars and secrets pick references. Their values live in each
# caller's settings, which a test here cannot read, so only the names are pinned.
PICK_REFS = ['secrets.CLIENT_SCRUB_KEY', 'secrets.CLIENT_SCRUB_PATTERNS', 'secrets.GITHUB_TOKEN', 'secrets.RUNNER_STATUS_APP_KEY', 'vars.RUNNER_STATUS_APP_ID']
DEPLOY = {
    'deploy_frontend': {"if": "always() && (needs.gate.result == 'success' || (needs.gate.result == 'skipped' && needs.pick.outputs.tests != 'true')) && (needs.gate_web.result == 'success' || needs.gate_web.result == 'skipped') && needs.pick.outputs.deploy_web == 'true' && inputs.deploy_swa && (github.event_name == 'push' || github.event_name == 'workflow_dispatch') && github.ref == 'refs/heads/main'", "needs": ['pick', 'gate', 'gate_web']},
    'deploy_api': {"if": "always() && (needs.gate.result == 'success' || (needs.gate.result == 'skipped' && needs.pick.outputs.tests != 'true')) && (needs.gate_web.result == 'success' || needs.gate_web.result == 'skipped') && needs.pick.outputs.deploy_api == 'true' && inputs.deploy_api && (github.event_name == 'push' || github.event_name == 'workflow_dispatch') && github.ref == 'refs/heads/main'", "needs": ['pick', 'gate', 'gate_web']},
}

import hashlib, json, re

def digest(obj):
    # Exact, as parsed: no whitespace normalisation, as in gate-steps.test.sh.
    return hashlib.sha256(json.dumps(obj, sort_keys=True, ensure_ascii=False).encode()).hexdigest()

def check2(ok, passed, failed, why=""):
    print(("PASS  " + passed) if ok else ("FAIL  " + failed + (": " + why if why else "")))

def norm(x):
    return " ".join(str(x).split())

def label(s):
    return s.get("id") or s.get("name") or s.get("uses") or repr(s)

pick = jobs["pick"]

# 1. pick's outputs, each as exact text, and no other.
outs = pick.get("outputs") or {}
for k in sorted(set(outs) | set(PICK_OUTPUTS)):
    check(f"pick: output {k} is as pinned", outs.get(k) == PICK_OUTPUTS.get(k),
          f"want {PICK_OUTPUTS.get(k)!r}, got {outs.get(k)!r}")

# 2. pick's own settings, by hash, and no if:, needs:, env: or defaults:.
check2(digest({k: v for k, v in pick.items() if k not in ("steps", "name")}) == PICK_JOB,
       "pick: job settings match their hash", "pick: job settings changed",
       "update PICK_JOB in this test if the change is meant")
extra = [k for k in ("if", "needs", "env", "defaults") if k in pick]
check("pick: has no if:, needs:, env: or defaults:", not extra, repr(extra))

# 3. Every step of pick, in order, each by hash.
steps = pick.get("steps") or []
check("pick: the steps are as listed", [label(s) for s in steps] == [n for n, _ in PICK_STEP],
      f"want {[n for n, _ in PICK_STEP]!r}, got {[label(s) for s in steps]!r}")
want = dict(PICK_STEP)
for s in steps:
    n = label(s)
    check2(digest({k: v for k, v in s.items() if k != "name"}) == want.get(n),
           f"pick: step {n} matches its hash", f"pick: step {n} changed",
           "update its hash in PICK_STEP in this test if the change is meant")

# 4. Each input pick or a deploy if: reads, as pinned, and no other.
defined = (wf.get(True) or {}).get("workflow_call", {}).get("inputs", {}) or {}
read = set(re.findall(r"inputs\.([A-Za-z0-9_]+)", json.dumps(pick)))
for j in DEPLOY:
    read |= set(re.findall(r"inputs\.([A-Za-z0-9_]+)", str(jobs.get(j, {}).get("if", ""))))
for n in sorted(read | set(PICK_INPUTS)):
    got = {k: v for k, v in (defined.get(n) or {}).items() if k != "description"}
    check(f"input {n} is as pinned", n in PICK_INPUTS and n in read and got == PICK_INPUTS[n],
          f"want {PICK_INPUTS.get(n)!r}, got {got!r}, read: {n in read}")

# 5. The vars and secrets pick references, by name.
refs = sorted(set(re.findall(r"\b((?:vars|secrets)\.[A-Za-z0-9_]+)", json.dumps(pick))))
check("pick: the vars and secrets it references are as pinned", refs == PICK_REFS,
      f"want {PICK_REFS!r}, got {refs!r}")

# 6. Each deploy job's exact if: and needs:. Their steps are out of scope.
for j, d in DEPLOY.items():
    job = jobs.get(j, {})
    check(f"{j}: the job if:", norm(job.get("if", "")) == d["if"], f"want {d['if']!r}, got {norm(job.get('if', ''))!r}")
    check(f"{j}: the job needs:", job.get("needs") == d["needs"], f"want {d['needs']!r}, got {job.get('needs')!r}")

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

# audit-1 on #79. A new job that deploys with no gate clause at all.
wf = load()
wf["jobs"]["deploy_other"] = {"needs": ["pick"], "runs-on": "ubuntu-latest",
                              "steps": [{"run": "echo deploying"}]}
save(wf, "new-deploy-job", "the workflow's jobs are exactly as pinned")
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
  [ "$(grep -c . "$T/targets")" -eq 11 ] || { echo "FAIL  self-test: expected the control and 10 probes"; fails=$((fails + 1)); }
fi

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
