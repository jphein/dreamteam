#!/usr/bin/env bash
# dreamteam — the last-compaction stamp (plan FRICTION 266, the lead's order 2026-12-19). compact-guard.sh runs this on
# PostCompact, under a hard deadline (timeout -k), with the hook's JSON payload on stdin. It writes ONE small file per
# session, $DREAMTEAM_STATE/last-compaction/<session_id>.json, holding {ts, epoch, session_id, host, tmux, project,
# trigger} for that session's latest compaction, so a page (the plan's Hearth) can show when each session's picture was
# last rebuilt from a summary. Never transcript text or its path.
# - The file is replaced whole: a temp file beside it (mktemp, exclusive create), then a rename (mv -T: a directory or
#   a link at the name is replaced or refused, never written through), so a reader never sees half a file.
# - A session id that is not 1-128 of [A-Za-z0-9_-] is not a file name here: no stamp (said).
# - A stamp dir that is a link, or not a directory, is refused (said); nothing is written through it.
# - Stamps not rewritten in COMPACT_STAMP_DAYS (default 30, 1..3650) days are removed, and so is a temp file a KILL left
#   (older than 10 minutes); nothing else in the dir is touched.
# Prints nothing on stdout; any failure is ONE line on stderr and exit 0 (a compaction is never blocked or changed).
# Limits, stated: the host name is the short name, sanitised; the file is mode 0644 (none of its fields is secret) and
# the reader is trusted to be the same user or a reader of this state dir.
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
case "$days" in ''|*[!0-9]*) days=30;; esac
[ "${#days}" -le 4 ] || days=30
days=$((10#$days)); [ "$days" -ge 1 ] && [ "$days" -le 3650 ] || days=30
tmx=""
if [ -n "${TMUX:-}" ] && command -v tmux >/dev/null 2>&1; then
  tmx="$(timeout -k 1 2 tmux display-message -p '#S:#I' 2>/dev/null | head -1 | cut -c1-80)" || tmx=""
fi
cwd="$(jf '.cwd')"; [ -n "$cwd" ] || cwd="$PWD"
now="$(date +%s)"
line="$(jq -cn --arg ts "$(date -d "@$now" -Iseconds)" --argjson epoch "$now" --arg sid "$sid" --arg host "$host" \
          --arg tmux "$tmx" --arg project "$(basename -- "$cwd")" --arg tr "$(jf '.trigger // .matcher')" \
          '{ts:$ts, epoch:$epoch, session_id:$sid, host:$host, tmux:$tmux, project:$project, trigger:$tr}' 2>/dev/null)" \
  && [ -n "$line" ] || say "couldn't build the stamp"
[ "${#line}" -le 2048 ] || say "stamp too long, skipped"
[ ! -L "$dir" ] || say "$dir is a symlink; no stamp"
[ -d "$dir" ] || mkdir -m 0755 -- "$dir" 2>/dev/null || say "couldn't create $dir"
[ -d "$dir" ] && [ ! -L "$dir" ] || say "$dir is not a directory; no stamp"
tmp=""
trap 'case "$tmp" in "$dir"/.stamp.*) rm -f -- "$tmp";; esac; exit 0' TERM INT HUP
tmp="$(mktemp "$dir/.stamp.XXXXXX" 2>/dev/null)" || say "couldn't create a temp file in $dir"
if { printf '%s\n' "$line" > "$tmp" && chmod 0644 -- "$tmp" && mv -fT -- "$tmp" "$dir/$sid.json"; } 2>/dev/null; then
  tmp=""
else
  rm -f -- "$tmp"; say "couldn't write $dir/$sid.json"
fi
find "$dir" -mindepth 1 -maxdepth 1 -type f \( \( -name '*.json' -mtime "+$((days - 1))" \) -o \( -name '.stamp.*' -mmin +10 \) \) \
  -delete 2>/dev/null || true
exit 0
