#!/usr/bin/env bash
# scripts/lib/pane_plain.py: a FAINT line in the input box is Claude Code's suggestion, not typed text.
# Fixtures are `tmux capture-pane -p -e` shaped text (escape codes kept). 2026-11-21: four "lines signed by the
# lead, typed but never sent" were such placeholders; a capture without -e cannot tell them from typed text.
# The input box is the last ❯ line inside the last FRAME (two rules enclosing a prompt); with no frame there is no
# box (xreview #340 round 1), so a one-line fixture is framed with `boxed`.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PP="${PANE_PLAIN:-$ROOT/scripts/lib/pane_plain.py}"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
E=$'\033'
typed() { printf '%s' "$1" | python3 -I "$PP" --typed; }
ghost() { printf '%s' "$1" | python3 -I "$PP" --ghost; }
plain() { printf '%s' "$1" | python3 -I "$PP"; }
state() { printf '%s' "$1" | python3 -I "$PP" --state; }
boxed() { printf '%s\n%s\n%s' "──── @lane ──" "$1" "────"; }
is() { [ "$2" = "$3" ] && ok || bad "$1: got '$2', want '$3'"; }

FAINT="  ...transcript...
──── @lane ──
❯ ${E}[2mSen 17:00: go on round 6 when the mutants are in${E}[0m
────
  Fable 5.2 · max"
is "a faint prompt line holds no typed text" "$(typed "$FAINT")" ""
is "the faint text is reported as the suggestion" "$(ghost "$FAINT")" "Sen 17:00: go on round 6 when the mutants are in"
is "the plain view shows an empty input box" "$(plain "$FAINT" | sed -n 3p)" "❯"
plain "$FAINT" | grep -q "go on round 6" && bad "the suggestion is still in the plain view" || ok
plain "$FAINT" | grep -q "@lane" && plain "$FAINT" | grep -q "Fable 5.2" && ok || bad "other lines were lost"
plain "$FAINT" | grep -q "$E" && bad "escape codes left in the plain view" || ok

TYPED="──── @lane ──
❯ ${E}[39mrun the tests now${E}[0m
────"
is "typed text is typed text" "$(typed "$TYPED")" "run the tests now"
is "typed text has no suggestion" "$(ghost "$TYPED")" ""
is "the plain view keeps typed text" "$(plain "$TYPED" | sed -n 2p)" "❯ run the tests now"

# typed text followed by a faint completion: the typed part stays, the completion goes
MIXED="$(boxed "❯ run the${E}[2m tests now and report${E}[22m")"
is "typed + faint completion: only the typed part" "$(typed "$MIXED")" "run the"
is "typed + faint completion: the completion is the suggestion" "$(ghost "$MIXED")" "tests now and report"

# the ways faint is switched on and off
is "SGR 2 with other parameters (2;37)" "$(typed "$(boxed "❯ ${E}[2;37mghost${E}[0m")")" ""
is "SGR with colons (38:5:8 then 2)" "$(typed "$(boxed "❯ ${E}[38:5:8m${E}[2mghost${E}[m")")" ""
is "an empty SGR resets faint" "$(typed "$(boxed "❯ ${E}[2mghost${E}[mreal")")" "real"
is "SGR 22 resets faint" "$(typed "$(boxed "❯ ${E}[2mghost${E}[22mreal")")" "real"
is "SGR 0 resets faint" "$(typed "$(boxed "❯ ${E}[2mghost${E}[0mreal")")" "real"
is "bold (1) is not faint" "$(typed "$(boxed "❯ ${E}[1mloud${E}[0m")")" "loud"
is "faint does not leak into the next line" "$(typed "${E}[2mdim footer
$(boxed "❯ real")")" "real"
# a bordered input box, as Claude Code draws it
is "a box border before the prompt" "$(typed "$(boxed "│ ❯ ${E}[2mghost${E}[0m                │")")" ""
is "a box border, typed" "$(typed "$(boxed "│ ❯ real text   │")")" "real text"
# the LAST prompt line inside the frame is the live one
is "the last prompt line in the frame wins" "$(typed "──── @lane ──
❯ old typed line
❯ ${E}[2mghost${E}[0m
────")" ""
# faint text on a line that is NOT the input box is real output and stays
is "faint text elsewhere is kept" "$(plain "${E}[2m  ? for shortcuts${E}[0m")" "  ? for shortcuts"
# no escape codes at all (a capture taken without -e): nothing can be told apart, nothing is hidden
is "without escape codes the text passes through" "$(typed "$(boxed "❯ Sen 17:00: looks typed")")" "Sen 17:00: looks typed"
# other control sequences are stripped, not shown
is "cursor and OSC sequences are dropped" "$(plain "${E}[?25l${E}]0;title${E}\\hello${E}[K")" "hello"
# bytes that are not UTF-8 survive
printf '\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\n\xe2\x9d\xaf real \xff\xfe\n\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80\xe2\x94\x80' | python3 -I "$PP" --typed | od -An -c | grep -q '377 376' && ok || bad "non-UTF-8 bytes were lost"
# no prompt line at all
is "no input box: nothing typed" "$(typed "just output")" ""
is "no input box: no suggestion" "$(ghost "just output")" ""
python3 -I "$PP" --nope </dev/null >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "an unknown option is not 22"
# the helper never hides text when it fails inside: the input comes back with codes stripped
out=$(printf '❯ \033[2mghost\033[0m' | python3 -I -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("pp",sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
def boom(t): raise RuntimeError("x")
m.process=boom; sys.argv=["pane_plain.py"]; sys.exit(m.main(sys.argv))' "$PP"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "❯ ghost" ] && ok || bad "on an internal error the text was not passed through whole: rc=$rc out='$out'"

# --- J13 row 10 (2026-12-02): the box is the last ❯ INSIDE the frame (dreamteam ledger L315, L318) ---
ECHO="❯ ${E}[38;5;246mSen 23:16: poke: re-run the gate${E}[39m
● Done.
──── @lane ──
❯
────
  Fable 5.2 · max"
is "L315: the echo of a sent prompt above the frame is not the box" "$(typed "$ECHO")" ""
is "L315: an empty framed box is state empty" "$(state "$ECHO")" "empty"
is "L315: the plain view still shows the echo" "$(plain "$ECHO" | sed -n 1p)" "❯ Sen 23:16: poke: re-run the gate"
BOXED="❯ sent earlier
──── @lane ──
❯ run the tests now
────"
is "typed text in the frame, an echo above it" "$(typed "$BOXED")" "run the tests now"
is "state typed" "$(state "$BOXED")" "typed"
is "a faint suggestion in the frame is state ghost" "$(state "$FAINT")" "ghost"
QUEUEDP="──── @lane ──
❯ ${E}[2m/xreview 93${E}[0m
────
  ❯ Press up to edit queued messages"
is "L318: a dim command with the queued hint under the box is state queued" "$(state "$QUEUEDP")" "queued"
is "L318: the hint line under the frame is not typed text" "$(typed "$QUEUEDP")" ""
is "L318: the dim command is the box's faint text" "$(ghost "$QUEUEDP")" "/xreview 93"
HINTBOX="──── @lane ──
❯ Press up to edit queued messages
────
❯ example in output"
is "r2 #2: a rule pair around only the queued hint is no frame: nothing typed" "$(typed "$HINTBOX")" ""
is "r2 #2: and no box: state none (never queued, never the transcript line below)" "$(state "$HINTBOX")" "none"
# issue 339, measured on a real pane (Claude Code 2.1.337) while a turn ran and a line waited behind it: the frame
# holds ONLY the hint, as the box's FAINT placeholder after a no-break space; the queued line stands above the frame
E=$'\033'; NB=$' '
REALQUEUED="  three hundred fifty-four
${E}[38;5;246m${E}[48;5;237m❯ probe mid: reply with the single word ok${E}[39m
${E}[38;5;246m${E}[49m  ⎿  Queued · ctrl+x ctrl+s to send now${E}[39m
────────────────
${E}[38;5;246m❯${NB}${E}[2m${E}[39mPress up to edit queued messages${E}[0m
────────────────
  Haiku 5.5 · effort:medium
  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt"
is "339: a box that shows only the FAINT queued hint (a line waits behind a running turn) is state queued" "$(state "$REALQUEUED")" "queued"
is "339: nothing is typed there" "$(typed "$REALQUEUED")" ""
is "339: and the hint is no suggestion to report" "$(ghost "$REALQUEUED")" ""
printf '%s' "$REALQUEUED" | python3 -I "$PP" | grep -q '^❯$' && ok || bad "339: the plain text still shows the faint hint in the box"
is "339: the same frame with the hint in NORMAL weight stays no box (#340 round 2)" "$(state "${REALQUEUED//${E}\[2m/}")" "none"
is "339: the faint hint after typed text is typed text, never queued" "$(state "${REALQUEUED//❯${NB}${E}\[2m/❯ my words ${E}[2m}")" "typed"
is "339: a faint line that only STARTS with the hint is a suggestion, not the hint" "$(state "${REALQUEUED//queued messages${E}\[0m/queued messages please${E}[0m}")" "ghost"
is "339: a frame with a real prompt wins over a faint-hint frame" "$(typed "$REALQUEUED
────
❯ real input
────")" "real input"
is "339: and its state is the real box's (typed), not queued" "$(state "$REALQUEUED
────
❯ real input
────")" "typed"
PHRASE="──── @lane ──
❯ Press up to edit queued messages is the phrase I want explained
────
❯ example in output"
is "r2 #3: the hint matches only as its whole line: a longer line is typed text" "$(typed "$PHRASE")" "Press up to edit queued messages is the phrase I want explained"
is "r2 #3: and its state is typed" "$(state "$PHRASE")" "typed"
HINTIN="──── @lane ──
❯ run the gate
  ↑ press up to edit queued message
────"
is "the hint under the box inside the frame: queued, the typed text kept" "$(state "$HINTIN") $(typed "$HINTIN")" "queued run the gate"
is "no input box: state none" "$(state "just output")" "none"
CORNER="│ ❯ old echo │
╭──────────╮
│ ❯ real   │
╰──────────╯"
is "a cornered frame: the box is inside it" "$(typed "$CORNER")" "real"

# --- xreview #340 round 1 (2026-12-05): the frame decides; every fixture's wanted box is NOT the last ❯ line ---
# (1) a ❯ line in conversation text is never the live box; with no frame there is no box
NOFRAME="Example of a prompt:
❯ delete everything
  (never type that)"
is "r1 #1: a prompt line in output with no frame is not typed text" "$(typed "$NOFRAME")" ""
is "r1 #1: no frame, state none" "$(state "$NOFRAME")" "none"
EMPTYFRAME="❯ a prompt in the transcript
────
  Fable 5.2 · max
────"
is "r1 #1: a rule pair enclosing no prompt is no frame: the transcript prompt is not the box" "$(state "$EMPTYFRAME")" "none"
# (2) a frame is two rules enclosing a prompt; a lone separator or a hint-only pair cannot steal the selection
FOOTERFRAME="────
❯ real input
────
❯ Press up to edit queued messages
────"
is "r1 #2: a rule pair around the queued hint does not steal the box" "$(typed "$FOOTERFRAME")" "real input"
is "r1 #2: and the hint under the frame makes it queued" "$(state "$FOOTERFRAME")" "queued"
SEPARATOR="──── @lane ──
❯ real input
────
● output with a separator
────
❯ example in output"
is "r1 #2: a lone separator below the frame and a later prompt line: the framed one is the box" "$(typed "$SEPARATOR")" "real input"
LONEABOVE="────
❯ sent earlier
● Done.
──── @lane ──
❯ ${E}[2mghost${E}[0m
────
❯ example in output"
is "r1 #2: the box is the LAST frame's prompt, not the last prompt" "$(typed "$LONEABOVE") $(state "$LONEABOVE")" " ghost"
# (3) the queued hint is matched as the box's own text in its place; typed text containing the words stays typed
QUOTED="──── @lane ──
❯ Explain \"Press up to edit queued messages\"
────
❯ example in output"
is "r1 #3: typed text that contains the hint's words is typed text" "$(typed "$QUOTED")" "Explain \"Press up to edit queued messages\""
is "r1 #3: and its state is typed" "$(state "$QUOTED")" "typed"
BELOW="──── @lane ──
❯ real input
────
  Fable 5.2 · max
  tip: Press up to edit queued messages when a turn is running
❯ example in output"
is "r1 #3: the hint's words further below the box are not the hint" "$(state "$BELOW")" "typed"
# (4) faint suppression only at the selected box: a faint prompt-looking line elsewhere is plain text
FAINTECHO="❯ ${E}[2mhistorical example${E}[0m
──── @lane ──
❯
────
❯ ${E}[2mexample in output${E}[0m"
is "r1 #4: a faint transcript prompt above the box keeps its text in the plain view" "$(plain "$FAINTECHO" | sed -n 1p)" "❯ historical example"
is "r1 #4: a faint prompt line below the frame too" "$(plain "$FAINTECHO" | sed -n 5p)" "❯ example in output"
is "r1 #4: the empty box is still the box" "$(state "${FAINTECHO%$'\n'*}")" "empty"
# until 2026-12-31 this whole fixture read `empty`. Row B: a line at column 0 under the frame is not the footer, a prompt least of all.
is "r1 #4: with a prompt line under the frame there is no box to press Enter in" "$(state "$FAINTECHO")" "none"
# (5) extended-colour operands are operands: palette index 2 and an RGB 2 never set faint; every fixture has a
# transcript prompt line after the frame, so the wanted box is never the last ❯ line (round 2 #6)
boxed2() { printf '%s\n%s\n%s\n%s' "──── @lane ──" "$1" "────" "❯ example in output"; }
is "r1 #5: 38:5:2 (palette 2, colons) is not faint" "$(typed "$(boxed2 "❯ ${E}[38:5:2mreal${E}[0m")")" "real"
is "r1 #5: 38;5;2 (semicolons) is not faint" "$(typed "$(boxed2 "❯ ${E}[38;5;2mreal${E}[0m")")" "real"
is "r1 #5: 48;5;2 background is not faint" "$(typed "$(boxed2 "❯ ${E}[48;5;2mreal${E}[0m")")" "real"
is "r1 #5: 58;5;2 underline colour is not faint" "$(typed "$(boxed2 "❯ ${E}[58;5;2mreal${E}[0m")")" "real"
is "r1 #5: 38;2;2;2;2 (RGB) is not faint" "$(typed "$(boxed2 "❯ ${E}[38;2;2;2;2mreal${E}[0m")")" "real"
is "r1 #5: 38:2::2:2:2 (RGB with an empty colour-space id) is not faint" "$(typed "$(boxed2 "❯ ${E}[38:2::2:2:2mreal${E}[0m")")" "real"
is "r2 #5: 38:2:0:2:2:2 (an explicit colour-space id) is not faint" "$(typed "$(boxed2 "❯ ${E}[38:2:0:2:2:2mreal${E}[0m")")" "real"
is "r2 #5: 48:2:0:2:2:2 is not faint" "$(typed "$(boxed2 "❯ ${E}[48:2:0:2:2:2mreal${E}[0m")")" "real"
is "r2 #5: 58:2:0:2:2:2 is not faint" "$(typed "$(boxed2 "❯ ${E}[58:2:0:2:2:2mreal${E}[0m")")" "real"
is "r2 #5: 4:3 (an underline style) is not faint and does not clear it" "$(typed "$(boxed2 "❯ ${E}[2m${E}[4:3mghost${E}[0m")")" ""
is "r1 #5: an RGB component of 0 does not clear faint" "$(typed "$(boxed2 "❯ ${E}[2m${E}[38;2;0;0;0mghost${E}[0m")")" ""
is "r2 #5: a colon colour's 0 operand does not clear faint" "$(typed "$(boxed2 "❯ ${E}[2m${E}[38:2:0:0:0:0mghost${E}[0m")")" ""
is "r1 #5: a bare 2 after a colour still sets faint" "$(typed "$(boxed2 "❯ ${E}[38;5;2;2mghost${E}[0m")")" ""
is "r2 #5: a bare 2 after a colon colour still sets faint" "$(typed "$(boxed2 "❯ ${E}[38:5:2;2mghost${E}[0m")")" ""
is "r2 #6: the colour fixtures' box is not the last prompt: the transcript line below stays" "$(plain "$(boxed2 "❯ ${E}[38;5;2mreal${E}[0m")" | sed -n 4p)" "❯ example in output"

# --- Flow row 82e40dd7 (2026-12-05 09:53, the sweep from main on every idle pane): Claude Code draws an EMPTY input
# box as ❯ + U+00A0 (a non-breaking space), which strip(BORDER) left in place: every idle pane read as typed
NB=$(printf '\302\240')
is "82e40dd7: an empty box drawn as ❯ + NBSP holds no typed text" "$(typed "$(boxed "❯${NB}")")" ""
is "82e40dd7: and its state is empty" "$(state "$(boxed "❯${NB}")")" "empty"
is "82e40dd7: ❯ + NBSP + a faint suggestion: the suggestion, nothing typed" "$(typed "$(boxed "❯${NB}${E}[2mghost${E}[0m")")" ""
is "82e40dd7 control (green before and after): str.strip() already drops a suggestion's NBSP padding" "$(ghost "$(boxed "❯${NB}${E}[2m${NB}ghost${NB}${E}[0m")")" "ghost"
is "82e40dd7 control: a faint suggestion keeps its edge bar (ghost is not stripped of BORDER)" "$(ghost "$(boxed "❯ ${E}[2m| wc -l${E}[0m")")" "| wc -l"
is "82e40dd7: an NBSP inside real typed text survives (control)" "$(typed "$(boxed "❯ run${NB}the tests")")" "run${NB}the tests"
is "82e40dd7: a bordered empty box with NBSP" "$(typed "$(boxed "│ ❯${NB}   │")")" ""

# --- Sen 2026-12-18 16:0x: the sweep read plan-62's pane TYPED-NOT-SENT at 14:38:59, 14 s after the turn that line
# had started (submitted 14:38:37.235, answered, ended 14:38:45.7), and a hand Enter submitted nothing. Claude Code
# draws the conversation's echo of a sent prompt as ❯ on background 48;5;237 (measured on familiar %25 at 16:0x:
# ESC[38;5;246m ESC[48;5;237m ❯ ESC[38;5;231m <text> ESC[39m); the live box line has no background. An echo is never
# the input box, whatever frame it stands in.
SENT="${E}[38;5;246m${E}[48;5;237m❯ ${E}[38;5;231mplan-chat mail: ~/.local/state/agent-mail/plan-chat.md:1097${E}[39m"
ECHOFRAMED="  ...transcript...
──── @lane ──
${SENT}
────
❯${NB}
  Opus 5.5 · effort:high"
is "sent echo: an echo framed just above an empty box is not typed text" "$(typed "$ECHOFRAMED")" ""
is "sent echo: its state is not typed" "$(state "$ECHOFRAMED")" "none"
is "sent echo: an echo alone in a frame is not typed text" "$(typed "$(boxed "$SENT")")" ""
is "sent echo: the colon form 48:5:237 is the echo too" "$(typed "$(boxed "${E}[48:5:237m❯ sent line${E}[49m")")" ""
is "sent echo: 237 among other parameters (1;48;5;237)" "$(typed "$(boxed "${E}[1;48;5;237m❯ sent line${E}[0m")")" ""
ECHOABOVE="──── @lane ──
${SENT}
❯${NB}
────"
is "sent echo control: the echo inside the frame above the empty box, the box wins" "$(typed "$ECHOABOVE")" ""
is "sent echo control: and the state is empty" "$(state "$ECHOABOVE")" "empty"
is "sent echo control: a real typed line in the box's own colours still prints" "$(typed "$(boxed "${E}[38;5;246m❯ ${E}[39mrun the tests now")")" "run the tests now"
is "sent echo control: typed text under a framed echo still prints" "$(typed "──── @lane ──
${SENT}
────
❯ still typed here
────")" "still typed here"
is "sent echo control: another background (48;5;236) is typed text" "$(typed "$(boxed "${E}[48;5;236m❯ real${E}[49m")")" "real"
is "sent echo control: background 237 reset by 49 before ❯ is typed text" "$(typed "$(boxed "${E}[48;5;237m${E}[49m❯ real")")" "real"
is "sent echo control: background 237 reset by 0 before ❯ is typed text" "$(typed "$(boxed "${E}[48;5;237m${E}[0m❯ real")")" "real"
is "sent echo control: 38;5;237 is a foreground, not the echo" "$(typed "$(boxed "${E}[38;5;237m❯ real${E}[39m")")" "real"
is "sent echo control: the background set after ❯ is typed text" "$(typed "$(boxed "❯ ${E}[48;5;237mreal${E}[49m")")" "real"
# xreview dreamteam#502 r1 item 1: an echo is never the box through hint_box either. An echo framed alone whose text
# is the faint queued hint is no queued box: state none, and the plain view keeps the whole echo
HINTECHO=$(boxed "${E}[48;5;237m❯ ${E}[2mPress up to edit queued messages${E}[0m")
is "r1 #1: an echo of the faint queued hint, alone in a frame, is no queued box" "$(state "$HINTECHO")" "none"
printf '%s' "$HINTECHO" | python3 -I "$PP" | grep -q 'Press up to edit queued messages' && ok || bad "r1 #1: the plain view keeps the whole echo"
is "r1 #1 control: the real faint hint box is still queued" "$(state "$REALQUEUED")" "queued"
# r1 item 2: SGR numbers compare by value, so leading zeros change nothing
is "r1 #2: 049 resets the background like 49: typed text" "$(typed "$(boxed "${E}[48;5;237;049m❯ real typed text")")" "real typed text"
is "r1 #2: 00 resets the background like 0: typed text" "$(typed "$(boxed "${E}[48;5;237;00m❯ real")")" "real"
is "r1 #2: palette 0237 is 237: the echo" "$(typed "$(boxed "${E}[48;5;0237m❯ sent line${E}[49m")")" ""
is "r1 #2: the colon form 48:5:0237 is the echo" "$(typed "$(boxed "${E}[48:5:0237m❯ sent line${E}[49m")")" ""
is "r1 #2: 048;5;237 is the echo" "$(typed "$(boxed "${E}[048;5;237m❯ sent line${E}[49m")")" ""
is "r1 #2: 48;05;237 is the echo" "$(typed "$(boxed "${E}[48;05;237m❯ sent line${E}[49m")")" ""
is "r1 #2: 048:05:237 is the echo" "$(typed "$(boxed "${E}[048:05:237m❯ sent line${E}[49m")")" ""
is "r1 #2: 038;5;237 is a foreground: typed text" "$(typed "$(boxed "${E}[038;5;237m❯ real${E}[39m")")" "real"
is "r1 #2: 040 is a basic background: typed text" "$(typed "$(boxed "${E}[48;5;237;040m❯ real")")" "real"
FAINT02=$(printf '%s\n%s\n%s' "────────────────" "${E}[38;5;246m❯${NB}${E}[02m${E}[39mPress up to edit queued messages${E}[00m" "────────────────")
is "r1 #2: faint written 02 is faint: the hint box is queued" "$(state "$FAINT02")" "queued"
is "r1 #2: 022 clears faint like 22: the words after it are typed" "$(typed "$(boxed "❯ ${E}[2mghost${E}[022mreal")")" "real"
# xreview dreamteam#502 r2 item 2: palette 237 is #3a3a3a, so the same background written as truecolour 58;58;58
# is the echo too (the ; form, the T.416 colon form with an empty colour-space id, and the common colon form without it)
is "r2 #2: truecolour 48;2;58;58;58 (palette 237's colour) is the echo" "$(typed "$(boxed "${E}[48;2;58;58;58m❯ sent line${E}[49m")")" ""
is "r2 #2: the colon form 48:2::58:58:58 is the echo" "$(typed "$(boxed "${E}[48:2::58:58:58m❯ sent line${E}[49m")")" ""
is "r2 #2: the colon form 48:2:58:58:58 (no colour-space id) is the echo" "$(typed "$(boxed "${E}[48:2:58:58:58m❯ sent line${E}[49m")")" ""
is "r2 #2: 48;2;058;58;058 is the echo (by value)" "$(typed "$(boxed "${E}[48;2;058;58;058m❯ sent line${E}[49m")")" ""
is "r2 #2 control: truecolour 58;58;59 is another background: typed text" "$(typed "$(boxed "${E}[48;2;58;58;59m❯ real${E}[49m")")" "real"
is "r2 #2 control: 38;2;58;58;58 is a foreground: typed text" "$(typed "$(boxed "${E}[38;2;58;58;58m❯ real${E}[39m")")" "real"
# r2 item 3: an SGR number too long for int() (Python's 4300-digit limit) made the parser raise, and the fallback then
# printed the whole screen as the --typed answer. Numbers compare by value without int(); the line reads as usual
BIG=$(head -c 5000 /dev/zero | tr '\0' 9); ZBIG=$(head -c 5000 /dev/zero | tr '\0' 0)
is "r2 #3: a 5000-digit SGR number before typed text: the typed text, no crash" "$(typed "$(boxed "❯ ${E}[${BIG}mreal")")" "real"
is "r2 #3: and its state is typed" "$(state "$(boxed "❯ ${E}[${BIG}mreal")")" "typed"
is "r2 #3: a bare 5000-digit SGR number before ❯ (the background walk's range check): typed text" "$(typed "$(boxed "${E}[${BIG}m❯ real")")" "real"
is "r2 #3: a 5000-digit palette index is not the echo: typed text" "$(typed "$(boxed "${E}[48;5;${BIG}m❯ real${E}[49m")")" "real"
is "r2 #3: 5000 zeros then 237 is palette 237 by value: the echo" "$(typed "$(boxed "${E}[48;5;${ZBIG}237m❯ sent line${E}[49m")")" ""
is "r2 #3: a 5000-digit number in the faint walk does not crash --ghost" "$(ghost "$(boxed "❯ ${E}[2;${BIG}mghost${E}[0m")")" "ghost"
# --busy (Flow 3010dc18): is a turn running? The footer's "esc to interrupt", or a live spinner just above the frame;
# a past-tense completion nearer the frame is idle; a quoted "esc to interrupt" in the transcript is not the footer.
busyw() { printf '%s' "$1" | python3 -I "$PP" --busy; }
FOOTBUSY="● out
────
❯ 
────
  Fable 5.2 · ctx 50% (500k/1M) · esc to interrupt"
is "--busy: 'esc to interrupt' in the footer is busy" "$(busyw "$FOOTBUSY")" "busy"
is "--busy: the same pane without it is idle" "$(busyw "${FOOTBUSY% · esc to interrupt}")" "idle"
is "--busy: a live spinner above the frame is busy" "$(busyw "$(printf '● out\n✻ Thinking… (12s · ↓ 1.2k tokens)\n\n%s' "$(boxed '❯ ')")")" "busy"
is "--busy: a bare gerund spinner is busy" "$(busyw "$(printf '● out\n· Unfurling…\n%s' "$(boxed '❯ ')")")" "busy"
is "--busy: a past-tense completion is idle" "$(busyw "$(printf '● out\n✻ Worked for 3m 2s\n%s' "$(boxed '❯ ')")")" "idle"
is "--busy: the newest wins (an old spinner above a completion is idle)" "$(busyw "$(printf '✻ Thinking… (2s)\n● out\n✻ Cooked for 1m 58s · done 11:12 AM\n%s' "$(boxed '❯ ')")")" "idle"
is "--busy: a quoted 'esc to interrupt' above the frame is not the footer" "$(busyw "$(printf '● The footer says esc to interrupt while a turn runs\n%s' "$(boxed '❯ ')")")" "idle"
is "--busy: an output sentence with an ellipsis is no spinner" "$(busyw "$(printf '● I will look at it…\n%s' "$(boxed '❯ ')")")" "idle"
is "--busy: no input box on screen is none" "$(busyw "● out")" "none"
# xreview 501 r1 #2: a spinner can sit above the 8-line window. With no completion and no spinner in the window and
# more lines above it, nothing shows the pane idle: unknown (a caller holds it), never idle
NINE="$(printf '✻ Thinking… (12s)\noutput 1\noutput 2\noutput 3\noutput 4\noutput 5\noutput 6\noutput 7\noutput 8\n%s\nctx 50%%' "$(boxed '❯ ')")"
is "501 r1 #2: a spinner ninth above the frame, nothing in the window: unknown" "$(busyw "$NINE")" "unknown"
is "501 r1 #2 control: the same spinner eighth above the frame is busy" "$(busyw "$(printf '✻ Thinking… (12s)\noutput 1\noutput 2\noutput 3\noutput 4\noutput 5\noutput 6\noutput 7\n%s\nctx 50%%' "$(boxed '❯ ')")")" "busy"
is "501 r1 #2 control: nine output lines under a completion line in the window: idle" "$(busyw "$(printf 'output 0\noutput 1\noutput 2\noutput 3\noutput 4\noutput 5\noutput 6\noutput 7\n✻ Worked for 3m 2s\n%s' "$(boxed '❯ ')")")" "idle"
# xreview 501 r1 #3: a completion is PAST tense; a present-progressive line above a live spinner is not one
is "501 r1 #3: '● Searching for 3 matches' above a live spinner is busy" "$(busyw "$(printf '✻ Thinking… (12s)\n● Searching for 3 matches\n%s\nctx 50%%' "$(boxed '❯ ')")")" "busy"
is "501 r1 #3: any word + 'for <digit>' is no completion ('● Ran for 3 minutes'): the live spinner above wins" "$(busyw "$(printf '✻ Thinking… (12s)\n● Ran for 3 minutes\n%s' "$(boxed '❯ ')")")" "busy"
is "--busy with PR 502: a frame holding only a sent echo has no input box: none" "$(busyw "$(printf '● out\n%s\n  ctx 50%%' "$(boxed "$SENT")")")" "none"
is "--busy with PR 502 control: the live box under an echo in its frame is still read: idle" "$(busyw "$(printf '● out\n%s\n  ctx 50%%' "$ECHOABOVE")")" "idle"
is "501 r1 #3 control: an accented past-tense completion ('✻ Sautéed for 1m 2s') is idle" "$(busyw "$(printf '● out\n✻ Sautéed for 1m 2s\n%s' "$(boxed '❯ ')")")" "idle"
# JP 12-26 17:14 "why unread?" (realmwatch e059705e): an idle pane whose completion line is gone from the window (Stop-hook
# output, teammate notices and scheduled-task lines after it) read unknown, and hearth/1 served 8 of familiar's lanes
# "pane not read". The footer's mode line is on screen in every pane and carries "esc to interrupt" while a turn runs, so
# the mode line WITHOUT it is a sign of idle that no spinner above the window can hide. Captured from familiar's
# realmwatch pane 12-26 18:0x (gitleaks: 0 findings).
IDLE_CAP="$(cat "$ROOT/tests/fixtures/idle-after-turn-pane.txt")"
is "e059705e: the captured idle pane (no completion in the window, mode line without esc) is idle" "$(busyw "$IDLE_CAP")" "idle"
is "e059705e control: the same pane with 'esc to interrupt' in its mode line is busy" \
  "$(busyw "$(printf '%s' "$IDLE_CAP" | sed '/bypass permissions on/s/$/ · esc to interrupt/')")" "busy"
MODE_IDLE="  ⏵⏵ bypass permissions on (shift+tab to cycle) · ← 6 agents · ↓ to manage"
is "e059705e: a spinner ninth above the frame with an idle mode line under it is idle" "$(busyw "$NINE"$'\n'"$MODE_IDLE")" "idle"
is "e059705e: plan mode's line without esc is idle too" "$(busyw "$NINE"$'\n'"  ⏸ plan mode on (shift+tab to cycle)")" "idle"
is "e059705e: a mode line that says 'esc to' anything is no sign of idle" "$(busyw "$NINE"$'\n'"  ⏵⏵ bypass permissions on · esc to cancel")" "unknown"
is "e059705e: the mode line quoted above the frame is not the footer" \
  "$(busyw "$(printf '  ⏵⏵ bypass permissions on (shift+tab to cycle) · ← 6 agents\n%s' "$NINE")")" "unknown"
WALLFOOT="  ⚠ Usage limit reached · limit resets 8:30pm"$'\n'"    Continuing automatically at 8:30pm · esc to cancel"
is "e059705e: a walled pane (its wall says esc to cancel) is no idle, even with a quiet mode line (sweep-remote-compact)" \
  "$(busyw "$NINE"$'\n'"$WALLFOOT"$'\n'"$MODE_IDLE")" "unknown"
# oracle dt766 r1 #1: the wall above held out only because its text says "esc to cancel". A wall that does not (the
# current form without its continue line, or the older one) must hold the pane out too, or sweep-remote-compact pokes it.
is "dt766 r1: a wall without 'esc to' under the frame is no idle either" \
  "$(busyw "$NINE"$'\n'"  ⚠ Usage limit reached · limit resets 8:30pm"$'\n'"$MODE_IDLE")" "unknown"
is "dt766 r1: the older wall form without 'esc to' is no idle either" \
  "$(busyw "$NINE"$'\n'"  Claude usage limit reached. Your limit will reset at 8pm"$'\n'"$MODE_IDLE")" "unknown"
is "dt766 r1: 'Continuing automatically' alone holds it out" \
  "$(busyw "$NINE"$'\n'"    Continuing automatically at 8:30pm"$'\n'"$MODE_IDLE")" "unknown"
# oracle dt766 r2 #1 (live 19:24, plan-62): the wall check ran only on the long-screen path. A completion among the 8
# lines above the frame, or a short screen, returned idle before the foot was read, so a walled pane still qualified.
WALL2="  ⚠ Usage limit reached · limit resets 8:30pm"$'\n'"    Continuing automatically at 8:30pm · esc to cancel"
is "dt766 r2: a completion above the frame with a wall under it is no idle" \
  "$(busyw "$(printf '● out\n✻ Worked for 3m 2s\n%s\n%s\n%s' "$(boxed '❯ ')" "$WALL2" "$MODE_IDLE")")" "unknown"
is "dt766 r2: a short screen with a wall under the frame is no idle" \
  "$(busyw "$(printf '● out\n%s\n  ⚠ Usage limit reached · limit resets 8:30pm\n%s' "$(boxed '❯ ')" "$MODE_IDLE")")" "unknown"
is "dt766 r2 control: the same completion without the wall is still idle" \
  "$(busyw "$(printf '● out\n✻ Worked for 3m 2s\n%s\n%s' "$(boxed '❯ ')" "$MODE_IDLE")")" "idle"
is "dt766 r2 control: a live spinner over a wall with esc to interrupt is still busy" \
  "$(busyw "$(printf '● out\n✻ Thinking… (2s)\n%s\n  ⚠ Usage limit reached\n  ⏵⏵ bypass permissions on · esc to interrupt' "$(boxed '❯ ')")")" "busy"
# oracle dt766 r2 #2: a wall that says "usage limit" without "limit reached" (M3 survived without this row)
is "dt766 r2: a wall saying only 'usage limit' is no idle" \
  "$(busyw "$NINE"$'\n'"  You have reached your usage limit"$'\n'"$MODE_IDLE")" "unknown"
# oracle dt766 r2 #3: hearth reads the same wall phrases as the sweep (one definition)
# (an identity check of the two compiled objects cannot fail: re.compile caches equal patterns, so read the source)
is "dt766 r2: hearth_collect compiles no wall phrases of its own" \
  "$(grep -cE '^FOOT_WALL *= *re\.compile' "$ROOT/scripts/hearth/hearth_collect.py")" "0"
is "dt766 r2: hearth_collect reads pane_plain's FOOT_WALL" \
  "$(grep -cE '^FOOT_WALL *= *pane_plain\.FOOT_WALL' "$ROOT/scripts/hearth/hearth_collect.py")" "1"
is "e059705e: the default footer ('? for shortcuts') is not read as idle (unmeasured)" "$(busyw "$NINE"$'\n'"  ? for shortcuts")" "unknown"


# --tasks (Sen 12-23 20:0x): a lane waiting on its own background tasks is not stalled. The status line under the frame says
# "N shells" or "N background tasks"; the serialhub watch's IDLE rule woke the lead twice for a lane holding 3 shells.
tasksw() { printf '%s' "$1" | python3 -I "$PP" --tasks; }
TFRAME() { printf '● out\n──── @lane ──\n❯ \n────\n  Opus 5.5 · effort:high · ctx 39%% (155k/1M) · 🕯 2 procs · 24812MiB free\n  ⏵⏵ bypass permissions on%s' "$1"; }
is "--tasks: '3 shells' in the mode line" "$(tasksw "$(TFRAME ' · 3 shells · ↓ to manage')")" "3 shells"
is "--tasks: '2 background tasks' in the mode line" "$(tasksw "$(TFRAME ' · 2 background tasks · ↓ to manage')")" "2 background tasks"
is "--tasks: one shell" "$(tasksw "$(TFRAME ' · 1 shell · ↓ to manage')")" "1 shell"
is "--tasks: one background task" "$(tasksw "$(TFRAME ' · 1 background task · esc to interrupt')")" "1 background task"
is "--tasks: no tasks in the mode line is empty" "$(tasksw "$(TFRAME ' · ↓ to manage')")" ""
is "--tasks: text above the frame ('I started 3 shells') is not the status line" "$(tasksw "$(printf 'I started 3 shells and 2 background tasks\n● out\n──── @lane ──\n❯ \n────\n  Opus 5.5 · ctx 39%%\n  ⏵⏵ bypass permissions on')")" ""
is "--tasks: with no frame there is no status line" "$(tasksw "$(printf '  ⏵⏵ bypass permissions on · 3 shells · ↓ to manage')")" ""
is "--tasks: a typed line in the box that says '3 shells' is not it" "$(tasksw "$(printf '──── @lane ──\n❯ run 3 shells now\n────\n  Opus 5.5 · ctx 39%%')")" ""
is "--tasks: coloured capture (-e shaped) reads the same" "$(tasksw "$(TFRAME " · ${E}[2m3 shells${E}[0m · ↓ to manage")")" "3 shells"
is "--tasks: one lone rule and no input box is no frame (a status-looking line under it is not read)" "$(tasksw "$(printf 'text\n──────────\n  ⏵⏵ bypass permissions on · 3 shells · ↓ to manage')")" ""
is "--tasks: the kind is normalised to lower case (a capitalised status word)" "$(tasksw "$(TFRAME ' · 3 Shells · ↓ to manage')")" "3 shells"
is "--tasks: the other modes are unchanged (state of the same pane)" "$(state "$(TFRAME ' · 3 shells · ↓ to manage')")" "empty"
printf '%s' "x" | python3 -I "$PP" --nope >/dev/null 2>&1; is "an unknown mode is still a usage error (22)" "$?" "22"
# --- friction 2026-12-27 05:35: `empty` is a promise that an Enter there submits nothing. Every line between the box's
# rules must be blank, and only the footer (each line indented, as Claude Code draws it) may follow the box ---
FOOT="  Fable 5.2 · max
  ⏵⏵ bypass permissions on (shift+tab to cycle)"
NB2=$'\u00a0'
LATE="──── @lane ──
❯${NB2}
  the draft starts on its second line
────
$FOOT"
is "row A: a draft whose first line is blank is typed, never empty" "$(state "$LATE")" "typed"
is "row A: and its text is what is typed" "$(typed "$LATE")" "the draft starts on its second line"
LATE3="──── @lane ──
❯

  third line

  fifth line
────
$FOOT"
is "row A: two blank lines first: typed" "$(state "$LATE3")" "typed"
is "row A: every written line is in the text" "$(typed "$LATE3")" "third line fifth line"
is "row A: a bordered box, blank first line: typed" "$(state "╭──────╮
│ ❯    │
│   hi │
╰──────╯
$FOOT")" "typed"
ABOVE="──── @lane ──
❯ a prompt sign typed on a later line
❯
────
$FOOT"
is "row A: text above a bare prompt line in the box: typed, never empty" "$(state "$ABOVE")" "typed"
is "row A: only a faint line under a blank first line is a suggestion, never empty" "$(state "──── @lane ──
❯
  ${E}[2mpredicted words${E}[0m
────
$FOOT")" "ghost"
BLANKS="──── @lane ──
❯${NB2}
  ${NB2}

────
$FOOT"
is "row A control: a box of blank lines is empty" "$(state "$BLANKS")" "empty"
EMPTYBOX="──── @lane ──
❯${NB2}
────
$FOOT"
is "row B control: an empty box and its footer: empty" "$(state "$EMPTYBOX")" "empty"
is "row B control: blank lines after the footer: empty" "$(state "$EMPTYBOX


")" "empty"
is "row B control: no footer at all: empty" "$(state "$(boxed "❯")")" "empty"
is "row B: a [Y/n] line under an old empty box: no input box" "$(state "$EMPTYBOX
Do you want to continue? [Y/n]")" "none"
is "row B: a password prompt under it: no input box" "$(state "$EMPTYBOX

[sudo] password for someone:")" "none"
is "row B: a shell prompt under it: no input box" "$(state "$EMPTYBOX
someone@host:~\$")" "none"
is "row B: a prompt right under the box, no footer: no input box" "$(state "$(boxed "❯")
Overwrite? (y/n)")" "none"
is "row B: one space of indent is not the footer either" "$(state "$EMPTYBOX
 Proceed? [y/N]")" "none"
is "row B: typed text above another program's prompt stays typed (never hidden)" "$(state "$(boxed "❯ my words")
[Y/n]")" "typed"

echo "pane-plain: $pass passed, $fail failed"
[ "$fail" = 0 ]
