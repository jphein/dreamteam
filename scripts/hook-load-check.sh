#!/usr/bin/env bash
# dreamteam — CHECK hook-load: is every live Claude session on this host running the plugin's CURRENT hook set?
# (docs/CHECKS.md; TOOLING-FRICTION row 8b026f9, 2026-12-16; Sen 10:11)
#
#   hook-load-check.sh
#
# A running session reads hooks/hooks.json ONCE, when it starts; a hook entry added or changed later is not live in it
# until /reload-plugins (or a restart). A compaction does not reload. Measured 2026-12-16 on serialhub with a throwaway
# session: a hook added mid-session fired only after /reload-plugins. The stamp-guard (#430) was live in no familiar
# session for about 18 h. A script or config edit needs no reload: each hook runs the script from the tree per call.
#
# A session's hooks were loaded at the later of its process start and the last "Reloaded: ..." line its transcript
# records (Claude Code writes that as a local_command line when /reload-plugins runs). It is STALE when that load is
# not later than hooks.json's last change on this host (ctime: when the file last changed here, whatever mtime a sync
# carried over). A process start is known to about +-1 s, so one within 1 s of the change counts as stale.
#
# Live sessions come from ~/.claude/sessions/<pid>.json: the pid lives, its comm is `claude` or a version number,
# its start time matches the record's procStart (a reused pid is not that session), and the record says interactive.
#
# Line:  CHECK hook-load[-<host>] ok   · 9 live sessions, all loaded after hooks.json changed (12-15 15:45) · hourly, owner Sen
#        CHECK ...                warn · 2 of 9 live sessions loaded before hooks.json changed (12-15 15:45): plan-62 (12-14 07:38), ...; type /reload-plugins in each · ...
#        CHECK ...                fail · hooks.json unreadable | the sessions dir unreadable | bad setting · ...   (unknown is never ok)
# A session whose transcript cannot be found or read is named with "(no transcript)" and counts as stale unless its
# process started after the change: an instrument that cannot see has measured nothing.
#
# Seams (tests): DREAMTEAM_HOOK_LOAD_HOOKS (default <repo>/hooks/hooks.json), DREAMTEAM_HOOK_LOAD_SESSIONS
# (~/.claude/sessions), DREAMTEAM_HOOK_LOAD_PROJECTS (~/.claude/projects), DREAMTEAM_HOOK_LOAD_SCAN_MB (64: how much of
# a transcript's END is searched for its last reload; a reload further back is not seen and the line says so).
# Exit:  0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
[ "$#" -eq 0 ] || { echo "usage: hook-load-check.sh" >&2; exit 22; }

NAME=$(check_name hook-load)
OWNER="hourly, owner Sen"
HOOKS="${DREAMTEAM_HOOK_LOAD_HOOKS:-$ROOT/hooks/hooks.json}"
SESS="${DREAMTEAM_HOOK_LOAD_SESSIONS:-$HOME/.claude/sessions}"
PROJ="${DREAMTEAM_HOOK_LOAD_PROJECTS:-$HOME/.claude/projects}"
SCAN="${DREAMTEAM_HOOK_LOAD_SCAN_MB-64}"
if ! { [[ "$SCAN" =~ ^[1-9][0-9]{0,4}$ ]]; }; then
  check_line "$NAME" fail "the scan setting is not a whole number of MB from 1 to 99999" "$OWNER"; exit $?
fi

if [ -L "$HOOKS" ] || [ ! -f "$HOOKS" ] || [ ! -r "$HOOKS" ]; then
  check_line "$NAME" fail "hooks.json is missing, a symlink or unreadable ($HOOKS)" "$OWNER"; exit $?
fi
changed=$(stat -c %Z -- "$HOOKS" 2>/dev/null)
[[ "$changed" =~ ^[0-9]+$ ]] || { check_line "$NAME" fail "could not read when hooks.json last changed" "$OWNER"; exit $?; }
[ -d "$SESS" ] && [ -r "$SESS" ] && [ -x "$SESS" ] || { check_line "$NAME" fail "the sessions dir is missing or unreadable ($SESS)" "$OWNER"; exit $?; }
btime=$(awk '$1 == "btime" { print $2 }' /proc/stat 2>/dev/null)
tck=$(getconf CLK_TCK 2>/dev/null)
[[ "$btime" =~ ^[0-9]+$ ]] && [[ "$tck" =~ ^[1-9][0-9]*$ ]] || { check_line "$NAME" fail "could not read the boot time or clock tick" "$OWNER"; exit $?; }
when() { date -d "@$1" '+%m-%d %H:%M'; }

starttick() {   # starttick <pid>: field 22 of /proc/<pid>/stat (after the command name, which may hold spaces)
  local s; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  s=${s##*) }; set -- $s; [ "$#" -ge 20 ] || return 1; printf '%s' "${20}"
}

total=0; stale=0; names=""
shopt -s nullglob
for f in "$SESS"/*.json; do
  rec=$(jq -r '[(.pid // "" | tostring), (.sessionId // ""), (.cwd // ""), (.procStart // "" | tostring), (.kind // ""), ((.tmux // "") | split(":")[0]), (.name // "")] | @tsv' "$f" 2>/dev/null) || continue
  IFS=$'\t' read -r pid sid cwd pstart kind tm nm <<< "$rec"
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] && [ -d "/proc/$pid" ] || continue
  comm=$(cat "/proc/$pid/comm" 2>/dev/null) || continue
  [[ "$comm" == claude || "$comm" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
  [ "$kind" = interactive ] || continue
  st=$(starttick "$pid") || continue
  [ -z "$pstart" ] || [ "$pstart" = "$st" ] || continue   # the pid was reused: not that session
  total=$((total + 1))
  started=$(( btime + st / tck ))   # whole seconds, about +-1 s (btime is rounded): within 1 s of the change is stale
  [ "$started" -gt $(( changed + 1 )) ] && continue
  # started before the change: did it reload after it?
  who=${tm:-${nm:-pid $pid}}
  t="$PROJ/$(printf '%s' "$cwd" | sed 's/[^A-Za-z0-9]/-/g')/$sid.jsonl"
  if [ -z "$sid" ] || [ -L "$t" ] || [ ! -f "$t" ] || [ ! -r "$t" ]; then
    stale=$((stale + 1)); names="${names:+$names, }$who ($(when "$started"), no transcript)"; continue
  fi
  ts=$(tail -c "$((SCAN * 1048576))" -- "$t" 2>/dev/null | grep -F '"subtype":"local_command"' | grep -F 'Reloaded: ' \
       | tail -n 1 | jq -r '.timestamp // empty' 2>/dev/null)
  loaded=$started
  if [ -n "$ts" ]; then r=$(date -d "$ts" +%s 2>/dev/null) && [ "$r" -gt "$loaded" ] && loaded=$r; fi
  [ "$loaded" -gt "$changed" ] && continue
  stale=$((stale + 1)); names="${names:+$names, }$who ($(when "$loaded"))"
done

if [ "$stale" -eq 0 ]; then
  check_line "$NAME" ok "$total live sessions, all loaded after hooks.json changed ($(when "$changed"))" "$OWNER"
else
  check_line "$NAME" warn "$stale of $total live sessions loaded before hooks.json changed ($(when "$changed")): $names; type /reload-plugins in each (a reload older than the last ${SCAN} MB of a transcript is not seen)" "$OWNER"
fi
exit $?
