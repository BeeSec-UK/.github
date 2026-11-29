#!/usr/bin/env bash
# Tests for #53: a caller that pins the shared workflows to a commit runs
# exactly that commit. So nothing in .github/workflows/ may fetch from a
# moving ref while it runs, and every action it calls is named by commit.
# Checks are numbered as in docs/remediation/issue-53.md. Each work package
# adds the ones it closes.
#
#   bash tests/pin.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT="$HERE/.."

python3 -I - "$ROOT" <<'PY'
import os, re, sys, yaml

root = sys.argv[1]
wfdir = os.path.join(root, ".github", "workflows")
fails = 0

def check(name, ok, why=""):
    global fails
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else ": " + why))
    if not ok:
        fails += 1

SHA = re.compile(r"^[0-9a-f]{40}$")
wfs = sorted(f for f in os.listdir(wfdir) if f.endswith((".yml", ".yaml")))

def steps_of(wf):
    for jname, job in (wf.get("jobs") or {}).items():
        if "uses" in job:
            yield jname, {"uses": job["uses"]}
        for st in job.get("steps") or []:
            yield jname, st

# A URL that names a branch rather than a commit.
RAW = re.compile(r"raw\.githubusercontent\.com/[^/\s]+/[^/\s]+/([^/\s]+)/")
HEADS = re.compile(r"https?://\S*refs/heads/")

def moving_fetches(wf):
    # 3. Nothing fetched from a branch at run time. Read from parsed values,
    # so comments are not read, and `if:` comparisons are not fetches.
    bad = []
    for j, st in steps_of(wf):
        u = str(st.get("uses", ""))
        if u and not u.startswith("./") and "@" in u and not SHA.match(u.rpartition("@")[2]):
            bad.append(f"{j}: uses {u}")
        ref = (st.get("with") or {}).get("ref")
        if isinstance(ref, str) and ref.strip() and "${{" not in ref and not SHA.match(ref.strip()):
            bad.append(f"{j}: with ref {ref}")
        run = str(st.get("run", ""))
        for m in RAW.finditer(run):
            if not SHA.match(m.group(1)):
                bad.append(f"{j}: run fetches {m.group(0)}")
        if HEADS.search(run):
            bad.append(f"{j}: run fetches a refs/heads URL")
    return bad

def unpinned_actions(wf, text, f):
    # 4. Every uses: is local or a 40-hex commit with a # comment. Read from
    # the raw lines, because the comment is not in the parsed YAML.
    bad = []
    for n, line in enumerate(text.splitlines(), 1):
        m = re.match(r"^\s*(?:-\s+)?uses:\s*(\S+)(.*)$", line)
        if not m:
            continue
        u, rest = m.group(1), m.group(2)
        if u.startswith("./"):
            continue
        if not (SHA.match(u.rpartition("@")[2]) and re.match(r"^\s+#\s*\S", rest)):
            bad.append(f"{f}:{n} {u}")
    return bad

# 7. No run: script installs a Python package by name at whatever version is
# latest: no `pip install --upgrade pip`, and no bare package name unless the
# install is --require-hashes. A caller's own `-r <file>` and an expression
# the caller passes are the caller's (#55 security pass, L3).
PIP_ARG = {"-r", "--requirement", "-c", "--constraint", "-t", "--target", "--platform",
           "--implementation", "--python-version", "--only-binary", "--no-binary",
           "-i", "--index-url", "--extra-index-url", "--abi", "--root", "--prefix"}
def unpinned_pip(wf):
    bad = []
    for j, st in steps_of(wf):
        run = str(st.get("run", "")).replace("\\\n", " ")
        run = re.sub(r"\$\{\{.*?\}\}", "EXPR", run)
        for cmd in re.split(r"[\n;|&]+", run):
            m = re.search(r"\bpip3?\s+install\b(.*)", cmd)
            if not m:
                continue
            toks, names, skip = m.group(1).split(), [], False
            for t in toks:
                if skip:
                    skip = False
                    continue
                if t in PIP_ARG:
                    skip = True
                elif t.startswith("-") or t == "EXPR" or t.startswith("2>") or t.startswith(">"):
                    continue
                else:
                    names.append(t)
            if names and "--require-hashes" not in toks:
                bad.append(f"{j}: pip installs {' '.join(names)} unpinned")
    return bad

for f in wfs:
    path = os.path.join(wfdir, f)
    text = open(path).read()
    wf = yaml.safe_load(text)
    bad = moving_fetches(wf)
    check(f"3 {f}: nothing is fetched from a branch at run time", not bad, "; ".join(bad))
    bad = unpinned_actions(wf, text, f)
    check(f"4 {f}: every action is named by commit with its tag as a comment", not bad, "; ".join(bad))
    bad = unpinned_pip(wf)
    check(f"7 {f}: no Python package is installed at whatever version is latest", not bad, "; ".join(bad))

# The checks hold against the forms that got past them (#55 security pass,
# L1 and L2). Each probe is a minimal workflow that must be caught.
def probe(name, kind, y):
    wf = yaml.safe_load(y)
    got = moving_fetches(wf) if kind == 3 else unpinned_actions(wf, y, "probe.yml")
    check(f"{kind} probe: {name} is caught", bool(got), "passed unflagged")
S40 = "a" * 40
probe("a docker:// step as a flow mapping", 4,
      'jobs:\n  j:\n    steps:\n      - {uses: "docker://alpine:3"}\n')
probe("a docker:// step written 'uses :'", 4,
      "jobs:\n  j:\n    steps:\n      - uses : docker://alpine:3\n")
probe("a docker:// step on a moving tag", 4,
      "jobs:\n  j:\n    steps:\n      - uses: docker://alpine:3 # 3\n")
probe("a checkout of another repository with no ref", 3,
      f"jobs:\n  j:\n    steps:\n      - uses: actions/checkout@{S40} # v4\n        with:\n          repository: BeeSec-UK/.github\n")
probe("a ref written as an expression holding a literal", 3,
      f"jobs:\n  j:\n    steps:\n      - uses: actions/checkout@{S40} # v4\n        with:\n          repository: BeeSec-UK/.github\n          ref: ${{{{ 'main' }}}}\n")
probe("a contents API fetch at ?ref=main", 3,
      "jobs:\n  j:\n    steps:\n      - run: curl -sS https://api.github.com/repos/BeeSec-UK/.github/contents/x.sh?ref=main\n")
probe("a git clone of a GitHub repository", 3,
      "jobs:\n  j:\n    steps:\n      - run: git clone https://github.com/BeeSec-UK/.github\n")
# And what must still pass.
ok_wf = f"jobs:\n  j:\n    steps:\n      - uses: actions/checkout@{S40} # v4\n        with:\n          repository: BeeSec-UK/.github\n          ref: {S40}\n      - uses: docker://alpine@sha256:{'b' * 64} # 3.20\n"
check("3 probe: a checkout of another repository at a commit passes", not moving_fetches(yaml.safe_load(ok_wf)), "; ".join(moving_fetches(yaml.safe_load(ok_wf))))
check("4 probe: a docker:// step pinned by digest passes", not unpinned_actions(yaml.safe_load(ok_wf), ok_wf, "probe.yml"), "; ".join(unpinned_actions(yaml.safe_load(ok_wf), ok_wf, "probe.yml")))
for name, y, want_bad in [
        ("pip install --upgrade pip", "jobs:\n  j:\n    steps:\n      - run: python -m pip install --upgrade pip\n", True),
        ("a bare pyyaml install", "jobs:\n  j:\n    steps:\n      - run: python3 -m pip install --quiet --break-system-packages pyyaml\n", True),
        ("a caller's -r file and extra input", "jobs:\n  j:\n    steps:\n      - run: pip install -r ${{ inputs.r }} ${{ inputs.extra }}\n", False),
        ("a hashed install", "jobs:\n  j:\n    steps:\n      - run: pip install --require-hashes pyyaml==6.0.2 --hash=sha256:x\n", False)]:
    got = unpinned_pip(yaml.safe_load(y))
    check(f"7 probe: {name} is {'caught' if want_bad else 'allowed'}", bool(got) == want_bad, "; ".join(got) or "passed unflagged")

# 5. The gitleaks config travels in the workflow, byte-for-byte .gitleaks.toml.
want = open(os.path.join(root, ".gitleaks.toml")).read()
# Actions expands ${{ }} in run: before the shell sees the heredoc, so the
# text compared here would not be what runs (#55 security pass, info 7).
check("5 .gitleaks.toml holds no ${{ expression", "${{" not in want, "it does")
app = yaml.safe_load(open(os.path.join(wfdir, "beesec-app.yml")))
found = 0
for j, st in steps_of(app):
    if "gitleaks" not in str(st.get("name", "")).lower():
        continue
    found += 1
    run = str(st.get("run", ""))
    m = re.search(r"<<'GITLEAKS_TOML'\n(.*?\n)GITLEAKS_TOML\n", run, re.S)
    check(f"5 {j}: the gitleaks step writes .gitleaks.toml from a quoted heredoc", bool(m), "no <<'GITLEAKS_TOML' heredoc")
    if m:
        check(f"5 {j}: its heredoc is byte-for-byte .gitleaks.toml", m.group(1) == want, "differs from .gitleaks.toml")
check("5 beesec-app.yml has both gitleaks steps", found == 2, f"found {found}")

# 6. Dependabot proposes bumps to these pins as pull requests here.
dp = os.path.join(root, ".github", "dependabot.yml")
ok, why = False, "missing"
if os.path.exists(dp):
    try:
        d = yaml.safe_load(open(dp)) or {}
        ups = d.get("updates") or []
        ok = d.get("version") == 2 and any(
            u.get("package-ecosystem") == "github-actions" and u.get("directory") == "/"
            and (u.get("schedule") or {}).get("interval") for u in ups)
        why = repr(d)
    except yaml.YAMLError as e:
        why = f"does not parse: {e}"
check("6 .github/dependabot.yml has a scheduled github-actions entry for /", ok, why)

sys.exit(1 if fails else 0)
PY
