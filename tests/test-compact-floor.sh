#!/usr/bin/env bash
# dreamteam tests — the sweep's per-lane floor + room rule (Flow fead7c7a): after a /compact, the first lower reading
# is the lane's floor, and the sweep re-arms only above floor + 300k (on a 1M window; a small window keeps the flat
# percent). Hermetic, the same stubs as test-sweep-remote-compact.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SC="$ROOT/scripts/sweep-remote-compact.sh"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-cf.XXXXXX")" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
F="$TMP/fx"; mkdir -p "$F" "$TMP/st"
printf '%s\n' '#!/bin/bash' 'cat "$SRC_FX/registry"' > "$TMP/reg.sh"
printf '%s\n' '#!/bin/bash' 'echo "$*" >> "$SRC_FX/poke.log"; exit "$(cat "$SRC_FX/poke.rc" 2>/dev/null || echo 0)"' > "$TMP/poke.sh"
cat > "$TMP/ssh.sh" <<'EOS'
#!/bin/bash
host="$1"; shift; cmd="$*"
case "$cmd" in
  *list-panes*) lane=$(printf '%s' "$cmd" | sed -n "s/.*'=\([^:]*\):'.*/\1/p"); cat "$SRC_FX/panes.$lane" 2>/dev/null ;;
  *capture-pane*) p=$(grep -m1 -oE '%[0-9]+' <<<"$cmd" | sed -n 1p); cat "$SRC_FX/cap.${p#%}" 2>/dev/null ;;
esac
EOS
chmod +x "$TMP"/*.sh
export SRC_FX="$F" SRC_REGISTRY="$TMP/reg.sh" SRC_POKE="$TMP/poke.sh" SRC_SSH="$TMP/ssh.sh" SRC_HOST=familiar SRC_STATE="$TMP/st"
# pane <ctx%> <used> <total>: an idle pane, empty box, the status line "ctx N% (USED/TOTAL)"
pane() { printf '● out\n╭────────╮\n│ ❯  │\n╰────────╯\n  ctx %s%% (%s/%s)\n' "$1" "$2" "$3" > "$F/cap.1"; }
run() { OUT=$(bash "$SC" "$@" 2>&1); }
nlog() { [ -f "$F/poke.log" ] && wc -l < "$F/poke.log" || echo 0; }
clear_markers() { rm -f "$TMP/st/nudged-a" "$TMP/st/tried-a" "$F/poke.log"; }   # as if the 6 h and 30 min holds ran out
printf 'a\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %1 > "$F/panes.a"

# 1. no floor known yet: the flat threshold as before (72 % on a 1M window is sent)
pane 72 720k 1M; run
[ "$(nlog)" = 1 ] && ok "no floor yet: 72 % is sent at the flat 45 %" || bad "no floor: not sent ($OUT)"
# 2. the first reading below the send is the lane's floor
clear_markers; pane 61 610k 1M; run
[ "$(cat "$TMP/st/floor-a" 2>/dev/null)" = 610000 ] && ok "the first lower reading after a send is recorded as the floor (610000)" || bad "floor not recorded: $(cat "$TMP/st/floor-a" 2>&1)"
# 3. the churn case (Sen 12-26 10:39): back at 61-62 % after a compact, above the flat 45 % but under floor + 300k: held, said
[ "$(nlog)" = 0 ] && ok "61 % right after the compact is not sent again (under 610k + 300k)" || bad "re-sent at the floor: $(cat "$F/poke.log")"
pane 62 620k 1M; run
[ "$(nlog)" = 0 ] && ok "62 % is still under the floor + room: not sent" || bad "62 % sent"
grep -qF 'pane a@serialhub: ctx 62% → /compact held (under its floor 610k + room 300k: re-arms at 900k, the 90 % cap)' <<< "$OUT" && ok "the held line names the floor, where it re-arms and the cap" || bad "no floor line: $OUT"
# 4. above floor + room it is sent
pane 91 910k 1M; run
[ "$(nlog)" = 1 ] && ok "91 % (910k, at floor + room) is sent" || bad "91 % not sent: $OUT"
# 5. a lower floor later (a better compact) replaces the old one; a higher reading after it does not
clear_markers; pane 40 400k 1M; run
[ "$(cat "$TMP/st/floor-a" 2>/dev/null)" = 400000 ] && ok "a lower reading after the new send becomes the floor (400000)" || bad "floor not lowered: $(cat "$TMP/st/floor-a" 2>&1)"
pane 50 500k 1M; run
[ "$(cat "$TMP/st/floor-a" 2>/dev/null)" = 400000 ] && ok "a higher reading does not raise the floor" || bad "floor raised: $(cat "$TMP/st/floor-a" 2>&1)"
# 6. the floor is read only near its send: 2 h after the send a lower reading is work done, not the floor
clear_markers; pane 95 950k 1M; run; touch -d '3 hours ago' "$TMP/st/await-floor-a"; clear_markers; pane 30 300k 1M; run
[ "$(cat "$TMP/st/floor-a" 2>/dev/null)" = 400000 ] && ok "a reading 3 h after the send does not set the floor" || bad "late reading set the floor: $(cat "$TMP/st/floor-a" 2>&1)"
# 7. a small window keeps the flat percent: 200k, floor 60k recorded, 50 % is sent
rm -f "$TMP"/st/*; echo 60000 > "$TMP/st/floor-a"; clear_markers; pane 50 100k 200k; run
[ "$(nlog)" = 1 ] && ok "a 200k window ignores the floor + 300k rule (50 % sent)" || bad "200k window held: $OUT"
# 8. the re-arm point never passes 90 % of the window: floor 700k, 91 % is sent
rm -f "$TMP"/st/*; echo 700000 > "$TMP/st/floor-a"; clear_markers; pane 91 910k 1M; run
[ "$(nlog)" = 1 ] && ok "floor 700k: re-arm capped at 900k, 91 % is sent" || bad "cap missing: $OUT"
# 9. a floor file that is not a whole decimal number is ignored (flat rule), never trusted: "0x7FFFF" would be 524k to
#    bash arithmetic and hold this 50 % pane
rm -f "$TMP"/st/*; echo '0x7FFFF' > "$TMP/st/floor-a"; clear_markers; pane 50 500k 1M; run
[ "$(nlog)" = 1 ] && ok "a garbled floor file falls back to the flat 45 %" || bad "garbled floor: $OUT"
# 10. dry run records no send (no await marker)
rm -f "$TMP"/st/*; clear_markers; pane 72 720k 1M; run --dry-run
[ ! -e "$TMP/st/await-floor-a" ] && ok "--dry-run leaves no floor-await marker" || bad "dry run wrote await"
# 11. a 1.2M-style total with a decimal is read ("1.2M" = 1200000): floor 500k, 60 % (720k) is held
rm -f "$TMP"/st/*; echo 500000 > "$TMP/st/floor-a"; clear_markers; pane 60 720k 1.2M; run
[ "$(nlog)" = 0 ] && grep -qF 're-arms at 800k)' <<< "$OUT" && ok "a 1.2M window: held under 800k" || bad "1.2M window: $OUT"

# 12. review r1 C1: the status line reads 0 after a compact until the first request; 0, or a reading under the sane
#     minimum (20k), never sets a floor, and the true floor is still read after it
rm -f "$TMP"/st/*; clear_markers; pane 72 720k 1M; run; clear_markers; pane 0 0k 1M; run
[ ! -e "$TMP/st/floor-a" ] && ok "a 0 reading after the send sets no floor" || bad "0 became the floor: $(cat "$TMP/st/floor-a")"
pane 1 10k 1M; run
[ ! -e "$TMP/st/floor-a" ] && ok "a 10k reading (under the 20k minimum) sets no floor" || bad "10k became the floor: $(cat "$TMP/st/floor-a")"
pane 61 610k 1M; run
[ "$(cat "$TMP/st/floor-a" 2>/dev/null)" = 610000 ] && [ "$(nlog)" = 0 ] && ok "after the 0 reading, 610k is the floor and the lane is held" || bad "after 0: floor $(cat "$TMP/st/floor-a" 2>&1), sent $(nlog)"
# 13. review r1 C2: an undelivered /compact (poke exit 3) sets no floor; the lane is tried again on the flat rule
rm -f "$TMP"/st/*; clear_markers; echo 3 > "$F/poke.rc"; pane 72 720k 1M; run; echo 0 > "$F/poke.rc"
[ ! -e "$TMP/st/await-floor-a" ] && ok "a failed poke (exit 3) leaves no floor-await marker" || bad "await kept after exit 3"
clear_markers; pane 72 719k 1M; run
[ ! -e "$TMP/st/floor-a" ] && [ "$(nlog)" = 1 ] && ok "after a failed send, 719k sets no floor and 72 % is sent again" || bad "after exit 3: floor $(cat "$TMP/st/floor-a" 2>&1), sent $(nlog)"
# 14. exit 5 (submission unknown, usual after /compact) keeps the await, but a floor needs a real drop (5 % of USED)
rm -f "$TMP"/st/*; clear_markers; echo 5 > "$F/poke.rc"; pane 72 720k 1M; run; echo 0 > "$F/poke.rc"
[ -e "$TMP/st/await-floor-a" ] && ok "exit 5 keeps the floor-await marker" || bad "exit 5 dropped the await"
clear_markers; pane 70 700k 1M; run
[ ! -e "$TMP/st/floor-a" ] && ok "700k after a send at 720k (under a 5 % drop) sets no floor" || bad "a 3 % dip became the floor: $(cat "$TMP/st/floor-a")"
pane 60 600k 1M; run
[ "$(cat "$TMP/st/floor-a" 2>/dev/null)" = 600000 ] && ok "600k (a real drop) is the floor" || bad "600k not recorded: $(cat "$TMP/st/floor-a" 2>&1)"
# 15. a floor file with a leading zero is not a decimal number: ignored (bash would read it as octal)
rm -f "$TMP"/st/*; echo 0810000 > "$TMP/st/floor-a"; clear_markers; pane 50 500k 1M; run
[ "$(nlog)" = 1 ] && ! grep -q 'value too great\|syntax error' <<< "$OUT" && ok "a leading-zero floor file falls back to the flat 45 %, no bash error" || bad "leading zero: $OUT"

echo "---"; echo "test-compact-floor: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
