#!/usr/bin/env bash
# dreamteam — STAMP GUARD  (PreToolUse hook, matcher: Bash|Read)
#
# The speed bump in front of the lead's signed stamp (Sen 2026-12-15 12:03; TOOLING-FRICTION rows 476 and 571).
# The decision lives in scripts/stamp-guard.py (what it blocks, who the lead is, the modes, the bypass: read its
# docstring). Every Bash and Read call reaches it: a substring prefilter missed `gh pr review`, a Read payload spelled
# with other whitespace and a symlink to the key (xreview dt#430 r2 #1, #2); it costs about 40 ms a call. This entry
# FAILS CLOSED when the decision cannot run: every Bash call is then blocked, and a Read of the key or the signer
# (warn/off modes are still honoured; xreview dt#430 r1 #6, #470 r1 #3 and r3 #4).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"

# the hook's own timeout is 6 s and a hook that times out lets the call through, so everything here is bounded below
# it: reading the payload (1 s) and the decision (at most 4 s; STAMP_GUARD_TIMEOUT_S may only lower it)
INPUT="$(timeout 1 cat 2>/dev/null || true)"
T="${STAMP_GUARD_TIMEOUT_S:-4}"
[[ "$T" =~ ^[0-9]+$ ]] && [ "$T" -ge 1 ] && [ "$T" -le 4 ] || T=4
printf '%s' "$INPUT" | timeout -k 1 "$T" python3 -I "$ROOT/scripts/stamp-guard.py"
rc=$?
case "$rc" in 0|2) exit "$rc" ;; esac
# the decision did not run (no python3, a crash, a timeout, a payload it cannot read): a Bash call fails closed,
# whatever it names, because this fallback cannot trace a cd, a quote or an alias (xreview #470 r3 #4; Sen 04:41: a
# guard that cannot run blocks, with a clear message). A Read names one path: it is resolved, and blocked only when
# it is the key directory, the key or the signer (so the config that sets warn mode stays readable).
protected() {   # 0 when path $1 (relative to cwd $2) resolves to the key directory, the key or the signer
  local w="$1" d k s r
  case "$w" in "~"|"~/"*) w="$HOME${w#\~}" ;; esac
  [[ "$w" = /* ]] || w="${2:-.}/$w"
  r="$(readlink -m -- "$w" 2>/dev/null)" || return 0
  d="$(readlink -m -- "$HOME/.config/lead-stamp" 2>/dev/null)"
  k="${LEAD_STAMP_KEY:+$(readlink -m -- "$LEAD_STAMP_KEY" 2>/dev/null)}"
  s="$(readlink -m -- "$ROOT/scripts/lead-stamp" 2>/dev/null)"
  if [ -n "$d" ] && { [ "$r" = "$d" ] || [[ "$r" = "$d"/* ]]; }; then return 0; fi
  if [ -n "$k" ] && { [ "$r" = "$k" ] || [ "$r" = "${k%/*}" ]; }; then return 0; fi
  [ -n "$s" ] && [ "$r" = "$s" ]
}
WHAT="a Bash call"
if [[ "$INPUT" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"Read\" ]]; then
  WHAT="a Read of a protected path"
  if [[ "$INPUT" =~ \"file_path\"[[:space:]]*:[[:space:]]*\"([^\"\\]*)\" ]]; then
    fp="${BASH_REMATCH[1]}" cwd=""
    [[ "$INPUT" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"\\]*)\" ]] && cwd="${BASH_REMATCH[1]}"
    if [[ "$fp" != /* && "$fp" != "~"* && -z "$cwd" ]]; then
      WHAT="a Read of a relative path whose cwd this fallback cannot parse (use an absolute path)"   # r4 #5
    else
      protected "$fp" "$cwd" || exit 0
    fi
  else
    WHAT="a Read whose path this fallback cannot parse"
  fi
fi
MODE=enforce
grep -Eq '"mode"[[:space:]]*:[[:space:]]*"off"' "$CFG" 2>/dev/null && MODE=off
grep -Eq '"mode"[[:space:]]*:[[:space:]]*"warn"' "$CFG" 2>/dev/null && MODE=warn
[ "$MODE" = off ] && exit 0
echo "${MODE/warn/⚠ (warn mode, not blocking)} DREAMTEAM STAMP GUARD — the stamp guard could not run (rc $rc; 124 is its 4 s timeout), so $WHAT is blocked (fail closed). To proceed: retry; if it times out again, split the command into simpler calls (no very long loops or globs); if it keeps failing, scripts/stamp-guard.py is broken: tell the lead" >&2
[ "$MODE" = warn ] && exit 0
exit 2
