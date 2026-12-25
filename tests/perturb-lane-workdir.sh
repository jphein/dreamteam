#!/usr/bin/env bash
# dreamteam — perturb-lane-workdir.sh (by hand, not under run.sh): each mutant of scripts/lib/lane_workdir.py must turn
# tests/test-lane-workdir.sh red. A mutant that does not apply is reported as NOT APPLIED (it tests nothing).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
status=0

mutant() { # name, python-literal old, python-literal new: on a copy of scripts/
  local name="$1" old="$2" new="$3" d="$TMP/m"
  rm -rf "$d"; mkdir -p "$d"; cp -r "$ROOT/scripts" "$d/scripts"
  if ! python3 -I -c 'import sys; p,o,n=sys.argv[1:4]; s=open(p).read(); assert s.count(o)==1; open(p,"w").write(s.replace(o,n))' "$d/scripts/lib/lane_workdir.py" "$old" "$new" 2>/dev/null; then
    echo "NOT APPLIED  $name"; status=1; return
  fi
  if LANE_WORKDIR_SH="$d/scripts/lane-workdir.sh" bash "$ROOT/tests/test-lane-workdir.sh" >"$TMP/out" 2>&1; then
    echo "SURVIVED     $name"; status=1
  else
    echo "red (killed) $name: $(grep -c '  FAIL' "$TMP/out") failing checks"
  fi
}

mutant "a synced result is made anyway" 'r = under(d, synced_roots(state_home))' 'r = None'
mutant "the Syncthing config is not read" 'folders = ET.parse(c).getroot().findall("folder")' 'folders = []'
mutant "names are not checked" 'if not NAME.fullmatch(n):' 'if False:'
mutant "a symlink is not resolved" 'return os.path.join(os.path.realpath(p), *reversed(rest))' 'return os.path.join(p, *reversed(rest))'
mutant "the dirs keep the umask mode" 'os.chmod(p, 0o700)' 'pass'
exit "$status"
