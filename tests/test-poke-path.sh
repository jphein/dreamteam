#!/usr/bin/env bash
# dreamteam tests — poke.sh as THE ONE TYPING PATH (issue 339): the pause between the text and Enter, Enter as
# its own tmux command, the polled read-back, the box read before typing, and a lane on another host.
# Hermetic: a stub tmux that MODELS the measured behaviour of Claude Code's input box, a stub `sleep` that is the
# clock (it logs the seconds asked for and returns at once), a stub ssh that hands ONE joined string to a POSIX
# shell, never assumed to be bash (as ssh does to the far login shell), a stub raven that prints a presence table, a stub pane-peek.
#   the model: text typed and Enter in ONE tmux command is a paste, Enter a newline: the text stays typed.
#   Enter submits only when the entry before it in the log is a pause of at least `need` seconds (default 2).
#   After a submit the box still SHOWS the text for `late` more captures (measured: a long line is still there 3 s
#   after Enter and gone about 4 s later), then it is empty.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
POKE="$ROOT/scripts/poke.sh"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-poke-path.XXXXXX")" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
S="$TMP/state"; mkdir -p "$TMP/bin" "$S"; export PPT_STATE="$S"

cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/bash
echo "SLEEP $1" >> "$PPT_STATE/keys.log"
EOF
cat > "$TMP/bin/tmux" <<'EOF'
#!/bin/bash
S="$PPT_STATE"; echo "TMUX${PPT_VIA:+ via $PPT_VIA}: $*" >> "$S/calls.log"
trap 'exit 0' EXIT
sub=""; t=""; lit=""; haslit=0; enter=0; cu=0; whole=0
while [ $# -gt 0 ]; do
  case "$1" in
    send-keys|capture-pane|list-panes) [ -n "$sub" ] || sub="$1" ;;
    -t) t="$2"; shift ;;
    -l) shift; [ "$1" = -- ] && shift || echo "NODASHDASH" >> "$S/keys.log"; lit="$1"; haslit=1 ;;   # the text follows "-l --"
    Enter) enter=1 ;;
    -s) [ "$sub" = list-panes ] && whole=1 ;;
    C-u) cu=1 ;;
  esac
  shift
done
last() { tail -n 1 "$S/keys.log" 2>/dev/null; }
case "$sub" in
  list-panes)                                    # the far host's sessions and THIS host's are two tables
    f=panes; [ -n "${PPT_VIA:-}" ] || f=panes.local
    cat "$S/$f" 2>/dev/null; [ "$whole" = 1 ] && cat "$S/$f.otherwindows" 2>/dev/null ;;   # without -s: the current window only
  send-keys)
    if [ "$(cat "$S/hasbox" 2>/dev/null)" = no ]; then                  # keys sent at a screen with no box: logged, and lost
      [ "$haslit" = 1 ] && echo "LIT $t" >> "$S/keys.log"; [ "$enter" = 1 ] && echo "ENTER $t" >> "$S/keys.log"; [ "$cu" = 1 ] && echo "CU $t" >> "$S/keys.log"
      exit 0
    fi
    f=$(cat "$S/failkey" 2>/dev/null)                                   # tmux itself failing on one kind of key
    if { [ "$f" = lit ] && [ "$haslit" = 1 ]; } || { [ "$f" = enter ] && [ "$enter" = 1 ]; }; then trap - EXIT; exit 1; fi
    if [ "$cu" = 1 ]; then echo "CU $t" >> "$S/keys.log"; : > "$S/box"; fi
    if [ "$haslit" = 1 ] && [ "$enter" = 1 ]; then                      # one burst: a paste, Enter is a newline
      echo "BURST $t" >> "$S/keys.log"; printf '%s' "$lit" >> "$S/box"
    elif [ "$haslit" = 1 ]; then
      echo "LIT $t" >> "$S/keys.log"; printf '%s' "$lit" >> "$S/box"; printf '%s' "$lit" > "$S/lit.bytes"
    elif [ "$enter" = 1 ]; then
      need=$(cat "$S/need" 2>/dev/null || echo 2); prev=$(last); echo "ENTER $t" >> "$S/keys.log"
      if [ "$(cat "$S/submitted" 2>/dev/null)" = yes ]; then :            # already taken: one more Enter changes nothing
      elif [ "$(cat "$S/never" 2>/dev/null)" != yes ] && [[ "$prev" == SLEEP\ * ]] && awk -v a="${prev#SLEEP }" -v n="$need" 'BEGIN { exit !(a + 0 >= n + 0) }'; then
        cat "$S/late" 2>/dev/null > "$S/left" || echo 0 > "$S/left"; [ -s "$S/left" ] || echo 0 > "$S/left"
        [ "$(cat "$S/submitted" 2>/dev/null)" = yes ] || wc -l < "$S/keys.log" > "$S/subline"
        echo yes > "$S/submitted"
        [ "$(cat "$S/vanish" 2>/dev/null)" = yes ] && echo no > "$S/hasbox"
      fi
    fi ;;
  capture-pane)
    echo "CAPTURE $t" >> "$S/keys.log"
    [ "$(cat "$S/hasbox" 2>/dev/null)" = no ] && { printf '  Do you trust the files in this folder?\n  1. Yes\n'; exit 0; }
    if [ "$(cat "$S/submitted" 2>/dev/null)" = yes ]; then
      # time is the stub sleep's log: the text is still shown for `late` waits after the Enter that submitted it
      waited=$(awk -v from="$(cat "$S/subline")" 'NR > from && /^SLEEP/ { n++ } END { print n + 0 }' "$S/keys.log")
      if [ "$waited" -gt "$(cat "$S/left")" ]; then : > "$S/box"; echo no > "$S/submitted"; fi
    fi
    box=$(cat "$S/box" 2>/dev/null)
    if [ "$(cat "$S/queued" 2>/dev/null)" = yes ] && grep -q '^ENTER' "$S/keys.log" 2>/dev/null; then
      printf '  ...transcript...\n──── @x ──\n❯ \n────\n  Press up to edit queued messages\n  Opus 4.8 · max\n'
    else
      printf '  ...transcript...\n──── @x ──\n❯ %s\n────\n  Opus 4.8 · max\n' "$box"
    fi ;;
esac
EOF
cat > "$TMP/bin/ssh-stub" <<'EOF'
#!/bin/bash
host="$1"; shift
echo "SSH $host" >> "$PPT_STATE/ssh.log"
PPT_VIA="$host" sh -c "$*"          # a POSIX shell on the far side (sh), never assumed to be bash
EOF
cat > "$TMP/bin/raven-stub" <<'EOF'
#!/bin/bash
[ "$1" = presence ] || exit 2
cat "$PPT_STATE/presence" 2>/dev/null
EOF
cat > "$TMP/bin/peek-stub.sh" <<EOF
#!/bin/bash
case "\$(cat "$S/peekmode" 2>/dev/null || echo found)" in
  found)    printf '{"found":true,"socket":null,"pane":"sess:9.9","resolved_via":"pid"}\n';;
  notfound) printf '{"found":false,"socket":null,"pane":null,"reason":"no such agent"}\n';;
esac
EOF
chmod +x "$TMP/bin"/*

reset() { rm -f "$S"/*; echo found > "$S/peekmode"; : > "$S/box"; : > "$S/keys.log"; : > "$S/calls.log"; : > "$S/ssh.log"; }
run() { DREAMTEAM_PANE_PEEK="$TMP/bin/peek-stub.sh" CLAUDE_PLUGIN_ROOT="$ROOT" POKE_RAVEN="$TMP/bin/raven-stub" POKE_SSH="$TMP/bin/ssh-stub" \
        POKE_HOST=hosta PATH="$TMP/bin:$PATH" bash "$POKE" "$@"; }
keys() { grep -vE '^CAPTURE' "$S/keys.log" | tr '\n' ' '; }           # what was typed and waited, in order
n() { grep -c "^$1" "$S/keys.log" 2>/dev/null || true; }
MSG="Sen 13:05: read your inbox, line 12"

# ── 1. the protocol, in order: the text alone, the pause, Enter as its own command, then the read-back ─────────
reset
out=$(run lane-x "$MSG" 2>"$S/err"); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-x -> sess:9.9: $MSG" ]] && ok "an idle box: taken, exit 0, the success line names the pane" || bad "idle: rc=$rc out=$out err=$(cat "$S/err")"
[[ "$(keys)" == "LIT sess:9.9 SLEEP 2 ENTER sess:9.9 SLEEP 0.5 " ]] && ok "the keys in order: the text, a 2 s pause, Enter, and a look after 0.5 s (nothing else)" || bad "order: $(keys)"
[ "$(n BURST)" = 0 ] && ok "the text and Enter never go in one tmux command" || bad "a burst was sent"
[ "$(cat "$S/lit.bytes")" = "$MSG" ] && ok "the text typed is the message, byte for byte" || bad "typed: $(cat "$S/lit.bytes")"
grep -m1 -n . "$S/keys.log" | grep -q '^1:CAPTURE' && ok "the box is read BEFORE anything is typed" || bad "first entry: $(head -1 "$S/keys.log")"
[ ! -s "$S/err" ] && ok "a taken line says nothing on stderr" || bad "stderr: $(cat "$S/err")"

# ── 2. the pause is what submits: with no pause the model keeps the line, and poke says so ──────────────────
reset
out=$(POKE_PAUSE=0 run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 4 ] && grep -q 'typed, NOT submitted' <<<"$out" && ! grep -q '^poked ' <<<"$out" && ok "control of the model: Enter right after the text does not submit: exit 4, 'typed, NOT submitted', no success line" || bad "no pause: rc=$rc $out"

# ── 3. the box still shows the line for a while after Enter: ONE Enter, and it is taken ──────────────────────
reset; echo 11 > "$S/late"                      # still shown for 11 looks = 5.5 s; the poll is 16 x 0.5 s
out=$(run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(n ENTER)" = 1 ] && ok "a line still shown 5.5 s after Enter and then gone: taken, with ONE Enter" || bad "late box: rc=$rc enters=$(n ENTER) $out"
[ "$(grep -c '^SLEEP 0.5' "$S/keys.log")" = 12 ] && ok "the read-back is a poll: it stopped at the first look that showed the box empty (12 looks)" || bad "polls: $(grep -c '^SLEEP 0.5' "$S/keys.log")"
reset; echo 15 > "$S/late"
run lane-x "$MSG" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(n ENTER)" = 1 ] && ok "gone at the 16th look (8 s): still one Enter, taken" || bad "16th look: rc=$rc enters=$(n ENTER)"
reset; echo 16 > "$S/late"
run lane-x "$MSG" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(n ENTER)" = 2 ] && ok "still shown after the whole 8 s: Enter once more, then taken" || bad "past the poll: rc=$rc enters=$(n ENTER)"

# ── 4. never taken: every retry used, then exit 4 ──────────────────────────────────────────────────────────
reset; echo yes > "$S/never"
out=$(POKE_SUBMIT_RETRIES=3 run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 4 ] && [ "$(n ENTER)" = 3 ] && [ "$(grep -c '^SLEEP 0.5' "$S/keys.log")" = 48 ] && grep -q 'typed, NOT submitted' <<<"$out" && ok "never taken: 3 Enters, a whole poll after each (48 looks), exit 4, said" || bad "never: rc=$rc enters=$(n ENTER) looks=$(grep -c '^SLEEP 0.5' "$S/keys.log") $out"

# ── 5. no input box on screen: nothing is typed, exit 5 ────────────────────────────────────────────────────
reset; echo no > "$S/hasbox"
out=$(run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 5 ] && [ "$(n LIT)" = 0 ] && [ "$(n ENTER)" = 0 ] && grep -q 'NO INPUT BOX' <<<"$out" && grep -q 'nothing typed' <<<"$out" && ok "no input box (a dialog on screen): exit 5, not one key sent" || bad "no box: rc=$rc keys=$(keys) $out"

# ── 6. the box goes away after Enter: unknown is never 'taken' ─────────────────────────────────────────────
reset; echo yes > "$S/vanish"
out=$(run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 5 ] && [ "$(n ENTER)" = 1 ] && grep -q 'submission UNKNOWN' <<<"$out" && ! grep -q '^poked ' <<<"$out" && ok "no box to read after Enter: exit 5 'submission UNKNOWN', one Enter (no blind second one), no success line" || bad "vanish: rc=$rc enters=$(n ENTER) $out"

# ── 7. the queued hint is 'taken' ──────────────────────────────────────────────────────────────────────────
reset; echo yes > "$S/queued"; echo yes > "$S/never"
out=$(run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(n ENTER)" = 1 ] && ok "the queued hint after Enter: taken, one Enter" || bad "queued: rc=$rc enters=$(n ENTER) $out"

# ── 8. text already typed in the box: cleared first, and printed ───────────────────────────────────────────
reset; printf 'an older line that never went' > "$S/box"
out=$(run lane-x "$MSG" 2>"$S/err"); rc=$?
[ "$rc" = 0 ] && [[ "$(keys)" == "CU sess:9.9 LIT sess:9.9 SLEEP 2 ENTER sess:9.9 SLEEP 0.5 " ]] && ok "a box that held text: C-u first, then the same protocol" || bad "held text: rc=$rc $(keys)"
grep -q 'cleared first: an older line that never went' "$S/err" && ok "the cleared text is printed, never lost silently" || bad "cleared text not printed: $(cat "$S/err")"
reset
run lane-x "$MSG" >/dev/null 2>&1; [ "$(n CU)" = 0 ] && ok "an empty box gets no C-u" || bad "C-u on an empty box"

# ── 8b. tmux itself fails: said, with its own exit, never a silent death ────────────────────────────────────
reset; echo lit > "$S/failkey"
out=$(run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'could not type' <<<"$out" && [ "$(n ENTER)" = 0 ] && ok "tmux cannot type the text: exit 3, said, no Enter" || bad "lit fails: rc=$rc $out"
reset; echo enter > "$S/failkey"
out=$(run lane-x "$MSG" 2>&1); rc=$?
[ "$rc" = 4 ] && grep -q 'typed, NOT submitted: tmux could not send Enter' <<<"$out" && [ "$(grep -c ' Enter$' "$S/calls.log")" = 1 ] && ok "tmux cannot send Enter: exit 4, 'typed, NOT submitted'" || bad "enter fails: rc=$rc $out"

# ── 9. a lane on ANOTHER host: the bridge's presence names the host, tmux runs there over ssh ──────────────
PRES='agent-hosta      hosta      present  beat 3s ago
lane-far         hostb      present  beat 4s ago     inbox 0 waiting, 0 unacked
lane-near        hosta      present  beat 4s ago
lane-odd         host;b     present  beat 4s ago'
far() { reset; echo notfound > "$S/peekmode"; printf '%s\n' "$PRES" > "$S/presence"; printf '%%7\n' > "$S/panes"; }
far
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-far -> hostb:%7: $MSG" ]] && ok "a lane on another host: taken, and the line names host and pane" || bad "remote: rc=$rc $out"
[[ "$(keys)" == "LIT %7 SLEEP 2 ENTER %7 SLEEP 0.5 " ]] && ok "the same protocol there: the text, 2 s, Enter, the read-back, all to the pane the host named" || bad "remote order: $(keys)"
[ "$(grep -vc '^TMUX via hostb: ' "$S/calls.log")" = 1 ] && [ "$(sed -n 1p "$S/calls.log")" = 'TMUX: list-panes -s -t =lane-far: -F #{pane_id}' ] && [ "$(grep -vc '^SSH hostb$' "$S/ssh.log")" = 0 ] && ok "this host's tmux is asked ONCE (is there a session of that name here? no), then every tmux call runs on that host through ssh" || bad "calls: $(cat "$S/calls.log")"
grep -q '^TMUX via hostb: list-panes -s -t =lane-far: ' "$S/calls.log" && ok "the pane is asked of the WHOLE tmux session (-s) of the lane's EXACT name (=name: with its colon)" || bad "list-panes: $(grep list-panes "$S/calls.log")"
far; EVIL='it'"'"'s "quoted"; touch '"$S"'/INJECTED $(touch '"$S"'/INJECTED2) `id` | & * ~ \ end'
out=$(run lane-far "$EVIL" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(cat "$S/lit.bytes")" = "$EVIL" ] && [ ! -e "$S/INJECTED" ] && [ ! -e "$S/INJECTED2" ] && ok "a message full of shell characters arrives over ssh byte for byte and runs nothing" || bad "quoting: rc=$rc typed=[$(cat "$S/lit.bytes" 2>/dev/null)] $(ls "$S" | tr '\n' ' ')"
# found live: a presence table that is still printing when the lane's row has been read (the real one has ~40 rows
# and a slow tail). The stub prints the lane FIRST and then 20000 more rows: the answer must not depend on that.
far; { printf 'lane-far  hostb  present\n'; for i in $(seq 1 20000); do printf 'filler-%d  hostz  present  beat 1s ago  inbox 0 waiting, 0 unacked\n' "$i"; done; printf 'lane-far  hostq  present\n'; } > "$S/presence"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-far -> hostb:%7: $MSG" ]] && ok "a long presence table with the lane in its FIRST row: found (the table is read to its end), and the first row for a name counts" || bad "long presence: rc=$rc $out"
far; UNI='naïve — ❯ café'
out=$(LC_ALL=C run lane-far "$UNI" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(cat "$S/lit.bytes")" = "$UNI" ] && ok "text that is not ASCII, from a C locale, through a remote sh: byte for byte (no \$'…' spelling reaches the far shell)" || bad "non-ASCII: rc=$rc typed=[$(cat "$S/lit.bytes" 2>/dev/null)]"
far; DASH='-t %99 not an option'
out=$(run lane-far "$DASH" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(cat "$S/lit.bytes")" = "$DASH" ] && ! grep -q NODASHDASH "$S/keys.log" && ok "a message that starts with a dash is text: the options end (--) before it" || bad "dash: rc=$rc typed=[$(cat "$S/lit.bytes" 2>/dev/null)] $(keys)"
for bad_ in $'two\nlines' $'a\ttab' $'an\033[2mescape' $'cr\rhere'; do
  far; out=$(run lane-far "$bad_" 2>&1); rc=$?; [ "$rc" = 22 ] && [ ! -s "$S/keys.log" ] && [ ! -s "$S/ssh.log" ] || { bad "control character accepted: rc=$rc $(printf '%q' "$bad_")"; continue; }
  reset; out=$(run lane-x "$bad_" 2>&1); rc=$?; [ "$rc" = 22 ] && [ ! -s "$S/keys.log" ] || { bad "control character accepted locally: rc=$rc"; continue; }
  ok "a message with a control character ($(printf '%q' "$bad_")) is refused before any call, here and for a remote lane: exit 22"
done
far; printf '%%7\n%%8\n' > "$S/panes"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ "$(n LIT)" = 0 ] && grep -q 'exactly one is needed' <<<"$out" && ok "two panes in the lane's session there: exit 3, nothing typed (a pane is never guessed)" || bad "two panes: rc=$rc $out"
far; printf '%%9\n' > "$S/panes.otherwindows"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ "$(n LIT)" = 0 ] && grep -q '2 panes in all its windows' <<<"$out" && ok "one pane in the current window and one in ANOTHER window of the lane's session: exit 3, nothing typed" || bad "second window: rc=$rc $(keys) $out"
far; : > "$S/panes"
run lane-far "$MSG" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && [ "$(n LIT)" = 0 ] && ok "no such session on that host: exit 3, nothing typed" || bad "no session: rc=$rc"
far; printf 'not-a-pane\n' > "$S/panes"
run lane-far "$MSG" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && [ "$(n LIT)" = 0 ] && ok "an answer that is not a pane id: exit 3, nothing typed" || bad "bad pane id: rc=$rc"
far
out=$(run lane-near "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ ! -s "$S/ssh.log" ] && ok "a lane the presence puts on THIS host and no local pane: exit 3, ssh never called" || bad "near: rc=$rc ssh=$(cat "$S/ssh.log")"
far
out=$(run lane-odd "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ ! -s "$S/ssh.log" ] && ok "a host name that is not plain: exit 3, ssh never called" || bad "odd host: rc=$rc ssh=$(cat "$S/ssh.log")"
far
out=$(run lane-unknown "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ ! -s "$S/ssh.log" ] && ok "a name the presence does not list: exit 3, ssh never called" || bad "unknown: rc=$rc"
far
out=$(run lane "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ ! -s "$S/ssh.log" ] && ok "a name that is only the START of a listed one (lane / lane-far) is not that lane" || bad "prefix: rc=$rc ssh=$(cat "$S/ssh.log")"
far; echo found > "$S/peekmode"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -s "$S/ssh.log" ] && ok "a pane found on THIS host wins: the presence is not asked, ssh never called" || bad "local first: rc=$rc ssh=$(cat "$S/ssh.log")"
far
out=$(run --dry-run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q 'hostb:%7' <<<"$out" && [ "$(n LIT)" = 0 ] && ok "--dry-run names the remote host and pane and types nothing" || bad "remote dry-run: rc=$rc $out"
far; echo no > "$S/hasbox"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 5 ] && [ "$(n LIT)" = 0 ] && ok "no input box on the remote pane: exit 5, nothing typed" || bad "remote no box: rc=$rc"

# ── 9b. a lane on THIS host that is no teammate: the tmux session of its exact name ────────────────────────
here() { reset; echo notfound > "$S/peekmode"; printf '%s\n' "$PRES" > "$S/presence"; printf '%%11\n' > "$S/panes.local"; }
here
out=$(run lane-here "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-here -> %11: $MSG" ]] && [[ "$(keys)" == "LIT %11 SLEEP 2 ENTER %11 SLEEP 0.5 " ]] && ok "a lane with no roster entry and no presence row, in a tmux session of its name on THIS host: found, the same protocol, to that pane" || bad "local session: rc=$rc $out $(keys)"
[ ! -s "$S/ssh.log" ] && ! grep -q ' via ' "$S/calls.log" && ok "nothing went over ssh for it" || bad "ssh used: $(cat "$S/ssh.log")"
grep -q '^TMUX: list-panes -s -t =lane-here: ' "$S/calls.log" && ok "the local session is asked whole (-s) and by its EXACT name (=name: with its colon)" || bad "local list-panes: $(grep list-panes "$S/calls.log")"
here; printf '%%12\n' > "$S/panes.local.otherwindows"
out=$(run lane-here "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ "$(n LIT)" = 0 ] && grep -q "2 panes in all its windows" <<<"$out" && [ ! -s "$S/ssh.log" ] && ok "two panes in that local session (one in another window): exit 3, nothing typed, no ssh" || bad "local two panes: rc=$rc $out"
here; printf 'not-a-pane\n' > "$S/panes.local"
out=$(run lane-here "$MSG" 2>&1); rc=$?
[ "$rc" = 3 ] && [ "$(n LIT)" = 0 ] && ok "an answer that is not a pane id is no session: exit 3, nothing typed" || bad "local bad id: rc=$rc $out"
here; printf '%%7\n' > "$S/panes"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-far -> %11: $MSG" ]] && [ ! -s "$S/ssh.log" ] && ok "a session of the lane's name on THIS host wins over a presence row that names another host (no ssh)" || bad "local over presence: rc=$rc $out ssh=$(cat "$S/ssh.log")"
here; : > "$S/panes.local"; printf '%%7\n' > "$S/panes"
out=$(run lane-far "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-far -> hostb:%7: $MSG" ]] && ok "no such session here: the presence answer is asked next, as before" || bad "fall through: rc=$rc $out"
here; echo found > "$S/peekmode"
out=$(run lane-here "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && [[ "$out" == "poked @lane-here -> sess:9.9: $MSG" ]] && ! grep -q 'list-panes' "$S/calls.log" && ok "a teammate's pane found by the roster wins: tmux is not asked for a session" || bad "roster first: rc=$rc $out"
here
out=$(run --dry-run lane-here "$MSG" 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q '%11' <<<"$out" && [ "$(n LIT)" = 0 ] && ok "--dry-run names the local session's pane and types nothing" || bad "local dry-run: rc=$rc $out"

# ── 10. the shipped numbers ────────────────────────────────────────────────────────────────────────────────
grep -q '^PAUSE="${POKE_PAUSE:-2}"' "$POKE" && grep -q '^STEP="${POKE_STEP:-0.5}"' "$POKE" && grep -q '^POLLS="${POKE_READBACK_POLLS:-16}"' "$POKE" \
  && ok "shipped: 2 s before Enter, a read-back of 16 x 0.5 s = 8 s (above the 5 s measured need)" || bad "the shipped numbers changed"

echo "───────────────────────────────"
echo "test-poke-path: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
