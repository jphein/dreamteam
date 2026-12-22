#!/usr/bin/env bash
# dreamteam tests — lane-survey.sh reads each pane's input box only through scripts/lib/pane_plain.py, on a capture
# taken WITH escape codes (capture-pane -p -e). A FAINT suggestion in the box is an EMPTY box, never typed text: a raw
# capture drops the faint attribute and the lead once submitted such a suggestion as "stuck typed text" (friction row
# 2026-12-22 13:19, lead sweep pane peek). Hermetic: a tmux stub serves fixtures by session name; an ssh stub runs
# the remote command locally against the same stub.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SURVEY="$ROOT/scripts/lane-survey.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

bash -n "$SURVEY" && ok "bash -n lane-survey.sh" || bad "bash -n"

mkdir -p "$TMP/bin" "$TMP/fx"
F="$TMP/fx"
# Fixtures, one file per session. The frame is two rules around the prompt line, as Claude Code draws its input box.
printf '  ● done the thing\n✻ Worked for 2m 3s\n──── @a ──\n❯ \033[2mgate #123 yourself if morpheus stays idle\033[0m\n────\n  ctx 41%%\n' > "$F/ghost"
printf '  ● done the thing\n✻ Worked for 2m 3s\n──── @a ──\n❯ run the suite again\n────\n  ctx 12%%\n' > "$F/typed"
printf '  ● done the thing\n✻ Worked for 2m 3s\n──── @a ──\n❯ run the\033[2m suite again please\033[0m\n────\n' > "$F/typedghost"
printf '  ● reading files\n✻ Thinking… (12s · ↓ 1.2k tokens)\n──── @a ──\n❯ \n────\n  esc to interrupt\n' > "$F/busy"
printf '  ● done\n✻ Worked for 9s\n──── @a ──\n❯ \n────\n' > "$F/empty"
printf '  ● done\n✻ Worked for 9s\n  You have hit your usage limit · Continuing automatically\n' > "$F/walled"
printf 'typed\n' > "$F/stateword"   # a pane whose whole text is a state word: no reader must not turn it into a claim

cat > "$TMP/bin/tmux" <<EOF
#!/usr/bin/env bash
# stub: capture-pane [-p] [-e] [-S n] -t SESSION; logs the flags it got, serves the fixture
[ "\$1" = capture-pane ] || exit 1
shift; e=0; t=""
while [ \$# -gt 0 ]; do case "\$1" in -e) e=1;; -t) t="\$2"; shift;; -S) shift;; esac; shift; done
echo "\$t e=\$e" >> "$TMP/capture.log"
[ -f "$F/\$t" ] || exit 1
if [ "\$e" = 1 ]; then cat "$F/\$t"; else sed 's/\x1b\[[0-9;]*m//g' "$F/\$t"; fi
EOF
cat > "$TMP/bin/ssh" <<EOF
#!/usr/bin/env bash
# stub: ssh HOST CMD -> run CMD here (the tmux stub answers); log the host
echo "ssh \$1" >> "$TMP/capture.log"; shift; bash -c "\$*"
EOF
chmod +x "$TMP/bin/tmux" "$TMP/bin/ssh"

run() { PATH="$TMP/bin:$PATH" bash "$SURVEY" "$@" 2>&1; }
line() { printf '%s\n' "$OUT" | grep -E "^$1 " | head -1; }

OUT=$(run ghost typed typedghost busy empty walled nopane)

# ── the faint suggestion: an EMPTY box, no typed text ──────────────────────────
l=$(line ghost)
case "$l" in *'box=ghost'*) ok "ghost: a faint suggestion reads box=ghost";; *) bad "ghost: box not ghost: $l";; esac
case "$l" in *'typed=""'*) ok "ghost: typed is empty";; *) bad "ghost: suggestion read as typed text: $l";; esac
case "$l" in *'gate #123'*) bad "ghost: the suggestion's words appear in the line: $l";; *) ok "ghost: the suggestion's words are not reported";; esac

# ── really typed text: reported, and only the typed part when a faint completion follows ───────────
l=$(line typed)
case "$l" in *'box=typed'*'typed="run the suite again"'*) ok "typed: box=typed with its text";; *) bad "typed: $l";; esac
l=$(line typedghost)
case "$l" in *'box=typed'*'typed="run the"'*) ok "typed+ghost: only the typed part";; *) bad "typed+ghost: $l";; esac

# ── busy / idle from the reader, not from a word count ─────────────────────────
l=$(line busy)
case "$l" in *'busy=busy'*'idle=0'*) ok "busy: a running turn reads busy";; *) bad "busy: $l";; esac
l=$(line empty)
case "$l" in *'busy=idle'*'idle=1'*'box=empty'*) ok "empty: idle at an empty box";; *) bad "empty: $l";; esac

# ── the other columns keep working ────────────────────────────────────────────
case "$(line ghost)" in *'ctx 41%'*) ok "ctx read from the pane";; *) bad "ctx: $(line ghost)";; esac
case "$(line walled)" in *'walled=1'*'box=none'*) ok "walled: a wall line, no input box";; *) bad "walled: $(line walled)";; esac
case "$(line nopane)" in *'no-pane'*) ok "a session with no pane says no-pane";; *) bad "nopane: $(line nopane)";; esac

# ── every capture is taken WITH escape codes, locally and over ssh ────────────
rm -f "$TMP/capture.log"
OUT=$(run ghost --host far typed)
grep -q '^ghost e=1$' "$TMP/capture.log" && ok "local capture uses -e" || bad "local capture without -e: $(cat "$TMP/capture.log")"
grep -q '^ssh far$' "$TMP/capture.log" && grep -q '^typed e=1$' "$TMP/capture.log" && ok "remote capture over ssh uses -e" \
  || bad "remote capture: $(cat "$TMP/capture.log")"
case "$(line typed)" in *'box=typed'*'typed="run the suite again"'*) ok "remote typed read";; *) bad "remote typed: $(line typed)";; esac

# ── the reader is the only judge: no reader, no claim ─────────────────────────
OUT=$(LANE_SURVEY_PANE_PLAIN="$TMP/missing.py" run ghost typed)
case "$(line ghost)" in *'box=UNREAD'*'typed=""'*) ok "no reader: ghost is UNREAD, never typed";; *) bad "no reader ghost: $(line ghost)";; esac
case "$(line typed)" in *'box=UNREAD'*) ok "no reader: typed is UNREAD too (no fallback reader)";; *) bad "no reader typed: $(line typed)";; esac
OUT=$(LANE_SURVEY_PANE_PLAIN="$TMP/missing.py" run stateword)
case "$(line stateword)" in *'box=UNREAD'*'typed=""'*) ok "no reader: a pane reading 'typed' is still UNREAD";; *) bad "no reader stateword: $(line stateword)";; esac

# ── typed text is asked for only when the reader says the box is typed ───────
# A stub reader that calls the box ghost but would hand back words from --typed: the survey must never ask it.
cat > "$TMP/stub-reader.py" <<'PY'
import sys
a = sys.argv[1:]
if a == ['--state']: print('ghost')
elif a == ['--busy']: print('idle')
elif a == ['--typed']: print('words the reader should never be asked for')
else: sys.stdout.write(sys.stdin.read())
PY
OUT=$(LANE_SURVEY_PANE_PLAIN="$TMP/stub-reader.py" run ghost)
case "$(line ghost)" in *'box=ghost'*'typed=""'*) ok "ghost box: typed text is never asked for";; *) bad "ghost box asked for typed text: $(line ghost)";; esac

echo "lane-survey: $PASS ok, $FAIL FAIL"
[ "$FAIL" = 0 ]
