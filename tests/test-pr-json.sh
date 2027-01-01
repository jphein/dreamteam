#!/usr/bin/env bash
# dreamteam — --json on pr-gate.sh, pr-merge.sh and cascade.sh (dreamteam#199), and the proof that WITHOUT --json
# nothing changes: every lane's merge runs through these scripts.
#
#   1. --json: one object on stdout at exit, the human lines on stderr, the exit code unchanged, exit 6 (and no API
#      call) when jq does not work.
#   2. Without --json: main's copy of the three scripts (git show $PR_JSON_BASE, default 1e95d83b, the main this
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
FIX="${STUB_FIX:?}"; LOG="${STUB_LOG:?}"; ARGV=("$@")
method="GET"; path=""; jqf="."; seen_api=0; extra=""; inc=0
while [ $# -gt 0 ]; do
  case "$1" in
    api)        seen_api=1; shift ;;
    -X)         method="$2"; shift 2 ;;
    --jq)       jqf="$2"; shift 2 ;;
    -f|-F)      case "${2:-}" in merge_method=*|sha=*) extra="$extra $2" ;; esac; shift 2 ;;
    --paginate|--silent) shift ;;
    -i|--include) inc=1; shift ;;
    -*)         shift ;;
    *)          [ -z "$path" ] && path="$1"; shift ;;
  esac
done
[ "$seen_api" = "1" ] || { echo "stub: only 'gh api' is supported (got: $path)" >&2; exit 1; }
# the summary first (method, path, merge_method, sha: what the greps below read), then EVERY argument, %q-quoted, so a
# change to any argument of any call (a --jq filter, --paginate, commit_title) shows in the comparison with main
{ printf '%s %s%s |' "$method" "$path" "$extra"; printf ' %q' "${ARGV[@]}"; echo; } >> "$LOG"
key=$(printf '%s' "${path%%\?*}" | tr '/' '_')
f="$FIX/${method}_${key}.json"
[ -f "$f" ] || f="$FIX/GET_${key}.json"
cnt="$FIX/.n_${method}_${key}"; n=$(( $(cat "$cnt" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$cnt"
if [ -f "$f.after" ] && [ "$n" -gt "$(cat "$f.after_n")" ]; then f="$f.after"; fi
[ -f "$f" ] || { echo "stub: no fixture for $method $path" >&2; exit 1; }
# the server's merge state (main's test-pr-tools.sh stub): a PUT answering the boolean merged:true below HTTP 400 marks
# the PR merged; a later .merged read (pr-merge's check before --merged-by and --delete-branch) answers it
if [ "$jqf" = .merged ] && [ -f "$FIX/merged_$key" ]; then cat "$FIX/merged_$key"; exit 0; fi
if [ "$method" = PUT ] && [ ! -f "$f.http" ] && [ "$(cat "$f.status" 2>/dev/null || echo 200)" -lt 400 ] && jq -e '.merged == true' < "$f" >/dev/null 2>&1; then
  k=${key%_merge}; [ -f "$FIX/merged_$k" ] || echo true > "$FIX/merged_$k"; fi
# the signal tests: the call named by STUB_BLOCK says it was reached, then waits on a fifo until the test releases it
if [ -n "${STUB_BLOCK:-}" ] && [ "$STUB_BLOCK" = "${method}_${key}" ]; then echo $$ > "$STUB_FIFO.reached"; read -r _ < "$STUB_FIFO"; fi
if [ "$method" = PUT ] && [ -n "${STUB_PUT_DIE:-}" ]; then : > "$FIX/server_merged"; kill -KILL $$; fi
if [ "$inc" = 1 ]; then
  code=200; [ -f "$f.status" ] && code=$(cat "$f.status"); [ -f "$f.http" ] && code=$(cat "$f.http")
  printf 'HTTP/2.0 %s Status\r\nContent-Type: application/json\r\n\r\n' "$code"; cat "$f"
  if [ "$code" -ge 400 ]; then echo "gh: $(jq -r .message < "$f") (HTTP $code)" >&2; exit 1; fi
  exit 0
fi
if [ -f "$f.http" ]; then cat "$f"; echo "gh: $(jq -r .message < "$f") (HTTP $(cat "$f.http"))" >&2; exit 1; fi
jq -r "$jqf" < "$f"
GHEOF
chmod +x "$TMP/gh"
LOG="$TMP/calls.log"; : > "$LOG"
. "$ROOT/tests/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir: a merge counts only a signed stamp
sen_stamp_key "$TMP/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
# pr-merge.sh's merge ledger (main's 706e36bb) goes to this test's temp dir, never a real ~/Projects tree; both copies see
# the same root, so its line compares like every other
export DREAMTEAM_LEDGER_ROOT="$TMP/ledger" DREAMTEAM_LEDGER_HOST=testhost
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
{"number":$1,"title":"change $1","head":{"sha":"$2","ref":"$6"},"base":{"ref":"$7","repo":{"default_branch":"main"}},
 "draft":$3,"state":"$4","merged":$5,"changed_files":1}
JSON
  printf '{"files":[{"filename":"%s"}]}\n' "${8:-README.md}" > "$FIX/GET_repos_o_r_compare_$7...$2.json"
}

# the fixtures every section shares
pull 1 aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 false open false feat/x main
fixture GET_repos_o_r_git_ref_heads_feat_x <<< '{"object":{"sha":"aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111"}}'   # --delete-branch: the branch is the gated head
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
# every merge needs a stamp at the head (pr-merge.sh): an OWNER comment whose whole text is the signed stamp
stamp() { jq -cn --arg b "$(sen_stamp o/r "$1" "$2")" '[{author_association: "OWNER", body: $b}]' > "$FIX/GET_repos_o_r_issues_$1_comments.json"; }
pull 8 cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888 false open false feat/rej main
fixture PUT_repos_o_r_pulls_8_merge <<< '{"message":"Pull Request is not mergeable"}'; echo 405 > "$FIX/PUT_repos_o_r_pulls_8_merge.json.http"
checks cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888 "test-linux@success@completed"
pull 10 dddd1010dddd1010dddd1010dddd1010dddd1010 false closed true feat/old main
pull 11 eeee1111eeee1111eeee1111eeee1111eeee1111 false open false feat/behind main
stamp 1 aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111; stamp 2 bbbb2222bbbb2222bbbb2222bbbb2222bbbb2222; stamp 6 ffff6666ffff6666ffff6666ffff6666ffff6666; stamp 8 cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888; stamp 11 eeee1111eeee1111eeee1111eeee1111eeee1111
fixture GET_repos_o_r_commits_main <<< '{"sha":"9999abcd0000"}'
fixture GET_repos_o_r_commits_HEAD <<< '{"sha":"9999abcd0000"}'
fixture PUT_repos_o_r_pulls_1_merge <<< '{"merged":true,"sha":"9999abcd0000"}'
fixture PUT_repos_o_r_pulls_6_merge <<< '{"merged":true,"sha":"9999abcd0000"}'
fixture DELETE_repos_o_r_git_refs_heads_feat_x <<< '{}'
fixture GET_repos_o_r_pulls <<< '[]'   # the open PRs stacked on a branch --delete-branch removes: none
fixture GET_repos_o_r_compare_main...feat_x <<< '{"behind_by":0}'
fixture GET_repos_o_r_compare_main...feat_y <<< '{"behind_by":0}'
fixture GET_repos_o_r_compare_main...feat_nociv <<< '{"behind_by":0}'
fixture GET_repos_o_r_compare_main...feat_behind <<< '{"behind_by":2}'
# round 1 (xreview r1): hostile check names, titles and lanes; reads that change between the first and the second look
S20=2020202020202020202020202020202020202020; S21=2121212121212121212121212121212121212121; S22=2222222222222222222222222222222222222222
S23=2323232323232323232323232323232323232323; S24=2424242424242424242424242424242424242424; S25=2525252525252525252525252525252525252525
S26=2626262626262626262626262626262626262626
pull 20 $S20 false open false feat/ign main
checks $S20 "--help@@queued" "--version@@queued" "-n@@queued" "test-linux@success@completed"
pull 21 $S21 false open false feat/esc main
cat > "$FIX/GET_repos_o_r_commits_${S21}_check-runs.json" <<'JSON'
{"check_runs":[{"name":"multi\nline","conclusion":"failure","status":"completed"},{"name":"tab\there","conclusion":"failure","status":"completed"},{"name":"back\\slash","conclusion":"failure","status":"completed"},{"name":"ok","conclusion":"success","status":"completed"}]}
JSON
pull 22 $S22 false open false feat/bs main
fixture GET_repos_o_r_pulls_22 <<JSON
{"number":22,"title":"fix C:\\\\path and a\\ttab","head":{"sha":"$S22","ref":"feat/bs"},"base":{"ref":"main","repo":{"default_branch":"main"}},
 "draft":false,"state":"open","merged":false,"changed_files":1}
JSON
checks $S22 "test-linux@success@completed"; stamp 22 $S22
fixture GET_repos_o_r_compare_main...feat_bs <<< '{"behind_by":0}'
pull 23 $S23 false open false feat/gone main; checks $S23 "test-linux@success@completed"; stamp 23 $S23
echo '[]' > "$FIX/GET_repos_o_r_issues_23_comments.json.after"; echo 1 > "$FIX/GET_repos_o_r_issues_23_comments.json.after_n"
pull 24 $S24 false open false feat/nocm main; checks $S24 "test-linux@success@completed"        # no comments fixture: unreadable
pull 25 $S25 false open false feat/nofl main; checks $S25 "test-linux@success@completed"; stamp 25 $S25
rm -f "$FIX/GET_repos_o_r_compare_main...$S25.json"                                               # no file list: unreadable
pull 26 $S26 false open false feat/move main; checks $S26 "test-linux@success@completed"; stamp 26 $S26
sed "s/$S26/2727272727272727272727272727272727272727/" "$FIX/GET_repos_o_r_pulls_26.json" > "$FIX/GET_repos_o_r_pulls_26.json.after"
echo 2 > "$FIX/GET_repos_o_r_pulls_26.json.after_n"                                               # the third read: moved
S27=2727272727272727272727272727272727272727; S28=2828282828282828282828282828282828282828
pull 27 $S27 false open false feat/dd main; checks $S27 "--@@queued" "test-linux@success@completed"
pull 28 $S28 false open false feat/utf main
S29=2929292929292929292929292929292929292929
pull 29 $S29 false open false feat/m0 main; checks $S29 "test-linux@success@completed"; stamp 29 $S29
fixture PUT_repos_o_r_pulls_29_merge <<< '{"merged":false,"message":"Head branch was modified"}'
# round 4: the PUT's answer classified by its HTTP status and its typed body (xreview r4)
for n in 30 31 32 33 34 35; do
  sn=$(printf '%040d' "$n"); pull "$n" "$sn" false open false "feat/a$n" main; checks "$sn" "test-linux@success@completed"; stamp "$n" "$sn"
done
fixture PUT_repos_o_r_pulls_30_merge <<< '{"merged":"true","message":"Pull Request successfully merged","sha":"3030303030303030303030303030303030303030"}'
fixture PUT_repos_o_r_pulls_31_merge <<< '{"merged":true,"message":"Accepted","sha":"3131313131313131313131313131313131313131"}'; echo 202 > "$FIX/PUT_repos_o_r_pulls_31_merge.json.status"
fixture PUT_repos_o_r_pulls_32_merge <<< '{"message":"backend error (HTTP 405)"}'; echo 500 > "$FIX/PUT_repos_o_r_pulls_32_merge.json.http"
fixture PUT_repos_o_r_pulls_33_merge <<< '{"merged":"false","message":"not merged"}'
fixture PUT_repos_o_r_pulls_34_merge <<< '{"message":"Head branch was modified. Review and try the merge again."}'; echo 409 > "$FIX/PUT_repos_o_r_pulls_34_merge.json.http"
fixture PUT_repos_o_r_pulls_35_merge <<< '{"message":"Validation Failed"}'; echo 422 > "$FIX/PUT_repos_o_r_pulls_35_merge.json.http"
printf '{"check_runs":[{"name":"bad\xffname","conclusion":"failure","status":"completed"}]}\n' > "$FIX/GET_repos_o_r_commits_${S28}_check-runs.json"
mkdir -p "$TMP/badjq"; REALJQ=$(command -v jq)
cat > "$TMP/badjq/jq" <<EOF
#!/usr/bin/env bash
# a jq that works, except for the JSON object a script builds at exit (its filter names the tool)
case "\$*" in *'tool: "'*) exit 1 ;; esac
exec "$REALJQ" "\$@"
EOF
chmod +x "$TMP/badjq/jq"
mkdir -p "$TMP/badrowjq"
cat > "$TMP/badrowjq/jq" <<EOF
#!/usr/bin/env bash
# a jq that works, except for cascade's row builder (its filter names the lane); the final object's builder works
case "\$*" in *'lane: (\$lane'*) exit 1 ;; esac
exec "$REALJQ" "\$@"
EOF
chmod +x "$TMP/badrowjq/jq"

RC=0; OUT=""; JENV=()
# a child override (DREAMTEAM_PR_GATE, DREAMTEAM_PR_MERGE) from the caller's shell must not replace the scripts under test
jrun() { : > "$LOG"; rm -f "$FIX"/.n_* "$FIX"/merged_*; RC=0; OUT=$(env -u DREAMTEAM_PR_GATE -u DREAMTEAM_PR_MERGE "${GHENV[@]}" ${JENV[@]+"${JENV[@]}"} bash "$@" 2>"$TMP/err") || RC=$?; }
xrun() { local d=$1; shift; : > "$LOG"; rm -f "$FIX"/.n_*; RC=0; OUT=$(env -u DREAMTEAM_PR_GATE -u DREAMTEAM_PR_MERGE "${GHENV[@]}" PATH="$d:$PATH" bash "$@" 2>"$TMP/err") || RC=$?; }
jq_ok() { printf '%s' "$OUT" | "$REALJQ" -e "$1" >/dev/null 2>&1; }
one() { [ -n "$OUT" ] && [ "$(printf '%s\n' "$OUT" | wc -l)" = 1 ] && printf '%s' "$OUT" | jq -e . >/dev/null 2>&1; }
jok() { # jok <label> <expected rc> <jq filter>
  if [ "$RC" = "$2" ] && one && printf '%s' "$OUT" | jq -e "$3" >/dev/null 2>&1; then pass "$1"
  else fail "$1 — rc $RC (want $2): $OUT $(head -c 300 "$TMP/err")"; fi
}
# sigrun <signal> <call> <script> <args…>: run it until the stub blocks at <call> (METHOD_path_key), send <signal> to the
# script, then release the call. Deterministic: the signal is sent while the script waits on that call. set -m: a
# background job of a non-interactive shell ignores INT otherwise, and an ignored signal cannot be trapped.
SIGTGT=""; SIGPATH=""
sigrun() {
  local sig=$1 call=$2 pid i cpid; shift 2
  : > "$LOG"; rm -f "$FIX"/.n_* "$FIX/server_merged" "$TMP/fifo" "$TMP/fifo.reached"; mkfifo "$TMP/fifo"; RC=0; OUT=""
  set -m
  # JENV too (TMPDIR, say): a temp-file check after a signal must look where the script wrote
  env -u DREAMTEAM_PR_GATE -u DREAMTEAM_PR_MERGE "${GHENV[@]}" ${JENV[@]+"${JENV[@]}"} PATH="${SIGPATH:+$SIGPATH:}$PATH" STUB_BLOCK="$call" STUB_FIFO="$TMP/fifo" bash "$@" > "$TMP/sig.out" 2> "$TMP/err" &
  pid=$!
  set +m
  for i in $(seq 100); do [ -s "$TMP/fifo.reached" ] && break; sleep 0.1; done
  if [ -s "$TMP/fifo.reached" ]; then
    if [ "$SIGTGT" = child ]; then cpid=$(cat "$TMP/fifo.reached"); kill -"$sig" "$cpid"
    else kill -"$sig" "$pid"; if [ -n "${SIGEXTRA:-}" ]; then sleep 0.1; kill -"$SIGEXTRA" "$pid"; fi; sleep 0.2; timeout 5 sh -c 'echo go > "$1"' _ "$TMP/fifo"; fi
  fi
  # a deadline on the wait: a broken handler must fail the case, never hang the suite
  for i in $(seq 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; echo "sigrun: deadline hit, killed" >> "$TMP/err"; fi
  wait "$pid"; RC=$?; OUT=$(cat "$TMP/sig.out"); rm -f "$TMP/fifo" "$TMP/fifo.reached"
}
signo() { case "$1" in TERM) echo 143 ;; HUP) echo 129 ;; INT) echo 130 ;; esac; }
mkdir -p "$TMP/nojq"; printf '#!/bin/sh\nexit 127\n' > "$TMP/nojq/jq"; chmod +x "$TMP/nojq/jq"

echo "── pr-gate.sh --json ─────────────────────────────────────────────"
jrun "$GATE" --json o/r 1
jok "green: verdict green, the counts, the ignored names whole" 0 '.tool == "pr-gate" and .ok == true and .verdict == "green" and .exit_code == 0 and .repo == "o/r" and .pr == 1 and .sha == "aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111" and .draft == false and .state == "open" and .counted == 2 and .bad == 0 and .ignored == 2 and .ignored_names == ["CodeRabbit","DeepSource: Analysis"] and .failing == [] and (.message | startswith("GATE OK"))'
grep -q "GATE OK" "$TMP/err" && pass "green: the human verdict is on stderr" || fail "green: no verdict on stderr"
GKEYS=$(printf '%s' "$OUT" | jq -c 'keys')
JENV=(DREAMTEAM_GATE_IGNORE='--help|--version|-n'); jrun "$GATE" --json o/r 20; JENV=()
jok "ignored checks named --help, --version and -n are names, not jq options" 0 '.verdict == "green" and .ignored == 3 and .ignored_names == ["--help","--version","-n"] and .counted == 1'
jrun "$GATE" --json o/r 21
jok "check names with a newline, a tab and a backslash: the real names in failing, not @tsv escapes" 1 '.failing | map(.name) == ["multi\nline","tab\there","back\\slash"]'
grep -qF 'NOT GREEN: multi\nline conclusion=' "$TMP/err" && pass "the human lines keep the escaped form (unchanged)" || fail "human line: $(head -c 300 "$TMP/err")"
JENV=(DREAMTEAM_GATE_IGNORE='multi*|back*'); jrun "$GATE" --json o/r 21; JENV=()
jok "ignored names with a newline and a backslash: the real names" 1 '.ignored_names == ["multi\nline","back\\slash"]'
jrun "$GATE" o/r 2 --json
jok "failing + running: not_green, both named in failing, --json after the operands" 1 '.verdict == "not_green" and .bad == 2 and .counted == 3 and .failing == [{"name":"test-linux","conclusion":"failure","status":"completed"},{"name":"test-macos","conclusion":"","status":"in_progress"}]'
[ "$(grep -c 'GATE FAILED' "$TMP/err")" = 1 ] && pass "the verdict line is on stderr once, not twice, under --json" || fail "verdict count on stderr: $(grep -c 'GATE FAILED' "$TMP/err")"
jrun "$GATE" --json o/r 5;   jok "a draft: not_green, draft true" 1 '.verdict == "not_green" and .draft == true and .counted == null'
jrun "$GATE" --json o/r 6;   jok "no check runs: no_checks, exit 4" 4 '.verdict == "no_checks" and .counted == 0'
jrun "$GATE" --json o/r 999; jok "an unreadable PR: unreadable, exit 3, sha null" 3 '.verdict == "unreadable" and .sha == null and .pr == 999'
jrun "$GATE" --json o/r;     jok "usage: exit 2, verdict usage, nothing read" 2 '.verdict == "usage" and .repo == null'
[ ! -s "$LOG" ] && pass "usage: no API call" || fail "usage called: $(cat "$LOG")"
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$GATE" --json o/r 1 2>"$TMP/err") || RC=$?
[ "$RC" = 6 ] && [ ! -s "$LOG" ] && pass "--json without a working jq: exit 6, nothing read" || fail "no jq — rc $RC, calls $(cat "$LOG")"
jq_ok '.tool == "pr-gate" and .ok == false and .verdict == "error" and .reason == "no_jq" and .exit_code == 6' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$GKEYS" ] \
  && pass "gate, no jq: verdict error, reason no_jq, every key of the schema" || fail "gate no-jq object: $OUT (keys want $GKEYS)"
xrun "$TMP/badjq" "$GATE" --json o/r 1
[ "$RC" = 0 ] && jq_ok '.ok == true and .verdict == "error" and .reason == "json_build_failed" and .exit_code == 0' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$GKEYS" ] \
  && pass "gate, the object cannot be built: verdict error, json_build_failed, the exit code kept, every key" || fail "gate build-failure object: rc $RC $OUT"

echo "── pr-merge.sh --json ────────────────────────────────────────────"
jrun "$MERGE" --json --dry-run o/r 1
MKEYS=$(printf '%s' "$OUT" | jq -c 'keys')
jok "dry run: would_merge, the gate passed, the stamp found" 0 '.tool == "pr-merge" and .ok == true and .outcome == "would_merge" and .reason == null and .dry_run == true and .pr == 1 and .sha == "aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111" and .base == "main" and .branch == "feat/x" and .method == "squash" and .gate == "passed" and .gate_exit == 0 and .stamp == "found" and .new_base_sha == null and .branch_deleted == null and .title == "change 1"'
! grep -q '^PUT' "$LOG" && pass "dry run: no PUT" || fail "dry run merged: $(cat "$LOG")"
grep -q "DRY RUN: would merge (squash)" "$TMP/err" && grep -q "GATE OK" "$TMP/err" && pass "dry run: the merge's and the gate's lines are on stderr" || fail "dry run stderr: $(cat "$TMP/err")"
jrun "$MERGE" --json --delete-branch --method merge o/r 1
jok "merge: merged, the new base sha, the branch deleted, the method" 0 '.outcome == "merged" and .new_base_sha == "9999abcd0000" and .branch_deleted == true and .method == "merge" and .dry_run == false'
grep -q 'PUT repos/o/r/pulls/1/merge merge_method=merge sha=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111' "$LOG" && pass "merge: the PUT carries the method and the gated head" || fail "merge PUT: $(cat "$LOG")"
grep -qF -- "$(printf ' %q' -f 'commit_title=change 1 (#1)')" "$LOG" && pass "the call log keeps every argument (commit_title too)" || fail "call log lost arguments: $(grep '^PUT' "$LOG")"
fixture GET_repos_o_r_pulls <<< '[{"number":40,"base":{"ref":"feat/x"}}]'   # one is stacked on it, and no PATCH can move it
jrun "$MERGE" --json --delete-branch o/r 1
jok "merged, a stacked PR not retargeted: exit 5, outcome merged, merged true, branch_kept (never read as no jq)" 5 '.ok == false and .outcome == "merged" and .merged == true and .reason == "branch_kept" and .branch_deleted == false'
fixture GET_repos_o_r_pulls <<< '[]'
jrun "$MERGE" --json --gated-sha aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 --gate-rc 0 --suite "bash tests/run.sh" o/r 1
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
jrun "$MERGE" --gated-sha 1234567000000000000000000000000000000000 --gate-rc 0 --suite "bash tests/run.sh" --json o/r 1
jok "--json after a valued option is still seen" 0 '.outcome == "merged" and .gate == "passed"'
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$MERGE" --json o/r 1 2>"$TMP/err") || RC=$?
[ "$RC" = 6 ] && [ ! -s "$LOG" ] && pass "--json without a working jq: exit 6, no API call, nothing merged" || fail "no jq — rc $RC, calls $(cat "$LOG")"
jq_ok '.tool == "pr-merge" and .ok == false and .outcome == "error" and .reason == "no_jq" and .exit_code == 6' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$MKEYS" ] \
  && pass "merge, no jq: outcome error, reason no_jq, every key of the schema" || fail "merge no-jq object: $OUT (keys want $MKEYS)"
xrun "$TMP/badjq" "$MERGE" --json --dry-run o/r 1
[ "$RC" = 0 ] && jq_ok '.outcome == "error" and .reason == "json_build_failed" and .exit_code == 0' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$MKEYS" ] \
  && pass "merge, the object cannot be built: outcome error, json_build_failed, the exit code kept, every key" || fail "merge build-failure object: rc $RC $OUT"
jrun "$MERGE" --json --dry-run o/r 22
jok "a title with a backslash and a tab: the real title, not @tsv escapes" 0 '.title == "fix C:\\path and a\ttab"'
# the safety cases, with --json here and without it in the comparison with main below
jrun "$MERGE" --json o/r 23
jok "the stamp gone at the second read: no_stamp, stamp_gone, exit 4" 4 '.outcome == "no_stamp" and .reason == "stamp_gone" and .gate == "passed"'
! grep -q '^PUT' "$LOG" && pass "stamp gone: no PUT" || fail "stamp gone merged: $(cat "$LOG")"
jrun "$MERGE" --json o/r 24
jok "comments unreadable: error, comments_unreadable, exit 3" 3 '.outcome == "error" and .reason == "comments_unreadable" and .stamp == null'
! grep -q '^PUT' "$LOG" && pass "comments unreadable: no PUT" || fail "comments unreadable merged: $(cat "$LOG")"
jrun "$MERGE" --json o/r 25
jok "file list unreadable: error, file_list_unreadable, exit 3 (the file list's own EXIT trap never takes the object's place)" 3 '.outcome == "error" and .reason == "file_list_unreadable"'
mkdir -p "$TMP/tt"; JENV=(TMPDIR="$TMP/tt"); jrun "$MERGE" --json o/r 25; jrun "$MERGE" --json --dry-run o/r 1; JENV=()
[ -z "$(ls -A "$TMP/tt")" ] && pass "under --json the file list's temp file is removed on a refusal and on a pass" || fail "left behind: $(ls "$TMP/tt")"
# the temp-file names are the script's own: one exported by the caller is never removed by the --json emitter
: > "$TMP/keep-l"; : > "$TMP/keep-m"; JENV=(lerr_f="$TMP/keep-l" merr_f="$TMP/keep-m"); jrun "$MERGE" --json --bogus o/r 1; JENV=()
[ "$RC" = 2 ] && [ -e "$TMP/keep-l" ] && [ -e "$TMP/keep-m" ] && pass "lerr_f and merr_f from the environment: both files still there after a usage exit" \
  || fail "a temp-file name from the environment: rc $RC, $(ls "$TMP"/keep-* 2>/dev/null | wc -l) of 2 files left"
jrun "$MERGE" --json --gated-sha aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1
jok "--gated-sha without the suite line: usage, suite_line_missing, exit 2" 2 '.outcome == "usage" and .reason == "suite_line_missing" and .merged == false'
pull 41 4141414141414141414141414141414141414141 false open false feat/side side
jrun "$MERGE" --json o/r 41
jok "a base that is not the default branch: error, wrong_base, exit 22" 22 '.outcome == "error" and .reason == "wrong_base" and .merged == false'
! grep -q '^PUT' "$LOG" && pass "file list unreadable: no PUT" || fail "file list unreadable merged: $(cat "$LOG")"
jrun "$MERGE" --json --dry-run --gated-sha $S26 --gate-rc 0 --suite "bash tests/run.sh" o/r 26
jok "the head moved during a dry run: error, head_moved, exit 3" 3 '.outcome == "error" and .reason == "head_moved"'

echo "── cascade.sh --json ─────────────────────────────────────────────"
jrun "$CASCADE" --json --dry-run o/r 10 1:lane-a
CKEYS=$(printf '%s' "$OUT" | jq -c 'keys')
jok "dry run: complete, an already-merged row and a would_merge row" 0 '.tool == "cascade" and .ok == true and .outcome == "complete" and .dry_run == true and .merged_count == 2 and .total == 2 and .stopped_at == null and .head_sha == "9999abcd0000" and .prs == [{"pr":10,"lane":null,"outcome":"already_merged","sha":"dddd1010dddd1010dddd1010dddd1010dddd1010","branch":"feat/old","base":"main","title":"change 10"},{"pr":1,"lane":"lane-a","outcome":"would_merge","sha":"aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111","branch":"feat/x","base":"main","title":"change 1"}]'
grep -q "CASCADE COMPLETE" "$TMP/err" && pass "dry run: the human lines are on stderr" || fail "cascade stderr: $(cat "$TMP/err")"
jrun "$CASCADE" --json --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1
jok "merge: a merged row; the merge's own lines stay off stdout" 0 '.outcome == "complete" and .prs[0].outcome == "merged" and .merged_count == 1'
grep -q 'PUT repos/o/r/pulls/1/merge' "$LOG" && grep -q "MERGED o/r#1" "$TMP/err" && pass "merge: the PUT happened and its MERGED line is on stderr" || fail "cascade merge: $(cat "$LOG")"
jrun "$CASCADE" --json --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1 11:lane-b
jok "behind: needs_rebase, rebase_needed, behind_by, the base sha, stopped at 11" 1 '.outcome == "needs_rebase" and .reason == "rebase_needed" and .behind_by == 2 and .base_sha == "9999abcd0000" and .stopped_at == 11 and .merged_count == 1 and .prs[0].pr == 1'
jrun "$CASCADE" --json o/r 2
jok "red: stopped, not_green, exit 3" 3 '.outcome == "stopped" and .reason == "not_green" and .stopped_at == 2 and .prs == []'
jrun "$CASCADE" --json o/r 1
jok "cascade, no suite line: stopped at 1, merge_call_refused, exit 2, nothing merged" 2 '.outcome == "stopped" and .reason == "merge_call_refused" and .stopped_at == 1 and .merged_count == 0'
jrun "$CASCADE" --json o/r 6
jok "no CI: stopped, no_ci" 3 '.reason == "no_ci" and .stopped_at == 6'
jrun "$CASCADE" --json o/r 999
jok "an unreadable PR: stopped, pr_unreadable" 3 '.reason == "pr_unreadable" and .stopped_at == 999'
jrun "$CASCADE" --json o/r
jok "usage: exit 2" 2 '.outcome == "usage" and .stopped_at == null'
jrun "$CASCADE" --allow-no-ci "reviewed by a person" --gate-rc 6=0 --suite "6=bash tests/run.sh" --suite-sha 6=ffff6666ffff6666ffff6666ffff6666ffff6666 --json o/r 6
jok "--json after a valued option is still seen; --allow-no-ci proceeds" 0 '.outcome == "complete"'
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$CASCADE" --json o/r 1 2>"$TMP/err") || RC=$?
[ "$RC" = 6 ] && [ ! -s "$LOG" ] && pass "--json without a working jq: exit 6, no API call" || fail "no jq — rc $RC, calls $(cat "$LOG")"
jq_ok '.tool == "cascade" and .ok == false and .outcome == "error" and .reason == "no_jq" and .exit_code == 6' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$CKEYS" ] \
  && pass "cascade, no jq: outcome error, reason no_jq, every key of the schema" || fail "cascade no-jq object: $OUT (keys want $CKEYS)"
xrun "$TMP/badjq" "$CASCADE" --json --dry-run o/r 1
[ "$RC" = 0 ] && jq_ok '.outcome == "error" and .reason == "json_build_failed" and .exit_code == 0' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$CKEYS" ] \
  && pass "cascade, the object cannot be built: outcome error, json_build_failed, the exit code kept, every key" || fail "cascade build-failure object: rc $RC $OUT"
jrun "$CASCADE" --json --dry-run o/r "1:la"$'\t'"ne"
jok "a lane holding a tab: one row, the lane whole" 0 '(.prs | length) == 1 and .prs[0].lane == "la\tne" and .prs[0].outcome == "would_merge" and .prs[0].sha == "aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111"'
jrun "$CASCADE" --json --dry-run o/r "1:x"$'\n'"99"$'\t'"lane"$'\t'"merged"
jok "a lane holding a newline cannot fake a row" 0 '(.prs | length) == 1 and .prs[0].pr == 1 and .prs[0].lane == "x\n99\tlane\tmerged"'
jrun "$CASCADE" --json --dry-run o/r 22
jok "cascade: a title with a backslash and a tab, the real title" 0 '.prs[0].title == "fix C:\\path and a\ttab"'
jrun "$CASCADE" --json --dry-run o/r 1 999
jok "per-PR fields reset: PR 999 unreadable after PR 1 reports no behind_by of PR 1" 3 '.stopped_at == 999 and .reason == "pr_unreadable" and .behind_by == null and .base_sha == null and (.prs | length) == 1'

echo "── round 2: signals under --json, boundary fixtures ──────────────"
# a TERM, HUP or INT reached the EXIT trap with the last command's status: an interrupted run could print ok:true
for sig in TERM HUP INT; do
  n=$(signo $sig)
  sigrun $sig "GET_repos_o_r_commits_aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111_check-runs" "$GATE" --json o/r 1
  jok "gate, $sig while reading the checks: verdict unknown, reason signal:$sig, exit $n" "$n" ".ok == false and .verdict == \"unknown\" and .reason == \"signal:$sig\" and .exit_code == $n and .sha == \"aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111\""
  [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$GKEYS" ] && pass "gate, $sig: every key of the schema" || fail "gate $sig keys: $OUT"
  sigrun $sig "GET_repos_o_r_pulls_1" "$MERGE" --json o/r 1
  jok "merge, $sig before the PUT: error, signal:$sig, merged false, exit $n" "$n" ".ok == false and .outcome == \"error\" and .reason == \"signal:$sig\" and .merged == false and .exit_code == $n"
  ! grep -q '^PUT' "$LOG" && pass "merge, $sig before the PUT: no PUT" || fail "merge $sig early: a PUT"
  sigrun $sig "GET_repos_o_r_commits_aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111_check-runs" "$MERGE" --json o/r 1
  jok "merge, $sig during the gate: the gate unknown, merged false, exit $n" "$n" ".ok == false and .outcome == \"error\" and .gate == \"unknown\" and .gate_exit == null and .reason == \"signal:$sig\" and .merged == false"
  ! grep -q '^PUT' "$LOG" && pass "merge, $sig during the gate: no PUT" || fail "merge $sig gate: a PUT"
  mkdir -p "$TMP/sigt-$sig"; JENV=(TMPDIR="$TMP/sigt-$sig")
  sigrun $sig "PUT_repos_o_r_pulls_1_merge" "$MERGE" --json o/r 1; JENV=()
  [ -z "$(ls -A "$TMP/sigt-$sig")" ] && pass "merge, $sig during the merge call: the merge answer's temp file is gone" || fail "merge $sig: temp file left: $(ls -A "$TMP/sigt-$sig")"
  jok "merge, $sig during the merge call: outcome unknown, merged null, interrupted_during_merge, exit $n" "$n" ".ok == false and .outcome == \"unknown\" and .merged == null and .reason == \"interrupted_during_merge\" and .exit_code == $n and .new_base_sha == null"
  [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$MKEYS" ] && pass "merge, $sig: every key of the schema" || fail "merge $sig keys: $OUT"
  sigrun $sig "GET_repos_o_r_pulls_1" "$CASCADE" --json o/r 1:lane-a
  jok "cascade, $sig before the merge: stopped, signal:$sig, stopped at 1, no row, exit $n" "$n" ".ok == false and .outcome == \"stopped\" and .reason == \"signal:$sig\" and .stopped_at == 1 and .prs == []"
  mkdir -p "$TMP/sigc-$sig"; JENV=(TMPDIR="$TMP/sigc-$sig")
  sigrun $sig "PUT_repos_o_r_pulls_1_merge" "$CASCADE" --json --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1:lane-a; JENV=()
  [ -z "$(ls -A "$TMP/sigc-$sig")" ] && pass "cascade, $sig during a merge: no temp file left" || fail "cascade $sig: temp file left: $(ls -A "$TMP/sigc-$sig")"
  jok "cascade, $sig during a merge: outcome unknown, interrupted_during_merge, the PR's row unknown, exit $n" "$n" ".ok == false and .outcome == \"unknown\" and .reason == \"interrupted_during_merge\" and .stopped_at == 1 and .prs == [{\"pr\":1,\"lane\":\"lane-a\",\"outcome\":\"unknown\",\"sha\":\"aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111\",\"branch\":\"feat/x\",\"base\":\"main\",\"title\":\"change 1\"}]"
  [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$CKEYS" ] && pass "cascade, $sig: every key of the schema" || fail "cascade $sig keys: $OUT"
done
jrun "$MERGE" --json o/r 1;          jok "merged: merged true" 0 '.outcome == "merged" and .merged == true'
jrun "$MERGE" --json --dry-run o/r 1; jok "a dry run: merged false" 0 '.outcome == "would_merge" and .merged == false'
jrun "$MERGE" --json o/r 8;          jok "the merge API refuses: merged false" 3 '.reason == "merge_rejected" and .merged == false'
: > "$LOG"; RC=0; OUT=$(env "${GHENV[@]}" PATH="$TMP/nojq:$PATH" bash "$MERGE" --json o/r 1 2>"$TMP/err") || RC=$?
jq_ok '.reason == "no_jq" and .merged == null' && pass "merge, no jq: merged null (unknown)" || fail "merge no-jq merged: $OUT"
xrun "$TMP/badrowjq" "$CASCADE" --json --dry-run o/r 1
[ "$RC" = 0 ] && jq_ok '.outcome == "error" and .reason == "json_build_failed" and .exit_code == 0' && [ "$(printf '%s' "$OUT" | "$REALJQ" -c keys)" = "$CKEYS" ] \
  && pass "cascade, only the row builder fails (the final builder works): json_build_failed, the exit code kept, never a short prs list" || fail "cascade row-build failure: rc $RC $OUT"
JENV=(DREAMTEAM_GATE_IGNORE='--'); jrun "$GATE" --json o/r 27; JENV=()
jok "an ignored check named -- is a name: ignored_names [\"--\"]" 0 '.verdict == "green" and .ignored == 1 and .ignored_names == ["--"] and .counted == 1'
jrun "$CASCADE" --json --dry-run o/r '1:a"b\c'
jok "a lane holding a quote and a backslash: the lane whole" 0 '(.prs | length) == 1 and .prs[0].lane == "a\"b\\c"'
jrun "$GATE" --json o/r 28
jok "a check name with invalid UTF-8: one valid object, the byte as U+FFFD" 1 '.verdict == "not_green" and .failing == [{"name":"bad\ufffdname","conclusion":"failure","status":"completed"}]'

echo "── round 3: a signal while the object is built; the PUT's answer lost ─"
# a jq that blocks once, on the final object's builder (its filter names the tool), so a signal lands during the emitter
mkdir -p "$TMP/slowjq"
cat > "$TMP/slowjq/jq" <<EOF
#!/usr/bin/env bash
case "\$*" in *'tool: "'*)
  if [ -n "\${SIGAFTER:-}" ]; then
    "$REALJQ" "\$@"; r=\$?
    for i in \$(seq 50); do [ -s "\$STUB_FIFO.pid" ] && break; sleep 0.1; done
    [ ! -e "\$STUB_FIFO.sent" ] && : > "\$STUB_FIFO.sent" && kill -"\$SIGAFTER" "\$(cat "\$STUB_FIFO.pid")"
    exit \$r
  fi
  if [ ! -s "\$STUB_FIFO.reached" ]; then echo \$\$ > "\$STUB_FIFO.reached"; read -r _ < "\$STUB_FIFO"
  elif [ -n "\${FAIL2:-}" ]; then exit 5
  elif [ -n "\${SLOW2:-}" ] && [ ! -s "\$STUB_FIFO.reached2" ]; then echo \$\$ > "\$STUB_FIFO.reached2"; read -r _ < "\$STUB_FIFO.2"; fi ;;
esac
exec "$REALJQ" "\$@"
EOF
chmod +x "$TMP/slowjq/jq"
SIGPATH="$TMP/slowjq"
sigrun TERM NONE "$GATE" --json o/r 1
jok "gate, TERM while the object is built: one object, ok false, signal:TERM, exit 143" 143 '.ok == false and .verdict == "unknown" and .reason == "signal:TERM" and .exit_code == 143'
sigrun TERM NONE "$MERGE" --json --dry-run o/r 1
jok "merge, TERM while the object is built: one object, ok false, signal:TERM, exit 143" 143 '.ok == false and .reason == "signal:TERM" and .exit_code == 143 and .merged == false'
sigrun TERM NONE "$CASCADE" --json --dry-run o/r 1
jok "cascade, TERM while the object is built: one object, ok false, signal:TERM, exit 143" 143 '.ok == false and .outcome == "stopped" and .reason == "signal:TERM" and .exit_code == 143'
SIGPATH=""
# the PUT's answer lost: the server merged, gh died unanswered; and a signal to the gh child alone during the PUT
JENV=(STUB_PUT_DIE=1); jrun "$MERGE" --json o/r 1; JENV=()
jok "the PUT merged on the server and gh died unanswered: outcome unknown, merged null, merge_result_unknown, exit 3" 3 '.ok == false and .outcome == "unknown" and .merged == null and .reason == "merge_result_unknown"'
[ -e "$FIX/server_merged" ] && pass "…and the stub did merge on the server side" || fail "the PUT stub never ran"
SIGTGT=child; sigrun TERM "PUT_repos_o_r_pulls_1_merge" "$MERGE" --json o/r 1; SIGTGT=""
jok "TERM to the gh child alone during the PUT: outcome unknown, merged null, merge_result_unknown, exit 3" 3 '.outcome == "unknown" and .merged == null and .reason == "merge_result_unknown"'
jrun "$MERGE" --json o/r 8
jok "GitHub's own refusal (HTTP 405, its body read): merge_rejected, merged false" 3 '.outcome == "error" and .reason == "merge_rejected" and .merged == false'
jrun "$MERGE" --json o/r 29
jok "a 200 answer saying merged false: merge_rejected, merged false (GitHub's own answer)" 3 '.outcome == "error" and .reason == "merge_rejected" and .merged == false'
# a signal after a known merge keeps outcome merged; a cascade signalled between two PRs
sigrun TERM "GET_repos_o_r_commits_main" "$MERGE" --json o/r 1
jok "TERM after the merge answered merged: outcome merged, merged true, ok false, signal:TERM" 143 '.ok == false and .outcome == "merged" and .merged == true and .reason == "signal:TERM"'
sigrun TERM "GET_repos_o_r_pulls_2" "$CASCADE" --json --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1:lane-a 2
jok "cascade, TERM between two PRs: stopped at 2, PR 1's merged row kept, signal:TERM" 143 '.outcome == "stopped" and .reason == "signal:TERM" and .stopped_at == 2 and (.prs | length) == 1 and .prs[0].outcome == "merged" and .merged_count == 1'

echo "── round 4: a publication boundary; the PUT's answer by status and type ─"
# sig2run <sig1> <sig2> <script> <args>: sig1 to the script while its first build blocks; then, while the rebuild blocks,
# sig2 to the WHOLE process group (the rebuild's jq too). set -m: the job is its own group.
sig2run() {
  local s1=$1 s2=$2 pid i; shift 2
  : > "$LOG"; rm -f "$FIX"/.n_* "$TMP/fifo" "$TMP/fifo.2" "$TMP/fifo.reached" "$TMP/fifo.reached2"; mkfifo "$TMP/fifo" "$TMP/fifo.2"; RC=0; OUT=""
  set -m
  env -u DREAMTEAM_PR_GATE -u DREAMTEAM_PR_MERGE "${GHENV[@]}" "${JENV[@]}" PATH="$TMP/slowjq:$PATH" SLOW2=1 STUB_BLOCK="${SIGBLOCK:-NONE}" STUB_FIFO="$TMP/fifo" bash "$@" > "$TMP/sig.out" 2> "$TMP/err" &
  pid=$!
  set +m
  for i in $(seq 100); do [ -s "$TMP/fifo.reached" ] && break; sleep 0.1; done
  kill -"$s1" "$pid"; sleep 0.2; timeout 5 sh -c 'echo go > "$1"' _ "$TMP/fifo"
  for i in $(seq 100); do [ -s "$TMP/fifo.reached2" ] && break; sleep 0.1; done
  [ -s "$TMP/fifo.reached2" ] && { kill -"$s2" -- -"$pid" 2>/dev/null; sleep 0.2; timeout 5 sh -c 'echo go > "$1"' _ "$TMP/fifo.2"; }
  for i in $(seq 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; echo "sig2run: deadline hit, killed" >> "$TMP/err"; fi
  wait "$pid"; RC=$?; OUT=$(cat "$TMP/sig.out"); rm -f "$TMP/fifo" "$TMP/fifo.2" "$TMP/fifo.reached" "$TMP/fifo.reached2"
}
JENV=()
sig2run TERM HUP "$MERGE" --json --dry-run o/r 1
jok "merge: TERM in the first build, HUP to the whole group in the rebuild: the first signal wins, the full object (merged false), exit 143" 143 '.ok == false and .reason == "signal:TERM" and .exit_code == 143 and .merged == false'
sig2run TERM INT "$GATE" --json o/r 1
jok "gate: TERM, then INT to the group in the rebuild: signal:TERM, the full object (verdict unknown), exit 143" 143 '.ok == false and .verdict == "unknown" and .reason == "signal:TERM" and .exit_code == 143'
sig2run HUP TERM "$CASCADE" --json --dry-run o/r 1
jok "cascade: HUP, then TERM to the group in the rebuild: signal:HUP, the full object (outcome stopped), exit 129" 129 '.ok == false and .outcome == "stopped" and .reason == "signal:HUP" and .exit_code == 129'
# the rebuild's jq fails after a signal: still one object, the signal's status
SIGPATH="$TMP/slowjq"; export FAIL2=1
sigrun TERM NONE "$MERGE" --json --dry-run o/r 1
jok "merge: the rebuild fails after TERM: one object (the fallback), ok false, exit 143" 143 '.ok == false and .exit_code == 143'
unset FAIL2
# two signals to the script alone during the ONE build, 0.1 s apart: each record trap runs as its signal arrives (the
# read of the build's output is interrupted), and the first recorded is never overwritten. TERM and HUP only: bash
# treats an INT during a child's run apart (it waits to see whether the child died of it).
SIGEXTRA=HUP sigrun TERM NONE "$MERGE" --json --dry-run o/r 1
jok "merge: TERM, then HUP, during the one build: the first (TERM) kept, exit 143" 143 '.ok == false and .reason == "signal:TERM" and .exit_code == 143 and .merged == false'
SIGEXTRA=TERM sigrun HUP NONE "$GATE" --json o/r 1
jok "gate: HUP, then TERM, during the one build: the first (HUP) kept, exit 129" 129 '.ok == false and .reason == "signal:HUP" and .exit_code == 129'
SIGPATH=""
# a signal as the last build's jq exits: the latest moment one can be recorded, right before the boundary
for t in "GATE:$GATE:--json o/r 1:verdict" "MERGE:$MERGE:--json --dry-run o/r 1:merged"; do
  IFS=: read -r nm sc ar fld <<< "$t"
  rm -f "$TMP/fifo" "$TMP/fifo.pid" "$TMP/fifo.sent" "$TMP/fifo.reached"; : > "$LOG"; rm -f "$FIX"/.n_*
  set -m
  # shellcheck disable=SC2086
  env -u DREAMTEAM_PR_GATE -u DREAMTEAM_PR_MERGE "${GHENV[@]}" PATH="$TMP/slowjq:$PATH" SIGAFTER=TERM STUB_BLOCK=NONE STUB_FIFO="$TMP/fifo" bash "$sc" $ar > "$TMP/sig.out" 2> "$TMP/err" &
  pid=$!; set +m; echo "$pid" > "$TMP/fifo.pid"
  for i in $(seq 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$pid" 2>/dev/null && kill -KILL "$pid"
  wait "$pid"; RC=$?; OUT=$(cat "$TMP/sig.out")
  [ -e "$TMP/fifo.sent" ] && pass "$nm: the signal was sent as the last build's jq exited" || fail "$nm: the SIGAFTER jq never signalled"
  jok "$nm: TERM right before publication: rebuilt with it, signal:TERM, exit 143 ($fld present)" 143 ".ok == false and .reason == \"signal:TERM\" and .exit_code == 143 and has(\"$fld\")"
  rm -f "$TMP/fifo.pid" "$TMP/fifo.sent"
done
# the PUT's answer: merged true needs HTTP 200 and the boolean true; merged false needs HTTP 200 and the boolean false,
# or GitHub's refusals for this call (405, 409, 422); anything else is unknown. The exit and the human lines stay main's.
jrun "$MERGE" --json o/r 30
jok "a 200 whose merged is the STRING \"true\": merged null, outcome unknown, merge_result_unknown (exit 0, main's decision)" 0 '.ok == false and .outcome == "unknown" and .merged == null and .reason == "merge_result_unknown"'
jrun "$MERGE" --json o/r 31
jok "a 202 with merged true: merged null, outcome unknown (exit 0, main's decision)" 0 '.ok == false and .outcome == "unknown" and .merged == null and .reason == "merge_result_unknown"'
jrun "$MERGE" --json o/r 32
jok "a 500 whose message holds \"(HTTP 405)\": merged null, unknown, exit 3 (the status is read, not the text)" 3 '.outcome == "unknown" and .merged == null and .reason == "merge_result_unknown"'
jrun "$MERGE" --json o/r 33
jok "a 200 whose merged is the STRING \"false\": merged null, unknown, exit 3" 3 '.outcome == "unknown" and .merged == null and .reason == "merge_result_unknown"'
jrun "$MERGE" --json o/r 34
jok "a 409 (the head changed): GitHub's refusal, merged false, merge_rejected, exit 3" 3 '.outcome == "error" and .merged == false and .reason == "merge_rejected"'
jrun "$MERGE" --json o/r 35
jok "a 422: GitHub's refusal, merged false, merge_rejected, exit 3" 3 '.outcome == "error" and .merged == false and .reason == "merge_rejected"'
jrun "$MERGE" --json o/r 1
jok "a 200 with the boolean true: merged true, outcome merged, ok true, exit 0" 0 '.ok == true and .outcome == "merged" and .merged == true'

echo "── round 5: cascade keeps pr-merge's \"unknown\"; one object in the last two signal windows ─"
for n in 8:feat_rej 31:feat_a31; do fixture "GET_repos_o_r_compare_main...${n#*:}" <<< '{"behind_by":0}'; done
lg() { LG=(--gate-rc "$1=0" --suite "$1=bash tests/run.sh" --suite-sha "$1=$2"); }
lg 1 aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111
JENV=(STUB_PUT_DIE=1); jrun "$CASCADE" --json "${LG[@]}" o/r 1:lane-a; JENV=()
jok "cascade, the merge's answer lost after the server merged: outcome unknown, merge_result_unknown, an unknown row, exit 3" 3 '.ok == false and .outcome == "unknown" and .reason == "merge_result_unknown" and .stopped_at == 1 and .merged_count == 0 and (.prs | map([.pr, .lane, .outcome])) == [[1, "lane-a", "unknown"]]'
lg 31 "$(printf '%040d' 31)"; jrun "$CASCADE" --json "${LG[@]}" o/r 31
jok "cascade, a 202: exit 0 as main, but outcome unknown, ok false, the row unknown and not counted as merged" 0 '.ok == false and .outcome == "unknown" and .reason == "merge_result_unknown" and .merged_count == 0 and .total == 1 and (.prs | map(.outcome)) == ["unknown"]'
lg 8 cdcd8888cdcd8888cdcd8888cdcd8888cdcd8888; jrun "$CASCADE" --json "${LG[@]}" o/r 8
jok "cascade, GitHub's own refusal (405): stopped, merge_failed, no row" 3 '.outcome == "stopped" and .reason == "merge_failed" and .prs == [] and .merged_count == 0'
printf '#!/bin/sh\nexit 0\n' > "$TMP/mute"; chmod +x "$TMP/mute"; lg 1 aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111
: > "$LOG"; RC=0; OUT=$(env -u DREAMTEAM_PR_GATE "${GHENV[@]}" DREAMTEAM_PR_MERGE="$TMP/mute" bash "$CASCADE" --json "${LG[@]}" o/r 1 2>"$TMP/err") || RC=$?
jok "cascade, a merge that printed no object: unknown, never merged" 0 '.ok == false and .outcome == "unknown" and .merged_count == 0 and (.prs | map(.outcome)) == ["unknown"]'
printf '#!/bin/sh\necho "{\\"tool\\":\\"pr-merge\\",\\"merged\\":true}"\nexit 143\n' > "$TMP/late"
: > "$LOG"; RC=0; OUT=$(env -u DREAMTEAM_PR_GATE "${GHENV[@]}" DREAMTEAM_PR_MERGE="$TMP/late" bash "$CASCADE" --json "${LG[@]}" o/r 1 2>"$TMP/err") || RC=$?
jok "cascade, merged and then ended by a signal of its own: stopped, interrupted_after_merge, the row merged and counted, exit 3" 3 '.ok == false and .outcome == "stopped" and .reason == "interrupted_after_merge" and .merged_count == 1 and (.prs | map(.outcome)) == ["merged"]'
fixture GET_repos_o_r_pulls <<< '[{"number":40,"base":{"ref":"feat/x"}}]'
jrun "$CASCADE" --json --delete-branch "${LG[@]}" o/r 1
jok "cascade, merged but the branch kept for a stacked PR: stopped, branch_kept, the row merged and counted, exit 3" 3 '.outcome == "stopped" and .reason == "branch_kept" and .merged_count == 1 and (.prs | map(.outcome)) == ["merged"]'
fixture GET_repos_o_r_pulls <<< '[]'
# (i) a signal recorded during the run, then a second one to the whole GROUP while the object is built (its jq too)
for t in "gate:$GATE:TERM:HUP:143" "merge:$MERGE:HUP:TERM:129" "cascade:$CASCADE:TERM:INT:143"; do
  IFS=: read -r nm sc s1 s2 want <<< "$t"
  SIGBLOCK=GET_repos_o_r_pulls_1 sig2run "$s1" "$s2" "$sc" --json o/r 1
  jok "$nm: $s1 during the run, $s2 to the group while the object is built: one full object, signal:$s1, exit $want" "$want" ".ok == false and .reason == \"signal:$s1\" and .exit_code == $want and .repo == \"o/r\""
done
# (ii) a signal as the emitter starts, before it records any: a copy of each script that sends itself TERM right there
mkdir -p "$TMP/inj"; for x in "$ROOT"/scripts/*; do ln -s "$x" "$TMP/inj/"; done
for nm in gate merge cascade; do
  sc=$nm; [ "$nm" = cascade ] || sc="pr-$nm"; rm -f "$TMP/inj/$sc.sh"
  awk -v f="${nm}_json() {" 'index($0, f) == 1 { print; print "  [ -n \"${INJ:-}\" ] || { INJ=1; kill -TERM $$; }"; next } { print }' "$ROOT/scripts/$sc.sh" > "$TMP/inj/$sc.sh"
  grep -q 'kill -TERM \$\$' "$TMP/inj/$sc.sh" || fail "$nm: the signal was not put in"
done
for nm in gate merge cascade; do
  sc=$nm; ar=(--json); [ "$nm" = cascade ] || sc="pr-$nm"; [ "$nm" = gate ] || ar+=(--dry-run)
  : > "$LOG"; rm -f "$FIX"/.n_*; RC=0
  OUT=$(env "${GHENV[@]}" DREAMTEAM_PR_GATE="$GATE" DREAMTEAM_PR_MERGE="$MERGE" bash "$TMP/inj/$sc.sh" "${ar[@]}" o/r 1 2>"$TMP/err") || RC=$?
  jok "$nm: TERM as the emitter starts: one full object, signal:TERM, exit 143" 143 '.ok == false and .reason == "signal:TERM" and .exit_code == 143 and .repo == "o/r"'
done
# lines of this round no row above can see
printf '#!/bin/sh\necho "{\\"tool\\":\\"other\\",\\"merged\\":true}"\n' > "$TMP/other"
: > "$LOG"; RC=0; OUT=$(env -u DREAMTEAM_PR_GATE "${GHENV[@]}" DREAMTEAM_PR_MERGE="$TMP/other" bash "$CASCADE" --json "${LG[@]}" o/r 1 2>"$TMP/err") || RC=$?
jok "cascade, an object that is not pr-merge's: unknown, never merged" 0 '.ok == false and .outcome == "unknown" and .merged_count == 0 and (.prs | map(.outcome)) == ["unknown"]'
printf '#!/bin/sh\necho "{\\"tool\\":\\"pr-merge\\",\\"merged\\":null}"\nexit 5\n' > "$TMP/kept"
: > "$LOG"; RC=0; OUT=$(env -u DREAMTEAM_PR_GATE "${GHENV[@]}" DREAMTEAM_PR_MERGE="$TMP/kept" bash "$CASCADE" --json "${LG[@]}" o/r 1 2>"$TMP/err") || RC=$?
jok "cascade, exit 5 with merged unknown: stopped, branch_kept, the row unknown and not counted, exit 3" 3 '.ok == false and .reason == "branch_kept" and .merged_count == 0 and (.prs | map(.outcome)) == ["unknown"]'
jrun "$MERGE" --allow-base main --dry-run --json o/r 1
jok "merge, --json after --allow-base's value: found" 0 '.tool == "pr-merge" and .outcome == "would_merge"'
jrun "$CASCADE" --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 --ran-on 1=a-host --bogus --json o/r 1
jok "cascade, --json after the gate options' values, in a usage error: found" 2 '.tool == "cascade" and .outcome == "usage"'
mkdir -p "$TMP/tmpd"; JENV=(TMPDIR="$TMP/tmpd")
sigrun TERM "GET_repos_o_r_compare_main...aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111" "$MERGE" --json --dry-run o/r 1; JENV=()
jok "merge, TERM while the file list is read: signal:TERM, exit 143" 143 '.ok == false and .reason == "signal:TERM" and .merged == false'
[ -z "$(ls -A "$TMP/tmpd")" ] && pass "…and the file list's temp file is gone" || fail "temp file left: $(ls -A "$TMP/tmpd")"

echo "── without --json: byte-identical to main's scripts ──────────────"
GITDIR="${PR_JSON_GIT:-$ROOT}"   # where main's copy is read from (a test run on a copy of the tree points it at a checkout)
BASE="${PR_JSON_BASE:-1e95d83bc8dbf0e3fc3c76f95b2b78a59a420a1e}"; M="$TMP/main/scripts"; B="$TMP/branch/scripts"; mkdir -p "$M" "$B"
if git -C "$GITDIR" cat-file -e "$BASE:scripts/pr-merge.sh" 2>/dev/null; then
  xok=1
  for s in pr-gate pr-merge cascade; do
    git -C "$GITDIR" show "$BASE:scripts/$s.sh" > "$M/$s.sh" && [ -s "$M/$s.sh" ] || xok=0
    cp "$ROOT/scripts/$s.sh" "$B/$s.sh" && cmp -s "$ROOT/scripts/$s.sh" "$B/$s.sh" || xok=0
  done
  [ "$xok" = 1 ] && pass "main's three scripts read from $BASE and this tree's copied, every one checked" || fail "a baseline or a copy failed: the comparison below is not trustworthy"
  # a child override in the caller's shell would make BOTH copies run the same child: set one here, same() must drop it
  printf '#!/bin/sh\necho BOGUS CHILD\nexit 0\n' > "$TMP/bogus"; chmod +x "$TMP/bogus"; export DREAMTEAM_PR_GATE="$TMP/bogus" DREAMTEAM_PR_MERGE="$TMP/bogus"
  same() { # same <label> <want rc> <want calls> <script> <args…>: main's copy and this tree's copy, the same fixtures,
    # the same everything; the exit code and the number of API calls are pinned too (both copies agreeing is not enough)
    local l=$1 wrc=$2 wn=$3 s=$4 d; shift 4
    for d in main branch; do
      : > "$LOG"; rm -f "$FIX"/.n_* "$FIX"/merged_*; local rc=0
      env -u DREAMTEAM_PR_GATE -u DREAMTEAM_PR_MERGE "${GHENV[@]}" bash "$TMP/$d/scripts/$s.sh" "$@" > "$TMP/$d.out" 2> "$TMP/$d.err" || rc=$?
      echo "$rc" > "$TMP/$d.rc"; cp "$LOG" "$TMP/$d.calls"
      sed -i "s|$TMP/$d/scripts|DIR|g" "$TMP/$d.out" "$TMP/$d.err"
    done
    if cmp -s "$TMP/main.out" "$TMP/branch.out" && cmp -s "$TMP/main.err" "$TMP/branch.err" && cmp -s "$TMP/main.rc" "$TMP/branch.rc" && cmp -s "$TMP/main.calls" "$TMP/branch.calls" \
       && [ "$(cat "$TMP/main.rc")" = "$wrc" ] && [ "$(wc -l < "$TMP/main.calls")" = "$wn" ]; then
      pass "same as main: $l (rc $(cat "$TMP/main.rc"), $(wc -l < "$TMP/main.calls") calls)"
    else fail "differs from main: $l — $(diff "$TMP/main.out" "$TMP/branch.out" | head -5) $(diff "$TMP/main.err" "$TMP/branch.err" | head -5) rc $(cat "$TMP/main.rc")/$(cat "$TMP/branch.rc") (want $wrc), calls $(wc -l < "$TMP/main.calls") (want $wn) $(diff "$TMP/main.calls" "$TMP/branch.calls" | head -5 | tr '\n' ' ') [main's calls: $(cut -d'|' -f1 "$TMP/main.calls" | tr '\n' ';')]"; fi
  }
  noput() { ! grep -q '^PUT' "$TMP/main.calls" && ! grep -q '^PUT' "$TMP/branch.calls" && pass "$1: no PUT from either copy" || fail "$1: a PUT"; }
  same "gate green"                0 2 pr-gate o/r 1
  same "gate red + running"        1 2 pr-gate o/r 2
  same "gate draft"                1 1 pr-gate o/r 5
  same "gate no checks"            4 2 pr-gate o/r 6
  same "gate unreadable"           3 1 pr-gate o/r 999
  same "gate usage"                2 0 pr-gate o/r
  same "merge dry run"             0 8 pr-merge --dry-run o/r 1
  same "merge"                     0 10 pr-merge o/r 1
  same "merge --delete-branch"     0 14 pr-merge --delete-branch o/r 1
  same "merge --method merge"      0 10 pr-merge --method merge o/r 1
  same "merge --gated-sha head"    0 8 pr-merge --gated-sha aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 --gate-rc 0 --suite "bash tests/run.sh" o/r 1
  same "merge --gated-sha moved"   0 10 pr-merge --gated-sha 1234567000000000000000000000000000000000 --gate-rc 0 --suite "bash tests/run.sh" o/r 1
  same "merge --gated-sha alone"   2 0 pr-merge --gated-sha aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1
  same "merge, not the default base" 22 1 pr-merge o/r 41
  same "cascade, no suite line"    2 4 cascade o/r 1
  fixture GET_repos_o_r_pulls <<< '[{"number":40,"base":{"ref":"feat/x"}}]'
  same "merge, the branch kept for a stacked PR" 5 14 pr-merge --delete-branch o/r 1
  fixture GET_repos_o_r_pulls <<< '[]'
  same "merge red gate"            1 6 pr-merge o/r 2
  same "merge, a 200 with the string true"  0 10 pr-merge o/r 30
  same "merge, a 202"                       0 10 pr-merge o/r 31
  same "merge, a 500 saying (HTTP 405)"     3 10 pr-merge o/r 32
  same "merge, a 200 with the string false" 3 10 pr-merge o/r 33
  same "merge, a 409"                       3 10 pr-merge o/r 34
  same "merge no CI"               1 6 pr-merge o/r 6
  same "merge sensitive, no stamp" 4 4 pr-merge o/r 7
  same "merge rejected"            3 10 pr-merge o/r 8
  same "merge unreadable"          3 1 pr-merge o/r 999
  same "merge usage (rebase)"      2 0 pr-merge --method rebase o/r 1
  same "merge usage (no operands)" 2 0 pr-merge --dry-run
  same "cascade dry run"           0 6 cascade --dry-run o/r 10 1:lane-a
  same "cascade merge"             0 13 cascade --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1
  same "cascade behind"            1 15 cascade --gate-rc 1=0 --suite "1=bash tests/run.sh" --suite-sha 1=aaaa1111aaaa1111aaaa1111aaaa1111aaaa1111 o/r 1 11:lane-b
  same "cascade red"               3 4 cascade o/r 2
  same "cascade no CI"             3 4 cascade o/r 6
  same "cascade --allow-no-ci"     0 13 cascade --allow-no-ci "reviewed by a person" --gate-rc 6=0 --suite "6=bash tests/run.sh" --suite-sha 6=ffff6666ffff6666ffff6666ffff6666ffff6666 o/r 6
  same "cascade unreadable"        3 1 cascade o/r 999
  same "cascade bad spec"          2 0 cascade o/r x1
  same "cascade usage"             2 0 cascade o/r
  same "merge stamp gone"          4 8 pr-merge o/r 23;  noput "stamp gone, no --json"
  same "merge comments unreadable" 3 4 pr-merge o/r 24;  noput "comments unreadable, no --json"
  same "merge file list unreadable" 3 4 pr-merge o/r 25; noput "file list unreadable, no --json"
  same "merge dry run, head moved" 3 6 pr-merge --dry-run --gated-sha $S26 --gate-rc 0 --suite "bash tests/run.sh" o/r 26
  same "gate hostile names"        1 2 pr-gate o/r 21
  same "merge backslash title"     0 8 pr-merge --dry-run o/r 22
  same "cascade backslash title"   0 5 cascade --dry-run o/r 22
else
  SKIP=$((SKIP+1)); echo "SKIP: main's scripts ($BASE) are not in reach of $GITDIR; the byte-identical comparison did not run"
fi

echo "pr-json: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" = 0 ]
