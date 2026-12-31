#!/usr/bin/env bash
# watch-once.sh <sen|serialhub> — run the lead's watch until its FIRST event line,
# print that line and end the watch at once, so a background Bash job
# completes on the event itself. What a source has marked as said is printed too (FAILS THAT ARRIVE TOGETHER, below).
# Replaces the 5-min-expiring Monitor re-arm loop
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
# HOST MUTES (friction row e92c82e, xreview #678 r1): SEN_WATCH_MUTED_HOSTS and $SEN_WATCH_STATE/watch-once-host-muted: a dated per-host mute for the squire "ssh <host> failed" line, dropped by a conservative invalidation (another squire line, or silence past the gap; see the block below).
# MUTED CHECKS (Sen 12-24 06:4x): SEN_WATCH_MUTED (names) and scripts/watch-once.muted (SEN_WATCH_MUTED_FILE): a ruled, known [check-fail] CHECK <name> no longer ends the watch; it prints on stderr with "(muted)" and the exit summary counts it.
# REPEATS (Sen 12-18 21:1x; every source since Sen 12-19 00:4x): an identical line printed within
# WATCH_ONCE_DEDUPE_SECS (default 600) is skipped, whatever its source ([sweep] too: on 12-19 one sweep line about
# one pane came back every ~2 min), except "[plan-chat]" lines, JP's channel, which are never deduped. The follower
# dedupes too, but this script kills it right after the first line, sometimes before it
# saves its state, and the next watch replays the journal and prints the same line again (three wakes in two minutes on
# 12-18 21:08). State: "<epoch> <first 32 hex of sha256 of the line>" per line in $SEN_WATCH_STATE/watch-once-seen.
# When in doubt, PRINT: an unreadable or unwritable state file never silences a line (one stderr note).
# AGENTS PANES (Sen 12-25 20:40): sen-sweep's "[sweep] pane <lane>/agents %N: ctx N% (not the lane's own pane %M: no
# /compact here)" is information, not an event: it goes once per pane+value to $SEN_WATCH_STATE/watch-once-agents.log
# and never ends the watch. The lane's own pane line (and any other shape) is unchanged.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mode="${1:-sen}"
case "$mode" in
  sen)       cmd=(bash "$ROOT/scripts/sen-watch.sh") ;;
  serialhub) cmd=(bash "$HOME/Projects/dreamteam/scratch/lead/serialhub-watch.sh") ;;
  *) echo "usage: watch-once.sh sen|serialhub" >&2; exit 22 ;;
esac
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
exec 3< <(export SECRET_NOTE_OK=1; exec python3 -I "$ROOT/scripts/lib/die-with-parent.py" -- "${cmd[@]}" 2>&1)
wpid=$!
said=0
DEDUPE_SECS="${WATCH_ONCE_DEDUPE_SECS:-600}"
case "$DEDUPE_SECS" in ''|*[!0-9]*) DEDUPE_SECS=600 ;; esac
SEEN="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-seen"
# seen_recently LINE: 0 (skip) when the same line was printed within DEDUPE_SECS; else records it and returns 1 (print).
seen_recently() {
  local h now t hh found=1 keep=() key="$1"
  # A [sweep] line about ONE pane carries a number that climbs (friction row d9039fd, 12-23 15:18-15:30: "pane ha: ctx 83% ->
  # /compact held (busy)" came back as 84, 85, 86 and woke the lead nine times). Its KEY folds the context number
  # of "pane <lane>: ctx N% " (at the start of the line only) and a trailing "(tried N min ago)"; the line that is PRINTED is untouched. Another lane, another outcome or another pane id still makes a new key.
  case "$key" in
    # TOOLING-FRICTION L753 (12-19 09:53): a CHECK quota-resume warn carries a countdown ("seat wall: tried N min ago, next try in M
    # min") that changes every run, so the identical-line window never matched and the lead was re-woken every 2 min for one unchanged
    # state. The KEY folds those two numbers; the line that is PRINTED is untouched. Another seat, outcome or count is another line.
    # Both name forms (check_name in scripts/lib/check-line.sh: quota-resume on the lead host, quota-resume-<host> elsewhere), and the
    # non-seat wall's "waits N s" countdown too.
    *"CHECK quota-resume "*|*"CHECK quota-resume-"*) key=$(printf '%s' "$key" | sed -E 's/tried [0-9]+ min ago/tried N min ago/g; s/next try in [0-9]+ min/next try in M min/g; s/waits [0-9]+ s/waits N s/g') ;;
    "[sweep] "*) key=$(printf '%s' "$key" | sed -E 's/^(\[sweep\] pane [^:]*: ctx )[0-9]+(% )/\1N\2/; s/^(\[sweep\] pane [^:]*: ctx N% → \/compact held \(tried )[0-9]+( min ago\))$/\1N\2/') ;;
  esac
  h=$(printf '%s' "$key" | sha256sum | cut -c1-32)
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
frame=   # the msg id of the plan-chat frame whose head was just skipped: its own footer goes with it (Flow 2089b2bb)
# MUTED CHECKS (Sen 12-24 06:4x): a check-fail the lead has RULED as known and repeating (starred-cards, hourly since 01:34) must
# not end the watch. Names only, from SEN_WATCH_MUTED (words or commas) and the file SEN_WATCH_MUTED_FILE (default
# scripts/watch-once.muted: one name per line, '#' comments). A line that STARTS "[check-fail] CHECK <name> " for a muted name is
# printed on STDERR with " (muted)" (the event stream, stdout, is untouched) and counted; the exit summary names each count.
# Exact names only (a malformed name mutes nothing); a line that merely quotes a check-fail is not muted.
declare -A MUTED=() MUTED_CT=()
mute_add() { local n; for n in "$@"; do [[ $n =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && MUTED["$n"]=1; done; }
mute_env=${SEN_WATCH_MUTED:-}; mute_env=${mute_env//,/ }
set -f; mute_add $mute_env; set +f
mute_file="${SEN_WATCH_MUTED_FILE:-$ROOT/scripts/watch-once.muted}"
if [ -r "$mute_file" ] && [ -f "$mute_file" ]; then
  while IFS= read -r ml || [ -n "$ml" ]; do ml=${ml%%#*}; set -f; mute_add $ml; set +f; done < "$mute_file" 2>/dev/null
fi
muted_total=0
MUTED_RE='^\[check-fail\] CHECK ([A-Za-z0-9][A-Za-z0-9._-]*) '
muted_line() {   # 0 (and counted, printed to stderr) when the line is a muted check-fail
  [[ ${#MUTED[@]} -gt 0 && $1 =~ $MUTED_RE && -n ${MUTED[${BASH_REMATCH[1]}]:-} ]] || return 1
  MUTED_CT["${BASH_REMATCH[1]}"]=$(( ${MUTED_CT[${BASH_REMATCH[1]}]:-0} + 1 )); muted_total=$((muted_total + 1))
  printf '%s (muted)\n' "$1" >&2
  return 0
}
muted_summary() {
  [ "$muted_total" -gt 0 ] || return 0
  local n out=""; for n in "${!MUTED_CT[@]}"; do out="$out $n x${MUTED_CT[$n]}"; done
  echo "watch-once: muted $muted_total check-fail line(s) (${out# }); see scripts/watch-once.muted" >&2
}
# HOST MUTES (friction row e92c82e, Sen 12-25 04:10; xreview #678 r1): while a host sleeps, the squire loop of sen-watch
# prints "[squire] squire-watch: ssh <host> failed HH:MM" every ~90 s; the time makes each line new, so the dedupe never
# holds it and the watch ended on a known state every time. A DATED mute per host: "<host> <YYYY-MM-DD>" records ('#'
# comments; a trailing comment after the date is allowed) in SEN_WATCH_MUTED_HOSTS_FILE (default
# $SEN_WATCH_STATE/watch-once-host-muted: a STATE file, since this script rewrites it) and "<host>:<YYYY-MM-DD>" words or
# commas in SEN_WATCH_MUTED_HOSTS. A date is a real calendar date with an exact round trip (`date -d D +%F` gives D back:
# no month 13, no 02-29 outside a leap year); anything else is not a mute record and mutes nothing. Per host the latest
# date given wins, and the mute holds through the end of that date: the date is checked at load AND at every down line,
# so a watch running past midnight lets the line through ("expired"). Only that whole line, for that exact host, is
# muted: printed on stderr with " (muted)" and counted in the exit summary. Sen mode only (the other mode has no squire
# loop). The clock (seconds and the day) is `${WATCH_ONCE_DATE:-date}` (a test seam).
# CONSERVATIVE INVALIDATION, NOT PROOF THE HOST ANSWERED: (a) any other "[squire] " line drops every host mute: a squire ssh
# worked, which is evidence about the squire host only, so other muted hosts lose their mutes too (the squire loop reaches
# one host); that line is still the event. (b) more than WATCH_ONCE_HOST_GAP_SECS (default 300, over three ~90 s loop turns)
# of THIS run without a down line from a muted host, counted from the run's start or its last down line, drops that
# host's mute at its next down line (which then alerts) or at the end of the run. Silence can also be a stalled or dead
# squire loop: either way the mute is dropped, so the error is an extra alert, never a hidden one.
# Dropping a mute removes the dropped hosts' UNDERSTOOD records from the file (the same parser as the loader); comments,
# other hosts and anything not understood are kept byte for byte: an unterminated last line stays unterminated if it is
# kept, and when it is the record removed, every kept line keeps its newline. A file holding a NUL byte is out of
# contract: it is not read (it mutes nothing) and never rewritten. THE REWRITE, step by step, each failure named on
# stderr by its step, with the file kept exactly as it was and the temp file removed (an unchecked `rm -f`: "no temp
# file left" holds when that removal succeeds): refused when the file or its directory is
# a symlink (read, never rewritten); flock on the directory, waiting up to WATCH_ONCE_HOST_LOCK_SECS (default 5); the
# symlink check AGAIN under the lock (a link swapped in while it waited); the file re-read whole (gone, not a regular
# file, unreadable or holding a NUL: no rewrite); an exclusive mktemp file in the same directory, given the file's mode,
# written, and renamed over the file. WATCH_ONCE_HOST_FAULT=read|chmod|write|mv makes that step fail (a test seam).
# TRUSTED BOUNDARY: the state dir's ancestors belong to this user and are trusted; the dir itself and the file are
# checked, before and after the lock. Bash has no directory-relative operations, so a same-user process that swaps a path
# between the second check and the rename is outside what this guards. ONLY WRITERS THAT TAKE THE DIRECTORY LOCK are
# safe: a plain `echo >>` that lands after the re-read can be lost at the rename. The supported way to add or renew a mute:
#   flock "$SEN_WATCH_STATE" sh -c 'printf "%s %s\n" hostA 2026-12-26 >> "$SEN_WATCH_STATE/watch-once-host-muted"'
# No fsync: the rename is atomic (a reader sees the old file or the new one) but not durable across a crash, which can
# leave the old file; a mute file is cheap to write again. The mute is gone for this run whatever the rewrite does (when
# in doubt, PRINT). An env mute is the caller's and comes back with the next run.
declare -A HMUTED=() HDOWN=() HMUTED_CT=()
hmuted_total=0
HOST_GAP="${WATCH_ONCE_HOST_GAP_SECS:-300}"
case "$HOST_GAP" in ''|*[!0-9]*) HOST_GAP=300 ;; esac
HOST_LOCK_SECS="${WATCH_ONCE_HOST_LOCK_SECS:-5}"
case "$HOST_LOCK_SECS" in ''|*[!0-9]*) HOST_LOCK_SECS=5 ;; esac
WO_DATE="${WATCH_ONCE_DATE:-date}"
wo_clock() { read -r CLK_S CLK_D < <("$WO_DATE" '+%s %F' 2>/dev/null); }   # sets CLK_S (epoch) and CLK_D (YYYY-MM-DD)
wo_clock; RUN_START=$CLK_S; TODAY=$CLK_D
HOST_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
HOST_DOWN_RE='^\[squire\] squire-watch: ssh ([A-Za-z0-9][A-Za-z0-9._-]*) failed( [0-9]{2}:[0-9]{2})?$'
hm_valid() {   # hm_valid HOST DATE: a well-formed host and a real calendar date, written exactly as date writes it
  [[ $1 =~ $HOST_RE && $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  [ "$(date -d "$2" +%F 2>/dev/null)" = "$2" ]
}
hm_parse() {   # hm_parse LINE: 0 and PH, PD set when the line is an understood mute record
  local a b c
  read -r a b c <<< "$1"
  [[ -n $a && $a != \#* && ( -z $c || $c == \#* ) ]] || return 1
  hm_valid "$a" "$b" || return 1
  PH=$a; PD=$b
}
hmute_add() {   # hmute_add HOST DATE (already valid): the latest date per host wins; a date before today mutes nothing
  [[ -n ${HMUTED[$1]:-} && ! ${HMUTED[$1]} < $2 ]] && return 0
  [[ $2 < $TODAY ]] || HMUTED["$1"]=$2
}
hmute_file="${SEN_WATCH_MUTED_HOSTS_FILE:-${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-host-muted}"
hm_no_nul() { tr -d '\000' < "$hmute_file" 2>/dev/null | cmp -s -- - "$hmute_file"; }   # 0: read whole, no NUL byte
if [ "$mode" = sen ] && [ -n "$TODAY" ]; then
  hm_env=${SEN_WATCH_MUTED_HOSTS:-}; hm_env=${hm_env//,/ }
  set -f; for hw in $hm_env; do [[ $hw == *:* ]] && hm_valid "${hw%%:*}" "${hw#*:}" && hmute_add "${hw%%:*}" "${hw#*:}"; done; set +f
  if [ -r "$hmute_file" ] && [ -f "$hmute_file" ]; then
    if hm_no_nul; then
      while IFS= read -r hl || [ -n "$hl" ]; do hm_parse "$hl" && hmute_add "$PH" "$PD"; done < "$hmute_file" 2>/dev/null
    else
      echo "watch-once: $hmute_file holds a NUL byte (out of contract): not read, it mutes nothing" >&2
    fi
  fi
fi
HOST_FAULT="${WATCH_ONCE_HOST_FAULT:-}"
hm_keep_lines() {   # HM_KEEP = the file's lines minus the understood records of the hosts in $1 (" a b "); HM_TAIL_NL =
  local data l lines=()   # 1 when the file ended in a newline. Nonzero when it cannot be read whole as a NUL-free file.
  HM_KEEP=(); HM_TAIL_NL=1
  [ -f "$hmute_file" ] && [ ! -L "$hmute_file" ] || return 1
  hm_no_nul || return 1
  data=$(cat -- "$hmute_file" && printf x) || return 1
  data=${data%x}
  [ -n "$data" ] || return 0
  if [[ $data == *$'\n' ]]; then data=${data%$'\n'}; else HM_TAIL_NL=0; fi
  mapfile -t lines <<< "$data"
  local i n=${#lines[@]}
  for ((i = 0; i < n; i++)); do
    l=${lines[i]}
    if hm_parse "$l" && [[ $1 == *" $PH "* ]]; then
      [ "$i" -eq $((n - 1)) ] && HM_TAIL_NL=1   # the unterminated last line itself goes: every kept line had its newline
      continue
    fi
    HM_KEEP+=("$l")
  done
}
hm_link_refused() {   # hm_link_refused DIR DROP: 0 (and said) when the file or its directory is a symlink
  [ -L "$hmute_file" ] || [ -L "$1" ] || return 1
  echo "watch-once: $hmute_file or its directory is a symlink: read, never rewritten; remove the record(s) for$2 by hand" >&2
}
hm_fail() {   # hm_fail WHAT DROP
  echo "watch-once: $1; $hmute_file not rewritten (kept as it was); remove the record(s) for$2 by hand" >&2
}
hm_rewrite() {   # hm_rewrite DIR DROP, under the directory lock
  local tmp l out=
  hm_link_refused "$1" "$2" && return 0   # again under the lock: a link swapped in while it waited
  if ! hm_keep_lines "$2" || [ "$HOST_FAULT" = read ]; then
    hm_fail "cannot read it whole (gone, not a regular file, unreadable, or holding a NUL byte)" "$2"; return 0
  fi
  for l in "${HM_KEEP[@]}"; do out+="$l"$'\n'; done
  [ "$HM_TAIL_NL" = 1 ] || out=${out%$'\n'}   # an unterminated last line stays unterminated
  tmp=$(mktemp -- "$hmute_file.XXXXXX" 2>/dev/null) || { hm_fail "cannot create a temp file beside it" "$2"; return 0; }
  if ! chmod --reference="$hmute_file" -- "$tmp" 2>/dev/null || [ "$HOST_FAULT" = chmod ]; then
    rm -f -- "$tmp"; hm_fail "cannot give the temp file its mode" "$2"; return 0
  fi
  if ! { [ "$HOST_FAULT" != write ] && printf '%s' "$out" > "$tmp"; } 2>/dev/null; then
    rm -f -- "$tmp"; hm_fail "cannot write the temp file" "$2"; return 0
  fi
  if ! { [ "$HOST_FAULT" != mv ] && mv -f -T -- "$tmp" "$hmute_file"; } 2>/dev/null; then
    rm -f -- "$tmp"; hm_fail "cannot rename the temp file over it" "$2"; return 0
  fi
}
host_clear() {   # host_clear REASON HOST...: drop these hosts' mutes, then their records in the file
  local why=$1 h drop=" " dir lk=; shift
  for h in "$@"; do
    unset 'HMUTED[$h]'; drop="$drop$h "
    echo "watch-once: host mute for $h dropped ($why; a conservative invalidation, not proof that it answered)" >&2
  done
  [ -e "$hmute_file" ] || [ -L "$hmute_file" ] || return 0
  dir=$(dirname -- "$hmute_file")
  hm_link_refused "$dir" "$drop" && return 0
  if ! { exec {lk}<"$dir"; } 2>/dev/null || ! flock -w "$HOST_LOCK_SECS" "$lk"; then
    [ -n "$lk" ] && exec {lk}<&-
    hm_fail "cannot lock $dir within ${HOST_LOCK_SECS}s" "$drop"
    return 0
  fi
  hm_rewrite "$dir" "$drop"
  exec {lk}<&-
}
host_muted_line() {   # 0 (and counted, printed to stderr) when the line is a held host-down line
  [ "${#HMUTED[@]}" -gt 0 ] || return 1
  local h
  if [[ $1 =~ $HOST_DOWN_RE ]]; then
    h=${BASH_REMATCH[1]}
    [ -n "${HMUTED[$h]:-}" ] || return 1
    wo_clock
    if [[ -z $CLK_D || ${HMUTED[$h]} < $CLK_D ]]; then
      echo "watch-once: host mute for $h expired (it held through ${HMUTED[$h]})" >&2
      unset 'HMUTED[$h]'; return 1
    fi
    if [ $((CLK_S - ${HDOWN[$h]:-$RUN_START})) -gt "$HOST_GAP" ]; then
      host_clear "no down line for over ${HOST_GAP}s of this watch" "$h"; return 1
    fi
    HDOWN["$h"]=$CLK_S
    HMUTED_CT["$h"]=$(( ${HMUTED_CT[$h]:-0} + 1 )); hmuted_total=$((hmuted_total + 1))
    printf '%s (muted)\n' "$1" >&2
    return 0
  fi
  [[ $1 == "[squire] "* ]] && host_clear "another squire line came through" "${!HMUTED[@]}"
  return 1
}
host_mute_end() {   # at the end of a run: a muted host silent for longer than the gap loses its mute (none load outside sen)
  [ "${#HMUTED[@]}" -gt 0 ] || return 0
  local h gone=(); wo_clock
  for h in "${!HMUTED[@]}"; do [ $((CLK_S - ${HDOWN[$h]:-$RUN_START})) -gt "$HOST_GAP" ] && gone+=("$h"); done
  [ "${#gone[@]}" -eq 0 ] || host_clear "no down line for over ${HOST_GAP}s of this watch" "${gone[@]}"
}
hmuted_summary() {
  [ "$hmuted_total" -gt 0 ] || return 0
  local n out=""; for n in "${!HMUTED_CT[@]}"; do out="$out $n x${HMUTED_CT[$n]}"; done
  echo "watch-once: muted $hmuted_total host-down line(s) (${out# }); see $hmute_file" >&2
}
# HELPER NOTES (friction row 75cbdaa, 12-25 10:28-11:05): sen-watch's stderr is part of this stream, so a helper's own
# diagnostic arrives as a line. The check-fail follower's "check-fail-dedupe: ... left in place" note is printed at every
# follower start; past the dedupe window it came back as a new line and ended five watches with an "event" that was only
# that note. A line that STARTS with one of HELPER_NOTE_PREFIXES is a helper saying it carries on DEGRADED, not an event:
# printed on STDERR with " (note)", never recorded as seen, counted in the exit summary. A line that quotes one (any
# text before it) is an event. The list is every stderr diagnostic that reaches this stream raw (unprefixed) and means
# "still running"; a helper that STOPS (the follower losing its lock, die-with-parent failing to start a command,
# agent-mail refusing a mailbox, a traceback) is not on it and still ends the watch. One entry per message kind:
HELPER_NOTE_PREFIXES=(
  'check-fail-dedupe: '                                        # lib/check-fail-dedupe.py: leftover temp files, state unreadable/corrupt/unwritable, no lock, a future-dated line: it keeps deduping
  'check-fail: state dir cannot hold the follower lock; '      # lib/check-fail-follow.sh warn1 lock: runs without the lock
  'check-fail: flock failed (status '                          # lib/check-fail-follow.sh warn1 flock: runs without the lock
  'check-fail: no fifo can be created; '                       # lib/check-fail-follow.sh warn1 fifo: follows through a plain pipe
)
declare -A NOTE_CT=()
note_total=0
helper_note() {   # 0 (and counted, printed to stderr) when the line is a helper's own diagnostic
  local p
  for p in "${HELPER_NOTE_PREFIXES[@]}"; do
    if [[ $1 == "$p"* ]]; then
      printf '%s (note)\n' "$1" >&2
      NOTE_CT["${p%%:*}"]=$(( ${NOTE_CT[${p%%:*}]:-0} + 1 )); note_total=$((note_total + 1))
      return 0
    fi
  done
  return 1
}
note_summary() {
  [ "$note_total" -gt 0 ] || return 0
  local n out=""; for n in "${!NOTE_CT[@]}"; do out="$out $n x${NOTE_CT[$n]}"; done
  echo "watch-once: $note_total helper note line(s) (${out# }) went to stderr; none ended the watch" >&2
}
# AGENTS PANES: a subagent pane's context reading (the sweep's note for a lane's /agents pane) came to the lead as THE
# event, the same pane and value 8 times in 40 min on 12-25, each a no-op plus a relaunch (Sen 20:40). Matched WHOLE,
# from the start of the line, in the exact shape sen-sweep.sh writes; a line that quotes it or another agents-pane
# outcome is still an event. Its key is "<lane>/agents %N N%"; the log line is "epoch TAB key TAB line", written only
# for a key not already in the log, so a pane at the same value is logged once, across runs. An unwritable log is said
# once per run on stderr; the reading still does not end the watch (it was never an action for the lead).
AGENTS_RE='^\[sweep\] pane ([^ :]+/agents %[0-9]+): ctx ([0-9]+)% \(not the lane.s own pane %[0-9]+: no /compact here\)$'
AGENTS_LOG="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-agents.log"
agents_total=0; agents_new=0; agents_warned=0
agents_pane_line() {   # 0 when the line is a subagent pane's ctx reading (logged once per pane+value)
  [[ $1 =~ $AGENTS_RE ]] || return 1
  local key="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}%"
  agents_total=$((agents_total + 1))
  grep -qsF -- "	$key	" "$AGENTS_LOG" && return 0
  if printf '%s\t%s\t%s\n' "$(date +%s)" "$key" "$1" >> "$AGENTS_LOG" 2>/dev/null; then
    agents_new=$((agents_new + 1))
  elif [ "$agents_warned" = 0 ]; then
    agents_warned=1
    echo "watch-once: cannot write $AGENTS_LOG; the agents-pane reading is still not an event: $1" >&2
  fi
  return 0
}
agents_summary() {
  [ "$agents_total" -gt 0 ] || return 0
  echo "watch-once: $agents_total agents-pane reading(s) ($agents_new new) went to $AGENTS_LOG; none ended the watch" >&2
}
BW_NUDGE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[-+][0-9]{4} from=plan-chat@[A-Za-z0-9._-]+: \[raven [0-9A-Z]{26} task\] flow [0-9a-f]{8}: no raven mailbox for backlog-worker, so this (order|due) nudge stays with you: '
# FAILS THAT ARRIVE TOGETHER (Flow bb4023d7): this loop stopped at its first line and closed the pipe, while the check-fail
# followers had recorded the fails behind it as announced: of 6 that came together 1 to 3 were printed, and the rest only
# when their detail changed. Now the first event, whatever it is, ends the watch (TERM), and what had been sent by then is
# read to the end of the pipe, through the same rules, for DRAIN_SECS at most (a writer that ignores TERM cannot hold it).
# Printed from it: the sources that mark a line as said once its write succeeded, since here every write does (check-fail,
# sent, squire, plan-chat). Any other line is dropped, as before: agent-mail replays its last 10 minutes, the sweep and the
# dispatch line come again, and a line with no prefix is a shell's "Terminated". A new source that marks belongs in the list.
DRAIN_SECS=5; drain_end=0
next_line() {
  [ "$said" = 1 ] || { IFS= read -r line <&3; return; }
  local left=$((drain_end - SECONDS)); [ "$left" -gt 0 ] && IFS= read -r -t "$left" line <&3
}
while next_line; do
  [ -z "$line" ] && continue
  [ "$said" = 0 ] || case "$line" in "[check-fail] "*|"[sent] "*|"[squire] "*|"[plan-chat] "*) ;; *) continue ;; esac
  muted_line "$line" && continue
  host_muted_line "$line" && continue
  helper_note "$line" && continue
  agents_pane_line "$line" && continue
  case "$line" in
    "[plan-chat] [plan-chat · plan-chat system · "*" · msg "*" · ask "*)   # a card echo's head (a lane-note, a move …)
      frame=${line#*" · msg "}; frame=${frame%%" "*}; [[ $frame =~ ^[0-9]+$ ]] || frame=
      continue ;;
    "[plan-chat] [plan-chat · plan-chat system · "*" · ask "*)   # such a head with no msg id: skipped as it always was;
      frame=; continue ;;                                        # no footer is known to be its own (xreview #629 r1)
    "[plan-chat] ↩ plan-chat reply "*)   # a frame's footer; only that skipped head's own one is skipped (Sen 12-23 11:5x:
      # a lane-note is a notice for its lane, never a wake for the lead; ten ended his watch four times in a minute)
      if [ -n "$frame" ] && [[ $line == "[plan-chat] ↩ plan-chat reply $frame \""* ]]; then frame=; continue; fi ;;
  esac
  case "$line" in
    *"CHECK quota-resume"*" ok · "*" panes read, 0 walled"*) continue ;;
    *"CHECK quota-resume warn"*"Claude Code resumes it at"*"not typed into"*) continue ;;  # a seat wall Claude Code resumes by itself; repeats every 2 min
    "[plan-chat] "*" noted on JP's ask "*|"[plan-chat] sen noted on "*) continue ;;  # card-note echoes (mine and lanes')
    *"from=plan-chat@familiar: [raven "*"] plan-chat #"*": a lane-note for the "*) continue ;;  # a lane's own card note, relayed
    *"from=plan-chat@familiar: [raven "*"] plan-chat #"*": a moved for the "*) continue ;;  # a card re-laned to a new owner (12-15 open-work relaning), relayed
    "[plan-chat] Moved to "*" lane: "*) continue ;;  # the plan-chat echo of a card re-laned (12-15 relaning)
    "[plan-chat] (A lane wrote this on JP's ask"*) continue ;;  # card-note boilerplate
    "[plan-chat] (This is to the "*" lane: forward this there; it answers with plan-chat reply "*) continue ;;  # the forward hint under a lane's card note (12-15 14:5x); JP's own lines still come through
    *"from=agent@familiar: [raven "*"] status.realm.watch RECOVERY: "*) continue ;;  # status-page recovery notices (the failures still come through); 12-15 18:4x
    *"[squire] STOP-STANDS "*|*"[squire] SWEEP "*": Squire's result read ("*) continue ;;  # Steward bookkeeping; the NEEDS-JP line itself still comes through raven
    *"QUESTION on screen:"*"PreToolUse:AskUserQuestion hook error"*) continue ;;  # a blocked AskUserQuestion's error line in scrollback, not an open dialog (friction 8900a21); REMOVE when the sweep detector is fixed
    *"[check-fail] CHECK sigil-coverage fail"*|*"[check-fail] CHECK none-yet-rules fail"*) continue ;;  # known daily repeats, owned rows
  esac
  # a backlog-worker row's order or due nudge (~40 a night; the order nudge carries the same note, Flow a6476dcb); the
  # worker's queue and its run summary are the instrument (Flow 2089b2bb, Sen 12-23 03:4x). Matched whole from the
  # start of the line: plan-chat's own envelope, one raven id, one flow id, then the owner, so a JP line, a lane's mail
  # or another lane's nudge that QUOTES it is still printed (xreview #629 r1)
  [[ $line =~ $BW_NUDGE ]] && continue
  case "$line" in
    "[plan-chat]"*) ;;   # JP's channel is never deduped (its watch keeps a cursor and does not replay)
    *) seen_recently "$line" && continue ;;
  esac
  printf '%s\n' "$line"
  [ "$said" = 1 ] || { said=1; drain_end=$((SECONDS + DRAIN_SECS)); kill -TERM "$wpid" 2>/dev/null; }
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
host_mute_end
muted_summary
hmuted_summary
note_summary
agents_summary
[ "$said" = 1 ] && exit 0
echo "watch-once: the $mode watch ended with no event line" >&2
exit 1
