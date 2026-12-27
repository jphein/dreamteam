#!/usr/bin/env bash
# dreamteam tests: TOOLING-FRICTION L753 (2026-12-19 09:53): the CHECK quota-resume warn line re-woke the lead every 2 min because its
# countdown text changes ("tried N min ago, next try in M min"), so the 10-min identical-line dedupe never matched: three wakes in six
# minutes for one unchanged state.  The dedupe KEY now folds those two numbers on a CHECK quota-resume line; the line that is PRINTED is
# untouched.  Another seat, another outcome or another count still makes a new line.
# Hermetic like test-watch-once-dedupe.sh: watch-once.sh runs from a copy of the tree under test with sen-watch.sh stubbed to print
# $STUB_LINES; a private SEN_WATCH_STATE per case.  WO_ROOT: the tree under test (default this repo; the red run points it at the old tree).
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WO_ROOT:-$HERE}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }

R="$T/root"; mkdir -p "$R/scripts/lib"
cp "$ROOT/scripts/watch-once.sh" "$R/scripts/watch-once.sh"
cp "$ROOT/scripts/lib/die-with-parent.py" "$R/scripts/lib/die-with-parent.py"
cat > "$R/scripts/sen-watch.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB_LINES"
sleep 2
EOF
run() {
  local st=$1; shift
  printf '%s\n' "$@" > "$T/lines"
  STUB_LINES="$T/lines" SEN_WATCH_STATE="$st" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
out() { cat "$T/out"; }

Q1='[check-fail] CHECK quota-resume warn · 1 pane walled · fx-seat (seat wall: tried 0 min ago, next try in 30 min) · sweep'
Q2='[check-fail] CHECK quota-resume warn · 1 pane walled · fx-seat (seat wall: tried 2 min ago, next try in 28 min) · sweep'
Q3='[check-fail] CHECK quota-resume warn · 1 pane walled · fx-seat (seat wall: tried 4 min ago, next try in 26 min) · sweep'
MARK='[agent-mail] a mail line'
MARK2='[agent-mail] a second mail line'

# 1. the first line is printed, as it is
S1="$T/s1"; mkdir -p "$S1"
run "$S1" "$Q1"
[ "$(out)" = "$Q1" ] && ok "1: the first quota-resume warn line is printed untouched" || bad "1: first line" "$(out)"
# 2. the same state two minutes later (only the countdown differs) is skipped
run "$S1" "$Q2" "$MARK"
[ "$(out)" = "$MARK" ] && ok "2: the same warn two minutes on (countdown differs) is skipped" || bad "2: countdown repeat printed" "$(out)"
# 3. and the next one too
run "$S1" "$Q3" "$MARK2"
[ "$(out)" = "$MARK2" ] && ok "3: a third countdown repeat is skipped too" || bad "3: third countdown repeat printed" "$(out)"
# 4. another seat is another line
Q4="${Q1//fx-seat/other-seat}"
run "$S1" "$Q4"
[ "$(out)" = "$Q4" ] && ok "4: another seat's warn is printed" || bad "4: another seat" "$(out)"
# 5. another outcome (a bounce) is another line
Q5='[check-fail] CHECK quota-resume warn · 1 pane walled · fx-seat (seat wall: continue typed, bounced: the notice is still up, next try in 30 min) · sweep'
run "$S1" "$Q5"
[ "$(out)" = "$Q5" ] && ok "5: another outcome (a bounce) is printed" || bad "5: other outcome" "$(out)"
# 6. another count of walled panes is another line
Q6="${Q1/1 pane walled/2 panes walled}"
run "$S1" "$Q6"
[ "$(out)" = "$Q6" ] && ok "6: a different count of walled panes is printed" || bad "6: other count" "$(out)"
# 7. control: only a CHECK quota-resume line folds: the same shape under another check keeps its numbers in the key
S7="$T/s7"; mkdir -p "$S7"
X1='[check-fail] CHECK other-check warn · fx-seat (tried 0 min ago, next try in 30 min)'
X2='[check-fail] CHECK other-check warn · fx-seat (tried 2 min ago, next try in 28 min)'
run "$S7" "$X1"
run "$S7" "$X2"
[ "$(out)" = "$X2" ] && ok "7: control: another check's changing numbers are not folded" || bad "7: control" "$(out)"
# 8. control: the identical quota-resume line is still skipped
S8="$T/s8"; mkdir -p "$S8"
run "$S8" "$Q1"
run "$S8" "$Q1" "$MARK"
[ "$(out)" = "$MARK" ] && ok "8: control: the identical line is skipped as before" || bad "8: identical" "$(out)"

# 9. the host-suffixed check name (check_name in scripts/lib/check-line.sh: quota-resume-<host> off the lead host) folds the same way
S9="$T/s9"; mkdir -p "$S9"
H1='[check-fail] CHECK quota-resume-gpu0 warn · 1 pane walled · fx-seat (seat wall: tried 0 min ago, next try in 30 min) · sweep'
H2='[check-fail] CHECK quota-resume-gpu0 warn · 1 pane walled · fx-seat (seat wall: tried 2 min ago, next try in 28 min) · sweep'
run "$S9" "$H1"
run "$S9" "$H2" "$MARK"
[ "$(out)" = "$MARK" ] && ok "9: a quota-resume-<host> countdown repeat is skipped" || bad "9: host-suffixed repeat printed" "$(out)"
# 10. the host-suffixed line of another host is another line
H3="${H1//gpu0/gpu1}"
run "$S9" "$H3"
[ "$(out)" = "$H3" ] && ok "10: another host's quota-resume line is printed" || bad "10: other host" "$(out)"
# 11. the real wrapper shape quota_resume.py prints, plain name, countdown folded
S11="$T/s11"; mkdir -p "$S11"
W1='[check-fail] CHECK quota-resume warn · 2 panes read, 1 walled: fx-seat (seat wall: tried 0 min ago, next try in 30 min) · every 2 min, owner the lead'
W2='[check-fail] CHECK quota-resume warn · 2 panes read, 1 walled: fx-seat (seat wall: tried 2 min ago, next try in 28 min) · every 2 min, owner the lead'
run "$S11" "$W1"
run "$S11" "$W2" "$MARK"
[ "$(out)" = "$MARK" ] && ok "11: the real wrapper shape folds" || bad "11: real wrapper repeat printed" "$(out)"
# 12. the non-seat wall countdown "waits N s for the reset" folds, plain and host-suffixed
S12="$T/s12"; mkdir -p "$S12"
N1='[check-fail] CHECK quota-resume warn · 9 panes read, 1 walled: nebula (waits 412 s for the reset) · every 2 min, owner the lead'
N2='[check-fail] CHECK quota-resume warn · 9 panes read, 1 walled: nebula (waits 292 s for the reset) · every 2 min, owner the lead'
run "$S12" "$N1"
run "$S12" "$N2" "$MARK"
[ "$(out)" = "$MARK" ] && ok "12: a waits-N-s countdown repeat is skipped" || bad "12: waits countdown printed" "$(out)"
NH1="${N1/quota-resume /quota-resume-gpu0 }"; NH2="${N2/quota-resume /quota-resume-gpu0 }"
S12b="$T/s12b"; mkdir -p "$S12b"
run "$S12b" "$NH1"
run "$S12b" "$NH2" "$MARK"
[ "$(out)" = "$MARK" ] && ok "13: the same, host-suffixed" || bad "13: host-suffixed waits printed" "$(out)"
# 14. control: another walled pane under a waits line is another line
N3="${N1/nebula/luna-map}"
run "$S12" "$N3"
[ "$(out)" = "$N3" ] && ok "14: control: another pane's waits line is printed" || bad "14: control" "$(out)"

echo "watch-once quota countdown: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
