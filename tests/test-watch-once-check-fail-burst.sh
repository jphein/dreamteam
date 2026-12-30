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
sed -n -e '/^lineout() {/,/^}/p' -e '/^# CF-BEGIN/,/^# CF-END/p' "$ROOT/scripts/sen-watch.sh" > "$R/scripts/sen-watch.sh"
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
once() { SEN_WATCH_STATE="$TMP/$1" timeout "${2:-20}" bash "$R/scripts/watch-once.sh" sen 2>> "$TMP/$1.err"; }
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
EXTRA='printf "%s\n" "first event" "second event" "first event"; sleep 300' once d > "$TMP/d.out"; rc=$?; ms=$((($(date +%s%N) - t0) / 1000000))
eq "any event already in the pipe is printed, a repeat is not" "$rc $(tr '\n' '|' < "$TMP/d.out")" "0 first event|second event|"
[ "$ms" -lt 8000 ] && pass "the watch ends by itself, not when its sources do" || fail "the watch ends by itself, not when its sources do ($ms ms)"
t0=$(date +%s%N); EXTRA='setsid bash -c "trap \"\" TERM; while sleep 0.2; do date +%N; done" & sleep 300' once e > "$TMP/e.out"; ms=$((($(date +%s%N) - t0) / 1000000))
[ "$ms" -lt 12000 ] && [ -s "$TMP/e.out" ] && pass "a source that ignores TERM and goes on writing does not hold it" || fail "a source that ignores TERM and goes on writing does not hold it ($ms ms)"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
