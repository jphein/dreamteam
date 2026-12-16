#!/usr/bin/env bash
# dreamteam tests — the open-work `forks` source (scripts/lib/open_work.py read_forks): "unupstreamed fork commits"
# (JP 2026-12-15 14:38, Sen 14:51/15:16). It reads realmwatch's fork-drift.json rows and counts, per fork, what the fork
# still OWES: nothing when the catalog decision is fork-only or dormant, the owner-confirmed `owed` when there is one,
# else `ahead` (ours, patch-absent upstream; unconfirmed). Fail closed: a file the reader cannot trust is an error,
# never a zero. Hermetic: a fixture file in a temp dir through OPEN_WORK_FORK_DRIFT, a fixed clock, no network.
set -uo pipefail
ROOT="${OPEN_WORK_TEST_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1 [$2]"; fi; }

NOW=1797400000
FD="$TMP/fork-drift.json"
read_src() {   # run the reader on $FD (extra env words first), print the source object as JSON
  env OPEN_WORK_NOW="$NOW" OPEN_WORK_FORK_DRIFT="$FD" OPEN_WORK_ALLOW_OVERRIDE="${ALLOW:-1}" "$@" \
    python3 -I "$ROOT/scripts/lib/open_work.py" --only forks > "$TMP/out" 2> "$TMP/err"
}
f() { python3 -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["sources"]["forks"]; print(eval(sys.argv[2], {"s": s}))' "$TMP/out" "$1"; }
mkdoc() {   # mkdoc <ran_at> <rows-json>
  printf '{"name":"fork-drift","state":"warn","ran_at":%s,"rows":%s}\n' "$1" "$2" > "$FD"
}
row() {   # row repo state decision ahead owed owner
  printf '{"repo":"%s","state":"%s","decision":"%s","ahead":%s,"ahead_raw":%s,"owed":%s,"owner":"%s"}' "$1" "$2" "$3" "$4" "$4" "$5" "$6"
}
RAN=$((NOW - 2*86400))

# 1 the rule: what a fork owes
mkdoc "$RAN" "[$(row aa ok '' 5 '""' lane-a),$(row bb ok fork-only 25 '""' lane-b),$(row cc ok dormant 7 '""' lane-c),$(row dd ok active 22 3 lane-d),$(row ee retired '' 13 '""' lane-e),$(row ff ok active 0 '""' lane-f)]"
read_src
check "a good file reads ok" '[ "$(f "s[\"status\"]")" = ok ]'
check "two forks owe: aa (ahead, unconfirmed) and dd (owed, confirmed); fork-only, dormant, retired and zero owe nothing" '[ "$(f "s[\"count\"]")" = 2 ] && [ "$(f "sorted(i[\"id\"] for i in s[\"items\"]) == [\"fork-aa\", \"fork-dd\"]")" = True ]'
check "the owner-confirmed count REPLACES the measured one (dd owes 3, not 22) and says confirmed" 'f "[i[\"title\"] for i in s[\"items\"] if i[\"id\"]==\"fork-dd\"][0]" | grep -q "dd: 3 commits.*owner-confirmed"'
check "an unconfirmed count says so (aa owes 5, unconfirmed)" 'f "[i[\"title\"] for i in s[\"items\"] if i[\"id\"]==\"fork-aa\"][0]" | grep -q "aa: 5 commits.*unconfirmed"'
check "the item carries the fork's owner" '[ "$(f "[i[\"owner\"] for i in s[\"items\"] if i[\"id\"]==\"fork-aa\"][0]")" = lane-a ]'
check "the source says how many owe nothing by decision" 'f "s[\"info\"]" | grep -q "2 fork(s) owe nothing by decision"'

# 2 negative controls: the same fork, only its decision changed, flips between owing and not owing
mkdoc "$RAN" "[$(row aa ok fork-only 5 '""' lane-a)]"; read_src
check "CONTROL fork-only: the 5 ahead owe nothing" '[ "$(f "s[\"count\"]")" = 0 ] && [ "$(f "s[\"status\"]")" = ok ]'
mkdoc "$RAN" "[$(row aa ok active 5 '""' lane-a)]"; read_src
check "CONTROL active: the same 5 owe" '[ "$(f "s[\"count\"]")" = 1 ]'
mkdoc "$RAN" "[$(row aa ok active 5 0 lane-a)]"; read_src
check "an owner-confirmed 0 clears a fork whose 5 ahead are a brand layer" '[ "$(f "s[\"count\"]")" = 0 ]'

# 3 fail closed
fails() { check "$1" '[ "$(f "s[\"status\"]")" = error ] && [ "$(f "s[\"count\"]")" = None ]'; }
rm -f "$FD"; read_src;               fails "a missing file is an error, not a zero"
printf 'not json' > "$FD"; read_src; fails "an unparsable file is an error"
mkdoc "$RAN" "[]"; read_src;         fails "no rows is an error: the reader cannot see any fork"
mkdoc "$((NOW - 10*86400))" "[$(row aa ok active 5 '""' lane-a)]"; read_src; fails "a file older than 9 days is an error: the weekly CHECK is dead"
check "…and the message names the age" 'f "s[\"error\"]" | grep -q "10.0 d old"'
mkdoc "$((NOW - 8*86400))" "[$(row aa ok active 5 '""' lane-a)]"; read_src
check "CONTROL: 8 days old (inside the weekly cadence) still reads" '[ "$(f "s[\"status\"]")" = ok ]'
mkdoc "$RAN" '[{"repo":"aa","state":"ok","ahead":5,"behind":0}]'; read_src
fails "a row without the decision key (realmwatch #666 not deployed: the count is the old raw one) is an error"
check "…and it says the row lacks 'decision' (a named schema fault, not a bare KeyError)" 'f "s[\"error\"]" | grep -q "lacks .decision."'
mkdoc "$RAN" "[$(row aa fail '' 0 '""' lane-a)]"; read_src; fails "a fork the check could not read is an error, not a zero"
mkdoc "$RAN" '[{"repo":"aa","state":"warn","decision":"","ahead":0,"owed":"","timeout":true,"error":"ls-remote timed out"}]'; read_src
fails "a fork that timed out is an error (instrument, not drift)"
mkdoc "$RAN" "[$(row aa ok active 5 '"3"' lane-a)]"; read_src; fails "an owed that is a string, not a count, is an error"
mkdoc "$RAN" "[$(row aa ok active -2 '""' lane-a)]"; read_src; fails "a negative ahead is an error"
printf '{"rows":[%s]}\n' "$(row aa ok active 5 '""' lane-a)" > "$FD"; read_src
fails "a file with no ran_at is an error: its age cannot be told"
mkdoc "$RAN" "[$(row aa ok active 5 '""' lane-a)]"; ALLOW=0 read_src
check "an override path WITHOUT test mode is refused (the staleness control is the host's)" '[ "$(f "s[\"status\"]")" = error ] && f "s[\"error\"]" | grep -q "for tests only"'

# 4 the default path (no override) is the realmwatch state dir, REALM_FLEETWATCH_DIR first
mkdir -p "$TMP/fw"; mkdoc "$RAN" "[$(row aa ok active 5 '""' lane-a)]"; cp "$FD" "$TMP/fw/fork-drift.json"
env OPEN_WORK_NOW="$NOW" REALM_FLEETWATCH_DIR="$TMP/fw" python3 -I "$ROOT/scripts/lib/open_work.py" --only forks > "$TMP/out" 2> "$TMP/err"
check "with no override the file is read from REALM_FLEETWATCH_DIR/fork-drift.json" '[ "$(f "s[\"count\"]")" = 1 ]'
env OPEN_WORK_NOW="$NOW" REALM_FLEETWATCH_DIR="$TMP/none" python3 -I "$ROOT/scripts/lib/open_work.py" --only forks > "$TMP/out" 2> "$TMP/err"
fails "…and a directory without the file is an error"

echo "open-work forks tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
