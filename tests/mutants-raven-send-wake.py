#!/usr/bin/env python3
"""Mutation table for scripts/raven-send.sh --wake (perturb-raven-send-wake.sh, by hand).
usage: mutants-raven-send-wake.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

M = [
    ("R1-wakes-without-the-flag", '[ "$wake" = 1 ] || exit "$rc"', ':'),
    ("R2-a-failed-send-still-wakes", '[ "$rc" = 0 ] && [ "$dry" = 0 ] || exit "$rc"', '[ "$dry" = 0 ] || exit "$rc"'),
    ("R3-dry-run-wakes", '[ "$rc" = 0 ] && [ "$dry" = 0 ] || exit "$rc"', '[ "$rc" = 0 ] || exit "$rc"'),
    ("R4-lead-names-ignored", 'for n in $NEVER; do', 'for n in; do'),
    ("R5-lead-record-ignored", 'if lead_record_read "$STATE/lead.session" 2>/dev/null && [ "${LR_PANE%%:*}" = "$lane" ]; then', 'if false; then'),
    ("R6-host-of-the-record-ignored", """case $'\\n'"$rec"$'\\n' in *$'\\n'"host=$host"$'\\n'*) ;; *) say "skipped: not on this host" ;; esac""", """case $'\\n'"$rec"$'\\n' in *) ;; esac"""),
    ("R7-alive-ignored", '|| say "skipped: lane not alive"', '|| true'),
    ("R8-gap-ignored", '[ $((now - last)) -lt "$GAP" ]; then say', '[ 1 -eq 0 ]; then say'),
    ("R9-marker-never-written", """printf '%s\\n' "$now" > "$mark.tmp.$$" 2>/dev/null &&""", 'false &&'),
    ("R10-busy-pane-typed", '*) say "skipped: busy ($st/$bz)" ;;', '*) ;;'),
    ("R11-ghost-is-not-idle", 'empty/idle|ghost/idle) ;;', 'empty/idle) ;;'),
    ("R12-unknown-is-idle", 'empty/idle|ghost/idle) ;;', 'empty/idle|ghost/idle|empty/unknown) ;;'),
    ("R13-pause-not-2-s", 'LANE_TYPE_PAUSE=2 bash', 'LANE_TYPE_PAUSE=1 bash'),
    ("R14-message-body-typed", '"you have raven mail from $who — read your mailbox"', '"you have raven mail from $who — $*"'),
    ("R15-sender-not-cut-to-plain", """who=$(printf '%s' "$sender" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-40)""", 'who=$sender'),
    ("R16-lane-name-not-validated", '[[ "$lane" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] ||', 'true ||'),
    ("R17-flag-values-become-the-lane", '-kind|--kind|-reply-to|--reply-to|-ttl|--ttl|-service-key|--service-key|-socket|--socket) k=$((k + 2)); continue ;;', '-kind|--kind) k=$((k + 2)); continue ;;'),
    ("R18-as-value-not-read", '''sender="${args[$((k + 1))]:-$sender}"; k=$((k + 2)); continue ;;''', 'k=$((k + 1)); continue ;;'),
    ("R19-lane-type-failure-hidden", 'say "typed, NOT confirmed (lane-type exit $lrc)"', 'say "typed and submitted"'),
    ("R20-session-not-exact", """display-message -p -t "=$lane:" '#{pane_id}'""", """display-message -p -t "$lane" '#{pane_id}'"""),
    ("R21-lead-never-list-empty", 'NEVER="${RAVEN_WAKE_NEVER:-sen jp-eb lead team-lead}"', 'NEVER="${RAVEN_WAKE_NEVER:-}"'),
    ("R22-gap-default-zero", 'GAP="${RAVEN_WAKE_GAP:-300}"', 'GAP="${RAVEN_WAKE_GAP:-0}"'),
    ("R23-send-status-lost", 'timeout -k 5 60 "$RAVEN" send "${args[@]}"\nrc=$?', 'timeout -k 5 60 "$RAVEN" send "${args[@]}"\nrc=0'),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for n, _, _ in M:
            print(n)
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    n, old, new = M[i]
    s = open(src).read()
    if s.count(old) != 1:
        print(f"{n}: old text found {s.count(old)} times")
        sys.exit(3)
    open(dst, "w").write(s.replace(old, new))
