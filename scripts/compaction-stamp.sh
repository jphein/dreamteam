#!/usr/bin/env bash
# dreamteam — the last-compaction stamp (plan FRICTION 266, the lead's order 2026-12-19). compact-guard.sh runs this on
# PostCompact, under a hard deadline (timeout -k), with the hook's JSON payload on stdin. It writes ONE small file per
# session, $DREAMTEAM_STATE/last-compaction/<session_id>.json, holding {ts, epoch, session_id, host, tmux, project,
# trigger} for that session's latest compaction, so a page (the plan's Hearth) can show when each session's picture was
# last rebuilt from a summary. Never transcript text or its path.
# - A "stamp" is a regular file (not a link) named <sid>.json for a valid sid, under 4 KiB, holding exactly one JSON
#   object with exactly those seven fields, string values except a numeric epoch, and session_id equal to <sid>.
# - The file is replaced whole: a temp file beside it (mktemp, exclusive create), then a rename (mv -T), so a reader
#   never sees half a file. Something already at <sid>.json is replaced only when it is a stamp; anything else there
#   (a directory, a link, any other file) is left as it is (said).
# - A session id that is not 1-128 of [A-Za-z0-9_-] is not a file name here: no stamp (said).
# - A stamp dir that is a link, or not a directory, is refused (said); nothing is written through it.
# - Pruning removes only stamps not rewritten in COMPACT_STAMP_DAYS days (default 30; a number outside 1..3650 is taken
#   as the nearer end, anything else as 30) and temps of ours over 10 minutes old. A temp is ours only by name AND
#   content: a regular file named .stamp.XXXXXX (6 letters or digits) holding a stamp, the one thing this script writes
#   into it (the shape above, with a valid session id). Every other file in the dir stays: notes.json, malformed
#   *.json, and any file under a temp's name that does not hold a stamp.
# - Temps: a TERM, INT or HUP removes the temp; a KILL cannot be caught and can leave one, and so can a signal in the
#   instant before mktemp's name is recorded. The next run's prune removes such a temp once it is over 10 minutes old
#   when it holds the stamp; one left before the stamp was written into it (empty) is not provably ours and stays.
# - The tmux lookup ends after 2 s, or sooner by COMPACT_STAMP_DEADLINE_MS (epoch ms, set by compact-guard.sh: the end
#   of this run), less 100 ms; under 50 ms left, no lookup (tmux "").
# Prints nothing on stdout; any failure (a prune failure too) is ONE line on stderr and exit 0 (a compaction is never
# blocked or changed).
# Trust, stated: the state dir and every directory above it are trusted. The link and type checks here are path checks
# made by this user, not confinement: a process of the same user that swaps a directory between a check and a write is
# not a boundary this script defends. Limits: the host name is the short name, sanitised; the file is mode 0644 (none of
# its fields is secret) and the reader is trusted to be the same user or a reader of this state dir.
set -uo pipefail
say() { printf 'compact-guard: compaction stamp: %s\n' "$(printf '%s' "$1" | tr '\n\r' '  ' | cut -c1-300)" >&2; exit 0; }
[ -n "${DREAMTEAM_STATE:-}" ] || say "no state dir given (DREAMTEAM_STATE)"
dir="$DREAMTEAM_STATE/last-compaction"
IN="$(cat 2>/dev/null || true)"
jf() { printf '%s' "$IN" | jq -r "$1 // empty" 2>/dev/null; }
sid="$(jf '.session_id')"
[[ "$sid" =~ ^[A-Za-z0-9_-]{1,128}$ ]] || say "no usable session id in the payload; no stamp"
host="$(hostname -s 2>/dev/null || uname -n 2>/dev/null || echo unknown)"
host="$(printf '%s' "$host" | tr -cd 'A-Za-z0-9._-' | cut -c1-64)"
case "$host" in ''|.|..) host=unknown;; esac
days="${COMPACT_STAMP_DAYS:-30}"
[[ "$days" =~ ^-?[0-9]+$ ]] || days=30
case "$days" in -*) days=0;; esac
days="${days#"${days%%[!0]*}"}"; days="${days:-0}"
if [ "${#days}" -gt 4 ] || [ "$days" -gt 3650 ]; then days=3650; elif [ "$days" -lt 1 ]; then days=1; fi
tmx=""
if [ -n "${TMUX:-}" ] && command -v tmux >/dev/null 2>&1; then
  tl=2000
  if [[ "${COMPACT_STAMP_DEADLINE_MS:-}" =~ ^[0-9]{1,16}$ ]]; then
    t="${EPOCHREALTIME:-}"; t="${t//[!0-9]/}"; if [ -n "$t" ]; then t=$((10#$t / 1000)); else t=$(($(date +%s) * 1000)); fi
    r=$((10#$COMPACT_STAMP_DEADLINE_MS - t - 100)); [ "$r" -ge "$tl" ] || tl=$r
  fi
  if [ "$tl" -ge 50 ]; then
    printf -v tls '%d.%03d' $((tl / 1000)) $((tl % 1000))
    tmx="$(timeout -k 0.2 "$tls" tmux display-message -p '#S:#I' 2>/dev/null | head -1 | cut -c1-80)" || tmx=""
  fi
fi
cwd="$(jf '.cwd')"; [ -n "$cwd" ] || cwd="$PWD"
now="$(date +%s)"
line="$(jq -cn --arg ts "$(date -d "@$now" -Iseconds)" --argjson epoch "$now" --arg sid "$sid" --arg host "$host" \
          --arg tmux "$tmx" --arg project "$(basename -- "$cwd")" --arg tr "$(jf '.trigger // .matcher')" \
          '{ts:$ts, epoch:$epoch, session_id:$sid, host:$host, tmux:$tmux, project:$project, trigger:$tr}' 2>/dev/null)" \
  && [ -n "$line" ] || say "couldn't build the stamp"
[ "${#line}" -le 2048 ] || say "stamp too long, skipped"
# is_stamp <path> <sid>: the path is a stamp for that session (the definition in the header); an empty <sid>: a stamp for
# any valid session id (how a temp of ours is told from any other file under a temp's name). The id's anchors are \A and
# \z: jq's ^ and $ also match at a newline, so "sid\n" passed them (xreview #543 r3).
is_stamp() {
  local sz
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  sz="$(stat -c %s -- "$1" 2>/dev/null)" && [ "$sz" -le 4096 ] || return 1
  jq -se --arg s "$2" 'length == 1 and (.[0] | type == "object"
      and (keys == ["epoch","host","project","session_id","tmux","trigger","ts"])
      and (.session_id | type == "string")
      and (if $s == "" then (.session_id | test("\\A[A-Za-z0-9_-]{1,128}\\z")) else .session_id == $s end)
      and (.epoch | type == "number")
      and ([.ts, .host, .tmux, .project, .trigger] | all(type == "string")))' < "$1" >/dev/null 2>&1
}
[ ! -L "$dir" ] || say "$dir is a symlink; no stamp"
[ -d "$dir" ] || mkdir -m 0755 -- "$dir" 2>/dev/null || say "couldn't create $dir"
[ -d "$dir" ] && [ ! -L "$dir" ] || say "$dir is not a directory; no stamp"
dest="$dir/$sid.json"
if [ -e "$dest" ] || [ -L "$dest" ]; then is_stamp "$dest" "$sid" || say "$dest is there and is not a stamp; not replaced"; fi
tmp=""
trap 'case "$tmp" in "$dir"/.stamp.*) rm -f -- "$tmp";; esac; exit 0' TERM INT HUP
tmp="$(mktemp "$dir/.stamp.XXXXXX" 2>/dev/null)" || say "couldn't create a temp file in $dir"
if { printf '%s\n' "$line" > "$tmp" && chmod 0644 -- "$tmp" && mv -fT -- "$tmp" "$dest"; } 2>/dev/null; then
  tmp=""
else
  rm -f -- "$tmp"; say "couldn't write $dest"
fi
# prune: stamps older than $days days and temps of ours (name AND stamp content) over 10 minutes old, nothing else
fails=0
for f in "$dir"/*.json "$dir"/.stamp.*; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  b="${f##*/}"
  m="$(stat -c %Y -- "$f" 2>/dev/null)" || { fails=$((fails + 1)); continue; }
  case "$b" in
    .stamp.*) [[ "$b" =~ ^\.stamp\.[A-Za-z0-9]{6}$ ]] && [ $((now - m)) -gt 600 ] && is_stamp "$f" "" || continue ;;
    *) [[ "$b" =~ ^[A-Za-z0-9_-]{1,128}\.json$ ]] && [ $((now - m)) -ge $((days * 86400)) ] && is_stamp "$f" "${b%.json}" || continue ;;
  esac
  rm -f -- "$f" 2>/dev/null || fails=$((fails + 1))
done
[ "$fails" = 0 ] || say "couldn't prune $fails old file(s) in $dir"
exit 0
