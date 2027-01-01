#!/bin/bash
# lead-liveness-check.sh — is the fleet lead taking turns? Measured by its OUTPUT, not its process.
#
# Why (TOOLING-FRICTION 2026-12-18 13:21, row e3aff1a): the lead took no turn from Thu 12-17 19:29 to Fri 12-18 13:12
# (18 h) while its process stayed alive. lead-watchdog.sh (CHECK lead-liveness) looks at the process, so it said
# nothing; JP's taps and the lanes' mail waited all that time. A turn leaves output, so this check reads two outputs:
#   1. the lead's TURN heartbeat: one line "<epoch> turn <n>" that scripts/lead-turn-heartbeat.sh writes on Stop, and
#      only for the lead's own session (LEAD_OUTPUT_HEARTBEAT, default ~/.local/state/dreamteam/lead-turn.heartbeat).
#      Its age is the age of its TURN: a turn number this check saw on an earlier tick keeps the time it had then,
#      whatever re-stamped the file since, so a timer cannot keep it fresh (xreview PR 497 r1 #1, ruled by the lead:
#      the sen-watch heartbeat is a timer's, rewritten every minute while its watch lives, stuck lead or not; it is
#      not read). A heartbeat that is not a regular file, or holds no turn count, is no evidence, with its reason.
#   2. the time of the LAST line of the lead's log that starts "YYYY-MM-DD HH:MM" or "- YYYY-MM-DD HH:MM"
#                                                          (LEAD_OUTPUT_LOG, else .leadOutput.logPath in this host's
#                                                          overlay, else ~/.local/state/dreamteam/lead-liveness.log)
# The lead is live when EITHER is under 45 min old (LEAD_OUTPUT_MAX_MIN). An output that is missing, unreadable, or
# (the log) holds no stamped line counts as stale, with its own reason: the check fails closed. A time more than
# 120 s ahead of the clock is no evidence either (r1 #4); within that it is clock skew, 0 min old.
# The line names what it read: each output's age, its turn or stamp, and where its path came from (env, overlay,
# default).
#
# Judged only 06:00-22:00 local (LEAD_OUTPUT_FROM_H / LEAD_OUTPUT_TO_H); outside it the line is ok, "not judged".
#
# On a stall (both stale, inside the window) the line is fail, naming both ages. A stall is recorded BEFORE anything
# is sent (LEAD_OUTPUT_STATE/lead-output.stall, "since=<epoch>"); what was DELIVERED is recorded apart, channel by
# channel, as each one goes (lead-output.told). A tick in the same stall sends each channel not yet delivered, never one
# that was (r1 #2, #6). An output newer than the recorded `since` ends that stall even if no tick saw it fresh: a later
# stall is a new one, told again (r1 #3). Delivered means: speech answered 2xx, Slack answered "ok": true, the card
# was filed. The channels, for each stall:
#   - gnome-speaks (curl -K its curl.conf; never "interrupt"),
#   - one Slack DM to JP from the familiar bot. His Slack user id is the lead's Slack id from the host overlay
#     (`.leadOutput.slackUser` in config.<host>.json beside config.json, merged by lib/config.sh; LEAD_OUTPUT_SLACK_USER
#     overrides), never in this public repo. No id, or not one, is fail closed: no DM, never a default, said on the
#     line and on stderr; the speech and the card still run. SLACK_BOT_TOKEN is read from plan.realm.watch's
#     rendered slack-mirror.env as a secret (ours, no link, no group/other bits) and handed to curl on STDIN as a
#     header (`-K -`): never in argv, never printed,
#   - one `ask add` card on JP's queue (the durable text channel; merged by its key),
# Nothing is typed into the lead's pane (Flow b2c35c95; an earlier form sent one Enter to an empty box, where it does nothing).
# The pane named in lead.session (lib/lead-record.sh), found on a tmux socket by lib/pane-resolve.sh (exactly one match, or none
# is read), is READ with pane_plain.py, and the messages say what it shows: one of our own phrases, never the pane's text.
# While a turn is running there (--busy), a silence under 180 min (LEAD_OUTPUT_BUSY_MAX_MIN) is warn and alerts nobody: the
# heartbeat is written only when a turn ends (Flow 99143a75). Past it the alert goes, turn or not: an 18 h stall can look like one.
# The card's id is kept (LEAD_OUTPUT_STATE/lead-output.card) and the card is withdrawn when the lead writes again (Flow e316a133).
# Never a kill, never a restart, never a key. Channels per skills/dreamteam/SKILL.md "REACHING JP".
#
# CHECK lead-output <ok|fail|warn> · <detail> · every 10 min, owner Sen      (dreamteam docs/CHECKS.md)
# (Not "lead-liveness": that name and its line file are lead-watchdog.sh's.)
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 0
HB_KIND="default"; [ -n "${LEAD_OUTPUT_HEARTBEAT:-}" ] && HB_KIND="env"
HB="${LEAD_OUTPUT_HEARTBEAT:-$HOME/.local/state/dreamteam/lead-turn.heartbeat}"
# This host's config (config.json with its config.<host>.json overlay merged, scripts/lib/config.sh), read ONCE for the
# two host facts this public repo does not hold: the lead's log path and JP's Slack id. An overlay that exists but is
# not one JSON object (dreamteam_config rc 3) counts as no config: both fall back below.
CFG="${DREAMTEAM_CONFIG:-$here/../config.json}"
cfgjson=""
if . "$here/lib/config.sh" 2>/dev/null; then cfgjson=$(dreamteam_config "$CFG") || cfgjson=""; fi
# The lead's log: LEAD_OUTPUT_LOG, else .leadOutput.logPath (an absolute path; any other value is ignored with a note
# on stderr), else the generic default. A log that is not there is "no log file" (fail closed), as before.
LOG="${LEAD_OUTPUT_LOG:-}"
LOG_KIND="default"; [ -n "$LOG" ] && LOG_KIND="env"
if [ -z "$LOG" ] && [ -n "$cfgjson" ]; then
    lp_type=$(jq -r '.leadOutput.logPath? | type' <<<"$cfgjson" 2>/dev/null)
    case "$lp_type" in
        null|"") ;;
        string)
            lp=$(jq -r '.leadOutput.logPath' <<<"$cfgjson" 2>/dev/null)
            if [[ "$lp" == /* && "$lp" != *$'\n'* ]]; then LOG=$lp; LOG_KIND="overlay"
            else echo "lead-output: the overlay's .leadOutput.logPath is not an absolute path: ignored, the default applies" >&2; fi ;;
        *) echo "lead-output: the overlay's .leadOutput.logPath is not a string ($lp_type): ignored, the default applies" >&2 ;;
    esac
fi
LOG="${LOG:-$HOME/.local/state/dreamteam/lead-liveness.log}"
STATE="${LEAD_OUTPUT_STATE:-$HOME/.local/state/dreamteam}"
CHECKS="${CHECKS_DIR:-$HOME/.local/state/checks}"
RECORD="${LEAD_OUTPUT_RECORD:-${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}/lead.session}"
MAX_MIN="${LEAD_OUTPUT_MAX_MIN:-45}"
BUSY_MAX="${LEAD_OUTPUT_BUSY_MAX_MIN:-180}"
FROM_H="${LEAD_OUTPUT_FROM_H:-6}"
TO_H="${LEAD_OUTPUT_TO_H:-22}"
SKEW="${LEAD_OUTPUT_SKEW_S:-120}"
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
# ask's filer is ASK_WHO, else the tmux session, else the project folder. The unit sets none of them, and `ask withdraw`
# lets only the filer withdraw, so the card is filed and withdrawn under this one name (dt#895 F1).
export ASK_WHO=lead-output
STALL="$STATE/lead-output.stall"
TOLD="$STATE/lead-output.told"       # one delivered channel per line, for the stall in $STALL
CARD="$STATE/lead-output.card"       # the id of the card on JP's list; it outlives the stall until the card is withdrawn
TURNS="$STATE/lead-output.turn"      # "<turn> <epoch>": the last turn seen and when it was written
OUT="$CHECKS/lead-output.line"
mkdir -p "$STATE" "$CHECKS" 2>/dev/null

line() {  # <status> <detail>: the one fixed-shape line (control characters in the detail become spaces)
    local d=${2//[$'\n\r\t']/ }
    printf 'CHECK lead-output %s · %s · every 10 min, owner Sen\n' "$1" "$d" | tee "$OUT"
}
for v in "$MAX_MIN" "$BUSY_MAX" "$FROM_H" "$TO_H" "$NOW" "$SKEW"; do
    [[ "$v" =~ ^[0-9]+$ ]] || { line fail "a setting is not a whole number: nothing judged"; exit 0; }
done

exec 8>"$STATE/lead-output.lock" || { line fail "cannot open the lock in $STATE"; exit 0; }
flock -n 8 || { line warn "another lead-output run holds the lock: nothing done this tick"; exit 0; }

# ── the two outputs: AGE_* in seconds, or WHY_* says why there is none ──────────────────────────────────────────────
AGE_HB=""; WHY_HB=""; AT_HB=""; TURN_HB=""; AGE_LOG=""; WHY_LOG=""; AT_LOG=""; STAMP_LOG=""
if [ ! -e "$HB" ] && [ ! -L "$HB" ]; then WHY_HB="no heartbeat file"
elif [ -L "$HB" ] || [ ! -f "$HB" ]; then WHY_HB="heartbeat is not a regular file (invalid source)"
elif [ ! -r "$HB" ]; then WHY_HB="heartbeat unreadable"
else
    hb_line=$(head -c 200 -- "$HB" 2>/dev/null | head -n 1)
    if ! [[ "$hb_line" =~ ^([0-9]{1,12})\ turn\ ([0-9]{1,12})$ ]]; then
        WHY_HB="heartbeat has no turn count (a timer's stamp is no turn)"
    else
        at=${BASH_REMATCH[1]}; turn=${BASH_REMATCH[2]}
        if [ "$at" -gt $(( NOW + SKEW )) ]; then WHY_HB="heartbeat time is in the future (no evidence)"
        else
            # the turn an earlier tick saw keeps the time it had then: re-stamping the file is no new turn
            seen_turn=""; seen_at=""
            [ -f "$TURNS" ] && read -r seen_turn seen_at < "$TURNS" 2>/dev/null
            if [ "$seen_turn" = "$turn" ] && [[ "$seen_at" =~ ^[0-9]{1,12}$ ]] && [ "$seen_at" -le "$at" ]; then at=$seen_at
            else printf '%s %s\n' "$turn" "$at" > "$TURNS.tmp" 2>/dev/null && mv -f -- "$TURNS.tmp" "$TURNS" 2>/dev/null; fi
            AT_HB=$at; TURN_HB=$turn; AGE_HB=$(( NOW - at ))
        fi
    fi
fi

if [ ! -e "$LOG" ]; then WHY_LOG="no log file"
elif [ ! -r "$LOG" ] || [ ! -f "$LOG" ]; then WHY_LOG="log unreadable"
else
    # r2 #1: the lead's log has been "- YYYY-MM-DD HH:MM ..." since 2026-12-25 10:28: the "- " is optional
    stamp=$(tac -- "$LOG" 2>/dev/null | grep -m1 -oE '^(- )?[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}')
    stamp=${stamp#- }
    if [ -z "$stamp" ]; then WHY_LOG="log has no stamped line"
    elif ! t=$(date -d "$stamp" +%s 2>/dev/null); then WHY_LOG="log's last stamp is not a time"
    elif [ "$t" -gt $(( NOW + SKEW )) ]; then WHY_LOG="log's last stamp is in the future (no evidence)"
    else AT_LOG=$t; STAMP_LOG=$stamp; AGE_LOG=$(( NOW - t )); fi
fi
for a in AGE_HB AGE_LOG; do [ -n "${!a}" ] && [ "${!a}" -lt 0 ] && printf -v "$a" 0; done   # clock skew (<= SKEW ahead)

mins() { echo "$(( $1 / 60 )) min"; }
desc_hb=${AGE_HB:+heartbeat $(mins "$AGE_HB") old (turn $TURN_HB; $HB_KIND path)}; desc_hb=${desc_hb:-$WHY_HB ($HB_KIND path)}
desc_log=${AGE_LOG:+log $(mins "$AGE_LOG") old (stamp $STAMP_LOG; $LOG_KIND path)}; desc_log=${desc_log:-$WHY_LOG ($LOG_KIND path)}
LIMIT=$(( MAX_MIN * 60 ))

# ── live: either output is fresh. A stall, if one was recorded, is over ─────────────────────────────────────────────
if { [ -n "$AGE_HB" ] && [ "$AGE_HB" -lt "$LIMIT" ]; } || { [ -n "$AGE_LOG" ] && [ "$AGE_LOG" -lt "$LIMIT" ]; }; then
    cleared=""
    [ -e "$STALL" ] && rm -f -- "$STALL" && cleared="; the stall recorded earlier is over"
    rm -f -- "$TOLD"
    if [ -f "$CARD" ]; then   # the card's premise is gone: off JP's list
        id=$(head -c 40 -- "$CARD" 2>/dev/null | head -n 1)
        if [[ "$id" =~ ^[0-9a-f]{6,16}$ ]]; then
            timeout -k 5 20 ask withdraw "$id" --who lead-output --why "The lead takes turns again: $desc_hb, $desc_log." >/dev/null 2>&1; rc=$?
            case "$rc" in
                0)  rm -f -- "$CARD"; cleared+="; card $id withdrawn" ;;
                22) rm -f -- "$CARD"; cleared+="; card $id left as it is (answered or closed)" ;;
                *)  cleared+="; card $id not withdrawn yet (rc $rc), tried again next tick" ;;
            esac
        else rm -f -- "$CARD"; fi
    fi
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
# The newest output this tick could read. Newer than the recorded stall's `since`: the lead took a turn after that
# stall began, so that stall ended between ticks and this one is new (r1 #3). A marker with no readable `since` is
# treated the same: told again rather than never.
latest=0
for a in "$AT_HB" "$AT_LOG"; do [ -n "$a" ] && [ "$a" -gt "$latest" ] && latest=$a; done
if [ -e "$STALL" ]; then
    since=$(sed -n 's/^since=\([0-9]\{1,12\}\)$/\1/p' -- "$STALL" 2>/dev/null | head -n 1)
    if [ -z "$since" ] || [ "$latest" -gt "$since" ]; then rm -f -- "$STALL" "$TOLD"; fi
fi
# How long the lead has been quiet: the age of the FRESHER output that could be read (0 when neither could).
if [ -n "$AGE_HB" ] && [ -n "$AGE_LOG" ]; then quiet=$(( AGE_HB < AGE_LOG ? AGE_HB : AGE_LOG ))
else quiet=${AGE_HB:-${AGE_LOG:-0}}; fi
stale_min=$(( quiet / 60 ))

# What the lead's pane shows, in one of our own phrases: "shows <…>", or "was not read (<why>)". The reader's answer counts only
# when it is one of its own words: on an error it prints the whole pane and exits 0.
read_pane() {
    # shellcheck source=lib/lead-record.sh
    . "$here/lib/lead-record.sh" 2>/dev/null || { echo "was not read (cannot read lib/lead-record.sh)"; return; }
    lead_record_read "$RECORD" || { echo "was not read ($LR_ERR)"; return; }
    # shellcheck source=lib/pane-resolve.sh
    . "$here/lib/pane-resolve.sh" 2>/dev/null || { echo "was not read (cannot read lib/pane-resolve.sh)"; return; }
    pr_sweep_panes
    local entry sock rest addr hits=0 hsock="" haddr="" cap state busy pp="$here/lib/pane_plain.py"
    for entry in "${PR_PANES[@]:-}"; do
        [ -n "$entry" ] || continue
        sock=${entry%%$'\t'*}; rest=${entry#*$'\t'}; addr=${rest%%$'\t'*}
        [ "$addr" = "$LR_PANE" ] && { hits=$((hits + 1)); hsock=$sock; haddr=$addr; }
    done
    [ "$hits" = 1 ] || { echo "was not read ($hits panes named $LR_PANE)"; return; }
    cap=$(tmux -S "$hsock" capture-pane -p -e -t "$haddr" 2>/dev/null) || { echo "was not read (tmux did not show $haddr)"; return; }
    state=$(printf '%s\n' "$cap" | python3 -I "$pp" --state 2>/dev/null)
    busy=$(printf '%s\n' "$cap" | python3 -I "$pp" --busy 2>/dev/null)
    case "$state" in typed|queued|ghost|empty|none) ;; *) echo "was not read (the pane reader gave no answer)"; return ;; esac
    case "$busy" in busy|idle|unknown|none) ;; *) echo "was not read (the pane reader gave no answer)"; return ;; esac
    if printf '%s\n' "$cap" | tail -n 20 | grep -qiE 'enter to confirm|esc to cancel'; then echo "shows a dialog that waits for an answer"
    elif [ "$busy" = busy ]; then echo "shows a running turn"
    else case "$state" in
        typed)  echo "shows typed words that were not sent" ;;
        queued) echo "shows a queued message" ;;
        none)   echo "shows no input box" ;;
        *)      echo "shows an empty input box" ;;   # ghost: the box's own grey suggestion
    esac; fi
}
pane=$(read_pane)
if [ ! -e "$STALL" ] && [ "$pane" = "shows a running turn" ] && [ "$quiet" -gt 0 ] && [ "$quiet" -lt $(( BUSY_MAX * 60 )) ]; then
    line warn "a turn is running in the lead's pane: $desc_hb, $desc_log; JP is told at ${BUSY_MAX} min without output"
    exit 0
fi
if [ ! -e "$STALL" ]; then
    # Recorded FIRST: "a stall was seen", never "JP was told" (that is $TOLD, written as each channel goes).
    rm -f -- "$TOLD"
    printf 'since=%s\n' "$NOW" > "$STALL.tmp" && mv -f -- "$STALL.tmp" "$STALL" \
        || { line fail "no lead output: $desc_hb, $desc_log; cannot record the stall in $STATE, so nothing was sent"; exit 0; }
fi
told_has() { [ -f "$TOLD" ] && grep -qx -- "$1" "$TOLD" 2>/dev/null; }
told_add() { printf '%s\n' "$1" >> "$TOLD" 2>/dev/null; }
if told_has speech && told_has slack && told_has card; then
    line fail "no lead output: $desc_hb, $desc_log; JP was told at $(date -d "@$(stat -c %Y -- "$TOLD")" +%H:%M) for this stall, nothing sent again"
    exit 0
fi
before=""; [ -s "$TOLD" ] && before=$(paste -sd, -- "$TOLD" 2>/dev/null); before=${before//,/, }   # delivered on an earlier tick

title_min=$(( stale_min > 0 ? stale_min : MAX_MIN ))   # neither readable: at least the limit
words="The fleet lead has written no output for at least ${MAX_MIN} minutes (${desc_hb}, ${desc_log})."
[ "$stale_min" -gt 0 ] && words="The fleet lead has written no output for ${stale_min} minutes (${desc_hb}, ${desc_log})."
sent=()

# 1. gnome-speaks (the token stays in its curl.conf). The body is built by jq, whatever the words hold (r1 #5), and
#    it counts as delivered only on a 2xx answer (r1 #6).
speak() {
    [ -r "$SPEAK_CONF" ] || { echo "speech not sent (no curl.conf)"; return; }
    local body code
    body=$(jq -cn --arg t "lead-output: $words Its pane $pane." '{text: $t, source: "lead-output"}' 2>/dev/null) \
        || { echo "speech not sent (no body)"; return; }
    code=$(printf '%s' "$body" | curl -s -o /dev/null -w '%{http_code}' --max-time 10 -K "$SPEAK_CONF" -X POST "$SPEAK_URL" \
        -H 'Content-Type: application/json' --data-binary @- 2>/dev/null)
    case "$code" in
        2[0-9][0-9]) echo "speech" ;;
        ""|000)      echo "speech not sent" ;;
        *)           echo "speech not sent (HTTP ${code//[^0-9]/})" ;;
    esac
}
if ! told_has speech; then r=$(speak); sent+=("$r"); [ "$r" = speech ] && told_add speech; fi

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
    local reply body
    body=$(jq -cn --arg c "$JP_SLACK" --arg t "lead-output: $words Its pane $pane. A card is on your list." \
        '{channel: $c, text: $t, unfurl_links: false}' 2>/dev/null) || { tok=""; echo "slack not sent (no body)"; return; }
    # The token goes to curl on STDIN as a config line (-K -): never in argv, never on screen. No redirects, no proxy.
    reply=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" \
        | curl -s --max-time 20 --noproxy '*' -K - -X POST "$SLACK_URL" \
            -H 'Content-Type: application/json; charset=utf-8' --data-binary "$body" 2>/dev/null)
    tok=""
    if jq -e '.ok == true' >/dev/null 2>&1 <<<"$reply"; then echo "slack"; else echo "slack not sent"; fi
}
if ! told_has slack; then r=$(slack_dm); sent+=("$r"); [ "$r" = slack ] && told_add slack; fi

# 3. a card on JP's queue (durable text; merged by its key). Its words pass the plan's card lint (no loss words:
#    the reasons above say "no heartbeat file", never "missing"). A card the gateway refuses for any reason is filed
#    again with constant words (as realmwatch's decoy cards do), so a lint rule cannot keep the stall off his list.
card_end="Answering this card starts nothing by itself; it leaves your list when the lead writes again."
card() {  # <title> <why>: files it and keeps its id, which the gateway prints as "filed <id>" or "merged into <id>"
    local out
    out=$(timeout -k 5 30 ask add --key "dreamteam:lead-output" --project dreamteam --owner lead-output --title "$1" \
        --action "do: open tmux spire and see why the lead takes no turns" --why "$2" \
        --lane admin --minutes 5 --due "$(date -d "@$NOW" +%Y-%m-%dT%H:%M)" --hard --close manual \
        --why-jp his-decision --choices "I'll look at it*=go,Leave it=no" 2>/dev/null) || return 1
    CARD_ID=""
    [[ "${out%%$'\n'*}" =~ ^(filed|merged\ into)\ ([0-9a-f]{6,16})(\ .*)?$ ]] && CARD_ID=${BASH_REMATCH[2]}
    if [ -n "$CARD_ID" ]; then printf '%s\n' "$CARD_ID" > "$CARD" 2>/dev/null || CARD_ID=""; fi
    no_id=""; [ -n "$CARD_ID" ] || no_id=" (no id read: it stays until someone closes it)"
}
if told_has card; then :
elif card "Look at the fleet lead: no output for ${title_min}+ min" \
        "$words Lanes' mail and your taps wait until it takes a turn. Its pane $pane. $card_end"
then sent+=("card$no_id"); told_add card
elif card "Look at the fleet lead: it takes no turns" \
        "The fleet lead has written no output for a while. Lanes' mail and your taps wait until it takes a turn. Its pane $pane. $card_end"
then sent+=("card (plain words)$no_id"); told_add card
else sent+=("card not filed"); fi

detail=$(IFS=,; echo "${sent[*]}"); detail=${detail//,/, }
line fail "no lead output: $desc_hb, $desc_log; sent for this stall: $detail; its pane $pane${before:+ (delivered earlier: $before)}"
exit 0
