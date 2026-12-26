#!/usr/bin/env bash
# dreamteam — regression tests for the PR gate / merge / cascade tools.
#
#   • scripts/pr-gate.sh    — is this PR ACTUALLY green? (REST only)
#   • scripts/pr-merge.sh   — squash-merge via REST, gate-first
#   • scripts/cascade.sh    — merge a queue in order, rebasing just in time
#
# THE TWO BUGS THESE PIN, both measured during the 2026-09-11 wave:
#
#  1. A BLANK CONCLUSION IS A RUNNING CHECK. GitHub reports an in-flight check
#     as {status:"in_progress", conclusion:null}. Any gate that treats "not
#     failed" as "passed" merges mid-run. Tested directly (test: running check).
#
#  2. THE VERDICT IS THE EXIT CODE, AND A PIPE THROWS IT AWAY.
#     `pr-gate.sh o/r 1 | tail -5` exits 0 — tail's status — no matter what the
#     gate decided. That is why the gate also prints its verdict to stderr, and
#     why there is a test asserting the piped case still SHOWS the failure.
#
# ISOLATION: `gh` is stubbed through the scripts' DREAMTEAM_GH seam and serves
# fixture JSON from a temp dir, piped through the REAL jq with the REAL --jq
# filter the script passed. No network, no credentials, no GitHub.
#
# Run standalone:  bash tests/test-pr-tools.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/scripts/pr-gate.sh"
MERGE="$ROOT/scripts/pr-merge.sh"
CASCADE="$ROOT/scripts/cascade.sh"

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FIX="$TMP/fix"; mkdir -p "$FIX"

# ── the gh stub ──────────────────────────────────────────────────────────────
# Serves $FIX/<path with / and ?… flattened>.json through the caller's own --jq
# filter. A missing fixture exits 1, which is how the scripts see "unreadable".
# Mutating calls (-X PUT/DELETE) append to $TMP/calls.log so we can assert what
# the tools DID, not just what they printed.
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
    -f|-F)      case "${2:-}" in merge_method=*|body=@*) extra=" $2" ;; esac; shift 2 ;;
    --paginate|--silent) shift ;;
    -*)         shift ;;
    *)          [ -z "$path" ] && path="$1"; shift ;;
  esac
done
[ "$seen_api" = "1" ] || { echo "stub: only 'gh api' is supported (got: $path)" >&2; exit 1; }
echo "$method $path$extra" >> "$LOG"
key=$(printf '%s' "${path%%\?*}" | tr '/' '_')
# <METHOD>_<key>.http = an HTTP error, as the real gh reports one (probed 2026-12-19 with a 404): the raw body on
# stdout (the --jq filter is NOT applied), "gh: <message> (HTTP <code>)" on stderr, exit 1. First line: the code.
h="$FIX/${method}_${key}.http"
if [ -f "$h" ]; then
  code=$(head -n 1 "$h"); body=$(tail -n +2 "$h")
  printf '%s' "$body"; echo "gh: $(jq -r '.message' <<< "$body") (HTTP $code)" >&2; exit 1
fi
f="$FIX/${method}_${key}.json"
[ -f "$f" ] || f="$FIX/GET_${key}.json"
[ -f "$f" ] || { echo "stub: no fixture for $method $path" >&2; exit 1; }
if [ "$jqf" = .merged ] && [ -f "$FIX/merged_$key" ]; then cat "$FIX/merged_$key"; exit 0; fi
jq -r "$jqf" < "$f"; jrc=$?
case "$method $path" in "PUT "*/merge) [ "$jrc" = 0 ] && jq -e '.merged == true' < "$f" >/dev/null 2>&1 && [ ! -f "$FIX/${method}_${key}.exit" ] \
  && { k=${key%_merge}; [ -f "$FIX/merged_$k" ] || echo true > "$FIX/merged_$k"; } ;; esac
# <fixture>.next takes the fixture's place after one read of .mergeable: GitHub finishing its computation
case "$jqf" in *mergeable*) [ -f "$f.next" ] && mv "$f.next" "$f" ;; esac
# <METHOD>_<key>.exit = the exit code after the answer (a wrapper that says merged but exits non-zero)
x="$FIX/${method}_${key}.exit"; if [ -f "$x" ]; then exit "$(cat "$x")"; fi
exit "$jrc"
GHEOF
chmod +x "$TMP/gh"
export STUB_FIX="$FIX" STUB_LOG="$TMP/calls.log"
: > "$TMP/calls.log"
GHENV=(DREAMTEAM_GH="$TMP/gh" STUB_FIX="$FIX" STUB_LOG="$TMP/calls.log")

fixture() { cat > "$FIX/$1.json"; }
checks() { # checks <sha> <name@conclusion@status> …
  # '@' not ':' — a real check name contains a colon ("DeepSource: Analysis"),
  # and a fixture helper that splits on one silently mangles the very name the
  # ignore-list test depends on. (It did, on the first run.)
  local sha="$1"; shift
  { echo '{"check_runs":['
    local first=1 e n c s
    for e in "$@"; do
      IFS='@' read -r n c s <<< "$e"
      [ $first -eq 1 ] || echo ','
      first=0
      printf '{"name":"%s","conclusion":%s,"status":"%s"}' \
        "$n" "$([ -z "$c" ] && echo null || echo "\"$c\"")" "$s"
    done
    echo ']}'
  } > "$FIX/GET_repos_o_r_commits_${sha}_check-runs.json"
}
pull() { # pull <pr> <sha> <draft> <state> <merged> <branch> <base>
  fixture "GET_repos_o_r_pulls_$1" <<JSON
{"number":$1,"title":"a change","head":{"sha":"$2","ref":"$6"},"base":{"ref":"$7"},
 "draft":$3,"state":"$4","merged":$5,"changed_files":1}
JSON
  # pr-merge.sh's Sen-stamp gate (#457) reads the PR's file list by head sha: one ordinary file, no sensitive path, so
  # this suite keeps testing the CI gate and the merge path; the stamp gate has its own suite (test-pr-merge-stamp.sh)
  fixture "GET_repos_o_r_compare_$7...$2" <<< '{"files":[{"filename":"README.md"}]}'
  fixture "GET_repos_o_r_git_ref_heads_$(printf %s "$6" | tr / _)" <<< "{\"object\":{\"sha\":\"$2\"}}"
  # and Sen's stamp at that head: every merge through pr-merge.sh needs one (Flow 696adf23)
  fixture "GET_repos_o_r_issues_$1_comments" <<< "[{\"author_association\":\"OWNER\",\"body\":\"sen-stamp: $2\"}]"
}

RC=0; OUT=""
run() { RC=0; OUT=$(env "${GHENV[@]}" bash "$@" 2>"$TMP/err") || RC=$?; }

echo "── pr-gate.sh (is it ACTUALLY green?) ───────────────────────────"

if bash -n "$GATE" && bash -n "$MERGE" && bash -n "$CASCADE"; then
  pass "pr-gate.sh, pr-merge.sh, cascade.sh all pass bash -n"
else fail "a script has a syntax error"; fi

pull 1 aaaa111100000000000000000000000000000000 false open false feat/x main
checks aaaa111100000000000000000000000000000000 "test-linux@success@completed" "lint@success@completed" "test-macos@skipped@completed"
run "$GATE" o/r 1
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q 'GATE OK'; then
  pass "exit 0 + GATE OK when every check concluded success/skipped"
else fail "green PR did not pass the gate — exit $RC: $OUT"; fi

# ── #1: a blank conclusion is a RUNNING check, not a pass.
pull 2 bbbb222200000000000000000000000000000000 false open false feat/y main
checks bbbb222200000000000000000000000000000000 "test-linux@success@completed" "test-macos@@in_progress"
run "$GATE" o/r 2
if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q 'still RUNNING'; then
  pass "exit 1 on a blank conclusion — a RUNNING check is not a passing one"
else fail "gate passed a still-running check — exit $RC: $OUT"; fi

pull 3 cccc333300000000000000000000000000000000 false open false feat/z main
checks cccc333300000000000000000000000000000000 "test-linux@failure@completed" "lint@success@completed"
run "$GATE" o/r 3
if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q 'NOT GREEN: test-linux'; then
  pass "exit 1 and names the failing check"
else fail "failing check not caught — exit $RC: $OUT"; fi

# ── #2: the pipe trap. The exit code is lost, so the verdict must still be
#        VISIBLE. This asserts the stderr copy exists.
seen=$(env "${GHENV[@]}" bash "$GATE" o/r 3 2>&1 >/dev/null | grep -c 'GATE FAILED')
if [ "${seen:-0}" -ge 1 ]; then
  pass "the verdict is also on stderr, so \`| tail\` (which eats the exit code) still shows it"
else fail "piping the gate would hide the failure entirely"; fi

# ignored external apps are COUNTED OUT but NAMED — a silent ignore is how a
# required check hides behind a glob.
pull 4 dddd444400000000000000000000000000000000 false open false feat/w main
checks dddd444400000000000000000000000000000000 "test-linux@success@completed" "CodeRabbit@@queued" "DeepSource: Analysis@@queued"
run "$GATE" o/r 4
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q 'ignored 2 external'; then
  pass "ignores never-concluding external apps AND lists them"
else fail "external-app handling wrong — exit $RC: $OUT"; fi

# a required check must NOT be ignorable by accident: override the glob and the
# same run must now fail. (Proves the ignore list is load-bearing, not decorative.)
RC=0
OUT=$(env "${GHENV[@]}" DREAMTEAM_GATE_IGNORE='nothing-matches-this' bash "$GATE" o/r 4 2>"$TMP/err") || RC=$?
if [ "$RC" -eq 1 ]; then
  pass "with the ignore list overridden, the same queued externals correctly fail the gate"
else fail "ignore-list override had no effect — exit $RC"; fi

# …and the EMPTY string must mean "ignore nothing", which is the STRICTEST
# setting a user can ask for. `${VAR:-default}` substitutes on empty as well as
# unset, so it silently restores the full default list — turning the strictest
# request into the most permissive one. The sentinel test above passes either
# way, which is exactly why it did not catch this.
RC=0
OUT=$(env "${GHENV[@]}" DREAMTEAM_GATE_IGNORE='' bash "$GATE" o/r 4 2>"$TMP/err") || RC=$?
if [ "$RC" -eq 1 ]; then
  pass "an EMPTY ignore list means ignore nothing (not 'restore the defaults')"
else fail "empty ignore list silently reverted to the default — exit $RC"; fi

pull 5 eeee555500000000000000000000000000000000 true open false feat/draft main
checks eeee555500000000000000000000000000000000 "test-linux@success@completed"
run "$GATE" o/r 5
if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -qi 'DRAFT'; then
  pass "exit 1 on a draft PR even when its checks are green"
else fail "draft PR not caught — exit $RC: $OUT"; fi

pull 6 ffff666600000000000000000000000000000000 false open false feat/nociv main
checks ffff666600000000000000000000000000000000
run "$GATE" o/r 6
if [ "$RC" -eq 4 ]; then
  pass "exit 4 (distinct from 1) when the repo has no check runs at all — 'no CI' is not 'red'"
else fail "no-checks case should be exit 4 — got $RC: $OUT"; fi

run "$GATE" o/r 999
if [ "$RC" -eq 3 ]; then pass "exit 3 (distinct from 1) when the PR cannot be read — 'unreadable' is not 'red'"
else fail "unreadable PR should be exit 3 — got $RC"; fi

run "$GATE" o/r
if [ "$RC" -eq 2 ]; then pass "exit 2 on a usage error"
else fail "usage error should be exit 2 — got $RC"; fi

echo "── pr-merge.sh ──────────────────────────────────────────────────"

fixture GET_repos_o_r_commits_main <<< '{"sha":"9999abcd0000"}'
fixture PUT_repos_o_r_pulls_1_merge <<< '{"merged":true,"sha":"9999abcd0000"}'
fixture DELETE_repos_o_r_git_refs_heads_feat_x <<< '{}'

: > "$TMP/calls.log"
run "$MERGE" --dry-run o/r 1
if [ "$RC" -eq 0 ] && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "--dry-run gates but issues no PUT (nothing is merged)"
else fail "--dry-run merged something — exit $RC; calls: $(cat "$TMP/calls.log")"; fi

: > "$TMP/calls.log"
run "$MERGE" o/r 1
if [ "$RC" -eq 0 ] && grep -q 'PUT repos/o/r/pulls/1/merge' "$TMP/calls.log" \
   && printf '%s' "$OUT" | grep -q 'new main head: 9999abcd'; then
  pass "merges via REST PUT and prints the new base head sha (the cascade needs it)"
else fail "merge path wrong — exit $RC: $OUT"; fi

# the branch must SURVIVE by default: deleting it is what breaks a changelog
# entry that cites the pre-merge sha (measured, 2026-09-11).
if ! grep -q '^DELETE' "$TMP/calls.log" && printf '%s' "$OUT" | grep -q 'kept branch feat/x'; then
  pass "keeps the head branch by default and says so (deletion orphans a cited sha)"
else fail "default merge deleted the branch"; fi

: > "$TMP/calls.log"
run "$MERGE" --delete-branch o/r 1
if grep -q 'DELETE repos/o/r/git/refs/heads/feat/x' "$TMP/calls.log"; then
  pass "--delete-branch is honoured when explicitly asked for"
else fail "--delete-branch did not delete; calls: $(cat "$TMP/calls.log")"; fi

# --method (friction row 2026-12-15 21:56, Sen): squash stays the default; merge keeps a merge commit (teamclaude's
# upstream-sync history). The stub logs the merge_method field, so these assert what was SENT, not only what was printed.
: > "$TMP/calls.log"
run "$MERGE" o/r 1
if grep -q 'PUT repos/o/r/pulls/1/merge merge_method=squash$' "$TMP/calls.log" && printf '%s' "$OUT" | grep -q 'MERGED o/r#1 into main by squash'; then
  pass "--method: no flag sends merge_method=squash and says so"
else fail "--method default — calls: $(cat "$TMP/calls.log") out: $OUT"; fi
: > "$TMP/calls.log"
run "$MERGE" --method merge o/r 1
if [ "$RC" -eq 0 ] && grep -q 'PUT repos/o/r/pulls/1/merge merge_method=merge$' "$TMP/calls.log" \
   && printf '%s' "$OUT" | grep -q 'MERGED o/r#1 into main by merge commit' && printf '%s' "$OUT" | grep -q 'new main head: 9999abcd'; then
  pass "--method merge sends merge_method=merge and the MERGED line names it"
else fail "--method merge — exit $RC; calls: $(cat "$TMP/calls.log") out: $OUT"; fi
: > "$TMP/calls.log"
run "$MERGE" --dry-run --method merge o/r 1
if [ "$RC" -eq 0 ] && ! grep -q '^PUT' "$TMP/calls.log" && printf '%s' "$OUT" | grep -q 'DRY RUN: would merge (merge commit) o/r#1'; then
  pass "--dry-run --method merge names the method and merges nothing"
else fail "--dry-run --method merge — exit $RC; calls: $(cat "$TMP/calls.log") out: $OUT"; fi
for bad in rebase SQUASH ''; do
  : > "$TMP/calls.log"
  run "$MERGE" --method "$bad" o/r 1
  if [ "$RC" -eq 2 ] && [ ! -s "$TMP/calls.log" ]; then
    pass "--method '$bad' is a usage error before any API call"
  else fail "--method '$bad' — exit $RC; calls: $(cat "$TMP/calls.log")"; fi
done
# every invalid invocation: exit 2 and an EMPTY call log (no GET either). xreview #471 r1: `--gated-sha --dry-run` ate
# --dry-run as the sha (pre-existing), so a "dry run" merged for real; and the missing-value case must reach the handler.
usage_case() { # label, argv...
  local l=$1; shift; : > "$TMP/calls.log"; run "$MERGE" "$@"
  if [ "$RC" -eq 2 ] && [ ! -s "$TMP/calls.log" ]; then pass "usage error, no API call: $l"
  else fail "usage case '$l' — exit $RC; calls: $(cat "$TMP/calls.log")"; fi
}
usage_case "--method with no value at all"            --method
usage_case "--method followed by a flag"               --method --dry-run o/r 1
usage_case "--method after the operands"               o/r 1 --method
usage_case "--gated-sha followed by a flag (r1 case)"  --method merge --gated-sha --dry-run o/r 1
usage_case "--gated-sha with no value"                 --gated-sha
usage_case "--gated-sha empty"                         --gated-sha '' o/r 1
usage_case "an unknown option"                         --bogus o/r 1
long40=$(printf 'a%.0s' $(seq 40)); name101=$(printf 'n%.0s' $(seq 101)); hyph41="$(printf 'a-%.0s' $(seq 20))a"
for badrepo in / o/ /r o/r/x 'o r/x' or o/.. o/. ../r ./r o_/r o./r -o/r o-/r o--x/r "$long40/r" "o/$name101" "$hyph41/r"; do usage_case "repo operand '$badrepo' (r2)" "$badrepo" 1; done
usage_case "a PR number that is not a number"          o/r 1a
# negative control: valid edge names are NOT usage errors (they reach the API: a GET, no exit 2)
long39=$(printf 'a%.0s' $(seq 39)); name100=$(printf 'n%.0s' $(seq 100)); hyph39="$(printf 'a-%.0s' $(seq 19))a"
for goodrepo in a-b/r "$long39/r" "$hyph39/r" "o/$name100" jphein/r.name_x-1 A1-b2-C3/.github; do
  : > "$TMP/calls.log"; run "$MERGE" --dry-run "$goodrepo" 1
  if [ "$RC" -ne 2 ] && grep -q "^GET repos/$goodrepo/pulls/1" "$TMP/calls.log"; then pass "valid repo '${goodrepo:0:24}' reaches the API"
  else fail "valid repo '$goodrepo' refused — exit $RC; calls: $(cat "$TMP/calls.log")"; fi
done
for badpr in 0 000 01; do usage_case "PR number '$badpr' (r3)" o/r "$badpr"; done
: > "$TMP/calls.log"
run "$MERGE" --method merge --dry-run o/r 1
if [ "$RC" -eq 0 ] && ! grep -q '^PUT' "$TMP/calls.log" && printf '%s' "$OUT" | grep -q 'DRY RUN: would merge (merge commit) o/r#1'; then
  pass "--method merge before --dry-run: the other order works too, nothing merged"
else fail "--method merge --dry-run — exit $RC; calls: $(cat "$TMP/calls.log") out: $OUT"; fi

# ── friction row 2026-11-10 22:5x: a merge job passed a 7-char sha as the sha guard, GitHub refused (422), the job
#    printed the error and exited 0, and the PR sat unmerged. --gated-sha takes the full 40-hex sha only (exit 2 before
#    any API call), and a merge the API did not make exits 3 with GitHub's own words.
H1=aaaa111100000000000000000000000000000000
usage_case "--gated-sha of 7 chars (the friction row's case)"  --gated-sha aaaa111 o/r 1
usage_case "--gated-sha of 39 hex"                             --gated-sha "${H1:0:39}" o/r 1
usage_case "--gated-sha of 41 hex"                             --gated-sha "${H1}0" o/r 1
usage_case "--gated-sha of 40 chars, not hex"                  --gated-sha "${H1:0:39}g" o/r 1
run "$MERGE" --gated-sha aaaa111 o/r 1
if grep -q '40' "$TMP/err"; then pass "a short --gated-sha is told the full 40-hex sha is needed"
else fail "short --gated-sha message — exit $RC; err: $(cat "$TMP/err")"; fi
# negative control: the full sha, in either case, is the head and skips the duplicate gate
: > "$TMP/calls.log"
run "$MERGE" --gated-sha "${H1^^}" o/r 1
if [ "$RC" -eq 0 ] && ! grep -q 'check-runs' "$TMP/calls.log" && grep -q 'PUT repos/o/r/pulls/1/merge' "$TMP/calls.log"; then
  pass "--gated-sha with the full head sha in upper case is the head: gate skipped, merged"
else fail "upper-case full --gated-sha — exit $RC; calls: $(cat "$TMP/calls.log")"; fi

mv "$FIX/PUT_repos_o_r_pulls_1_merge.json" "$FIX/PUT_repos_o_r_pulls_1_merge.json.ok"
printf '409\n{"message":"Head branch was modified. Review and try the merge again.","status":"409"}\n' > "$FIX/PUT_repos_o_r_pulls_1_merge.http"
: > "$TMP/calls.log"
run "$MERGE" o/r 1
if [ "$RC" -eq 3 ] && grep -q 'PUT repos/o/r/pulls/1/merge' "$TMP/calls.log" && ! printf '%s' "$OUT" | grep -q '^MERGED' \
   && grep -q 'Head branch was modified' "$TMP/err" && grep -q 'HTTP 409' "$TMP/err"; then
  pass "a merge call the API refuses (HTTP 409) exits 3 and prints GitHub's message"
else fail "refused merge — exit $RC; out: $OUT; err: $(cat "$TMP/err")"; fi
rm -f "$FIX/PUT_repos_o_r_pulls_1_merge.http"
# a wrapper that swallows the status: exit 0 with a body that says it did not merge
printf '{"merged":false,"message":"Pull Request is not mergeable"}\n' > "$FIX/PUT_repos_o_r_pulls_1_merge.json"
: > "$TMP/calls.log"
run "$MERGE" o/r 1
if [ "$RC" -eq 3 ] && ! printf '%s' "$OUT" | grep -q '^MERGED' && grep -q 'not mergeable' "$TMP/err"; then
  pass "an exit-0 answer without merged:true is not a merge: exit 3 with the message"
else fail "merged:false with exit 0 — exit $RC; out: $OUT; err: $(cat "$TMP/err")"; fi
printf '\n' > "$FIX/PUT_repos_o_r_pulls_1_merge.json"
run "$MERGE" o/r 1
if [ "$RC" -eq 3 ] && ! printf '%s' "$OUT" | grep -q '^MERGED'; then pass "an empty answer from the merge call is not a merge (exit 3)"
else fail "empty merge answer — exit $RC; out: $OUT"; fi
printf '{"merged":true,"sha":"9999abcd0000"}\n' > "$FIX/PUT_repos_o_r_pulls_1_merge.json"; echo 22 > "$FIX/PUT_repos_o_r_pulls_1_merge.exit"
run "$MERGE" o/r 1
if [ "$RC" -eq 3 ] && ! printf '%s' "$OUT" | grep -q '^MERGED' && grep -q 'exit 22' "$TMP/err"; then
  pass "a non-zero exit from the merge call is not a merge, whatever the body says (exit 3, the code named)"
else fail "merge call exit 22 — exit $RC; out: $OUT; err: $(cat "$TMP/err")"; fi
rm -f "$FIX/PUT_repos_o_r_pulls_1_merge.exit"
mv "$FIX/PUT_repos_o_r_pulls_1_merge.json.ok" "$FIX/PUT_repos_o_r_pulls_1_merge.json"
# the head read from the API is the merge's sha guard: anything but 40 hex refuses before the PUT
pull 11 abc1234 false open false feat/shorthead main
checks abc1234 "test-linux@success@completed"
: > "$TMP/calls.log"
run "$MERGE" o/r 11
if [ "$RC" -eq 3 ] && ! grep -q '^PUT' "$TMP/calls.log"; then pass "a PR head that is not a 40-hex sha is refused before the merge call (exit 3)"
else fail "short API head — exit $RC; calls: $(cat "$TMP/calls.log")"; fi

: > "$TMP/calls.log"
run "$MERGE" o/r 3       # the red PR
if [ "$RC" -eq 1 ] && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "refuses to merge a red PR and never reaches the merge API"
else fail "merged a red PR — exit $RC; calls: $(cat "$TMP/calls.log")"; fi

: > "$TMP/calls.log"
run "$MERGE" o/r 2       # the still-running PR
if [ "$RC" -eq 1 ] && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "refuses to merge mid-run (the blank-conclusion case, end to end)"
else fail "merged a PR whose CI was still running — exit $RC"; fi

echo "── cascade.sh (just-in-time rebase order) ───────────────────────"

fixture GET_repos_o_r_compare_main...feat_x <<< '{"behind_by":0}'
fixture GET_repos_o_r_commits_HEAD <<< '{"sha":"9999abcd0000"}'

# ── GitHub still computing mergeability (dt#693, 12-25 20:27: main had just moved, the merge call was refused) ──
pull 21 "$H1" false open false feat/compute main
checks "$H1" "test-linux@success@completed"
printf '{"merged":true,"sha":"9999abcd0000"}\n' > "$FIX/PUT_repos_o_r_pulls_21_merge.json"
mstate() { # mstate <file> <mergeable> <mergeable_state>
  jq --argjson m "$2" --arg s "$3" '. + {mergeable:$m, mergeable_state:$s}' "$FIX/GET_repos_o_r_pulls_21.json" > "$1.tmp" && mv "$1.tmp" "$1"
}
waitrun() { RC=0; OUT=$(env "${GHENV[@]}" PR_MERGE_POLLS=3 PR_MERGE_POLL_S=0 bash "$@" 2>"$TMP/err") || RC=$?; }
F21="$FIX/GET_repos_o_r_pulls_21.json"
mstate "$F21.next" true clean; mstate "$F21" null unknown
: > "$TMP/calls.log"
waitrun "$MERGE" o/r 21
if [ "$RC" -eq 0 ] && grep -q 'PUT repos/o/r/pulls/21/merge' "$TMP/calls.log" && grep -q 'still computing' "$TMP/err"; then
  pass "mergeable null/unknown is waited out, then merged"
else fail "null then clean — exit $RC; err: $(cat "$TMP/err")"; fi
# each half of "still computing" on its own
for half in "null clean" "true unknown"; do
  read -r hm hs <<< "$half"
  rm -f "$FIX/merged_repos_o_r_pulls_21"; mstate "$F21" "$hm" "$hs"; cp "$F21" "$F21.next"; mstate "$F21.next" true clean
  : > "$TMP/calls.log"
  waitrun "$MERGE" o/r 21
  if [ "$RC" -eq 0 ] && grep -q 'still computing' "$TMP/err"; then pass "mergeable=$hm mergeable_state=$hs alone is waited out"
  else fail "half state $half — exit $RC; err: $(cat "$TMP/err")"; fi
done
rm -f "$FIX/merged_repos_o_r_pulls_21"
rm -f "$F21.next"; mstate "$F21" null unknown
: > "$TMP/calls.log"
waitrun "$MERGE" --delete-branch o/r 21
if [ "$RC" -eq 3 ] && ! grep -qE '^(PUT|DELETE) ' "$TMP/calls.log" && grep -q 'mergeable_state=unknown' "$TMP/err"; then
  pass "a state still unknown after the bounded wait refuses, names it, merges and deletes nothing"
else fail "stays unknown — exit $RC; calls: $(cat "$TMP/calls.log"); err: $(cat "$TMP/err")"; fi
mstate "$F21" false dirty
: > "$TMP/calls.log"
waitrun "$MERGE" o/r 21
if [ "$RC" -eq 3 ] && ! grep -q '^PUT ' "$TMP/calls.log" && grep -q 'mergeable_state=dirty' "$TMP/err"; then
  pass "mergeable:false refuses before the merge call and names the state"
else fail "dirty — exit $RC; calls: $(cat "$TMP/calls.log"); err: $(cat "$TMP/err")"; fi
# a refusal with nothing on either stream still says what is known: no body, no HTTP status, the PR's state now
mstate "$F21" true blocked
: > "$FIX/PUT_repos_o_r_pulls_21_merge.json"; echo 1 > "$FIX/PUT_repos_o_r_pulls_21_merge.exit"
: > "$TMP/calls.log"
waitrun "$MERGE" --delete-branch o/r 21
if [ "$RC" -eq 3 ] && grep -q 'HTTP status: none reported' "$TMP/err" && grep -q 'response body: (empty)' "$TMP/err" \
   && grep -q 'mergeable_state=blocked' "$TMP/err" && ! grep -q '^DELETE ' "$TMP/calls.log"; then
  pass "an empty refusal reports status, body and the PR's state, and touches no branch"
else fail "empty refusal — exit $RC; calls: $(cat "$TMP/calls.log"); err: $(cat "$TMP/err")"; fi
rm -f "$FIX/PUT_repos_o_r_pulls_21_merge.exit"
printf '405\n{"message":"Base branch was modified. Review and try the merge again.","status":"405"}\n' > "$FIX/PUT_repos_o_r_pulls_21_merge.http"
waitrun "$MERGE" o/r 21
if [ "$RC" -eq 3 ] && grep -q 'HTTP status: 405' "$TMP/err" && grep -q 'response body: .*Base branch was modified' "$TMP/err"; then
  pass "a refused merge prints the HTTP status and the response body"
else fail "405 — exit $RC; err: $(cat "$TMP/err")"; fi
rm -f "$FIX/PUT_repos_o_r_pulls_21_merge.http"

# ── --merged-by and the guarded --delete-branch (lead 12-25 20:29): the lead's own post-merge steps, in code ──
MB="$TMP/merged-by.txt"; echo "merged by the lead: gate and review green" > "$MB"
SHA40=$(printf 'b%.0s' $(seq 40))
# an OPEN, unmerged PR that GitHub refuses: it carries a merge_commit_sha all the same
pull 22 "$SHA40" false open false feat/refused main
jq '. + {merge_commit_sha:"cccc"}' "$FIX/GET_repos_o_r_pulls_22.json" > "$TMP/j" && mv "$TMP/j" "$FIX/GET_repos_o_r_pulls_22.json"
printf '405\n{"message":"Pull Request is not mergeable","status":"405"}\n' > "$FIX/PUT_repos_o_r_pulls_22_merge.http"
: > "$TMP/calls.log"
run "$MERGE" --gated-sha "$SHA40" --merged-by "$MB" --delete-branch o/r 22
if [ "$RC" -eq 3 ] && ! grep -qE '^(POST|DELETE) ' "$TMP/calls.log" && grep -q 'not mergeable' "$TMP/err"; then
  pass "control: a refused merge (merge_commit_sha present) posts no comment, deletes nothing, prints the reason"
else fail "refused with --merged-by — exit $RC; calls: $(cat "$TMP/calls.log"); err: $(cat "$TMP/err")"; fi
pull 23 "$SHA40" false open false feat/happy main
printf '{"merged":true,"sha":"9999abcd0000"}\n' > "$FIX/PUT_repos_o_r_pulls_23_merge.json"
: > "$TMP/calls.log"
run "$MERGE" --gated-sha "$SHA40" --merged-by "$MB" --delete-branch o/r 23
if [ "$RC" -eq 0 ] && [ "$(grep -c "^POST repos/o/r/issues/23/comments body=@$MB\$" "$TMP/calls.log")" = 1 ] \
   && grep -q '^DELETE repos/o/r/git/refs/heads/feat/happy' "$TMP/calls.log"; then
  pass "a confirmed merge posts the --merged-by file once and deletes the branch at the gated sha"
else fail "happy --merged-by — exit $RC; calls: $(cat "$TMP/calls.log"); err: $(cat "$TMP/err")"; fi
# the merge call says merged, the PR does not: nothing is claimed and nothing is deleted
echo false > "$FIX/merged_repos_o_r_pulls_23"
: > "$TMP/calls.log"
run "$MERGE" --gated-sha "$SHA40" --merged-by "$MB" --delete-branch o/r 23
if ! grep -qE '^(POST|DELETE) ' "$TMP/calls.log" && grep -q 'MERGED-BY NOT POSTED' "$TMP/err"; then
  pass ".merged not true: no comment, no delete"
else fail ".merged false — exit $RC; calls: $(cat "$TMP/calls.log"); err: $(cat "$TMP/err")"; fi
rm -f "$FIX/merged_repos_o_r_pulls_23"
fixture GET_repos_o_r_git_ref_heads_feat_happy <<< '{"object":{"sha":"dddd"}}'
: > "$TMP/calls.log"
run "$MERGE" --gated-sha "$SHA40" --delete-branch o/r 23
if [ "$RC" -eq 0 ] && ! grep -q '^DELETE ' "$TMP/calls.log" && printf '%s' "$OUT" | grep -q 'kept branch feat/happy'; then
  pass "a branch that moved past the merged head is kept"
else fail "moved branch — exit $RC; calls: $(cat "$TMP/calls.log"); out: $OUT"; fi
: > "$TMP/calls.log"
run "$MERGE" --merged-by "$TMP/nope" o/r 23
if [ "$RC" -eq 2 ] && [ ! -s "$TMP/calls.log" ]; then pass "a missing --merged-by file refuses before any API call"
else fail "missing --merged-by file — exit $RC; calls: $(cat "$TMP/calls.log")"; fi

: > "$TMP/calls.log"
run "$CASCADE" --dry-run o/r 1
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q 'CASCADE COMPLETE: 1/1'; then
  pass "walks an up-to-date green queue to completion"
else fail "cascade did not complete — exit $RC: $OUT"; fi

# BEHIND base → stop and name the lane, WITHOUT merging. This is the whole
# just-in-time protocol: its CI ran against the old base, so it is not trustworthy.
pull 7 7777aaaa00000000000000000000000000000000 false open false feat/behind main
checks 7777aaaa00000000000000000000000000000000 "test-linux@success@completed"
fixture GET_repos_o_r_compare_main...feat_behind <<< '{"behind_by":3}'
: > "$TMP/calls.log"
run "$CASCADE" o/r 7:morpheus-lane
if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q 'go #7 9999abcd' \
   && printf '%s' "$OUT" | grep -q 'morpheus-lane' && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "STOPS on a behind-base PR, prints the exact 'go #N <sha>' ping for the named lane, merges nothing"
else fail "behind-base handling wrong — exit $RC: $OUT"; fi

run "$CASCADE" o/r 7
if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -q 'feat/behind'; then
  pass "without a lane name, names the head branch so the lead can pick the owner"
else fail "unnamed-lane path wrong — exit $RC: $OUT"; fi

# idempotence: an already-merged PR is skipped, so a stopped cascade can simply
# be re-run rather than hand-edited.
pull 8 8888aaaa00000000000000000000000000000000 false closed true feat/done main
: > "$TMP/calls.log"
run "$CASCADE" --dry-run o/r 8 1
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q 'SKIP o/r#8 — already merged'; then
  pass "skips already-merged PRs, so a stopped cascade is safe to re-run verbatim"
else fail "not idempotent — exit $RC: $OUT"; fi

# ordering: a stop must not silently process later PRs.
: > "$TMP/calls.log"
run "$CASCADE" o/r 7:lane 1
if [ "$RC" -eq 1 ] && ! grep -q 'pulls/1/merge' "$TMP/calls.log"; then
  pass "a stop halts the queue — later PRs are not merged out of order"
else fail "cascade continued past a stop; calls: $(cat "$TMP/calls.log")"; fi

# ── F2: a repo with NO CI (palace-daemon has no .github/) gates as 4, not 1.
#        Treating that as "not green — re-run later" is advice that can never
#        come true: there is nothing to wait for.
pull 9 9999cccc00000000000000000000000000000000 false open false feat/nocichk main
checks 9999cccc00000000000000000000000000000000
fixture GET_repos_o_r_compare_main...feat_nocichk <<< '{"behind_by":0}'
fixture PUT_repos_o_r_pulls_9_merge <<< '{"merged":true,"sha":"9999abcd0000"}'
: > "$TMP/calls.log"
run "$CASCADE" o/r 9
if [ "$RC" -eq 3 ] && printf '%s' "$OUT" | grep -q 'no check runs' \
   && printf '%s' "$OUT" | grep -q -- '--allow-no-ci' && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "STOPS on a no-CI repo with an accurate message + the opt-in, instead of 'still running, re-run later'"
else fail "no-CI handling wrong — exit $RC: $OUT"; fi

: > "$TMP/calls.log"
run "$CASCADE" --allow-no-ci "reviewed by oracle-x: local suite green" o/r 9
if [ "$RC" -eq 0 ] && grep -q 'PUT repos/o/r/pulls/9/merge' "$TMP/calls.log" \
   && printf '%s' "$OUT" | grep -q 'reviewed by oracle-x'; then
  pass "--allow-no-ci merges a no-CI PR and records the reviewer note in the output"
else fail "--allow-no-ci did not merge / did not record the note — exit $RC: $OUT"; fi

run "$CASCADE" --allow-no-ci o/r 9
if [ "$RC" -eq 2 ]; then pass "--allow-no-ci REQUIRES a note (it cannot be waved through by habit)"
else fail "--allow-no-ci accepted an empty note — exit $RC"; fi

# --allow-no-ci must not launder a RED repo: it only excuses "no checks at all".
: > "$TMP/calls.log"
run "$CASCADE" --allow-no-ci "note" o/r 3
if [ "$RC" -eq 3 ] && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "--allow-no-ci does NOT excuse a failing check — only the absence of checks"
else fail "--allow-no-ci laundered a red PR — exit $RC"; fi

# ── F4: a literal `null` behind_by (absent field) must STOP, not fall through.
#        `[ null -gt 0 ]` errors to exit 2, the `if` reads false, and the branch
#        that means "unknown" silently becomes "up to date" — then it merges an
#        unrebased PR. This is the fail-open direction, on the one question the
#        cascade exists to answer.
pull 10 aaaa000100000000000000000000000000000000 false open false feat/nullcmp main
checks aaaa000100000000000000000000000000000000 "test-linux@success@completed"
fixture GET_repos_o_r_compare_main...feat_nullcmp <<< '{"no_behind_field":true}'
: > "$TMP/calls.log"
run "$CASCADE" o/r 10
if [ "$RC" -eq 3 ] && printf '%s' "$OUT" | grep -qi 'cannot determine' && ! grep -q '^PUT' "$TMP/calls.log"; then
  pass "STOPS when behind_by is null/unparseable — 'unknown' must never read as 'up to date'"
else fail "null behind_by fell through — exit $RC: $OUT"; fi

# ── the redundant second gate: cascade already gated this exact sha, so
#        pr-merge is told which sha was cleared and re-gates only if it moved.
: > "$TMP/calls.log"
run "$CASCADE" --dry-run o/r 1
gates=$(grep -c 'check-runs' "$TMP/calls.log")
if [ "$gates" -le 1 ]; then
  pass "cascade gates each PR ONCE (check-runs read $gates time(s), not twice)"
else fail "cascade double-gated: $gates check-runs reads for one PR"; fi

: > "$TMP/calls.log"
run "$MERGE" --gated-sha aaaa111100000000000000000000000000000000 o/r 1
if [ "$RC" -eq 0 ] && ! grep -q 'check-runs' "$TMP/calls.log"; then
  pass "--gated-sha skips the duplicate gate when the head is unchanged"
else fail "--gated-sha still re-gated — exit $RC; calls: $(cat "$TMP/calls.log")"; fi

# …but a head that MOVED since the gate must be re-gated, not trusted. This is
# the force-push race the plain --skip-gate design would have merged straight
# through.
: > "$TMP/calls.log"
run "$MERGE" --gated-sha 0123456789abcdef0123456789abcdef01234567 o/r 1
if grep -q 'check-runs' "$TMP/calls.log"; then
  pass "--gated-sha RE-GATES when the head moved since it was cleared (force-push race)"
else fail "--gated-sha trusted a stale sha — calls: $(cat "$TMP/calls.log")"; fi

run "$CASCADE" o/r
if [ "$RC" -eq 2 ]; then pass "exit 2 on a usage error"
else fail "usage error should be exit 2 — got $RC"; fi

echo "── --json: one JSON object per run (issue 199, Flow 2194b16b) ──────────"
# Every interface verb takes --json as its FIRST argument and prints one object on stdout: the schema, the verb, its
# arguments, its exit code and that code as a word, whether it was a dry run, and its stdout and stderr lines. The exit
# status stays the verb's own.
jsonok() { # jsonok <desc> <expected rc> <jq -e filter>: stdout is exactly one JSON object that passes the filter, rc matches
  local n; n=$(printf '%s' "$OUT" | jq -s 'length' 2>/dev/null)
  if [ "$RC" -eq "$2" ] && [ "$n" = 1 ] && printf '%s' "$OUT" | jq -e --argjson rc "$RC" \
       '.schema == "dreamteam.verb/v1" and .exit == $rc and (.ok == ($rc == 0)) and (.stdout|type) == "array" and (.stderr|type) == "array"' >/dev/null \
     && printf '%s' "$OUT" | jq -e "$3" >/dev/null; then pass "$1"
  else fail "$1 — exit $RC, objects ${n:-0}: $(printf '%s' "$OUT" | head -c 400) err=[$(head -c 200 "$TMP/err")]"; fi
}
pull 91 9191919100000000000000000000000000000000 false open false feat/j1 main
checks 9191919100000000000000000000000000000000 "test-linux@success@completed"
pull 92 9292929200000000000000000000000000000000 false open false feat/j2 main
checks 9292929200000000000000000000000000000000 "test-linux@@in_progress"
run "$GATE" --json o/r 91
jsonok "pr-gate --json, green: exit 0, result green, the GATE OK line in .stdout, args without --json" 0 \
  '.verb == "pr-gate" and .result == "green" and .args == ["o/r","91"] and .dry_run == false and any(.stdout[]; test("GATE OK"))'
run "$GATE" --json o/r 92
jsonok "pr-gate --json, a running check: exit 1, result not_green" 1 '.verb == "pr-gate" and .result == "not_green"'
run "$GATE" --json o/r
jsonok "pr-gate --json, a usage error: exit 2, result usage, still one object" 2 '.result == "usage" and (.stderr|length) > 0'
: > "$TMP/calls.log"; run "$MERGE" --json --dry-run o/r 91
jsonok "pr-merge --json --dry-run: exit 0, result would_merge, dry_run true" 0 '.verb == "pr-merge" and .result == "would_merge" and .dry_run == true'
if grep -qE '^(PUT|POST|DELETE) ' "$TMP/calls.log"; then fail "pr-merge --json --dry-run wrote: $(cat "$TMP/calls.log")"
else pass "pr-merge --json --dry-run sends no write"; fi
run "$MERGE" --json --dry-run o/r 92
jsonok "pr-merge --json, the gate says no: exit 1, result gate_refused" 1 '.result == "gate_refused"'
run "$CASCADE" --json --dry-run o/r 91
jsonok "cascade --json --dry-run: one object, verb cascade, dry_run true, exit and result agree" "$RC" \
  '.verb == "cascade" and .dry_run == true and ((.exit == 0 and .result == "merged_all") or (.exit != 0 and .result != "merged_all"))'
run "$CASCADE" --json o/r
jsonok "cascade --json, a usage error: exit 2, result usage" 2 '.verb == "cascade" and .result == "usage"'
run "$GATE" --json --json o/r 91
jsonok "--json twice: the second reaches the verb as an argument (usage), never a second wrapper" 2 '.result == "usage" and .args == ["--json","o/r","91"]'
run "$GATE" o/r 91
if [ "$RC" -eq 0 ] && ! printf '%s' "$OUT" | jq -e . >/dev/null 2>&1; then pass "without --json the verb prints its text as before"
else fail "plain pr-gate changed — exit $RC: $OUT"; fi

echo "─────────────────────────────────────────────────────────────────"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
