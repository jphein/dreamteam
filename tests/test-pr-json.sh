#!/usr/bin/env bash
# dreamteam — --json on pr-gate.sh, pr-merge.sh and cascade.sh (dreamteam#199), and the proof that WITHOUT --json
# nothing changes: every lane's merge runs through these scripts.
#
#   1. --json: one object on stdout at exit, the human lines on stderr, the exit code unchanged, exit 5 (and no API
#      call) when jq does not work.
#   2. Without --json: main's copy of the three scripts (git show $PR_JSON_BASE, default aeb6caf, the main this
#      branch last merged) and this tree's copy run through the same scenarios; stdout, stderr, the exit code and every
#      API call must be byte-identical (PR_JSON_GIT names another checkout to read it from). Without that commit in reach (a tree with no git history) this part is SKIPPED
#      and says so; it never passes silently.
#
# ISOLATION: the same gh stub as tests/test-pr-tools.sh (fixtures through the REAL jq and the script's own --jq filter;
# every call, GET included, is logged). No network, no credentials, no GitHub. Exit 0 = all pass.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/scripts/pr-gate.sh"; MERGE="$ROOT/scripts/pr-merge.sh"; CASCADE="$ROOT/scripts/cascade.sh"
PASS=0; FAIL=0; SKIP=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf -- "${TMP:?}"' EXIT
FIX="$TMP/fix"; mkdir -p "$FIX"

cat > "$TMP/gh" <<'GHEOF'
#!/usr/bin/env bash
set -uo pipefail
FIX="${STUB_FIX:?}"; LOG="${STUB_LOG:?}"
method="GET"; path=""; jqf="."; seen_api=0; extra=""
while [ $# -gt 0 ]; do
  case "$1" in
    api)        seen_api=1; shift ;;
    -X)         method="$2"; shift 2 ;;
    --jq)       jqf="$2"; shift 2 ;;
    -f|-F)      case "${2:-}" in merge_method=*|sha=*) extra="$extra $2" ;; esac; shift 2 ;;
    --paginate|--silent) shift ;;
    -*)         shift ;;
    *)          [ -z "$path" ] && path="$1"; shift ;;
  esac
done
[ "$seen_api" = "1" ] || { echo "stub: only 'gh api' is supported (got: $path)" >&2; exit 1; }
echo "$method $path$extra" >> "$LOG"
key=$(printf '%s' "${path%%\?*}" | tr '/' '_')
f="$FIX/${method}_${key}.json"
[ -f "$f" ] || f="$FIX/GET_${key}.json"
[ -f "$f" ] || { echo "stub: no fixture for $method $path" >&2; exit 1; }
jq -r "$jqf" < "$f"
GHEOF
chmod +x "$TMP/gh"
LOG="$TMP/calls.log"; : > "$LOG"
GHENV=(DREAMTEAM_GH="$TMP/gh" STUB_FIX="$FIX" STUB_LOG="$LOG")

fixture() { cat > "$FIX/$1.json"; }
checks() { # checks <sha> <name@conclusion@status> …
  local sha="$1"; shift
  { echo '{"check_runs":['
    local first=1 e n c s
    for e in "$@"; do
      IFS='@' read -r n c s <<< "$e"
      [ $first -eq 1 ] || echo ','
      first=0
      printf '{"name":"%s","conclusion":%s,"status":"%s"}' "$n" "$([ -z "$c" ] && echo null || echo "\"$c\"")" "$s"
    done
    echo ']}'
  } > "$FIX/GET_repos_o_r_commits_${sha}_check-runs.json"
}
pull() { # pull <pr> <sha> <draft> <state> <merged> <branch> <base> [changed file]
  fixture "GET_repos_o_r_pulls_$1" <<JSON
{"number":$1,"title":"change $1","head":{"sha":"$2","ref":"$6"},"base":{"ref":"$7"},
 "draft":$3,"state":"$4","merged":$5,"changed_files":1}
JSON
  printf '{"files":[{"filename":"%s"}]}\n' "${8:-README.md}" > "$FIX/GET_repos_o_r_compare_$7...$2.json"
}

# the fixtures every section shares
pull 1 aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 false open false feat/x main
checks aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 "test-linux@success@completed" "lint@success@completed" "CodeRabbit@@queued" "DeepSource: Analysis@@queued"
pull 2 bbbb2222bbbb2222bbbb2222bbbb2222bbbb2222 false open false feat/y main
checks bbbb2222bbbb2222bbbb2222bbbb2222bbbb2222 "test-linux@failure@completed" "test-macos@@in_progress" "lint@success@completed"
pull 5 eeee5555eeee5555eeee5555eeee5555eeee5555 true open false feat/draft main
checks eeee5555eeee5555eeee5555eeee5555eeee5555 "test-linux@success@completed"
pull 6 ffff6666ffff6666ffff6666ffff6666ffff6666 false open false feat/nociv main
checks ffff6666ffff6666ffff6666ffff6666ffff6666
pull 7 abab7777abab7777abab7777abab7777abab7777 false open false feat/sens main scripts/pr-merge.sh
checks abab7777abab7777abab7777abab7777abab7777 "test-linux@success@completed"
fixture GET_repos_o_r_issues_7_comments <<< '[]'
# every merge needs a stamp at the head (pr-merge.sh): an OWNER comment whose whole text is the stamp
stamp() { printf '[{"author_association":"OWNER","body":"sen-stamp: %s"}]\n' "$2" > "$FIX/GET_repos_o_r_issues_$1_comments.json"; }
pull 8 cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888 false open false feat/rej main
checks cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888 "test-linux@success@completed"
pull 10 dddd1010dddd1010dddd1010dddd1010dddd1010 false closed true feat/old main
pull 11 eeee1111eeee1111eeee1111eeee1111eeee1111 false open false feat/behind main
stamp 1 aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111; stamp 2 bbbb2222bbbb2222bbbb2222bbbb2222bbbb2222; stamp 6 ffff6666ffff6666ffff6666ffff6666ffff6666; stamp 8 cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888; stamp 11 eeee1111eeee1111eeee1111eeee1111eeee1111
fixture GET_repos_o_r_commits_main <<< '{"sha":"9999abcd0000"}'
fixture GET_repos_o_r_commits_HEAD <<< '{"sha":"9999abcd0000"}'
fixture PUT_repos_o_r_pulls_1_merge <<< '{"merged":true,"sha":"9999abcd0000"}'
fixture PUT_repos_o_r_pulls_6_merge <<< '{"merged":true,"sha":"9999abcd0000"}'
fixture DELETE_repos_o_r_git_refs_heads_feat_x <<< '{}'
fixture GET_repos_o_r_compare_main...feat_x <<< '{"behind_by":0}'
fixture GET_repos_o_r_compare_main...feat_y <<< '{"behind_by":0}'
fixture GET_repos_o_r_compare_main...feat_nociv <<< '{"behind_by":0}'
fixture GET_repos_o_r_compare_main...feat_behind <<< '{"behind_by":2}'

RC=0; OUT=""
jrun() { : > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" bash "$@" 2>"$TMP/err") || RC=$?; }
one() { [ -n "$OUT" ] && [ "$(printf '%s\n' "$OUT" | wc -l)" = 1 ] && printf '%s' "$OUT" | jq -e . >/dev/null 2>&1; }
jok() { # jok <label> <expected rc> <jq filter>
  if [ "$RC" = "$2" ] && one && printf '%s' "$OUT" | jq -e "$3" >/dev/null 2>&1; then pass "$1"
  else fail "$1 — rc $RC (want $2): $OUT $(head -c 300 "$TMP/err")"; fi
}
mkdir -p "$TMP/nojq"; printf '#!/bin/sh\nexit 127\n' > "$TMP/nojq/jq"; chmod +x "$TMP/nojq/jq"

echo "── pr-gate.sh --json ─────────────────────────────────────────────"
jrun "$GATE" --json o/r 1
jok "green: verdict green, the counts, the ignored names whole" 0 '.tool == "pr-gate" and .ok == true and .verdict == "green" and .exit_code == 0 and .repo == "o/r" and .pr == 1 and .sha == "aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111" and .draft == false and .state == "open" and .counted == 2 and .bad == 0 and .ignored == 2 and .ignored_names == ["CodeRabbit","DeepSource: Analysis"] and .failing == [] and (.message | startswith("GATE OK"))'
grep -q "GATE OK" "$TMP/err" && pass "green: the human verdict is on stderr" || fail "green: no verdict on stderr"
jrun "$GATE" o/r 2 --json
jok "failing + running: not_green, both named in failing, --json after the operands" 1 '.verdict == "not_green" and .bad == 2 and .counted == 3 and .failing == [{"name":"test-linux","conclusion":"failure","status":"completed"},{"name":"test-macos","conclusion":"","status":"in_progress"}]'
[ "$(grep -c 'GATE FAILED' "$TMP/err")" = 1 ] && pass "the verdict line is on stderr once, not twice, under --json" || fail "verdict count on stderr: $(grep -c 'GATE FAILED' "$TMP/err")"
jrun "$GATE" --json o/r 5;   jok "a draft: not_green, draft true" 1 '.verdict == "not_green" and .draft == true and .counted == null'
jrun "$GATE" --json o/r 6;   jok "no check runs: no_checks, exit 4" 4 '.verdict == "no_checks" and .counted == 0'
jrun "$GATE" --json o/r 999; jok "an unreadable PR: unreadable, exit 3, sha null" 3 '.verdict == "unreadable" and .sha == null and .pr == 999'
jrun "$GATE" --json o/r;     jok "usage: exit 2, verdict usage, nothing read" 2 '.verdict == "usage" and .repo == null'
[ ! -s "$LOG" ] && pass "usage: no API call" || fail "usage called: $(cat "$LOG")"
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$GATE" --json o/r 1 2>"$TMP/err") || RC=$?
[ "$RC" = 5 ] && [ ! -s "$LOG" ] && pass "--json without a working jq: exit 5, nothing read" || fail "no jq — rc $RC, calls $(cat "$LOG")"

echo "── pr-merge.sh --json ────────────────────────────────────────────"
jrun "$MERGE" --json --dry-run o/r 1
jok "dry run: would_merge, the gate passed, the stamp found" 0 '.tool == "pr-merge" and .ok == true and .outcome == "would_merge" and .reason == null and .dry_run == true and .pr == 1 and .sha == "aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111" and .base == "main" and .branch == "feat/x" and .method == "squash" and .gate == "passed" and .gate_exit == 0 and .stamp == "found" and .new_base_sha == null and .branch_deleted == null and .title == "change 1"'
! grep -q '^PUT' "$LOG" && pass "dry run: no PUT" || fail "dry run merged: $(cat "$LOG")"
grep -q "DRY RUN: would merge (squash)" "$TMP/err" && grep -q "GATE OK" "$TMP/err" && pass "dry run: the merge's and the gate's lines are on stderr" || fail "dry run stderr: $(cat "$TMP/err")"
jrun "$MERGE" --json --delete-branch --method merge o/r 1
jok "merge: merged, the new base sha, the branch deleted, the method" 0 '.outcome == "merged" and .new_base_sha == "9999abcd0000" and .branch_deleted == true and .method == "merge" and .dry_run == false'
grep -q 'PUT repos/o/r/pulls/1/merge merge_method=merge sha=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111' "$LOG" && pass "merge: the PUT carries the method and the gated head" || fail "merge PUT: $(cat "$LOG")"
jrun "$MERGE" --json --gated-sha aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1
jok "--gated-sha at the head: gate skipped, merged, branch kept" 0 '.gate == "skipped" and .gate_exit == null and .outcome == "merged" and .branch_deleted == null'
jrun "$MERGE" --json o/r 2
jok "a red gate: gate_refused, exit 1, gate_exit 1" 1 '.outcome == "gate_refused" and .reason == "gate_refused" and .gate == "refused" and .gate_exit == 1'
! grep -q '^PUT' "$LOG" && pass "a red gate: no PUT" || fail "red gate merged: $(cat "$LOG")"
jrun "$MERGE" --json o/r 7
jok "a sensitive path, no stamp: no_stamp, exit 4" 4 '.outcome == "no_stamp" and .reason == "no_stamp" and .stamp == "missing" and .gate == null'
jrun "$MERGE" --json o/r 8
jok "the merge API refuses: error, merge_rejected, exit 3" 3 '.outcome == "error" and .reason == "merge_rejected" and .gate == "passed"'
jrun "$MERGE" --json o/r 999
jok "an unreadable PR: error, pr_unreadable, exit 3" 3 '.reason == "pr_unreadable" and .sha == null'
jrun "$MERGE" --json --method rebase o/r 1
jok "usage after --json: usage, exit 2" 2 '.outcome == "usage" and .reason == "usage"'
[ ! -s "$LOG" ] && pass "usage: no API call" || fail "usage called: $(cat "$LOG")"
jrun "$MERGE" --gated-sha 1234567000000000000000000000000000000000 --json o/r 1
jok "--json after a valued option is still seen" 0 '.outcome == "merged" and .gate == "passed"'
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$MERGE" --json o/r 1 2>"$TMP/err") || RC=$?
[ "$RC" = 5 ] && [ ! -s "$LOG" ] && pass "--json without a working jq: exit 5, no API call, nothing merged" || fail "no jq — rc $RC, calls $(cat "$LOG")"

echo "── cascade.sh --json ─────────────────────────────────────────────"
jrun "$CASCADE" --json --dry-run o/r 10 1:lane-a
jok "dry run: complete, an already-merged row and a would_merge row" 0 '.tool == "cascade" and .ok == true and .outcome == "complete" and .dry_run == true and .merged_count == 2 and .total == 2 and .stopped_at == null and .head_sha == "9999abcd0000" and .prs == [{"pr":10,"lane":null,"outcome":"already_merged","sha":"dddd1010dddd1010dddd1010dddd1010dddd1010","branch":"feat/old","base":"main","title":"change 10"},{"pr":1,"lane":"lane-a","outcome":"would_merge","sha":"aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111","branch":"feat/x","base":"main","title":"change 1"}]'
grep -q "CASCADE COMPLETE" "$TMP/err" && pass "dry run: the human lines are on stderr" || fail "cascade stderr: $(cat "$TMP/err")"
jrun "$CASCADE" --json o/r 1
jok "merge: a merged row; the merge's own lines stay off stdout" 0 '.outcome == "complete" and .prs[0].outcome == "merged" and .merged_count == 1'
grep -q 'PUT repos/o/r/pulls/1/merge' "$LOG" && grep -q "MERGED o/r#1" "$TMP/err" && pass "merge: the PUT happened and its MERGED line is on stderr" || fail "cascade merge: $(cat "$LOG")"
jrun "$CASCADE" --json o/r 1 11:lane-b
jok "behind: needs_rebase, rebase_needed, behind_by, the base sha, stopped at 11" 1 '.outcome == "needs_rebase" and .reason == "rebase_needed" and .behind_by == 2 and .base_sha == "9999abcd0000" and .stopped_at == 11 and .merged_count == 1 and .prs[0].pr == 1'
jrun "$CASCADE" --json o/r 2
jok "red: stopped, not_green, exit 3" 3 '.outcome == "stopped" and .reason == "not_green" and .stopped_at == 2 and .prs == []'
jrun "$CASCADE" --json o/r 6
jok "no CI: stopped, no_ci" 3 '.reason == "no_ci" and .stopped_at == 6'
jrun "$CASCADE" --json o/r 999
jok "an unreadable PR: stopped, pr_unreadable" 3 '.reason == "pr_unreadable" and .stopped_at == 999'
jrun "$CASCADE" --json o/r
jok "usage: exit 2" 2 '.outcome == "usage" and .stopped_at == null'
jrun "$CASCADE" --allow-no-ci "reviewed by a person" --json o/r 6
jok "--json after a valued option is still seen; --allow-no-ci proceeds" 0 '.outcome == "complete"'
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$CASCADE" --json o/r 1 2>"$TMP/err") || RC=$?
[ "$RC" = 5 ] && [ ! -s "$LOG" ] && pass "--json without a working jq: exit 5, no API call" || fail "no jq — rc $RC, calls $(cat "$LOG")"

echo "── without --json: byte-identical to main's scripts ──────────────"
GITDIR="${PR_JSON_GIT:-$ROOT}"   # where main's copy is read from (a test run on a copy of the tree points it at a checkout)
BASE="${PR_JSON_BASE:-aeb6caff2ff937c0143d8594a5d6916b13a249a0}"; M="$TMP/main/scripts"; B="$TMP/branch/scripts"; mkdir -p "$M" "$B"
if git -C "$GITDIR" cat-file -e "$BASE:scripts/pr-merge.sh" 2>/dev/null; then
  for s in pr-gate pr-merge cascade; do git -C "$GITDIR" show "$BASE:scripts/$s.sh" > "$M/$s.sh"; cp "$ROOT/scripts/$s.sh" "$B/$s.sh"; done
  same() { # same <label> <script> <args…>: main's copy and this tree's copy, the same fixtures, the same everything
    local l=$1 s=$2 d; shift 2
    for d in main branch; do
      : > "$LOG"; local rc=0
      env "${GHENV[@]}" bash "$TMP/$d/scripts/$s.sh" "$@" > "$TMP/$d.out" 2> "$TMP/$d.err" || rc=$?
      echo "$rc" > "$TMP/$d.rc"; cp "$LOG" "$TMP/$d.calls"
      sed -i "s|$TMP/$d/scripts|DIR|g" "$TMP/$d.out" "$TMP/$d.err"
    done
    if cmp -s "$TMP/main.out" "$TMP/branch.out" && cmp -s "$TMP/main.err" "$TMP/branch.err" && cmp -s "$TMP/main.rc" "$TMP/branch.rc" && cmp -s "$TMP/main.calls" "$TMP/branch.calls"; then
      pass "same as main: $l (rc $(cat "$TMP/main.rc"), $(wc -l < "$TMP/main.calls") calls)"
    else fail "differs from main: $l — $(diff "$TMP/main.out" "$TMP/branch.out" | head -5) $(diff "$TMP/main.err" "$TMP/branch.err" | head -5) rc $(cat "$TMP/main.rc")/$(cat "$TMP/branch.rc")"; fi
  }
  same "gate green"                pr-gate o/r 1
  same "gate red + running"        pr-gate o/r 2
  same "gate draft"                pr-gate o/r 5
  same "gate no checks"            pr-gate o/r 6
  same "gate unreadable"           pr-gate o/r 999
  same "gate usage"                pr-gate o/r
  same "merge dry run"             pr-merge --dry-run o/r 1
  same "merge"                     pr-merge o/r 1
  same "merge --delete-branch"     pr-merge --delete-branch o/r 1
  same "merge --method merge"      pr-merge --method merge o/r 1
  same "merge --gated-sha head"    pr-merge --gated-sha aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1
  same "merge --gated-sha moved"   pr-merge --gated-sha 1234567000000000000000000000000000000000 o/r 1
  same "merge red gate"            pr-merge o/r 2
  same "merge no CI"               pr-merge o/r 6
  same "merge sensitive, no stamp" pr-merge o/r 7
  same "merge rejected"            pr-merge o/r 8
  same "merge unreadable"          pr-merge o/r 999
  same "merge usage (rebase)"      pr-merge --method rebase o/r 1
  same "merge usage (no operands)" pr-merge --dry-run
  same "cascade dry run"           cascade --dry-run o/r 10 1:lane-a
  same "cascade merge"             cascade o/r 1
  same "cascade behind"            cascade o/r 1 11:lane-b
  same "cascade red"               cascade o/r 2
  same "cascade no CI"             cascade o/r 6
  same "cascade --allow-no-ci"     cascade --allow-no-ci "reviewed by a person" o/r 6
  same "cascade unreadable"        cascade o/r 999
  same "cascade bad spec"          cascade o/r x1
  same "cascade usage"             cascade o/r
else
  SKIP=$((SKIP+1)); echo "SKIP: main's scripts ($BASE) are not in reach of $GITDIR; the byte-identical comparison did not run"
fi

echo "pr-json: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" = 0 ]
