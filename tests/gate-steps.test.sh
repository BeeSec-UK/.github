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
    #    nor on the job. The security steps use it during shadow (decision C),
    #    with the exact expression below, and only in gate.
    SHADOW_COE = "${{ !inputs.security_enforce }}"
    SHADOW_STEPS = {"Secret scan of the PR's commits (gitleaks)", "Client-data scrub", "Dependencies and licences (OSV-Scanner)", "Python security lint (Ruff)", "IaC policy, the factory version the caller deploys", "IaC policy (factory plan, app-stack-v1.8.3)", "IaC policy (factory plan, app-stack-v1.8.4)", "IaC policy (factory plan, app-stack-v1.10.1)", "IaC policy (factory plan, app-stack-v1.12.3)", "IaC policy (factory plan, app-stack-v1.13.0)"}
    for s in steps:
        n = label(s)
        coe = s.get("continue-on-error")
        if j == "gate" and n in SHADOW_STEPS:
            check(f"{j}: {n} has continue-on-error: {SHADOW_COE!r}", coe == SHADOW_COE, repr(coe))
        else:
            check(f"{j}: {n} has no continue-on-error", coe is None, repr(coe))
    check(f"{j}: the job has no continue-on-error", "continue-on-error" not in jobs[j], repr(jobs[j].get("continue-on-error")))

# --- #74: pin the rest of the gate. Every value below is main's at the time
# of #74. A change to any of them fails here until the table is updated in
# the same PR, so a reviewer sees the gate's change twice.
import hashlib, json

def digest(obj):
    # Exact, as parsed: no whitespace normalisation, because turning a
    # newline in a script into a space changes what the shell runs.
    return hashlib.sha256(json.dumps(obj, sort_keys=True, ensure_ascii=False).encode()).hexdigest()

def check2(ok, passed, failed, why=""):
    print(("PASS  " + passed) if ok else ("FAIL  " + failed + (": " + why if why else "")))

# 5. Only name, on and jobs at the top of the workflow. PyYAML reads the key
#    on as the boolean True, as tests/pr-tests.test.sh also allows.
TOP = ("name", True, "jobs")
extra = [k for k in wf if k not in TOP]
for k in extra:
    check2(False, "", f"top-level key {k} not allowed", "a top-level env: or defaults: reaches every step")
if not extra:
    check2(True, "the workflow has only name, on and jobs at the top", "")

JOB_IF = {
    'gate': "needs.pick.outputs.tests == 'true'",
    'gate_web': "inputs.has_web && inputs.parallel_web_gate && needs.pick.outputs.tests == 'true' && needs.pick.outputs.web == 'true'",
}
# Re-pinned for orchestrator#190: timeout-minutes reads gate_timeout_minutes.
# And again for nectar#792: the most that it takes is 90, and was 60.
JOB = {
    'gate': 'c26e2f4e33d29867345b618ddb319f8fafc092bacef5a6eacc8b7de91fd7110b',
    'gate_web': '1bcccfd7d6d2578c009f9719790b200dd56e45b36a7519341f3fae4f84e0a9b1',
}
# Every step before ready, in order, with its exact if:, or None for none.
BEFORE = {
    'gate': [
        ('Reclaim the workspace from a root-owned build', None),
        ('actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1', None),
        ('Secret scan (gitleaks)', None),
        ("Secret scan of the PR's commits (gitleaks)", "inputs.security_checks && github.event_name == 'pull_request'"),
        ('Client-data scrub', 'inputs.security_checks'),
        ('Dependencies and licences (OSV-Scanner)', 'inputs.security_checks'),
        ('IaC policy, the factory version the caller deploys', "inputs.security_checks && inputs.iac_params_file != '' && github.event_name == 'pull_request' && github.base_ref == 'main' && needs.pick.outputs.infra == 'true'"),
        ('IaC policy (factory plan, app-stack-v1.8.3)', "steps.iac_version.outputs.tag == 'app-stack-v1.8.3'"),
        ('IaC policy (factory plan, app-stack-v1.8.4)', "steps.iac_version.outputs.tag == 'app-stack-v1.8.4'"),
        ('IaC policy (factory plan, app-stack-v1.10.1)', "steps.iac_version.outputs.tag == 'app-stack-v1.10.1'"),
        ('IaC policy (factory plan, app-stack-v1.12.3)', "steps.iac_version.outputs.tag == 'app-stack-v1.12.3'"),
        ('IaC policy (factory plan, app-stack-v1.13.0)', "steps.iac_version.outputs.tag == 'app-stack-v1.13.0'"),
        ('Python security lint (Ruff)', 'inputs.security_checks'),
        ('Install system packages', "inputs.apt_packages != '' && (needs.pick.outputs.api == 'true' || inputs.extra_gate_script != '')"),
        ('Set up Python', "needs.pick.outputs.api == 'true' || inputs.extra_gate_script != ''"),
        ('Install API dependencies', "needs.pick.outputs.api == 'true' || inputs.extra_gate_script != ''"),
        ('Set up Node', "inputs.has_web && !inputs.parallel_web_gate && (needs.pick.outputs.web == 'true' || inputs.extra_gate_script != '')"),
        ('Install web dependencies', "inputs.has_web && !inputs.parallel_web_gate && (needs.pick.outputs.web == 'true' || inputs.extra_gate_script != '')"),
    ],
    'gate_web': [
        ('Reclaim the workspace from a root-owned build', None),
        ('actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1', None),
        ('Set up Node', None),
        ('Install web dependencies', None),
        # nectar#792: the gate's two Python steps, off unless a caller asks.
        ('Set up Python', 'inputs.web_gate_python'),
        ('Install API dependencies', 'inputs.web_gate_python'),
    ],
}
# The exact run: of each test step after ready.
RUN = {
    'gate': {
        'Backend tests (pytest)': 'python -m pytest ${{ inputs.pytest_args }}',
        'Typecheck': '${{ inputs.typecheck_command }}',
        'Frontend tests (vitest)': '${{ inputs.vitest_command }}',
        'Repo-specific gates': '${{ inputs.extra_gate_script }}',
    },
    'gate_web': {
        'Typecheck': '${{ inputs.typecheck_command }}',
        'Frontend tests (vitest)': '${{ inputs.vitest_command }}',
    },
}
# A sha256 of every step, minus name, over every key.
STEP = {
    'gate': {
        'Reclaim the workspace from a root-owned build': '12e1d1b284575168c64f7e105074c788f22e029bce1ec1fa5427e17f2dfc098d',
        'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1': 'aad3e3743cce7439d3f498fb57610d944429f643b1cb850383cb8b0b68e282c3',
        'Secret scan (gitleaks)': 'b576e4ec46470c0a4c62b46b372613f0f2cae0dae671ae5e38e03a71f345b00a',
        "Secret scan of the PR's commits (gitleaks)": '2a0178fe0abe246a4485f28eb3006c70430e96614b8126acaea924696d3b434e',
        'Client-data scrub': '3df8ee6ffcc6905f056ca6288b1ce65fd5b8f8d8553c77bf8b01abebe69f6087',
        'Dependencies and licences (OSV-Scanner)': '3bd6344d06be9c98b19c25655fdfb2d660a43778c9c4a90563520ec5e939f2e6',
        'IaC policy, the factory version the caller deploys': 'e74050e351755f6c1f34ffcea2616bb5beae425586a5aa692f9e0132da244352',
        'IaC policy (factory plan, app-stack-v1.8.3)': '31594a99a6e247011b57557efde9a6910ef3d433bf163d7d85871e1a94078d66',
        'IaC policy (factory plan, app-stack-v1.8.4)': '1d164f2eed893eb5d979081eea8cc4d794b91c88d29436826eac5ef5db0b506b',
        'IaC policy (factory plan, app-stack-v1.10.1)': '717e4e3a698f5a6828392c03b02956dea4bf6a24042e487aa7887674ffff9a12',
        'IaC policy (factory plan, app-stack-v1.12.3)': '99a978c669449d9ee37f38bd9f40c8493befd44d3982271f693b139355c1ade7',
        'IaC policy (factory plan, app-stack-v1.13.0)': '88c094b8a9ef4d5f85edc273c8ca8e1b5a250d5ccd72f7afa45ff430b0d45a92',
        'Python security lint (Ruff)': '047dc76cc57f80969a850f3a95dc14530dd94e4bf43833896f6d2ecfdbdfd835',
        'Install system packages': 'd79a27d1f496f875a227842a5b8967659cf4aa04aa7e6e3524a46ea2ed35b65a',
        'Set up Python': 'c837a3ce54efcf86bd3476183de8806df25cfe735d21595fdc7f20ec78ff5767',
        'Install API dependencies': '2116edbdee5f108012b0d630a19f4afeecf71f30babb971cce2d032d503249fb',
        'Set up Node': 'a03ebae2abf0d1430f92fc9455eaa63e9056f93132b9c74f258501d8bc9422f1',
        'Install web dependencies': 'bbc196c205cdc6529d0ad886b8a99dc3bfdec01680ddf38518b6deb41fbcbb36',
        'Gate setup done': 'b84fa35ed2077252138ac1fa5760df7dab8c45f27da847bd691f61edf7e00b9a',
        'Backend tests (pytest)': '90922aa11c7e15cf16a9ea08f7fbe28b270329e9d0e47b0f9858e0e4e32abf91',
        'Typecheck': 'ffc63ffdf4a20bcb7984efcb4a0e1560112ac0a4467ef232ba80154b66e51752',
        'Frontend tests (vitest)': '76f76cc67aeaf861cf462f85982a1740bbcb922e13c05ef8a2f5ff4f231d2a2c',
        'Repo-specific gates': 'b5841670b89b3924a40b846a7f748120998cf3c8ce845caea22e50ed997088b5',
    },
    'gate_web': {
        'Reclaim the workspace from a root-owned build': '12e1d1b284575168c64f7e105074c788f22e029bce1ec1fa5427e17f2dfc098d',
        'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1': 'aad3e3743cce7439d3f498fb57610d944429f643b1cb850383cb8b0b68e282c3',
        'Set up Node': 'cb32ae87ed92f883865db98c99392c59e922862b1ffd6a040259dbd6c20c62d6',
        'Install web dependencies': '11ffc42192bd0d0d879954267d4b0a4584ee9d64720ca9dbfb7e57fcf9befa0c',
        'Set up Python': '3b26e3a401b9525dab76ccbec10997cf3ba3fcd38b01047dd3c04ef75ebad648',
        'Install API dependencies': 'a78b455bbd061852abed0dfa812ea149ea1828c77c705d58e9417e1d3336144c',
        'Gate setup done': 'b84fa35ed2077252138ac1fa5760df7dab8c45f27da847bd691f61edf7e00b9a',
        'Typecheck': 'ea3a2ffd57328e49b5a926dda41fe623081bab55e4872150e9a4ed656b8f6cc0',
        'Frontend tests (vitest)': '2bbc3ddc88c6760de2f2af0789ec3e221ddceb15b7a759bbd1f8c684cd86745f',
    },
}

for j in ("gate", "gate_web"):
    job = jobs[j]
    steps = job["steps"]
    # 6. The job's own if:, readable, and every other job setting by hash.
    check(f"{j}: the job if:", norm(job.get("if", "")) == norm(JOB_IF[j]),
          f"want {JOB_IF[j]!r}, got {job.get('if')!r}")
    check2(digest({k: v for k, v in job.items() if k not in ("steps", "name")}) == JOB[j],
           f"{j}: job settings match their hash",
           f"{j}: job settings changed",
           "a job-level env:, defaults: or other key reaches every step; update JOB in this test if the change is meant")
    # 7. The steps before ready, in order, each with its exact if:.
    r = next((i for i, s in enumerate(steps) if s.get("id") == "ready"), None)
    before = steps[:r] if r is not None else steps
    check(f"{j}: the steps before ready are as listed",
          [label(s) for s in before] == [n for n, _ in BEFORE[j]],
          f"want {[n for n, _ in BEFORE[j]]!r}, got {[label(s) for s in before]!r}")
    for s in before:
        want = dict(BEFORE[j]).get(label(s), "<unknown>")
        got = s.get("if")
        check(f"{j}: {label(s)} has the exact if:",
              (got is None and want is None) or (got is not None and want not in (None, "<unknown>") and norm(got) == norm(want)),
              f"want {want!r}, got {got!r}")
    # 8. Each test step's run:, readable.
    for s in (steps[r + 1:] if r is not None else []):
        if label(s) in RUN[j]:
            check(f"{j}: {label(s)} has the exact run:", s.get("run") == RUN[j][label(s)],
                  f"want {RUN[j][label(s)]!r}, got {s.get('run')!r}")
    # 9. Every step, whole, by hash.
    for s in steps:
        n = label(s)
        check2(digest({k: v for k, v in s.items() if k != "name"}) == STEP[j].get(n),
               f"{j}: {n} matches its hash",
               f"{j}: {n} changed",
               "update its hash in STEP in this test if the change is meant")
# Every input a gate or gate_web job reads, as defined on main minus its
# description. A default flows into a step's run: or if:, so changing one
# changes what the gate runs with no step changing (audit-1 on #76).
INPUTS = {
    'apt_packages': {'type': 'string', 'default': ''},
    'extra_gate_script': {'type': 'string', 'default': ''},
    'extra_pip': {'type': 'string', 'default': 'pytest'},
    'gate_timeout_minutes': {'type': 'number', 'default': 30},
    'has_web': {'type': 'boolean', 'default': True},
    'iac_params_file': {'type': 'string', 'default': ''},
    'iac_subscription_id': {'type': 'string', 'default': ''},
    'iac_subscription_name': {'type': 'string', 'default': ''},
    'node_version': {'type': 'string', 'default': '20'},
    'npm_install_command': {'type': 'string', 'default': 'npm ci'},
    'parallel_web_gate': {'type': 'boolean', 'default': False},
    'pytest_args': {'type': 'string', 'default': '-q'},
    'pytest_workdir': {'type': 'string', 'default': 'api'},
    'python_version': {'type': 'string', 'default': '3.11'},
    'ref': {'type': 'string', 'default': ''},
    'requirements_path': {'type': 'string', 'default': 'api/requirements.txt'},
    'run_vitest': {'type': 'boolean', 'default': True},
    'security_checks': {'type': 'boolean', 'default': False},
    'security_enforce': {'type': 'boolean', 'default': False},
    'typecheck_command': {'type': 'string', 'default': 'npx tsc -b'},
    'vitest_command': {'type': 'string', 'default': 'npx vitest run'},
    'web_gate_python': {'type': 'boolean', 'default': False},
}

# 10. Each input the gate reads is as pinned, and the gate reads no other.
import re
defined = (wf.get(True) or {}).get("workflow_call", {}).get("inputs", {}) or {}
read = set()
for j in ("gate", "gate_web"):
    read |= set(re.findall(r"inputs\.([A-Za-z0-9_]+)", json.dumps(jobs[j])))
for n in sorted(read | set(INPUTS)):
    got = {k: v for k, v in (defined.get(n) or {}).items() if k != "description"}
    check(f"input {n} is as pinned", n in INPUTS and n in read and got == INPUTS[n],
          f"want {INPUTS.get(n)!r}, got {got!r}, read by the gate: {n in read}")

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
SCRUB = "Client-data scrub"
SCAN_PR = "Secret scan of the PR's commits (gitleaks)"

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
# #74, audit-1 on #76. An input's default flows into a step's run: or if:,
# so a changed default changes what the gate runs with no step changing.
def default(wf, name, value):
    wf[True]["workflow_call"]["inputs"][name]["default"] = value
wf = load(); default(wf, "pytest_args", "--collect-only")
save(wf, "input-pytest-args", "input pytest_args is as pinned")
wf = load(); default(wf, "typecheck_command", "true")
save(wf, "input-typecheck-command", "input typecheck_command is as pinned")
wf = load(); default(wf, "run_vitest", False)
save(wf, "input-run-vitest", "input run_vitest is as pinned")
wf = load(); default(wf, "vitest_command", "true")
save(wf, "input-vitest-command", "input vitest_command is as pinned")
# #35. The scrub's shadow guard removed.
wf = load(); del step(wf, "gate", SCRUB)["continue-on-error"]
save(wf, "scrub-no-coe", f"gate: {SCRUB} changed")
# #35. The scrub's if: widened.
wf = load(); step(wf, "gate", SCRUB)["if"] = "true"
save(wf, "scrub-if-true", f"gate: {SCRUB} has the exact if:")
# #36. The PR gitleaks step's shadow guard removed.
wf = load(); del step(wf, "gate", SCAN_PR)["continue-on-error"]
save(wf, "scan-pr-no-coe", f"gate: {SCAN_PR} changed")
# #35. security_checks defaults to on.
wf = load(); default(wf, "security_checks", True)
save(wf, "input-security-checks", "input security_checks is as pinned")
# nectar#792. web_gate_python defaults to on, so every parallel_web_gate
# caller would install Python in its web job.
wf = load(); default(wf, "web_gate_python", True)
save(wf, "input-web-gate-python", "input web_gate_python is as pinned")
# nectar#792. The web job's Python steps run whatever the caller asked.
wf = load(); del step(wf, "gate_web", "Set up Python")["if"]
save(wf, "web-python-always", "gate_web: Set up Python has the exact if:")
wf = load(); del step(wf, "gate_web", "Install API dependencies")["if"]
save(wf, "web-install-always", "gate_web: Install API dependencies has the exact if:")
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
  [ "$(grep -c . "$T/targets")" -eq 27 ] || { echo "FAIL  self-test: expected the control and 26 probes"; fails=$((fails + 1)); }
fi

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
