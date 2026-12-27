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
  *capture-pane*) p=$(grep -m1 -oE '%[0-9]+' <<<"$cmd" | sed -n 1p); cat "$SRC_FX/cap.${p#%}" 2>/dev/null ;;
esac
EOS
chmod +x "$TMP"/*.sh
export SRC_FX="$F" SRC_REGISTRY="$TMP/reg.sh" SRC_POKE="$TMP/poke.sh" SRC_SSH="$TMP/ssh.sh" SRC_HOST=familiar SRC_STATE="$TMP/st"
reset() { rm -f "$F"/* "$TMP"/st/*; }
box() { printf 'work\n╭────────╮\n│ ❯ %s │\n╰────────╯\n  ctx %s%% (%sk/1M)\n' "${2:-}" "$1" "$(( $1 * 10 ))"; }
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
touch -d '7 hours ago' "$TMP/st/nudged-e" "$TMP/st/tried-e"; rm -f "$F/poke.log"; run   # both markers old (the attempt one is 30 min)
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
echo %2 > "$F/panes.b"; printf '● Thinking…\n╭────╮\n│ ❯  │\n╰────╯\n  ctx 60%% (600k/1M) · esc to interrupt\n' > "$F/cap.2"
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
echo 0 > "$F/poke.rc"; rm -f "$F/poke.log" "$TMP/st/tried-a"; run --dry-run   # (6) left an attempt marker: 30 min hold
grep -q 'would send /compact' <<< "$OUT" && [ "$(nlog)" = 0 ] && ok "--dry-run says it would, types nothing" || bad "dry run: $OUT"
printf '#!/bin/bash\nexit 1\n' > "$TMP/reg.sh"; run; [ "$RC" = 1 ] && ok "an unreadable registry exits 1" || bad "registry failure rc=$RC"
# 8. Flow 3010dc18 (Sen 2026-12-18 15:3x): a pane MID-TURN is held and SAID, no marker, and compacted on the first
#    idle pass. fbox <ctx> [footer tail]: a framed box with Claude Code's status line under it.
printf '%s\n' '#!/bin/bash' 'cat "$SRC_FX/registry"' > "$TMP/reg.sh"   # (7) left a registry that fails on purpose
fbox() { printf '● out\n╭────────╮\n│ ❯  │\n╰────────╯\n  Fable 5.2 · ctx %s%% (500k/1M)%s\n' "$1" "${2:-}"; }
reset; printf 'b\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %2 > "$F/panes.b"; fbox 50 ' · esc to interrupt' > "$F/cap.2"
run
[ "$(nlog)" = 0 ] && ok "busy ('esc to interrupt' in the footer, ctx 50 %): not poked" || bad "busy pane poked: $(cat "$F/poke.log")"
grep -qF 'pane b@serialhub: ctx 50% → /compact held (busy)' <<< "$OUT" && ok "busy: the held line is printed" || bad "no held line: $OUT"
[ -z "$(ls -A "$TMP/st")" ] && ok "busy: no marker of any kind (the first idle pass is not blocked)" || bad "busy wrote a marker: $(ls "$TMP/st")"
fbox 50 > "$F/cap.2"; run
[ "$(nlog)" = 1 ] && grep -q 'pane b@serialhub: ctx 50% → /compact sent (item 2)' <<< "$OUT" && ok "the same pane idle on the next pass: compacted" || bad "idle pass not compacted: $OUT"
reset; printf 'b\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %2 > "$F/panes.b"
printf '● out\n✻ Thinking… (12s · ↓ 1.2k tokens)\n\n╭────────╮\n│ ❯  │\n╰────────╯\n  ctx 60%% (600k/1M)\n' > "$F/cap.2"; run
[ "$(nlog)" = 0 ] && grep -qF 'ctx 60% → /compact held (busy)' <<< "$OUT" && ok "a live spinner above the box: held (busy)" || bad "spinner pane: $OUT"
printf '● out\n✻ Worked for 3m 2s\n\n╭────────╮\n│ ❯  │\n╰────────╯\n  ctx 60%% (600k/1M)\n' > "$F/cap.2"; run
[ "$(nlog)" = 1 ] && ok "a past-tense 'Worked for' line is idle: compacted (the old regex read it as busy)" || bad "past-tense pane not compacted: $OUT"
# 9. a QUEUED box (a line rendered faint waits behind a turn, the hint under it) is not idle either
reset; printf 'q\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %3 > "$F/panes.q"
printf '● out\n╭────────╮\n│ ❯ \033[2m/compact\033[0m │\n│ Press up to edit queued messages │\n╰────────╯\n  ctx 55%% (550k/1M)\n' > "$F/cap.3"; run
[ "$(nlog)" = 0 ] && grep -qF 'pane q@serialhub: ctx 55% → /compact held (queued)' <<< "$OUT" && ok "a queued box: held (queued), not poked" || bad "queued pane: nlog $(nlog), $OUT"
# 10. ONE send per 30 min whatever poke's exit: a poke that fails, a second pass inside 30 min: no second send
reset; printf 'a\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %1 > "$F/panes.a"; fbox 50 > "$F/cap.1"; echo 5 > "$F/poke.rc"
run; run
[ "$(nlog)" = 1 ] && ok "poke exit 5, then a second pass: ONE send, not two" || bad "sent $(nlog) times"
grep -qE 'pane a@serialhub: ctx 50% → /compact held \(tried [0-9]+ min ago\)' <<< "$OUT" && ok "the second pass says why it held" || bad "no tried line: $OUT"
[ -e "$TMP/st/tried-a" ] && [ ! -e "$TMP/st/nudged-a" ] && ok "the attempt marker is written, the 6 h marker is not (no confirmed send)" || bad "markers: $(ls "$TMP/st")"
touch -d '31 minutes ago' "$TMP/st/tried-a"; run
[ "$(nlog)" = 2 ] && ok "control: an attempt 31 min old lets the next send through" || bad "31-min-old attempt blocked: $(nlog)"
echo 0 > "$F/poke.rc"; touch -d '31 minutes ago' "$TMP/st/tried-a"; run; touch -d '31 minutes ago' "$TMP/st/tried-a"; run
[ "$(nlog)" = 3 ] && [ -e "$TMP/st/nudged-a" ] && ok "a confirmed send keeps the 6 h hold (one more send, then none)" || bad "6 h hold after a confirmed send: $(nlog)"
# 11. control (Sen 17:1x): a frame holding only a sent-prompt echo (❯ on background 48;5;237, the line dreamteam PR 502
#     measured on a live pane). Only --state empty | ghost may get /compact (line "case "$box" in empty|ghost)").
#     Before PR 502 the parser read that frame as TYPED (the echo's text is not faint): held (typed text in its box).
#     With PR 502 merged the parser itself reads it as state none with --typed empty, and it is held (no input box).
#     The stub below still prints that reading through SRC_PLAIN with --busy FORCED to idle (only the plain read goes
#     to the real parser): a forced-idle check of the state gate, not of the busy reading (xreview 501 r1 #7).
#     Either way: no /compact.
echobox() { printf '● out\n╭────────╮\n\033[38;5;246m\033[48;5;237m❯ \033[38;5;231mlane mail: line 1097\033[39m\n╰────────╯\n  Fable 5.2 · ctx 50%% (500k/1M)\n'; }
reset; printf 'e\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %6 > "$F/panes.e"; echobox > "$F/cap.6"; run
[ "$(nlog)" = 0 ] && grep -qxF 'pane e@serialhub: ctx 50% → /compact held (no input box)' <<< "$OUT" && ok "control: an echo-only frame under this parser (PR 502: an echo is never the box) is no input box: held, not poked" || bad "echo frame (this parser): nlog $(nlog), $OUT"
printf '#!/usr/bin/env python3\nimport os, sys\nif "--state" in sys.argv: print("none"); sys.exit(0)\nif "--typed" in sys.argv: sys.exit(0)\nif "--busy" in sys.argv: print("idle"); sys.exit(0)\nos.execv(sys.executable, [sys.executable, "-I", sys.argv[0] + ".real"] + sys.argv[1:])\n' > "$TMP/p502.py"
cp "$ROOT/scripts/lib/pane_plain.py" "$TMP/p502.py.real"
reset; printf 'e\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %6 > "$F/panes.e"; echobox > "$F/cap.6"; SRC_PLAIN="$TMP/p502.py" run
[ "$(nlog)" = 0 ] && grep -qxF 'pane e@serialhub: ctx 50% → /compact held (no input box)' <<< "$OUT" && ok "control: the same frame under PR 502's reading (state none, --typed empty): held (no input box), not poked" || bad "echo frame (502 reading): nlog $(nlog), $OUT"
# 12. xreview 501 r1 #1: two OVERLAPPING passes send ONE /compact. (The held-line check reads both files with grep itself: a
#     `cat o1 o2 | grep -q` under pipefail is a false red whenever grep matches in o1 and exits before cat writes o2.) A `touch` stub on PATH is a two-party barrier at the
#     attempt marker (tried-<lane>), which a pass writes only after it judged both markers absent: it waits there
#     until the other pass has reached it too, or has exited (a pass held by the lock never does), so both have judged
#     before either writes, however slowly either starts (60 s cap): only a per-lane lock taken before the judgement
#     makes it one send. Any other touch goes straight to the real one.
mkdir -p "$TMP/bar"; RT=$(command -v touch)
printf '#!/bin/bash\ncase "${*: -1}" in */tried-*) %s "$SRC_FX/bar.$$"; for _ in $(seq 600); do [ "$(ls "$SRC_FX"/bar.* 2>/dev/null | wc -l)" -ge 2 ] && break; ls "$SRC_FX"/done.* >/dev/null 2>&1 && break; sleep 0.1; done ;; esac\nexec %s "$@"\n' "$RT" "$RT" > "$TMP/bar/touch"; chmod +x "$TMP/bar/touch"
reset; printf 'a\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %1 > "$F/panes.a"; fbox 50 > "$F/cap.1"
{ PATH="$TMP/bar:$PATH" bash "$SC" > "$TMP/o1" 2>&1; touch "$F/done.1"; } & p1=$!
{ PATH="$TMP/bar:$PATH" bash "$SC" > "$TMP/o2" 2>&1; touch "$F/done.2"; } & p2=$!
wait "$p1" "$p2"
[ "$(nlog)" = 1 ] && ok "two overlapping passes: ONE /compact" || bad "overlapping passes sent $(nlog): $(cat "$TMP/o1" "$TMP/o2")"
grep -qhE 'pane a@serialhub: ctx 50% → /compact held \((another pass holds this lane|tried [0-9]+ min ago)\)' "$TMP/o1" "$TMP/o2" && ok "…and the other pass says it held" || bad "no held line: $(cat "$TMP/o1" "$TMP/o2")"
# 13. xreview 501 r1 #2: the spinner above the reader's window: --busy reads unknown, the sweep holds and says so
reset; printf 'u\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %8 > "$F/panes.u"
printf '✻ Thinking… (12s)\noutput 1\noutput 2\noutput 3\noutput 4\noutput 5\noutput 6\noutput 7\noutput 8\n╭────────╮\n│ ❯  │\n╰────────╯\n  ctx 50%% (500k/1M)\n' > "$F/cap.8"; run
[ "$(nlog)" = 0 ] && grep -qxF 'pane u@serialhub: ctx 50% → /compact held (busy state unknown)' <<< "$OUT" && ok "a spinner above the window: held (busy state unknown), not poked" || bad "spinner above the window: nlog $(nlog), $OUT"
# 14. Flow 19994633: ctx is read from the STATUS LINE only (sen-sweep's ctx_of). A number quoted in the transcript
#     ("ctx 80%") is not the lane's own: with a real 30 % status line it is not poked; with no full-form status line
#     at all, nothing is read, nothing is poked; the status line's own number still counts when a quote sits above it
#     and when the agents panel below it quotes a different one.
run() { rm -f "$F/poke.log" "$TMP"/st/*; OUT=$(bash "$SC" "$@" 2>&1); RC=$?; }   # each case below is a fresh pass
reset; printf 'q\tserialhub\tno\t-\t/x\tm\n' > "$F/registry"; echo %3 > "$F/panes.q"
printf '● the lane said: ctx 80%% (800k/1M) is high\nctx 82%%\n╭────────╮\n│ ❯  │\n╰────────╯\n  Fable 5.2 · ctx 30%% (300k/1M)\n' > "$F/cap.3"; run
[ "$(nlog)" = 0 ] && ok "a quoted 'ctx 80%' in the transcript, real status line 30 %: not poked" || bad "quoted ctx poked: $(cat "$F/poke.log")"
printf '● the lane said: ctx 80%% (800k/1M) is high\n╭────────╮\n│ ❯  │\n╰────────╯\n' > "$F/cap.3"; run
[ "$(nlog)" = 0 ] && [ -z "$OUT" ] && ok "a quote and no status line: nothing read, not poked" || bad "no status line: nlog $(nlog), $OUT"
printf '● quoting ctx 80%% (800k/1M)\n╭────────╮\n│ ❯ ctx 90%% (900k/1M) │\n╰────────╯\n  Fable 5.2 · ctx 30%% (300k/1M)\n' > "$F/cap.3"; run
[ "$(nlog)" = 0 ] && ok "a quote typed in the input box does not count either" || bad "box quote poked: $(cat "$F/poke.log")"
printf '● quoting ctx 20%% (200k/1M)\n╭────────╮\n│ ❯  │\n╰────────╯\n  Fable 5.2 · ctx 50%% (500k/1M)\n  ⎿ task: ctx 10%% (100k/1M)\n' > "$F/cap.3"; run
[ "$(nlog)" = 1 ] && grep -qF 'pane q@serialhub: ctx 50% → /compact sent (item 2)' <<< "$OUT" && ok "the status line's 50 % counts over a quote above and one below it" || bad "status line not read: nlog $(nlog), $OUT"
# 15. Flow 93b17b4f (owner Sen, 2026-12-23): the --busy read dropped its stderr and exit code (2>/dev/null || turn=""),
#     so a failed reader was held as plain "busy". Now each failure HOLDS (the fail-safe) and is said: the reader's exit
#     code and the first of its stderr; an answer that is not one word (pane_plain.py prints the whole screen, exit 0,
#     when it fails inside); an empty answer. Hostile stderr is text. No stderr file is left in the state dir.
reset; printf 'x\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %9 > "$F/panes.x"; box 50 > "$F/cap.9"
REAL_PLAIN="$ROOT/scripts/lib/pane_plain.py"
stub_plain() {   # stub_plain <file> <python lines for the --busy mode>: every other mode goes to the real reader
  printf '#!/usr/bin/env python3\nimport os, sys\nif "--busy" in sys.argv:\n%s\nos.execv(sys.executable, [sys.executable, "-I", %s] + sys.argv[1:])\n' "$2" "'$REAL_PLAIN'" > "$1"
}
stub_plain "$TMP/pfail.py" '    sys.stderr.write("Traceback (most recent call last):\nValueError: boom\n"); sys.exit(3)'
SRC_PLAIN="$TMP/pfail.py" run
[ "$(nlog)" = 0 ] && grep -qxF 'pane x@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy exit 3: Traceback (most recent call last): ValueError: boom)' <<< "$OUT" && ok "a failing reader: held, its exit code and stderr said" || bad "failing reader: nlog $(nlog), $OUT"
ls "$TMP/st" | grep -q 'busy-err' && bad "a stderr file is left in the state dir: $(ls "$TMP/st")" || ok "no stderr file left in the state dir"
stub_plain "$TMP/pscreen.py" '    print("the whole\nscreen as text"); sys.exit(0)'
SRC_PLAIN="$TMP/pscreen.py" run
[ "$(nlog)" = 0 ] && grep -qxF 'pane x@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy printed 5 words, not one answer)' <<< "$OUT" && ok "a screen instead of an answer: held, said" || bad "screen answer: nlog $(nlog), $OUT"
stub_plain "$TMP/pidlefail.py" '    print("idle"); sys.stderr.write("late failure\n"); sys.exit(1)'
SRC_PLAIN="$TMP/pidlefail.py" run
[ "$(nlog)" = 0 ] && grep -qxF 'pane x@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy exit 1: late failure)' <<< "$OUT" && ok "'idle' from a reader that exits 1: held, not taken as idle" || bad "idle + exit 1: nlog $(nlog), $OUT"
stub_plain "$TMP/pnone.py" '    sys.exit(0)'
SRC_PLAIN="$TMP/pnone.py" run
[ "$(nlog)" = 0 ] && grep -qxF 'pane x@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy printed nothing)' <<< "$OUT" && ok "an empty answer: held, said" || bad "empty answer: nlog $(nlog), $OUT"
stub_plain "$TMP/phostile.py" "    sys.stderr.write(\"a\\x27b \$(touch $TMP/PWN1) \`touch $TMP/PWN2\` \\x1b[31mred\\x07\\n\"); sys.exit(4)"
SRC_PLAIN="$TMP/phostile.py" run
[ ! -e "$TMP/PWN1" ] && [ ! -e "$TMP/PWN2" ] && ok "hostile stderr: nothing in it ran" || bad "hostile stderr ran"
grep -qF "exit 4: a'b \$(touch $TMP/PWN1) \`touch $TMP/PWN2\` [31mred)" <<< "$OUT" && ok "hostile stderr: said as text" || bad "hostile line: $(printf '%s' "$OUT" | od -c | head -4)"
printf '%s' "$OUT" | grep -q $'\033\|\a' && bad "an escape or bell byte reached the line" || ok "no escape or bell byte in the line"
# control: the real reader on the same pane: poked (the stubs, not the pane, made the holds)
run; [ "$(nlog)" = 1 ] && ok "control: the real reader on the same pane: poked" || bad "control: nlog $(nlog), $OUT"
# 16. xreview 618 r1: a NUL in the answer, mktemp failing, per-lane reset, overlapping readers, an ended pass's file
# a NUL inside "idle" (bash's $(...) would drop it and read "idle"): held, said
stub_plain "$TMP/pnul.py" '    sys.stdout.write("i\0dle\n"); sys.exit(0)'
reset; printf 'x\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %9 > "$F/panes.x"; box 50 > "$F/cap.9"
SRC_PLAIN="$TMP/pnul.py" run
[ "$(nlog)" = 0 ] && grep -qxF 'pane x@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy printed a NUL byte)' <<< "$OUT" && ok "'i<NUL>dle': held, said, not taken as idle" || bad "NUL answer: nlog $(nlog), $OUT"
# mktemp fails (a stub on PATH): a failing reader is held and says its stderr was not kept; an idle one is still poked
mkdir -p "$TMP/nomk"; printf '#!/bin/bash\nexit 1\n' > "$TMP/nomk/mktemp"; chmod +x "$TMP/nomk/mktemp"
reset; printf 'x\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %9 > "$F/panes.x"; box 50 > "$F/cap.9"
PATH="$TMP/nomk:$PATH" SRC_PLAIN="$TMP/pfail.py" run
[ "$(nlog)" = 0 ] && grep -qxF "pane x@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy exit 3: its stderr not kept: no temp file in $TMP/st)" <<< "$OUT" && ok "no temp file + a failing reader: held, said" || bad "no mktemp + fail: nlog $(nlog), $OUT"
PATH="$TMP/nomk:$PATH" run
[ "$(nlog)" = 1 ] && ok "no temp file + an idle reader: poked (the fallback reads)" || bad "no mktemp + idle: nlog $(nlog), $OUT"
# two lanes in one pass, the first failing, the second idle: the second is poked (nothing carried over)
printf '#!/usr/bin/env python3\nimport subprocess, sys\nd = sys.stdin.buffer.read()\nif "--busy" in sys.argv and b"FAILME" in d:\n    sys.stderr.write("bad lane\\n"); sys.exit(3)\nsys.exit(subprocess.run([sys.executable, "-I", %s] + sys.argv[1:], input=d).returncode)\n' "'$REAL_PLAIN'" > "$TMP/plane.py"
reset; printf 'a\thostb\tno\t-\t/x\tm\nb\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %1 > "$F/panes.a"; echo %2 > "$F/panes.b"
{ echo FAILME; box 50; } > "$F/cap.1"; box 50 > "$F/cap.2"
SRC_PLAIN="$TMP/plane.py" run
grep -qxF 'pane a@hostb: ctx 50% → /compact held (busy state unread: pane_plain.py --busy exit 3: bad lane)' <<< "$OUT" && [ "$(nlog)" = 1 ] && grep -qx 'b /compact' "$F/poke.log" && ok "a failing lane then an idle one: the first held, the second poked" || bad "two lanes: nlog $(nlog), $OUT"
# two OVERLAPPING passes, each reader failing with its own stderr, a barrier forcing the overlap (a barrier that
# times out writes bar-timeout.<k> and exits 9, a FAIL): each line carries its own sentinel only; no file left
for k in A B; do
  printf '#!/usr/bin/env python3\nimport os, sys, time\ndef wait(pre):\n    for _ in range(400):\n        if len([f for f in os.listdir("%s") if f.startswith(pre)]) >= 2: return\n        time.sleep(0.05)\n    open("%s/bar-timeout.%s", "w").close(); sys.exit(9)\nif "--busy" in sys.argv:\n    b = "%s/bar"; open(b + ".%s", "w").close(); wait("bar.")\n    sys.stderr.write("SENT-%s-%s-%s\\n"); sys.stderr.flush(); open(b + "w.%s", "w").close(); wait("barw.")\n    sys.exit(3)\nos.execv(sys.executable, [sys.executable, "-I", %s] + sys.argv[1:])\n' "$TMP" "$TMP" "$k" "$TMP" "$k" "$k" "$k" "$k" "$k" "'$REAL_PLAIN'" > "$TMP/pc$k.py"
done
reset; rm -f "$TMP"/bar.* "$TMP"/barw.* "$TMP"/bar-timeout.*; printf 'x\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %9 > "$F/panes.x"; box 50 > "$F/cap.9"
( SRC_PLAIN="$TMP/pcA.py" bash "$SC" > "$TMP/oA" 2>&1 ) & qa=$!
( SRC_PLAIN="$TMP/pcB.py" bash "$SC" > "$TMP/oB" 2>&1 ) & qb=$!
wait "$qa" "$qb"
ls "$TMP" | grep -q '^bar-timeout' && bad "a barrier timed out: the two reads did not overlap" || ok "both barriers met: the two reads overlapped"
grep -qF 'exit 3: SENT-A-A-A)' "$TMP/oA" && ! grep -q 'SENT-B' "$TMP/oA" && grep -qF 'exit 3: SENT-B-B-B)' "$TMP/oB" && ! grep -q 'SENT-A' "$TMP/oB" && ok "two overlapping passes: each line carries its own stderr only" || bad "overlap: A=$(cat "$TMP/oA") B=$(cat "$TMP/oB")"
ls "$TMP/st" | grep -q 'busy-err' && bad "a stderr file is left after the overlap: $(ls "$TMP/st")" || ok "no stderr file left after the overlap"
# TERM while the reader runs: bash dies at once and its EXIT trap removes the file
printf '#!/usr/bin/env python3\nimport os, sys, time\nif "--busy" in sys.argv:\n    open("%s/started", "w").close(); time.sleep(2); sys.exit(3)\nos.execv(sys.executable, [sys.executable, "-I", %s] + sys.argv[1:])\n' "$TMP" "'$REAL_PLAIN'" > "$TMP/pslow.py"
reset; rm -f "$TMP/started"; printf 'x\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %9 > "$F/panes.x"; box 50 > "$F/cap.9"
SRC_PLAIN="$TMP/pslow.py" bash "$SC" > "$TMP/oT" 2>&1 & sp=$!
for _ in $(seq 100); do [ -e "$TMP/started" ] && break; sleep 0.05; done
ls "$TMP/st" | grep -q 'busy-err' && ok "CONTROL: the stderr file exists while the reader runs" || bad "control: no stderr file while the reader runs: $(ls "$TMP/st")"
kill -TERM "$sp"; wait "$sp"; trc=$?
[ "$trc" = 143 ] && ok "TERM: the pass exits 143" || bad "TERM: exit $trc"
ls "$TMP/st" | grep -q 'busy-err' && bad "TERM left the stderr file: $(ls "$TMP/st")" || ok "TERM: the trap removed the stderr file"
# a file an ended (KILLed) pass left: the next pass removes it when older than 15 min, and keeps a fresh one
reset; printf 'x\thostb\tno\t-\t/x\tm\n' > "$F/registry"; echo %9 > "$F/panes.x"; box 50 > "$F/cap.9"
touch -d '20 minutes ago' "$TMP/st/busy-err.old111"; touch "$TMP/st/busy-err.new222"
OUT=$(bash "$SC" 2>&1)   # not run(): case 14 redefined it to clear the state dir first
[ ! -e "$TMP/st/busy-err.old111" ] && ok "a 20-min-old stderr file from an ended pass is removed" || bad "old stderr file kept"
[ -e "$TMP/st/busy-err.new222" ] && ok "control: a fresh one (another pass may hold it) is kept" || bad "fresh stderr file removed"
echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
