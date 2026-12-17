#!/usr/bin/env bash
# dreamteam tests — scripts/lib/die-with-parent.py (fix/watch-orphans). A child run under it dies with the wrapper's
# parent, SIGKILL of the parent included, with every process it started (a pipeline, a grandchild that made its own
# session); a parent already gone means CMD never runs; the wrapper holds none of its parent's descriptors; CMD starts
# with SIGPIPE at its default. Hermetic: every process started carries DWP_TAG=<this run> and only those are ended.
# lock-holders.py: a holder of a file is found by its descriptor and called gone when its script or cwd is gone.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/lib/die-with-parent.py"; LH="$ROOT/scripts/lib/lock-holders.py"
T="$(mktemp -d)"; TAG="dwp-$$-$RANDOM"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
tagged() { python3 -I - "$TAG" <<'PY'
import os, sys
want = ("DWP_TAG=" + sys.argv[1]).encode()
for d in os.listdir("/proc"):
    if not d.isdigit(): continue
    try:
        if want not in open("/proc/%s/environ" % d, "rb").read().split(b"\0"): continue
        st = open("/proc/%s/stat" % d).read().rsplit(")", 1)[1].split()[0]
    except OSError: continue
    if st != "Z": print(d)
PY
}
alive() { local s; s=$(cut -d')' -f2 "/proc/$1/stat" 2>/dev/null | awk '{print $1}'); [ -n "$s" ] && [ "$s" != Z ]; }
gone_within() { local p any; for _ in $(seq 1 $(($1 * 10))); do any=0; for p in "${@:2}"; do alive "$p" && any=1; done; [ "$any" = 0 ] && return 0; sleep 0.1; done; return 1; }
cleanup() { local p; for _ in 1 2 3; do for p in $(tagged); do kill -KILL "$p" 2>/dev/null; done; sleep 0.1; done; }
trap 'cleanup; rm -rf "$T"' EXIT INT TERM
wait_file() { for _ in $(seq 1 50); do [ -s "$1" ] && return 0; sleep 0.1; done; return 1; }

# CMD: a pipeline, a background sleep, and a grandchild that makes its OWN session (escapes the group)
CMD='sleep 600 & echo $! >> "$0"; setsid sleep 600 & echo $! >> "$0"; sleep 600 | cat & echo $! >> "$0"; echo $$ >> "$0"; wait'
# 1-2: the PARENT (a bash that started the wrapper) dies by KILL or TERM: everything goes within 2 s
for sig in KILL TERM; do
  : > "$T/p.$sig"
  DWP_TAG="$TAG" bash -c 'python3 -I "$1" -- bash -c "$2" "$3" & echo $! > "$4"; wait' _ "$W" "$CMD" "$T/p.$sig" "$T/w.$sig" & par=$!
  wait_file "$T/w.$sig"; for _ in $(seq 1 50); do [ "$(wc -l < "$T/p.$sig")" -ge 4 ] && break; sleep 0.1; done
  kids="$(cat "$T/w.$sig") $(tr '\n' ' ' < "$T/p.$sig")"
  [ "$(echo $kids | wc -w)" = 5 ] || bad "$sig: the child tree did not come up" "$kids"
  kill -"$sig" "$par"
  # shellcheck disable=SC2086
  if gone_within 2 $kids; then ok "parent killed with $sig: the wrapper, CMD, its pipeline and its own-session grandchild are gone within 2 s"
  else bad "parent killed with $sig: still alive after 2 s" "$(for p in $kids; do alive "$p" && echo -n "$p "; done)"; fi
  cleanup
done
# 3: CMD exits by itself, leaving a background child: the leftover is swept; the wrapper exits with CMD's status
DWP_TAG="$TAG" python3 -I "$W" -- bash -c 'sleep 600 & echo $! > "$0"; exit 7' "$T/left" ; rc=$?
[ "$rc" = 7 ] && ok "CMD's own exit status (7) is the wrapper's" || bad "exit status $rc, not 7"
lp=$(cat "$T/left" 2>/dev/null); gone_within 2 "$lp" && ok "what CMD left behind is swept when CMD exits" || bad "a leftover of CMD survived (pid $lp)"
# 4: TERM to the wrapper itself: CMD's tree goes, exit 143
DWP_TAG="$TAG" python3 -I "$W" -- bash -c 'echo $$ > "$0"; sleep 600 & echo $! >> "$0"; wait' "$T/wt" & wp=$!
wait_file "$T/wt"; sleep 0.2; kill -TERM "$wp"; wait "$wp"; rc=$?
[ "$rc" = 143 ] && ok "TERM to the wrapper: exit 143" || bad "TERM to the wrapper: exit $rc"
# shellcheck disable=SC2046
gone_within 2 $(cat "$T/wt") && ok "TERM to the wrapper ends CMD's tree" || bad "TERM to the wrapper left CMD's tree"
# 5: a parent other than the one expected: CMD never runs (exit 125)
DIE_WITH_PARENT_PPID=1 python3 -I "$W" -- bash -c ': > "$0"' "$T/ran" 2>"$T/err5"; rc=$?
[ "$rc" = 125 ] && [ ! -e "$T/ran" ] && grep -q 'already gone' "$T/err5" && ok "a parent already gone: CMD is not started (exit 125)" || bad "parent check: exit $rc, ran=$([ -e "$T/ran" ] && echo yes)"
DIE_WITH_PARENT_PPID=$$ python3 -I "$W" -- bash -c ': > "$0"' "$T/ran2"; rc=$?
[ "$rc" = 0 ] && [ -e "$T/ran2" ] && ok "the expected parent (DIE_WITH_PARENT_PPID=\$\$): CMD runs" || bad "expected parent: exit $rc"
DIE_WITH_PARENT_PPID=$$ python3 -I "$W" -- bash -c 'printf %s "${DIE_WITH_PARENT_PPID-unset}" > "$0"' "$T/env6"
[ "$(cat "$T/env6")" = unset ] && ok "DIE_WITH_PARENT_PPID is not passed on to CMD" || bad "DIE_WITH_PARENT_PPID leaked to CMD" "$(cat "$T/env6")"
# 6: the wrapper holds none of its parent's descriptors (a lock passed down belongs to CMD alone)
lk="$T/lock"; : > "$lk"
( export DWP_TAG="$TAG"; exec 9>"$lk"; flock 9; exec python3 -I "$W" -- bash -c 'exec 9>&-; echo $$ > "$0"; exec sleep 600' "$T/fd6" ) & fp=$!
wait_file "$T/fd6"; sleep 0.2
flock -n "$lk" true && ok "the wrapper does not keep a descriptor (lock) its parent passed: CMD closed it, the lock is free" || bad "the lock stays held while the wrapper runs"
kill -TERM "$fp"; wait "$fp" 2>/dev/null
# 7: CMD starts with SIGPIPE at its default (Python ignores it; an ignored signal survives exec)
out=$(python3 -I "$W" -- bash -c 'trap -p PIPE; trap -p XFSZ')
[ -z "$out" ] && ok "CMD starts with SIGPIPE and SIGXFSZ at their defaults" || bad "CMD inherits an ignored signal" "$out"
out=$(python3 -I "$W" -- bash -c 'yes | head -1; echo "rc=${PIPESTATUS[0]}"' 2>&1)
[ "$out" = $'y\nrc=141' ] && ok "a pipeline in CMD ends on SIGPIPE (yes | head -1: yes dies with 141)" || bad "SIGPIPE in a pipeline" "$out"
# 8: usage
python3 -I "$W" 2>/dev/null; [ "$?" = 22 ] && ok "no CMD: exit 22" || bad "no CMD: not 22"
python3 -I "$W" sleep 1 2>/dev/null; [ "$?" = 22 ] && ok "no --: exit 22" || bad "no --: not 22"

left=""; for p in $(tagged); do left+="$p($(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-50)) "; done
[ -z "$left" ] && ok "nothing the wrapper cases started is left" || bad "processes left" "$left"

# lock-holders.py: gone vs present, by pid
mkdir -p "$T/tree" "$T/st"
printf '#!/usr/bin/env bash\nexec 9>"$1"; flock -n 9 || exit 1; : > "$2"\nwhile :; do sleep 600 9>&-; done\n' > "$T/tree/check-fail-follow.sh"
( cd "$T/tree" && exec env DWP_TAG="$TAG" bash "$T/tree/check-fail-follow.sh" "$T/st/check-fail.lock" "$T/ready" ) & hp=$!
wait_file "$T/ready" || [ -e "$T/ready" ]
out=$(python3 -I "$LH" "$T/st/check-fail.lock")
[ "$out" = "$hp	present	$T/tree/check-fail-follow.sh	$T/tree" ] && ok "lock-holders: one holder, by pid, present, script and cwd" || bad "lock-holders present" "$out"
rm -rf "$T/tree"
out=$(python3 -I "$LH" "$T/st/check-fail.lock")
[ "$out" = "$hp	gone	$T/tree/check-fail-follow.sh	$T/tree (deleted)" ] && ok "lock-holders: the tree removed: gone, cwd (deleted)" || bad "lock-holders gone" "$out"
kill -KILL "$hp" 2>/dev/null; wait "$hp" 2>/dev/null
[ -z "$(python3 -I "$LH" "$T/st/check-fail.lock")" ] && ok "lock-holders: no holder, no line" || bad "lock-holders after the holder ended"

echo "die-with-parent: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
