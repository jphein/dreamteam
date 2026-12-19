#!/usr/bin/env bash
# watch-once.sh <sen|serialhub> — run the lead's watch until its FIRST event line,
# print that line and exit at once (kills the watcher), so a background Bash job
# completes on the event itself. Replaces the 5-min-expiring Monitor re-arm loop
# (friction row 49ea53f, 12-14). The plain `| head -1` form only completed on the
# SECOND event (the watcher kept running until its next write hit SIGPIPE).
# Tracked since fix/watch-orphans (Sen 12-17); scratch/lead/watch-once.sh is a one-line exec shim to this file.
#
# NO ORPHANS (fix/watch-orphans): twice on 12-17 a killed or disowned watch left its children alive under systemd
# --user, and the check-fail follower among them kept $STATE/check-fail.lock, so every later watch exited at once.
#   * The watch runs under scripts/lib/die-with-parent.py: when THIS script dies, by any signal including SIGKILL, the
#     kernel tells the wrapper (PR_SET_PDEATHSIG) and it ends the watch's whole tree; when the watch itself dies, the
#     wrapper ends what the watch left. sen-watch.sh starts its follower and its plan-chat and agent-mail watches the
#     same way, so they also die with sen-watch.
#   * sen mode refuses to start while the follower lock is held: it names each holder (pid, script path, cwd; "gone"
#     when the path or cwd no longer exists, an orphan of a removed tree) and exits 4. It never kills the holder.
# Exit: 0 an event line was printed · 1 the watch ended with no event line · 3 a watch of this mode is already running
#       · 4 the check-fail lock is held · 22 usage.
# Env: SEN_WATCH_STATE (the state dir sen-watch and its follower use, default ~/.local/state/sen-watch).
# REPEATS (Sen 12-18 21:1x; every source since Sen 12-19 00:4x): an identical line printed within
# WATCH_ONCE_DEDUPE_SECS (default 600) is skipped, whatever its source ([sweep] too: on 12-19 one sweep line about
# one pane came back every ~2 min), except "[plan-chat]" lines, JP's channel, which are never deduped. The follower
# dedupes too, but this script kills it right after the first line, sometimes before it
# saves its state, and the next watch replays the journal and prints the same line again (three wakes in two minutes on
# 12-18 21:08). State: "<epoch> <first 32 hex of sha256 of the line>" per line in $SEN_WATCH_STATE/watch-once-seen.
# When in doubt, PRINT: an unreadable or unwritable state file never silences a line (one stderr note).
# Test seam, honoured ONLY with WATCH_ONCE_TEST_MODE=1: WATCH_ONCE_SRC, a bash command whose output lines stand in for
# the watch (tests/test-watch-once-filter.sh), so the line filter below runs whole without a real watch.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mode="${1:-sen}"
case "$mode" in
  sen)       cmd=(bash "$ROOT/scripts/sen-watch.sh") ;;
  serialhub) cmd=(bash "$HOME/Projects/dreamteam/scratch/lead/serialhub-watch.sh") ;;
  *) echo "usage: watch-once.sh sen|serialhub" >&2; exit 22 ;;
esac
[ "${WATCH_ONCE_TEST_MODE:-}" = 1 ] && [ -n "${WATCH_ONCE_SRC:-}" ] && cmd=(bash -c "$WATCH_ONCE_SRC")
cd "$ROOT" || exit 1
# one watch per mode: a second copy loses the check-fail follower lock and exits at
# once on "another follower holds the lock" (Sen started duplicates 12-15 04:23 and 05:4x).
# This tree's copy, and the scratch copy of this home's main tree (the shim, and any watch started before it), run by
# bash itself: a wrapper whose command line merely ends the same way (timeout, env) is not a watch.
re_esc() { printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g'; }
for p in $(pgrep -f -- "^([^ ]*/)?bash ($(re_esc "$ROOT")/scripts|$(re_esc "$HOME")/Projects/dreamteam/scratch/lead)/watch-once\\.sh ${mode}\$"); do
  [ "$p" = "$$" ] && continue
  echo "watch-once: a $mode watch is already running (pid $p); not starting a second" >&2
  exit 3
done
# the follower lock: held now means this watch's follower would exit at once; say who holds it, never kill it
if [ "$mode" = sen ]; then
  lock="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/check-fail.lock"
  if [ -f "$lock" ] && { exec {lfd}<"$lock"; } 2>/dev/null; then
    flock -n -E 99 "$lfd"; frc=$?
    exec {lfd}<&-
    if [ "$frc" = 99 ]; then
      n=0
      while IFS=$'\t' read -r hp hst hs hc; do
        n=$((n + 1))
        if [ "$hst" = gone ]; then
          echo "watch-once: the check-fail lock $lock is held by pid $hp ($hs, cwd $hc): its script path or cwd no longer exists, an orphan of a removed tree. Not starting, and not killing it: check it, then end it by its pid." >&2
        else
          echo "watch-once: the check-fail lock $lock is held by pid $hp ($hs, cwd $hc): a follower whose tree still exists (another watch, or an orphan of an earlier one). Not starting, and not killing it." >&2
        fi
      done < <(python3 -I "$ROOT/scripts/lib/lock-holders.py" "$lock" 2>/dev/null)
      [ "$n" -gt 0 ] || echo "watch-once: the check-fail lock $lock is held by a process this user cannot see. Not starting." >&2
      exit 4
    fi
  fi
fi
# fw_known_red: 0 when the newest fleetwatch run is ONLY the known red, by realmwatch's judge (friction 520878a, Sen
# 18:3x 12-17). The check line elides the hosts ("hosts not read: …"), so no string match can tell a known host from a
# new one. The judge (FW_KNOWN_RED, default realmwatch's fw-known-red.py) prints "  known  <step>: [hosts]" or
# "  NEW    <step>: …" and exits 0 green · 1 only the known red · 2 something new. The line is dropped ONLY when ALL
# of these hold: exit 1; nothing on stderr; the first stdout line is the judge's header ("<file>: N steps, M failed");
# every other stdout line is a "  known  " line, and there is at least one. An uncaught exception also exits 1, and
# it can come after a known line was printed (xreview r1, dreamteam 493), so exit 1 plus a known line is not proof:
# its traceback on stderr, or any line that is neither header nor known, shows the line. A missing judge, a crash, a
# hang (cut at FW_KNOWN_RED_TIMEOUT s, default 20) or any other answer shows the line.
fw_known_red() {
  local judge="${FW_KNOWN_RED:-$HOME/Projects/realmwatch/scratch/j5-79878436/fw-known-red.py}" out rc errf l n=0 known=0
  [ -f "$judge" ] || return 1
  errf=$(mktemp) || return 1
  out=$(timeout "${FW_KNOWN_RED_TIMEOUT:-20}" python3 -I "$judge" 2>"$errf"); rc=$?
  # the answer, for the repeat dedupe: a line the judge now answers differently is a new line (xreview 493 r2 3)
  FW_ANSWER="rc$rc $( [ -s "$errf" ] && echo err) $(printf '%s' "$out" | sha256sum | cut -c1-16)"
  if [ -s "$errf" ]; then rm -f -- "$errf"; return 1; fi
  rm -f -- "$errf"
  [ "$rc" = 1 ] || return 1
  while IFS= read -r l; do
    n=$((n + 1))
    if [ "$n" = 1 ]; then
      # one path with no space before the counts, never a NEW line in the header's shape (xreview 493 r2 1)
      [[ "$l" =~ ^[^[:space:]]+:\ [0-9]+\ steps,\ [0-9]+\ failed$ ]] && [[ "$l" != NEW* ]] || return 1
    elif [[ "$l" == "  known  "* ]]; then
      known=$((known + 1))
    else
      return 1
    fi
  done <<<"$out"
  [ "$known" -gt 0 ]
}
exec 3< <(export SECRET_NOTE_OK=1; exec python3 -I "$ROOT/scripts/lib/die-with-parent.py" -- "${cmd[@]}" 2>&1)
wpid=$!
said=0
DEDUPE_SECS="${WATCH_ONCE_DEDUPE_SECS:-600}"
case "$DEDUPE_SECS" in ''|*[!0-9]*) DEDUPE_SECS=600 ;; esac
SEEN="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-seen"
# seen_recently LINE: 0 (skip) when the same line was printed within DEDUPE_SECS; else records it and returns 1 (print).
seen_recently() {
  local h now t hh found=1 keep=()
  h=$(printf '%s' "$1" | sha256sum | cut -c1-32)
  now=$(date +%s)
  if [ -r "$SEEN" ]; then
    while read -r t hh; do
      case "$t" in ''|*[!0-9]*) continue ;; esac
      [ $((now - t)) -lt "$DEDUPE_SECS" ] || continue   # older than the window: dropped
      [ $((t - now)) -le 60 ] || continue                # a stamp in the future is not believed
      [ "$hh" = "$h" ] && found=0
      keep+=("$t $hh")
    done < "$SEEN"
  fi
  [ "$found" = 0 ] && return 0
  keep+=("$now $h")
  if ! { printf '%s\n' "${keep[@]}" > "$SEEN.tmp.$$" && mv -f "$SEEN.tmp.$$" "$SEEN"; } 2>/dev/null; then
    rm -f "$SEEN.tmp.$$" 2>/dev/null
    echo "watch-once: cannot record the line in $SEEN; printing it anyway" >&2
  fi
  return 1
}
while IFS= read -r line <&3; do
  [ -z "$line" ] && continue
  FW_ANSWER=""   # set only by fw_known_red, for this line
  case "$line" in
    *"CHECK quota-resume"*" ok · "*" panes read, 0 walled"*) continue ;;
    *"CHECK quota-resume warn"*"Claude Code resumes it at"*"not typed into"*) continue ;;  # a seat wall Claude Code resumes by itself; repeats every 2 min
    "[plan-chat] [plan-chat · plan-chat system · "*" · ask "*) continue ;;  # card-echo lines (a lane's note on a card); JP's own lines and other system lines still come through
    "[plan-chat] "*" noted on JP's ask "*|"[plan-chat] sen noted on "*) continue ;;  # card-note echoes (mine and lanes')
    *"from=plan-chat@familiar: [raven "*"] plan-chat #"*": a lane-note for the "*) continue ;;  # a lane's own card note, relayed
    *"from=plan-chat@familiar: [raven "*"] plan-chat #"*": a moved for the "*) continue ;;  # a card re-laned to a new owner (12-15 open-work relaning), relayed
    "[plan-chat] Moved to "*" lane: "*) continue ;;  # the plan-chat echo of a card re-laned (12-15 relaning)
    "[plan-chat] (A lane wrote this on JP's ask"*) continue ;;  # card-note boilerplate
    "[plan-chat] (This is to the "*" lane: forward this there; it answers with plan-chat reply "*) continue ;;  # the forward hint under a lane's card note (12-15 14:5x); JP's own lines still come through
    *"from=agent@familiar: [raven "*"] status.realm.watch RECOVERY: "*) continue ;;  # status-page recovery notices (the failures still come through); 12-15 18:4x
    *"[squire] STOP-STANDS "*|*"[squire] SWEEP "*": Squire's result read ("*) continue ;;  # Steward bookkeeping; the NEEDS-JP line itself still comes through raven
    *"QUESTION on screen:"*"PreToolUse:AskUserQuestion hook error"*) continue ;;  # a blocked AskUserQuestion's error line in scrollback, not an open dialog (friction 8900a21); REMOVE when the sweep detector is fixed
    *"[check-fail] CHECK fleetwatch-run fail"*) fw_known_red && continue ;;  # only the known red, by realmwatch's judge (above); every fleetwatch line, the jphein one too (a host string is not proof: dreamteam 493 r1)
    *"[check-fail] CHECK sigil-coverage fail"*|*"[check-fail] CHECK none-yet-rules fail"*) continue ;;  # known daily repeats, owned rows
  esac
  case "$line" in
    "[plan-chat]"*) ;;   # JP's channel is never deduped (its watch keeps a cursor and does not replay)
    *) seen_recently "$line${FW_ANSWER:+ · judge $FW_ANSWER}" && continue ;;   # a fleetwatch line keys on the judge's answer too
  esac
  printf '%s\n' "$line"
  said=1
  break
done
exec 3<&-
# End the watch: TERM to the wrapper, which ends the watch's whole tree and then exits (bounded wait). The old tree
# walk stays as a fallback for anything left (children re-parent once their parent dies, so walk top-down first).
running() { local s; s=$(awk '/^State:/ {print $2}' /proc/"$1"/status 2>/dev/null); [ -n "$s" ] && [ "$s" != Z ]; }   # a zombie is not running
kill -TERM "$wpid" 2>/dev/null
for _ in $(seq 1 40); do running "$wpid" || break; sleep 0.1; done
if running "$wpid"; then   # only while the wrapper itself runs (its pid is its own: never a reused pid)
  tree() { local p=$1 c; for c in $(cat /proc/"$p"/task/*/children 2>/dev/null); do tree "$c"; done; echo "$p"; }
  pids=$(tree "$wpid")
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null; sleep 1; kill -9 $pids 2>/dev/null
fi
[ "$said" = 1 ] && exit 0
echo "watch-once: the $mode watch ended with no event line" >&2
exit 1
