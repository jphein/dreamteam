#!/usr/bin/env bash
# quota_resume.py: it types "continue" only when the proxy says a seat can serve, and it waits the reset the notice
# names. 2026-11-21 (Sen, seat walls): it typed 146 times into two walls because it counted any seat with a sliver of
# 5h and week left, crashed (AttributeError) on a seat whose fiveHour bucket is null, and read "Quota resets in 1h 55m"
# as no reset at all (300 s).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; STUB_PIDS=""; trap 'tmux -S "$T/lanes.sock" kill-server 2>/dev/null; [ -n "$STUB_PIDS" ] && kill $STUB_PIDS 2>/dev/null; rm -rf -- "$T"' EXIT
export XDG_STATE_HOME="$T/xdg-suite"   # the script's default state dir lives under it: no case may reach the real one
# The script runs from a private copy (QR), so "nothing was written beside the script" is measured where ONLY this suite
# could write. The repo's scripts/ holds the LIVE instance's state and log on a host that runs it (state defaults beside
# the script, and those files sync to every host), and the old way of telling them apart, `git diff --quiet -- scripts`,
# read the host's .git: on a host whose .git lags its Syncthing'd tree (katana, audit 2026-11-29: .git still at 36da533
# of 11-18) every script committed since read as modified, and the case went red with nothing written.
mkdir -p "$T/qr/scripts/lib" && cp "$ROOT/scripts/quota_resume.py" "$T/qr/scripts/" && cp "$ROOT/scripts/lib/check-line.sh" "$ROOT/scripts/lib/pane_plain.py" "$T/qr/scripts/lib/" \
  || { echo "FAIL: cannot make the private copy of quota_resume.py"; exit 1; }
QR="$T/qr/scripts/quota_resume.py"
fail=0
t() { local name="$1"; shift; if "$@"; then echo "PASS: $name"; else echo "FAIL: $name"; fail=1; fi; }

pane() {  # a claude pane whose latest output block is the proxy's wall notice ($1)
  printf '%s\n' '● Working on it' '' "● API Error: Server is temporarily limiting requests (not your usage limit) · No account can serve this request for claude-mythos-5-1: all 7 accounts are at their quota or rate limit. $1" '' '────────' '❯ ' '────────' > "$T/pane"
}
seat() {  # name status five week
  printf '{"name":"%s","disabled":false,"status":"%s","buckets":{"fiveHour":%s,"weeklyShared":{"utilization":%s,"remaining":%s}}}' \
    "$1" "$2" "$([ "$3" = null ] && echo null || echo "{\"utilization\":$3,\"remaining\":$(awk -v x="$3" 'BEGIN{print 1-x}')}")" "$4" "$(awk -v x="$4" 'BEGIN{print 1-x}')"
}
quota() { printf '{"aggregate":{"fiveHour":{"remaining":0.67}},%s"accounts":[%s]}' "$1" "$2" > "$T/q.json"; }
run() { QUOTA_RESUME_QUOTA_FILE="$T/q.json" python3 -I "$QR" --dry-run --fixture "$T/pane" 2>&1; }

pane 'Quota resets in 1h 55m.'
# the 2026-11-21 shape: five week-spent seats with empty 5h windows (raw 5h 67% left), the two week-room seats
# 5h-full or throttled, a null fiveHour bucket, and the proxy's own count 0
quota '"live_seats":0,' "$(seat claude3 active 0 1),$(seat jp active 0 1),$(seat claude active 0.98 0.95),$(seat claude2 error null 1),$(seat claude4 active 0 1),$(seat claude5 throttled 0.2 0.46),$(seat claude6 active 0 1)"
out=$(run)
t "the proxy's live_seats 0 holds, whatever the raw 5h says" grep -q 'serves=False' <<<"$out"
t "'Quota resets in 1h 55m' is 6900 s, not the 300 s default" grep -q 'wait=6900s' <<<"$out"

quota '"live_seats":2,' "$(seat claude active 0.98 0.95)"
t "live_seats 2 serves" grep -q 'serves=True' <<<"$(run)"

# an older proxy without live_seats: the seats are judged here by the proxy's rules, and a null bucket is no crash
quota '' "$(seat claude3 active 0 1),$(seat claude2 error null 1),$(seat claude active 0.98 0.95),$(seat claude5 throttled 0.2 0.46)"
out=$(run)
t "no live_seats: slivers, throttled and week-spent seats do not serve" grep -q 'serves=False' <<<"$out"
t "no live_seats: a null fiveHour bucket is no AttributeError" bash -c '! grep -q AttributeError <<<"$1"' _ "$out"
quota '' "$(seat claude2 error null 1),$(seat claude5 active 0.2 0.46)"
t "no live_seats: an active seat with room serves" grep -q 'serves=True' <<<"$(run)"

pane 'resets in 42s'
t "the older 'resets in 42s' still reads 42 s" grep -q 'wait=42s' <<<"$(run)"
# a weekly wall: teamclaude's formatWait names a wait over a day as "Nd Mh" or "Nd" (row 1a6f6b4e)
pane 'Quota resets in 2d 5h.'
out=$(run)
t "'Quota resets in 2d 5h' is 190800 s" grep -q 'wait=190800s' <<<"$out"
t "a multi-day reset holds the pane 1 h, then asks the proxy again" grep -q 'hold=3600s' <<<"$out"
pane 'Quota resets in 3d.'
t "'Quota resets in 3d' is 259200 s" grep -q 'wait=259200s' <<<"$(run)"
pane 'Quota resets in 7m.'
t "a reset under the cap holds exactly its own wait" grep -q 'hold=420s' <<<"$(run)"
pane 'Try again later.'
t "a notice naming no reset waits the 300 s default" grep -q 'wait=300s' <<<"$(run)"

# ── 2026-12-31 (Sen 17:05): Claude Code 2.1.358 draws the API error block with "∷", not "●". The fixture is the
# real text of a worker pane at the 12:46 wall; with only "●" accepted no pane was ever walled (CHECK "0 walled"
# through a 3 h wall, no resume line on any host since 12-29).
cp "$ROOT/tests/fixtures/error-glyph-1231-pane.txt" "$T/pane"
quota '"live_seats":0,' "$(seat claude active 0.98 0.95)"
out=$(run)
t "a '∷ API Error' block is a wall (Claude Code 2.1.358)" grep -q 'wait=5280s' <<<"$out"
t "a '∷' wall with live_seats 0 holds" grep -q 'serves=False' <<<"$out"
# the '∷' block must still be the LATEST block: a later '●' block means the turn went on, no wall
printf '%s\n' '∷ API Error: Request rejected (429) · No account can serve this request for claude-opus-5-5: all 8 accounts are at their quota or rate limit. Quota resets in 1h 28m.' '' '● Background command "x" completed (exit code 0)' '' '────────' '❯ ' '────────' > "$T/pane"
t "a '∷' wall followed by a later '●' block is not a wall" bash -c '! grep -q "wait=" <<<"$1"' _ "$(run)"
# a quote of the notice inside another block (a report) is not a wall, whatever the glyph
printf '%s\n' '● The lane showed: ∷ API Error: Request rejected (429) · all 8 accounts are at their quota or rate limit. Quota resets in 1h.' '' '────────' '❯ ' '────────' > "$T/pane"
t "a quoted '∷ API Error' inside a '●' block is not a wall" bash -c '! grep -q "wait=" <<<"$1"' _ "$(run)"
# a report that pastes the notice on its OWN indented line inside a block: a real bullet starts at column 0
printf '%s\n' '● The lane showed:' '  ∷ API Error: Request rejected (429) · all 8 accounts are at their quota or rate limit. Quota resets in 1h.' '' '────────' '❯ ' '────────' > "$T/pane"
t "an indented '∷ API Error' line inside a '●' block is not a wall" bash -c '! grep -q "wait=" <<<"$1"' _ "$(run)"
printf '%s\n' '● The lane showed:' '  ● API Error: Request rejected (429) · all 8 accounts are at their quota or rate limit. Quota resets in 1h.' '' '────────' '❯ ' '────────' > "$T/pane"
t "an indented '● API Error' line inside a '●' block is not a wall" bash -c '! grep -q "wait=" <<<"$1"' _ "$(run)"

# ── 2026-11-21 (Sen, row 55bd0a23): the CHECK line names the walled panes; a lane host runs this itself ─────────
# Fixture names are fx-…, never a real tmux session's name: nothing here may ever reach a live lane's pane.
# Real (not --dry-run) runs over FIXTURE panes: every decision is taken, the state and the line are written, and a
# fixture is never typed into. State, log and line go to temp dirs through the script's seams.
S="$T/state"; C="$T/checks"; mkdir -p "$S" "$C"
WALL='● API Error: Server is temporarily limiting requests (not your usage limit) · No account can serve this request for claude-mythos-5-1: all 7 accounts are at their quota or rate limit.'
mk() {  # mk <name> <reset text> <box line> [extra line before the box]
  printf '%s\n' '● Working on it' '' "$WALL $2" '' ${4:+"$4"} '────────' "$3" '────────' > "$T/$1"
}
live() {  # live <fixture names…>   (env H = host name, default familiar)
  local fx=(); for f in "$@"; do fx+=("$T/$f"); done
  QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST="${H:-familiar}" \
    python3 -I "$QR" --fixture "${fx[@]}" > "$T/out" 2>&1
}
line() { cat "$C/${1:-quota-resume}.line" 2>/dev/null; }
seed() {  # make every wall in the state file 2 hours old, so its reset has passed
  python3 -I -c 'import json, sys, time, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f)); [v.__setitem__("first", time.time() - 7200) for v in d.values() if isinstance(v, dict)]; json.dump(d, open(f, "w"))' "$S"
}
fresh_state() { rm -f "$S"/quota_resume_state.*.json "$S"/quota_resume.*.log "$C"/*.line; }
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"

printf '%s\n' '● All done.' '' '────────' '❯ ' '────────' > "$T/calm"
fresh_state; live calm
t "no walled pane: ok, the count of panes read, exactly three segments" bash -c '[ "$1" = "CHECK quota-resume ok · 1 panes read, 0 walled · every 2 min, owner Sen" ]' _ "$(line)"
H=serialhub live calm
t "off familiar the line carries the host (quota-resume-serialhub)" grep -q '^CHECK quota-resume-serialhub ok · 1 panes read, 0 walled' <<<"$(line quota-resume-serialhub)"

mk fx-luna 'Quota resets in 5m.' '❯ '; echo rec-luna > "$T/fx-luna.turn"   # a transcript mark: these checks are not about the no-transcript note (W7 fix 2)
fresh_state; live calm fx-luna
t "a wall still inside its reset: warn, the pane NAMED, and how long it waits" grep -qE '^CHECK quota-resume warn · 2 panes read, 1 walled: fx-luna \(waits [0-9]+ s for the reset\) · every 2 min, owner Sen$' <<<"$(line)"
seed; live calm fx-luna
t "reset passed and a seat serves: resumed, named in the line" grep -q '1 walled: fx-luna (resumed) · ' <<<"$(line)"
t "…a fixture is never typed into: the log says what it would have done" grep -q 'would resume fx-luna (a fixture is never typed into)' "$S"/quota_resume.*.log
live calm fx-luna
t "the same notice a run later: said so, not resumed twice" bash -c 'grep -q "fx-luna (resumed once already, still on the same turn)" <<<"$1" && [ "$(grep -c "would resume" "$2"/quota_resume.*.log)" = 1 ]' _ "$(line)" "$S"

quota '"live_seats":0,' "$(seat claude active 0.99 1)"
fresh_state; live fx-luna; seed; live fx-luna
t "reset passed but NO seat can serve: held, named, not marked resumed" bash -c 'grep -q "fx-luna (no seat can serve)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
live fx-luna
t "…and it is resumed on the run after a seat is back" grep -q 'fx-luna (resumed)' <<<"$(line)"

# 2027-01-01 (Flow 3b0933ff): two lanes sat on a 429 wall for 5 min and nothing on disk showed whether this script had
# seen it. The hold wrote nothing to the log (only the CHECK line, replaced every run). Now a hold's START is one log
# line (pane, the error's own words, serves, the wait, the local resume time), then nothing until the hold ends or the
# wall's key changes; a wall that leaves the screen before this script resumed it gets one closing line.
LOGF() { cat "$S"/quota_resume.*.log 2>/dev/null; }
quota '"live_seats":0,' "$(seat claude active 0.99 1)"
printf '%s\n' '● Working on it' '' '∷ API Error: Request rejected (429) · No account can serve this request for claude-opus-5-5: all 8 accounts are at their quota or rate limit. Quota resets in 4m.' '' '────────' '❯ ' '────────' > "$T/fx-429"
echo rec-429 > "$T/fx-429.turn"
fresh_state; live fx-429
t "hold log: a wall's first sighting writes one line: the pane, the 429 block, serves, the wait, the resume time" \
  grep -qE '^[0-9-]{10} [0-9:]{8} wall seen fx-429: Request rejected \(429\); serves=False; holds 270s, resume at [0-9]{2}:[0-9]{2}:[0-9]{2} \(sooner once a seat serves\)$' <<<"$(LOGF)"
live fx-429; live fx-429
t "hold log: the same wall on two more runs writes no more lines" bash -c '[ "$(grep -c "fx-429" <<<"$1")" = 1 ]' _ "$(LOGF)"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
live fx-429
t "hold log: serves turning True inside the hold writes no line either (the key is the same)" bash -c '[ "$(grep -c "fx-429" <<<"$1")" = 1 ]' _ "$(LOGF)"
sed -i 's/Quota resets in 4m\./Quota resets in 9m./' "$T/fx-429"; echo rec-429b > "$T/fx-429.turn"
live fx-429
t "hold log: a new wall on the pane (the key changed) closes the old hold and opens a new one" \
  bash -c 'grep -q "^.\{20\}wall gone fx-429: hold ended before its resume at [0-9:]\{8\}, after [0-9]\+s, no key sent by this script (resumed by someone else, the turn went on, or the pane changed)$" <<<"$1" && [ "$(grep -c "wall seen fx-429: Request rejected (429); serves=True; holds 570s" <<<"$1")" = 1 ]' _ "$(LOGF)"
printf '%s\n' '● Carry on, resumed by hand.' '' '────────' '❯ ' '────────' > "$T/fx-429"
live fx-429
t "hold log: the wall gone before its resume time (someone else resumed it): one closing line" bash -c '[ "$(grep -c "wall gone fx-429" <<<"$1")" = 2 ]' _ "$(LOGF)"
live fx-429
t "hold log: nothing more once it is closed" bash -c '[ "$(grep -c "fx-429" <<<"$1")" = 4 ]' _ "$(LOGF)"
fresh_state; live fx-luna; seed; live fx-luna
printf '%s\n' '● Carried on.' '' '────────' '❯ ' '────────' > "$T/fx-luna"; live fx-luna
t "hold log: a hold this script resumed gets no 'wall gone' line when the wall leaves" bash -c 'grep -q "would resume fx-luna" <<<"$1" && grep -q "wall seen fx-luna" <<<"$1" && ! grep -q "wall gone fx-luna" <<<"$1"' _ "$(LOGF)"
mk fx-luna 'Quota resets in 5m.' '❯ '; echo rec-luna > "$T/fx-luna.turn"

# 2026-12-12 (Sen 2026-12-11 20:05; mirrors plan 030f094, FRICTION 267): a quota that cannot be READ is a connection
# fault, not a usage wall. It still holds (doubt holds), but the CHECK line and the lead must not read it as "no seat
# can serve". The seam raises here (the file is gone, then it is not JSON); a real 0-seat quota keeps its own words.
mv "$T/q.json" "$T/q.keep"
fresh_state; live fx-luna; seed; live fx-luna
t "quota unreadable (no file): held, and the line says TeamClaude is not answering, a connection fault" bash -c 'grep -qF "fx-luna (TeamClaude not answering (FileNotFoundError): a connection fault, not a usage limit)" <<<"$1" && ! grep -q "no seat can serve" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf 'not json' > "$T/q.json"
fresh_state; live fx-luna; seed; live fx-luna
t "quota unreadable (not JSON): held, the same connection-fault words with the exception type" bash -c 'grep -qF "fx-luna (TeamClaude not answering (JSONDecodeError): a connection fault, not a usage limit)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf '[]' > "$T/q.json"
fresh_state; live fx-luna; seed; live fx-luna
t "quota read but not an object: held, 'quota answer not understood (the answer is not an object)', never a wall" bash -c 'grep -qF "fx-luna (TeamClaude quota answer not understood (the answer is not an object): not a usage limit)" <<<"$1" && ! grep -q "no seat can serve" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf '{"accounts":5}' > "$T/q.json"
fresh_state; live fx-luna; seed; live fx-luna
t "quota read, no live_seats and accounts not a list: held, the field named (accounts)" bash -c 'grep -qF "fx-luna (TeamClaude quota answer not understood (accounts): not a usage limit)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
mv "$T/q.keep" "$T/q.json"
quota '"live_seats":0,' "$(seat claude active 0.99 1)"
fresh_state; live fx-luna; seed; live fx-luna
t "control: a REAL 0-seat quota still reads no seat can serve, never the connection-fault words" bash -c 'grep -q "fx-luna (no seat can serve)" <<<"$1" && ! grep -q "TeamClaude not answering" <<<"$1"' _ "$(line)"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"

mk fx-roam 'Quota resets in 5m.' '❯ half a sentence someone typed'
fresh_state; live fx-roam; seed; live fx-roam
t "typed text in the box: never resumed, and the line says why (the case that sat unseen)" bash -c 'grep -q "1 walled: fx-roam (typed text in its box)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
mk fx-ghost 'Quota resets in 5m.' "$(printf '❯ \033[2mResend your message to try again\033[0m')"
fresh_state; live fx-ghost; seed; live fx-ghost
t "a FAINT placeholder in the box is not typed text: the pane is resumed" grep -q 'fx-ghost (resumed)' <<<"$(line)"
mk fx-dialog 'Quota resets in 5m.' '❯ ' 'Do you want to proceed?'
fresh_state; live fx-dialog; seed; live fx-dialog
t "a dialog on a walled pane: not touched, named with the reason" bash -c 'grep -q "fx-dialog (a dialog is open)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' '────────' '❯ ' '────────' > "$T/busy"
fresh_state; live busy
t "a spinner line in the transcript BODY (above the box) does not unwall the pane: walled, named, not typed into" bash -c 'grep -q "1 walled: busy (a working marker is on screen above the input box: not typed into)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' 'Do you want to proceed?' '────────' '❯ ' '────────' > "$T/busydialog"
fresh_state; live busydialog
t "…also with a dialog open: still walled and named for the marker" grep -q '1 walled: busydialog (a working marker is on screen above the input box' <<<"$(line)"
for i in 1 2 3 4 5 6 7 8 9 10; do mk "fx-lane$i" 'Quota resets in 5m.' '❯ '; done
fresh_state; live fx-lane1 fx-lane2 fx-lane3 fx-lane4 fx-lane5 fx-lane6 fx-lane7 fx-lane8 fx-lane9 fx-lane10
t "nothing was written beside the script (state and log go to the state dir)" bash -c '[ -z "$(ls "$1"/quota_resume_state.* "$1"/quota_resume.*.log 2>/dev/null)" ]' _ "$(dirname "$QR")"

# the REAL path, against a stub tmux: the line names the SESSION, the keys go to the PANE
mkdir -p "$T/bin"; mk realpane 'Quota resets in 5m.' '❯ '
cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -S ]; then echo "\$2" >> "$T/sock.log"; shift 2; else echo "NO-SOCKET \$*" >> "$T/sock.log"; fi
echo "tmux \$*" >> "$T/tmux.log"
case "\$*" in
  list-panes*) [ -e "$T/tmux-mode" ] && { cat "$T/tmux-mode" >&2; exit 1; }; printf '%%7 4242 morpheus-topology claude\n%%9 4243 scratch bash\n' ;;
  "capture-pane -e -p -t %7") cat "$T/realpane" ;;
  "capture-pane -e -p -t %9") printf 'jp@host:~\$ \n' ;;
esac
EOF
chmod +x "$T/bin/tmux"
real() { PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub python3 -I "$QR" > "$T/out" 2>&1; }
fresh_state; : > "$T/tmux.log"; real
t "real path, first sighting: nothing typed, the SESSION named" bash -c 'grep -q "2 panes read, 1 walled: morpheus-topology (waits" <<<"$1" && ! grep -q "send-keys" "$2"' _ "$(line quota-resume-serialhub)" "$T/tmux.log"
seed; real
t "real path, reset passed: 'continue' is typed into that pane and Enter pressed" bash -c 'grep -qF "tmux send-keys -t %7 -l continue (jp-ab auto-resume after quota reset)" "$1" && grep -qxF "tmux send-keys -t %7 Enter" "$1" && ! grep -q "send-keys -t %9" "$1"' _ "$T/tmux.log"
t "…and the line says resumed" grep -q 'morpheus-topology (resumed)' <<<"$(line quota-resume-serialhub)"
echo "protocol version mismatch (client 8, server 7)" > "$T/tmux-mode"; fresh_state; real
t "tmux cannot be read: fail, with the reason, never an ok" grep -q '^CHECK quota-resume-serialhub fail · tmux cannot be read (protocol version mismatch' <<<"$(line quota-resume-serialhub)"
rm -f "$T/tmux-mode"
t "the unit runs this script from the repo checkout" grep -qx 'ExecStart=/usr/bin/python3 %h/Projects/dreamteam/scripts/quota_resume.py' "$ROOT/systemd/quota-resume.service"

# ── the failover turn (measured 2026-11-23: 19 in six days on serialhub; each "pane hung" report matches one) ───
FO='● ⚠ FAILOVER: local qwen36-coder served this turn; no tools ran; treat as unavailable'
fo() {  # fo <name> <a line of the small model's answer> <box line>
  printf '%s\n' '● Working on it' '' "$FO" '' "  $2" '' '────────' "$3" '────────' > "$T/$1"
}
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
fo fx-fo 'I cannot run tools.' '❯ '
fresh_state; live fx-fo
t "a failover-served turn is a stall: warn, named, a short wait (not the 300 s default)" bash -c '[[ "$1" =~ 1\ walled:\ fx-fo\ \(failover\ turn,\ waits\ ([0-9]+)\ s\) ]] && [ "${BASH_REMATCH[1]}" -le 150 ]' _ "$(line)"
seed; live fx-fo
t "…after the wait, with a seat serving: resumed, and the log says after what" bash -c 'grep -q "fx-fo (failover turn, resumed)" <<<"$1" && grep -q "after a failover turn" "$2"/quota_resume.*.log' _ "$(line)" "$S"
quota '"live_seats":0,' "$(seat claude active 0.99 1)"
fresh_state; live fx-fo; seed; live fx-fo
t "…with no seat serving: held (the proxy would only fail over again)" grep -q 'fx-fo (failover turn, no seat can serve)' <<<"$(line)"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
fo fx-fotyped 'I cannot run tools.' '❯ a half-typed order'
fresh_state; live fx-fotyped; seed; live fx-fotyped
t "…with typed text in the box: never typed over, said so" bash -c 'grep -q "fx-fotyped (failover turn, typed text in its box)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
fresh_state
for n in 1 2 3; do fo fx-fo "answer number $n" '❯ '; live fx-fo; seed; live fx-fo; done
t "three failover turns in an hour on one pane are each resumed" bash -c '[ "$(grep -c "would resume fx-fo" "$1"/quota_resume.*.log)" = 3 ]' _ "$S"
fo fx-fo 'answer number 4' '❯ '; live fx-fo; seed; live fx-fo
t "…the fourth is HELD: a proxy that keeps failing over is not fed forever" bash -c 'grep -q "fx-fo (failover turn, 3 resumes already this hour: held)" <<<"$1" && [ "$(grep -c "would resume fx-fo" "$2"/quota_resume.*.log)" = 3 ]' _ "$(line)" "$S"
printf '%s\n' '● Working on it' '' '● I saw the mark ⚠ FAILOVER: local qwen36-coder served this turn in another pane.' '' '────────' '❯ ' '────────' > "$T/fx-quote"
fresh_state; live fx-quote
t "a pane that only QUOTES the mark mid-sentence is not stalled" grep -q '1 panes read, 0 walled' <<<"$(line)"
printf '%s\n' '● Working on it' '' "$FO" '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' '────────' '❯ ' '────────' > "$T/fx-fobusy"
fresh_state; live fx-fobusy
t "a failover mark with a spinner line in the body after it: walled and named, never silently unwalled" grep -q '1 walled: fx-fobusy (failover turn, a working marker is on screen above the input box' <<<"$(line)"
fo realpane 'I cannot run tools.' '❯ '
fresh_state; : > "$T/tmux.log"; real; seed; real
t "real path: the failover message is what gets typed, into that pane" bash -c 'grep -qF "tmux send-keys -t %7 -l continue (auto-resume: your last turn was served by the local failover model" "$1" && grep -qxF "tmux send-keys -t %7 Enter" "$1"' _ "$T/tmux.log"

# ── xreview #283 round 1 (Sen 2026-11-23) ───────────────────────────────────────────────────────────────────
# A stub tmux with modes: `capture-pane` of %7 answers the first file on its first call and the second file after
# (a pane that CHANGED between the first look and the send); `send-keys` can be made to refuse one kind of key.
cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -S ]; then echo "\$2" >> "$T/sock.log"; shift 2; else echo "NO-SOCKET \$*" >> "$T/sock.log"; fi
echo "tmux \$*" >> "$T/tmux.log"
case "\$*" in
  list-panes*) [ -e "$T/tmux-mode" ] && { cat "$T/tmux-mode" >&2; exit 1; }; printf '%%7 4242 morpheus-topology claude\n%%9 4243 scratch bash\n' ;;
  "capture-pane -e -p -t %7") n=\$(( \$(cat "$T/cap.count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/cap.count"
     if [ "\$n" -ge 2 ] && [ -e "$T/append-on-second" ]; then cat "$T/append-on-second" >> "\$(cat "$T/append-to")"; fi
     if [ "\$n" -ge 2 ] && [ -e "$T/realpane.second" ]; then cat "$T/realpane.second"; else cat "$T/realpane"; fi ;;
  "capture-pane -e -p -t %9") printf 'jp@host:~\$ \n' ;;
  "send-keys -t %7 C-u") [ "\$(cat "$T/tmux-fail" 2>/dev/null)" != cu ] ;;
  "send-keys -t %7 -l "*) [ "\$(cat "$T/tmux-fail" 2>/dev/null)" != text ] ;;
  "send-keys -t %7 Enter") [ "\$(cat "$T/tmux-fail" 2>/dev/null)" != enter ] ;;
esac
EOF
chmod +x "$T/bin/tmux"
mkdir -p "$T/noclaude"
real() { PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub QUOTA_RESUME_PROC="${PROCFIX:-$T/noclaude}" python3 -I "$QR" > "$T/out" 2>&1; }
age() {  # make every recorded stall <seconds> old
  python3 -I -c 'import json, sys, time, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f))
    for v in d.values():
        if isinstance(v, dict):
            v["first"] = time.time() - float(sys.argv[2])
            if v.get("done_at"): v["done_at"] = time.time() - float(sys.argv[2])
    json.dump(d, open(f, "w"))' "$S" "$1"
}
start() { fresh_state; rm -f "$T/cap.count" "$T/realpane.second" "$T/tmux-fail"; : > "$T/tmux.log"; real; age 7200; rm -f "$T/cap.count"; : > "$T/tmux.log"; }
sent() { grep -c '^tmux send-keys' "$T/tmux.log" || true; }
L() { line quota-resume-serialhub; }
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
mk realpane 'Quota resets in 5m.' '❯ '

# (1) the pane is captured AGAIN right before the send; a pane that changed meanwhile gets no key
start; mk realpane.second 'Quota resets in 5m.' '❯ words someone typed just now'; real
t "a pane that gained TYPED TEXT between the first look and the send gets NO key" bash -c '[ "$1" = 0 ] && grep -q "morpheus-topology (changed while being looked at" <<<"$2"' _ "$(sent)" "$(L)"
t "…and it was looked at twice (the second capture is the one right before the send)" bash -c '[ "$(grep -c "capture-pane -e -p -t %7" "$1")" = 2 ]' _ "$T/tmux.log"
start; printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' '────────' '❯ ' '────────' > "$T/realpane.second"; real
t "a pane that started WORKING meanwhile gets no key" bash -c '[ "$1" = 0 ]' _ "$(sent)"
# the dialog is drawn BELOW the box, so the stalled block itself reads exactly as before: only the dialog check sees it
start; printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '' '────────' '❯ ' '────────' ' Do you want to proceed?' '   1. Yes   2. No' > "$T/realpane.second"; real
t "a pane where a DIALOG opened meanwhile (the stalled block unchanged) gets no key" bash -c '[ "$1" = 0 ]' _ "$(sent)"
start; printf '%s\n' '● Working on it' '' '● All done, tests pass.' '' '────────' '❯ ' '────────' > "$T/realpane.second"; real
t "a pane whose stall is GONE meanwhile (idle, empty box, another block) gets no key" bash -c '[ "$1" = 0 ] && grep -q "changed while being looked at" <<<"$2"' _ "$(sent)" "$(L)"
start; real
order() { awk '/capture-pane -e -p -t %7/ {c=NR} /send-keys -t %7 C-u/ {u=NR} /send-keys -t %7 -l continue \(jp-ab auto-resume/ {x=NR} /send-keys -t %7 Enter/ {e=NR} END {exit !(c && u && x && e && c < u && u < x && x < e)}' "$T/tmux.log"; }
t "an unchanged pane: the second capture, then Ctrl-U, the text, Enter, in that order, and nothing else" bash -c '[ "$1" = 3 ]' _ "$(sent)"
t "…in exactly that order" order

# (2) no seat: the pane is not touched at all
quota '"live_seats":0,' "$(seat claude active 0.99 1)"; start; real
t "no seat can serve: ZERO send-keys calls (not even the clearing key), and no second capture" bash -c '[ "$1" = 0 ] && [ "$(grep -c "capture-pane -e -p -t %7" "$2")" = 1 ] && grep -q "morpheus-topology (no seat can serve)" <<<"$3"' _ "$(sent)" "$T/tmux.log" "$(L)"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"

# (3) a key tmux refuses stops the sequence, is reported, and is not a resume
start; echo text > "$T/tmux-fail"; real
t "the text refused: no Enter is sent, the line says so, nothing is recorded as resumed" bash -c '! grep -q "send-keys -t %7 Enter" "$1" && grep -q "^CHECK quota-resume-serialhub fail · .*morpheus-topology (send failed (the text was refused: nothing sent))" <<<"$2" && ! grep -q "resumed %7" "$3"/quota_resume.*.log' _ "$T/tmux.log" "$(L)" "$S"
rm -f "$T/tmux-fail" "$T/cap.count"; : > "$T/tmux.log"; real
t "…and the next run tries again (a failed send is not 'done'), and the line is back to warn" bash -c 'grep -q "^CHECK quota-resume-serialhub warn · .*morpheus-topology (resumed)" <<<"$1"' _ "$(L)"
start; echo enter > "$T/tmux-fail"; real
t "Enter refused: reported as typed-but-not-sent, not as resumed" bash -c 'grep -q "^CHECK quota-resume-serialhub fail · .*send failed (the text is typed but Enter was refused: it sits in the box)" <<<"$1" && ! grep -q "resumed %7" "$2"/quota_resume.*.log' _ "$(L)" "$S"
start; echo cu > "$T/tmux-fail"; real
t "the clearing key refused: nothing else is sent" bash -c '[ "$1" = 1 ] && grep -q "^CHECK quota-resume-serialhub fail · .*the clearing key was refused: nothing typed" <<<"$2"' _ "$(sent)" "$(L)"
fo realpane 'I cannot run tools.' '❯ '; start; echo enter > "$T/tmux-fail"; real; rm -f "$T/tmux-fail"
t "a failed send does not use up the hourly allowance" bash -c '! grep -q "_failover\|_resume" "$1"/quota_resume_state.*.json' _ "$S"
mk realpane 'Quota resets in 5m.' '❯ '

# (5) every walled pane is named
fresh_state; live fx-lane1 fx-lane2 fx-lane3 fx-lane4 fx-lane5 fx-lane6 fx-lane7 fx-lane8 fx-lane9 fx-lane10
t "ten walled panes: ALL TEN are named with their reason, in one line of three segments" bash -c 'for i in 1 2 3 4 5 6 7 8 9 10; do grep -q "fx-lane$i (waits [0-9]* s for the reset)" <<<"$1" || exit 1; done; ! grep -q "more" <<<"$1" && [ "$(grep -o " · " <<<"$1" | wc -l)" = 2 ]' _ "$(line)"

# (6) the failover wait is 120 s exactly; the 30 s of grace is the quota notice's
fo fx-fo 'I cannot run tools.' '❯ '
fresh_state; live fx-fo; age 119; live fx-fo
t "a failover turn 119 s old still waits" grep -qE 'fx-fo \(failover turn, waits [01] s\)' <<<"$(line)"
age 121; live fx-fo
t "…and is resumed at 121 s (120, not 150)" grep -q 'fx-fo (failover turn, resumed)' <<<"$(line)"
mk fx-q 'resets in 42s' '❯ '
fresh_state; live fx-q; age 71; live fx-q
t "a quota notice naming 42 s still waits at 71 s (42 + 30 of grace)" grep -qE 'fx-q \(waits [01] s for the reset\)' <<<"$(line)"
age 73; live fx-q
t "…and is resumed at 73 s" grep -q 'fx-q (resumed)' <<<"$(line)"

# (4) the timer on a lane host: the user's own manager, the user's own tmux server, and a line when that is wrong
echo "no server running on /tmp/tmux-1000/default" > "$T/tmux-mode"; fresh_state; real
t "no tmux server and no claude process of this user: ok, 0 panes (a host without lanes)" grep -q '^CHECK quota-resume-serialhub ok · 0 panes read, 0 walled' <<<"$(L)"
mkdir -p "$T/withclaude/4242"; echo claude > "$T/withclaude/4242/comm"
fresh_state; PROCFIX="$T/withclaude" real
t "no tmux server but claude processes of this user RUN: warn, wrong user or socket (never a silent 0 panes)" grep -q '^CHECK quota-resume-serialhub warn · no tmux server for this user at /tmp/tmux-[0-9]*/default, yet claude processes run here' <<<"$(L)"
rm -f "$T/tmux-mode"
t "the units are plain USER units: no User=, no socket setting, started by the user's timers.target" bash -c '! grep -qE "^(User|Group|Environment=.*TMUX)" "$1/systemd/quota-resume.service" "$1/systemd/quota-resume.timer" && grep -qx "WantedBy=timers.target" "$1/systemd/quota-resume.timer" && grep -q "^OnUnitActiveSec=2min" "$1/systemd/quota-resume.timer"' _ "$ROOT"
CTL="$ROOT/scripts/quota-resume-ctl.sh"; mkdir -p "$T/sbin"
# systemctl: logs; `show … Environment` answers what the manager would: a file, else what a drop-in in the test's
# config dir sets, else nothing; everything else succeeds unless sc-fail exists
cat > "$T/sbin/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$T/sc.log"
case "\$*" in
  "--user show quota-resume.service -p Environment --value")
    [ -e "$T/ctl-show-fail" ] && exit 1
    if [ -e "$T/ctl-env" ]; then cat "$T/ctl-env"; else sed -n 's/^Environment=//p' "$T/xdg/systemd/user/quota-resume.service.d/"*.conf 2>/dev/null | tail -1; fi; exit 0 ;;
esac
[ ! -e "$T/sc-fail" ]
EOF
chmod +x "$T/sbin/systemctl"
# the ctl's view of tmux (this shell) and of the user manager (systemd-run): each answers from a file
cat > "$T/sbin/tmux" <<EOF
#!/usr/bin/env bash
echo "tmux \$*" >> "$T/ctl-tmux.log"
case "\$*" in
  "display-message -p #{socket_path}") [ -s "$T/ctl-display" ] && cat "$T/ctl-display" || exit 1 ;;
  "-S "*" list-panes -a -F #{pane_id}") [ -e "$T/ctl-here" ] && cat "$T/ctl-here" || { echo "no server running on \$2" >&2; exit 1; } ;;
esac
EOF
cat > "$T/sbin/systemd-run" <<EOF
#!/usr/bin/env bash
echo "systemd-run \$*" >> "$T/sc.log"
# what the manager-side probe prints: the panes (ctl-mgr), then its last line, unless ctl-mgr-probe says otherwise:
#   none = the probe never ran (no last line)    <number> = it ran and tmux exited with that status
[ -e "$T/ctl-mgr" ] && cat "$T/ctl-mgr"
case "\$(cat "$T/ctl-mgr-probe" 2>/dev/null)" in
  none) exit 1 ;;
  "") echo "probe-ran rc=\$([ -e "$T/ctl-mgr" ] && echo 0 || echo 1)" ;;
  *) echo "probe-ran rc=\$(cat "$T/ctl-mgr-probe")" ;;
esac
EOF
chmod +x "$T/sbin/tmux" "$T/sbin/systemd-run"
: > "$T/sc.log"; XDG_CONFIG_HOME="$T/xdg" TMUX= QUOTA_RESUME_TMUX_SOCKET= PATH="$T/sbin:$PATH" bash "$CTL" install > "$T/out" 2>&1; rc=$?
t "quota-resume-ctl install: links both units into the user manager and enables the timer" bash -c '[ "$1" = 0 ] && grep -qxF "systemctl --user link $2/systemd/quota-resume.service $2/systemd/quota-resume.timer" "$3" && grep -qxF "systemctl --user enable --now quota-resume.timer" "$3" && ! grep -v -- "--user" "$3" | grep -q .' _ "$rc" "$ROOT" "$T/sc.log"
: > "$T/sc.log"; QUOTA_RESUME_CTL_UID=0 XDG_CONFIG_HOME="$T/xdg" TMUX= QUOTA_RESUME_TMUX_SOCKET= PATH="$T/sbin:$PATH" bash "$CTL" install > "$T/out" 2>&1; rc=$?
t "…refused as root (the timer must run as the lanes' user), nothing done" bash -c '[ "$1" = 2 ] && [ ! -s "$2" ]' _ "$rc" "$T/sc.log"
touch "$T/sc-fail"; XDG_CONFIG_HOME="$T/xdg" TMUX= QUOTA_RESUME_TMUX_SOCKET= PATH="$T/sbin:$PATH" bash "$CTL" install > /dev/null 2>&1; rc=$?; rm -f "$T/sc-fail"
t "…a systemctl step that fails is exit 1" [ "$rc" = 1 ]
: > "$T/sc.log"; XDG_CONFIG_HOME="$T/xdg" TMUX= QUOTA_RESUME_TMUX_SOCKET= PATH="$T/sbin:$PATH" bash "$CTL" uninstall > /dev/null 2>&1
t "quota-resume-ctl uninstall disables the timer" grep -qxF "systemctl --user disable --now quota-resume.timer" "$T/sc.log"
bash "$CTL" bogus > /dev/null 2>&1; t "an unknown verb is exit 22" [ "$?" = 22 ]


# ── xreview #283 round 2 (Sen 2026-11-24), final ────────────────────────────────────────────────────────────
DEF="/tmp/tmux-$(id -u)/default"
# (1) a working marker BELOW the input box (where Claude Code draws its footer) is work; one ABOVE the stall is
#     not judged and not typed into
printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '' '────────' '❯ ' '────────' '  esc to interrupt' > "$T/fx-footer"
fresh_state; live fx-footer; seed; live fx-footer
t "'esc to interrupt' BELOW the box: the agent works, the pane is not walled and gets nothing" bash -c 'grep -q "1 panes read, 0 walled" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf '%s\n' '● Working on it' '' "$FO" '' '  I cannot run tools.' '' '────────' '❯ ' '────────' '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' > "$T/fx-footer2"
fresh_state; live fx-footer2; seed; live fx-footer2
t "a spinner BELOW the box on a failover turn: not walled, nothing typed" bash -c 'grep -q "1 panes read, 0 walled" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
mk realpane 'Quota resets in 5m.' '❯ '
start; printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '' '────────' '❯ ' '────────' '  esc to interrupt' > "$T/realpane.second"; real
t "RE-CAPTURE: 'esc to interrupt' appeared below the box meanwhile (block and box unchanged): NO key" bash -c '[ "$1" = 0 ]' _ "$(sent)"
start; printf '%s\n' '● Working on it' '' "$WALL Quota resets in 5m." '' '────────' '❯ ' '────────' '✻ Pondering… (12s · ↓ 1.2k tokens)' > "$T/realpane.second"; real
t "RE-CAPTURE: a spinner appeared below the box meanwhile: NO key" bash -c '[ "$1" = 0 ]' _ "$(sent)"
# the second capture differs from the first ONLY above the previous output block: same stall, same turn, empty box
start; printf '%s\n' '  esc to interrupt' '● Working on it' '' "$WALL Quota resets in 5m." '' '────────' '❯ ' '────────' > "$T/realpane.second"; real
t "RE-CAPTURE: a working marker now stands ABOVE the stall (same stall block, same turn, empty box): NO key" bash -c '[ "$1" = 0 ] && grep -q "changed while being looked at" <<<"$2"' _ "$(sent)" "$(L)"
printf '%s\n' '● Earlier output' '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' '' "$WALL Quota resets in 5m." '' '────────' '❯ ' '────────' > "$T/fx-above"
fresh_state; live fx-above; seed; live fx-above
t "a working marker ABOVE the stall (history or a quote, not judged): never typed into, and NAMED with that reason" bash -c 'grep -q "1 walled: fx-above (a working marker is on screen above the input box: not typed into)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"

# RULING 7139681565 item 2: a QUOTED "esc to interrupt" inside the stall's own answer (the transcript body) must not
# unwall the pane: before, it read as work and the pane vanished from the line as "0 walled"
printf '%s\n' '● Working on it' '' "$FO" '' '  The footer says "esc to interrupt" while a turn runs; I cannot run tools.' '' '────────' '❯ ' '────────' > "$T/fx-quoted"
fresh_state; live fx-quoted; seed; live fx-quoted
t "a QUOTED 'esc to interrupt' in the body of the stalled answer: the pane stays WALLED and NAMED, and gets no key" bash -c 'grep -q "1 panes read, 1 walled: fx-quoted (failover turn, a working marker is on screen above the input box: not typed into)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
printf '%s\n' '● Working on it' '' "$FO" '' '  I cannot run tools.' '' '────────' '❯ ' '────────' '  claude-fable-5-2 · ctx 41% · esc to interrupt' > "$T/fx-foot"
fresh_state; live fx-foot; seed; live fx-foot
t "the same marker in the FOOTER line (below the box, with the model and ctx fields): the agent works, not walled" grep -q '1 panes read, 0 walled' <<<"$(line)"

# (2) RULING fix 1: a turn is identified by a DURABLE element, the id of the transcript's last assistant record,
#     not by anything on the screen. The screen below is byte-identical in every step: the stall block and an
#     empty box, nothing else (our stamped message has scrolled away).
resumes() { grep -c "would resume fx-turn" "$S"/quota_resume.*.log 2>/dev/null || true; }
fresh_state; fo fx-turn 'I cannot run tools.' '❯ '; scr=$(sha256sum < "$T/fx-turn"); echo "rec-0001" > "$T/fx-turn.turn"
live fx-turn; age 121; live fx-turn
t "turn 1 (transcript record rec-0001): resumed" bash -c 'grep -q "fx-turn (failover turn, resumed)" <<<"$1" && [ "$2" = 1 ]' _ "$(line)" "$(resumes)"
age 7200; live fx-turn
t "the SAME record id two hours later: still that turn, resumed once already, never typed into again (no clock re-arms a known turn)" bash -c 'grep -q "fx-turn (failover turn, resumed once already, still on the same turn)" <<<"$1" && [ "$2" = 1 ]' _ "$(line)" "$(resumes)"
echo "rec-0002" > "$T/fx-turn.turn"; live fx-turn
t "a NEW record id, the screen byte-identical (the resume message scrolled off): a NEW turn, it waits" bash -c 'grep -qE "fx-turn \(failover turn, waits [0-9]+ s\)" <<<"$1" && [ "$(sha256sum < "$3")" = "$2" ]' _ "$(line)" "$scr" "$T/fx-turn"
age 121; live fx-turn
t "…and is resumed after its own 120 s (2 resumes)" bash -c 'grep -q "fx-turn (failover turn, resumed)" <<<"$1" && [ "$2" = 2 ]' _ "$(line)" "$(resumes)"
echo "rec-0003" > "$T/fx-turn.turn"; live fx-turn; age 121; live fx-turn
t "a third identical answer, another record id: resumed (3 resumes)" bash -c '[ "$1" = 3 ]' _ "$(resumes)"
echo "rec-0004" > "$T/fx-turn.turn"; live fx-turn; age 121; live fx-turn
t "the fourth reaches the hourly allowance and is HELD there (identical turns are counted, not lost)" bash -c 'grep -q "fx-turn (failover turn, 3 resumes already this hour: held)" <<<"$1" && [ "$2" = 3 ]' _ "$(line)" "$(resumes)"
t "with a transcript, the line carries no fallback note" bash -c '! grep -q "no transcript found" <<<"$1"' _ "$(line)"
# no transcript to read (no sidecar): time tells the turns apart, and the line says so; never held for ever
rm -f "$T/fx-turn.turn"; fresh_state; live fx-turn; age 121; live fx-turn
t "NO transcript: resumed, and the line says turns are told apart by time for that pane" bash -c 'grep -q "fx-turn (failover turn, resumed); no transcript found for fx-turn: turns told apart by time" <<<"$1" && [ "$2" = 1 ]' _ "$(line)" "$(resumes)"
live fx-turn
t "NO transcript, a moment later: resumed once already (not typed into twice in a row)" bash -c 'grep -q "fx-turn (failover turn, resumed once already" <<<"$1" && [ "$2" = 1 ]' _ "$(line)" "$(resumes)"
age 121; live fx-turn
t "NO transcript, still stalled a full wait later: treated as a new turn and resumed (2), not held for ever" bash -c '[ "$1" = 2 ]' _ "$(resumes)"
age 121; live fx-turn; age 121; live fx-turn
t "…and the hourly allowance still ends it (3 resumes, then held)" bash -c 'grep -q "3 resumes already this hour: held" <<<"$1" && [ "$2" = 3 ]' _ "$(line)" "$(resumes)"
mk fx-qwall 'Quota resets in 5m.' '❯ '; fresh_state; live fx-qwall; age 7200; live fx-qwall; age 7200; live fx-qwall
t "a QUOTA notice without a transcript is re-armed by time too (W7 fix 2; it was failover-only): resumed again, named" bash -c 'grep -q "fx-qwall (resumed); no transcript found for fx-qwall: turns told apart by time" <<<"$1" && [ "$(grep -c "would resume fx-qwall" "$2"/quota_resume.*.log)" = 2 ]' _ "$(line)" "$S"

# the REAL path: the pane's shell → its claude process → that process's directory and session id → the transcript
SIDX=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee; mkdir -p "$T/lanecwd" "$T/proj"
LC=$(cd "$T/lanecwd" && pwd -P); TX="$T/proj/$(printf '%s' "$LC" | sed 's/[^A-Za-z0-9]/-/g')/$SIDX.jsonl"; mkdir -p "$(dirname "$TX")"
pfix() {  # pfix <argv, NUL-separated by spaces here>: a fake /proc: 4242 the pane's shell, 4300 its child named claude
  rm -rf "$T/pf"; mkdir -p "$T/pf/4242" "$T/pf/4300" "$T/pf/4243"
  echo "4242 (bash) S 1 4242 4242 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 100 0 0" > "$T/pf/4242/stat"; echo bash > "$T/pf/4242/comm"
  echo "4243 (bash) S 1 4243 4243 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 100 0 0" > "$T/pf/4243/stat"; echo bash > "$T/pf/4243/comm"
  echo "4300 (claude) S 4242 4300 4242 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 200 0 0" > "$T/pf/4300/stat"; echo claude > "$T/pf/4300/comm"
  printf '%s\0' "$@" > "$T/pf/4300/cmdline"; ln -s "$LC" "$T/pf/4300/cwd"
}
arec() { printf '{"type":"assistant","uuid":"%s","message":{"model":"qwen (failover)"}}\n' "$1"; }
rreal() { PROCFIX="$T/pf" QUOTA_RESUME_PROJECTS_DIR="$T/proj" real; }
fo realpane 'I cannot run tools.' '❯ '; pfix claude --resume "$SIDX" --permission-mode bypassPermissions; arec uuid-0001 > "$TX"
fresh_state; rm -f "$T/cap.count" "$T/realpane.second" "$T/tmux-fail" "$T/append-on-second"; : > "$T/tmux.log"; rreal; age 121; rm -f "$T/cap.count"; : > "$T/tmux.log"; rreal
t "REAL path: the transcript is found through the pane's process (--resume <id>, its directory): resumed, no fallback note" bash -c 'grep -q "morpheus-topology (failover turn, resumed)" <<<"$1" && ! grep -q "no transcript found" <<<"$1" && [ "$2" = 3 ]' _ "$(L)" "$(sent)"
printf '{"type":"last-prompt","sessionId":"x"}\n{"type":"user","uuid":"user-0001","message":{"content":"queued"}}\n{"type":"system","uuid":"sys-0001","subject":"assistant"}\n{"type":"mode","mode":"x"}\n' >> "$TX"; age 7200; rm -f "$T/cap.count"; : > "$T/tmux.log"; rreal
t "REAL path: records after it that are NOT the model's (bookkeeping; a user and a system record with ids of their own, one holding the string \"assistant\" as a value) do not make a new turn: resumed once already, no key" bash -c 'grep -q "resumed once already" <<<"$1" && [ "$2" = 0 ]' _ "$(L)" "$(sent)"
arec uuid-0002 >> "$TX"; rm -f "$T/cap.count"; : > "$T/tmux.log"; rreal
t "REAL path: a NEW assistant record, the pane's screen unchanged: a new turn, it waits" bash -c 'grep -qE "morpheus-topology \(failover turn, waits [0-9]+ s\)" <<<"$1" && [ "$2" = 0 ]' _ "$(L)" "$(sent)"
# the turn changes BETWEEN the first look and the send: the stub appends a record to the transcript at the second capture
age 121; arec uuid-0003 > "$T/append-on-second"; echo "$TX" > "$T/append-to"; rm -f "$T/cap.count"; : > "$T/tmux.log"; rreal; rm -f "$T/append-on-second"
t "RE-CAPTURE: a new transcript record arrived between the two looks (the screen identical): NO key" bash -c '[ "$1" = 0 ] && grep -q "changed while being looked at" <<<"$2"' _ "$(sent)" "$(L)"
pfix claude "--resume=$SIDX"; arec uuid-0009 > "$TX"; fresh_state; rm -f "$T/cap.count"; : > "$T/tmux.log"; rreal
t "REAL path: the id given as --resume=<id> is found too" bash -c '! grep -q "no transcript found" <<<"$1" && grep -q "failover turn, waits" <<<"$1"' _ "$(L)"
pfix claude --model x; fresh_state; rm -f "$T/cap.count"; rreal
t "REAL path: a claude process with NO id on its command line: the line says no transcript was found for that lane" bash -c 'grep -q "no transcript found for morpheus-topology: turns told apart by time" <<<"$1"' _ "$(L)"
pfix claude --resume "$SIDX"; chmod 000 "$TX"; fresh_state; rm -f "$T/cap.count"; rreal; chmod 600 "$TX"
t "REAL path: a transcript that cannot be read: the same note, no crash" bash -c 'grep -q "no transcript found for morpheus-topology" <<<"$1" && ! grep -q Traceback "$2"' _ "$(L)" "$T/out"
M1='continue (auto-resume: your last turn was served by the local failover model and did nothing; a seat serves again) [12:00:01]'
# between the first look and the send a NEW turn arrived with the very same answer: same stall block, another turn
printf '%s\n' '● Working on it' '' '> do the thing' '' "$FO" '' '  I cannot run tools.' '' '────────' '❯ ' '────────' > "$T/realpane"; start
printf '%s\n' "$FO" '' '  I cannot run tools.' '' "> $M1" '' "$FO" '' '  I cannot run tools.' '' '────────' '❯ ' '────────' > "$T/realpane.second"; real
t "RE-CAPTURE: the same answer text but ANOTHER turn (someone resumed it meanwhile): NO key, looked at again next run" bash -c '[ "$1" = 0 ] && grep -q "changed while being looked at" <<<"$2"' _ "$(sent)" "$(L)"
fo realpane 'I cannot run tools.' '❯ '; start; real
t "the typed message carries the time of the resume (what makes the next turn differ)" grep -qE 'tmux send-keys -t %7 -l continue \(auto-resume: .*\) \[[0-9]{2}:[0-9]{2}:[0-9]{2}\]$' "$T/tmux.log"
mk realpane 'Quota resets in 5m.' '❯ '; start; real
t "…the quota message too" grep -qE 'tmux send-keys -t %7 -l continue \(jp-ab auto-resume after quota reset\) \[[0-9]{2}:[0-9]{2}:[0-9]{2}\]$' "$T/tmux.log"

# (3) the tmux socket is explicit in every call
: > "$T/sock.log"; start; real
t "every tmux call names the socket: the default one of this user, with no setting" bash -c '[ -s "$1" ] && ! grep -q NO-SOCKET "$1" && [ "$(sort -u "$1")" = "$2" ] && [ "$(wc -l < "$1")" -ge 6 ]' _ "$T/sock.log" "$DEF"
: > "$T/sock.log"; fresh_state; rm -f "$T/cap.count"; QUOTA_RESUME_TMUX_SOCKET=/run/user/77/lanes.sock real
t "…and QUOTA_RESUME_TMUX_SOCKET when set, in every call" bash -c '[ "$(sort -u "$1")" = /run/user/77/lanes.sock ]' _ "$T/sock.log"
echo "no server running on /run/user/77/lanes.sock" > "$T/tmux-mode"; fresh_state; QUOTA_RESUME_TMUX_SOCKET=/run/user/77/lanes.sock PROCFIX="$T/withclaude" real; rm -f "$T/tmux-mode"
t "the wrong-socket warning NAMES the socket it looked at" grep -q 'warn · no tmux server for this user at /run/user/77/lanes.sock, yet claude processes run here' <<<"$(L)"
out=$(PATH="$T/bin:$PATH" QUOTA_RESUME_TMUX_SOCKET=/run/user/77/lanes.sock QUOTA_RESUME_QUOTA_FILE="$T/q.json" python3 -I "$QR" --dry-run 2>&1)
t "a dry run ends by saying how many panes it read and through which socket" grep -qx 'dry-run: 2 panes read via /run/user/77/lanes.sock' <<<"$out"

# the installer: finds the lanes' socket, proves the user manager reaches it, and only then enables
ctl() { XDG_CONFIG_HOME="$T/xdg" PATH="$T/sbin:$PATH" bash "$CTL" "$@" > "$T/out" 2>&1; }
DROPF="$T/xdg/systemd/user/quota-resume.service.d/10-tmux-socket.conf"
cclean() { rm -rf "$T/xdg" "$T/ctl-display" "$T/ctl-here" "$T/ctl-mgr" "$T/ctl-mgr-probe" "$T/ctl-env" "$T/ctl-show-fail"; : > "$T/sc.log"; : > "$T/ctl-tmux.log"; }
cclean; echo "$DEF" > "$T/ctl-display"; printf '%%1\n%%2\n' > "$T/ctl-here"; printf '%%2\n%%1\n' > "$T/ctl-mgr"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "install, lanes on the default socket: proved through the user manager, enabled, NO drop-in" bash -c '[ "$1" = 0 ] && grep -q "proof: a process started by the user manager lists the same 2 pane(s) on $2 as this shell" "$3" && grep -q "^systemd-run --user --wait --pipe --quiet --collect sh -c .*probe-ran rc=.* _ $2\$" "$4" && grep -q "enable --now quota-resume.timer" "$4" && [ ! -e "$5" ]' _ "$rc" "$DEF" "$T/out" "$T/sc.log" "$DROPF"
cclean; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; TMUX="/var/lanes/tmux.sock,4321,0" QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "install from inside a lane's tmux on ANOTHER socket: that socket is used, proved, and written to the drop-in" bash -c '[ "$1" = 0 ] && grep -q "tmux socket: /var/lanes/tmux.sock (from this shell.s TMUX)" "$2" && grep -q "^systemd-run .* _ /var/lanes/tmux.sock\$" "$3" && grep -qxF "Environment=QUOTA_RESUME_TMUX_SOCKET=/var/lanes/tmux.sock" "$4" && grep -qx "\[Service\]" "$4"' _ "$rc" "$T/out" "$T/sc.log" "$DROPF"
: > "$T/sc.log"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl status; rc=$?
t "status: the socket in force is the drop-in's, and the proof is run on it" bash -c '[ "$1" = 0 ] && grep -q "tmux socket in force: /var/lanes/tmux.sock (from what the user manager says the service uses" "$2" && grep -q "^systemd-run .* _ /var/lanes/tmux.sock\$" "$3" && grep -q "^proof: " "$2"' _ "$rc" "$T/out" "$T/sc.log"
echo "$DEF" > "$T/ctl-display"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install
t "a later install on the default socket removes OUR drop-in" [ ! -e "$DROPF" ]
# RULING fix 2: a drop-in that is NOT ours names another socket. It is left alone, AND the install is refused: the
# service would use that socket, not the one that was chosen and would be proved
mkdir -p "$(dirname "$DROPF")"; printf '[Service]\nEnvironment=QUOTA_RESUME_TMUX_SOCKET=/someone/elses\n' > "$DROPF"; : > "$T/sc.log"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "a foreign drop-in names ANOTHER socket: exit 3, the timer is NOT enabled, and the message names both sockets" bash -c '[ "$1" = 3 ] && ! grep -q " enable --now" "$2" && grep -q "disable --now quota-resume.timer" "$2" && grep -q "the service would use /someone/elses, not $4" "$3"' _ "$rc" "$T/sc.log" "$T/out" "$DEF"
t "…the proof ran on the CHOSEN socket only, never on the one the service would have used" bash -c 'grep -q "^systemd-run .* _ $2\$" "$1" && ! grep -q "^systemd-run .*someone/elses" "$1"' _ "$T/sc.log" "$DEF"
TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl uninstall
t "…the foreign drop-in itself is left alone by install and uninstall" grep -qx 'Environment=QUOTA_RESUME_TMUX_SOCKET=/someone/elses' "$DROPF"
: > "$T/sc.log"; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; TMUX= QUOTA_RESUME_TMUX_SOCKET=/someone/elses ctl install; rc=$?
t "…installing FOR that socket by name is accepted: the chosen, the effective and the proved socket are one" bash -c '[ "$1" = 0 ] && grep -q "^systemd-run .* _ /someone/elses\$" "$2" && grep -q "enable --now" "$2"' _ "$rc" "$T/sc.log"
rm -rf "$T/xdg"
cclean; echo "$DEF" > "$T/ctl-display"; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; echo "QUOTA_RESUME_TMUX_SOCKET=/from/an/environment.d" > "$T/ctl-env"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "the manager reports another socket for the service from ANYWHERE (not a drop-in of ours): exit 3, not enabled" bash -c '[ "$1" = 3 ] && ! grep -q " enable --now" "$2" && grep -q "disable --now quota-resume.timer" "$2"' _ "$rc" "$T/sc.log"
cclean; echo "$DEF" > "$T/ctl-display"; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; touch "$T/ctl-show-fail"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "the manager cannot say which socket the service will use: exit 3, not enabled" bash -c '[ "$1" = 3 ] && ! grep -q " enable --now" "$2" && grep -q "disable --now quota-resume.timer" "$2"' _ "$rc" "$T/sc.log"
cclean; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; TMUX="/var/lanes/tmux.sock,4321,0" QUOTA_RESUME_TMUX_SOCKET=/srv/x/explicit.sock ctl install
t "QUOTA_RESUME_TMUX_SOCKET wins over TMUX" grep -qxF "Environment=QUOTA_RESUME_TMUX_SOCKET=/srv/x/explicit.sock" "$DROPF"
TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl uninstall
t "uninstall removes our drop-in" [ ! -e "$DROPF" ]
cclean; echo "$DEF" > "$T/ctl-display"; printf '%%1\n%%2\n' > "$T/ctl-here"; printf '%%9\n' > "$T/ctl-mgr"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "the user manager sees OTHER panes than this shell (another server): exit 3, the timer is NOT enabled" bash -c '[ "$1" = 3 ] && grep -q "proof FAILED" "$2" && ! grep -q " enable --now" "$3" && grep -q "disable --now quota-resume.timer" "$3"' _ "$rc" "$T/out" "$T/sc.log"
cclean; echo "$DEF" > "$T/ctl-display"; printf '%%1\n%%2\n' > "$T/ctl-here"; printf '%%1\n%%2\n' > "$T/ctl-mgr"; echo none > "$T/ctl-mgr-probe"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "the manager's probe did not RUN (no last line), whatever was printed: exit 3, not enabled" bash -c '[ "$1" = 3 ] && ! grep -q " enable --now" "$2" && grep -q "disable --now quota-resume.timer" "$2" && grep -q "the probe did not run in the user manager" "$3"' _ "$rc" "$T/sc.log" "$T/out"
# RULING fix 3: EMPTY outputs on both sides and a probe that did not run. This used to read "no server, alike".
cclean; echo "$DEF" > "$T/ctl-display"; echo none > "$T/ctl-mgr-probe"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "EMPTY output from both sides and the manager's probe did not run: a FAILURE (exit 3, not enabled), never 'no server'" bash -c '[ "$1" = 3 ] && ! grep -q " enable --now" "$2" && grep -q "disable --now quota-resume.timer" "$2" && ! grep -q "neither finds a tmux server" "$3"' _ "$rc" "$T/sc.log" "$T/out"
cclean; echo "$DEF" > "$T/ctl-display"; echo 127 > "$T/ctl-mgr-probe"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "the manager's probe ran but could not execute tmux (rc 127), empty output: exit 3, not enabled" bash -c '[ "$1" = 3 ] && ! grep -q " enable --now" "$2" && grep -q "disable --now quota-resume.timer" "$2" && grep -q "tmux could not be run" "$3"' _ "$rc" "$T/sc.log" "$T/out"
cclean; echo "$DEF" > "$T/ctl-display"; TMUX= QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "both probes RAN and neither finds a server (tmux rc 1 on both sides): said so, and enabled" bash -c '[ "$1" = 0 ] && grep -q "both probes ran and neither finds a tmux server" "$3" && grep -q "enable --now" "$2"' _ "$rc" "$T/sc.log" "$T/out"
cclean; TMUX="/var/lanes/tmux.sock,1,0" QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "another socket with the manager not reaching it and this shell seeing none: no drop-in guesswork is hidden (said, enabled)" bash -c '[ "$1" = 0 ] && grep -q "proof: both probes ran and neither finds a tmux server on /var/lanes/tmux.sock" "$2"' _ "$rc" "$T/out"
# RULING 7139681565 item 3: a REINSTALL that is refused. An earlier install wrote our drop-in for /var/lanes/tmux.sock
# and enabled the timer; now the proof fails for another socket.
cclean; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; TMUX="/var/lanes/tmux.sock,1,0" QUOTA_RESUME_TMUX_SOCKET= ctl install; before=$(sha256sum < "$DROPF")
: > "$T/sc.log"; printf '%%9\n' > "$T/ctl-mgr"; TMUX="/other/place.sock,1,0" QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "a refused REINSTALL (the proof fails): exit 3, the timer an earlier install enabled is DISABLED, and nothing was enabled" bash -c '[ "$1" = 3 ] && grep -qxF "systemctl --user disable --now quota-resume.timer" "$2" && ! grep -q " enable --now" "$2"' _ "$rc" "$T/sc.log"
t "…and the drop-in is byte for byte what it was: nothing is written before the proof has passed" bash -c '[ "$(sha256sum < "$1")" = "$2" ] && [ ! -e "$1.new" ] && [ ! -e "$1.old" ]' _ "$DROPF" "$before"
t "…no link and no reload happened either (the proof comes first)" bash -c '! grep -q " link \| daemon-reload" "$1"' _ "$T/sc.log"
: > "$T/sc.log"; printf '%%1\n' > "$T/ctl-mgr"; echo "QUOTA_RESUME_TMUX_SOCKET=/from/an/environment.d" > "$T/ctl-env"; TMUX="/other/place.sock,1,0" QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?; rm -f "$T/ctl-env"
t "a refused reinstall at the LAST check (the service would use another socket): exit 3, timer disabled, OUR drop-in put back as it was" bash -c '[ "$1" = 3 ] && grep -qxF "systemctl --user disable --now quota-resume.timer" "$2" && ! grep -q " enable --now" "$2" && [ "$(sha256sum < "$3")" = "$4" ] && [ ! -e "$3.old" ]' _ "$rc" "$T/sc.log" "$DROPF" "$before"
cclean; printf '%%1\n' > "$T/ctl-here"; printf '%%1\n' > "$T/ctl-mgr"; echo "QUOTA_RESUME_TMUX_SOCKET=/from/an/environment.d" > "$T/ctl-env"; TMUX="/var/lanes/tmux.sock,1,0" QUOTA_RESUME_TMUX_SOCKET= ctl install; rc=$?
t "a FIRST install refused at the last check: the drop-in this run wrote is removed again" bash -c '[ "$1" = 3 ] && [ ! -e "$2" ]' _ "$rc" "$DROPF"
cclean; TMUX= QUOTA_RESUME_TMUX_SOCKET='/x y; touch /nope' ctl install; rc=$?
t "a socket path that is not plain: exit 2, nothing linked, nothing written" bash -c '[ "$1" = 2 ] && ! grep -q "link\|enable" "$2" && [ ! -e "$3" ]' _ "$rc" "$T/sc.log" "$DROPF"

# The REAL socket-path cases (the script started by the user manager) are tests/probe-quota-resume-socket.sh, run by
# hand: tests/run.sh fails any suite that calls systemd-run --user (Flow row 4fc22976).

# ── the PER-SEAT wall (Flow row efbe60b2, TOOLING-FRICTION 12-04 13:1x; measured three times on 2026-12-05) ──────
# Claude Code's own notice, not the proxy's: the FOOTER below the input box reads "⚠ Usage limit reached · limit
# resets 1pm · clau.de/wrap-up" and the message that bounced sits in the box rendered FAINT (pane_plain: ghost).
# The fixture is a REAL capture (`tmux capture-pane -p -e` of nebula-management on serialhub, 2026-12-05 12:2x,
# walled with live_seats 2): a hand-written pane would not carry the faint attribute or the OSC 8 link. With a seat
# serving, the pane gets "continue" then Enter at once (no reset to wait for: the seat is not the pool) when its box is
# empty or holds only a faint placeholder, and no key when the box is typed; 2 s between text and Enter, a read-back of at
# least 5 s, at most once per 30 min per pane, never while a working marker shows, and the line names what happened.
SEATFX="$ROOT/tests/fixtures/seat-wall-pane.txt"
t "the fixture is the real thing: pane_plain reads the faint box line as ghost (a suggestion), not typed" bash -c '[ "$(python3 -I "$1" --state < "$2")" = ghost ]' _ "$ROOT/scripts/lib/pane_plain.py" "$SEATFX"
t "…and the notice is in the footer, below the box" bash -c 'awk "/❯/ {b=NR} /Usage limit reached/ {n=NR} END {exit !(b && n && n > b)}" "$1"' _ "$SEATFX"
# 2026-12-18: that faint line is Claude Code's placeholder, and Enter on it sends nothing, so it gets continue then Enter.
# A TYPED line gets no key at all (#514 round 4); SEATTY is the same capture with the line TYPED (faint attribute dropped).
SEATTY="$T/seat-wall-pane-typed.txt"
sed 's/\x1b\[2mcontinue (Sen: pick up issue 339/continue (Sen: pick up issue 339/' "$SEATFX" > "$SEATTY"
t "the typed variant reads as typed, the notice still in the footer" bash -c '[ "$(python3 -I "$1" --state < "$2")" = typed ] && grep -q "Usage limit reached" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$SEATTY"
cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -S ]; then shift 2; fi
echo "tmux \$*" >> "$T/tmux.log"
case "\$*" in
  list-panes*) printf '%%7 4242 fx-seat claude\n%%9 4243 scratch bash\n' ;;
  "capture-pane -e -p -t %7") n=\$(( \$(cat "$T/cap.count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/cap.count"
     from=\$(cat "$T/second-from" 2>/dev/null || echo 3)
     # the capture DURING THE GAP (the third one on the empty-box path: look, before the text, before Enter): gap-mode
     # "typed" renders the box holding exactly the text the stub was sent; "working" shows a working footer
     if [ "\$n" -eq 2 ] && [ -e "$T/prekey-file" ]; then cat "\$(cat "$T/prekey-file")"
     elif [ "\$n" -eq 3 ] && [ -e "$T/gap-mode" ]; then
       msg=\$(grep '^tmux send-keys -t %7 -l ' "$T/tmux.log" | tail -1 | sed 's/^tmux send-keys -t %7 -l //')
       case "\$(cat "$T/gap-mode")" in
         typed) awk -v m="\$msg" 'index(\$0, "❯") { print "❯ " m; next } { print }' "$T/seatpane" ;;
         typed-menu) awk -v m="\$msg" 'index(\$0, "❯") { print "❯ " m; print "  2. Drop it"; next } { print }' "$T/seatpane" ;;
         typed-continuing) awk -v m="\$msg" 'index(\$0, "❯") { print "❯ " m; next } { print } /Usage limit reached/ { print "    Continuing automatically at 1pm · Esc to cancel" }' "$T/seatpane" ;;
         working) printf '%s\n' '● Working on it' '' '────────' '❯ continue (auto-resume: per-seat usage wall, a seat serves again)' '────────' '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' ;;
       esac
     elif [ "\$n" -ge "\$from" ] && [ -e "$T/seatpane.second" ]; then cat "$T/seatpane.second"; else cat "$T/seatpane"; fi ;;
  "capture-pane -e -p -t %9") printf 'jp@host:~\$ \n' ;;
  "send-keys -t %7 Enter") [ "\$(cat "$T/tmux-fail" 2>/dev/null)" != enter ] ;;
  "send-keys -t %7 "*) true ;;
esac
EOF
chmod +x "$T/bin/tmux"
sreal() { PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub QUOTA_RESUME_PROC="$T/noclaude" QUOTA_RESUME_KEY_GAP=0 QUOTA_RESUME_READBACK=0 python3 -I "$QR" "$@" > "$T/out" 2>&1; }
sstart() { fresh_state; rm -f "$T/cap.count" "$T/seatpane.second" "$T/tmux-fail" "$T/gap-mode" "$T/second-from" "$T/prekey-file"; : > "$T/tmux.log"; }
L() { line quota-resume-serialhub; }
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
cp "$SEATFX" "$T/seatpane"
# a pane that resumed: the read-back shows it working (the footer's spinner), the box empty
working_pane() { printf '%s\n' '● Working on it' '' '────────' '❯ ' '────────' '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)' > "$1"; }

# THE SEAT PATH IS ON BY DEFAULT (Sen 2026-12-26 01:4x: off, a seat-walled lane never resumed, a regression on the
# path main types into today; Flow row 74628087 is the row for turning it off). Only QUOTA_RESUME_SEAT_TYPE exactly 0
# turns it off; the unit sets nothing, so the live default is on.
off_line='fx-seat (seat wall: the seat path is off (QUOTA_RESUME_SEAT_TYPE is 0): not typed into)'
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; ( unset QUOTA_RESUME_SEAT_TYPE; sreal )
t "seat path on by default: a seat serving, the placeholder box, continue typed and Enter (Sen 12-26 01:4x)" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "^tmux send-keys -t %7 -l continue (seat wall) \[" "$1"' _ "$T/tmux.log"
t "…and the line says resumed, with no off reason" bash -c 'grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$1" && ! grep -q "seat path is off" <<<"$1"' _ "$(L)"
# NO INPUT BOX ON SCREEN (TOOLING-FRICTION 2026-12-18 19:14: a walled lane sat unseen; the piece of closed #534 that #576
# did not carry): the notice is up, a seat serves, but no box is read, so nothing is typed AND the pane is named in the
# CHECK line, never skipped in silence. SEATNB is the real capture with the frame's two rules removed: the ❯ line is
# still there (look() finds it and the notice below it), but with no frame pane_plain reads no input box (none).
SEATNB="$T/seat-wall-pane-noframe.txt"
grep -v '────' "$SEATFX" > "$SEATNB"
t "the frame-less variant reads none, a ❯ line and the notice under it still there" bash -c '[ "$(python3 -I "$1" --state < "$2")" = none ] && awk "/❯/ {b=NR} /Usage limit reached/ {n=NR} END {exit !(b && n && n > b)}" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$SEATNB"
cp "$SEATNB" "$T/seatpane"; sstart; sreal
t "NO BOX: a seat serving, no input box read: no key at all, and the pane is named in the line" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: no input box read on screen: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
t "…named once: the no-box reason ends the pane's turn (no second reason from a later check)" bash -c '[ "$(grep -o "fx-seat (" <<<"$1" | wc -l)" = 1 ]' _ "$(L)"
cp "$SEATFX" "$T/seatpane"
# the off switch is EXACTLY 0: each of these values leaves the path on (a .strip() or a startswith would turn " 0"
# or "0\n" off, and an unset/0-only test would pass it)
printf -v NL0 '0\n'
for v in "" 1 yes off " 0" "$NL0" "0 "; do
  sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; ( QUOTA_RESUME_SEAT_TYPE="$v"; export QUOTA_RESUME_SEAT_TYPE; sreal )
  t "seat path on for the value [$(printf %q "$v")]: continue and Enter" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ]' _ "$T/tmux.log"
done
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; ( QUOTA_RESUME_SEAT_TYPE=0; export QUOTA_RESUME_SEAT_TYPE; sreal )
t "QUOTA_RESUME_SEAT_TYPE=0 turns the seat path off: a seat serving, the placeholder box, and no key at all" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ]' _ "$T/tmux.log"
t "…the line names the wall and that the seat path is off, whole" grep -qF "$off_line" <<<"$(L)"
t "the unit does not set the switch (the live default is on)" bash -c '! grep -q QUOTA_RESUME_SEAT_TYPE "$1"/quota-resume.service "$1"/quota-resume.timer' _ "$ROOT/systemd"
unset QUOTA_RESUME_SEAT_TYPE   # the cases below test the path itself, at its default (on)

sstart; cp "$SEATFX" "$T/pane"
out=$(PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" python3 -I "$QR" --dry-run --fixture "$T/pane" 2>&1)
t "dry-run: the seat wall is seen, with the box's state and the seat count" grep -q 'seat wall, box=ghost, serves=True' <<<"$out"
t "dry-run: the defaults are 2 s text-to-Enter and a 5 s read-back" grep -q 'gap=2s readback=5s' <<<"$out"

sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "a seat serving: continue is typed over the faint text, then Enter, at once, and nothing else" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "^tmux send-keys -t %7 -l continue (seat wall) \[" "$1" && grep -qxF "tmux send-keys -t %7 Enter" "$1"' _ "$T/tmux.log"
t "…the pane was captured again before the text, before Enter, and once more for the read-back" bash -c '[ "$(grep -c "capture-pane -e -p -t %7" "$1")" = 4 ]' _ "$T/tmux.log"
t "…and the line says resumed, naming the SESSION" grep -q 'warn · 2 panes read, 1 walled: fx-seat (seat wall: continue typed, resumed)' <<<"$(L)"

sstart; echo typed > "$T/gap-mode"; sreal   # no second pane file: the read-back shows the very same wall
t "a bounce: the notice still up after the read-back is named, the text and Enter sent once" bash -c 'grep -q "fx-seat (seat wall: continue typed, bounced: the notice is still up, next try in 30 min)" <<<"$1" && [ "$(grep -c "^tmux send-keys" "$2")" = 2 ]' _ "$(L)" "$T/tmux.log"
: > "$T/tmux.log"; rm -f "$T/cap.count"; sreal
t "once per 30 min per pane: the next run sends no key and says when it tries again" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: tried 0 min ago, next try in 30 min)" <<<"$2"' _ "$T/tmux.log" "$(L)"
python3 -I -c 'import json, sys, time, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f))
    for k in list(d):
        if k.startswith("_seat:"): d[k] = time.time() - 1801
    json.dump(d, open(f, "w"))' "$S"
: > "$T/tmux.log"; rm -f "$T/cap.count"; working_pane "$T/seatpane.second"; sreal
t "…and after 30 min it is tried again" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"

quota '"live_seats":0,' "$(seat claude active 0.98 0.95)"
sstart; sreal
t "no seat can serve: no key at all, the pane named" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: no seat can serve)" <<<"$2"' _ "$T/tmux.log" "$(L)"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"

# 2026-12-18 (Sen 20:1x on #514): NEVER ANSWER A PROMPT FOR AN AGENT. A seat serving, the notice in the footer, and
# on screen: typed text, a selection menu without the dialog words, a permission dialog. Not one key in any of them.
cp "$SEATTY" "$T/seatpane"; sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "a TYPED line in the box (the real capture, its line in normal weight): no key at all, named" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: typed text in its box: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
printf '%s\n' '● The branch is pushed and the PR is open.' '  Tests: 212 pass.' '' '● Which one?' '' '────────' '❯ 1. Keep the branch' '  2. Drop it' '────────' '  ⚠ Usage limit reached · limit resets 10pm · clau.de/wrap-up' > "$T/seatpane"
t "a selection menu inside the frame, no dialog words: its cursor line reads as typed" bash -c '[ "$(python3 -I "$1" --state < "$2")" = typed ]' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "…and gets no key at all: Enter would choose for the agent" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: typed text in its box: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
{ cat "$ROOT/tests/fixtures/trust-dialog-pane.txt"; printf '%s\n' '  ⚠ Usage limit reached · limit resets 10pm · clau.de/wrap-up'; } > "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "a permission dialog (the real trust prompt) with the notice below it: no key at all, named" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: a dialog is open)" <<<"$2"' _ "$T/tmux.log" "$(L)"
# 2026-12-19 (#514 round 1, gpt-6.1-sol; Sen 00:0x): FAINT IS NOT PROOF OF A PLACEHOLDER. A menu whose option text
# renders faint reads as ghost, so the seat path types only into a POSITIVELY identified composer: the frame's two
# rules enclose exactly one line, the ❯ line, and its text is not shaped like a menu option.
R='────────────────────────────────────────'
{ printf '%s\n' '● The branch is pushed and the PR is open.' '  Tests: 212 pass.' '' '● Which one?' '' "$R"; printf '\033[39m❯ \033[2m1. Keep the branch\033[0m\n'; printf '\033[2m  2. Drop it\033[0m\n'; printf '%s\n' "$R" '  ⚠ Usage limit reached · limit resets 10pm · clau.de/wrap-up'; } > "$T/seatpane"
t "a menu with FAINT options (normal cursor, two lines in the frame) reads as ghost: faint alone cannot tell" bash -c '[ "$(python3 -I "$1" --state < "$2")" = ghost ]' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "…and gets no key at all: its frame holds more than the input line" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: its frame holds more than the input line (a menu?): not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
{ printf '%s\n' '● The branch is pushed and the PR is open.' '  Tests: 212 pass.' '' '● Which one?' '' "$R"; printf '\033[2m❯ 1. Keep the branch\033[0m\n'; printf '%s\n' "$R" '  ⚠ Usage limit reached · limit resets 10pm · clau.de/wrap-up'; } > "$T/seatpane"
t "a one-option menu ALL FAINT, the frame holding only its line, reads as ghost" bash -c '[ "$(python3 -I "$1" --state < "$2")" = ghost ]' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "…and gets no key at all: its text is shaped like a menu option" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: its line is shaped like a menu option: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
for opt in '2) Drop it' '  10. Later' '❯ 3. Other'; do
  { printf '%s\n' '● The branch is pushed and the PR is open.' '  Tests: 212 pass.' '' '● Which one?' '' "$R"; printf '\033[39m❯ \033[2m%s\033[0m\n' "$opt"; printf '%s\n' "$R" '  ⚠ Usage limit reached · limit resets 10pm · clau.de/wrap-up'; } > "$T/seatpane"
  sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
  t "a faint option '$opt' alone in the frame: no key" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "shaped like a menu option" <<<"$2"' _ "$T/tmux.log" "$(L)"
done
# the capture right before the text: a menu line drawn into the frame since the first look, the box line and its
# faint text unchanged, so only the composer check can tell
cp "$SEATFX" "$T/seatpane"; awk '{ print } index($0, "❯") { print "  2. Drop it" }' "$SEATFX" > "$T/seatpane.menu"
sstart; echo "$T/seatpane.menu" > "$T/prekey-file"; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "a menu line drawn in the frame between the first look and the text: no key, changed while being looked at" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: changed while being looked at" <<<"$2"' _ "$T/tmux.log" "$(L)"
# the pane read again right before Enter (the residual window is that capture to the Enter key, documented): a menu
# drawn in the gap below our text, inside the frame, means no Enter
cp "$SEATFX" "$T/seatpane"; sstart; echo typed-menu > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "a menu line appearing in the frame during the gap: the text is left, no Enter" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && ! grep -qxF "tmux send-keys -t %7 Enter" "$1" && grep -q "changed during the gap: text left in the box, no Enter" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"

# an EMPTY box under the notice (the message was never restored, or someone cleared it): "continue" is typed, then Enter
sed 's/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m//' "$SEATFX" > "$T/seatpane"
t "the empty-box variant reads as empty" bash -c '[ "$(python3 -I "$1" --state < "$2")" = empty ]' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; echo 4 > "$T/second-from"; working_pane "$T/seatpane.second"; sreal
t "an empty box: the text is typed, then Enter, and the line says so" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "^tmux send-keys -t %7 -l continue (seat wall) \[" "$1" && grep -qxF "tmux send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
t "…in that order, with a capture between the text and Enter (round 1 X3)" bash -c 'awk "/send-keys -t %7 -l/ {x=NR} /capture-pane -e -p -t %7/ && x && !e {c=NR} /send-keys -t %7 Enter/ {e=NR} END {exit !(x && c && e && x < c && c < e)}" "$1"' _ "$T/tmux.log"
# Flow 74628087 (Oracle r1 dt 514 low 1): a text wider than the box wraps onto a second line inside the frame. Then
# not_a_composer sees two lines between the rules and the gap capture's box line holds only the first part, so the pane
# never gets Enter and every later run finds a typed box. The typed text must fit one line of a 40-column pane: with the
# "❯ " prompt and the frame's margin, at most 36 characters.
t "…the typed text fits one line of a 40-column pane (at most 36 characters), so it never wraps in the box" bash -c 'm=$(sed -n "s/^tmux send-keys -t %7 -l //p" "$1" | head -n 1); [ -n "$m" ] && [ "${#m}" -le 36 ]' _ "$T/tmux.log"
# X3: the pane changes DURING the gap (the agent starts working, someone types): the text stays, no Enter
sstart; echo working > "$T/gap-mode"; sreal
t "a working marker appearing during the gap: the text is left in the box and Enter is NOT pressed" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && ! grep -q "send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: continue typed, changed during the gap: text left in the box, no Enter)" <<<"$2"' _ "$T/tmux.log" "$(L)"
sstart; sreal   # gap-mode unset: the gap capture shows the box still EMPTY (the text never landed)
t "the text not in the box at the gap capture: no Enter, said" bash -c '! grep -q "send-keys -t %7 Enter" "$1" && grep -q "changed during the gap: text left in the box, no Enter" <<<"$2"' _ "$T/tmux.log" "$(L)"
# L712 (2026-12-21): the 12-18 pane (19:13, the box showing the lane's own predicted next prompt, faint).
# Rebuilt from a plain capture with the box line marked faint: the original capture kept no attributes.
SUGFX="$ROOT/tests/fixtures/seat-wall-suggestion-1218.txt"
t "the 12-18 fixture: the suggestion reads as ghost, the notice in the footer" bash -c '[ "$(python3 -I "$1" --state < "$2")" = ghost ] && awk "/❯/ {b=NR} /Usage limit reached/ {n=NR} END {exit !(b && n && n > b)}" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$SUGFX"
cp "$SUGFX" "$T/seatpane"; sstart; echo typed > "$T/gap-mode"; echo 4 > "$T/second-from"; working_pane "$T/seatpane.second"; sreal
t "the 12-18 pane: continue typed over the suggestion, then Enter, resumed (it got a bare Enter and bounced)" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "^tmux send-keys -t %7 -l continue (seat wall) \[" "$1" && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
sstart; sreal   # gap-mode unset: the gap capture still shows the suggestion, not our text
t "…a suggestion still in the box at the gap capture is not our text: no Enter, said" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && ! grep -q "send-keys -t %7 Enter" "$1" && grep -q "changed during the gap: text left in the box, no Enter" <<<"$2"' _ "$T/tmux.log" "$(L)"
# Flow 0f601dbe (Oracle r2 dt 514 8090327158 low 2): a run whose gap check or Enter failed leaves OUR text in the box,
# typed. Every later run read that as somebody's draft and sent nothing, so the pane waited for a hand. Our own text, in
# its exact form (the stamp included), is recognised: the pane is looked at again, then Enter alone, and the line says so.
OURS='continue (seat wall) [07:12:03]'
sed "s/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m/$OURS/" "$SEATFX" > "$T/seatpane"
t "our left text reads as typed, the notice in the footer" bash -c '[ "$(python3 -I "$1" --state < "$2")" = typed ] && grep -q "Usage limit reached" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane"
sstart; working_pane "$T/seatpane.second"; sreal
t "our own text left in the box: Enter alone (no text typed again), and the line says so" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && grep -qxF "tmux send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: our continue was left in its box, Enter pressed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
t "…the pane looked at again before Enter, and once more for the read-back" bash -c '[ "$(grep -c "capture-pane -e -p -t %7" "$1")" = 3 ]' _ "$T/tmux.log"
# Flow 74628087: the previous version's longer text, left in a wide pane's box by one of its runs, is still ours
sed "s/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m/continue (auto-resume: per-seat usage wall, a seat serves again) [07:12:03]/" "$SEATFX" > "$T/seatpane"
sstart; working_pane "$T/seatpane.second"; sreal
t "the previous version's text left in the box is ours too: Enter alone, no text typed" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && grep -qxF "tmux send-keys -t %7 Enter" "$1"' _ "$T/tmux.log"
# Flow 74628087 (Oracle r1 on dt 860, low note): our text RENDERED at 40 columns, the narrowest pane it must fit. The
# fixture is laid out at 40 columns with the 12-05 capture's escapes (mk: rules exactly 40 wide, the footer cut to fit):
# every line fits, the frame holds the one ❯ line, and our left text there is ours: Enter alone. Two of the capture's
# transcript lines sit above it: look() reads rule lines as blank and wants history above the box, as a real pane has.
F40="$ROOT/tests/fixtures/seat-wall-40col-pane.txt"
t "the 40-column render: every line fits 40 columns and the frame holds only the ❯ line with our text" python3 -I -c 'import re, sys
sys.path.insert(0, sys.argv[2]); import quota_resume as q
raw = open(sys.argv[1], encoding="utf-8").read()
w = max(len(re.sub(r"\x1b\[[0-9;]*m", "", l)) for l in raw.split("\n"))
v = q.look(raw)
sys.exit(not (w <= 40 and v is not None and v["seat"] and v["kind"] is None and not v["working"]
              and q.not_a_composer(raw) == "" and q.OUR_LEFT.fullmatch(q.pane_state(raw)[1])))' "$F40" "$ROOT/scripts"
cp "$F40" "$T/seatpane"; sstart; working_pane "$T/seatpane.second"; sreal
t "…and our text left in that 40-column box gets Enter alone" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && grep -qxF "tmux send-keys -t %7 Enter" "$1"' _ "$T/tmux.log"
# the control: the same pane at 30 columns, where the text wraps onto a second line inside the frame: no Enter.
# Whole rule lines and a split at the literal " [" keep it the same pane under mawk (bytes) and gawk (characters):
# a /─+/ regex repeats only the last byte of ─ in mawk, and a substr cut lands on a different character in each.
awk '/─/ { print "\033[38;5;244m──────────────────────────────"; next } /❯/ { i = index($0, " ["); print substr($0, 1, i - 1); print substr($0, i); next } { print }' "$F40" > "$T/seatpane"
t "…the control pane: rules exactly 30 wide, the text wrapped before its time inside the frame" python3 -I -c 'import re, sys
L = [re.sub(r"\x1b\[[0-9;]*m", "", l) for l in open(sys.argv[1], encoding="utf-8").read().split("\n")]
r = [i for i, l in enumerate(L) if l.startswith("─")]
sys.exit(not (len(r) == 2 and all(L[i] == "─" * 30 for i in r) and L[r[0] + 1] == "❯ continue (seat wall)" and L[r[0] + 2] == " [07:12:03]" and r[1] == r[0] + 3))' "$T/seatpane"
sstart; working_pane "$T/seatpane.second"; sreal
t "…the control: at 30 columns the text wraps inside the frame and gets no key at all" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ]' _ "$T/tmux.log"
sed "s/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m/$OURS/" "$SEATFX" > "$T/seatpane"
# Oracle r1 on PR 736 (medium): Enter took our text, the box is EMPTY at the read-back and the notice is still up: a
# bounce, not "resumed" (the first look held our typed text, so a plain "the box changed" read called it resumed)
sed 's/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m//' "$SEATFX" > "$T/seatpane.emptied"
sstart; cp "$T/seatpane.emptied" "$T/seatpane.second"; sreal
t "our left text, Enter taken but the notice still up over an empty box: bounced, not resumed" bash -c 'grep -q "fx-seat (seat wall: our continue was left in its box, Enter pressed, bounced: the notice is still up, next try in 30 min)" <<<"$1" && [ "$(grep -c "^tmux send-keys" "$2")" = 1 ]' _ "$(L)" "$T/tmux.log"
: > "$T/tmux.log"; rm -f "$T/cap.count"; sreal
t "…once per 30 min on this path too: the next run sends no key and says when it tries again" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: tried 0 min ago, next try in 30 min)" <<<"$2"' _ "$T/tmux.log" "$(L)"
sstart; sreal   # no second pane file: our text is still in the box after Enter, the notice up
t "our left text still in the box after Enter, the notice up: bounced" bash -c 'grep -q "fx-seat (seat wall: our continue was left in its box, Enter pressed, bounced: the notice is still up" <<<"$1"' _ "$(L)"
for near in 'continue (seat wall)' 'continue (seat wall) [07:12:03] and more' 'please continue (seat wall) [07:12:03]' 'continue (auto-resume: per-seat usage wall, a seat serves again)' 'continue (auto-resume: per-seat usage wall, a seat serves again) [07:12:03] and more' 'please continue (auto-resume: per-seat usage wall, a seat serves again) [07:12:03]'; do
  sed "s/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m/$near/" "$SEATFX" > "$T/seatpane"
  sstart; working_pane "$T/seatpane.second"; sreal
  t "a typed box NEAR our text is somebody's ($near): no key at all" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: typed text in its box: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
done
sed "s/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m/$OURS/" "$SEATFX" > "$T/seatpane"
sed "s/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m/$OURS but edited/" "$SEATFX" > "$T/prekey.pane"
sstart; echo "$T/prekey.pane" > "$T/prekey-file"; working_pane "$T/seatpane.second"; sreal
t "our text edited by someone between the first look and Enter: no key, changed while being looked at" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: changed while being looked at" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"
# a line really TYPED in the box (not faint) gets NO key (#514 round 4): the Enter-only path was removed, Enter would choose for the agent
sed 's/\x1b\[2m\(open the friction docs PR now\)\x1b\[0m/\1/' "$SUGFX" > "$T/seatpane"
t "the typed variant reads as typed" bash -c '[ "$(python3 -I "$1" --state < "$2")" = typed ]' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane"
sstart; working_pane "$T/seatpane.second"; sreal
t "a TYPED box (the suggestion capture with its line in normal weight): no key at all, the whole typed-box refusal in the line" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -qF "fx-seat (seat wall: typed text in its box: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"

# S1 (round 1, Sen; measured on money %7 and plan-62 %13 on familiar): Claude Code's OWN resume. A pane walled
# mid-turn shows a second footer line, "Continuing automatically at 1pm · Esc to cancel", and resumes by itself at
# the reset; a key would submit a new message and cancel that, leaving the pane bounced AND un-resumed. Never typed
# into; named with the time. The fixture is money's real capture (familiar, 2026-12-05 12:4x).
CONTFX="$ROOT/tests/fixtures/seat-wall-continuing-pane.txt"
t "the continuing fixture is the real thing: an empty box, the notice and the continuing line below it" bash -c '[ "$(python3 -I "$1" --state < "$2")" = empty ] && awk "/❯/ {b=NR} /Continuing automatically at/ {c=NR} END {exit !(b && c && c > b)}" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$CONTFX"
cp "$CONTFX" "$T/seatpane"; sstart; sreal
t "a footer with Continuing automatically: no key at all, named with its time" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: Claude Code resumes it at 1pm: not typed into)" <<<"$2"' _ "$T/tmux.log" "$(L)"
# …and the same with a line in the box (a lead typed before the wall): still no key
awk 'index($0, "❯") { print "❯ words the lead typed"; next } { print }' "$CONTFX" > "$T/seatpane"; sstart; sreal
t "Continuing automatically with a typed line in the box: still no key" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "Claude Code resumes it at 1pm: not typed into" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"

# Round 2 R2-1: the continuing line can APPEAR after the first look (the lane's turn was mid-flight after all, or
# Claude Code drew it late): (a) in the recapture before the first key → no key; (b) during the gap with the box
# holding exactly our text and the notice still up → no Enter; (c) at read-back → "Claude Code resumes it at 1pm",
# resumed by itself, never "bounced". The continuing pane here is the nebula fixture with that one line added
# under the notice (the box as before), so only the continuing line tells the captures apart.
awk '{ print } /Usage limit reached/ { print "    Continuing automatically at 1pm · Esc to cancel" }' "$SEATFX" > "$T/seatpane.continuing"
t "the continuing variant of the nebula fixture keeps its ghost box" bash -c '[ "$(python3 -I "$1" --state < "$2")" = ghost ] && grep -q "Continuing automatically" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane.continuing"
sstart; echo "$T/seatpane.continuing" > "$T/prekey-file"; sreal
t "R2-1 (a): a continuing line in the recapture before the first key: no key, left alone" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: changed while being looked at" <<<"$2"' _ "$T/tmux.log" "$(L)"
sed 's/\x1b\[2mcontinue (Sen: pick up issue 339 from your HANDOFF)\x1b\[0m//' "$SEATFX" > "$T/seatpane"
sstart; echo typed-continuing > "$T/gap-mode"; sreal
t "R2-1 (b): a continuing line during the gap, the box exactly our text, the notice up: no Enter, said" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 1 ] && ! grep -q "send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: continue typed, changed during the gap: text left in the box, no Enter)" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; cp "$T/seatpane.continuing" "$T/seatpane.second"; sreal
t "R2-1 (c): a continuing line at read-back: the text and Enter were sent, the pane resumes by itself, never bounced" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "fx-seat (seat wall: continue typed, Claude Code resumes it at 1pm)" <<<"$2" && ! grep -q bounced <<<"$2"' _ "$T/tmux.log" "$(L)"

# the pin Sen asked for (round 1, not a finding): "esc to interrupt" QUOTED above the box with the notice below → typed
{ printf '%s\n' '● The lane said: press esc to interrupt it'; cat "$SEATFX"; } > "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"; sreal
t "a working marker quoted ABOVE the box is transcript text: the notice below still gets the text and Enter" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -qxF "tmux send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"

# a working marker in the footer: the agent is busy; the notice is stale or the turn is on; no key
{ cat "$SEATFX"; printf '%s\n' '✢ Wibbling… (3m 49s · ↓ 17.0k tokens)'; } > "$T/seatpane"
sstart; sreal
t "a working marker with the notice: no key, not walled" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "ok · 2 panes read, 0 walled" <<<"$2"' _ "$T/tmux.log" "$(L)"
# the notice QUOTED above the box (a transcript echo, a report): not the footer, so not a seat wall
printf '%s\n' '● The pane showed:' '  ⚠ Usage limit reached · limit resets 1pm · clau.de/wrap-up' '' '────────' '❯ ' '────────' '  Fable 5.2 · effort:medium' > "$T/seatpane"
sstart; sreal
t "the notice above the box is a quote: no key, not walled" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "ok · 2 panes read, 0 walled" <<<"$2"' _ "$T/tmux.log" "$(L)"
cp "$SEATFX" "$T/seatpane"

# the pane changed between the first look and the key (someone typed): no key
sstart; printf '%s\n' '● Working on it' '' '────────' '❯ words someone typed just now' '────────' '  ⚠ Usage limit reached · limit resets 1pm' > "$T/seatpane.changed"
cat > "$T/bin/tmux-changed" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -S ]; then shift 2; fi
echo "tmux \$*" >> "$T/tmux.log"
case "\$*" in
  list-panes*) printf '%%7 4242 fx-seat claude\n' ;;
  "capture-pane -e -p -t %7") n=\$(( \$(cat "$T/cap.count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/cap.count"; if [ "\$n" -ge 2 ]; then cat "$T/seatpane.changed"; else cat "$T/seatpane"; fi ;;
  send-keys*) true ;;
esac
EOF
chmod +x "$T/bin/tmux-changed"; mkdir -p "$T/binc"; cp "$T/bin/tmux-changed" "$T/binc/tmux"
PATH="$T/binc:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub QUOTA_RESUME_PROC="$T/noclaude" QUOTA_RESUME_KEY_GAP=0 QUOTA_RESUME_READBACK=0 python3 -I "$QR" > "$T/out" 2>&1
t "a pane that changed between the look and the key gets no key" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: changed while being looked at" <<<"$2"' _ "$T/tmux.log" "$(L)"

# tmux refuses Enter: a fail line, the pane named, no resume recorded (the next run tries again at once)
sstart; echo typed > "$T/gap-mode"; echo enter > "$T/tmux-fail"; sreal
t "Enter refused by tmux: the line is FAIL and says so" grep -q '^CHECK quota-resume-serialhub fail · 2 panes read, 1 walled: fx-seat (seat wall: send failed (the text is typed but Enter was refused: it sits in the box))' <<<"$(L)"
rm -f "$T/tmux-fail"; : > "$T/tmux.log"; rm -f "$T/cap.count"; working_pane "$T/seatpane.second"; sreal
t "…and a refused send is not a try: the next run types the text and presses Enter" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ]' _ "$T/tmux.log"

# ── 2026-12-10 (Flow row 5392d858): THE HOLD IS PER MODEL ─────────────────────────────────────────────────────────
# teamclaude PR 130 (live on the VM since 18:59) gives /teamclaude/quota a live_by_model map, one entry per model family
# (opus, haiku, sonnet, fable, mythos): {model, live_seats, next_reset, barred}. The default live_seats is the verdict for
# the default model only, so a haiku lane on a seat whose haiku is barred was told to continue into a wall (and an opus
# wall held a lane that runs sonnet). The pane's model is read from its transcript (the last assistant record whose model
# is a claude- id: a failover turn records the local model, Claude Code's own error records "<synthetic>", a sidechain
# record is a subagent's), else from claude's --model argument; a fixture's from '<fixture>.model'. The hold names it:
# 'no seat for haiku until <reset>', the reset in this host's local time (a weekday when it is not today).
lbm() {  # lbm <default live_seats> <family:seats:next_reset>…   ('-' as next_reset → null)
  local fams=() f n r
  for x in "${@:2}"; do IFS=: read -r f n r <<<"$x"; [ "$r" = - ] && r=null || r="\"$r\""
    fams+=("\"$f\":{\"model\":\"claude-$f-5-5\",\"live_seats\":$n,\"next_reset\":$r,\"barred\":{\"quota\":3}}"); done
  quota "\"live_seats\":$1,\"live_by_model\":{$(IFS=,; echo "${fams[*]}")}," "$(seat claude active 0.2 0.4)"
}
RST=2099-01-02T03:04:05.961Z
mk fx-hk 'Quota resets in 5m.' '❯ '; echo claude-haiku-5-5 > "$T/fx-hk.model"
lbm 3 "opus:3:$RST" "haiku:0:$RST" "sonnet:3:$RST"
fresh_state; TZ=UTC live fx-hk; seed; TZ=UTC live fx-hk
t "PER MODEL: the default live_seats 3 but haiku 0, a haiku pane: held, the line says 'no seat for haiku until <reset>'" bash -c 'grep -q "fx-hk (no seat for haiku until Fri 03:04)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
t "…and the log says the same, no key" grep -q 'hold fx-hk: no seat for haiku until Fri 03:04; no key sent' "$S"/quota_resume.*.log
# a reset two minutes ahead (UTC); near midnight that is tomorrow, and then the weekday is right: the expected text is
# worked out here from the same instant, so the case is exact either way (xreview PR 381 r1: it accepted both forms)
read -r NEAR NEARW < <(python3 -I -c 'import datetime as d; n = d.datetime.now(d.timezone.utc); r = n + d.timedelta(minutes=2)
print(r.strftime("%Y-%m-%dT%H:%M:%S.000Z"), r.strftime("%H:%M" if r.date() == n.date() else "%a_%H:%M"))')
lbm 3 "haiku:0:$NEAR"; fresh_state; TZ=UTC live fx-hk; seed; TZ=UTC live fx-hk
t "…a reset later today is the bare time (HH:MM, no weekday)" grep -qF "fx-hk (no seat for haiku until ${NEARW/_/ })" <<<"$(line)"
lbm 3 "haiku:0:2099-01-02T03:04:05Z"; fresh_state; TZ=UTC live fx-hk; seed; TZ=UTC live fx-hk
t "…a reset with no fraction of a second reads the same" grep -q 'fx-hk (no seat for haiku until Fri 03:04)' <<<"$(line)"
lbm 3 "haiku:0:2099-01-02T03:04:05.961Z"; fresh_state; TZ=America/Los_Angeles live fx-hk; seed; TZ=America/Los_Angeles live fx-hk
t "…in this host's local time (Los Angeles: Thu 19:04)" grep -q 'fx-hk (no seat for haiku until Thu 19:04)' <<<"$(line)"
lbm 3 "haiku:0:-"; fresh_state; live fx-hk; seed; live fx-hk
t "…no reset known: said so, still held" grep -q 'fx-hk (no seat for haiku, no reset known)' <<<"$(line)"
lbm 3 "haiku:0:not-a-time"; fresh_state; live fx-hk; seed; live fx-hk
t "…a reset that cannot be read is 'no reset known', never the raw text" bash -c 'grep -q "fx-hk (no seat for haiku, no reset known)" <<<"$1" && ! grep -q not-a-time <<<"$1"' _ "$(line)"
lbm 0 "opus:0:$RST" "haiku:2:$RST"; fresh_state; live fx-hk; seed; live fx-hk
t "PER MODEL: the default 0 but haiku 2, a haiku pane: resumed (an opus wall does not hold a haiku lane)" grep -q 'fx-hk (resumed)' <<<"$(line)"
mk fx-op 'Quota resets in 5m.' '❯ '; echo claude-opus-5-5 > "$T/fx-op.model"
lbm 3 "opus:3:$RST" "haiku:0:$RST"; fresh_state; live fx-op; seed; live fx-op
t "NEGATIVE CONTROL: the same map, an opus pane: resumed" grep -q 'fx-op (resumed)' <<<"$(line)"
for idm in 'claude-opus-5-5[1m]:opus' 'claude-fable-5-1:fable' 'claude-mythos-5-1:mythos' 'claude-sonnet-5-5:sonnet' 'opus:opus'; do
  IFS=: read -r id fam <<<"$idm"; echo "$id" > "$T/fx-op.model"
  lbm 3 "opus:3:$RST" "haiku:3:$RST" "sonnet:3:$RST" "fable:3:$RST" "mythos:3:$RST" "$fam:0:$RST"
  fresh_state; TZ=UTC live fx-op; seed; TZ=UTC live fx-op
  t "the id $id is the $fam family: held on $fam alone" grep -q "fx-op (no seat for $fam until Fri 03:04)" <<<"$(line)"
done
echo claude-opus-5-5 > "$T/fx-op.model"
mk fx-nomodel 'Quota resets in 5m.' '❯ '
lbm 3 "haiku:0:$RST"; fresh_state; live fx-nomodel; seed; live fx-nomodel
t "a pane whose model is unknown: the default live_seats decides (3: resumed)" grep -q 'fx-nomodel (resumed)' <<<"$(line)"
lbm 0 "haiku:2:$RST"; fresh_state; live fx-nomodel; seed; live fx-nomodel
t "…(0: held, the generic reason)" grep -q 'fx-nomodel (no seat can serve)' <<<"$(line)"
echo claude-sonnet-5-5 > "$T/fx-hk.model"; lbm 3 "haiku:0:$RST"; fresh_state; live fx-hk; seed; live fx-hk
t "a family the map does not carry (an older proxy, a partial map): the default decides" grep -q 'fx-hk (resumed)' <<<"$(line)"
echo claude-haiku-5-5 > "$T/fx-hk.model"
for bad in null true '"2"' '{}'; do
  quota "\"live_seats\":3,\"live_by_model\":{\"haiku\":{\"live_seats\":$bad}}," "$(seat claude active 0.2 0.4)"; fresh_state; live fx-hk; seed; live fx-hk
  t "a haiku entry whose live_seats is $bad: doubt, held (never typed into on an answer it cannot read)" bash -c 'grep -q "fx-hk (no seat for haiku: its count cannot be read)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
done
quota '"live_seats":3,"live_by_model":{"haiku":7},' "$(seat claude active 0.2 0.4)"; fresh_state; live fx-hk; seed; live fx-hk
t "a haiku entry that is not an object: held the same way, no crash" bash -c 'grep -q "fx-hk (no seat for haiku: its count cannot be read)" <<<"$1" && ! grep -q Traceback "$2"' _ "$(line)" "$T/out"
quota '"live_seats":3,"live_by_model":[1,2],' "$(seat claude active 0.2 0.4)"; fresh_state; live fx-hk; seed; live fx-hk
t "a live_by_model that is not a map: the default decides, no crash" bash -c 'grep -q "fx-hk (resumed)" <<<"$1" && ! grep -q Traceback "$2"' _ "$(line)" "$T/out"
for bad in '"3"' null true; do
  quota "\"live_seats\":$bad," "$(seat claude active 0.2 0.4)"; fresh_state; live fx-nomodel; seed; live fx-nomodel
  t "a DEFAULT live_seats of $bad beside a seat with room: doubt, held (the seat walk is only for a proxy with no live_seats)" bash -c 'grep -q "fx-nomodel (no seat can serve)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
done
# a failover turn holds per model too
fo fx-fohk 'I cannot run tools.' '❯ '; echo claude-haiku-5-5 > "$T/fx-fohk.model"; echo rec-1 > "$T/fx-fohk.turn"
lbm 3 "haiku:0:$RST"; fresh_state; TZ=UTC live fx-fohk; seed; TZ=UTC live fx-fohk
t "a failover turn on a haiku pane with haiku at 0: held, named per model" grep -q 'fx-fohk (failover turn, no seat for haiku until Fri 03:04)' <<<"$(line)"
# the dry run shows the family it asked about
out=$(QUOTA_RESUME_QUOTA_FILE="$T/q.json" python3 -I "$QR" --dry-run --fixture "$T/fx-hk" 2>&1)
t "the dry run names the pane's family and the per-model verdict" grep -q 'serves=False model=haiku' <<<"$out"

# the seat wall (row efbe60b2) asks per model too
cp "$SEATFX" "$T/fx-seathk"
echo claude-haiku-5-5 > "$T/fx-seathk.model"; lbm 3 "haiku:0:$RST"; fresh_state
TZ=UTC QUOTA_RESUME_KEY_GAP=0 QUOTA_RESUME_READBACK=0 live fx-seathk
t "SEAT WALL: a haiku pane with haiku at 0: no key, 'seat wall: no seat for haiku until <reset>'" bash -c 'grep -q "fx-seathk (seat wall: no seat for haiku until Fri 03:04)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"

# the REAL path: the model comes from the transcript, skipping records that are not the lane's own model
mrec() { printf '{"type":"assistant","uuid":"%s","message":{"model":"%s"}%s}\n' "$1" "$2" "${3:+,$3}"; }
# its own stub tmux (the seat section above replaced the shared one): one claude pane, %7, captured from $T/realpane
mkdir -p "$T/binm"; cat > "$T/binm/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -S ]; then shift 2; fi
echo "tmux \$*" >> "$T/tmux.log"
case "\$*" in
  list-panes*) printf '%%7 4242 morpheus-topology claude\n' ;;
  "capture-pane -e -p -t %7") cat "$T/realpane" ;;
esac
EOF
chmod +x "$T/binm/tmux"
mreal() { PATH="$T/binm:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub \
  QUOTA_RESUME_PROC="$T/pf" QUOTA_RESUME_PROJECTS_DIR="$T/proj" python3 -I "$QR" > "$T/out" 2>&1; }
rstart() { fresh_state; : > "$T/tmux.log"; mreal; age 7200; : > "$T/tmux.log"; }
mk realpane 'Quota resets in 5m.' '❯ '; pfix claude --resume "$SIDX" --model opus
{ mrec m-1 claude-opus-5-5; mrec m-2 claude-haiku-5-5; mrec m-3 claude-opus-5-5 '"isSidechain":true'; mrec m-4 'qwen36-coder'; mrec m-5 '<synthetic>'; } > "$TX"
lbm 3 "opus:3:$RST" "haiku:0:$RST"; rstart; TZ=UTC mreal
t "REAL path: the model is the transcript's last claude- record (a sidechain, a failover and a <synthetic> record after it skipped): haiku, held, no key" bash -c 'grep -q "morpheus-topology (no seat for haiku until Fri 03:04)" <<<"$1" && [ "$2" = 0 ]' _ "$(L)" "$(sent)"
mrec m-6 claude-opus-5-5 >> "$TX"; rstart; mreal
t "REAL path: a later opus record: the lane is on opus now, resumed" bash -c 'grep -q "morpheus-topology (resumed)" <<<"$1" && [ "$2" = 3 ]' _ "$(L)" "$(sent)"
pfix claude --model haiku; rstart; TZ=UTC mreal
t "REAL path: no session id (no transcript), --model haiku on the command line: haiku, held" bash -c 'grep -q "morpheus-topology (no seat for haiku until Fri 03:04)" <<<"$1" && [ "$2" = 0 ]' _ "$(L)" "$(sent)"
pfix claude --model=claude-haiku-5-5; rstart; TZ=UTC mreal
t "REAL path: --model=<id> is read too" grep -q 'morpheus-topology (no seat for haiku until Fri 03:04)' <<<"$(L)"
pfix claude --resume "$SIDX"; { mrec m-7 qwen36-coder; mrec m-8 '<synthetic>'; } > "$TX"; rstart; mreal
t "REAL path: no claude- record and no --model: the default decides (resumed)" grep -q 'morpheus-topology (resumed)' <<<"$(L)"
{ mrec m-9 claude-haiku-5-5; printf '{"type":"assistant","uuid":"m-10","message":{"model":"claude-opus-5-5"\n'; printf '%s\n' 'not json "assistant"'; } > "$TX"
lbm 3 "opus:3:$RST" "haiku:0:$RST"; rstart; TZ=UTC mreal
t "REAL path: a truncated record and a line that is not JSON after the last good one: skipped, haiku read, held" bash -c 'grep -q "morpheus-topology (no seat for haiku until Fri 03:04)" <<<"$1" && [ "$2" = 0 ]' _ "$(L)" "$(sent)"
{ mrec m-11 claude-haiku-5-5; python3 -I -c 'print("{\"type\":\"assistant\",\"x\":" + "[" * 200000 + "]" * 200000 + "}")'; } > "$TX"
rstart; TZ=UTC mreal
t "REAL path: a deeply nested line (RecursionError in the JSON reader): no crash, the line published, haiku read, held" bash -c 'grep -q "morpheus-topology (no seat for haiku until Fri 03:04)" <<<"$1" && ! grep -q Traceback "$2"' _ "$(L)" "$T/out"
# the SEAT WALL's send path with opposing counts: the default 0, haiku 2, a haiku lane (--model): Enter is pressed
cp "$SEATFX" "$T/seatpane"; pfix claude --model haiku; lbm 0 "haiku:2:$RST"; sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"
PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub QUOTA_RESUME_PROC="$T/pf" QUOTA_RESUME_PROJECTS_DIR="$T/proj" QUOTA_RESUME_KEY_GAP=0 QUOTA_RESUME_READBACK=0 python3 -I "$QR" > "$T/out" 2>&1
t "SEAT WALL send path: default 0 but haiku 2, a haiku lane: continue typed, resumed" bash -c 'grep -qxF "tmux send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
lbm 3 "haiku:0:$RST"; sstart
TZ=UTC PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_FILE="$T/q.json" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub QUOTA_RESUME_PROC="$T/pf" QUOTA_RESUME_PROJECTS_DIR="$T/proj" QUOTA_RESUME_KEY_GAP=0 QUOTA_RESUME_READBACK=0 python3 -I "$QR" > "$T/out" 2>&1
t "…and the default 3 but haiku 0: no key at all, held per model" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: no seat for haiku until Fri 03:04)" <<<"$2"' _ "$T/tmux.log" "$(L)"


# ── W7 Fix 1 (Flow 7c51a434; realmwatch W7 seat-walls §3): a seat serving ends a wall's hold before the named reset
#    (two serving runs, 120 s apart), and wall resumes are capped per hour like failover turns ─────────────────────
shift_all() {  # shift_all <seconds>: every recorded stall's first sighting, resume time and serving_since that much older
  python3 -I -c 'import json, sys, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f))
    for v in d.values():
        if isinstance(v, dict):
            for k in ("first", "done_at", "serving_since"):
                if isinstance(v.get(k), (int, float)): v[k] -= float(sys.argv[2])
    json.dump(d, open(f, "w"))' "$S" "$1"
}
early() { cat "$S"/quota_resume.*.log 2>/dev/null | grep -c "would resume fx-early"; }
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
mk fx-early 'Quota resets in 1h 55m.' '❯ '; echo t1 > "$T/fx-early.turn"
fresh_state; live fx-early
t "W7-1: a wall naming 1h 55m, first sighting with a seat serving: it waits (one serving run is not two)" bash -c 'grep -qE "fx-early \(waits [0-9]+ s for the reset\)" <<<"$1" && [ "$2" = 0 ]' _ "$(line)" "$(early)"
shift_all 130; live fx-early
t "W7-1: a seat served on two runs 120 s apart: resumed before the named reset, and the line says so" bash -c 'grep -qF "fx-early (resumed: a seat serves before the notice'"'"'s reset)" <<<"$1" && [ "$2" = 1 ]' _ "$(line)" "$(early)"
quota '"live_seats":0,' "$(seat claude active 0.99 1)"
fresh_state; live fx-early; shift_all 130; live fx-early
t "W7-1 companion: no seat on either run: still held for the named reset, no key" bash -c 'grep -qE "fx-early \(waits [0-9]+ s for the reset\)" <<<"$1" && [ "$2" = 0 ]' _ "$(line)" "$(early)"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"; shift_all 130; live fx-early
t "W7-1 companion: the first run that sees a seat only starts the 120 s (no key yet)" bash -c 'grep -qE "fx-early \(waits [0-9]+ s for the reset\)" <<<"$1" && [ "$2" = 0 ]' _ "$(line)" "$(early)"
quota '"live_seats":0,' "$(seat claude active 0.99 1)"; shift_all 130; live fx-early
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"; live fx-early
t "W7-1 companion: a run with no seat in between starts the count again (serving, none, serving: no key)" bash -c 'grep -qE "fx-early \(waits [0-9]+ s for the reset\)" <<<"$1" && [ "$2" = 0 ]' _ "$(line)" "$(early)"
# the hourly cap: each new turn (a new transcript record) past its reset is resumed, three times; the fourth is held
fresh_state
for n in 1 2 3 4; do echo "cap-$n" > "$T/fx-early.turn"; live fx-early; age 7200; live fx-early; done
t "W7-1: wall resumes are capped per hour like failover turns (3 resumed, the fourth held, said so)" bash -c 'grep -qF "fx-early (3 resumes already this hour: held)" <<<"$1" && [ "$2" = 3 ]' _ "$(line)" "$(early)"
t "W7-1: the wall allowance is one list per pane (_resume:<socket>|<pane>|<shell pid>, r1 #5), shared with failover turns" grep -qE '"_resume:[^"|]+\|fx-early\|"' "$S"/quota_resume_state.*.json
rm -f "$T/fx-early.turn"
# the early hold asks about the PANE'S model (round 2 SHOULD): a haiku pane while only opus has a seat starts no count.
# Run A: opus 3, haiku 0. Run B, 130 s later: opus 3, haiku 2. B is the first run a seat served haiku, so it only
# starts the count; asking the default question (opus's seats) on A would end the hold on B after one haiku answer.
mk fx-ehk 'Quota resets in 1h 55m.' '❯ '; echo claude-haiku-5-5 > "$T/fx-ehk.model"; echo e1 > "$T/fx-ehk.turn"
lbm 3 "opus:3:$RST" "haiku:0:$RST"; fresh_state; live fx-ehk                          # A: a seat, but not for haiku
t "W7-1 per model: a haiku pane, opus 3 and haiku 0: it waits for the reset (no count started)" bash -c 'grep -qE "fx-ehk \(waits [0-9]+ s for the reset\)" <<<"$1" && ! grep -qs "\"serving_since\": [0-9]" "$2"/quota_resume_state.*.json' _ "$(line)" "$S"
lbm 3 "opus:3:$RST" "haiku:2:$RST"; shift_all 130; live fx-ehk                        # B: haiku serves, first time
t "W7-1 per model: haiku serves only from the next run: the count starts there, no early resume" bash -c 'grep -qE "fx-ehk \(waits [0-9]+ s for the reset\)" <<<"$1" && ! grep -qs "would resume fx-ehk" "$2"/quota_resume.*.log' _ "$(line)" "$S"
shift_all 130; live fx-ehk                                                            # C: haiku served on B and C
t "W7-1 per model control: haiku served on two runs 120 s apart: resumed early" grep -qF "fx-ehk (resumed: a seat serves before the notice's reset)" <<<"$(line)"
rm -f "$T/fx-ehk.turn" "$T/fx-ehk.model"


# ── W7 Fix 2: a wall with no turn mark (no transcript) is never held for ever: a full wait after its resume it is a
#    new turn, named "no transcript found", under the same hourly allowance ──────────────────────────────────────
nomark() { cat "$S"/quota_resume.*.log 2>/dev/null | grep -c "would resume fx-nomark"; }
quota '"live_seats":1,' "$(seat claude active 0.2 0.4)"
printf '%s\n' '● Working on it' '' '● API Error: Server is temporarily limiting requests (not your usage limit) · No account can serve this request for claude-opus-5-5.' '' '────────' '❯ ' '────────' > "$T/fx-nomark"
fresh_state; live fx-nomark; age 7200; live fx-nomark
t "W7-2: a wall with no transcript, past its wait: resumed once" bash -c '[ "$1" = 1 ]' _ "$(nomark)"
age 331; live fx-nomark
t "W7-2: still stalled a full wait (300 + 30 s) after that resume: a new turn, resumed again, not held for ever" bash -c '[ "$1" = 2 ]' _ "$(nomark)"
t "W7-2: the line names it: no transcript found for fx-nomark" grep -q 'no transcript found for fx-nomark: turns told apart by time' <<<"$(line)"
live fx-nomark
t "W7-2: a moment later: resumed once already (not typed into twice in a row)" bash -c 'grep -q "fx-nomark (resumed once already" <<<"$1" && [ "$2" = 2 ]' _ "$(line)" "$(nomark)"
age 331; live fx-nomark; age 331; live fx-nomark
t "W7-2: the hourly allowance ends it (3 resumes, then held)" bash -c 'grep -qF "fx-nomark (3 resumes already this hour: held)" <<<"$1" && [ "$2" = 3 ]' _ "$(line)" "$(nomark)"


# ── W7 Fix 3: the input box is read by pane_plain's rule: ESC[0;2m (reset, then faint) is ghost text, a bordered
#    `│ ❯` box is found, and real typed text still blocks ─────────────────────────────────────────────────────────
quota '"live_seats":1,' "$(seat claude active 0.2 0.4)"
mk fx-g02 'Quota resets in 5m.' "$(printf '❯ \033[2;7mT\033[0;2mry "fix the failing test"\033[0m')"
fresh_state; live fx-g02; seed; live fx-g02
t "W7-3: ghost text after ESC[0;2m (tmux's reset-then-faint) is not typed: resumed" bash -c 'grep -q "fx-g02 (resumed)" <<<"$1" && grep -q "would resume fx-g02" "$2"/quota_resume.*.log' _ "$(line)" "$S"
mk fx-real 'Quota resets in 5m.' "$(printf '❯ \033[0mhello')"
fresh_state; live fx-real; seed; live fx-real
t "W7-3 companion: real typed text (after ESC[0m) still blocks: never resumed, said so" bash -c 'grep -q "fx-real (typed text in its box)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
mk fx-mix 'Quota resets in 5m.' "$(printf '❯ \033[2mghost \033[0;2mstill ghost\033[0m typed')"
fresh_state; live fx-mix; seed; live fx-mix
t "W7-3 companion: typed text after faint text on the same line still blocks" grep -q "fx-mix (typed text in its box)" <<<"$(line)"
mk fx-border 'Quota resets in 5m.' '│ ❯ '
fresh_state; live fx-border; seed; live fx-border
t "W7-3: a box line behind a split border (│ ❯) is found: the pane is walled and resumed" bash -c 'grep -q "1 walled: fx-border (resumed)" <<<"$1"' _ "$(line)"
mk fx-btyped 'Quota resets in 5m.' '│ ❯ half typed'
fresh_state; live fx-btyped; seed; live fx-btyped
t "W7-3 companion: typed text behind a split border still blocks" grep -q "fx-btyped (typed text in its box)" <<<"$(line)"
mk fx-echo 'Quota resets in 5m.' "$(printf '❯ \033[2m/compact\033[0m')"
fresh_state; live fx-echo; seed; live fx-echo
t "W7-3 (supplement): a faint line cleared by the resume is logged with its words, never silent" bash -c 'grep -q "would resume fx-echo" "$1"/quota_resume.*.log && grep -qF "cleared dim box text fx-echo: '"'"'/compact'"'"'" "$1"/quota_resume.*.log' _ "$S"


# ── W7 xreview r1 ──────────────────────────────────────────────────────────────────────────────────────────────────
# #4: border characters are stripped only BEFORE the prompt glyph (and a frame's matching closer): `❯ |` is typed
mk fx-pipe 'Quota resets in 5m.' '❯ |'
fresh_state; live fx-pipe; seed; live fx-pipe
t "W7 r1 #4: '❯ |' is typed text: never resumed, said so" bash -c 'grep -q "fx-pipe (typed text in its box)" <<<"$1" && ! grep -qs "would resume" "$2"/quota_resume.*.log' _ "$(line)" "$S"
mk fx-fpipe 'Quota resets in 5m.' "$(printf '❯ \033[2mTry this\033[0m |')"
fresh_state; live fx-fpipe; seed; live fx-fpipe
t "W7 r1 #4: a '|' typed after faint text is typed text: never resumed" grep -q "fx-fpipe (typed text in its box)" <<<"$(line)"
mk fx-frame 'Quota resets in 5m.' '│ ❯   │'
fresh_state; live fx-frame; seed; live fx-frame
t "W7 r1 #4 control: an empty box framed on both sides (│ ❯ │) is empty: resumed" grep -q "1 walled: fx-frame (resumed)" <<<"$(line)"
mk fx-fbar 'Quota resets in 5m.' '│ ❯ | │'
fresh_state; live fx-fbar; seed; live fx-fbar
t "W7 r1 #4: a '|' inside a framed box is typed text" grep -q "fx-fbar (typed text in its box)" <<<"$(line)"

# #2: a serving_since this script's previous run did not write is no evidence: a planted past stamp ends no hold
planted() { python3 -I -c 'import json, sys, glob, time
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f))
    for v in d.values():
        if isinstance(v, dict) and "first" in v:
            v["serving_since"] = time.time() - 121; v["serving_run"] = "planted"
    json.dump(d, open(f, "w"))' "$S"; }
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
mk fx-plant 'Quota resets in 1h 55m.' '❯ '; echo p1 > "$T/fx-plant.turn"
quota '"live_seats":0,' "$(seat claude active 0.99 1)"; fresh_state; live fx-plant   # a first sighting with no seat
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"; planted; live fx-plant
t "W7 r1 #2: a planted serving_since 121 s old: no early resume on this run" bash -c 'grep -qE "fx-plant \(waits [0-9]+ s for the reset\)" <<<"$1" && ! grep -qs "would resume fx-plant" "$2"/quota_resume.*.log' _ "$(line)" "$S"
shift_all 130; live fx-plant
t "W7 r1 #2 control: two serving runs of its own 120 s apart still resume early" grep -qF "fx-plant (resumed: a seat serves before the notice's reset)" <<<"$(line)"
rm -f "$T/fx-plant.turn"

# #3: the pre-key seat check saying no clears serving_since: A serving, B serving early but no seat before the key,
#     C serving: C only starts the count again. B's two quota reads come from a stub ENDPOINT that answers its files
#     in order (serving, then no seat for every later GET). Round 2 BLOCKER: a FIFO writer left a process blocked on
#     the FIFO holding this suite's stdout open; the stub is one process, its output in a file, stopped by its pid.
cat > "$T/seqstub.py" <<'PY'
import http.server, sys
answers, n = [open(f, "rb").read() for f in sys.argv[2:]], [0]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = answers[min(n[0], len(answers) - 1)]; n[0] += 1
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        open(sys.argv[1], "a").write(f"GET {n[0]}\n")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "a").write(f"port {s.server_address[1]}\n")
s.serve_forever()
PY
mk fx-nokey 'Quota resets in 1h 55m.' '❯ '; echo n1 > "$T/fx-nokey.turn"
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"; cp "$T/q.json" "$T/q-yes.json"
quota '"live_seats":0,' "$(seat claude active 0.99 1)"; cp "$T/q.json" "$T/q-no.json"
cp "$T/q-yes.json" "$T/q.json"; fresh_state; live fx-nokey                          # A: serving, the count starts
shift_all 130; : > "$T/seq.log"
python3 -I "$T/seqstub.py" "$T/seq.log" "$T/q-yes.json" "$T/q-no.json" < /dev/null > /dev/null 2>&1 & SEQ=$!; STUB_PIDS="$STUB_PIDS $SEQ"
for _ in $(seq 50); do grep -q '^port ' "$T/seq.log" && break; sleep 0.1; done
SEQPORT=$(sed -n 's/^port //p' "$T/seq.log" | head -1)
t "W7 r1 #3: the sequenced quota stub is up" test -n "$SEQPORT"
env -u QUOTA_RESUME_QUOTA_FILE QUOTA_RESUME_QUOTA_URL="http://127.0.0.1:$SEQPORT/teamclaude/quota" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=fx-host \
  timeout 60 python3 -I "$QR" --fixture "$T/fx-nokey" < /dev/null > "$T/out" 2>&1     # B: early, then no seat
kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null
t "W7 r1 #3: B asked the stub twice (the early question, then the one before the key)" grep -qx 'GET 2' "$T/seq.log"
t "W7 r1 #3: the stub is stopped (no process left holding the suite's output)" bash -c '! kill -0 "$1" 2>/dev/null' _ "$SEQ"
t "W7 r1 #3: B (serving early, no seat before the key): held, no key" bash -c 'grep -q "fx-nokey (no seat can serve)" <<<"$1" && ! grep -qs "would resume fx-nokey" "$2"/quota_resume.*.log' _ "$(line quota-resume-fx-host)" "$S"
shift_all 130; live fx-nokey                                                         # C: serving
t "W7 r1 #3: C after B's no: the count starts again, no early resume" bash -c 'grep -qE "fx-nokey \(waits [0-9]+ s for the reset\)" <<<"$1" && ! grep -qs "would resume fx-nokey" "$2"/quota_resume.*.log' _ "$(line)" "$S"
rm -f "$T/fx-nokey.turn"

# ── W7 Oracle round 2 notes ───────────────────────────────────────────────────────────────────────────────────────
# Note 1: a pool wall whose footer says Claude Code resumes it by itself ("Continuing automatically at 1pm") is never
#   typed into, on the early path or after the reset: a key would cancel Claude Code's own resume (the seat path's rule).
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
printf '%s\n' '● Working on it' '' "$WALL Quota resets in 1h 55m." '' '────────' '❯ ' '────────' '  Continuing automatically at 1pm · Esc to cancel' > "$T/fx-cont"
echo c1 > "$T/fx-cont.turn"
fresh_state; live fx-cont; shift_all 130; live fx-cont
t "r2 note 1: a pool wall Claude Code resumes itself, a seat on two runs: no early key, named with its time" bash -c 'grep -qF "fx-cont (Claude Code resumes it at 1pm: not typed into)" <<<"$1" && ! grep -qs "would resume fx-cont" "$2"/quota_resume.*.log' _ "$(line)" "$S"
seed; live fx-cont
t "r2 note 1: …and past the notice's reset: still no key" bash -c 'grep -qF "fx-cont (Claude Code resumes it at 1pm: not typed into)" <<<"$1" && ! grep -qs "would resume fx-cont" "$2"/quota_resume.*.log' _ "$(line)" "$S"
rm -f "$T/fx-cont.turn"
# Note 3: faint text in the box is typed over on the pool path only when the box is positively the composer
#   (not_a_composer, the seat path's rule): a faint menu option, plain ESC[2m or ESC[0;2m, is held.
for sgr in '2' '0;2'; do
  mk fx-fmenu 'Quota resets in 5m.' "$(printf '❯ \033[%sm1. Yes\033[0m' "$sgr")"
  fresh_state; live fx-fmenu; seed; live fx-fmenu
  t "r2 note 3: ESC[${sgr}m'1. Yes' in the box on the pool path: a menu option, never typed over" bash -c 'grep -qF "fx-fmenu (its line is shaped like a menu option: not typed into)" <<<"$1" && ! grep -qs "would resume fx-fmenu" "$2"/quota_resume.*.log' _ "$(line)" "$S"
done
mk fx-fok 'Quota resets in 5m.' "$(printf '❯ \033[0;2mTry asking about the tests\033[0m')"
fresh_state; live fx-fok; seed; live fx-fok
t "r2 note 3 control: an ESC[0;2m placeholder in a framed composer is still typed over" grep -qF "1 walled: fx-fok (resumed)" <<<"$(line)"
# Note 2: an endpoint that accepts and never answers costs one timeout per RUN, not one per held wall: after the first
#   unanswered ask the run's other panes get the same doubt without asking again.
cat > "$T/hangstub.py" <<'PY'
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(16)
open(sys.argv[1], "a").write(f"port {s.getsockname()[1]}\n")
held = []
while True:
    c, _ = s.accept(); held.append(c); open(sys.argv[1], "a").write("conn\n")
PY
: > "$T/hang.log"
python3 -I "$T/hangstub.py" "$T/hang.log" < /dev/null > /dev/null 2>&1 & HANG=$!; STUB_PIDS="$STUB_PIDS $HANG"
for _ in $(seq 50); do grep -q '^port ' "$T/hang.log" && break; sleep 0.1; done
HPORT=$(sed -n 's/^port //p' "$T/hang.log" | head -1)
for n in 1 2 3; do mk "fx-hang$n" 'Quota resets in 1h 55m.' '❯ '; echo "h$n" > "$T/fx-hang$n.turn"; done
fresh_state
hs=$(date +%s)
env -u QUOTA_RESUME_QUOTA_FILE QUOTA_RESUME_QUOTA_URL="http://127.0.0.1:$HPORT/teamclaude/quota" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=fx-host \
  timeout 60 python3 -I "$QR" --fixture "$T/fx-hang1" "$T/fx-hang2" "$T/fx-hang3" < /dev/null > "$T/out" 2>&1
he=$(( $(date +%s) - hs ))
kill "$HANG" 2>/dev/null; wait "$HANG" 2>/dev/null
t "r2 note 2: a hung endpoint, three held walls: asked once in the run ($(grep -c '^conn' "$T/hang.log") connections, ${he} s)" bash -c '[ "$(grep -c "^conn" "$1")" = 1 ] && [ "$2" -lt 12 ]' _ "$T/hang.log" "$he"
t "r2 note 2: …every pane still held, waiting for its reset" bash -c 'for n in 1 2 3; do grep -qE "fx-hang$n \(waits [0-9]+ s for the reset\)" <<<"$1" || exit 1; done' _ "$(line quota-resume-fx-host)"
rm -f "$T"/fx-hang?.turn

# #5: the allowance belongs to the tmux server AND the pane: three resumes on socket A hold A's pane, not B's
#     unrelated pane of the same id; a pane-id-only list from before is not imported
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
mk fx-s7 'Quota resets in 5m.' '❯ '; fresh_state
for n in 1 2 3 4; do echo "sa-$n" > "$T/fx-s7.turn"; QUOTA_RESUME_TMUX_SOCKET="$T/a.sock" live fx-s7; age 7200; QUOTA_RESUME_TMUX_SOCKET="$T/a.sock" live fx-s7; done
t "W7 r1 #5 control: socket A, a fourth turn: held at the cap" bash -c 'grep -qF "fx-s7 (3 resumes already this hour: held)" <<<"$1" && [ "$(grep -c "would resume fx-s7" "$2"/quota_resume.*.log)" = 3 ]' _ "$(line)" "$S"
echo "sb-1" > "$T/fx-s7.turn"; QUOTA_RESUME_TMUX_SOCKET="$T/b.sock" live fx-s7; age 7200; QUOTA_RESUME_TMUX_SOCKET="$T/b.sock" live fx-s7
t "W7 r1 #5: socket B, a pane of the same id: not held by A's history, resumed" bash -c 'grep -q "fx-s7 (resumed)" <<<"$1" && [ "$(grep -c "would resume fx-s7" "$2"/quota_resume.*.log)" = 4 ]' _ "$(line)" "$S"
fresh_state; echo "old-1" > "$T/fx-s7.turn"
python3 -I -c 'import json, sys, time
json.dump({"_failover:fx-s7": [time.time() - 60, time.time() - 50, time.time() - 40]}, open(sys.argv[1] + "/quota_resume_state." + sys.argv[2] + ".json", "w"))' "$S" "$(python3 -I -c 'import socket; print(socket.gethostname())')"
live fx-s7; age 7200; live fx-s7
t "W7 r1 #5: a pane-id-only _failover list (no server, no incarnation) is not imported: resumed" grep -q "fx-s7 (resumed)" <<<"$(line)"
rm -f "$T/fx-s7.turn"

# #1: the SEAT-WALL path is charged and checked against the same hourly allowance: four seat resumes in an hour,
#     the fourth held; three wall resumes, then a seat wall on the same pane: held
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
age_seat() { python3 -I -c 'import json, sys, time, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f))
    for k in list(d):
        if k.startswith("_seat:"): d[k] = time.time() - 1801   # past the 30-min retry (#514), still inside the hour
    json.dump(d, open(f, "w"))' "$S"; }
cp "$SEATFX" "$T/seatpane"; sstart; echo typed > "$T/gap-mode"; working_pane "$T/seatpane.second"
for n in 1 2 3 4; do rm -f "$T/cap.count"; sreal; age_seat; done
t "W7 r1 #1: four seat walls in an hour: three resumes (the text, then Enter), the fourth held at the cap" bash -c '[ "$(grep -c "^tmux send-keys -t %7 Enter" "$1")" = 3 ] && [ "$(grep -c "^tmux send-keys" "$1")" = 6 ] && grep -qF "fx-seat (seat wall: 3 resumes already this hour: held)" <<<"$2"' _ "$T/tmux.log" "$(L)"
sstart; working_pane "$T/seatpane.second"
python3 -I -c 'import json, os, sys, time
k = "_resume:" + sys.argv[3] + "|%7|4242"
json.dump({k: [time.time() - 300, time.time() - 200, time.time() - 100]}, open(sys.argv[1] + "/quota_resume_state." + sys.argv[2] + ".json", "w"))' "$S" "$(python3 -I -c 'import socket; print(socket.gethostname())')" "/tmp/tmux-$(id -u)/default"
rm -f "$T/cap.count"; sreal
t "W7 r1 #1: three wall resumes this hour, then a seat wall on that pane: held, no key" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -qF "fx-seat (seat wall: 3 resumes already this hour: held)" <<<"$2"' _ "$T/tmux.log" "$(L)"

# ── 2026-12-18 (Sen 19:5x; TOOLING-FRICTION 2026-12-18 19:14, 338abd8): A FAINT BOX IS A PLACEHOLDER ──────────────
# morpheus-raven (serialhub %2) stopped its turn at 19:12:29 on Claude Code's per-seat notice, footer "Usage limit
# reached · limit resets 10pm", while /teamclaude/quota read live_seats 6. At 19:13:31 this script pressed Enter "on
# the line in its box" and read back "bounced": the box held only Claude Code's faint placeholder (its predicted next
# prompt), and Enter on a placeholder sends nothing (no user record reached the lane's transcript at 19:13:31). It
# then held the pane for its retry interval; the lead typed continue by hand at 19:13:48 and the lane went straight
# on. The faint text in a walled COMPOSER is a placeholder (the predicted prompt, or "Resend your message to try
# again"), never a message that can be resent, so a faint box is typed into like an empty one (12-19: only when
# not_a_composer finds it the composer; a faint menu reads ghost too): "continue", the gap,
# Enter. At most once per 30 min per pane (Sen). With live_seats 0 nothing is typed, as before.
# No capture of tonight's pane was saved (searched serialhub and familiar; the footer is not in tmux history), so the
# fixture is the real 12-05 capture, whose faint line is the same kind of placeholder, with tonight's reset time.
# The quota comes from a fake ENDPOINT here (QUOTA_RESUME_QUOTA_URL), not the file seam: the real HTTP read path.
sed 's/limit resets 1pm/limit resets 10pm/' "$SEATFX" > "$T/seatpane-1218"
t "tonight's fixture: a faint placeholder in the box (ghost) under the 10pm notice in the footer" bash -c '[ "$(python3 -I "$1" --state < "$2")" = ghost ] && awk "/❯/ {b=NR} /Usage limit reached.*limit resets 10pm/ {n=NR} END {exit !(b && n && n > b)}" "$2"' _ "$ROOT/scripts/lib/pane_plain.py" "$T/seatpane-1218"
mkdir -p "$T/www/teamclaude"
python3 -I -u -m http.server --bind 127.0.0.1 --directory "$T/www" 0 > "$T/www.log" 2>&1 &
WWW=$!
for _ in $(seq 50); do grep -q 'port [0-9]' "$T/www.log" && break; sleep 0.1; done
PORT=$(sed -n 's/.* port \([0-9][0-9]*\).*/\1/p' "$T/www.log" | head -1)
t "the fake quota endpoint is up" test -n "$PORT"
endpoint() { printf '{"live_seats":%s,"accounts":[]}' "$1" > "$T/www/teamclaude/quota"; }
ureal() { PATH="$T/bin:$PATH" QUOTA_RESUME_QUOTA_URL="http://127.0.0.1:$PORT/teamclaude/quota" QUOTA_RESUME_STATE_DIR="$S" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=serialhub QUOTA_RESUME_PROC="$T/noclaude" QUOTA_RESUME_KEY_GAP=0 QUOTA_RESUME_READBACK=0 python3 -I "$QR" > "$T/out" 2>&1; }
seat_age() { python3 -I -c 'import json, sys, time, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f))
    for k in list(d):
        if k.startswith("_seat:"): d[k] = time.time() - int(sys.argv[2])
    json.dump(d, open(f, "w"))' "$S" "$1"; }
endpoint 6; cp "$T/seatpane-1218" "$T/seatpane"
sstart; echo typed > "$T/gap-mode"; echo 4 > "$T/second-from"; working_pane "$T/seatpane.second"; ureal
t "TONIGHT: a placeholder in the box, live_seats 6 at the endpoint: continue is typed, then Enter, resumed" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "^tmux send-keys -t %7 -l continue (seat wall) \[" "$1" && grep -qxF "tmux send-keys -t %7 Enter" "$1" && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
t "…and the log says so" grep -qs 'resumed %7 (claude) from a seat wall: continue typed' "$S/quota_resume.$(hostname).log"
t "…the endpoint was asked (the real HTTP read)" grep -q 'GET /teamclaude/quota' "$T/www.log"
: > "$T/tmux.log"; rm -f "$T/cap.count"; seat_age 660; ureal
t "once per 30 min per pane: 11 min later no key, the next try named" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: tried 11 min ago, next try in 19 min)" <<<"$2"' _ "$T/tmux.log" "$(L)"
: > "$T/tmux.log"; rm -f "$T/cap.count"; seat_age 1801; ureal
t "…and after 30 min it is typed into again" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 2 ] && grep -q "fx-seat (seat wall: continue typed, resumed)" <<<"$2"' _ "$T/tmux.log" "$(L)"
sstart; echo typed > "$T/gap-mode"; ureal   # no second pane: the read-back shows the same placeholder under the notice
t "a placeholder pane still walled after continue: bounced, next try in 30 min" grep -q "fx-seat (seat wall: continue typed, bounced: the notice is still up, next try in 30 min)" <<<"$(L)"
# the perturbation Sen named: with live_seats 0 nothing is typed, the pane is held and named
endpoint 0; sstart; echo typed > "$T/gap-mode"; ureal
t "PERTURBATION: live_seats 0 at the endpoint: no key at all, held, named" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: no seat can serve)" <<<"$2"' _ "$T/tmux.log" "$(L)"
kill "$WWW" 2>/dev/null; wait "$WWW" 2>/dev/null
sstart; echo typed > "$T/gap-mode"; ureal
t "the endpoint down: no key, a connection fault, never a usage wall" bash -c '[ "$(grep -c "^tmux send-keys" "$1")" = 0 ] && grep -q "fx-seat (seat wall: TeamClaude not answering (URLError): a connection fault, not a usage limit)" <<<"$2"' _ "$T/tmux.log" "$(L)"

# ── 2026-12-22 (Sen 19:2x, Flow 6b75702e): state and log default OUT of the synced tree ─────────────────────────
# Beside the script they were rewritten every 2 min in scripts/ of a Syncthing'd tree, and every peer pulled each write.
QH=$(hostname); QD=$(dirname "$QR")
mk fx-xdg 'Quota resets in 5m.' '❯ '
dlive() {  # a real run with NO state-dir seam, so the default decides; "$@" = more env options/assignments
  env -u QUOTA_RESUME_STATE_DIR "$@" QUOTA_RESUME_QUOTA_FILE="$T/q.json" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=fx-host \
    python3 -I "$QR" --fixture "$T/fx-xdg" > "$T/out" 2>&1
}
rm -f -- "$QD"/quota_resume_state.* "$QD"/quota_resume.*.log
dlive XDG_STATE_HOME="$T/x1"; S="$T/x1/dreamteam/quota-resume" seed; dlive XDG_STATE_HOME="$T/x1"   # the 2nd run resumes: it logs
t "no state-dir seam: the state goes under XDG_STATE_HOME/dreamteam/quota-resume" test -f "$T/x1/dreamteam/quota-resume/quota_resume_state.$QH.json"
t "…the log beside it" test -f "$T/x1/dreamteam/quota-resume/quota_resume.$QH.log"
t "…nothing beside the script" bash -c '[ -z "$(ls "$1"/quota_resume_state.* "$1"/quota_resume.*.log 2>/dev/null)" ]' _ "$QD"
t "…and the dir is the owner's alone (0700)" bash -c '[ "$(stat -c %a "$1" 2>/dev/null)" = 700 ]' _ "$T/x1/dreamteam/quota-resume"
mkdir -p "$T/h"
dlive -u XDG_STATE_HOME HOME="$T/h"
t "no XDG_STATE_HOME either: ~/.local/state/dreamteam/quota-resume" test -f "$T/h/.local/state/dreamteam/quota-resume/quota_resume_state.$QH.json"
env -u QUOTA_RESUME_STATE_DIR XDG_STATE_HOME="$T/x3" QUOTA_RESUME_QUOTA_FILE="$T/q.json" python3 -I "$QR" --dry-run --fixture "$T/fx-xdg" >/dev/null 2>&1
t "a dry run creates no state dir" test ! -e "$T/x3"
# the move: this host's old file beside the script is carried over once, then removed; another host's is left alone
python3 -I -c 'import json, sys, time; json.dump({"_seat:fx-old": time.time()}, open(sys.argv[1], "w"))' "$QD/quota_resume_state.$QH.json"
echo '{}' > "$QD/quota_resume_state.otherhost.json"
dlive XDG_STATE_HOME="$T/x2"
t "this host's old state beside the script is carried into the new dir" grep -q '_seat:fx-old' "$T/x2/dreamteam/quota-resume/quota_resume_state.$QH.json"
t "…and removed from beside the script once the new one is written" test ! -e "$QD/quota_resume_state.$QH.json"
t "…another host's old file is left alone (its own host moves it)" test -e "$QD/quota_resume_state.otherhost.json"
rm -f -- "$QD/quota_resume_state.otherhost.json"


exit $fail
