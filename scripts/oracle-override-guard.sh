#!/usr/bin/env bash
# dreamteam — ORACLE OVERRIDE GUARD  (PreToolUse hook, matcher: Bash|Monitor; Flow 96345235, 2026-12-27)
#
# An Oracle writes nothing and overrides no guard (agents/oracle.md). A guard's *_OK override (SYNCED_TREE_OK,
# SECRET_NOTE_OK, any other) is a deliberate step past that guard, and never an Oracle's to take: a delta Oracle set two
# of them to get a probe file past two guards, and the lead ruled that a breach of its read-only role whatever the
# guards then did. This hook refuses a Bash call from an Oracle whose COMMAND (tool_input.command, never the
# description) carries one: NAME=… or NAME+=… anywhere (env NAME=1, bash -c "NAME=1 …" and a comment included), or
# export/declare/typeset/readonly/local naming it. That is the same text the guards that honour an override match: each
# reads the literal NAME=1 in the command (synced-tree-git-guard's *SYNCED_TREE_OK=1*, the leading SECRET_NOTE_OK=1),
# so a grep for that literal text blocks too. Naming the variable without an assignment (grep NAME, a diff) passes, and
# a one-letter name is not an override (os.R_OK, W_OK, X_OK, F_OK). NOT covered, on purpose (r1 Oracle finding 3):
# printf -v, read, a name built from variables, set -a with an env file. No guard reads its override from the
# environment today, so these set nothing a guard honours; a guard that starts reading one must extend this list.
#
# WHO is an Oracle: a payload agent_type naming the oracle persona (oracle, dreamteam:oracle), or the agent id from
# lib/agent-id.sh (the --agent-id ancestry walk; DREAMTEAM_AGENT_ID is its test seam) whose name is oracle or
# oracle-<role>. A name that only contains the word (nebula-oracle-notes) is not one.
# FAIL OPEN on no identity (a main session, an unknowable caller), like the guards beside it.
# Tests: tests/test-oracle-override-guard.sh.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
INPUT="$(timeout 1 cat 2>/dev/null || true)"
case "$INPUT" in *_OK*) ;; *) exit 0 ;; esac
# only the command is judged (r1 Oracle finding 2: a description naming the variable blocked a cat); a payload jq cannot
# read is judged whole, so a read failure blocks rather than passes
CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null)" || CMD="$INPUT"
AT="$(printf '%s' "$INPUT" | jq -r '.agent_type // ""' 2>/dev/null)" || AT=""
is_oracle=0
case "$AT" in
  oracle|dreamteam:oracle) is_oracle=1 ;;
  *)
    . "$ROOT/scripts/lib/agent-id.sh" 2>/dev/null   # missing: no dt_agent_id, AID stays empty, so no Oracle (exit 0 below)
    AID="$(dt_agent_id 2>/dev/null || true)"
    case "${AID%%@*}" in oracle|oracle-*) is_oracle=1 ;; esac ;;
esac
[ "$is_oracle" = 1 ] || exit 0
V='[A-Z][A-Z0-9_]*[A-Z0-9]_OK'                                     # two characters or more before _OK
SET_RE="$V"'\+?='                                               # NAME= or NAME+=, anywhere (env NAME=1 included)
DECL_RE='(^|[^A-Za-z0-9_-])(export|declare|typeset|readonly|local)[[:space:]][^;&|]*'"$V"   # export NAME, with no value
if [[ "$CMD" =~ $SET_RE ]] || [[ "$CMD" =~ $DECL_RE ]]; then
  hit="${BASH_REMATCH[0]}"; name="override"
  [[ "$hit" =~ $V ]] && name="${BASH_REMATCH[0]}"
  echo "🛑 DREAMTEAM ORACLE GUARD — an Oracle overrides no guard: this command carries the override $name (an assignment, or export/declare/typeset/readonly/local naming it; quoted or commented text counts, as the guards that honour it match the text). A guard that blocks your check is a finding: report the blocked command and what it would have shown to your lead. Do not set the override, write a probe file, or route the step through another agent." >&2
  exit 2
fi
exit 0
