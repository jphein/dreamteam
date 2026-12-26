#!/bin/bash
# lead-launch.sh — the ONE way the fleet lead's Claude Code is started again: by the watchdog (which types exactly
# `bash <this file>` into the lead's pane and nothing else) or by a person (lead.session's launch= line names it).
#
#   bash scripts/lead-launch.sh [--fresh] [STATE]  who the lead is comes from lead.session in the state directory, read here.
#       STATE, when given (the watchdog always gives it), is the state directory the CALLER locked and read. The
#       launcher derives its own ($LEAD_WATCHDOG_STATE, else ~/.local/state/dreamteam) from the environment it runs
#       in, which is the pane's and may differ from the caller's. If the two are not the same directory it REFUSES
#       (exit 3) before it opens any lock: both sides lock the same file or nothing is started.
#
#       --fresh starts the lead on a NEW session id (`claude --session-id <new uuid>`, never --resume) with a brief that
#       says to read its HANDOFF first (Flow row d3158a29): for a lead whose old session is too heavy or ended to resume.
#       Everything else is the resume form's: the lock, the "no lead is there" checks on the RECORDED id, the scope, the
#       model, the flags. The launcher does NOT write lead.session: the new session's own SessionStart hook
#       (scripts/lead-session-write.sh) records the new id when it starts in the lead's pane, and from then on the watchdog
#       resumes that id. Until that hook has run the record still names the old id (the watchdog's reconcile also fixes it).
#
# Why a launcher (xreview #281 round 2): a watchdog that checks "is a lead alive" and then types a command can
# always lose to a lead that starts in between; no number of repeated checks makes that atomic. So the last check
# is made HERE, at launch time, under a lock every launch takes:
#   1. lead.session must be a complete, unambiguous record (lib/lead-record.sh), else refuse;
#   2. take THE lead lock, <state>/lead.lock: the same lock scripts/lead-watchdog.sh holds for its whole
#      check-and-act section. While the watchdog is between a gate and its act, this launcher WAITS (up to
#      $LEAD_LAUNCH_LOCK_WAIT seconds, default 30) and starts nothing; two launches run one after the other;
#   3. no process on the host may carry the lead's session id in its command line, and the lead's named scope must
#      not be active, else refuse: a lead is already there;
#   4. there must be a scope runner (systemd-run), the recorded directory must be entered, the launch-env file must
#      be readable, else refuse. Every step is chained: a failed step starts nothing;
#   4b. whatever was typed at this terminal while the launcher waited or checked is DISCARDED (the watchdog may have
#      typed its own launch line into this very pane): the lead never receives keys that were meant for a shell;
#   5. exec  systemd-run --user --scope --unit=lead-<session> -p ManagedOOMPreference=avoid  claude --resume <id> …
#      The exec keeps the pid: from that instant this process's own command line carries the id, so every later
#      launch (and the watchdog) sees it; if the scope cannot be created, systemd-run exits and no claude ran; a
#      second scope of the same name cannot be created while the first lives. The lead never runs outside its scope.
# The lock's descriptor is closed for everything this script starts (the body runs as `launch 8>&-`), so the lock
# ends at the exec and nothing else ever holds it.
#
# A refusal prints one line on stderr, writes it to lead-launch.last (for the watchdog's line) and appends it to
# lead-launch.log. Exit: 3 no valid record · 4 a lead is already there · 5 no scope runner · 6 the directory or the
# env file · 7 the scope name is still loaded with no lead running in it · 75 another launch holds the lock ·
# 126 the exec did not happen.
# THE ENV FILE IS TRUSTED CODE (xreview #480 r1): it is sourced in this shell (it exists to export the lead's environment),
# so whatever it does to the launcher's own state (a function named exec, readonly or unset launcher variables, traps)
# is outside every guarantee here, the scope and the model alike. It is the same-uid file every Claude here sources;
# the model rule (4c) holds for an env file that only sets variables.
# THE CONTRACT: the lead is started ONLY through this launcher, by the watchdog and by people alike. A bare
# `claude --resume <id>` takes no lock, so nothing here can make it atomic with anyone's check; the host-wide
# search sees it once it runs, and that is all.
set -u
shopt -s execfail                       # a failed exec comes back here and is refused, by name
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
# shellcheck source=lib/lead-record.sh
. "$here/lib/lead-record.sh" || exit 2
# shellcheck source=lib/lead-scope.sh
. "$here/lib/lead-scope.sh" || exit 2
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
ENVF="${LEAD_LAUNCH_ENV:-$HOME/.config/claude-code/env.sh}"
# The lead's model when the env file names none: docs/MODEL-POLICY.md, the Sen row (JP 12-06); tests/test-lead-watchdog.sh
# 11b pins the two together. READONLY before the env file is sourced, so the file cannot move the fallback (xreview #480 r1).
readonly LEAD_MODEL_DEFAULT=claude-mythos-5-1
# The lead's agent-mail sender name (4e below). READONLY before the env file is sourced, like the model fallback.
readonly LEAD_MAIL_FROM=sen
# The MCP/plugin allowlist (4f below, Flow 47114ed6): the same files lane-launch.sh reads; the lead's entry is "lead".
readonly LEAD_MCP_DEFAULT="${DREAMTEAM_LANE_MCP_DEFAULT:-$here/../config/lane-mcp.json}"
readonly LEAD_MCP_LOCAL="${DREAMTEAM_LANE_MCP:-${DREAMTEAM_LANE_REGISTRY:-$HOME/.claude/state/dreamteam/lanes}/lane-mcp.json}"
readonly LEAD_MCP_MODE="${LEAD_LAUNCH_MCP:-on}"
refuse() {  # <exit code> <reason>: stderr, lead-launch.last (the watchdog's line; it clears it before typing) and
    # lead-launch.log (kept: every refusal, so one the watchdog cleared or a person's terminal lost is still on record)
    echo "lead-launch: refused: $2" >&2
    printf '%s %s\n' "$(date +%s)" "$2" > "$STATE/lead-launch.last" 2>/dev/null
    printf '%s exit %s%s: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$([ "${FRESH:-0}" = 1 ] && echo ' (--fresh)')" "$2" >> "$STATE/lead-launch.log" 2>/dev/null
    exit "$1"
}
FRESH=0
if [ "${1:-}" = "--fresh" ]; then FRESH=1; shift; fi
[ "$#" -le 1 ] || { echo "lead-launch: refused: usage: lead-launch.sh [--fresh] [STATE]" >&2; exit 3; }
[ -d "$STATE" ] || { echo "lead-launch: refused: no state directory $STATE" >&2; exit 3; }
if [ "$#" -eq 1 ]; then
    mine=$(cd "$STATE" && pwd -P) || mine=""
    if [[ ! "$1" =~ $LR_PLAIN ]] || [ ! -d "$1" ] || [ "$(cd "$1" && pwd -P)" != "$mine" ]; then
        echo "lead-launch: refused: the caller's state directory ($1) is not the one this pane's environment gives ($STATE): they would lock different files, so nothing is started" >&2
        [[ "$1" =~ $LR_PLAIN ]] && [ -d "$1" ] && printf '%s %s\n' "$(date +%s)" "state mismatch: the pane's environment gives $STATE, the watchdog locked $1" > "$1/lead-launch.last" 2>/dev/null
        exit 3
    fi
fi
lead_record_read "$STATE/lead.session" || refuse 3 "no valid lead.session: $LR_ERR"
lead_unit "$LR_PANE" || refuse 3 "the scope unit name is not in a plain form"
[[ "$ENVF" =~ $LR_PLAIN ]] || refuse 6 "the launch-env path is not in a plain form"
LOCKWAIT="${LEAD_LAUNCH_LOCK_WAIT:-30}"; [[ "$LOCKWAIT" =~ ^[0-9]{1,3}$ ]] || LOCKWAIT=30
exec 8>"$STATE/lead.lock" || refuse 75 "cannot open the lead lock"
flock -w "$LOCKWAIT" 8 || { exec 8>&-; refuse 75 "the lead lock is still held after $LOCKWAIT s (the watchdog or another launch)"; }      # closed first: no child of the refusal holds it

launch() {
    local holders holds
    # tests only (a plain path): runs after the lock is taken, before the look
    [[ "${LEAD_LAUNCH_TEST_HOOK:-}" =~ $LR_PLAIN ]] && "$LEAD_LAUNCH_TEST_HOOK" >/dev/null 2>&1
    if holders=$(lead_id_holders "$LR_SID"); then
        refuse 4 "a lead is already there: the session id is in the command line of $(echo $holders)"
    fi
    # the scope name must be FREE: active, or loaded and not active (a failed scope, or a dead one a foreign process
    # keeps), makes systemd-run fail with "already loaded" after the exec, where nothing can be logged any more
    # (Flow d3ab3264, 2026-12-25: --fresh failed that way with no line anywhere). So it is asked here, and the refusal
    # names the scope's state and what it holds.
    if [ -z "${LEAD_SCOPE_RUN+x}" ] && lead_scope_held "$LR_UNIT"; then
        holds=$(lead_scope_list)
        if [ "$LS_ACTIVE" = active ]; then
            refuse 4 "a lead is already there: its scope $LR_UNIT.scope is active; it holds $holds"
        fi
        refuse 7 "the lead's scope $LR_UNIT.scope is still loaded (${LS_ACTIVE:-unknown}) and holds $holds: systemd-run cannot make a scope of that name (lead-watchdog moves what it holds out after 2 passes, or move it by hand)"
    fi
    lead_runner || refuse 5 "$LR_ERR: the lead is never started outside its named scope"
    cd "$LR_CWD" || refuse 6 "cannot enter the recorded directory"
    [ -f "$ENVF" ] && [ -r "$ENVF" ] || refuse 6 "the launch-env file is not readable"
    # 4f. the MCP/plugin allowlist (Flow 47114ed6): lib/lane_mcp.py writes $STATE/lead.settings from the fleet default and
    #     the entry "lead" of the host-local lane-mcp.json, passed as --settings; it applies at this launch, never to a
    #     running lead. BEFORE the env file is sourced, so nothing in it reaches this step. Unlike a lane (lane-launch.sh
    #     starts nothing), an allowlist that cannot be applied does NOT stop the lead: its emergency paths must stay
    #     reachable, so it starts WITHOUT --settings (every connector), said on stderr and in $STATE/lead-launch.mcp,
    #     which the next good launch removes. LEAD_LAUNCH_MCP=off passes no --settings, said. A host with no per-lane
    #     file gives the full set, said, the sidecar still passed (it then holds no allowlist key).
    SETTINGS=()
    if [ "$LEAD_MCP_MODE" = off ]; then
        echo "lead-launch: MCP allowlist skipped (LEAD_LAUNCH_MCP=off): no --settings" >&2
    elif mcp_say=$(python3 -I "$here/lib/lane_mcp.py" lead "$STATE/lead.settings" "$LEAD_MCP_DEFAULT" "$LEAD_MCP_LOCAL" 2>&1); then
        rm -f "$STATE/lead-launch.mcp"; SETTINGS=(--settings "$STATE/lead.settings")
        echo "lead-launch: $mcp_say" >&2
    else
        echo "lead-launch: the MCP allowlist could not be applied (${mcp_say#lane_mcp: }): the lead starts WITHOUT it (every connector); fix it before the next launch" >&2
        printf '%s %s\n' "$(date +%s)" "${mcp_say#lane_mcp: }" > "$STATE/lead-launch.mcp" 2>/dev/null
    fi
    unset LEAD_MODEL            # 4c: only the env file may name the lead's model, never what the pane inherited
    set +u
    # shellcheck disable=SC1090
    . "$ENVF"                   # its last command's status is not a verdict; a missing file was refused above
    set -u
    # 4e. the lead's mail carries its name (Flow row e57241c9, CHECK mail-from): agent-mail names the sender from
    #     AGENT_MAIL_FROM and falls back to `agent`, which nobody can tell from any other sender. Lanes get theirs from
    #     lib/lane-launch-lib.sh; the lead gets `sen` here, AFTER the env file and over whatever the pane inherited, the
    #     same order as the lane line. An export, not --setenv: a scope runs the command in this process's environment.
    #     This names only what the LEAD sends. The CHECK counts by recipient: most of sen's from=agent lines on 12-17 were
    #     mail TO sen from senders with the variable unset (squire's wz-dispatch, status.realm.watch alerts).
    export AGENT_MAIL_FROM="$LEAD_MAIL_FROM"
    rm -f "$STATE/lead-launch.last"
    # 4b. discard what was typed at this terminal meanwhile: the kernel's input queue (tcflush), then any whole
    #     line already handed to this shell's reader. The lead must not receive a line that was meant for a shell.
    if [ -t 0 ]; then
        python3 -I -c 'import termios; termios.tcflush(0, termios.TCIFLUSH)' 2>/dev/null || true
        while IFS= read -r -s -t 0.05 _typed; do :; done
    fi
    # 4c. the model: `claude --resume` keeps the session's own last model, so a relaunch would bring the lead back on
    #     whatever its session was spawned with (2026-12-04: Opus). The LEAD's model is passed each time: LEAD_MODEL as
    #     the env file set it, else $LEAD_MODEL_DEFAULT (MODEL-POLICY's Sen row). Never settings.json .model: that is
    #     the FLEET default (claude-opus-5-5 since the 12-06 per-lane cost policy), and passing it put the lead on Opus
    #     (JP 2026-12-17 09:1x "you, my leader, should be Mythos, not Opus"). A value not in a plain form gives the
    #     default, never a broken command line and never the session's own choice.
    MODEL="${LEAD_MODEL:-}"
    if [ -n "$MODEL" ] && [[ ! "$MODEL" =~ ^[a-z0-9][a-z0-9.-]{0,63}$ ]]; then
        echo "lead-launch: LEAD_MODEL from $ENVF is not in a plain form; using $LEAD_MODEL_DEFAULT" >&2
        MODEL=""
    fi
    MODEL="${MODEL:-$LEAD_MODEL_DEFAULT}"
    # 4d. the resume brief: one initial prompt, so a relaunched lead re-arms its watches without waiting to be asked
    #     (row 0f36e0d9). Built here, from the clock only: never from the record, the env file or the session, so
    #     nothing a record holds can reach the lead's input. One argv, after the options, never starting with `-`.
    WATCHES="re-arm your watches (sen-watch, plan-chat watch: scratch/lead/watch-once.sh <sen|serialhub>)"
    BRIEF="relaunched by lead-watchdog at $(date '+%Y-%m-%d %H:%M %Z'): $WATCHES, then read the tail of your session and the mail since"
    if [ "$FRESH" = 1 ]; then
        # --fresh: a new id from the kernel (a uuid in the same shape lead.session accepts), the HANDOFF brief, no --resume.
        read -r NEWSID < /proc/sys/kernel/random/uuid || refuse 126 "cannot draw a new session id"
        [[ "$NEWSID" =~ ^$LR_UUID$ ]] || refuse 126 "the new session id is not in the expected form"
        BRIEF="started fresh by lead-launch at $(date '+%Y-%m-%d %H:%M %Z'): read your HANDOFF first (scratch/lead/HANDOFF.md), then $WATCHES and read the mail since"
        exec "${LR_RUN[@]}" --unit="$LR_UNIT" -p ManagedOOMPreference=avoid claude --session-id "$NEWSID" --permission-mode bypassPermissions --model "$MODEL" "${SETTINGS[@]}" "$BRIEF"
        refuse 126 "the scope runner could not be started"
    fi
    exec "${LR_RUN[@]}" --unit="$LR_UNIT" -p ManagedOOMPreference=avoid claude --resume "$LR_SID" --permission-mode bypassPermissions --model "$MODEL" "${SETTINGS[@]}" "$BRIEF"
    refuse 126 "the scope runner could not be started"
}
launch 8>&-
