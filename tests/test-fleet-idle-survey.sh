#!/usr/bin/env bash
# scripts/fleet-idle-survey.sh (Flow a842ef11, friction ed3aff4, Sen 2026-12-27 10:2x): the lead's survey of every Claude
# lane pane, BUSY or IDLE, now with DEAF: a pane whose input box holds the SAME typed text with no turn running for
# FLEET_SURVEY_DEAF_S (default 600 s) or longer. Deaf panes (Claude Code's diff side panel open, every key read and
# dropped) sat 1-5 h with an order at the prompt on 12-27. On captured pane text (tests/fixtures/idle-after-turn-pane.txt
# and variants of it), a private state dir and a fixed clock:
#   --pane: IDLE with an empty box; IDLE with typed text (a 12-hex hash, never the text); a FAINT suggestion is not typed;
#   text in the box with the queued hint under it on an idle lane is held text too (pane_plain says queued, not typed);
#   BUSY when the footer says esc to interrupt; NOCLAUDE for a plain shell; the context percent is kept.
#   --mark: the same typed text at 599 s is IDLE, at 600 s DEAF (held 10m); new text starts the clock again; a BUSY pane
#   clears it; an empty box is never DEAF; the threshold is a setting; the typed text never reaches the output.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SV="$HERE/scripts/fleet-idle-survey.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-fis.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }
[ -f "$SV" ] || { bad "scripts/fleet-idle-survey.sh exists"; echo "passed $pass, failed $fail"; exit 1; }

IDLE="$HERE/tests/fixtures/idle-after-turn-pane.txt"
# variant <out> <old> <new>: the fixture with one exact string replaced once (a literal replace: the box line holds an
# escape sequence whose "[" a sed pattern would read as a bracket expression)
variant() { python3 -I -c 'import sys
s = open(sys.argv[1], encoding="utf-8").read()
old, new = sys.argv[3], sys.argv[4]
if s.count(old) != 1: sys.exit("fixture: %d matches for %r" % (s.count(old), old))
open(sys.argv[2], "w", encoding="utf-8").write(s.replace(old, new))' "$IDLE" "$@" || bad "fixture variant $1"; }
BOX=$'\e[39m\xe2\x9d\xaf\xc2\xa0\n'
variant "$T/typed.txt"  "$BOX" "${BOX%$'\n'}carry on with item 1, send the gate line when green"$'\n'
variant "$T/typed2.txt" "$BOX" "${BOX%$'\n'}carry on with item 2"$'\n'
variant "$T/ghost.txt"  "$BOX" "${BOX%$'\n'}"$'\e[2m'"try the next suggestion"$'\e[22m\n'
variant "$T/queued.txt" "$BOX" "${BOX%$'\n'}carry on with item 3"$'\n'"  Press up to edit queued messages"$'\n'
IDLE="$T/typed.txt" variant "$T/busy.txt" "bypass permissions on" "bypass permissions on · esc to interrupt"
IDLE="$HERE/tests/fixtures/idle-after-turn-pane.txt"
printf 'jp@gpu0:~$ ls\nREADME.md\njp@gpu0:~$ \n' > "$T/shell.txt"
pane() { bash "$SV" --pane gpu0 "$1" < "$2"; }

# --pane
chk "pane: the fixture really is a typed variant" "$(python3 -I "$HERE/scripts/lib/pane_plain.py" --state < "$T/typed.txt")" typed
read -r h s st ctx hash < <(pane lane-a "$IDLE")
chk "pane idle: host, session, state" "$h $s $st" "gpu0 lane-a IDLE"
chk "pane idle: context kept" "$ctx" "55%"
chk "pane idle: empty box has no hash" "$hash" "-"
read -r h s st ctx hash < <(pane lane-a "$T/typed.txt")
chk "pane typed: IDLE" "$st" IDLE
[[ "$hash" =~ ^[0-9a-f]{12}$ ]] && ok "pane typed: a 12-hex hash" || bad "pane typed: a 12-hex hash (got '$hash')"
hasnt "pane typed: the text is not printed" "$(pane lane-a "$T/typed.txt")" "carry on"
HT=$hash
read -r h s st ctx hash < <(pane lane-a "$T/typed2.txt")
[ "$hash" != "$HT" ] && ok "pane typed: other text, other hash" || bad "pane typed: other text, other hash"
read -r h s st ctx hash < <(pane lane-a "$T/ghost.txt")
chk "pane ghost: a faint suggestion is not typed" "$st $hash" "IDLE -"
chk "pane: the queued fixture really reads queued" "$(python3 -I "$HERE/scripts/lib/pane_plain.py" --state < "$T/queued.txt")" queued
read -r h s st ctx hash < <(pane lane-a "$T/queued.txt")
chk "pane queued: IDLE" "$st" IDLE
[[ "$hash" =~ ^[0-9a-f]{12}$ ]] && ok "pane queued: box text held on an idle lane is hashed" || bad "pane queued: box text held on an idle lane is hashed (got '$hash')"
hasnt "pane queued: the text is not printed" "$(pane lane-a "$T/queued.txt")" "carry on"
read -r h s st ctx hash < <(pane lane-a "$T/busy.txt")
chk "pane busy: BUSY" "$st" BUSY
read -r h s st ctx hash < <(pane shell-1 "$T/shell.txt")
chk "pane shell: NOCLAUDE" "$st" NOCLAUDE

# --mark
NOW=1798400000
mark() {   # mark <seconds after NOW> <pane file> [extra env]: prints the marked line
  local at=$1 f=$2; shift 2
  pane lane-a "$f" | env FLEET_SURVEY_STATE="$T/state" FLEET_SURVEY_NOW=$((NOW + at)) "$@" bash "$SV" --mark
}
out=$(mark 0 "$T/typed.txt");   has "mark: first seen is IDLE" "$out" " IDLE "
out=$(mark 599 "$T/typed.txt"); has "mark: 599 s is IDLE" "$out" " IDLE "
out=$(mark 600 "$T/typed.txt"); has "mark: 600 s is DEAF" "$out" " DEAF "
has "mark: DEAF says how long" "$out" "typed text held 10m"
hasnt "mark: the text never reaches the output" "$out" "carry on"
out=$(mark 700 "$T/typed2.txt");  has "mark: new text starts the clock again" "$out" " IDLE "
out=$(mark 1299 "$T/typed2.txt"); has "mark: new text, 599 s on, IDLE" "$out" " IDLE "
out=$(mark 1300 "$T/typed2.txt"); has "mark: new text, 600 s on, DEAF" "$out" " DEAF "
out=$(mark 1400 "$T/busy.txt");   has "mark: a BUSY pane" "$out" " BUSY "
out=$(mark 1500 "$T/typed2.txt"); has "mark: BUSY cleared the clock" "$out" " IDLE "
rm -rf "$T/state"
out=$(mark 0 "$IDLE"); out=$(mark 5000 "$IDLE"); has "mark: an empty box is never DEAF" "$out" " IDLE "
rm -rf "$T/state"
out=$(mark 0 "$T/typed.txt" FLEET_SURVEY_DEAF_S=60); out=$(mark 60 "$T/typed.txt" FLEET_SURVEY_DEAF_S=60)
has "mark: the threshold is a setting" "$out" " DEAF "
out=$(printf 'gpu0 shell-1 NOCLAUDE - -\n' | FLEET_SURVEY_STATE="$T/state" FLEET_SURVEY_NOW=$NOW bash "$SV" --mark)
chk "mark: NOCLAUDE is dropped" "$out" ""

# the whole survey on this host only: each session is read by its EXACT name (=NAME:), so a numeric session name never
# resolves to a window of the current session (Oracle L3 on dreamteam 801)
mkdir -p "$T/bin"
cat > "$T/bin/tmux" <<EOF
#!/bin/bash
case "\$1" in
  list-sessions) printf '2\nlane-a\n' ;;
  capture-pane) printf '%s\n' "\$*" >> "$T/tmux-args"; cat "$IDLE" ;;
esac
EOF
chmod +x "$T/bin/tmux"
out=$(PATH="$T/bin:$PATH" FLEET_SURVEY_HOSTS="" FLEET_SURVEY_STATE="$T/state3" bash "$SV")
has "survey: lane-a listed" "$out" "lane-a"
chk "survey: capture targets are exact sessions" "$(grep -o -- '-t [^ ]*' "$T/tmux-args" | tr '\n' ' ')" "-t =2: -t =lane-a: "

# bad arguments
bash "$SV" --pane > /dev/null 2>&1; chk "usage: --pane without host and session is 22" "$?" 22
bash "$SV" --nope > /dev/null 2>&1; chk "usage: an unknown option is 22" "$?" 22

echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
