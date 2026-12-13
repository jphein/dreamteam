#!/usr/bin/env bash
# dreamteam — the compaction log (plan FRICTION 265, Sen 2026-12-12 18:58). compact-guard.sh runs this on PreCompact,
# under a hard deadline (timeout -k), with the hook's JSON payload on stdin. It appends one JSON line to
# $DREAMTEAM_STATE/compactions-<host>.jsonl: ts, event, trigger, session_id, host, tmux session:window, project (the
# cwd's base name). Never transcript text or its path. Append, count and trim run under one lock on a separate stable
# file ($log.lock), so a trim can't drop another session's line. Past COMPACT_LOG_MAX plus a fifth (a soft cap, so it
# isn't rewritten every time) it keeps the newest COMPACT_LOG_MAX. Prints nothing on stdout; any failure is ONE line
# on stderr and exit 0. Limits, stated: the host name is the short name, sanitised (two hosts with one short name
# would share a file); a lock not taken within 1 s skips this line (said on stderr) rather than wait.
set -uo pipefail
say() { echo "compact-guard: compaction log: $1" >&2; exit 0; }
STATE="${DREAMTEAM_STATE:?}"
IN="$(cat 2>/dev/null || true)"
jf() { printf '%s' "$IN" | jq -r "$1 // empty" 2>/dev/null; }
host="$(hostname -s 2>/dev/null || uname -n 2>/dev/null || echo unknown)"
host="$(printf '%s' "$host" | tr -cd 'A-Za-z0-9._-' | cut -c1-64)"
case "$host" in ''|.|..) host=unknown;; esac
log="$STATE/compactions-$host.jsonl"
max="${COMPACT_LOG_MAX:-2000}"
case "$max" in ''|*[!0-9]*) max=2000;; esac
[ "${#max}" -le 6 ] || max=2000
max=$((10#$max)); [ "$max" -ge 10 ] || max=10           # decimal (08 is not octal), 10..999999
tmx=""
if [ -n "${TMUX:-}" ] && command -v tmux >/dev/null 2>&1; then
  tmx="$(timeout -k 1 2 tmux display-message -p '#S:#I' 2>/dev/null | head -1 | cut -c1-80)" || tmx=""
fi
cwd="$(jf '.cwd')"; [ -n "$cwd" ] || cwd="$PWD"
line="$(jq -cn --arg ts "$(date -Iseconds)" --arg ev "$(jf '.hook_event_name')" --arg tr "$(jf '.trigger // .matcher')" \
          --arg sid "$(jf '.session_id')" --arg host "$host" --arg tmux "$tmx" --arg project "$(basename -- "$cwd")" \
          '{ts:$ts, event:$ev, trigger:$tr, session_id:$sid, host:$host, tmux:$tmux, project:$project}' 2>/dev/null)" \
  && [ -n "$line" ] || say "couldn't build the line"
[ "${#line}" -le 2048 ] || say "line too long, skipped"
{ exec 9>>"$log.lock"; } 2>/dev/null || say "couldn't open $log.lock"   # the group: stderr stays ours
if command -v flock >/dev/null 2>&1; then
  flock -w 1 9 2>/dev/null || say "another session holds $log.lock; this line skipped"
fi
[ ! -e "$log" ] || [ -f "$log" ] || say "$log is not a regular file"
{ printf '%s\n' "$line" >> "$log"; } 2>/dev/null || say "couldn't append to $log"
n="$(wc -l < "$log" 2>/dev/null)" || n=0
if [ "${n:-0}" -gt $((max + max / 5)) ]; then
  tmp="$(mktemp "$log.XXXXXX" 2>/dev/null)" || say "couldn't trim $log (no temp file)"
  d="${COMPACT_LOG_TEST_DELAY:-}"                         # tests only: widen the trim window to prove the lock
  case "$d" in 0.[0-9]|0.[0-9][0-9]) ;; *) d="";; esac
  if { tail -n "$max" "$log" > "$tmp" && { [ -z "$d" ] || sleep "$d"; } && mv -f "$tmp" "$log"; } 2>/dev/null; then :; else
    rm -f -- "$tmp"; say "couldn't trim $log"
  fi
fi
exit 0
