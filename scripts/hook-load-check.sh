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
# a transcript's END is searched for its last reload; a reload further back is not seen and the line says so),
# DREAMTEAM_HOOK_LOAD_MARGIN (1: seconds after the change within which a process start still counts as before it).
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
MARGIN="${DREAMTEAM_HOOK_LOAD_MARGIN-1}"
if ! { [[ "$SCAN" =~ ^[1-9][0-9]{0,4}$ ]]; }; then
  check_line "$NAME" fail "the scan setting is not a whole number of MB from 1 to 99999" "$OWNER"; exit $?
fi
if ! [[ "$MARGIN" =~ ^(0|[1-9][0-9]{0,4})$ ]]; then
  check_line "$NAME" fail "the margin setting is not a whole number of seconds from 0 to 99999" "$OWNER"; exit $?
fi

# The judgement is scripts/lib/hook_load.py (JSON parsed as JSON, unknown kept apart from "not live"; xreview #475 r1).
# Its own failure (no python3, a crash, no line, a line of another shape) is a fail line, never ok.
out=$(python3 -I "$ROOT/scripts/lib/hook_load.py" "$HOOKS" "$SESS" "$PROJ" "$SCAN" "$MARGIN" 2>/dev/null); rc=$?
st=${out%%$'\t'*}; fact=${out#*$'\t'}
if [ "$rc" -ne 0 ] || [ "$out" = "$st" ] || [[ "$out" == *$'\n'* ]] || ! [[ "$st" =~ ^(ok|warn|fail)$ ]] || [ -z "$fact" ]; then
  check_line "$NAME" fail "the reader failed (exit $rc), so nothing was judged" "$OWNER"; exit $?
fi
check_line "$NAME" "$st" "$fact" "$OWNER"
exit $?
