#!/usr/bin/env bash
# dreamteam tests — sweep-remote-compact.sh: item 2 of the lead's sweep for a lane on ANOTHER host (Flow 19f0b211).
# Hermetic: stub registry (list --all), stub ssh (answers list-panes and capture-pane from fixture files per host),
# stub poke (logs the call, exit code from a file), a fixture state dir. The REAL pane_plain.py reads the captures.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SC="$ROOT/scripts/sweep-remote-compact.sh"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-src.XXXXXX")" || exit 2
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
echo "$host $cmd" >> "$SRC_FX/ssh.log"
case "$cmd" in
  *list-panes*) lane=$(printf '%s' "$cmd" | sed -n "s/.*'=\([^:]*\):'.*/\1/p"); cat "$SRC_FX/panes.$lane" 2>/dev/null ;;
  *capture-pane*) p=$(printf '%s' "$cmd" | grep -oE '%[0-9]+' | head -1); cat "$SRC_FX/cap.${p#%}" 2>/dev/null ;;
esac
EOS
chmod +x "$TMP"/*.sh
export SRC_FX="$F" SRC_REGISTRY="$TMP/reg.sh" SRC_POKE="$TMP/poke.sh" SRC_SSH="$TMP/ssh.sh" SRC_HOST=familiar SRC_STATE="$TMP/st"
reset() { rm -f "$F"/* "$TMP"/st/*; }
box() { printf 'work\nctx %s%%\n╭────────╮\n│ ❯ %s │\n╰────────╯\n' "$1" "${2:-}"; }
run() { OUT=$(bash "$SC" "$@" 2>&1); RC=$?; }
nlog() { [ -f "$F/poke.log" ] && wc -l < "$F/poke.log" || echo 0; }

# 1. a remote lane at 47 %, empty box: poked with /compact, one line says so, marker written
reset; printf 'nebula\tserialhub\tno\tsid\t/x\tm\n' > "$F/registry"; echo %7 > "$F/panes.nebula"; box 47 > "$F/cap.7"
run
[ "$(nlog)" = 1 ] && grep -qx 'nebula /compact' "$F/poke.log" && ok "47 % on another host: poke.sh nebula /compact" || bad "47 %: not poked (log: $(cat "$F/poke.log" 2>&1))"
grep -q 'pane nebula@serialhub: ctx 47% → /compact sent (item 2)' <<< "$OUT" && ok "the sweep's line is printed" || bad "no sent line: $OUT"
# 1b. the boundary: exactly 45 % is poked, 44 % is not (see 3)
reset; printf 'e\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %4 > "$F/panes.e"; box 45 > "$F/cap.4"; run
[ "$(nlog)" = 1 ] && ok "exactly 45 % is poked" || bad "45 % not poked"
# 1c. a marker older than the hold lets the next nudge through
touch -d '7 hours ago' "$TMP/st/nudged-e"; rm -f "$F/poke.log"; run
[ "$(nlog)" = 1 ] && ok "a 7-hour-old marker does not block a new /compact" || bad "old marker blocked"
reset; printf 'nebula\tserialhub\tno\tsid\t/x\tm\n' > "$F/registry"; echo %7 > "$F/panes.nebula"; box 47 > "$F/cap.7"; run
# 2. the same again inside the hold: not poked twice
run; [ "$(nlog)" = 1 ] && ok "no second /compact inside the hold" || bad "poked twice"
# 3. below the threshold; a lane on THIS host; a parked lane: nothing
reset; printf 'a\tserialhub\tno\t-\t/x\tm\nb\tfamiliar\tno\t-\t/x\tm\nc\tserialhub\tyes\t-\t/x\tm\n' > "$F/registry"
echo %1 > "$F/panes.a"; box 44 > "$F/cap.1"; echo %2 > "$F/panes.b"; box 80 > "$F/cap.2"; echo %3 > "$F/panes.c"; box 80 > "$F/cap.3"
run; [ "$(nlog)" = 0 ] && ok "44 %, same-host and parked lanes are left alone" || bad "poked a lane it must not: $(cat "$F/poke.log")"
# 4. typed text in the box, and a busy pane: not poked
reset; printf 'a\tserialhub\tno\t-\t/x\tm\nb\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"
echo %1 > "$F/panes.a"; box 60 'half a line' > "$F/cap.1"
echo %2 > "$F/panes.b"; printf '● Thinking…\nctx 60%%\n╭────╮\n│ ❯  │\n╰────╯\n' > "$F/cap.2"
run; [ "$(nlog)" = 0 ] && ok "typed box and busy pane are not poked" || bad "poked a typed or busy pane"
# 5. unreadable lanes are SAID: two panes, a failed capture
reset; printf 'a\tserialhub\tno\t-\t/x\tm\nb\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"
printf '%%1\n%%2\n' > "$F/panes.a"; box 60 > "$F/cap.1"; echo %5 > "$F/panes.b"
run
[ "$(nlog)" = 0 ] && ok "a session with two panes is never poked (not guessed)" || bad "poked one of two panes"
grep -q 'pane a@serialhub: UNREAD' <<< "$OUT" && grep -q 'pane b@serialhub: UNREAD' <<< "$OUT" && ok "two panes and a failed capture are said as UNREAD" || bad "unread not said: $OUT"
# 6. poke failing is said, no marker, so the next run tries again
reset; printf 'a\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %1 > "$F/panes.a"; box 50 > "$F/cap.1"; echo 4 > "$F/poke.rc"
run; grep -q 'NOT taken (poke exit 4)' <<< "$OUT" && [ ! -e "$TMP/st/nudged-a" ] && ok "a failed poke is said and leaves no marker" || bad "failed poke: $OUT"
# 7. dry run types nothing; an unreadable registry exits 1
echo 0 > "$F/poke.rc"; rm -f "$F/poke.log"; run --dry-run
grep -q 'would send /compact' <<< "$OUT" && [ "$(nlog)" = 0 ] && ok "--dry-run says it would, types nothing" || bad "dry run: $OUT"
printf '#!/bin/bash\nexit 1\n' > "$TMP/reg.sh"; run; [ "$RC" = 1 ] && ok "an unreadable registry exits 1" || bad "registry failure rc=$RC"
echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
