#!/usr/bin/env bash
# dreamteam — STAMP GUARD  (PreToolUse hook, matcher: Bash|Read)
#
# The speed bump in front of the lead's signed stamp (Sen 2026-12-15 12:03; TOOLING-FRICTION rows 476 and 571).
# Every lane posts to GitHub as the same user, and lanes posted the lead's stamp shape
# "xreview: MERGE · <model> · rounds N · <sha>" by accident five times. scripts/lead-stamp now signs the stamp, and
# the infra-PR gate counts only a signed one; this hook stops the accident before it is posted.
#
# WHAT IT BLOCKS (exit 2, one line naming the allowed form):
#   (A) anyone posting a GitHub comment (gh api …/comments, gh pr comment, gh issue comment) whose body, inline or
#       in a -F body=@file / --body-file file, has a line in the stamp shape ("xreview: <OUTCOME>" at a line start,
#       emphasis marks ignored) or starts a line "Lead ruling (Sen". The stamp and the ruling are posted by
#       scripts/lead-stamp only, the lead too: a hand-typed stamp is unsigned. A lane posts its round as
#       "xreview log (lane <name>) round N (head <sha>)" with the VERDICT line verbatim (Sen 09:20).
#   (B) a session that is NOT the lead running scripts/lead-stamp, or touching ~/.config/lead-stamp/ in a Bash
#       command or a Read.
# THE LEAD is decided by its record, never a name: `lead-stamp --am-i-lead --session <this session's id>`
# (lead.session's session id, or this pane is the record's pane; the same strict reading as lane-style-hook.sh).
#
# A SPEED BUMP, NOT A BOUNDARY: it reads command text and named files. Every session runs as the same user with
# sudo; a lane that sets out to forge can. Its job is the accidents, and the signature's job is the evidence.
# Bypass for a deliberate post: lead the command with STAMP_GUARD_OK=1. One line per bypass in
# $DREAMTEAM_STAMPGUARD_LOG (default ~/.claude/state/dreamteam/stamp-guard.log).
# FAIL OPEN only where nothing can be read (a malformed payload, no jq); a body file that cannot be read is let
# through (the post itself would fail). FAIL CLOSED on (B): a lead check that cannot run is "not the lead".
# Mode: config `stampguard.mode` = warn (ships first: logs "WOULD-BLOCK" and lets the call run) | enforce | off
# (the kill switch, logged like a bypass). A missing config or any other value enforces.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"

INPUT="$(cat 2>/dev/null || true)"
case "$INPUT" in *lead-stamp*|*comment*) ;; *) exit 0 ;; esac   # nearly every call leaves here, before any fork
command -v jq >/dev/null 2>&1 || exit 0
TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // ""' 2>/dev/null) || exit 0
SESSION=$(printf '%s' "$INPUT" | jq -r '.session_id // ""' 2>/dev/null) || SESSION=""
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // ""' 2>/dev/null) || CWD=""
LOG="${DREAMTEAM_STAMPGUARD_LOG:-$HOME/.claude/state/dreamteam/stamp-guard.log}"
# mode (Sen 12:20 rollout): "warn" ships first, for a day, so the lead's hand stamps are not blocked before the signer
# has proven itself; "enforce" after the lead's first signed stamp verifies; "off" is the kill switch. A missing config,
# a missing key or any other value ENFORCES.
MODE=$(jq -r '.stampguard.mode // "enforce"' "$CFG" 2>/dev/null || echo enforce)
case "$MODE" in warn|off) ;; *) MODE=enforce ;; esac

is_lead() { python3 -I "$ROOT/scripts/lead-stamp" --am-i-lead --session "$SESSION" >/dev/null 2>&1; }
note() {   # note <why> <text>: the one line a bypass leaves
  local c="${2//[$'\n\r\t']/ }" now
  printf -v now '%(%F %T)T' -1
  { { [ -d "${LOG%/*}" ] || mkdir -p "${LOG%/*}"; } && printf '%s stamp-guard ALLOWED %s cmd=%s\n' "$now" "$1" "${c:0:300}" >> "$LOG"; } 2>/dev/null \
    || printf '%s stamp-guard ALLOWED %s\n' "$now" "$1" >&2
}
block() {  # block <message> <text>
  if [ "$MODE" = off ]; then note "bypass=stampguard.mode=off" "$2"; exit 0; fi
  if [ "$MODE" = warn ]; then   # would block: logged, and said on stderr, but the call runs
    note "WOULD-BLOCK mode=warn" "$2"
    echo "⚠ DREAMTEAM STAMP GUARD (warn mode, not blocking) — $1" >&2
    exit 0
  fi
  echo "🛑 DREAMTEAM STAMP GUARD — $1" >&2
  exit 2
}

if [ "$TOOL" = "Read" ]; then
  FP=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // ""' 2>/dev/null) || exit 0
  case "$FP" in */.config/lead-stamp|*/.config/lead-stamp/*)
    is_lead || block "~/.config/lead-stamp/ holds the lead's signing key; only the lead reads it" "$FP" ;;
  esac
  exit 0
fi
[ "$TOOL" = "Bash" ] || exit 0
CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null) || exit 0
[ -n "$CMD" ] || exit 0
BYPASS=0
[[ "$CMD" =~ ^[[:space:]]*STAMP_GUARD_OK=1[[:space:]] ]] && BYPASS=1

# (B) the signer and its key: the lead only
if [[ "$CMD" =~ (^|[^[:alnum:]_.-])lead-stamp([[:space:]]|$|[\"\';|\&\)]) ]] || [[ "$CMD" == *".config/lead-stamp"* ]]; then
  if ! is_lead; then
    [ "$BYPASS" = 1 ] && { note "bypass=STAMP_GUARD_OK=1 (B)" "$CMD"; exit 0; }
    block "scripts/lead-stamp and ~/.config/lead-stamp/ are the lead's (by lead.session); a lane posts its round as 'xreview log (lane <name>) round N (head <sha>)' with the VERDICT line verbatim" "$CMD"
  fi
  exit 0   # the lead running its own signer: the signer posts, this command does not
fi

# (A) a comment post carrying the stamp or ruling shape, by anyone
[[ "$CMD" =~ gh[[:space:]]+(api|pr[[:space:]]+comment|issue[[:space:]]+comment) ]] || exit 0
[[ "$CMD" == *comment* ]] || exit 0
SHAPE='^[[:space:]]*[*_`>]*[[:space:]]*[Xx]-?[Rr][Ee][Vv][Ii][Ee][Ww][[:space:]]*:[[:space:]]*(MERGE|DO-NOT-MERGE|MERGE-AFTER-FIXES|NO-GO|GO|BLOCK|APPROVED?|CLEAN|HOLD)([^A-Za-z-]|$)|^[[:space:]]*[*_]*Lead ruling \(Sen'
hit=""
# inline text: the command itself (a -f body='…' or --body "…"); \n escapes inside it count as line starts
if printf '%s\n' "$CMD" | sed -e 's/\\n/\n/g' -e "s/body=[\$]\{0,1\}[\"']\{0,1\}/\n/g" -e "s/--body[[:space:]]*[\$]\{0,1\}[\"']\{0,1\}/\n/g" \
     | grep -Eq "$SHAPE"; then hit="the command text"; fi
# files named as the body
if [ -z "$hit" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    f="${f/#\~/$HOME}"
    case "$f" in /*) ;; *) [ -n "$CWD" ] && f="$CWD/$f" ;; esac
    if [ -f "$f" ] && [ -r "$f" ] && head -c 200000 -- "$f" | grep -Eq "$SHAPE"; then hit="$f"; break; fi
  done < <(printf '%s\n' "$CMD" | grep -oE '(body=@|--body-file[= ]+|-F[[:space:]]+body=@)[^[:space:];|&)]+' \
             | sed -E 's/^(-F[[:space:]]+)?body=@//; s/^--body-file[= ]+//; s/^["'"'"']//; s/["'"'"']$//')
fi
[ -n "$hit" ] || exit 0
[ "$BYPASS" = 1 ] && { note "bypass=STAMP_GUARD_OK=1 (A)" "$CMD"; exit 0; }
block "this comment ($hit) carries the lead's stamp or ruling shape, and a hand-typed one is unsigned. The lead posts it with scripts/lead-stamp <owner/repo#N> (or --ruling <id> --text-file <f>); a lane posts 'xreview log (lane <name>) round N (head <sha>)' with the VERDICT line verbatim" "$CMD"
