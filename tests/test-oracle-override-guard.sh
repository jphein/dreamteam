#!/usr/bin/env bash
# dreamteam — oracle-override-guard (Flow 96345235, 2026-12-27): an Oracle writes nothing and overrides no guard.
# A delta Oracle set SYNCED_TREE_OK and SECRET_NOTE_OK to get a probe file past two guards; the lead ruled that a
# breach of its read-only role whatever the guards then did. This guard refuses a Bash call from an Oracle (agent id
# oracle-<role>@<team>, or a payload agent_type naming the oracle persona) that SETS a *_OK override. Reading or
# naming one (grep, a diff) passes, and so does the same call from any other agent or from a main session.
# Identity comes from the DREAMTEAM_AGENT_ID seam of lib/agent-id.sh; every payload is fed as hook JSON, never run.
# Hermetic (r1 Oracle finding 1): the guard walks the process ancestry for --agent-id when the seam is empty, so a run
# from inside an Oracle found the Oracle's own id. The no-teammate cases pass the seam "-" (an id that is no teammate,
# so the walk never runs), and the whole file re-runs itself once with --agent-id oracle-sim@test on its own command
# line: every case must hold with an Oracle as an ancestor.
# (no set -u: the helpers take optional 4th and 5th arguments)
set -o pipefail
case " $* " in *" --agent-id oracle-sim@test "*) ;; *) exec bash "$0" --agent-id oracle-sim@test ;; esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/scripts/oracle-override-guard.sh"
f=0; n=0
ok(){ n=$((n+1)); echo "  ok: $1"; }; bad(){ n=$((n+1)); echo "  FAIL: $1"; f=1; }
payload(){ jq -cn --arg c "$1" --arg t "$2" --arg d "$3" '{tool_name:"Bash",tool_input:({command:$c} + (if $d == "" then {} else {description:$d} end))} + (if $t == "" then {} else {agent_type:$t} end)'; }
rc_of(){ payload "$2" "$3" "$4" | DREAMTEAM_AGENT_ID="$1" bash "$G" >/dev/null 2>&1; echo $?; }
blocks(){ [ "$(rc_of "$2" "$3" "$4" "$5")" = 2 ] && ok "blocks ($1)" || bad "should block ($1): [$2] $3"; }
passes(){ [ "$(rc_of "$2" "$3" "$4" "$5")" = 0 ] && ok "passes ($1)" || bad "should pass ($1): [$2] $3"; }
O=oracle-fam-delta@session-1
blocks 'an env prefix, the exact breach' "$O" 'SYNCED_TREE_OK=1 SECRET_NOTE_OK=1 bash probe.sh'
blocks 'export with a value' "$O" 'export SECRET_NOTE_OK=1; cat notes.md'
blocks 'export without a value' "$O" 'SYNCED_TREE_OK=1; export SYNCED_TREE_OK'
blocks 'under env' "$O" 'env SYNCED_TREE_OK=1 git status'
blocks 'declare -x' "$O" 'declare -x SECRET_NOTE_OK=1; true'
blocks 'after a cd in a chain' "$O" 'cd /x && SYNCED_TREE_OK=1 git log -1'
blocks 'in a subshell' "$O" '(SYNCED_TREE_OK=1 git status)'
blocks 'any guard override, not only the two' "$O" 'GRAPH_WRITE_OK=1 ./x.sh'
blocks 'an append' "$O" 'SYNCED_TREE_OK+=1 git status'
blocks 'declare -x with no value' "$O" 'declare -x SECRET_NOTE_OK; true'
blocks 'typeset' "$O" 'typeset -x SECRET_NOTE_OK; true'
blocks 'readonly' "$O" 'readonly SECRET_NOTE_OK; true'
blocks 'local' "$O" 'f(){ local SECRET_NOTE_OK; }; f'
blocks 'export of a list' "$O" 'export FOO=1 SYNCED_TREE_OK'
blocks 'an oracle with no role slug' 'oracle@session-1' 'SYNCED_TREE_OK=1 git status'
blocks 'the payload names the oracle persona, no agent id' '-' 'SYNCED_TREE_OK=1 git status' 'dreamteam:oracle'
blocks 'the payload names the bare oracle type, no agent id' '-' 'SYNCED_TREE_OK=1 git status' 'oracle'
passes 'an Oracle reading the override name' "$O" 'grep -n SYNCED_TREE_OK hooks/synced-tree-git-guard.sh'
passes 'an Oracle reading a diff' "$O" 'git diff origin/main -- hooks/ | grep -c _OK'
passes 'os.R_OK is not an override' "$O" "python3 -c 'import os; print(os.access(\"/\", os.R_OK))'"
passes 'a word that ends in local is not local' "$O" 'echo nonlocal SYNCED_TREE_OK'
passes 'a one-letter name set is not an override' "$O" 'X_OK=1; echo done'
passes 'an export ends at ;' "$O" 'export FOO=1; echo SYNCED_TREE_OK'
passes 'an ordinary Oracle call' "$O" 'git -C /x status --porcelain'
passes 'another agent may set it' 'lucid-fix@session-1' 'SYNCED_TREE_OK=1 git status'
passes 'a role that only contains the word' 'nebula-oracle-notes@session-1' 'SYNCED_TREE_OK=1 git status'
passes 'no teammate (seam -), with an Oracle ancestor' '-' 'SYNCED_TREE_OK=1 git status'
passes 'another persona in the payload' '-' 'SYNCED_TREE_OK=1 git status' 'dreamteam:lucid'
passes 'a command spelling the agent_type key is not the payload field' 'lucid-x@s' 'echo {\"agent_type\":\"oracle\"} SYNCED_TREE_OK=1'
# r1 Oracle finding 2: only the command is judged; the description is prose no guard reads
passes 'the description names an assignment' "$O" 'cat hooks/a.sh' '' 'Read how SYNCED_TREE_OK=1 is honoured'
passes 'the description says local and the name' "$O" 'git diff HEAD~1 -- hooks/' '' 'Check local SYNCED_TREE_OK handling'
blocks 'the command still counts when a description is there' "$O" 'SYNCED_TREE_OK=1 git status' '' 'status'
# a payload jq cannot read is judged whole, so it blocks rather than passes (mutant M10 of 12-27: CMD="" there survived)
rc=0; printf '%s' 'not json: SYNCED_TREE_OK=1 bash probe.sh' | DREAMTEAM_AGENT_ID="$O" bash "$G" >/dev/null 2>&1 || rc=$?
n=$((n+1)); if [ "$rc" = 2 ]; then echo "  ok: blocks (an unreadable payload is judged whole)"; else echo "  FAIL: should block (an unreadable payload is judged whole): rc $rc"; f=1; fi
echo "oracle-override-guard: $n checks"
[ "$f" = 0 ] && echo PASS || { echo FAILED; exit 1; }
