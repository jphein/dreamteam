#!/usr/bin/env bash
# dreamteam — STAMP GUARD  (PreToolUse hook, matcher: Bash|Read)
#
# The speed bump in front of the lead's signed stamp (Sen 2026-12-15 12:03; TOOLING-FRICTION rows 476 and 571).
# The decision lives in scripts/stamp-guard.py (what it blocks, who the lead is, the modes, the bypass: read its
# docstring). Every Bash and Read call reaches it: a substring prefilter missed `gh pr review`, a Read payload spelled
# with other whitespace and a symlink to the key (xreview dt#430 r2 #1, #2); it costs about 40 ms a call. This entry
# FAILS CLOSED when the decision cannot run: a call that names the signer, a key-like path or a comment post is then
# blocked (warn/off modes are still honoured), anything else passes (xreview dt#430 r1 #6; posts added by #470 r1 #3,
# where a FIFO body hung the decision into this fallback and the post went through).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"

# the hook's own timeout is 6 s and a hook that times out lets the call through, so everything here is bounded below
# it: reading the payload (1 s) and the decision (at most 4 s; STAMP_GUARD_TIMEOUT_S may only lower it)
INPUT="$(timeout 1 cat 2>/dev/null || true)"
T="${STAMP_GUARD_TIMEOUT_S:-4}"
[[ "$T" =~ ^[0-9]+$ ]] && [ "$T" -ge 1 ] && [ "$T" -le 4 ] || T=4
KEYNAME="${LEAD_STAMP_KEY:+${LEAD_STAMP_KEY##*/}}"
printf '%s' "$INPUT" | timeout -k 1 "$T" python3 -I "$ROOT/scripts/stamp-guard.py"
rc=$?
case "$rc" in 0|2) exit "$rc" ;; esac
# the decision did not run (no python3, a crash, a timeout, a payload it cannot read): fail closed on the signer, a
# key-like path and any comment post; on an expansion or glob this fallback cannot resolve; and on any word that is
# an existing path resolving to the key directory, the key or the signer, whatever its name (xreview #470 r2 #5: an
# innocently named symlink). Everything else passes.
opaque() {   # 0 when a word of the payload resolves to a protected path, or the payload has $ ` * ? [ in it
  case "$INPUT" in *'$'*|*'`'*|*'*'*|*'?'*|*'['*) return 0 ;; esac
  local cwd="" d k s w r n=0
  [[ "$INPUT" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && cwd="${BASH_REMATCH[1]}"
  d="$(readlink -f -- "$HOME/.config/lead-stamp" 2>/dev/null)"
  k="${LEAD_STAMP_KEY:+$(readlink -f -- "$LEAD_STAMP_KEY" 2>/dev/null)}"
  s="$(readlink -f -- "$ROOT/scripts/lead-stamp" 2>/dev/null)"
  local IFS=$' \t\n"'"'"';|&()<>=,{}'
  local P="${INPUT//\\n/ }"; P="${P//\\t/ }"   # JSON's \n and \t separate words too
  for w in $P; do
    n=$((n + 1)); [ "$n" -gt 400 ] && return 0   # too many words to check inside the bound: fail closed
    case "$w" in "~"|"~/"*) w="$HOME${w#\~}" ;; esac
    [[ "$w" = /* ]] || w="${cwd:-.}/$w"
    [ -e "$w" ] || [ -L "$w" ] || continue
    r="$(readlink -f -- "$w" 2>/dev/null)" || continue
    if [ -n "$d" ] && { [ "$r" = "$d" ] || [[ "$r" = "$d"/* ]]; }; then return 0; fi
    if [ -n "$k" ] && { [ "$r" = "$k" ] || [ "$r" = "${k%/*}" ]; }; then return 0; fi
    if [ -n "$s" ] && [ "$r" = "$s" ]; then return 0; fi
  done
  return 1
}
case "$INPUT" in
  *lead-stamp*|*id_ed25519*|*.config*|*comment*|*review*|*graphql*|*api.github.com*) ;;
  *) if { [ -z "$KEYNAME" ] || [[ "$INPUT" != *"$KEYNAME"* ]]; } && ! opaque; then exit 0; fi ;;
esac
MODE=enforce
grep -Eq '"mode"[[:space:]]*:[[:space:]]*"off"' "$CFG" 2>/dev/null && MODE=off
grep -Eq '"mode"[[:space:]]*:[[:space:]]*"warn"' "$CFG" 2>/dev/null && MODE=warn
[ "$MODE" = off ] && exit 0
echo "${MODE/warn/⚠ (warn mode, not blocking)} DREAMTEAM STAMP GUARD — the stamp guard could not run (rc $rc) on a call that names scripts/lead-stamp, a key-like path or a comment post: failing closed" >&2
[ "$MODE" = warn ] && exit 0
exit 2
