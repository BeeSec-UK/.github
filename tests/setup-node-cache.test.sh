#!/usr/bin/env bash
# Since v5, actions/setup-node restores and saves the npm cache on its own
# when `cache` is empty and package.json names npm in packageManager. Empty
# no longer means off. So every setup-node step in .github/workflows/ must set
# package-manager-cache: false, and `cache` alone decides whether a GitHub
# cache is used (#66 security pass, F1). A deploy job must also pass no
# `cache` at all, because a job that deploys restores no GitHub cache.
#
#   bash tests/setup-node-cache.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT="$HERE/.."

python3 -I - "$ROOT" <<'PY'
import os, sys, yaml

root = sys.argv[1]
wfdir = os.path.join(root, ".github", "workflows")
fails = 0
seen = 0

def check(name, ok, why=""):
    global fails
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else ": " + why))
    if not ok:
        fails += 1

for f in sorted(os.listdir(wfdir)):
    if not f.endswith((".yml", ".yaml")):
        continue
    wf = yaml.safe_load(open(os.path.join(wfdir, f))) or {}
    for jname, job in (wf.get("jobs") or {}).items():
        for s in job.get("steps") or []:
            if not str(s.get("uses", "")).startswith("actions/setup-node@"):
                continue
            seen += 1
            w = s.get("with") or {}
            where = f"{f}:{jname}:{s.get('name', 'setup-node')}"
            check(f"{where} sets package-manager-cache: false",
                  w.get("package-manager-cache") is False,
                  f"got {w.get('package-manager-cache')!r}")
            if jname.startswith("deploy"):
                check(f"{where} passes no cache in a deploy job",
                      not w.get("cache"), f"got {w.get('cache')!r}")

check("at least one setup-node step was found", seen > 0, "none found, so nothing was checked")
print()
print("all passed" if not fails else f"{fails} failed")
sys.exit(1 if fails else 0)
PY
