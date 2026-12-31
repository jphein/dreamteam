#!/usr/bin/env bash
# dreamteam — sen-watch's seen markers survive the watch being ended on its first line (Sen 12-17 13:5x: the watch
# exited twice on the SAME [sent] mail, because watch-once.sh's sweep TERMed the loop between its print and its append).
# The functions under test are cut out of scripts/sen-watch.sh itself (lineout, emit_seen); nothing here runs the watch.
# Hermetic: a private TMP, every process this test starts is killed by its own pid or process group, never by pattern.
set -uo pipefail
ROOT="${SEEN_MARK_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)" || exit 1
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
groups=()
trap 'for g in "${groups[@]}"; do kill -KILL -- "-$g" 2>/dev/null; done; rm -rf "${TMP:?}"' EXIT

# cut a top-level function out of sen-watch.sh: from "^name() {" to the first "^}"
cut_fn() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {on=1} on {print} on && /^\}/ {exit}' "$W"; }
cut_fn lineout > "$TMP/fns.sh"
cut_fn emit_seen >> "$TMP/fns.sh"
if grep -q '^emit_seen()' "$TMP/fns.sh"; then pass "sen-watch.sh defines emit_seen"; else fail "sen-watch.sh defines emit_seen (the print and its mark are not one guarded step)"; fi

# (1) the sweep: a reader takes the FIRST line and at once TERMs the writer's whole group, KILL 1 s later (as
#     watch-once.sh and die-with-parent.py do). The print is slow (a lineout that holds 0.3 s after writing), so the
#     TERM lands between the print and the mark. The mark must still be written.
# sweep_case <name> <writer body>: prints "marked" or "unmarked"
sweep_case() {
  local d="$TMP/$1"; mkdir -p "$d"; : > "$d/seen"; mkfifo "$d/out"
  # shellcheck disable=SC2016
  setsid bash -c '
    . "$0"
    lineout() { cat; sleep 0.3; }      # writes the line at once, returns 0.3 s later: the window the TERM falls in
    seen=$1
    eval "$2"
    sleep 30' "$TMP/fns.sh" "$d/seen" "$2" > "$d/out" 2>/dev/null &
  local wpid=$!; groups+=("$wpid")
  local line; IFS= read -r line < "$d/out"
  kill -TERM -- "-$wpid" 2>/dev/null
  sleep 1; kill -KILL -- "-$wpid" 2>/dev/null; wait "$wpid" 2>/dev/null
  [ "$line" = "[sent] abc123 the mail" ] || echo "bad-line:$line"
  if grep -qxF abc123 "$d/seen"; then echo marked; else echo unmarked; fi
}
r=$(sweep_case new 'emit_seen "$seen" abc123 "[sent] abc123 the mail"')
[ "$r" = marked ] && pass "a watch ended on its first line leaves that line's mark (emit_seen)" || fail "a watch ended on its first line left no mark: the next watch prints the same line again ($r)"
# positive control: the old shape (print, then append, nothing held) loses the mark under the same sweep
r=$(sweep_case old 'printf "%s\n" "[sent] abc123 the mail" | lineout "" && printf "%s\n" abc123 >> "$seen"')
[ "$r" = unmarked ] && pass "control: the old print-then-append shape loses the mark under the same sweep (the instrument sees it)" || fail "control: the old shape kept its mark, so case (1) proves nothing ($r)"

# (2) a print that fails (the reader is already gone) writes no mark: the line is printed by the next watch instead
d="$TMP/closed"; mkdir -p "$d"; : > "$d/seen"
( . "$TMP/fns.sh"; sleep 0.3; emit_seen "$d/seen" def456 "[sent] def456 nobody reads this" ) | true
if grep -qxF def456 "$d/seen"; then fail "a failed print (closed pipe) still wrote its mark: that line is lost"; else pass "a failed print (closed pipe) writes no mark"; fi

# (3) the plain case: printed, then marked; and the signals are default again afterwards
d="$TMP/plain"; mkdir -p "$d"; : > "$d/seen"
# "back to default" needs a start at default: a job in the background of a script inherits SIGINT ignored, and "trap -" goes
# back to that. The ignore here is that caller (friction 2026-12-27 17:10); env starts the check at the defaults either way.
out=$( trap '' INT; env --default-signal=TERM,HUP,INT bash -c '. "$1"; emit_seen "$2" ghi789 "[squire] ghi789 DONE"; trap -p TERM HUP INT' _ "$TMP/fns.sh" "$d/seen" )
[ "$out" = "[squire] ghi789 DONE" ] && pass "the line is printed once and TERM/HUP/INT are back to default after it" || fail "plain print or trap restore wrong: $(printf '%q' "$out")"
grep -qxF ghi789 "$d/seen" && pass "the plain case writes its mark" || fail "the plain case wrote no mark"

# (4) both seen-marker loops in sen-watch.sh use it: no print-then-append left
if grep -nE "lineout ''? *&& *printf .*>> *\"\\\$(seen|sentseen)\"" "$W" >/dev/null; then fail "a loop still prints and then appends outside emit_seen"; else pass "no loop prints and appends outside emit_seen"; fi
n=$(grep -cE 'emit_seen "\$(seen|sentseen)"' "$W")
[ "$n" -eq 2 ] && pass "the squire and sent loops both mark through emit_seen" || fail "expected 2 emit_seen calls (squire, sent), found $n"

echo "seen-mark: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
