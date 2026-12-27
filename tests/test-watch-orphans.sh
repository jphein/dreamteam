#!/usr/bin/env bash
# dreamteam tests — fix/watch-orphans (Sen 12-17): the lead's watch leaves no orphans, and a held follower lock is
# named, never stolen. scripts/watch-once.sh + scripts/sen-watch.sh run WHOLE, hermetic:
#   * a fake HOME (~/.local/bin/plan-chat and gmail-fetch are fakes), fake ssh/agent-mail/ps first on PATH, the sweep,
#     remote-compact and lane-request seams on no-ops, the follower in its test mode on a fake source, and a private
#     SEN_WATCH_STATE per run: no network, no journal, the live watch and its lock are never touched;
#   * every process a run starts carries WO_TAG=<run tag> in its environment, so "nothing of this run is left" is
#     checked over ALL processes, and the cleanup ends only tagged pids, by pid.
#   * every path is ABSOLUTE: a relative TMPDIR (a gate job ran with TMPDIR=../tmp) gave a relative $T, and each fake
#     broke once a script or the lock holder changed directory, so l1/l2 failed on the harness, not the product;
#   * the watch runs through $T/root, a per-run link to the tree: watch-once.sh refuses a second watch whose command
#     line is "bash <its tree>/scripts/watch-once.sh <mode>", so run from the tree a live watch (or another run of this
#     file) uses, the test's own watches were refused (exit 3). Through the link they are this run's alone;
#   * a setup step that did not happen (the lock holder never holding the lock) is a "setup:" failure, never read as a
#     verdict on watch-once; the waits for a run to come up are deadlines, generous for a loaded host
#     (WO_UP_SECS, default 60), and the product's own bound (children gone within 2 s of the kill) is unchanged.
# WO_ROOT: the tree under test (default this repo). The red run points it at the old tree.
# tests/test-watch-orphans-harness.sh checks the first two points.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "${WO_ROOT:-$HERE}" && pwd)" || { echo "watch-orphans: no tree at ${WO_ROOT:-$HERE}"; exit 1; }
T="$(mktemp -d)" && T="$(cd "$T" && pwd)" || { echo "watch-orphans: cannot make a temp dir"; exit 1; }
UP_SECS="${WO_UP_SECS:-60}"; case "$UP_SECS" in ''|*[!0-9]*) UP_SECS=60 ;; esac
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
BASE="wo-$$-$RANDOM"

# --- helpers over /proc (python: one pass, no fork per pid) --------------------------------------------------------
tagged() {   # tagged <tag>: pids (alive, not zombie) whose environment has WO_TAG=<tag>
  python3 -I - "$1" <<'PY'
import os, sys
want = ("WO_TAG=" + sys.argv[1]).encode()
for d in os.listdir("/proc"):
    if not d.isdigit(): continue
    try:
        if want not in open("/proc/%s/environ" % d, "rb").read().split(b"\0"): continue
        st = open("/proc/%s/stat" % d).read().rsplit(")", 1)[1].split()[0]
    except OSError: continue
    if st != "Z": print(d)
PY
}
holders() { python3 -I - "$1" <<'PY'
import os, sys
t = os.path.realpath(sys.argv[1])
for d in os.listdir("/proc"):
    if not d.isdigit(): continue
    try:
        if any(os.readlink("/proc/%s/fd/%s" % (d, f)) == t for f in os.listdir("/proc/%s/fd" % d)): print(d)
    except OSError: pass
PY
}
alive() { local s; s=$(cut -d')' -f2 "/proc/$1/stat" 2>/dev/null | awk '{print $1}'); [ -n "$s" ] && [ "$s" != Z ]; }
gone_within() {   # gone_within <secs> <pid...>: 0 when every pid is gone (or a zombie) within secs
  local secs=$1 p any; shift
  for _ in $(seq 1 $((secs * 10))); do
    any=0; for p in "$@"; do alive "$p" && any=1; done
    [ "$any" = 0 ] && return 0; sleep 0.1
  done
  return 1
}
names() { local p o=""; for p in "$@"; do o+="$p($(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-70)) "; done; printf '%s' "$o"; }
want() { [ -z "${WO_ONLY:-}" ] || [[ $1 =~ $WO_ONLY ]]; }   # WO_ONLY=<regex>: run only the matching cases
cleanup_tag() {   # end every process of one run, by pid
  local p
  for _ in 1 2 3; do for p in $(tagged "$1"); do kill -KILL "$p" 2>/dev/null; done; sleep 0.2; done
}
cleanup_all() { local f; for f in "$T"/tags/*; do [ -e "$f" ] && cleanup_tag "$(basename "$f")"; done; }
trap 'cleanup_all; chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT INT TERM

# --- the fake world --------------------------------------------------------------------------------------------------
mkdir -p "$T/home/.local/bin" "$T/home/Projects" "$T/bin" "$T/pids" "$T/tags"
ln -s "$ROOT" "$T/home/Projects/dreamteam"
ln -s "$ROOT" "$T/root"; RT="$T/root"   # the path every watch of this run is started by (see the header)
printf '#!/usr/bin/env bash\necho $$ > "$WO_PIDS/plan-chat"; exec sleep 600\n' > "$T/home/.local/bin/plan-chat"
printf '#!/usr/bin/env bash\necho "{}"\n' > "$T/home/.local/bin/gmail-fetch"
# the mailbox is followed by scripts/lib/mailbox_follow.py (friction 9a9bf5b), not by agent-mail: up() finds its pid
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/ssh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/noop"
printf '#!/usr/bin/env bash\n[ "$*" = "-C bash -o args=" ] && { echo "bash wz-dispatch.sh"; exit 0; }\nexec /usr/bin/ps "$@"\n' > "$T/bin/ps"
chmod +x "$T/home/.local/bin/"* "$T/bin/"*

# run_env <run>: the environment of one run (its tag, pid dir and state dir)
run_env() {   # run_env <run> [<src prefix>]: the prefix runs first in the follower's source (k8: trap '' TERM;)
  local r=$1; mkdir -p "$T/pids/$r" "$T/state-$r"; : > "$T/tags/$BASE-$r"
  E=(env HOME="$T/home" PATH="$T/bin:$PATH" WO_TAG="$BASE-$r" WO_PIDS="$T/pids/$r" SEN_WATCH_STATE="$T/state-$r"
     CHECK_FAIL_TEST_MODE=1 SEN_WATCH_CHECK_SRC="${2:-}echo \$\$ > $T/pids/$r/src; exec sleep 600"
     SEN_SWEEP="$T/bin/noop" REMOTE_COMPACT="$T/bin/noop" LANE_PY=/bin/true LANE_REQUESTS=x SWEEP_LAST="$T/sweep-last-$r")
}
# up <run>: wait (UP_SECS, a deadline) until the fake plan-chat, agent-mail, follower source and the follower (lock
# holder) all run; sets KIDS to their pids (follower first)
up() {
  local r=$1 f end=$((SECONDS + UP_SECS))
  while :; do
    f=$(holders "$T/state-$r/check-fail.lock" | head -1)
    [ -s "$T/pids/$r/agent-mail" ] || mailfollow_pid "$r" > "$T/pids/$r/agent-mail"
    [ -n "$f" ] && [ -s "$T/pids/$r/plan-chat" ] && [ -s "$T/pids/$r/agent-mail" ] && [ -s "$T/pids/$r/src" ] && break
    [ "$SECONDS" -ge "$end" ] && break
    sleep 0.1
  done
  KIDS="$f $(cat "$T/pids/$r/src" "$T/pids/$r/plan-chat" "$T/pids/$r/agent-mail" 2>/dev/null | tr '\n' ' ')"
  [ "$(echo $KIDS | wc -w)" = 4 ]
}
mailfollow_pid() {   # the mailbox follower of one run (python3 -I .../mailbox_follow.py, not its wrapper)
  local p
  for p in $(tagged "$BASE-$1"); do tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "^python3 -I [^ ]*/scripts/lib/mailbox_follow.py " && { echo "$p"; return; }; done
}
wrapper_pid() {   # the die-with-parent.py wrapper of one run's watch
  local p
  for p in $(tagged "$BASE-$1"); do tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "die-with-parent.py -- bash [^ ]*/scripts/sen-watch.sh *$" && { echo "$p"; return; }; done
}
senwatch_pid() {   # the sen-watch.sh process of one run (the main shell: its subshells share the command line, it is the lowest pid)
  local p
  for p in $(tagged "$BASE-$1"); do tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "^bash [^ ]*/scripts/sen-watch.sh *$" && { echo "$p"; return; }; done
}

# --- 1-4: the parent is killed, -9 as well as TERM; each child exits within 2 s ------------------------------------
kill_case() {   # kill_case <run> <who: watch-once|sen-watch|direct> <signal>
  local r=$1 who=$2 sig=$3 target out
  want "$r" || return 0
  run_env "$r"
  if [ "$who" = direct ]; then "${E[@]}" bash "$RT/scripts/sen-watch.sh" > "$T/out-$r" 2>&1 & target=$!
  else "${E[@]}" bash "$RT/scripts/watch-once.sh" sen > "$T/out-$r" 2>&1 & target=$!; fi
  if ! up "$r"; then bad "$r: the watch did not come up (kids: $KIDS)" "$(head -c 300 "$T/out-$r")"; cleanup_tag "$BASE-$r"; return; fi
  [ "$who" = sen-watch ] && target=$(senwatch_pid "$r")
  [ "$who" = wrapper ] && target=$(wrapper_pid "$r")
  [ -n "$target" ] || { bad "$r: no $who pid"; cleanup_tag "$BASE-$r"; return; }
  kill -"$sig" "$target"
  # shellcheck disable=SC2086
  if gone_within 2 $KIDS; then ok "$r: $who killed with $sig: the follower, its source, plan-chat and agent-mail exit within 2 s"
  else out=""; for p in $KIDS; do alive "$p" && out+="$p($(tr '\0' ' ' < /proc/$p/cmdline | cut -c1-60)) "; done
       bad "$r: $who killed with $sig: children still alive after 2 s" "$out"; fi
  if [ "$who" != direct ]; then
    # the sweep of what the watch left (its timer loops) is TERM then KILL after a 1 s grace: poll, bounded at 10 s
    for _ in $(seq 1 50); do [ -z "$(tagged "$BASE-$r")" ] && break; sleep 0.2; done
    # shellcheck disable=SC2046 # one pid per word, by design
    out=$(names $(tagged "$BASE-$r"))
    [ -z "$out" ] && ok "$r: nothing of the run is left after the kill" || bad "$r: processes of the run left 10 s after the kill" "$out"
  else
    out=$(tagged "$BASE-$r" | wc -l); echo "INFO: $r: $out process(es) of a DIRECT sen-watch run outlive its $sig (its timer loops; under watch-once they are swept)"
  fi
  [ -z "$(holders "$T/state-$r/check-fail.lock")" ] && ok "$r: the follower lock is free" || bad "$r: the follower lock is still held"
  cleanup_tag "$BASE-$r"
}
kill_case k1 watch-once TERM
kill_case k2 watch-once KILL
kill_case k3 sen-watch KILL
kill_case k4 sen-watch TERM
kill_case k5 direct KILL
kill_case k6 direct TERM
kill_case k7 wrapper KILL

# --- k8: a follower that is slow to go does not hold the others back (Flow 8876a395) --------------------------------
# k7 failed on a loaded gate host (12-21): children alive 2 s after the wrapper's KILL, and the run's processes
# 10 s after. sen-watch's TERM path waited for the follower (up to 2 s, polling ps) BEFORE it signalled anything else,
# so every slow step was added to plan-chat's and agent-mail's lifetime. Here the follower's source ignores TERM, so
# its wrapper must KILL it after the 1 s grace: plan-chat and agent-mail must be gone while that source still runs
# (told at once, not after the follower), and everything must still be gone in the usual bounds. Under watch-once the
# timer loops (sen-watch's own subshells) must be gone by then too: the group TERM comes first. k9 is the direct run
# (no group of its own: the two watches are told by pid).
loops_of() {   # loops_of <run> <sen-watch pid>: sen-watch's subshells (same command line), the main shell left out
  local p
  for p in $(tagged "$BASE-$1"); do
    [ "$p" = "$2" ] && continue
    tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "^bash [^ ]*/scripts/sen-watch.sh *$" && echo "$p"
  done
}
slow_case() {   # slow_case <run> <wrapper|direct>
  local r=$1 who=$2 w sw src pc am order out
  want "$r" || return 0
  run_env "$r" "trap '' TERM; "
  if [ "$who" = direct ]; then "${E[@]}" bash "$RT/scripts/sen-watch.sh" > "$T/out-$r" 2>&1 & sw=$!
  else "${E[@]}" bash "$RT/scripts/watch-once.sh" sen > "$T/out-$r" 2>&1 &
  fi
  if ! up "$r"; then bad "$r: the watch did not come up (kids: $KIDS)" "$(head -c 300 "$T/out-$r")"; cleanup_tag "$BASE-$r"; return; fi
  if [ "$who" = wrapper ]; then
    w=$(wrapper_pid "$r"); sw=$(awk '{print $1}' "/proc/$w/task/$w/children" 2>/dev/null)
    [ -n "$w" ] && [ -n "$sw" ] || { bad "$r: no wrapper or sen-watch pid ($w/$sw)"; cleanup_tag "$BASE-$r"; return; }
  fi
  src=$(cat "$T/pids/$r/src"); pc=$(cat "$T/pids/$r/plan-chat"); am=$(cat "$T/pids/$r/agent-mail")
  if [ "$who" = wrapper ]; then kill -KILL "$w"; else kill -TERM "$sw"; fi
  order=none
  for _ in $(seq 1 60); do   # 3 s: until plan-chat, agent-mail (and under watch-once the loops) are gone; the source then?
    if ! alive "$pc" && ! alive "$am" && { [ "$who" = direct ] || [ -z "$(loops_of "$r" "$sw")" ]; }; then
      alive "$src" && order=before || order=after; break
    fi
    sleep 0.05
  done
  local what="plan-chat and agent-mail"; [ "$who" = direct ] || what="plan-chat, agent-mail and the timer loops"
  [ "$order" = before ] && ok "$r: $who: $what end while the slow follower is still being swept (told at once)" \
    || bad "$r: $who: $what ended $order the slow follower's source (they waited for it)" "$(names $pc $am $src $(loops_of "$r" "$sw"))"
  # shellcheck disable=SC2086
  gone_within 3 $KIDS && ok "$r: every child is gone within 3 s (the follower by its wrapper's KILL)" || bad "$r: children alive 3 s after the kill" "$(names $KIDS)"
  if [ "$who" = wrapper ]; then
    for _ in $(seq 1 50); do [ -z "$(tagged "$BASE-$r")" ] && break; sleep 0.2; done
    # shellcheck disable=SC2046
    out=$(names $(tagged "$BASE-$r"))
    [ -z "$out" ] && ok "$r: nothing of the run is left after the kill" || bad "$r: processes of the run left 10 s after the kill" "$out"
  fi
  cleanup_tag "$BASE-$r"
}
slow_case k8 wrapper
slow_case k9 direct

# --- 5: a lock held by a process whose path is gone: refused, holder named with its pid, NOT killed ------------------
fake_holder() {   # fake_holder <run> <dir>: a follower-shaped holder of the run's lock, cwd <dir>; sets HP.
                  # 0 only when HP is seen holding the lock (within UP_SECS); else 1, a setup failure
  local r=$1 d=$2 end=$((SECONDS + UP_SECS))
  mkdir -p "$d" "$T/state-$r"
  printf '#!/usr/bin/env bash\nexec 9>"$1"; flock -n 9 || exit 1; : > "$2"\nwhile :; do sleep 600 9>&-; done\n' > "$d/check-fail-follow.sh"
  ( cd "$d" && exec env WO_TAG="$BASE-$r" bash "$d/check-fail-follow.sh" "$T/state-$r/check-fail.lock" "$T/ready-$r" ) &
  HP=$!
  while :; do
    [ -e "$T/ready-$r" ] && holders "$T/state-$r/check-fail.lock" | grep -qx "$HP" && return 0
    alive "$HP" || return 1
    [ "$SECONDS" -ge "$end" ] && return 1
    sleep 0.1
  done
}
lock_case() {   # lock_case <run> <gone|present>
  local r=$1 kind=$2 out rc
  want "$r" || return 0
  run_env "$r"
  if ! fake_holder "$r" "$T/tree-$r"; then
    bad "$r: setup: the fake holder (pid $HP) never held the lock; watch-once not judged" "$(holders "$T/state-$r/check-fail.lock" | tr '\n' ' ')"
    cleanup_tag "$BASE-$r"; return
  fi
  [ "$kind" = gone ] && rm -rf "$T/tree-$r"
  out=$(timeout 60 "${E[@]}" bash "$RT/scripts/watch-once.sh" sen 2>&1); rc=$?
  [ "$rc" = 4 ] && ok "$r: lock held by a $kind-path holder: refused (exit 4)" || bad "$r: lock held by a $kind-path holder: exit $rc, not 4" "$(printf '%s' "$out" | head -c 300)"
  [[ "$out" == *"held by pid $HP ($T/tree-$r/check-fail-follow.sh"* ]] && ok "$r: the holder is named with its pid and script path" || bad "$r: holder not named (pid $HP)" "$(printf '%s' "$out" | head -c 300)"
  if [ "$kind" = gone ]; then [[ "$out" == *"no longer exists"* ]] && ok "$r: it says the path is gone" || bad "$r: the gone path is not said" "$out"
  else [[ "$out" == *"tree still exists"* ]] && ok "$r: it says the tree still exists" || bad "$r: the present path is not said" "$out"; fi
  alive "$HP" && ok "$r: the holder is not killed" || bad "$r: the holder was killed"
  [ "$(cat "$T/pids/$r/plan-chat" 2>/dev/null)" = "" ] && ok "$r: no watch was started" || bad "$r: a watch was started"
  cleanup_tag "$BASE-$r"
}
lock_case l1 gone
lock_case l2 present

# --- 6: controls: a free lock file starts the watch; a second watch of the mode is refused (exit 3) ----------------
if want c1; then
run_env c1; : > "$T/state-c1/check-fail.lock"
"${E[@]}" bash "$RT/scripts/watch-once.sh" sen > "$T/out-c1" 2>&1 & w1=$!
if up c1; then ok "c1: a free lock file: the watch starts and its follower takes the lock"; else bad "c1: the watch did not start on a free lock" "$(head -c 300 "$T/out-c1")"; fi
out=$(timeout 60 "${E[@]}" bash "$RT/scripts/watch-once.sh" sen 2>&1); rc=$?
[ "$rc" = 3 ] && [[ "$out" == *"already running (pid $w1)"* ]] && ok "c1: a second sen watch is refused, naming the first" || bad "c1: second watch: exit $rc" "$out"
kill -TERM "$w1"; cleanup_tag "$BASE-c1"
fi

for f in "$T"/tags/*; do left=$(tagged "$(basename "$f")" | tr '\n' ' '); [ -z "$left" ] || bad "cleanup: $(basename "$f") left $left"; done
echo "watch-orphans: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
