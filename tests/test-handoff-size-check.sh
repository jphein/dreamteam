#!/usr/bin/env bash
# CHECK handoff-size (scripts/handoff-size-check.sh, Flow row 45b17c44) on fixture HANDOFFs listed in a fixture
# config's host overlay, a private checks dir and a fixed host name: ok under and AT the limit, warn over it (the line
# names the lane, the file and its size, and says when the file cannot be rotated), the limit is a setting, a missing
# file / a symlink / a directory / nothing listed / a bad config is a fail and never an ok, fail wins over warn, the
# line has exactly three segments, the name carries the host off familiar, a bad argument is 22, a line that cannot
# be published is 1. Units: 1 KB = 1000 bytes, as in CHECK claude-md-size.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="${HANDOFF_SIZE_SCRIPT:-$ROOT/scripts/handoff-size-check.sh}"
export PYTHONDONTWRITEBYTECODE=1
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-handoff-size.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
export PYTHONPYCACHEPREFIX="$T/pyc"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' in: $2)" ;; *) ok "$1" ;; esac; }

W="$T/w"; mkdir -p "$W" "$T/checks"
printf '{"handoffRotation": {"enabled": true, "maxResumeLines": 200, "warnKB": 150, "lanes": {}}}\n' > "$T/config.json"
overlay() { printf '%s\n' "$1" > "$T/config.testhost.json"; }
lanes() {   # lanes '"a": ["p"], …'
  overlay '{"handoffRotation": {"lanes": {'"$1"'}}}'
}
run() {   # run [args…] : the line in $OUT, rc in $RC
  OUT=$(env CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_CONFIG="$T/config.json" DREAMTEAM_HOST=testhost \
        DREAMTEAM_CHECK_HOST="${CH:-familiar}" DREAMTEAM_CHECKS_DIR="${CD:-$T/checks}" timeout 30 bash "$CHK" "$@" 2>&1); RC=$?
}
mk() {   # mk <file> <bytes> [resume|plain]: a file of exactly <bytes> bytes, a RESUME heading on top unless plain
  local head='## RESUME 10:00\n'; [ "${3:-resume}" = plain ] && head='## STATE 10:00\n'
  { printf "$head"; head -c $(( $2 - ${#head} + 1 )) /dev/zero | tr '\0' 'x'; } > "$1"
}
mk "$W/HANDOFF-small.md" 12000; mk "$W/HANDOFF-at.md" 150000; mk "$W/HANDOFF-over.md" 150001
mk "$W/HANDOFF-big.md" 213000 plain
chk "control: fixture sizes" "$(stat -c %s "$W/HANDOFF-small.md" "$W/HANDOFF-at.md" "$W/HANDOFF-over.md" | tr '\n' ' ')" "12000 150000 150001 "

# 1 under, at and over the limit
lanes '"lanea": ["'"$W"'/HANDOFF-small.md"]'
run; chk "under: rc 0" "$RC" 0
has "under: ok, lane, size, limit" "$OUT" "CHECK handoff-size ok · 1 HANDOFF, largest lanea HANDOFF-small.md 12 KB, limit 150 KB · "
chk "under: the published file holds the line" "$(cat "$T/checks/handoff-size.line")" "$OUT"
lanes '"lanea": ["'"$W"'/HANDOFF-at.md"]'
run; has "at the limit (150000 bytes): ok" "$OUT" "CHECK handoff-size ok · "
lanes '"lanea": ["'"$W"'/HANDOFF-over.md"]'
run; chk "over: rc 0 (a line was published)" "$RC" 0
has "over (150001 bytes): warn naming lane, file and size" "$OUT" "CHECK handoff-size warn · over the 150 KB limit: lanea HANDOFF-over.md 150 KB"
hasnt "over with a RESUME heading on top: no 'cannot rotate' note" "$OUT" "not rotated"
# 2 one line, every listed file in it; a file that cannot rotate says so
lanes '"lanea": ["'"$W"'/HANDOFF-small.md", "'"$W"'/HANDOFF-over.md"], "laneb": ["'"$W"'/HANDOFF-big.md"]'
run
has "two over: lane a named" "$OUT" "lanea HANDOFF-over.md 150 KB"
has "two over: lane b named, with why it is not rotated" "$OUT" "laneb HANDOFF-big.md 213 KB (no RESUME heading at the top: not rotated)"
hasnt "two over: the small file is not in the warn list" "$OUT" "HANDOFF-small.md"
chk "one line only" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" 1
chk "exactly three segments" "$(printf '%s' "$OUT" | awk -F' · ' '{print NF}')" 3
# 3 the limit is a setting (warnKB)
overlay '{"handoffRotation": {"warnKB": 10, "lanes": {"lanea": ["'"$W"'/HANDOFF-small.md"]}}}'
run; has "limit from the config: 12 KB over a 10 KB limit is warn" "$OUT" "CHECK handoff-size warn · over the 10 KB limit: lanea HANDOFF-small.md 12 KB"
# the largest limit the config takes (10000000 KB) is one the CHECK takes too (xreview #556 r1 item 6); one more is
# refused as config
overlay '{"handoffRotation": {"warnKB": 10000000, "lanes": {"lanea": ["'"$W"'/HANDOFF-small.md"]}}}'
run; has "the largest limit the config takes (10000000 KB): ok" "$OUT" "CHECK handoff-size ok · 1 HANDOFF, largest lanea HANDOFF-small.md 12 KB, limit 10000000 KB · "
overlay '{"handoffRotation": {"warnKB": 10000001, "lanes": {"lanea": ["'"$W"'/HANDOFF-small.md"]}}}'
run; has "one over the largest limit: fail, refused as config" "$OUT" "CHECK handoff-size fail · the config or this host's overlay is not usable"
# 4 fail, never a zero: missing, symlink, directory, nothing listed, bad config, bad limit
lanes '"lanea": ["'"$W"'/HANDOFF-none.md"]'
run; has "missing: fail" "$OUT" "CHECK handoff-size fail · lanea HANDOFF-none.md missing"
ln -s "$W/HANDOFF-small.md" "$W/HANDOFF-link.md"
lanes '"lanea": ["'"$W"'/HANDOFF-link.md"]'
run; has "symlink: fail" "$OUT" "CHECK handoff-size fail · lanea HANDOFF-link.md symlink"
mkdir "$W/HANDOFF-dir.md"
lanes '"lanea": ["'"$W"'/HANDOFF-dir.md"]'
run; has "directory: fail" "$OUT" "CHECK handoff-size fail · lanea HANDOFF-dir.md not-a-file"
lanes '"lanea": ["'"$W"'/HANDOFF-none.md", "'"$W"'/HANDOFF-over.md"]'
run; has "fail wins over warn" "$OUT" "CHECK handoff-size fail · "
has "fail still names the file over the limit" "$OUT" "over the 150 KB limit: lanea HANDOFF-over.md 150 KB"
lanes ''
run; has "nothing listed: fail" "$OUT" "CHECK handoff-size fail · no HANDOFF is listed for this host"
overlay '{"handoffRotation": '
run; has "invalid overlay: fail" "$OUT" "CHECK handoff-size fail · the config or this host's overlay is not usable"
overlay '{"handoffRotation": {"warnKB": "150", "lanes": {"lanea": ["'"$W"'/HANDOFF-small.md"]}}}'
run; has "a limit that is not a number: fail" "$OUT" "CHECK handoff-size fail · "
overlay '{"handoffRotation": {"lanes": {"lanea": ["'"$W"'/notes.md"]}}}'
run; has "a listed name that is not HANDOFF*.md: fail" "$OUT" "CHECK handoff-size fail · "
# 5 name per host; bad argument; not published; --json sidecar
lanes '"lanea": ["'"$W"'/HANDOFF-small.md"]'
CH=otherhost run; [ -f "$T/checks/handoff-size-otherhost.line" ] && ok "named handoff-size-otherhost off familiar" || bad "no handoff-size-otherhost.line"
run --bogus; chk "bad argument: 22" "$RC" 22
: > "$T/notadir"; CD="$T/notadir" run; chk "a line that cannot be published: rc 1" "$RC" 1
run --json; jq -e '.status == "ok" and .name == "handoff-size"' "$T/checks/handoff-size.json" >/dev/null 2>&1 \
  && ok "--json writes the sidecar" || bad "--json: no sidecar"

# 6 the units and the docs row
if command -v systemd-analyze >/dev/null 2>&1; then
  U="$T/units"; mkdir -p "$U"
  cp "$ROOT/systemd/dreamteam-handoff-size.timer" "$U/"
  sed 's#^ExecStart=.*#ExecStart=/bin/true#' "$ROOT/systemd/dreamteam-handoff-size.service" > "$U/dreamteam-handoff-size.service"
  if systemd-analyze verify "$U/dreamteam-handoff-size.timer" "$U/dreamteam-handoff-size.service" >/dev/null 2>&1; then ok "units verify"; else bad "units verify"; fi
  printf '[Timer]\nOnCalendar=not a time\n' > "$U/broken.timer"; : > "$U/broken.service"
  if systemd-analyze verify "$U/broken.timer" >/dev/null 2>&1; then bad "positive control: a broken timer must fail verify"; else ok "positive control: a broken timer fails verify"; fi
fi
grep -q '^ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/handoff-size-check.sh$' "$ROOT/systemd/dreamteam-handoff-size.service" && ok "service runs the repo's script" || bad "service runs the repo's script"
grep -q '^| handoff-size ' "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md has the row" || bad "docs/CHECKS.md has the row"
# the shipped config lists nothing (paths are host data) and measures with the defaults
OUT=$(env -u DREAMTEAM_CONFIG CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_HOST=dreamteam-test python3 -I -B "$ROOT/scripts/lib/handoff_rotate.py" measure 2>&1)
chk "the shipped config: limit 150, nothing listed" "$OUT" "warnKB	150"
printf '{}\n' > "$T/bare.json"
OUT=$(env CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_CONFIG="$T/bare.json" DREAMTEAM_HOST=dreamteam-test python3 -I -B "$ROOT/scripts/lib/handoff_rotate.py" measure 2>&1)
chk "a config without the section: the default limit, 150" "$OUT" "warnKB	150"

echo "handoff-size: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
