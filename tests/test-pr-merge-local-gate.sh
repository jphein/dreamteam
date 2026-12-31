#!/usr/bin/env bash
# Tests for pr-merge.sh --gate-rc/--suite/--ran-on (Sen 2026-12-18 13:2x, Flow c417a47f): after a merge whose head the
# caller gated locally (--gated-sha), the merge commit it creates gets a "local-gate" commit status, so a repo without
# Actions still carries a gate line on its default branch for CHECK ci-master to read. A fake `gh` serves the PR and the
# merge; a fake local-gate-status.sh records its argv. No network, nothing is merged or posted for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmlg.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
export DREAMTEAM_LEDGER_ROOT="$t/no-ledger-root"   # the merge ledger never reaches a real ~/Projects tree (dt#861 r1 N2)
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
MERGE40=9999999999999999999999999999999999999999
TREE=7777777777777777777777777777777777777777
# The fake answers the merge PUT the way gh --jq does for the jq expression pr-merge.sh sends: it checks the expression
# reads .merged and .sha (xreview #496 r1 #6: a test that ignores the requested field proves nothing about it) and
# prints the @tsv row of MERGED (true/false), a message and MERGE_SHA. The two commits' trees come from TREE_M/TREE_H.
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/compare/main...$HEAD"*) cat "$T/files" ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf '%s' "$SS" | base64 -w0; echo ;;   # every merge needs Sen's stamp (Flow 696adf23); the filter's page marker first (dt#637 r3)
  *"-X PUT"*"/pulls/7/merge"*)
    case "$*" in *'.merged'*'.sha'*'@tsv'*) ;; *) echo "fake: the merge jq does not read .merged and .sha" >&2; exit 9 ;; esac
    [ "${MERGED-true}" = true ] || { printf 'false\tPull Request is not mergeable\t\n'; exit 0; }
    printf 'true\tPull Request successfully merged\t%s\n' "${MERGE_SHA-$MERGE40}" ;;
  *"/commits/${MERGE_SHA-$MERGE40}"*".commit.tree.sha"*) echo "${TREE_M-$TREE}" ;;
  *"/commits/$HEAD"*".commit.tree.sha"*) echo "${TREE_H-$TREE}" ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;   # the row the script's own jq asks for
  *"/commits/main"*) echo 8888888888888888888888888888888888888888 ;;   # NOT the merge answer: a concurrent merge moved the branch
esac
FAKE
cat > "$t/lgs" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$T/lgs-args"; echo called >> "$T/lgs-calls"
exit "${LGS_RC-0}"
FAKE
chmod +x "$t/gh" "$t/lgs"; printf '#!/bin/sh\necho gate >> "$T/gate-calls"\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
printf 'src/app.py\n' > "$t/files"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD")
export T="$t" HEAD SS MERGE40 TREE DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs"
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
run(){ : > "$t/calls"; rm -f "$t/lgs-args" "$t/lgs-calls" "$t/gate-calls"; out=$(timeout -k 5 "$LIM" bash "$M" "$@" 2>&1); rc=$?; spun; }
gated(){ [ -s "$t/gate-calls" ]; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }
posted(){ [ -s "$t/lgs-calls" ]; }

run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" --ran-on serialhub o/r 7
want=$(printf '%s\n' --ran-on serialhub o/r "$MERGE40" success "make test" 0 "https://github.com/o/r/pull/7")
[ "$rc" = 0 ] && merged && posted && [ "$(cat "$t/lgs-args")" = "$want" ] \
  && ok "a gated merge posts local-gate success on the MERGE commit it created, with suite, rc, ran-on and the PR url" \
  || bad "post [$rc] args=$(tr '\n' '|' < "$t/lgs-args" 2>/dev/null) out=$out"
grep -q "local-gate: posted success on ${MERGE40:0:8}" <<<"$out" && ok "the post is reported with the merge sha" || bad "report [$out]"

run --gated-sha "$HEAD" --gate-rc 0 --suite "go test ./..." o/r 7
want=$(printf '%s\n' o/r "$MERGE40" success "go test ./..." 0 "https://github.com/o/r/pull/7")
[ "$rc" = 0 ] && [ "$(cat "$t/lgs-args")" = "$want" ] && ok "without --ran-on no --ran-on is passed (the poster names this host)" || bad "noranon [$rc $(tr '\n' '|' < "$t/lgs-args")]"

run o/r 7
[ "$rc" = 0 ] && gated && merged && ! posted && ok "a merge on the CI gate, no --gated-sha: nothing is posted" || bad "plain [$rc]"

run --gated-sha "$HEAD" --gate-rc 0 o/r 7; [ "$rc" = 2 ] && ! merged && ok "--gate-rc without --suite is a usage error before any merge" || bad "rc-only [$rc]"
run --gated-sha "$HEAD" --suite "make test" o/r 7; [ "$rc" = 2 ] && ! merged && ok "--suite without --gate-rc is a usage error" || bad "suite-only [$rc]"
run --gated-sha "$HEAD" --gate-rc 1 --suite "make test" o/r 7; [ "$rc" = 2 ] && ! merged && ! posted && ok "a failing gate rc (1) never merges under a pass mark" || bad "rc1 [$rc]"
run --gated-sha "$HEAD" --gate-rc x --suite "make test" o/r 7; [ "$rc" = 2 ] && ! merged && ok "a non-numeric --gate-rc is a usage error" || bad "rcnan [$rc]"
run --gate-rc 0 --suite "make test" o/r 7; [ "$rc" = 2 ] && ! merged && ok "--gate-rc without --gated-sha is a usage error (no local gate to report)" || bad "nogated [$rc]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "$(printf 'a\nb')" o/r 7; [ "$rc" = 2 ] && ! merged && ok "a suite with a newline is refused" || bad "nl [$rc]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "" o/r 7; [ "$rc" = 2 ] && ! merged && ok "an empty suite is refused" || bad "empty [$rc]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" --ran-on 'bad host' o/r 7; [ "$rc" = 2 ] && ! merged && ok "a bad --ran-on is refused before the merge" || bad "ranon [$rc]"
run --gated-sha "$HEAD" --gate-rc 0 --suite --dry-run o/r 7; [ "$rc" = 2 ] && ! merged && ok "--suite never eats the next flag" || bad "eat [$rc]"

run --gated-sha ffffffffffffffffffffffffffffffffffffffff --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && gated && merged && ! posted && grep -q "local-gate: not posted" <<<"$out" \
  && ok "a head that moved since the local gate re-gates, merges, and posts NO local-gate (that gate was of another sha)" || bad "moved [$rc $out]"

# the same moved head on a sensitive PR: the suite line was of another sha, so it is refused, a dry run too
OLD=ffffffffffffffffffffffffffffffffffffffff
printf 'src/app.py\nhooks/guard.sh\n' > "$t/files"
for d in "" --dry-run; do
  # shellcheck disable=SC2086  # no flag at all when empty
  run $d --gated-sha "$OLD" --gate-rc 0 --suite "make test" o/r 7
  [ "$rc" = 2 ] && ! gated && ! merged && ! posted && grep -q "the suite ran at $OLD; the head is now $HEAD" <<<"$out" && grep -q "^  hooks/guard.sh" <<<"$out" \
    && ok "sensitive PR, head moved since the suite${d:+ ($d)}: exit 2, both shas named, no re-gate, no merge" || bad "sensmoved$d [$rc $out]"
done
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && ! gated && merged && posted && ok "sensitive PR, suite at the head: merges (control)" || bad "senshead [$rc $out]"
run --gated-sha "${HEAD^^}" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && ok "sensitive PR, the head in upper case is the same head" || bad "sensupper [$rc $out]"
printf 'src/app.py\n' > "$t/files"

run --dry-run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && ! merged && ! posted && grep -q "DRY RUN: would post local-gate success" <<<"$out" && ok "--dry-run posts nothing and says it would" || bad "dry [$rc $out]"

LGS_RC=3 run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && grep -q "LOCAL-GATE NOT POSTED" <<<"$out" && ok "a failed post leaves the merge (exit 0) but says LOCAL-GATE NOT POSTED" || bad "postfail [$rc $out]"

MERGE_SHA=notasha run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && ! posted && grep -q "LOCAL-GATE NOT POSTED" <<<"$out" && ok "an unreadable merge sha posts nothing (never on the wrong commit) and says so" || bad "badsha [$rc $out]"

# ── xreview #496 r1 ──────────────────────────────────────────────────────────────────────────────────────────────
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
gated && bad "the gated shortcut ran the gate [$out]" || ok "the gated shortcut does not run the gate (control for the moved-head case)"

TREE_M=6666666666666666666666666666666666666666 run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && ! posted && grep -q "LOCAL-GATE NOT POSTED: the merged tree" <<<"$out" \
  && ok "r1 #1: a merge whose tree is not the gated head's tree (the base moved) posts nothing and says so" \
  || bad "tree [$rc $out]"

TREE_M="" TREE_H="" run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && ! posted && grep -q "LOCAL-GATE NOT POSTED" <<<"$out" \
  && ok "r1 #1: two unreadable trees are not equal trees (an empty answer never matches another)" || bad "emptytree [$rc $out]"

MERGED=false run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 3 ] && ! posted && ! grep -q "^MERGED" <<<"$out" && grep -q "NOT MERGED" <<<"$out" \
  && ok "r1 #2: merged:false in a successful HTTP answer is NOT MERGED, exit 3, nothing posted" || bad "mergedfalse [$rc $out]"

for args in "--gate-rc 1 --gate-rc 0" "--gate-rc 0 --gate-rc 0"; do
  # shellcheck disable=SC2086  # the flag pairs split on purpose
  run --gated-sha "$HEAD" $args --suite "make test" o/r 7
  [ "$rc" = 2 ] && ! merged && ok "r1 #3: a repeated --gate-rc ($args) is a usage error" || bad "duprc [$args $rc]"
done
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" --suite "x" o/r 7
[ "$rc" = 2 ] && ! merged && ok "r1 #3: a repeated --suite is a usage error" || bad "dupsuite [$rc]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" --ran-on a --ran-on b o/r 7
[ "$rc" = 2 ] && ! merged && ok "r1 #3: a repeated --ran-on is a usage error" || bad "dupran [$rc]"
run --gated-sha "$HEAD" --gate-rc 1 o/r 7
[ "$rc" = 2 ] && ! merged && grep -q "is not a pass" <<<"$out" && ok "r1 #3: a non-zero --gate-rc is refused where it is read" || bad "rc1-early [$rc $out]"

for s in "   " "$(printf '\t')"; do
  run --gated-sha "$HEAD" --gate-rc 0 --suite "$s" o/r 7
  [ "$rc" = 2 ] && ! merged && ok "r1 #4: a whitespace-only suite is refused" || bad "ws [$rc]"
done

weird="make test \$(touch $t/pwned) \`touch $t/pwned2\` \"q\""
LGS_RC=3 run --gated-sha "$HEAD" --gate-rc 0 --suite "$weird" o/r 7
cmd=$(grep -o 'post it by hand: .*' <<<"$out" | sed 's/^post it by hand: //')
want=$(printf '%s\n' o/r "$MERGE40" success "$weird" 0 "https://github.com/o/r/pull/7")
rm -f "$t/lgs-args"; bash -c "$cmd" >/dev/null 2>&1 || true
[ -n "$cmd" ] && [ "$(cat "$t/lgs-args" 2>/dev/null)" = "$want" ] && [ ! -e "$t/pwned" ] && [ ! -e "$t/pwned2" ] \
  && ok "r1 #5: the by-hand line is shell-quoted (runs as the exact argv, executes nothing) and carries the PR url" \
  || bad "recover [cmd=$cmd args=$(tr '\n' '|' < "$t/lgs-args" 2>/dev/null)]"

MERGE_SHA="" run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && ! posted && grep -q "LOCAL-GATE NOT POSTED" <<<"$out" && grep -q "merge_commit_sha" <<<"$out" \
  && ok "r1 #5: a merge answer without a sha names how to recover (the PR's merge_commit_sha, its tree, then the post)" \
  || bad "nosha [$rc $out]"

grep -- "-X PUT" "$t/calls" | grep -q "'\[.merged, (.message // \"\"), (.sha // \"\")\] | @tsv'\|\[.merged, (.message // \"\"), (.sha // \"\")\] | @tsv" \
  && ok "r1 #6: the merge request itself asks for .merged and .sha" || bad "jq [$(grep -- "-X PUT" "$t/calls")]"

[ "$fails" = 0 ] && echo "pr-merge-local-gate: all ok" || echo "pr-merge-local-gate: $fails FAILED"
exit "$fails"
