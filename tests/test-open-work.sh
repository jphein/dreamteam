#!/usr/bin/env bash
# dreamteam tests — scripts/open-work.sh and scripts/lib/open_work.py: the one instrument for open work.
# Hermetic: `flow`, `ask` and `gh` are stubs on PATH, the ledgers and roots are fixtures in a temp dir, nothing
# touches the network, the real plan or the real checks dir. The stubs answer from files the cases rewrite.
# Rule under test: a source that cannot be read, or whose reader cannot prove it sees, is an ERROR (the line fails),
# never a zero. tests/perturb-open-work.sh turns that rule off in a copy and requires this file to go red.
set -uo pipefail
ROOT="${OPEN_WORK_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1 [$2]"; fi; }

NOW=1797400000                                  # 2026-12-16-ish, fixed
S="$TMP/stub"; mkdir -p "$S/bin" "$TMP/state" "$TMP/checks" "$TMP/def" "$TMP/proj/repo-nr" "$TMP/proj/scratch/x"
cat > "$S/bin/flow" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"--open"*) cat "$STUB/flow-open.json" ;;
  *"list --json"*) cat "$STUB/flow-all.json" ;;   # the real CLI rejects an old --since; the plain list is its all-states read (capped at 500)
  *) exit 2 ;;
esac
EOF
cat > "$S/bin/ask" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "list --status" ] || exit 2
f="$STUB/ask-$3.txt"; [ -f "$f" ] && cat "$f" || exit 0
EOF
cat > "$S/bin/gh" <<'EOF'
#!/usr/bin/env bash
q=""; for a in "$@"; do case "$a" in q=*) q=${a#q=} ;; esac; done
who=user; case "$q" in org:*) who=org ;; esac
kind=pr; case "$q" in *is:issue*) kind=issue ;; esac
mode=ctl; case "$q" in *is:open*) mode=open ;; esac
f="$STUB/gh-$who-$kind-$mode.json"; [ -f "$f" ] && cat "$f" || { echo "gh: no fixture $f" >&2; exit 1; }
EOF
chmod +x "$S/bin/"*
export STUB="$S" PATH="$S/bin:$PATH"

reset_fixtures() {
  rm -rf "$TMP/state"; mkdir -p "$TMP/state"
  rm -f "$S"/*.json "$S"/*.txt
  # flow: one fresh owned row, one stale (ordered 20 d ago, untouched)
  cat > "$S/flow-open.json" <<EOF
[{"id":"aaaa1111","lane":"ha","what":"fresh row","state":"in-progress","ordered_at":$((NOW-86400)),"last_checkpoint_at":$((NOW-3600)),"state_at":$((NOW-3600))},
 {"id":"bbbb2222","lane":"pbx","what":"old row","state":"ordered","ordered_at":$((NOW-20*86400)),"last_checkpoint_at":null,"state_at":$((NOW-20*86400))}]
EOF
  echo '[{"id":"zzzz0000"}]' > "$S/flow-all.json"
  printf '%s\n' "0123456789ab  [open] Decide the thing  due none  15m  family  wifey→spire  key=x:1" > "$S/ask-open.txt"
  printf '%s\n' "ba98765432cd  [snoozed] Replug the strip  due 2026-12-19  2m  house  ha→spire  key=y:2" > "$S/ask-snoozed.txt"
  : > "$S/ask-handback.txt"
  cat "$S/ask-open.txt" "$S/ask-snoozed.txt" > "$S/ask-all.txt"
  printf '%s\n' '[{"id":"0123456789ab","status":"open","assignee":"jp","on_now":true,"household":false},{"id":"ba98765432cd","status":"snoozed","assignee":"cassandra","on_now":false,"household":true}]' > "$S/asks-api.json"
  printf 'fixture-key-not-a-secret\n' > "$TMP/ask.key"
  for w in user org; do
    for k in pr issue; do
      echo '{"total_count":0,"incomplete_results":false,"items":[]}' > "$S/gh-$w-$k-open.json"
      echo '{"total_count":1,"incomplete_results":false,"items":[{"number":1,"repository_url":"https://api.github.com/repos/x/y"}]}' > "$S/gh-$w-$k-ctl.json"
    done
  done
  cat > "$S/gh-user-pr-open.json" <<EOF
{"total_count":1,"incomplete_results":false,"items":[{"number":7,"title":"Bump a thing","repository_url":"https://api.github.com/repos/jphein/ha","created_at":"2026-12-10T10:00:00Z","updated_at":"2026-12-15T10:00:00Z"}]}
EOF
  # fork-drift.json (the `forks` source): one fork that owes 4 (unconfirmed), one that owes nothing by decision
  printf '{"name":"fork-drift","state":"warn","ran_at":%s,"rows":[{"repo":"fa","state":"ok","decision":"","ahead":4,"owed":"","owner":"ha"},{"repo":"fb","state":"ok","decision":"fork-only","ahead":9,"owed":"","owner":"ha"}]}\n' "$((NOW-86400))" > "$TMP/def/fd.json"
  cat > "$TMP/def/TF.md" <<'EOF'
# Tooling friction
| Date | Tool | What happened | Fix |
|---|---|---|---|
| 2026-12-01 10:0x PST | hookA | it blocked wrongly | fixed in dreamteam#10 |
| 2026-12-10 09:00 PST | hookB | it misfired | open |
EOF
  cat > "$TMP/def/PF.md" <<'EOF'
# Friction log
| Date | JP's words | Page | Fix | Status |
|---|---|---|---|---|
| 10-27 | a thing | /now | did it | shipped abc1234 |
| 12-14 | another | /now | will do | open |
EOF
  mkdir -p "$TMP/def/roll"
  cat > "$TMP/def/roll/DEFERRALS-2026-12-10.md" <<'EOF'
# DEFERRALS
| lane | row | state | when | clock | item | tracker |
|---|---|---|---|---|---|---|
| ha | 06d5b83b | needs-jp | 14:39 | OVERDUE | wait for the vault | row 06d5b83b |
| pbx | 184ec1c9 | in-progress | tonight | OVERDUE | pass 3j | row 184ec1c9 |
EOF
  cat > "$TMP/def/triage.md" <<'EOF'
| row | class | evidence |
|---|---|---|
| snippet `184ec1c9` | CLOSE-DONE | Flow done |
EOF
  rm -rf "$TMP/proj"; mkdir -p "$TMP/proj/repo-nr" "$TMP/proj/scratch/x"
  git -C "$TMP/proj/repo-nr" init -q . && git -C "$TMP/proj/repo-nr" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
  echo h > "$TMP/proj/scratch/x/HANDOFF-old.md"; touch -d "@$((NOW-30*86400))" "$TMP/proj/scratch/x/HANDOFF-old.md"
  echo h > "$TMP/proj/scratch/x/HANDOFF-new.md"; touch -d "@$((NOW-3600))" "$TMP/proj/scratch/x/HANDOFF-new.md"
  : > "$TMP/owners.tsv"; printf 'jphein/ha\tha\n' > "$TMP/owners.tsv"
}

run() {  # run [args…]: the instrument, hermetic, against the fixtures
  rm -f "$TMP/checks/"*
  env OPEN_WORK_DIR="${TEST_STATE:-$TMP/state}" DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_NOW="${RUN_NOW:-$NOW}" \
    OPEN_WORK_TOOLING_FRICTION="$TMP/def/TF.md" OPEN_WORK_PLAN_FRICTION="$TMP/def/PF.md" OPEN_WORK_FORK_DRIFT="$TMP/def/fd.json" \
    OPEN_WORK_DEFERRALS_DIR="$TMP/def/roll" OPEN_WORK_DEFERRALS_TRIAGE="$TMP/def/triage.md" \
    OPEN_WORK_UNPUSHED_ROOTS="$TMP/proj" OPEN_WORK_HANDOFF_ROOTS="${TEST_HANDOFF_ROOTS:-$TMP/proj}" OPEN_WORK_NO_IONICE=1 OPEN_WORK_ALLOW_OVERRIDE=1 OPEN_WORK_ASK_KEY_FILE="$TMP/ask.key" OPEN_WORK_ASKS_API="${TEST_ASKS_API:-file://$S/asks-api.json}" OPEN_WORK_FLOW_CAP="${TEST_FLOW_CAP:-500}" \
    DREAMTEAM_REPO_OWNERS="$TMP/owners.tsv" HOME="$TMP/home" \
    "$ROOT/scripts/open-work.sh" "$@" > "$TMP/out" 2> "$TMP/err"
  RC=$?
  LINE=$(cat "$TMP"/checks/open-work*.line 2>/dev/null)
}
src() {  # src <name> <jq-ish python expr over the source dict s>
  python3 -I - "$TMP/state/open-work.json" "$1" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))["sources"][sys.argv[2]]
print(eval(sys.argv[3], {"s": d}))
PY
}

# 1 happy path: every source read, counts as fixtured, line warns (a stale row)
reset_fixtures; run
check "the run publishes a line and exits 0" '[ "$RC" = 0 ] && [ -n "$LINE" ]'
check "line names the check and a status" 'echo "$LINE" | grep -qE "^CHECK open-work(-[a-z0-9]+)? (ok|warn|fail) · "'
check "flow counted 2" '[ "$(src flow "s[\"count\"]")" = 2 ]'
check "asks counted 2 (open + snoozed)" '[ "$(src asks "s[\"count\"]")" = 2 ]'
check "gh_prs counted 1, owner from the repo map" '[ "$(src gh_prs "s[\"count\"]")" = 1 ] && [ "$(src gh_prs "s[\"items\"][0][\"owner\"]")" = ha ]'
check "forks: the fork that owes counts, the fork-only one does not (4 of 13 ahead)" '[ "$(src forks "s[\"count\"]")" = 1 ] && [ "$(src forks "s[\"items\"][0][\"owner\"]")" = ha ]'
check "tooling friction: the fixed row is closed, the open one counts" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
check "plan friction: shipped is closed, open counts" '[ "$(src plan_friction "s[\"count\"]")" = 1 ]'
check "deferrals: the triaged row is closed, one open" '[ "$(src deferrals "s[\"count\"]")" = 1 ]'
check "branches: the repo with no remote is found" '[ "$(src branches "s[\"count\"]")" = 1 ]'
check "handoffs: only the 30 d old one" '[ "$(src handoffs "s[\"count\"]")" = 1 ]'
check "a stale row makes the line warn" 'echo "$LINE" | grep -q "^CHECK [a-z0-9-]* warn · "'
check "every item carries the six fields" 'python3 -I -c "
import json,sys
d=json.load(open(sys.argv[1]))
need={\"source\",\"id\",\"title\",\"owner\",\"age_days\",\"last_touch\",\"state\"}
sys.exit(0 if all(need<=set(i) for s in d[\"sources\"].values() for i in s[\"items\"]) else 1)" "$TMP/state/open-work.json"'

# 2 fresh and owned everywhere: ok
reset_fixtures
cat > "$S/flow-open.json" <<EOF
[{"id":"aaaa1111","lane":"ha","what":"fresh","state":"in-progress","ordered_at":$((NOW-86400)),"last_checkpoint_at":$((NOW-60)),"state_at":$((NOW-60))}]
EOF
: > "$S/ask-open.txt"; : > "$S/ask-snoozed.txt"; echo "0123456789ab  [done] x  due none  1m  f  a→b  key=k" > "$S/ask-all.txt"; echo '[]' > "$S/asks-api.json"
echo '| Date | Tool | What | Fix |' > "$TMP/def/TF.md"; echo '|---|---|---|---|' >> "$TMP/def/TF.md"; echo '| 2026-12-01 | t | w | fixed in x |' >> "$TMP/def/TF.md"
sed -i '/| open |/d' "$TMP/def/PF.md"; sed -i '/184ec1c9/!{/06d5b83b/d}' "$TMP/def/roll/DEFERRALS-2026-12-10.md"
echo '{"total_count":0,"incomplete_results":false,"items":[]}' > "$S/gh-user-pr-open.json"
rm -rf "$TMP/proj/repo-nr" "$TMP/proj/scratch/x/HANDOFF-old.md"; git init -q "$TMP/proj/ok1"; git -C "$TMP/proj/ok1" remote add o https://example.invalid/x.git
run
check "all zero or fresh: the line is ok (zeros believed because the control reads succeeded)" 'echo "$LINE" | grep -q "^CHECK [a-z0-9-]* ok · " || { cat "$TMP/err"; echo "$LINE"; false; }'

# 3 a zero from a reader that cannot see is an error, never a zero
reset_fixtures; echo '[]' > "$S/flow-open.json"; echo '[]' > "$S/flow-all.json"; run
check "flow: empty open list AND empty control read = error, line fails" 'echo "$LINE" | grep -q "^CHECK [a-z0-9-]* fail · .*flow" && [ "$(src flow "s[\"status\"]")" = error ]'
check "the failing source reports count null, not 0" '[ "$(src flow "s[\"count\"]")" = None ]'
reset_fixtures; echo '[]' > "$S/flow-open.json"; run
check "flow: empty open list with a non-empty control read = a believed zero" '[ "$(src flow "s[\"count\"]")" = 0 ]'

# 4 unreadable sources
reset_fixtures; mv "$S/bin/ask" "$S/bin/ask.off"; run; mv "$S/bin/ask.off" "$S/bin/ask"
check "ask command missing: the source is an error and the line fails" 'echo "$LINE" | grep -q "^CHECK [a-z0-9-]* fail · .*asks" && [ "$(src asks "s[\"status\"]")" = error ]'
reset_fixtures; echo "this is not an ask line" > "$S/ask-open.txt"; run
check "ask: an unparsed line is an error, not a skipped row" '[ "$(src asks "s[\"status\"]")" = error ]'
reset_fixtures; echo 'not json' > "$S/flow-open.json"; run
check "flow: bad JSON is an error" '[ "$(src flow "s[\"status\"]")" = error ]'
reset_fixtures; echo '{"total_count":1500,"incomplete_results":false,"items":[{"number":1}]}' > "$S/gh-user-issue-open.json"; run
check "gh: a search past the 1000 cap is an error (a truncated read is no count)" '[ "$(src gh_issues "s[\"status\"]")" = error ]'
reset_fixtures; echo '{"total_count":1,"incomplete_results":true,"items":[]}' > "$S/gh-org-pr-open.json"; run
check "gh: incomplete_results is an error" '[ "$(src gh_prs "s[\"status\"]")" = error ]'
reset_fixtures; rm "$S/gh-user-pr-open.json"; run
check "gh: a failing call is an error" '[ "$(src gh_prs "s[\"status\"]")" = error ]'
reset_fixtures; rm "$TMP/def/TF.md"; run
check "tooling friction: a missing file is an error" '[ "$(src tooling_friction "s[\"status\"]")" = error ]'
reset_fixtures; sed -i 's/| fixed in dreamteam#10 |/| open |/' "$TMP/def/TF.md"; run
check "tooling friction: no row reads as closed = the rule is wrong, error" '[ "$(src tooling_friction "s[\"status\"]")" = error ]'
reset_fixtures; rm "$TMP/def/roll/DEFERRALS-2026-12-10.md"; run
check "deferrals: no file is an error" '[ "$(src deferrals "s[\"status\"]")" = error ]'
reset_fixtures; run_roots_missing() { OPEN_WORK_HANDOFF_ROOTS="$TMP/nowhere" ; }; rm -rf "$TMP/proj/scratch"; run
check "handoffs: no HANDOFF file of any age anywhere = error, not zero" '[ "$(src handoffs "s[\"status\"]")" = error ]'
reset_fixtures; rm -rf "$TMP/proj/repo-nr"; run
check "branches: a root with no repositories is an error, not a zero" '[ "$(src branches "s[\"status\"]")" = error ]'

# 5 the snapshot ledger: one line a day, a failed run is no data point
reset_fixtures; rm -f "$TMP/state/snapshots.jsonl"
run; run
check "two runs the same day append one snapshot line" '[ "$(wc -l < "$TMP/state/snapshots.jsonl")" = 1 ]'
RUN_NOW=$((NOW+86400)) run
check "the next day appends a second line" '[ "$(wc -l < "$TMP/state/snapshots.jsonl")" = 2 ]'
check "a snapshot line holds counts, total, stale and unowned" 'tail -1 "$TMP/state/snapshots.jsonl" | python3 -I -c "
import json,sys; d=json.loads(sys.stdin.read()); sys.exit(0 if {\"counts\",\"total\",\"stale_14d\",\"unowned\",\"date\"}<=set(d) else 1)"'
reset_fixtures; echo 'not json' > "$S/flow-open.json"; rm -f "$TMP/state/snapshots.jsonl"; run
check "a failed run (fail line) appends nothing" '[ ! -s "$TMP/state/snapshots.jsonl" ]'
reset_fixtures; rm -f "$TMP/state/snapshots.jsonl"; run --no-snapshot
check "--no-snapshot appends nothing" '[ ! -s "$TMP/state/snapshots.jsonl" ]'

# 6 arguments and the JSON mode
run --bogus
check "a bad argument publishes a fail line and exits 22" '[ "$RC" = 22 ] && echo "$LINE" | grep -q "^CHECK [a-z0-9-]* fail · "'
reset_fixtures; run --json
check "--json prints the document, then the line" 'python3 -I -c "
import json,sys
t=open(sys.argv[1]).read(); d,end=json.JSONDecoder().raw_decode(t)
sys.exit(0 if d[\"schema\"]==1 and t[end:].strip().startswith(\"CHECK open-work\") else 1)" "$TMP/out"'

# 7 xreview round 1 (a blind or partial read must never read as ok or zero)
reset_fixtures; echo '[]' > "$S/flow-open.json"; echo '{"error":"unauthorized"}' > "$S/flow-all.json"; run
check "flow: a control read that is an error object is no evidence: error" '[ "$(src flow "s[\"status\"]")" = error ]'
reset_fixtures; echo '[]' > "$S/flow-open.json"; echo '[null]' > "$S/flow-all.json"; run
check "flow: a control read of [null] is no evidence: error" '[ "$(src flow "s[\"status\"]")" = error ]'
reset_fixtures; echo '{"total_count":0,"incomplete_results":false,"items":[]}' > "$S/gh-org-pr-ctl.json"; run
check "gh: the user scope has an open item but the org scope is blind (empty open, empty control): error, not a zero for the org" '[ "$(src gh_prs "s[\"status\"]")" = error ] && [ "$(src gh_issues "s[\"status\"]")" = ok ]'
reset_fixtures; OPEN_WORK_GH_QUALIFIERS="" run
check "gh: no scope configured is an error, not a zero" '[ "$(src gh_prs "s[\"status\"]")" = error ]'
reset_fixtures; echo "feedfacecafe  [snoozed] Lost one  due none  1m  f  ha→b  key=l" >> "$S/ask-all.txt"; run
check "asks: an item the all-states read lists as snoozed but the filtered reads missed: error" '[ "$(src asks "s[\"status\"]")" = error ]'
reset_fixtures; echo "feedfacecafe  [done] Wrong status in a filter  due none  1m  f  ha→b  key=l" >> "$S/ask-snoozed.txt"; run
check "asks: a filtered read returning an item of another status is an error" '[ "$(src asks "s[\"status\"]")" = error ]'
reset_fixtures; printf '%s\n' '| Date | Tool | Fix | Notes |' '|---|---|---|---|' '| 2026-12-13 | hookF | Open. owner x | Done |' '| 2026-12-13 | hookG | fixed in y | open |' > "$TMP/def/TF.md"; run
check "ledger columns are mapped from the header: Fix=Open with Notes=Done is open, Fix=fixed with Notes=open is closed" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
reset_fixtures; printf '%s\n' '| 2026-12-13 | hookH | Fix needed | x |' > /dev/null; printf '%s\n' '| 2026-12-14 | hookH | it failed | Fix failed again |' >> "$TMP/def/TF.md"; run
check "tooling friction: 'Fix failed again' is open, not closed" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf 'no outer pipes | 2026-12-14 | x | open\n' >> "$TMP/def/TF.md"; run
check "a row written without outer pipes is counted as unparsed (lower bound), not dropped silently" 'echo "$LINE" | grep -q "lower bound"'
reset_fixtures; mkdir -p "$TMP/proj/scratch/a/b/c/d/e/f"; echo h > "$TMP/proj/scratch/a/b/c/d/e/f/HANDOFF-deep.md"; touch -d "@$((NOW-40*86400))" "$TMP/proj/scratch/a/b/c/d/e/f/HANDOFF-deep.md"; run
check "handoffs: a stale file at depth 8 is found (the measured scope is deeper), and the scope is published" '[ "$(src handoffs "s[\"count\"]")" = 2 ] && src handoffs "s[\"scope\"]" | grep -q maxdepth'
reset_fixtures; echo '{"total_count":0,"incomplete_results":false,"items":[]}' > "$S/gh-org-issue-ctl.json"; run
check "gh: org scope cannot see anything (empty control): the issues source is an error" '[ "$(src gh_issues "s[\"status\"]")" = error ]'
reset_fixtures; printf '%s\n' '| 2026-12-11 | hookC | it half worked | Fix pending the review |' '| 2026-12-12 | hookD | blocked | Shipped partially; the rest is still open |' >> "$TMP/def/TF.md"; run
check "closed rule: 'Fix pending' and 'Shipped partially; still open' are NOT closed" '[ "$(src tooling_friction "s[\"count\"]")" = 3 ]'
reset_fixtures; printf '%s\n' '| 12-12 | prose | /now | later | shipped partially; remaining work open |' >> "$TMP/def/PF.md"; run
check "plan friction: 'shipped partially; remaining work open' is not closed" '[ "$(src plan_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '# no table here\n' > "$TMP/def/TF.md"; run
check "ledger without its table header: error, not zero" '[ "$(src tooling_friction "s[\"status\"]")" = error ]'
reset_fixtures; printf '%s\n' '|2026-12-13|hookE|bare pipes, no spaces|open|' >> "$TMP/def/TF.md"; run
check "a table line written without spaces around the pipes still counts" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-13 | short row |' >> "$TMP/def/TF.md"; run
check "a row with missing cells is counted as OPEN (its status cannot be proven closed) and said in info, not dropped" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ] && src tooling_friction "s[\"info\"]" | grep -q "missing cells"'
reset_fixtures; mkdir "$TMP/proj/bad$(printf '\t')dir"; git init -q "$TMP/proj/bad$(printf '\t')dir"; run
check "branches: a repository git could not read is an error (a partial read is no count)" '[ "$(src branches "s[\"status\"]")" = error ]'
reset_fixtures; mkdir -p "$TMP/proj/scratch/locked"; echo h > "$TMP/proj/scratch/locked/HANDOFF-x.md"; chmod 000 "$TMP/proj/scratch/locked"; run; chmod 755 "$TMP/proj/scratch/locked"
check "handoffs: an unreadable directory is noted, the count is a lower bound, the line is warn not ok" '[ "$(src handoffs "s[\"status\"]")" = ok ] && echo "$LINE" | grep -q "^CHECK [a-z0-9-]* warn · .*lower bound"'
reset_fixtures; mkdir -p "$TMP/wide"; chmod 777 "$TMP/wide"; TEST_STATE="$TMP/wide" run; unset TEST_STATE
check "a world-writable state dir is refused (fail line)" 'echo "$LINE" | grep -q "^CHECK [a-z0-9-]* fail · "'
reset_fixtures; rm -rf "$TMP/state"; mkdir -p "$TMP/state"; ln -s "$TMP/elsewhere" "$TMP/state/snapshots.jsonl"; run
check "a symlinked ledger is refused and nothing is written through it" 'echo "$LINE" | grep -q "^CHECK [a-z0-9-]* fail · " && [ ! -e "$TMP/elsewhere" ]'

# 8 xreview round 3
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookI | wrapper | Implemented the wrapper and deployed the initial version; remaining failures are blocked |' >> "$TMP/def/TF.md"; run
check "tooling friction: unfinished wording beyond char 40 of a cell that does not open with a terminal word: open" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookJ | the real fix | fixed: remaining details are in the PR but it is done |' >> "$TMP/def/TF.md"; run
check "tooling friction: a terminal-led cell that mentions remaining work is NOT proven closed: it counts as open (conservative, round 6)" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookS | partial | Fixed parser; deployment failed |' '| 2026-12-15 | hookT | replay | CLOSED verified 2026-12-15 (nebula): an earlier attempt failed, this one is merged |' >> "$TMP/def/TF.md"; run
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookU | long | Fixed the parser and updated documentation for the entire command suite; partially implemented support for nested tables. |' >> "$TMP/def/TF.md"; run
check "tooling friction: 'partially' after character 60 of a terminal-led cell still opens it" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookS | partial | Fixed parser; deployment failed |' '| 2026-12-15 | hookT | replay | CLOSED verified 2026-12-15 (nebula): an earlier attempt failed, this one is merged |' >> "$TMP/def/TF.md"; run
check "tooling friction: 'Fixed parser; deployment failed' is open; a CLOSED verified cell that says failed is open too (no special exception, default flipped)" '[ "$(src tooling_friction "s[\"count\"]")" = 3 ]'
reset_fixtures; printf '%s\n' '2026-12-15 | Tool Open' >> "$TMP/def/TF.md"; run
check "a damaged line inside the table block (one pipe) is counted: lower bound" 'echo "$LINE" | grep -q "lower bound"'
reset_fixtures; echo '{"total_count":3,"incomplete_results":false,"items":[{"number":7,"title":"a","repository_url":"https://api.github.com/repos/jphein/ha","created_at":"2026-12-10T10:00:00Z","updated_at":"2026-12-15T10:00:00Z"},{"number":7,"title":"a","repository_url":"https://api.github.com/repos/jphein/ha","created_at":"2026-12-10T10:00:00Z","updated_at":"2026-12-15T10:00:00Z"},{"number":8,"title":"b","repository_url":"https://api.github.com/repos/jphein/ha","created_at":"2026-12-10T10:00:00Z","updated_at":"2026-12-15T10:00:00Z"}]}' > "$S/gh-user-pr-open.json"; run
check "gh: three items, two the same (results shifted between pages): error, not a deduplicated 'complete' read" '[ "$(src gh_prs "s[\"status\"]")" = error ]'
reset_fixtures; echo "0123456789ab  [handback] Decide the thing  due none  15m  family  wifey→spire  key=x:1" > "$S/ask-open.txt"; run
check "asks: --status all says open, --status open says handback for the same id: error" '[ "$(src asks "s[\"status\"]")" = error ]'
reset_fixtures; echo "deadbeef0001  [open] Not in the all read  due none  1m  f  a→b  key=n" >> "$S/ask-open.txt"; run
check "asks: a filtered item the all-states read does not know: error" '[ "$(src asks "s[\"status\"]")" = error ]'

# 9 xreview round 4
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookK | review | Implementation reviewed with the team; waiting for deployment |' >> "$TMP/def/TF.md"; run
check "tooling friction: 'waiting for deployment' beyond char 40 is open" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '\n%s\n' '2026-12-15 | widget | Open |' >> "$TMP/def/TF.md"; run
check "a damaged row after a blank line is still counted as unparsed: lower bound" 'echo "$LINE" | grep -q "lower bound"'
reset_fixtures; rm -f "$TMP/state/open-work.json"; run --only asks
check "--only prints a PARTIAL look and publishes no line and no file under the check's name" '[ "$RC" = 0 ] && grep -q "^PARTIAL open-work" "$TMP/out" && [ -z "$LINE" ] && [ ! -e "$TMP/state/open-work.json" ] && [ ! -s "$TMP/state/snapshots.jsonl" ]'

# 10 xreview round 5
reset_fixtures; printf '%s\n' '| 2026-12-15 | cli | ``a|fixed|b`` | Open |' >> "$TMP/def/TF.md"; run
check "a double-backtick code span holding pipes is one cell: the row is open, not closed from a shifted 'fixed'" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-16 | cli | stray | pipe here | Open |' '| 2026-12-16 | cli | a | b | tracked elsewhere |' '| 2026-12-16 | cli | c | d | fixed by e |' >> "$TMP/def/TF.md"; run
check "extra cells: Open stays open, a non-terminal last cell is open, 'fixed by' last cell is closed" '[ "$(src tooling_friction "s[\"count\"]")" = 3 ] && src tooling_friction "s[\"info\"]" | grep -q "extra cells"'

# 11 xreview round 6
reset_fixtures; printf '| 2026-12-16 | cli | undecodable | \xffpen |\n' >> "$TMP/def/TF.md"; run
check "bytes that are not UTF-8 make the source an error (no lossy decode into a believed 'closed' row)" '[ "$(src tooling_friction "s[\"status\"]")" = error ]'
reset_fixtures; printf '| x | CLOSE-DONE | \xff `184ec1c9` |\n' >> "$TMP/def/triage.md"; run
check "an undecodable deferrals triage file is an error, not a partial closure list" '[ "$(src deferrals "s[\"status\"]")" = error ]'

# 12 xreview round 7
reset_fixtures; mkdir -p "$TMP/real-stale"; echo h > "$TMP/real-stale/HANDOFF-stale.md"; touch -d "@$((NOW-60*86400))" "$TMP/real-stale/HANDOFF-stale.md"; ln -s "$TMP/real-stale" "$TMP/link-root"
TEST_HANDOFF_ROOTS="$TMP/proj:$TMP/link-root" run; unset TEST_HANDOFF_ROOTS
check "handoffs: a root that is a symlink is followed (its stale file is counted, not silently missed)" '[ "$(src handoffs "s[\"count\"]")" = 2 ]'

# 13 xreview round 8
reset_fixtures; echo '[]' > "$S/flow-open.json"; echo '[{"id":"cccc3333","state":"in-progress"}]' > "$S/flow-all.json"; run
check "flow: empty --open while the all-states read lists an open row: error, not a zero" '[ "$(src flow "s[\"status\"]")" = error ]'
reset_fixtures; echo '[{"id":"aaaa1111","state":"in-progress"},{"id":"dddd4444","state":"done"}]' > "$S/flow-all.json"; run
check "flow: a done row in the all-states read that --open rightly omits is fine" '[ "$(src flow "s[\"status\"]")" = ok ]'
reset_fixtures; echo '[{"id":"aaaa1111","state":"in-progress"},{"id":"eeee5555","state":"blocked"}]' > "$S/flow-all.json"; run
check "flow: a non-empty --open that lost a blocked row the all-states read has: error" '[ "$(src flow "s[\"status\"]")" = error ]'

# 14 xreview round 9
reset_fixtures; TEST_FLOW_CAP=1 run; unset TEST_FLOW_CAP
check "flow: an --open answer as long as the CLI's cap may be cut off: error, not a count" '[ "$(src flow "s[\"status\"]")" = error ] && src flow "s[\"error\"]" | grep -q "cap"'

# 15 xreview round 10
reset_fixtures; printf '%s\n' '| 2026-12-15 | cli | issue | Fixed | Open' >> "$TMP/def/TF.md"; run
check "a row with no trailing pipe keeps its last cell: the open row is counted, not lost" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | cli | issue | fixed by x' >> "$TMP/def/TF.md"; run
check "a row with no trailing pipe and a closed last cell is closed" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'

# 16 xreview round 11
reset_fixtures; printf '%s\n' '#123 | 2026-12-15 | Open' >> "$TMP/def/TF.md"; run
check "a table-ish line starting with # after the header is counted as unparsed: lower bound, not ok" 'echo "$LINE" | grep -q "lower bound"'

# 17 xreview round 3 of the timer PR: a terminal-led cell that names work left is open; nebula's CLOSED verified is authoritative
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookP | partial | Fixed parser; follow-up needed |' '| 2026-12-15 | hookQ | pr | merged (PR pending) |' '| 2026-12-15 | hookR | replay | CLOSED verified 2026-12-15 (nebula): the guard is not yet needed elsewhere |' >> "$TMP/def/TF.md"; run
check "tooling friction: 'Fixed parser; follow-up needed' and 'merged (PR pending)' are open; a CLOSED verified cell with 'not yet needed' is open too (1 base open + 3)" '[ "$(src tooling_friction "s[\"count\"]")" = 4 ]'

# 18 xreview round 8 of the timer PR
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookV | x | Closed verified; follow-up implementation incomplete and in progress |' '| 2026-12-15 | hookW | y | CLOSED verified 2026-12-15 (nebula): partially applied |' '| 2026-12-15 | hookX | z | CLOSED verified 2026-12-15 (nebula): fully merged |' >> "$TMP/def/TF.md"; run
check "tooling friction: an undated 'Closed verified' with incomplete/in progress is open; a dated CLOSED verified that says partially is open; a clean dated one is closed (1 base + 2)" '[ "$(src tooling_friction "s[\"count\"]")" = 3 ]'
reset_fixtures; printf '%s\n' '| 12-15 | a | /now | x | shipped; implementation incomplete |' '| 12-15 | b | /now | x | shipped, half-done |' '| 12-15 | c | /now | x | shipped; work in progress |' >> "$TMP/def/PF.md"; run
check "plan friction: shipped with incomplete / half-done / in progress is open (1 base open + 3)" '[ "$(src plan_friction "s[\"count\"]")" = 4 ]'

# 19 xreview round 11 of the timer PR: only the triaged row's own id closes
reset_fixtures; printf '%s\n' '| snippet `99999999` | DUP | duplicate of `06d5b83b`, same ask |' >> "$TMP/def/triage.md"; run
check "deferrals: an id mentioned in the evidence of a DUP line does not close that other row (06d5b83b stays open; 184ec1c9 closed by its own line)" '[ "$(src deferrals "s[\"count\"]")" = 1 ] && src deferrals "[i[\"id\"] for i in s[\"items\"]]" | grep -q 06d5b83b'

# 20 xreview round 12 of the timer PR
reset_fixtures; printf '%s\n' '| 2026-12-15 | hookY | mig | In progress — parser migration |' >> "$TMP/def/TF.md"; run
check "tooling friction: a non-terminal cell 'In progress — parser migration' is open (1 base + 1)" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'

# 21 round 13 and the flipped default: a Fix cell is OPEN unless it BEGINS with an explicit terminal marker and names no
# unfinished word anywhere; anything unrecognised is open (the count errs high, never low)
reset_fixtures; printf '%s\n' '| 2026-12-15 | CLI | Incorrect output | Open: investigate pending output | done |' >> "$TMP/def/TF.md"; run
check "r13 #1: an extra-cell row whose folded cells say Open/pending and whose last cell is 'done' is open (1 base + 1)" '[ "$(src tooling_friction "s[\"count\"]")" = 2 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | CLI | stray | pipe | fixed in dreamteam#12 |' >> "$TMP/def/TF.md"; run
check "extra cells with a clean terminal last cell and nothing open in front stay closed (the base 1 open only)" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | Closed verified 2026-12-15; follow-up needed |' '| 2026-12-15 | b | x | Closed verified 2026-12-15; verification failed |' >> "$TMP/def/TF.md"; run
check "r13 #2: 'Closed verified ...; follow-up needed' and '...; verification failed' are open (1 base + 2)" '[ "$(src tooling_friction "s[\"count\"]")" = 3 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | Investigating |' '| 2026-12-15 | b | x | In review |' >> "$TMP/def/TF.md"; run
check "r13 #3: 'Investigating' and 'In review' are open (1 base + 2)" '[ "$(src tooling_friction "s[\"count\"]")" = 3 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | qwerty zxcv 12345 |' '| 2026-12-15 | b | x | Lesson: judge by parsing |' '| 2026-12-15 | c | x | ??? |' >> "$TMP/def/TF.md"; run
check "random junk and unrecognised free text read OPEN: the default is open (1 base + 3)" '[ "$(src tooling_friction "s[\"count\"]")" = 4 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | abc1234 the parser now rejects it |' '| 2026-12-15 | b | x | https://github.com/jphein/dreamteam/pull/428 |' '| 2026-12-15 | c | x | merged in dreamteam#9 |' '| 2026-12-15 | d | x | Done. |' >> "$TMP/def/TF.md"; run
check "explicit terminal markers (a sha, a PR link, merged, done) with nothing unfinished are closed (the base 1 open only)" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'

# 22 handoffs: an unreadable directory is a counted lower bound, never an error (the final familiar run failed the whole line on one)
reset_fixtures; mkdir -p "$TMP/proj/locked/inner"; chmod 000 "$TMP/proj/locked"; run
chmod 755 "$TMP/proj/locked"
check "handoffs: a directory find cannot enter is a lower-bound note, the source stays ok" '[ "$(src handoffs "s[\"status\"]")" = ok ] && src handoffs "s.get(\"note\",\"\")" | grep -q "not readable"'

# 23 the JP / household split of the asks (plan.realm.watch /api/asks: on_now and household fields)
reset_fixtures; run
check "asks split: the fixture reads jp 1 (1 on now), household 1, other 0, and the line says so" '[ "$(src asks "s[\"split\"][\"jp\"]")" = 1 ] && [ "$(src asks "s[\"split\"][\"on_now_jp\"]")" = 1 ] && [ "$(src asks "s[\"split\"][\"household\"]")" = 1 ] && [ "$(src asks "s[\"split\"][\"other\"]")" = 0 ] && echo "$LINE" | grep -q "asks 2 (jp 1 of which 1 on now, household 1, other 0)"'
check "asks split: items carry assignee, household and on_now; household does not touch the count of record" '[ "$(src asks "s[\"count\"]")" = 2 ] && [ "$(src asks "[i[\"household\"] for i in s[\"items\"]]")" = "[False, True]" ]'
check "asks split: the snapshot line records it" 'grep -q "\"asks_split\"" "$TMP/state/snapshots.jsonl"'
reset_fixtures; rm -f "$TMP/ask.key"; run
check "asks split: no key on this host: the count stays, the split is NOT published, and the line is a lower bound" '[ "$(src asks "s[\"count\"]")" = 2 ] && [ "$(src asks "s.get(\"split\")")" = None ] && echo "$LINE" | grep -q "lower bound for asks"'
reset_fixtures; echo '[]' > "$S/asks-api.json"; run
check "asks split: a blind API that returns [] while the CLI lists 2 asks does not reconcile: no split, a lower bound" '[ "$(src asks "s.get(\"split\")")" = None ] && src asks "s.get(\"note\",\"\")" | grep -q "did not reconcile"'
reset_fixtures; echo '[{"id":"0123456789ab","status":"open","assignee":"jp","on_now":true,"household":false},{"id":"ba98765432cd","status":"open","assignee":"cassandra","on_now":false,"household":true}]' > "$S/asks-api.json"; run
check "asks split: a status that differs between the API and the CLI does not reconcile" 'src asks "s.get(\"note\",\"\")" | grep -q "status(es) differ"'
reset_fixtures; echo '[{"id":"0123456789ab","status":"open","assignee":"jp","on_now":"yes","household":false},{"id":"ba98765432cd","status":"snoozed","assignee":"cassandra","on_now":false,"household":true}]' > "$S/asks-api.json"; run
check "asks split: a household/on_now that is not a boolean does not reconcile" 'src asks "s.get(\"note\",\"\")" | grep -q "booleans"'
reset_fixtures; echo 'not json' > "$S/asks-api.json"; run
check "asks split: an API that does not return JSON is a note, not a crash and not a guess" '[ "$(src asks "s[\"status\"]")" = ok ] && [ "$(src asks "s.get(\"split\")")" = None ] && src asks "s.get(\"note\",\"\")" | grep -q "unavailable"'
check "asks split: the key is never written to the output or the JSON" '! grep -rq "fixture-key-not-a-secret" "$TMP/out" "$TMP/err" "$TMP/state" "$TMP/checks" 2>/dev/null'
# xreview round 1 of the split PR: a key with a newline makes http.client echo it in an exception: only a fixed message may be written
reset_fixtures; printf 'leaky-token-123\nx\n' > "$TMP/ask.key"; TEST_ASKS_API="http://127.0.0.1:9/api/asks" run; unset TEST_ASKS_API
check "asks split: a key that makes the HTTP client raise is never echoed (only the exception type is written)" '! grep -rq "leaky-token-123" "$TMP/out" "$TMP/err" "$TMP/state" "$TMP/checks" 2>/dev/null'
reset_fixtures; : > "$S/ask-open.txt"; : > "$S/ask-snoozed.txt"; : > "$S/ask-handback.txt"; echo "0123456789ab  [done] x  due none  1m  f  a→b  key=k" > "$S/ask-all.txt"; echo '[]' > "$S/asks-api.json"; run
check "asks split: with no active asks there is nothing to split: no split and no note (an empty API answer is not trusted as a control)" '[ "$(src asks "s.get(\"split\")")" = None ] && [ "$(src asks "s.get(\"note\",\"\")")" = "" ]'

# deferrals as a bullet list (Sen 12-19 08:1x: the lists since 12-18 are '- <lane> · <when> · <text>' lines)
reset_fixtures
cat > "$TMP/def/roll/DEFERRALS-2026-12-15.md" <<'EOF'
# Deferrals as of Tue 2026-12-15 (example)
Every "later" with its owner, time and tracker.
## Sat batch
- ha · 00:07 (184ec1c9) · example r2 at d8d6d73; then another
- nebula · Mon 12:00 · example steps, nothing filed yet
- pbx · 09:00 (aabbccdd) · example probe, done 09:12
- ubox0 · tonight · example pins: moot since the move
- raven · Sun · the rollout is done when the mirror reads green
EOF
run
check "deferrals: a bullet list is read: the triaged id and the done and moot lines are closed; done inside a sentence stays open (2 open)" '[ "$(src deferrals "s[\"status\"]")" = ok ] && [ "$(src deferrals "s[\"count\"]")" = 2 ] && [ "$(src deferrals "s[\"items\"][0][\"owner\"]")" = nebula ]'
check "deferrals: a bullet without a Flow id gets a stable id" '[ "$(src deferrals "s[\"items\"][0][\"id\"][:2]")" = d- ]'
printf '# Deferrals\nnothing in either shape here\n' > "$TMP/def/roll/DEFERRALS-2026-12-15.md"; run
check "deferrals: neither a table nor bullets is still an error" '[ "$(src deferrals "s[\"status\"]")" = error ]'

# 22. the mark friction-row.sh --closed writes: '; closed: <reason> <date>' after whatever the cell already said
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open [STILL OPEN verified 2026-12-15]: add the guard; due: 2026-12-27 lane-a; closed: status quo, still open elsewhere 2026-12-25 |' '| 2026-12-15 | b | x | open; closed: duplicate of the newer row 2026-12-25 |' >> "$TMP/def/TF.md"; run
check "closed mark: a cell beginning 'open' with a --closed mark is closed, its old words and the reason's notwithstanding (the base 1 open only)" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open; closed: soon |' '| 2026-12-15 | b | x | open; the gate closed 2026-12-25 |' '| 2026-12-15 | c | x | open; closed: by design 2026-12-01; reopened: ruled back in 2026-12-02 |' >> "$TMP/def/TF.md"; run
check "closed mark: no date, no mark shape, or a later reopened mark stays open (1 base + 3)" '[ "$(src tooling_friction "s[\"count\"]")" = 4 ]'

# 23. the mark friction-row.sh --shipped writes: '; fixed: <sha or owner/repo@sha> <date>'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open [STILL OPEN verified 2026-12-15]: add it; due: 2026-12-27 lane-a; fixed: abc1234 2026-12-25 |' '| 2026-12-15 | b | x | open; fixed: example-org/example-repo@7b77d58aa 2026-12-25 |' '| 2026-12-15 | c | x | open; fixed: abc1234 2026-12-20; due: 2026-12-27 lane-a |' >> "$TMP/def/TF.md"; run
check "shipped mark: a cell beginning 'open' with a --shipped mark is closed (the base 1 open only)" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open; fixed: the parser 2026-12-25 |' '| 2026-12-15 | b | x | open; fixed: abc1234 |' '| 2026-12-15 | c | x | open; not fixed: abc1234 2026-12-25 |' '| 2026-12-15 | d | x | open; fixed: abc1234 2026-12-20; reopened: it came back 2026-12-26 |' >> "$TMP/def/TF.md"; run
check "shipped mark: no sha, no date, other words or a later reopened mark stays open (1 base + 4)" '[ "$(src tooling_friction "s[\"count\"]")" = 5 ]'

# 24. friction-row.sh counts a fixed mark with text after its date (rows carry "(#310)"); open-work uses the same pattern
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open; fixed: example-org/example-repo@7b77d58aa 2026-12-25 (#310) |' '| 2026-12-15 | b | x | open; fixed: abc1234 2026-12-25 (#460); due: 2026-12-27 lane-a |' >> "$TMP/def/TF.md"; run
check "shipped mark: text after the date still closes (the base 1 open only)" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
# 25. Oracle rows on #711 (12-29): a hand-edited cell must not read an open row as closed
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open; fixed: abc1234 2026-12-20 did not fix it, still failing |' '| 2026-12-15 | b | x | open; closed: once #712 lands 2099-01-15 |' '| 2026-12-15 | c | x | open; closed: dup 2026-12-25; STILL OPEN verified 2026-12-28: still broken |' '| 2026-12-15 | e | x | open; fixed: abc1234 2099-01-01 |' '| 2026-12-15 | f | x | open; fixed: abc1234 2026-12-20; did not work, still failing |' '| 2026-12-15 | g | x | x; fixed: abc1234 2026-12-20 (12" panel); reopened: regressed 2026-12-28 |' '| 2026-12-15 | h | x | open; closed: dup 2026-12-25; STILL OPEN verified 2026-12-28 (nebula, read-only replay) |' '| 2026-12-15 | i | x | open; fixed: abc1234 2026-12-20; fixed: def5678 2026-12-22 did not fix it on gpu0 |' '| 2026-12-15 | j | x | open; fixed: abc1234 2026-12-20; fails again on katana |' '| 2026-12-15 | k | x | open; fixed: abc1234 2026-12-20; the fix did not hold |' >> "$TMP/def/TF.md"; run
check "marks: unfinished words after a fixed mark, a future date, a later STILL OPEN, a later part that undoes it, a reopened: after a quote, a bare STILL OPEN line, a later fixed mark that says it failed, fails again, or did not hold stays open (1 base + 10)" '[ "$(src tooling_friction "s[\"count\"]")" = 11 ]'
reset_fixtures; printf '%s\n' '| 2026-12-15 | a | x | open; closed: dup 2026-12-25; the "x" test passes again |' '| 2026-12-15 | b | x | open: users said "slow"; fixed: abc1234 2026-12-25 |' '| 2026-12-15 | c | x | open; closed: dup 2026-12-25; STILL OPEN verified 2026-12-28; closed: really moot 2026-12-28 |' '| 2026-12-15 | d | x | open [STILL OPEN verified 2026-12-15]: x; fixed: abc1234 2026-12-20; due: 2026-12-27 lane-a |' '| 2026-12-15 | e | x | saw a 12" gap, "a" "b" "c"; fixed: abc1234 2026-12-20 |' '| 2026-12-15 | f | x | open; fixed: abc1234 2026-12-20 (#310: the guard no longer fails) |' '| 2026-12-15 | g | x | open; fixed: abc1234 2026-12-20 (#310, no regression in the suite) |' '| 2026-12-15 | h | x | open; fixed: abc1234 2026-12-20 (#310); reopen with the exact blocked text if it recurs |' >> "$TMP/def/TF.md"; run
check "marks: a quote that closes before the mark, words after a closed reason, a closed mark after a STILL OPEN line, a STILL OPEN before the mark, quotes before a mark, no longer fails, no regression, and the ledger's reopen-if-it-recurs line still close (the base 1 open only)" '[ "$(src tooling_friction "s[\"count\"]")" = 1 ]'
MARK_SH=$(sed -n "s/^MARK='\(.*\)'$/\1/p" "$ROOT/scripts/friction-row.sh")
check "the fixed pattern is friction-row.sh's MARK, character for character" '[ -n "$MARK_SH" ] && grep -qF -- "r\"$MARK_SH\"" "$ROOT/scripts/lib/open_work.py"'
# 26. the tree walks have their own budget (12-29 08:09: both walks, branches and handoffs, were cut at 360 s, three times the
# per-call TIMEOUT, inside a unit given 40 min the same morning). Slow stubs stand in for a busy disk: the handoffs find and
# the unpushed-commits walker each take 8 s while the per-call timeout is 2 s.
SLOW="$TMP/slow"; mkdir -p "$SLOW"
cat > "$SLOW/find" <<EOF
#!/usr/bin/env bash
case "\$*" in *"HANDOFF*.md"*) sleep 8 ;; esac
exec $(command -v find) "\$@"
EOF
cat > "$SLOW/python3" <<EOF
#!/usr/bin/env bash
case "\$*" in *unpushed_commits.py*) sleep 8 ;; esac
exec $(command -v python3) "\$@"
EOF
chmod +x "$SLOW/find" "$SLOW/python3"
reset_fixtures; PATH="$SLOW:$PATH" OPEN_WORK_TIMEOUT=2 run
check "walk budget: an 8 s handoffs walk is read when the per-call timeout is 2 s (the walk is not capped at 3 x 2 s)" '[ "$(src handoffs "s[\"status\"]")" = ok ]'
check "walk budget: an 8 s unpushed-commits walk is read when the per-call timeout is 2 s" '[ "$(src branches "s[\"status\"]")" = ok ]'
# The check name carries the host off familiar (check_name: open-work-<host>), and lane hosts have digits in their names:
# pin one here so the line is matched the same way on every host (the merge-result gate on a lane host failed 106/1).
reset_fixtures; PATH="$SLOW:$PATH" OPEN_WORK_TIMEOUT=2 OPEN_WORK_WALK_TIMEOUT=3 DREAMTEAM_CHECK_HOST=lanehost1 run
check "walk budget: a walk past OPEN_WORK_WALK_TIMEOUT is still an error, never a zero (handoffs and branches)" '[ "$(src handoffs "s[\"status\"]")" = error ] && [ "$(src branches "s[\"status\"]")" = error ] && echo "$LINE" | grep -q "^CHECK [a-z0-9-]* fail"'

echo "open-work tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
