#!/usr/bin/env bash
# Tests for the two gitleaks steps in beesec-app.yml (#50): the pick job's
# fallback scan and the gate's scan. Each step is lifted out and run with
# curl, sleep and RUNNER_TOOL_CACHE stubbed. A binary is only ever run after
# its SHA-256 matches the pin, whether it came from the cache or a download,
# and the copy that runs is in RUNNER_TEMP, not the shared cache.
#
#   bash tests/gitleaks.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WF="$HERE/../.github/workflows/beesec-app.yml"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; fails=$((fails + 1)); }

python3 - "$WF" "$T" <<'EOF' || { echo "FAIL  could not read $WF"; exit 1; }
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
for job in ("pick", "gate"):
    steps = wf["jobs"][job]["steps"]
    step = next(s for s in steps if "gitleaks" in str(s.get("name", "")) and s.get("id") != "gitleaks_pr")
    open(f"{sys.argv[2]}/{job}.sh", "w").write(step["run"])
    pr = next((s for s in steps if s.get("id") == "gitleaks_pr"), None)
    if pr:
        open(f"{sys.argv[2]}/{job}_pr.sh", "w").write(pr["run"])
EOF

# Fixtures: a good archive, whose gitleaks says where it ran from, and an
# archive with a different gitleaks in it.
mkdir -p "$T/good" "$T/evil" "$T/bin"
printf '#!/bin/sh\necho "FIXTURE RAN from $0: $*" >&2\nexit 0\n' > "$T/good/gitleaks"
printf '#!/bin/sh\necho "SUBSTITUTED RAN: $*" >&2\nexit 0\n' > "$T/evil/gitleaks"
chmod +x "$T/good/gitleaks" "$T/evil/gitleaks"
tar czf "$T/good.tgz" -C "$T/good" gitleaks
tar czf "$T/evil.tgz" -C "$T/evil" gitleaks
TGZ_SHA=$(sha256sum "$T/good.tgz" | cut -d' ' -f1)
BIN_SHA=$(sha256sum "$T/good/gitleaks" | cut -d' ' -f1)

# curl serves $SERVE for the release, notes each release download and fails
# any other URL, the config included, since the step now writes it (#53).
# sleep returns at once.
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
out=
while [ $# -gt 0 ]; do [ "$1" = -o ] && { out=$2; shift; }; url=$1; shift; done
case "$url" in
  *releases/download*) echo "$url" >> "$DOWNLOADS"; cp "$SERVE" "$out" ;;
  *) exit 22 ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
chmod +x "$T/bin/curl" "$T/bin/sleep"

# run_step JOB SERVE: the step with its pins swapped for the fixture's.
run_step() {
  local job=$1 serve=$2
  sed -e "s/^\( *GL_TGZ_SHA256=\).*/\1$TGZ_SHA/" -e "s/^\( *GL_BIN_SHA256=\).*/\1$BIN_SHA/" \
    "$T/$job.sh" > "$T/run.sh"
  mkdir -p "$T/rt" "$T/repo"
  ( cd "$T/repo" && export PATH="$T/bin:$PATH" RUNNER_TOOL_CACHE="$T/cache" RUNNER_TEMP="$T/rt" \
      SERVE="$serve" DOWNLOADS="$T/downloads"
    bash "$T/run.sh" > "$T/log" 2>&1 )
}
reset() { rm -rf "$T/cache" "$T/rt" "$T/downloads"; touch "$T/downloads"; }
cache_bin() { echo "$T/cache/gitleaks/8.28.0/gitleaks"; }

for job in pick gate; do
  # 1. A tampered binary in the cache is never run, and is replaced.
  reset; mkdir -p "$(dirname "$(cache_bin)")"
  printf '#!/bin/sh\necho "TAMPERED RAN: $*" >&2\nexit 0\n' > "$(cache_bin)"; chmod +x "$(cache_bin)"
  if run_step "$job" "$T/good.tgz" && ! grep -q TAMPERED "$T/log" && grep -q 'FIXTURE RAN.* dir ' "$T/log" \
     && grep -q 'failed its hash check' "$T/log" && [ "$(sha256sum "$(cache_bin)" | cut -d' ' -f1)" = "$BIN_SHA" ]; then
    pass "$job: a tampered cached binary is not run and is replaced by a checked download"
  else
    fail "$job: a tampered cached binary is not run and is replaced by a checked download" "$(cat "$T/log")"
  fi

  # 2. A download with the wrong hash is never extracted or run.
  reset
  if run_step "$job" "$T/evil.tgz"; then
    fail "$job: a download with the wrong hash fails the step" "exit 0: $(cat "$T/log")"
  elif grep -q SUBSTITUTED "$T/log" || [ -e "$(cache_bin)" ] || find "$T/rt" -name gitleaks -type f | grep -q .; then
    fail "$job: a download with the wrong hash is never extracted or run" "$(cat "$T/log")"
  else
    pass "$job: a download with the wrong hash is never extracted or run, and the step fails"
  fi

  # 3. A good cached binary is used with no download, and the copy that runs
  # is in RUNNER_TEMP, not the shared cache.
  reset; mkdir -p "$(dirname "$(cache_bin)")"; cp "$T/good/gitleaks" "$(cache_bin)"
  if run_step "$job" "$T/evil.tgz" && [ ! -s "$T/downloads" ] && grep -q 'FIXTURE RAN.* dir ' "$T/log"; then
    pass "$job: a good cached binary is used with no download"
  else
    fail "$job: a good cached binary is used with no download" "downloads: $(cat "$T/downloads") log: $(cat "$T/log")"
  fi
  if grep 'FIXTURE RAN.* dir ' "$T/log" | grep -q "from $T/rt/"; then
    pass "$job: the binary that runs is a checked copy in RUNNER_TEMP"
  else
    fail "$job: the binary that runs is a checked copy in RUNNER_TEMP" "$(grep 'FIXTURE RAN' "$T/log")"
  fi
done

# 4. Both dir-scan steps carry the same, well-formed pins.
pins() { grep -oE '^ *(VER|GL_TGZ_SHA256|GL_BIN_SHA256)=[^ ]*' "$T/$1.sh" | sed 's/^ *//' | sort; }
if [ "$(pins pick)" = "$(pins gate)" ] && [ "$(pins pick | wc -l)" -eq 3 ] \
   && pins pick | grep -E '^GL_(TGZ|BIN)_SHA256=' | cut -d= -f2 | grep -vqE '^[0-9a-f]{64}$' ; then
  fail "both steps pin the same version and hashes" "a hash is not 64 hex: $(pins pick)"
elif [ "$(pins pick)" = "$(pins gate)" ] && [ "$(pins pick | wc -l)" -eq 3 ]; then
  pass "both steps pin the same version and hashes"
else
  fail "both steps pin the same version and hashes" "pick: $(pins pick | tr '\n' ' ') gate: $(pins gate | tr '\n' ' ')"
fi

# 5. The gitleaks_pr steps carry the same VER and GL_BIN_SHA256, matching the
# dir-scan step, and they hash-check the binary before running it.
pr_pins() { grep -oE '^ *(VER|GL_BIN_SHA256)=[^ ]*' "$T/$1_pr.sh" | sed 's/^ *//' | sort; }
dir_ver_bin() { pins "$1" | grep -E '^(VER|GL_BIN_SHA256)=' | sort; }
for job in pick gate; do
  if [ -f "$T/${job}_pr.sh" ]; then
    if [ "$(pr_pins "$job")" = "$(dir_ver_bin "$job")" ]; then
      pass "${job}_pr: VER and GL_BIN_SHA256 match the dir-scan step"
    else
      fail "${job}_pr: VER and GL_BIN_SHA256 match the dir-scan step" \
        "pr: $(pr_pins "$job" | tr '\n' ' ') dir: $(dir_ver_bin "$job" | tr '\n' ' ')"
    fi
    if grep -q 'sha256sum' "$T/${job}_pr.sh"; then
      pass "${job}_pr: the step hash-checks the binary"
    else
      fail "${job}_pr: the step hash-checks the binary" "no sha256sum in the script"
    fi
  fi
done

# 6. A tampered binary in the cache is refused by gitleaks_pr.
for job in pick gate; do
  [ -f "$T/${job}_pr.sh" ] || continue
  reset; mkdir -p "$(dirname "$(cache_bin)")"
  cp "$T/good/gitleaks" "$(cache_bin)"
  # Set up gitleaks.toml so the config check passes.
  mkdir -p "$T/rt"; echo "# config" > "$T/rt/gitleaks.toml"
  # Now tamper the cache after the dir-scan would have checked it.
  printf '#!/bin/sh\necho "TAMPERED_PR RAN: $*" >&2\nexit 0\n' > "$(cache_bin)"; chmod +x "$(cache_bin)"
  sed -e "s/^\( *VER=\).*/\18.28.0/" -e "s/^\( *GL_BIN_SHA256=\).*/\1$BIN_SHA/" \
    "$T/${job}_pr.sh" > "$T/run_pr.sh"
  ( cd "$T/repo" && export PATH="$T/bin:$PATH" RUNNER_TOOL_CACHE="$T/cache" RUNNER_TEMP="$T/rt" \
      BASE=0000000000000000000000000000000000000000 PR_HEAD=0000000000000000000000000000000000000001 \
      COMMITS=1
    bash "$T/run_pr.sh" > "$T/pr_log" 2>&1 ) && pr_rc=0 || pr_rc=$?
  if [ "$pr_rc" -ne 0 ] && ! grep -q TAMPERED_PR "$T/pr_log"; then
    pass "${job}_pr: a tampered cached binary is refused and not run"
  else
    fail "${job}_pr: a tampered cached binary is refused and not run" "rc=$pr_rc log: $(cat "$T/pr_log")"
  fi
done

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
