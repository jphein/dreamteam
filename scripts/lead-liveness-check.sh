#!/bin/bash
# lead-liveness-check.sh — is the fleet lead taking turns? Measured by its OUTPUT, not its process.
#
# Why (TOOLING-FRICTION 2026-12-18 13:21, row e3aff1a): the lead took no turn from Thu 12-17 19:29 to Fri 12-18 13:12
# (18 h) while its process stayed alive. lead-watchdog.sh (CHECK lead-liveness) looks at the process, so it said
# nothing; JP's taps and the lanes' mail waited all that time. A turn leaves output, so this check reads two outputs:
#   1. the mtime of the sen-watch heartbeat file           (LEAD_OUTPUT_HEARTBEAT, default ~/.local/state/sen-watch/heartbeat)
#   2. the time of the LAST line of the lead's log that starts "YYYY-MM-DD HH:MM"
#                                                          (LEAD_OUTPUT_LOG, else .leadOutput.logPath in this host's
#                                                          overlay, else ~/.local/state/dreamteam/lead-liveness.log)
# The lead is live when EITHER is under 45 min old (LEAD_OUTPUT_MAX_MIN). An output that is missing, unreadable, or
# (the log) holds no stamped line counts as stale, with its own reason: the check fails closed.
#
# Judged only 06:00-22:00 local (LEAD_OUTPUT_FROM_H / LEAD_OUTPUT_TO_H); outside it the line is ok, "not judged".
#
# On a stall (both stale, inside the window) the line is fail, naming both ages. ONCE per stall (a state file,
# LEAD_OUTPUT_STATE/lead-output.stall, written BEFORE anything is sent and removed when an output is fresh again):
#   - gnome-speaks (curl -K its curl.conf; never "interrupt"),
#   - one Slack DM to JP from the familiar bot. His Slack user id is the lead's Slack id from the host overlay
#     (`.leadOutput.slackUser` in config.<host>.json beside config.json, merged by lib/config.sh; LEAD_OUTPUT_SLACK_USER
#     overrides), never in this public repo. No id, or not one, is fail closed: no DM, never a default, said on the
#     line and on stderr; the speech, the card and the Enter still run. SLACK_BOT_TOKEN is read from plan.realm.watch's
#     rendered slack-mirror.env as a secret (ours, no link, no group/other bits) and handed to curl on STDIN as a
#     header (`-K -`): never in argv, never printed,
#   - one `ask add` card on JP's queue (the durable text channel; merged by its key),
#   - ONE Enter typed into the lead's pane: the pane named in lead.session (lib/lead-record.sh), found on a tmux
#     socket by lib/pane-resolve.sh; exactly one match or nothing is typed. It runs FIRST, and the speech, the DM
#     and the card say what it did: "One Enter was sent to its pane" only when tmux took it, otherwise
#     "No Enter was sent (<reason>)".
# Never a kill, never a restart, never a second Enter in the same stall. Channels per skills/dreamteam/SKILL.md
# "REACHING JP".
#
# CHECK lead-output <ok|fail|warn> · <detail> · every 10 min, owner Sen      (dreamteam docs/CHECKS.md)
# (Not "lead-liveness": that name and its line file are lead-watchdog.sh's.)
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 0
HB="${LEAD_OUTPUT_HEARTBEAT:-$HOME/.local/state/sen-watch/heartbeat}"
# This host's config (config.json with its config.<host>.json overlay merged, scripts/lib/config.sh), read ONCE for the
# two host facts this public repo does not hold: the lead's log path and JP's Slack id. An overlay that exists but is
# not one JSON object (dreamteam_config rc 3) counts as no config: both fall back below.
CFG="${DREAMTEAM_CONFIG:-$here/../config.json}"
cfgjson=""
if . "$here/lib/config.sh" 2>/dev/null; then cfgjson=$(dreamteam_config "$CFG") || cfgjson=""; fi
# The lead's log: LEAD_OUTPUT_LOG, else .leadOutput.logPath (an absolute path; any other value is ignored with a note
# on stderr), else the generic default. A log that is not there is "no log file" (fail closed), as before.
LOG="${LEAD_OUTPUT_LOG:-}"
if [ -z "$LOG" ] && [ -n "$cfgjson" ]; then
    lp_type=$(jq -r '.leadOutput.logPath? | type' <<<"$cfgjson" 2>/dev/null)
    case "$lp_type" in
        null|"") ;;
        string)
            lp=$(jq -r '.leadOutput.logPath' <<<"$cfgjson" 2>/dev/null)
            if [[ "$lp" == /* && "$lp" != *$'\n'* ]]; then LOG=$lp
            else echo "lead-output: the overlay's .leadOutput.logPath is not an absolute path: ignored, the default applies" >&2; fi ;;
        *) echo "lead-output: the overlay's .leadOutput.logPath is not a string ($lp_type): ignored, the default applies" >&2 ;;
    esac
fi
LOG="${LOG:-$HOME/.local/state/dreamteam/lead-liveness.log}"
STATE="${LEAD_OUTPUT_STATE:-$HOME/.local/state/dreamteam}"
CHECKS="${CHECKS_DIR:-$HOME/.local/state/checks}"
RECORD="${LEAD_OUTPUT_RECORD:-${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}/lead.session}"
MAX_MIN="${LEAD_OUTPUT_MAX_MIN:-45}"
FROM_H="${LEAD_OUTPUT_FROM_H:-6}"
TO_H="${LEAD_OUTPUT_TO_H:-22}"
NOW="${LEAD_OUTPUT_NOW:-$(date +%s)}"
SPEAK_URL="${LEAD_OUTPUT_SPEAK_URL:-http://127.0.0.1:7710/speak}"
SPEAK_CONF="${LEAD_OUTPUT_SPEAK_CONF:-$HOME/.config/gnome-speaks/curl.conf}"
SLACK_ENV="${LEAD_OUTPUT_SLACK_ENV:-$HOME/.config/plan-realm-watch/feeds/slack-mirror.env}"
SLACK_URL="${LEAD_OUTPUT_SLACK_URL:-https://slack.com/api/chat.postMessage}"
# JP's Slack user id: LEAD_OUTPUT_SLACK_USER, else .leadOutput.slackUser of the config read above. No config, a
# missing key, or a value that is not a Slack user id all leave it empty, and slack_dm() then sends nothing.
JP_SLACK="${LEAD_OUTPUT_SLACK_USER:-}"
if [ -z "$JP_SLACK" ] && [ -n "$cfgjson" ]; then
    JP_SLACK=$(jq -r '.leadOutput.slackUser? // empty | strings' <<<"$cfgjson" 2>/dev/null)
fi
[[ "$JP_SLACK" =~ ^[UW][A-Z0-9]{6,20}$ ]] || JP_SLACK=""
STALL="$STATE/lead-output.stall"
OUT="$CHECKS/lead-output.line"
mkdir -p "$STATE" "$CHECKS" 2>/dev/null

line() {  # <status> <detail>: the one fixed-shape line
    printf 'CHECK lead-output %s · %s · every 10 min, owner Sen\n' "$1" "$2" | tee "$OUT"
}
for v in "$MAX_MIN" "$FROM_H" "$TO_H" "$NOW"; do
    [[ "$v" =~ ^[0-9]+$ ]] || { line fail "a setting is not a whole number: nothing judged"; exit 0; }
done

exec 8>"$STATE/lead-output.lock" || { line fail "cannot open the lock in $STATE"; exit 0; }
flock -n 8 || { line warn "another lead-output run holds the lock: nothing done this tick"; exit 0; }

# ── the two outputs: AGE_* in seconds, or WHY_* says why there is none ──────────────────────────────────────────────
AGE_HB=""; WHY_HB=""; AGE_LOG=""; WHY_LOG=""
if [ ! -e "$HB" ]; then WHY_HB="no heartbeat file"
elif [ ! -r "$HB" ]; then WHY_HB="heartbeat unreadable"
elif ! t=$(stat -c %Y -- "$HB" 2>/dev/null) || ! [[ "$t" =~ ^[0-9]+$ ]]; then WHY_HB="heartbeat mtime unreadable"
else AGE_HB=$(( NOW - t )); fi

if [ ! -e "$LOG" ]; then WHY_LOG="no log file"
elif [ ! -r "$LOG" ] || [ ! -f "$LOG" ]; then WHY_LOG="log unreadable"
else
    stamp=$(tac -- "$LOG" 2>/dev/null | grep -m1 -oE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}')
    if [ -z "$stamp" ]; then WHY_LOG="log has no stamped line"
    elif ! t=$(date -d "$stamp" +%s 2>/dev/null); then WHY_LOG="log's last stamp is not a time"
    else AGE_LOG=$(( NOW - t )); fi
fi
for a in AGE_HB AGE_LOG; do [ -n "${!a}" ] && [ "${!a}" -lt 0 ] && printf -v "$a" 0; done   # a clock a little ahead

mins() { echo "$(( $1 / 60 )) min"; }
desc_hb=${AGE_HB:+heartbeat $(mins "$AGE_HB") old}; desc_hb=${desc_hb:-$WHY_HB}
desc_log=${AGE_LOG:+log $(mins "$AGE_LOG") old}; desc_log=${desc_log:-$WHY_LOG}
LIMIT=$(( MAX_MIN * 60 ))

# ── live: either output is fresh. A stall, if one was recorded, is over ─────────────────────────────────────────────
if { [ -n "$AGE_HB" ] && [ "$AGE_HB" -lt "$LIMIT" ]; } || { [ -n "$AGE_LOG" ] && [ "$AGE_LOG" -lt "$LIMIT" ]; }; then
    cleared=""
    [ -e "$STALL" ] && rm -f -- "$STALL" && cleared="; the stall recorded earlier is over"
    line ok "$desc_hb, $desc_log (live under ${MAX_MIN} min)$cleared"
    exit 0
fi

# ── outside the window: not judged ──────────────────────────────────────────────────────────────────────────────────
H=$(date -d "@$NOW" +%-H)
if [ "$H" -lt "$FROM_H" ] || [ "$H" -ge "$TO_H" ]; then
    line ok "not judged outside ${FROM_H}:00-${TO_H}:00 (skip): $desc_hb, $desc_log"
    exit 0
fi

# ── a stall, inside the window ──────────────────────────────────────────────────────────────────────────────────────
if [ -e "$STALL" ]; then
    line fail "no lead output: $desc_hb, $desc_log; JP was told at $(date -d "@$(stat -c %Y -- "$STALL")" +%H:%M) for this stall, nothing sent again"
    exit 0
fi
# Recorded FIRST: a run that dies halfway through the channels must not send them all again next tick.
printf 'since=%s\n' "$NOW" > "$STALL.tmp" && mv -f -- "$STALL.tmp" "$STALL" \
    || { line fail "no lead output: $desc_hb, $desc_log; cannot record the stall in $STATE, so nothing was sent"; exit 0; }

# How long the lead has been quiet: the age of the FRESHER output that could be read (0 when neither could).
if [ -n "$AGE_HB" ] && [ -n "$AGE_LOG" ]; then quiet=$(( AGE_HB < AGE_LOG ? AGE_HB : AGE_LOG ))
else quiet=${AGE_HB:-${AGE_LOG:-0}}; fi
stale_min=$(( quiet / 60 ))
title_min=$(( stale_min > 0 ? stale_min : MAX_MIN ))   # neither readable: at least the limit
words="The fleet lead has written no output for at least ${MAX_MIN} minutes (${desc_hb}, ${desc_log})."
[ "$stale_min" -gt 0 ] && words="The fleet lead has written no output for ${stale_min} minutes (${desc_hb}, ${desc_log})."
sent=()

# ONE Enter into the lead's pane FIRST: the three messages below say what it did, never what it was meant to do.
enter_lead() {
    # shellcheck source=lib/lead-record.sh
    . "$here/lib/lead-record.sh" 2>/dev/null || { echo "no Enter (cannot read lib/lead-record.sh)"; return; }
    lead_record_read "$RECORD" || { echo "no Enter ($LR_ERR)"; return; }
    # shellcheck source=lib/pane-resolve.sh
    . "$here/lib/pane-resolve.sh" 2>/dev/null || { echo "no Enter (cannot read lib/pane-resolve.sh)"; return; }
    pr_sweep_panes
    local entry sock rest addr hits=0 hsock="" haddr=""
    for entry in "${PR_PANES[@]:-}"; do
        [ -n "$entry" ] || continue
        sock=${entry%%$'\t'*}; rest=${entry#*$'\t'}; addr=${rest%%$'\t'*}
        [ "$addr" = "$LR_PANE" ] && { hits=$((hits + 1)); hsock=$sock; haddr=$addr; }
    done
    [ "$hits" = 1 ] || { echo "no Enter ($hits panes named $LR_PANE)"; return; }
    if tmux -S "$hsock" send-keys -t "$haddr" Enter >/dev/null 2>&1; then echo "one Enter to $haddr"; else echo "Enter to $haddr not sent"; fi
}
entered=$(enter_lead)
case "$entered" in
    "one Enter to "*) enter_words="One Enter was sent to its pane." ;;
    "no Enter ("*)    enter_words="No Enter was sent (${entered#no Enter (}." ;;
    *)                enter_words="No Enter was sent (tmux did not take it)." ;;
esac

# 1. gnome-speaks (the token stays in its curl.conf)
if [ -r "$SPEAK_CONF" ]; then
    if printf '{"text":"%s","source":"lead-output"}' "lead-output: $words $enter_words" \
        | curl -s --max-time 10 -K "$SPEAK_CONF" -X POST "$SPEAK_URL" -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1
    then sent+=("speech"); else sent+=("speech not sent"); fi
else sent+=("speech not sent (no curl.conf)"); fi

# 2. Slack DM to JP from the familiar bot
slack_dm() {
    local f=$SLACK_ENV mode tok n
    if [ -z "$JP_SLACK" ]; then   # fail closed: no id, no DM, never a default channel
        echo "lead-output: slack not sent: no Slack id for JP in this host's overlay (.leadOutput.slackUser)" >&2
        echo "slack not sent (no Slack id for JP in this host's overlay)"; return
    fi
    [ -f "$f" ] && [ ! -L "$f" ] || { echo "no bot token file"; return; }
    [ -O "$f" ] || { echo "bot token file not ours"; return; }
    mode=$(stat -c %a -- "$f" 2>/dev/null) || { echo "bot token file unreadable"; return; }
    [ $(( 8#$mode & 8#077 )) -eq 0 ] || { echo "bot token file open to others (mode $mode)"; return; }
    n=$(grep -c '^SLACK_BOT_TOKEN=' -- "$f" 2>/dev/null)
    [ "$n" = 1 ] || { echo "no single SLACK_BOT_TOKEN"; return; }
    tok=$(sed -n 's/^SLACK_BOT_TOKEN=//p' -- "$f"); tok=${tok//\"/}; tok=${tok//\'/}; tok=${tok//[[:space:]]/}
    [[ "$tok" =~ ^xoxb-[A-Za-z0-9-]{20,250}$ ]] || { tok=""; echo "SLACK_BOT_TOKEN not well formed"; return; }
    case "$SLACK_URL" in https://*|http://127.0.0.1:*) ;; *) tok=""; echo "slack url not https"; return ;; esac
    local reply
    # The token goes to curl on STDIN as a config line (-K -): never in argv, never on screen. No redirects, no proxy.
    reply=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" \
        | curl -s --max-time 20 --noproxy '*' -K - -X POST "$SLACK_URL" \
            -H 'Content-Type: application/json; charset=utf-8' \
            --data-binary "{\"channel\":\"$JP_SLACK\",\"text\":\"lead-output: $words $enter_words A card is on your list.\",\"unfurl_links\":false}" 2>/dev/null)
    tok=""
    case "$reply" in *'"ok":true'*) echo "slack";; *) echo "slack not sent";; esac
}
sent+=("$(slack_dm)")

# 3. a card on JP's queue (durable text; merged by its key). Its words pass the plan's card lint (no loss words:
#    the reasons above say "no heartbeat file", never "missing"). A card the gateway refuses for any reason is filed
#    again with constant words (as realmwatch's decoy cards do), so a lint rule cannot keep the stall off his list.
card() {  # <title> <why>
    ask add --key "dreamteam:lead-output" --project dreamteam --owner lead-output --title "$1" \
        --action "do: open tmux spire and see why the lead takes no turns" --why "$2" \
        --lane admin --minutes 5 --due "$(date -d "@$NOW" +%Y-%m-%dT%H:%M)" --hard --close manual \
        --why-jp his-decision --choices "Wake the lead*=go,Leave it=no" >/dev/null 2>&1
}
if card "Look at the fleet lead: no output for ${title_min}+ min" \
        "$words Lanes' mail and your taps wait until it takes a turn. $enter_words Nothing was killed or restarted."
then sent+=("card")
elif card "Look at the fleet lead: it takes no turns" \
        "The fleet lead has written no output for a while. Lanes' mail and your taps wait until it takes a turn. $enter_words"
then sent+=("card (plain words)")
else sent+=("card not filed"); fi

sent+=("$entered")

detail=$(IFS=,; echo "${sent[*]}"); detail=${detail//,/, }
line fail "no lead output: $desc_hb, $desc_log; JP told once for this stall: $detail"
exit 0
