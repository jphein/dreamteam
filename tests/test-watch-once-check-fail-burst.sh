#!/usr/bin/env bash
# dreamteam - tests/test-watch-once-check-fail-burst.sh: CHECK fails that arrive together all reach the reader of watch-once.sh.
# It stopped at its first line and closed the pipe, while the followers had already recorded the other fails as announced: of
# 6 fails that arrived together 1 to 3 were printed, and the rest came back only when their detail changed.
# Hermetic: watch-once.sh runs WHOLE from a copy of the tree under test; its sen-watch.sh is the real follower block alone (no
# plan-chat, no mail); `ssh` and the journal are stand-ins; state in a temp dir.
# Run standalone:  bash tests/test-watch-once-check-fail-burst.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got: $(printf '%s' "$2" | head -c 300 | tr '\n' '|'))"; }
R="$TMP/tree"; mkdir -p "$R/scripts" "$TMP/bin" "$TMP/net" "$TMP/home"
cp -r "$ROOT/scripts/lib" "$R/scripts/"; cp "$ROOT/scripts/watch-once.sh" "$R/scripts/"
sed -n -e '/^lineout() {/,/^}/p' -e '/^emit_seen() {/,/^}/p' -e '/^plan_chat_loop() {/,/^}/p' -e '/^# CF-BEGIN/,/^# CF-END/p' "$ROOT/scripts/sen-watch.sh" > "$R/scripts/sen-watch.sh"
printf 'eval "${EXTRA:-}"\nwait\n' >> "$R/scripts/sen-watch.sh"
cat > "$TMP/bin/ssh" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do [ -e "$NET/$a.txt" ] && h=$a; done
cat "$NET/$h.txt"; exec sleep 300
EOF
chmod +x "$TMP/bin/ssh"
export PATH="$TMP/bin:$PATH" NET="$TMP/net" HOME="$TMP/home" CHECK_FAIL_TEST_MODE=1 SEN_WATCH_MUTED_FILE="$TMP/muted" SEN_WATCH_CHECK_SRC="cat $TMP/net/local.lines; exec sleep 300"
L() { printf '2026-12-14T08:%02d:00.000000-08:00 h bash[42]: CHECK %s %s · %s · daily\n' "$1" "$2" "$3" "$4"; }
recorded() { python3 -I - "$1" <<'PY'
import glob, json, sys
for f in glob.glob(sys.argv[1] + "/check-fail-state.json") + glob.glob(sys.argv[1] + "/hosts/*/check-fail-state.json"):
    h = f.split("/hosts/")[1].split("/")[0] if "/hosts/" in f else "-"
    for k, v in json.load(open(f)).items():
        if v[2].startswith("fail "): print(h, k)
PY
}
printed() { sed -nE 's/^\[check-fail\] CHECK ([^ ]+) fail .* daily( \(on ([^)]+)\))?$/\3 \1/p' "$1" | sed 's/^ /- /'; }
once() { mkdir -p "$TMP/$1"; SEN_WATCH_STATE="$TMP/$1" timeout "${2:-20}" bash "$R/scripts/watch-once.sh" sen 2>> "$TMP/$1.err"; }
burst() {   # burst <name> <state> <how many>: watch-once.sh again and again, as the lead runs it, until every fail was printed (8 at most)
  local i lost=0; : > "$TMP/$2.out"
  for i in 1 2 3 4 5 6 7 8; do
    once "$2" >> "$TMP/$2.out"
    [ -z "$(comm -13 <(printed "$TMP/$2.out" | sort) <(recorded "$TMP/$2" | sort))" ] || lost=$((lost + 1))
    [ "$(printed "$TMP/$2.out" | sort -u | wc -l)" -lt "$3" ] || break
    [ "$lost" = 0 ] || break
  done
  eq "$1: no fail is recorded as announced and not printed" "$(comm -13 <(printed "$TMP/$2.out" | sort) <(recorded "$TMP/$2" | sort) | tr '\n' ' ')" ""
  eq "$1: every fail is printed, each once" "$(printed "$TMP/$2.out" | wc -l) $(printed "$TMP/$2.out" | sort -u | wc -l)" "$3 $3"
}
for i in 1 2 3 4 5 6; do L "$i" "disk-$i" fail full; done > "$NET/local.lines"
for r in 1 2 3; do burst "six on this host, run $r" "a$r" 6; done
: > "$NET/local.lines"; mkdir -p "$TMP/home/.config/dreamteam"
for h in ha hb hc hd he hf; do echo "$h"; L 1 disk fail full > "$NET/$h.txt"; done > "$TMP/home/.config/dreamteam/check-fail-hosts"
for r in 1 2 3; do burst "one on each of six hosts, run $r" "b$r" 6; done
rm "$TMP/home/.config/dreamteam/check-fail-hosts"

# what follows the first line goes through the same rules, and the watch still ends at once
{ L 1 disk-1 fail full; L 2 known fail full; L 3 disk-3 fail full; } > "$NET/local.lines"; echo known > "$TMP/muted"
once c > "$TMP/c.out"
eq "a muted fail between two: both others are printed" "$(printed "$TMP/c.out" | tr '\n' ' ')" "- disk-1 - disk-3 "
grep -q 'CHECK known fail .*(muted)' "$TMP/c.err" && pass "a muted fail after the first line is still muted" || fail "a muted fail after the first line is still muted"
: > "$NET/local.lines"; t0=$(date +%s%N)
EXTRA='printf "%s\n" "first event" "[check-fail] CHECK x fail · a" "second event" "[check-fail] CHECK x fail · a" "[check-fail] CHECK y fail · b"; sleep 300' once d > "$TMP/d.out"; rc=$?; ms=$((($(date +%s%N) - t0) / 1000000))
eq "behind another event the fails are printed too, a repeat and any other line are not" "$rc $(tr '\n' '|' < "$TMP/d.out")" "0 first event|[check-fail] CHECK x fail · a|[check-fail] CHECK y fail · b|"
[ "$ms" -lt 8000 ] && pass "the watch ends by itself, not when its sources do" || fail "the watch ends by itself, not when its sources do ($ms ms)"
t0=$(date +%s%N); EXTRA='setsid bash -c "trap \"\" TERM; while sleep 0.2; do date +%N; done" & sleep 300' once e > "$TMP/e.out"; ms=$((($(date +%s%N) - t0) / 1000000))
[ "$ms" -lt 12000 ] && [ -s "$TMP/e.out" ] && pass "a source that ignores TERM and goes on writing does not hold it" || fail "a source that ignores TERM and goes on writing does not hold it ($ms ms)"
EXTRA='echo "first event"; sleep 2.5; echo "[check-fail] CHECK late fail · a"; sleep 300' once f > "$TMP/f.out"
eq "the first event ends the sources: a fail 2.5 s later is the next watch's" "$(cat "$TMP/f.out")" "first event"
# the sources that mark a line once its write succeeded: while the pipe is read to its end every write succeeds
for s in sent squire; do
  export S=$s; : > "$TMP/h$s.out"
  for i in 1 2 3 4 5 6; do   # the loop of sen-watch.sh around its real emit_seen
    EXTRA='seen="$SEN_WATCH_STATE/seen"; touch "$seen"; ( while true; do for l in 1 2 3 4 5 6; do grep -qxF -- "$l" "$seen" || emit_seen "$seen" "$l" "[$S] line $l"; done; sleep 60; done ) &' once "h$s" 6 >> "$TMP/h$s.out"
    [ "$(wc -l < "$TMP/h$s/seen")" -lt 6 ] || break
  done
  eq "six [$s] lines of one poll: each is marked, and each is printed" "$(wc -l < "$TMP/h$s/seen") $(grep -c "^\[$s\] line" "$TMP/h$s.out") $(sort -u "$TMP/h$s.out" | grep -c "^\[$s\] line")" "6 6 6"
done
printf '#!/usr/bin/env bash\necho "plan-chat watch: listening"; printf "%%s\\n" "one" "two" "three"; exec sleep 300\n' > "$TMP/bin/plan-chat-stub"; chmod +x "$TMP/bin/plan-chat-stub"
EXTRA='plan_chat_loop plan-chat-stub "$SEN_WATCH_STATE" &' once i > "$TMP/i.out"
eq "a [plan-chat] message of three lines is printed whole, and its end is no event" "$(tr '\n' '|' < "$TMP/i.out")" "[plan-chat] one|[plan-chat] two|[plan-chat] three|"
# a [plan-chat] message that plan-chat has written and marked, still in the loop's two stages when another source's event ends
# the watch. sen-watch.sh's own line starts the loop (its wrapper sends the TERM); only plan-chat is a stub
export PC_N PC_LEN
PCRUN='export -f lineout plan_chat_loop; DWP=$CF_DIR/die-with-parent.py; STATE=$SEN_WATCH_STATE; '"$(grep '^DIE_WITH_PARENT_PPID=.*plan_chat_loop ' "$ROOT/scripts/sen-watch.sh")"'
until [ -e "$SEN_WATCH_STATE/marked" ]; do sleep 0.01; done; echo "first event"; sleep 300'
cat > "$TMP/bin/pc-waiting" <<'EOF'
#!/usr/bin/env bash
for ((i = 0; i < PC_N; i++)); do printf "%0${PC_LEN}d\n" "$i" || exit 1; done; echo x > "$SEN_WATCH_STATE/marked"; exec sleep 300
EOF
mkdir "$TMP/slow"; cat > "$TMP/slow/python3" <<'EOF'
#!/usr/bin/env bash
[ "${LINEOUT_P:-}" != "[plan-chat] " ] || sleep 0.3
exec "$REAL_PY" "$@"
EOF
chmod +x "$TMP/bin/pc-waiting" "$TMP/slow/python3"
for i in 0 1 2 3; do PC_N=1 PC_LEN=9 PLAN_CHAT="$TMP/bin/pc-waiting" EXTRA="$PCRUN" once "k$i" > "$TMP/k$i.out"; done
eq "a waiting [plan-chat] message and another event, four starts: each message marked is printed" "$(cat "$TMP"/k?/marked | wc -l) $(cat "$TMP"/k?.out | grep -c '^\[plan-chat\] 000000000$')" "4 4"
# 28 long lines while the last stage is slow to start: a pipe holds 16 of them, so the reader still has 12 to pass on
REAL_PY=$(command -v python3) PATH="$TMP/slow:$PATH" PC_N=28 PC_LEN=3000 PLAN_CHAT="$TMP/bin/pc-waiting" EXTRA="$PCRUN" once j > "$TMP/j.out"
eq "what is still in both stages is printed too" "$(wc -l < "$TMP/j/marked") $(grep -c '^\[plan-chat\] 0*[0-9]*$' "$TMP/j.out") $(grep -c '^first event$' "$TMP/j.out")" "1 28 1"
# a frozen wrapper passes no TERM on and KILLs nothing, so only the drain's own limit ends the reading
EXTRA='echo "first event"; kill -STOP $PPID; while sleep 0.2; do echo "[check-fail] CHECK n fail · $((++n))"; done' once g > "$TMP/g.out"; rc=$?
eq "a frozen wrapper and a source that goes on do not hold the watch" "$rc $(head -n 1 "$TMP/g.out")" "0 first event"
# a fail written while the TERM is under way (the deduper finishes its print and its record) still passes the last writer
cat > "$TMP/late.sh" <<'EOF'
trap 'trap "" TERM; sleep 0.4; echo "a fail recorded as announced"; exit 0' TERM
echo up; while :; do sleep 0.1; done
EOF
( set +u; eval "$(sed -n -e '/^lineout() {/,/^}/p' -e '/^CF_RUN=/p' "$ROOT/scripts/sen-watch.sh")"; export -f lineout
  python3 -I "$ROOT/scripts/lib/die-with-parent.py" -- bash -c "$CF_RUN" "$TMP/late.sh" > "$TMP/late.out" & p=$!
  for _ in $(seq 100); do [ -s "$TMP/late.out" ] && break; sleep 0.1; done; kill -TERM "$p"; wait "$p" )
eq "a fail written while the watch is being ended passes the last writer" "$(tr '\n' '|' < "$TMP/late.out")" "up|a fail recorded as announced|"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
