#!/usr/bin/env bash
# One mutant per scratch rule of scripts/fleet-mount.sh (scratch-ignore, scratch-check, the install hook); tests/test-fleet-mount-scratch.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: a small suite on its own temp dirs.
# Each test run is bounded by MUTANT_TIMEOUT (default 60 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/fleet-mount.sh"; T="$R/tests/test-fleet-mount-scratch.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-fleet-mount-scratch.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-fleet-mount-scratch.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
TMO=${MUTANT_TIMEOUT:-120}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  TMPDIR="$PT/x" XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
# positive control: the unmutated script passes, inside the same bound, or no RED below means anything
t0=$SECONDS; runtest; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated test is not green (rc $rc) within ${TMO}s"; exit 1; }
echo "control: unmutated test green in $((SECONDS - t0))s (bound ${TMO}s)"
problems=0; n=0
mutant() {   # name, old text, new text (each must occur exactly once)
  local name=$1
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1))
  if ! OLD=$2 NEW=$3 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$S"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  runtest; case $? in
    0) echo "$name: NOT RED"; problems=$((problems + 1)) ;;
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
mutant "target resolved, not read"     't=$(readlink -- "$PROJ/$p/scratch") || continue'  't=$(realpath -m -- "$PROJ/$p/scratch") || continue; mkdir -p -- "$MP"'
mutant "any symlink counts"            'case "$t" in "$MP"/*) ;; *) continue ;; esac'      ':'
mutant "plain dirs count"              '[ -L "$PROJ/$p/scratch" ] || continue'             '[ -e "$PROJ/$p/scratch" ] || continue'
mutant "names not checked"             'if [[ "$p" =~ ^[A-Za-z0-9._-]+$ ]]; then echo "ok $p"' 'if true; then echo "ok $p"'
mutant "(?d) form not seen"            'm = l; sub(/^\(\?d\)/, "", m);'                    'm = l;'
mutant "every line re-added"           'n=$((n + 1)); has_line "$p" || add+=("/$p/scratch")' 'n=$((n + 1)); add+=("/$p/scratch")'
mutant "symlinked .stignore followed"  'if [ -L "$IGN" ] || { [ -e "$IGN" ] && [ ! -f "$IGN" ]; }; then echo' 'if false; then echo'
mutant "root may write"                '[ "${FLEET_MOUNT_UID:-$(id -u)}" = 0 ]; then'      '[ "${FLEET_MOUNT_UID:-$(id -u)}" = nobody ]; then'
mutant "no newline before append"      '[ -n "$(tail -c 1 -- "$IGN")" ] && printf' 'false && printf'
mutant "appended, not above the barrier" 'fb=$(first_barrier)'                            'fb=0'
mutant "a line below a ! counts"       'if (barrier(l)) exit; m = l;'                    'm = l;'
mutant "! inside a prefix not seen"    'if (substr(pre, 1, 1) == "!") neg = 1;'         ''
mutant "#include not a barrier"        'if (l ~ /^#include/) return 1;'                  ''
mutant "relative links skipped"        'case "$t" in /*) ;; *) t=$(realpath -m -s -- "$PROJ/$p/$t") || continue ;; esac' 'case "$t" in /*) ;; *) continue ;; esac'
mutant "no lock"                       'flock -w "${FLEET_MOUNT_LOCK_WAIT:-30}" 7 ||'   'true ||'
mutant "ok claims the outcome"         'each has its ignore line here (above every ! and #include line)" "daily' 'every one ignored by Syncthing here" "daily'
mutant "check misses a missing line"   'if [ "$k" = bad ] || ! has_line "$p"; then miss+=("/$p/scratch"); fi' ':'
mutant "check ok when lines missing"   'check_line "$NAME" fail "${#miss[@]} of $n' 'check_line "$NAME" ok "${#miss[@]} of $n'
mutant "check exit 0 on fail"          '"fleet-mount.sh scratch-ignore as the lane user, owner Sen"
    exit 1'                                                                                     '"fleet-mount.sh scratch-ignore as the lane user, owner Sen"
    exit 0'
mutant "install skips scratch-ignore"  '${FLEET_MOUNT_AS_USER:-runuser -u} "$SUDO_USER" --' ': "$SUDO_USER" --'
mutant "install silent with no user"   'echo "scratch-ignore not run: no invoking user' 'true "scratch-ignore not run: no invoking user'
mutant "usage hides the new modes"     'USAGE="usage: fleet-mount.sh install|check|uninstall|scratch-ignore|scratch-check"' 'USAGE="usage: fleet-mount.sh install|check|uninstall"'
mutant "a failed write not undone"     'if [ -n "$bk" ] && cat -- "$bk" > "$IGN"; then' 'if false; then'
mutant "no copy kept before the write"  'cp -p -- "$IGN" "$bk"'                         'true'
mutant "a good write leaves its files"  $'    fi\n    rm -f -- "$nt" "${bk:-}"'         $'    fi\n    :'
mutant "header written every time"      'grep -qxF -- "$IGN_HEAD" "$IGN" 2>/dev/null || printf' 'false || printf'
mutant "install lock in root's env"     'FLEET_MOUNT_TMPDIR="$uhome/.cache" FLEET_MOUNT_SCRATCH_LOCK="$uhome/.cache/fleet-mount-scratch.lock" bash' 'bash'
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
[ "$problems" -eq 0 ]
