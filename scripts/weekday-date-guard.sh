#!/usr/bin/env bash
# dreamteam — WEEKDAY-DATE GUARD  (PreToolUse hook, matcher: Bash)
#
# Blocks a raven send / agent-mail send / flow order|checkpoint|expect / ask add whose text pairs a weekday with a date
# that `date -d` puts on another weekday ('Mon 12-22' when 12-22 is a Tuesday; the lead's slip of 2026-12-19). The
# decision is scripts/weekday-date-guard.py: read its docstring for what it reads, the year rule, the modes and the
# bypass (WEEKDAY_DATE_OK=1 leading the command).
# FAILS OPEN: this is a correctness speed bump, not a security boundary, so when the decision cannot run (no python3, a
# crash, a timeout) the call passes with one line saying it was not checked.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# bounded below the hook's timeout (5 s): the payload read (1 s) and the decision (3 s)
INPUT="$(timeout 1 cat 2>/dev/null || true)"
# rc 2 is a block only with the decision's own message: python3 itself exits 2 when it cannot open the file
ERR="$(printf '%s' "$INPUT" | timeout -k 1 3 python3 -I -B "$ROOT/scripts/weekday-date-guard.py" 2>&1 >/dev/null)"
rc=$?
if [ "$rc" -eq 0 ]; then [ -n "$ERR" ] && printf '%s\n' "$ERR" >&2; exit 0; fi
if [ "$rc" -eq 2 ] && [[ "$ERR" == "DREAMTEAM WEEKDAY-DATE GUARD"* ]]; then printf '%s\n' "$ERR" >&2; exit 2; fi
echo "dreamteam weekday-date guard could not run (rc $rc; 124 is its 3 s timeout): this call's weekday+date pairs were not checked" >&2
exit 0
