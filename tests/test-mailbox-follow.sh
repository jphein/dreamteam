#!/usr/bin/env bash
# dreamteam tests — scripts/lib/mailbox_follow.py: sen-watch's mailbox follow resumes where the last watch stopped
# (friction 9a9bf5b, 12-19 10:39: lines appended between two watch-once runs were never printed). Hermetic: a private
# mailbox and state; every follower this suite starts is ended by its own pid (timeout), never by pattern.
# Also pins that scripts/sen-watch.sh follows the mailbox through it, not through `agent-mail watch`.
set -uo pipefail
ROOT="${MF_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
MF="$ROOT/scripts/lib/mailbox_follow.py"
T="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${T:?}"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && printf '      got: %s\n' "$2"; }
export MAILBOX_FOLLOW_POLL=0.1
ts() { date -d "@$(( $(date +%s) - ${1:-0} ))" +%Y-%m-%dT%H:%M:%S%z; }
# run <secs> <mailbox> <state>: one watch, ended after <secs>; stdout to $T/out
run() { timeout "$1" python3 -I "$MF" --state "$3" --prefix '[agent-mail] ' "$2" > "$T/out" 2> "$T/err"; }
# bg <mailbox> <state>: a watch in the background; its pid in BGP
bg() { python3 -I "$MF" --state "$2" --prefix '[agent-mail] ' "$1" > "$T/out" 2> "$T/err" & BGP=$!; sleep 0.5; }
out() { cat "$T/out"; }

# 1. first start: history is not replayed; a line appended while it runs is printed
M="$T/m1.md"; S="$T/s1"
printf '%s from=a@h: old one\n%s from=a@h: old two\n' "$(ts 30)" "$(ts 20)" > "$M"
bg "$M" "$S"; printf '%s from=b@h: new\n' "$(ts)" >> "$M"; sleep 0.6; kill "$BGP"; wait "$BGP" 2>/dev/null
grep -q 'old' "$T/out" && bad "1: a first start replays history" "$(out)" || ok "1: a first start does not replay history"
grep -q '^\[agent-mail\] .* from=b@h: new$' "$T/out" && ok "1b: a line appended during the watch is printed with the prefix" || bad "1b: appended line" "$(out)"

# 2. THE BUG: three lines appended while NO watch runs (one routed by wake, no_poke) are all printed by the next watch,
#    in order. Lines older than the replay window so only the cursor can bring them.
export MAILBOX_FOLLOW_REPLAY=0
{ printf '%s from=lane-a@h: [raven 01AAA] first\n' "$(ts 80)"
  printf '%s from=lane-b@h: [raven 01BBB wake no_poke] second, routed by wake\n' "$(ts 60)"
  printf '%s from=lane-c@h: [raven 01CCC] third\n' "$(ts 10)"; } >> "$M"
run 1.5 "$M" "$S"
[ "$(out)" = "$(sed --sandbox -n '4,6s/^/[agent-mail] /p' "$M")" ] && ok "2: three lines appended between watches are all printed, in order" || bad "2: lines appended between watches" "$(out)"
run 1 "$M" "$S"
[ ! -s "$T/out" ] && ok "2b: the next watch prints none of them again" || bad "2b: reprinted" "$(out)"

# 3. replay: a line written but maybe lost in the pipe (within the window) is printed again on the next start;
#    a line before the cursor and older than the window is not
M="$T/m3.md"; S="$T/s3"; printf '%s from=c@h: long ago\n' "$(ts 900)" > "$M"
run 0.6 "$M" "$S"
printf '%s from=c@h: recent\n' "$(ts 5)" >> "$M"
export MAILBOX_FOLLOW_REPLAY=600
run 1 "$M" "$S"; first=$(out)
run 1 "$M" "$S"
[ "$first" = "[agent-mail] $(tail -n1 "$M")" ] && [ "$(out)" = "[agent-mail] $(tail -n1 "$M")" ] && ok "3: a line within the replay window is printed again on the next start" || bad "3: replay" "$first / $(out)"
grep -q 'long ago' "$T/out" && bad "3b: a line older than the window is replayed" "$(out)" || ok "3b: a line older than the window is not replayed"
export MAILBOX_FOLLOW_REPLAY=0

# 4. a last line with no newline waits for its newline
M="$T/m4.md"; S="$T/s4"; : > "$M"
bg "$M" "$S"; printf '%s from=d@h: half' "$(ts)" >> "$M"; sleep 0.5
[ ! -s "$T/out" ] && ok "4: a line with no newline is not printed yet" || bad "4: partial printed" "$(out)"
printf ' done\n' >> "$M"; sleep 0.5; kill "$BGP"; wait "$BGP" 2>/dev/null
grep -q 'from=d@h: half done$' "$T/out" && ok "4b: it is printed whole once its newline arrives" || bad "4b: partial line" "$(out)"

# 5. the mailbox replaced (another inode) since the last watch: all of the new file is printed
printf '%s from=e@h: in the new file\n' "$(ts)" > "$T/new.md"; mv "$T/new.md" "$M"
run 1 "$M" "$S"
[ "$(out)" = "[agent-mail] $(cat "$M")" ] && ok "5: a replaced mailbox is read from its start" || bad "5: replaced" "$(out)"

# 6. the mailbox shortened in place: read from its start
: > "$M"; printf '%s from=f@h: x\n' "$(ts)" >> "$M"
run 1 "$M" "$S"
grep -q 'from=f@h: x$' "$T/out" && ok "6: a shortened mailbox is read from its start" || bad "6: shortened" "$(out)"

# 6c. replaced and then shortened WHILE a watch runs: each new content is printed
M="$T/m6.md"; S="$T/s6"; printf '%s from=f@h: before\n' "$(ts)" > "$M"
bg "$M" "$S"
printf '%s from=f@h: swapped in\n' "$(ts)" > "$T/swap.md"; mv "$T/swap.md" "$M"; sleep 0.5
printf '%s from=f@h: after truncate, longer than before\n' "$(ts)" > "$M"; sleep 0.5   # shortened and refilled in one go
kill "$BGP"; wait "$BGP" 2>/dev/null
grep -q 'swapped in$' "$T/out" && grep -q 'after truncate, longer than before$' "$T/out" && ok "6c: a mailbox replaced, then shortened, during the watch is read from its start each time" || bad "6c: replace/shorten while following" "$(out)"

# 7. terminal controls removed, a long line cut to 4000 bytes with [cut], one line out per line in
M="$T/m7.md"; S="$T/s7"; : > "$M"
bg "$M" "$S"
printf '%s from=g@h: a\033[31mred\033[0m \x07bell\n' "$(ts)" >> "$M"
printf '%s from=g@h: %s\n' "$(ts)" "$(head -c 6000 /dev/zero | tr '\0' x)" >> "$M"
sleep 0.6; kill "$BGP"; wait "$BGP" 2>/dev/null
l1=$(sed --sandbox -n 1p "$T/out"); l2=$(sed --sandbox -n 2p "$T/out")
case "$l1" in *$'\033'*|*$'\a'*) bad "7: controls kept" "$l1" ;; *'a[31mred[0m bell') ok "7: ESC and BEL removed, the rest kept" ;; *) bad "7: control removal" "$l1" ;; esac
[ "${#l2}" -le 4000 ] && [ "${l2: -5}" = "[cut]" ] && [ "$(wc -l < "$T/out")" = 2 ] && ok "7b: a long line is cut to 4000 bytes, two lines out" || bad "7b: cut" "${#l2} $(wc -l < "$T/out")"

# 8. a backlog over MAX: one line saying how many were skipped and how to read them, then the newest MAX
M="$T/m8.md"; S="$T/s8"; printf '%s from=h@h: seed\n' "$(ts 100)" > "$M"
run 0.6 "$M" "$S"
for i in $(seq 1 8); do printf '%s from=h@h: n%s\n' "$(ts 90)" "$i" >> "$M"; done
MAILBOX_FOLLOW_MAX=3 run 1 "$M" "$S"
[ "$(sed --sandbox -n 1p "$T/out")" = "[agent-mail] 5 earlier mailbox lines not shown (the watch was away): agent-mail inbox m8 8" ] \
  && [ "$(sed --sandbox -n '2,4p' "$T/out" | sed --sandbox 's/.*: //' | tr '\n' ' ')" = "n6 n7 n8 " ] && ok "8: a backlog over MAX names the skipped count, then the newest MAX" || bad "8: backlog" "$(out)"

# 9. an unwritable state never silences a line
M="$T/m9.md"; : > "$M"; S="$T/no/such/dir/state"
bg "$M" "$S"; printf '%s from=i@h: still printed\n' "$(ts)" >> "$M"; sleep 0.5; kill "$BGP"; wait "$BGP" 2>/dev/null
grep -q 'still printed' "$T/out" && grep -q 'cannot save the position' "$T/err" && ok "9: an unwritable state prints, with one stderr note" || bad "9: unwritable state" "$(out) / $(cat "$T/err")"

# 10. a mailbox that does not exist yet is waited for, and read from its first byte when it appears
M="$T/m10.md"; S="$T/s10"
bg "$M" "$S"; printf '%s from=j@h: born\n' "$(ts)" > "$M"; sleep 0.6; kill "$BGP"; wait "$BGP" 2>/dev/null
grep -q 'from=j@h: born$' "$T/out" && ok "10: a mailbox created after the start is read from its first byte" || bad "10: late mailbox" "$(out)"

# 11. usage
python3 -I "$MF" >/dev/null 2>&1; [ $? = 22 ] && ok "11: no arguments: exit 22" || bad "11: usage rc"

# 12. sen-watch follows the mailbox through this follower, with a state under its state dir
W="$ROOT/scripts/sen-watch.sh"
grep -q 'agent-mail watch sen' "$W" && bad "12: sen-watch still uses agent-mail watch (starts at the end)" || ok "12: sen-watch no longer uses agent-mail watch"
grep -q 'mailbox_follow.py" --state "\$STATE/agent-mail.cursor"' "$W" && ok "12b: sen-watch runs mailbox_follow.py with its cursor in \$STATE" || bad "12b: sen-watch wiring"

echo "mailbox-follow tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
