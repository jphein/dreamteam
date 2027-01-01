#!/usr/bin/env bash
# dreamteam — pre-spawn MEMORY GATE  (PreToolUse hook, matcher: Agent|Task)
#
# THE prevention for the 2026-06-30 OOM cascade. Agent-spawning tool calls route
# through PreToolUse exactly like Bash/Edit do. exit 2 BLOCKS the spawn and feeds
# the stderr message back to the orchestrator — a deterministic gate the model
# cannot rationalize past (unlike a SKILL.md instruction).
#
# Reads the spawn request on stdin, measures live RAM + agent count, and blocks if
# there isn't headroom for another ~400 MB agent PLUS a balloon reserve. The balloon
# reserve is non-negotiable: 06-30 had TWO agents balloon at once (3.7 + 3.4 GB).
set -uo pipefail
# --- the hook's own deadline: hooks/hooks.json gives this hook 5 s, and a hook that runs past it is no block. The clock
#     starts here (bash's own start-up before this line is not counted); the host-lock wait and the RAM block's process
#     count both spend from it (tests/test-mem-gate.sh pins HOOK_MS to the hooks.json timeout). It budgets those two steps
#     only: it is no end-to-end bound (the other steps are not timed, and EPOCHREALTIME is wall-clock, not monotonic).
HOOK_MS=5000
now_ms() { local u="${EPOCHREALTIME:-}"; u=${u//[!0-9]/}; if [ "${#u}" -gt 6 ]; then echo $(( 10#$u / 1000 )); else date +%s%3N; fi; }
T0_MS=$(now_ms)
left_ms() { echo $(( HOOK_MS - ( $(now_ms) - T0_MS ) )); }

ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"
STATE="${DREAMTEAM_STATE:-$ROOT/state}"
# shellcheck source=/dev/null
[ -f "$ROOT/scripts/lib.sh" ] && . "$ROOT/scripts/lib.sh"

# --- read hook input ---
# ONE jq pass over the hook input (Flow 45ac2fc5: at 0.3 s a jq call on a loaded lane host, the gate's jq calls ate its 5 s
# hook timeout). It reads every field the gate uses, each with the fallback it had as its own call (a field whose read
# errors gets that fallback, so one bad field never hides the others), and builds the spawn's stamped input now with the
# reservation id minted first; that id is judged below, where it is used, and the stamp is printed only after the
# reservation is written. Fields are NUL-terminated; a NUL inside a value is dropped and trailing newlines are cut, as
# $( ) did.
# FAIL CLOSED on the input itself (xreview #665 r1 items 1-2): this hook's matcher is Agent|Task, so whatever reaches it is
# a spawn. Input that is not exactly one JSON value (none, two, or a parse error anywhere: jq's try catches it) is a
# block, never a stand-aside; so is a read that does not come back whole (a jq that fails or dies gives no "one" status
# and no END sentinel). The old five streaming reads could stand aside on such input and admit nothing worse, but they
# also blocked "{Agent} {}" at low memory; one rule for all of it is simpler and never weaker.
RID=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n') || RID=""   # 128 random bits; od's own status reaches us through pipefail (#289 r2)
INPUT="$(cat 2>/dev/null || true)"
INSTATUS="" TOOL="" SESSION="-" ATYPE="agent" SESSION_OK="no" TPATH="" STAMPED="" INEND=""
{ IFS= read -r -d '' INSTATUS; IFS= read -r -d '' TOOL; IFS= read -r -d '' SESSION; IFS= read -r -d '' ATYPE
  IFS= read -r -d '' SESSION_OK; IFS= read -r -d '' TPATH; IFS= read -r -d '' STAMPED; IFS= read -r -d '' INEND
} < <(printf '%s' "$INPUT" | jq -nj --arg id "$RID" '
  def r: (if type == "string" then . else tojson end) | gsub("\u0000"; "") | sub("\n+\\z"; "");
  (try [inputs] catch "unreadable") as $all
  | if ($all | type) != "array" or ($all | length) != 1 then ["bad", "", "-", "agent", "no", "", "", "END"] else $all[0] |
  [ "one",
    (try (.tool_name // "") catch "" | r),
    (try (.session_id // "-") catch "-" | r),
    (try (.tool_input.subagent_type // .tool_input.name // "agent") catch "agent" | r),
    (try (if (.session_id | type) == "string" and (.session_id | test("\\A[A-Za-z0-9._:-]{1,128}\\z")) then "yes" else "no" end) catch "no"),
    (try (.transcript_path // "") catch "" | r),
    (try ({hookSpecificOutput: {hookEventName: "PreToolUse",
       updatedInput: (.tool_input | .prompt = ("[dreamteam reservation " + $id + "]\n" + (.prompt // "")))}} | tojson) catch ""),
    "END"
  ] end | map(. + "\u0000") | add' 2>/dev/null)
[ "$INSTATUS" = one ] && [ "$INEND" = END ] || {
  echo "🚫 DREAMTEAM MEMORY GATE — spawn blocked: the hook input is not exactly one readable JSON value (or jq could not read it); fail closed." >&2; exit 2; }
case "$TOOL" in Agent|Task) ;; *) exit 0 ;; esac
# the reservation TOKEN (#256 r3 item 3): this session's id (SESSION) and the Agent call's subagent_type (ATYPE), which the
# lane's SubagentStart hook sees again as session_id and agent_type
RSV="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/reservation.sh"

# --- config (defaults baked in so it works before config.json exists) ---
# A config the gate cannot trust is a BLOCK (exit 2), never an admit (xreview #230 r1): the helper must load, the merged
# config must be one object, and every number must be a bounded non-negative integer before any arithmetic.
invalid() { echo "🚫 DREAMTEAM MEMORY GATE — spawn blocked: $1 (config $CFG + config.<host>.json; fix it, or remove the overlay)" >&2; exit 2; }
# the config with this host's overlay (config.<host>.json) deep-merged over it: scripts/lib/config.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/config.sh" 2>/dev/null || invalid "scripts/lib/config.sh did not load"
CFGJSON="$(dreamteam_config "$CFG")" || invalid "this host's overlay $(basename "${CFG%.json}").$(dreamteam_host).json exists but is not one readable JSON object"
MAXMB=10000000
STATE_ERR=$(mktemp -p "${XDG_RUNTIME_DIR:-${TMPDIR:-$HOME/.cache}}" .memgate.XXXXXX 2>/dev/null || mktemp) || invalid "no temp file"
trap 'rm -f "$STATE_ERR"' EXIT
# the shared validated readers (scripts/lib/config.sh): absent → default; present but invalid (false, null, "", "3000",
# negative, fractional, oversized: xreview #230 r2) → exit 2
# ONE jq pass for every tunable (dreamteam_cfg_many, Flow 45ac2fc5: two jq per key for ten keys put the gate past its 5 s
# hook timeout on a loaded host). The keys keep the order they were judged in before, so the first reason is the same: the
# seven memory integers (and "one JSON object"), then perAgentMB >= 1 (the same key again as pos: by then it is a valid
# integer, so its only reason is "memory.perAgentMB is 0"), then scopeToDreamteam and the local lane keys.
CFGV=$(dreamteam_cfg_many "$CFGJSON" memory.perAgentMB:int:400 memory.hostReserveMB:int:6000 memory.balloonReserveMB:int:8000 \
  memory.minAvailableMB:int:8000 memory.minSwapFreeMB:int:0 memory.maxAgents:int:30 memory.maxPerSession:int:0 \
  memory.perAgentMB:pos:400 memory.scopeToDreamteam:bool:false local.enabled:bool:false local.reserveMB:int:9000 2>"$STATE_ERR")
case $? in 0) ;; 3) invalid "the merged config is not one JSON object" ;; *) invalid "$(cat "$STATE_ERR")" ;; esac
# per-session sub-agent cap (the lead, 2026-12-19): maxPerSession, 0 = off (the base); a host overlay sets it (the fleet host: 1)
{ read -r PER_AGENT; read -r HOST_RESERVE; read -r BALLOON; read -r MIN_AVAIL; read -r MIN_SWAP_FREE; read -r MAX_AGENTS
  read -r MAX_PER_SESSION; read -r _; read -r SCOPE_ONLY; read -r LA; read -r LOCAL_RESERVE; } <<<"$CFGV"

# Local-model lane reserve (#37): when the ollama lane is ARMED (.local.enabled ==
# true), hold back reserveMB for the resident model. Its RSS/VRAM is invisible to
# this gate (which counts only claude procs) and the load is latent/bursty, so we
# reserve whether or not the model is currently loaded — exactly as BALLOON reserves
# for post-admission growth. ==false-safe (only a literal true arms it); zero effect
# when the lane is off (the default).
# (local.enabled and local.reserveMB are read above, in the one config pass)
[ "$LA" = true ] && LOCAL_ARMED=1 || LOCAL_ARMED=0
if [ "$LOCAL_ARMED" = 1 ]; then LOCAL_EFF=$LOCAL_RESERVE; LOCAL_NOTE="  local_reserve=${LOCAL_RESERVE} (ollama lane armed)"; else LOCAL_EFF=0; LOCAL_NOTE=""; fi
# the scope exemption only AFTER every admission key validated (xreview #230 r5): an invalid config blocks whether or not
# the gate would otherwise stand aside, so the gate, mem-budget and the dashboard agree on "invalid"
if [ "$SCOPE_ONLY" = "true" ] && [ ! -f "$STATE/active" ]; then exit 0; fi

# Balloon reserve is sized for ONE team's build spikes; scale by scopes actually
# carrying weight (>=2GiB) — 2026-08-15 OOM: two teams' rustc storms ballooned
# concurrently, filled swap, and oomd killed tmux.service. Mirrors mem-budget.sh.
NLANES=0
for sc in $(systemctl --user list-units 'dreamteam-*.scope' --state=active --no-legend 2>/dev/null | awk '{print $1}'); do
  mc=$(systemctl --user show "$sc" -p MemoryCurrent --value 2>/dev/null); mc=${mc//[!0-9]/}
  [ -n "$mc" ] && [ "$mc" -ge 2147483648 ] && NLANES=$((NLANES+1))
done
[ "$NLANES" -gt 1 ] && BALLOON=$(( BALLOON * NLANES ))

# --- the host lock (dreamteam #256 r1 item 3): one lock per host, shared with a GPU claim's probe-to-record window
#     (scripts/lib/gpu_fleet.py HostLock takes the same file over ssh). Held elsewhere past the wait → BLOCK (fail
#     closed): a measurement never races a claim. Seams: DREAMTEAM_HOST_LOCK (path), DREAMTEAM_HOST_LOCK_WAIT (s, 5).
HLOCK="${DREAMTEAM_HOST_LOCK:-$HOME/.local/state/dreamteam/host.lock}"; HLOCK_WAIT="${DREAMTEAM_HOST_LOCK_WAIT:-5}"
mkdir -p "$(dirname "$HLOCK")" 2>/dev/null || invalid "cannot create the host lock directory $(dirname "$HLOCK")"
( : >>"$HLOCK" ) 2>/dev/null || invalid "cannot open the host lock $HLOCK"
exec 9>>"$HLOCK"
# the wait is cut to what the hook has left after POST_LOCK_MS for the steps that follow it (without the count, which
# has its own check below): a lock that comes free later than that is a lock block before the hook limit, not a timeout.
# That is an admission change: a lock that frees between the cut wait (about 3.9 s) and 5 s was taken and admitted
# before, and is a lock block now. The 1000 ms reserve does not bound the steps after the lock; nothing here does.
POST_LOCK_MS=1000
# the wait: the plain decimal forms flock -w takes (5, 0.5, .5, 5., 0.0001, 0009; up to 9 integer digits after leading
# zeros), read to the millisecond (finer digits are dropped). Refused, a block naming it: anything else, including forms
# flock itself takes (1e0, +1, 0x1, a leading space, an integer part of 10 or more digits): a seam this gate cannot read
# exactly is not waited on. The long integer part is refused, never cut: a value flock rejects (400 nines) makes main
# block, so reading it as a long wait would admit where main blocks.
[[ "$HLOCK_WAIT" == *[0-9]* && "$HLOCK_WAIT" =~ ^([0-9]*)(\.([0-9]*))?$ ]] || invalid "DREAMTEAM_HOST_LOCK_WAIT is '$HLOCK_WAIT', not plain seconds (digits with an optional decimal point: 5, 0.5, .5)"
wip="${BASH_REMATCH[1]}"; frac="${BASH_REMATCH[3]}000"; wip=${wip#"${wip%%[!0]*}"}   # leading zeros off: 0009 is 9
[ "${#wip}" -le 9 ] || invalid "DREAMTEAM_HOST_LOCK_WAIT has an integer part of ${#wip} digits, over 9: not plain seconds this gate reads"
wait_ms=$(( 10#${wip:-0} * 1000 + 10#${frac:0:3} ))
lock_left=$(( $(left_ms) - POST_LOCK_MS )); [ "$lock_left" -lt 0 ] && lock_left=0
[ "$wait_ms" -gt "$lock_left" ] && wait_ms=$lock_left
HLOCK_WAIT=$(printf '%d.%03d' $(( wait_ms / 1000 )) $(( wait_ms % 1000 )))
flock -w "$HLOCK_WAIT" 9 || invalid "host lock $HLOCK not taken within ${HLOCK_WAIT}s (a GPU claim is probing this host, or another lane is starting): retry"
# --- outstanding reservations (#256 r3 item 1): lanes already admitted whose processes are not yet visible. Read
#     under the lock; their MB comes off the available RAM and their count goes on the agent count below, so two
#     gates in a row cannot both pass on the same free memory. Unreadable → BLOCK.
RESV_OUT=$(bash "$RSV" outstanding --locked 2>"$STATE_ERR") || invalid "cannot read the outstanding reservations ($(head -c 160 "$STATE_ERR" 2>/dev/null))"
read -r RESV_MB RESV_N <<<"$RESV_OUT"
dreamteam_uint "${RESV_MB:-x}" "$MAXMB" && dreamteam_uint "${RESV_N:-x}" 100000 || invalid "outstanding reservations unreadable ('${RESV_MB:-}' '${RESV_N:-}')"
RESV_MB=$((10#$RESV_MB)); RESV_N=$((10#$RESV_N))   # decimal from here on: 08 is not an arithmetic error, 010 is not 8

# --- measure RAM (instant — this is the real OOM guard, runs BEFORE the count) ---
AVAIL=$(free -m | awk '/^Mem:/{print $7}')
SWAP_USED=$(free -m | awk '/^Swap:/{print $3}')
SWAP_FREE=$(free -m | awk '/^Swap:/{print $4}')
# the measurements too: a reading that is not a number is a block, never a comparison error that falls through
dreamteam_uint "${AVAIL:-x}" "$MAXMB" || invalid "free -m gave no readable available memory ('$AVAIL')"
AVAIL=$(( AVAIL - RESV_MB )); [ "$AVAIL" -ge 0 ] || AVAIL=0     # reserved RAM is as good as used (#256 r3 item 1)
if [ "$MIN_SWAP_FREE" -gt 0 ]; then dreamteam_uint "${SWAP_FREE:-x}" "$MAXMB" || invalid "free -m gave no readable swap free ('$SWAP_FREE')"; fi
HEADROOM=$(( AVAIL - HOST_RESERVE - BALLOON - LOCAL_EFF ))
BUDGET=$(( HEADROOM / PER_AGENT )); [ "$BUDGET" -lt 0 ] && BUDGET=0

# the agent count a RAM block prints (TOOLING-FRICTION 2026-11-10 11:0x): the RAM blocks fire before the gate's own
# count, whose CLI half (`claude agents --json`) can take 4 s inside the hook's 5 s timeout, and a timed-out hook is
# no block. So a RAM block counts processes only (pgrep, instant) plus the reservations, and says so; a count it
# cannot read is "unreadable", never a made-up 0. The count-cap block passes its own full count as $2.
# Bounded: TERM at 1 s, KILL 0.5 s later (a pgrep that ignores TERM would otherwise hold the block). It runs only when
# the hook has COUNT_NEED_MS left of its own limit (the lock wait and everything before it spent the rest); otherwise
# the message says "unread (time ...)". Believed only on exit 0, or exit 1 (no match) with a count of 0: a number
# written before a timeout (124), a kill (137) or an error (3) is not a count, and neither is a missing pgrep (127).
# The pattern is the needle with its first character in a bracket class ([c]laude/versions): it matches every argv
# that holds the needle (each real session) and not its own text, so the `timeout` parent, whose argv holds the
# pattern while pgrep reads /proc, is not counted. Any other process whose argv holds the needle itself IS counted (an
# ancestor or wrapper such as sh -c '... claude/versions/...'): a process count, not a session count.
# Seam: DREAMTEAM_MEMGATE_COUNT_NEEDLE ([A-Za-z0-9/_-] only).
COUNT_NEED_MS=2000
CNEEDLE="${DREAMTEAM_MEMGATE_COUNT_NEEDLE:-claude/versions}"
block_count() {
  local pg rc left
  left=$(left_ms)
  if [ "$left" -lt "$COUNT_NEED_MS" ]; then echo "unread (time: ${left} ms of the hook's ${HOOK_MS} ms left, the count needs ${COUNT_NEED_MS}; ${RESV_N} reserved)"; return; fi
  [[ "$CNEEDLE" =~ ^[A-Za-z0-9][A-Za-z0-9/_-]{0,63}$ ]] || { echo "unreadable (the count needle is not [A-Za-z0-9/_-]; ${RESV_N} reserved)"; return; }
  pg=$(timeout -k 0.5 1 pgrep -fc "[${CNEEDLE:0:1}]${CNEEDLE:1}" 2>/dev/null); rc=$?
  if dreamteam_uint "${pg:-x}" 100000 && { [ "$rc" -eq 0 ] || { [ "$rc" -eq 1 ] && [ "$((10#$pg))" -eq 0 ]; }; }; then
    echo "$(( 10#$pg + RESV_N )) (process count, incl. ${RESV_N} reserved; RAM block: the CLI count is skipped)"
  else echo "unreadable (pgrep gave '$(printf '%s' "${pg:-}" | head -c 40 | tr -c '0-9a-zA-Z .:-' '?')', exit ${rc}; ${RESV_N} reserved)"; fi
}
block() {
  {
    echo "🚫 DREAMTEAM MEMORY GATE — spawn blocked: $1"
    echo "   avail=${AVAIL}MiB (after ${RESV_MB}MiB reserved by ${RESV_N} admitted, not yet running)  swap_used=${SWAP_USED}MiB  agents=${2:-$(block_count)}  budget=${BUDGET} more"
    echo "   (per_agent=${PER_AGENT}  host_reserve=${HOST_RESERVE}  balloon_reserve=${BALLOON}  floor=${MIN_AVAIL}${LOCAL_NOTE})"
    echo "   Recover headroom: let in-flight agents finish + merge, reuse an idle teammate"
    echo "   (/dreamteam-roster), close Waydroid (waydroid session stop) + the browser, or"
    echo "   batch this agent into a later wave. Re-check: /dreamteam-status"
  } >&2
  exit 2
}

# RAM-based blocks first (don't wait on the agent count for the real guard):
[ "$AVAIL" -lt "$MIN_AVAIL" ] && block "only ${AVAIL}MiB RAM available (< ${MIN_AVAIL}MiB floor)."
# swap free (a full zram looks like nothing to MemAvailable; the next balloon then meets the OOM killer). 0 = no floor.
[ "$MIN_SWAP_FREE" -gt 0 ] && [ "$SWAP_FREE" -lt "$MIN_SWAP_FREE" ] && block "only ${SWAP_FREE}MiB swap free (< ${MIN_SWAP_FREE}MiB swap floor)."
[ "$BUDGET" -le 0 ]          && block "no budget for another agent (need ${PER_AGENT}+${BALLOON}MiB headroom)."

# Count cap last — uses `claude agents --json` (real status), pgrep fallback (see lib.sh).
# The CLI's wait spends from the hook's budget too (TOOLING-FRICTION 2026-12-24 12:28: with its own 4 s on top of a
# slow start it ran the gate past the hook limit, and a timed-out hook drops the spawn): it gets what is left after
# POST_COUNT_MS for the steps that follow, at most 4 s; under CLI_MIN_MS it is not asked and the process count alone
# decides, as when the CLI is unavailable. That is an admission change: a CLI count above the process count is not
# seen when the gate is that late.
POST_COUNT_MS=1000; CLI_MIN_MS=500
cli_ms=$(( $(left_ms) - POST_COUNT_MS )); [ "$cli_ms" -gt 4000 ] && cli_ms=4000
if [ "$cli_ms" -lt "$CLI_MIN_MS" ]; then CLI_WAIT=0; else CLI_WAIT=$(printf '%d.%03d' $(( cli_ms / 1000 )) $(( cli_ms % 1000 ))); fi
NAGENTS_RC=0
if command -v count_agents >/dev/null 2>&1; then NAGENTS=$(count_agents "$CLI_WAIT") || NAGENTS_RC=$?; else
  NAGENTS=$(pgrep -fc 'claude/versions' 2>/dev/null || true); NAGENTS=${NAGENTS:-0}; fi
# the count enters arithmetic only as a plain decimal in 0..100000 (leading zeros are decimal: 08 is 8, 010 is 10); an
# empty, signed, fractional, hex, spaced, multi-line or oversized answer, or a count_agents that failed, is a BLOCK:
# an unread count is never zero, and never an arithmetic error, an octal re-read or an overflow.
{ [ "$NAGENTS_RC" -eq 0 ] && dreamteam_uint "${NAGENTS:-x}" 100000; } \
  || invalid "the running-agent count is not a plain decimal number (agent count '$(printf '%s' "${NAGENTS:-}" | head -c 40 | tr -c '0-9a-zA-Z .:-' '?')', exit ${NAGENTS_RC})"
NAGENTS=$(( 10#$NAGENTS + RESV_N ))                                 # reserved agents hold a slot too (#256 r3 item 1)
[ "$NAGENTS" -ge "$MAX_AGENTS" ] && block "${NAGENTS} agents already running or reserved (cap ${MAX_AGENTS}; ${RESV_N} reserved, not yet running)." "$NAGENTS"

# --- the per-session cap (memory.maxPerSession; the lead, 2026-12-19: on the fleet host 8 lanes + the lead ran 7 sub-agent
#     panes beside ~11 GB of Claude and 15 GB of swap). THIS session's sub-agents = its teammate processes + its STARTED
#     reservations + its UNSTARTED reservations: a teammate is a process started with `--parent-session-id <this
#     session>` (scripts/lib/session_children.py); an in-process sub-agent has no process of its own, only its started
#     reservation; a spawn in flight has only its unstarted one. The SUM, an upper bound (xreview r1 #529 F2): nothing
#     ties a process to its reservation, so max() could miss a teammate with no reservation beside a different in-process
#     sub-agent. A teammate WITH its own started reservation counts twice: an over-count, never an under-count, and at
#     cap 1 the same decision. Read under the host lock, like the reservations above. A count that cannot be read, or a
#     session id that is missing or not one JSON string of a plain token (checked on the hook's JSON value, r1 F3), is a
#     BLOCK: an unread count is never zero.
#     Known limit (r1 F4), narrowed by Flow 8b609761: a started reservation whose SubagentStop never came is reaped by
#     the next gate run once its process (recorded at SubagentStart: pid and start time) is gone. One whose process
#     lives on (an in-process sub-agent that crashed inside a live session), or that has no pid (a record from before,
#     reported in kept.log), keeps counting for its session until it is released by hand: `scripts/reservation.sh stop
#     <session> <type>` (or `--id ID` / `--agent AID`; the records are in the reservations directory).
if [ "$MAX_PER_SESSION" -gt 0 ]; then
  case "$SESSION" in ""|-) block "the spawning session id is unknown, so the per-session cap (${MAX_PER_SESSION}) cannot be counted." "$NAGENTS" ;; esac
  # SESSION_OK: the session id is a JSON string of plain-token characters (read in the one input pass above)
  [ "$SESSION_OK" = yes ] && [[ "$SESSION" =~ ^[A-Za-z0-9._:-]{1,128}$ ]] || block "the spawning session id is not a plain token, so the per-session cap cannot be counted." "$NAGENTS"
  KIDS=$(timeout --kill-after=1 5 python3 -I "$(dirname "${BASH_SOURCE[0]}")/lib/session_children.py" "$SESSION" 2>"$STATE_ERR") \
    && dreamteam_uint "${KIDS:-x}" 100000 \
    || block "cannot count this session's teammate processes ($(head -c 160 "$STATE_ERR" 2>/dev/null)); per-session cap ${MAX_PER_SESSION}, fail closed." "$NAGENTS"
  SRES=$(bash "$RSV" session "$SESSION" --locked 2>"$STATE_ERR") \
    || block "cannot count this session's reservations ($(head -c 160 "$STATE_ERR" 2>/dev/null)); per-session cap ${MAX_PER_SESSION}, fail closed." "$NAGENTS"
  read -r S_STARTED S_UNSTARTED <<<"$SRES"
  { dreamteam_uint "${S_STARTED:-x}" 100000 && dreamteam_uint "${S_UNSTARTED:-x}" 100000; } \
    || block "this session's reservations are unreadable ('$SRES'); per-session cap ${MAX_PER_SESSION}, fail closed." "$NAGENTS"
  MINE=$(( KIDS + S_STARTED + S_UNSTARTED ))
  [ "$MINE" -ge "$MAX_PER_SESSION" ] && block "this session already has ${MINE} sub-agent(s) (${KIDS} teammate process(es), ${S_STARTED} started and ${S_UNSTARTED} unstarted reservation(s)); the per-session cap on this host is ${MAX_PER_SESSION} (memory.maxPerSession). Reuse that teammate with SendMessage, or wait until it is done." "$NAGENTS"
fi

# --- the reservation (dreamteam #256 r2): admitted, and still under the host lock, so a GPU claim that locks next
#     sees this lane's budget before its process exists. The lane's SubagentStart marks it started (hooks.json) and its
#     SubagentStop releases it; unstarted, it expires in 90 s (scripts/reservation.sh LIFECYCLE). Cannot write it →
#     BLOCK: an unreserved start is the race this closes.
#     The per-spawn id (PR B of #256) goes into the reservation and, as the first line of the Agent prompt through
#     updatedInput, into the spawn itself: SubagentStart sees no env and no prompt, SubagentStop sees the subagent's
#     transcript, which is where the id comes back for an exact release. No permissionDecision is returned: the gate
#     admits on memory, it never approves the call for the user (security review on 10d4aa7a).
[ -n "$RID" ] || invalid "cannot mint a reservation id (od on /dev/urandom failed)"   # minted before the input pass, judged here
{ [ "${#RID}" -eq 32 ] && case "$RID" in *[!0-9a-f]*) false ;; *) true ;; esac; } || invalid "cannot mint a reservation id (not 32 hex)"
# the session's transcript directory, recorded at spawn: the stop hook reads the subagent transcript ONLY under it
# (TPATH is read in the one input pass above)
if [ -n "$TPATH" ]; then bash "$RSV" record-session "$SESSION" "$(dirname -- "$TPATH")" --locked >/dev/null || invalid "cannot record the session's transcript directory"; fi
bash "$RSV" add "$PER_AGENT" 90 "$SESSION" "$ATYPE" --id "$RID" --locked >/dev/null || invalid "cannot write the lane reservation (scripts/reservation.sh beside this gate)"
# the stamped input was built in the one input pass, with this RID
[ -n "$STAMPED" ] && printf '%s\n' "$STAMPED" || invalid "cannot stamp the reservation id into the spawn (jq on the hook input failed)"
exit 0
