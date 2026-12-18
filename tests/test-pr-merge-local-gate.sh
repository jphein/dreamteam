#!/usr/bin/env bash
# Tests for pr-merge.sh --gate-rc/--suite/--ran-on (Sen 2026-12-18 13:2x, Flow c417a47f): after a merge whose head the
# caller gated locally (--gated-sha), the merge commit it creates gets a "local-gate" commit status, so a repo without
# Actions still carries a gate line on its default branch for CHECK ci-master to read. A fake `gh` serves the PR and the
# merge; a fake local-gate-status.sh records its argv. No network, nothing is merged or posted for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmlg.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
MERGE40=9999999999999999999999999999999999999999
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/compare/main...$HEAD"*) cat "$T/files" ;;
  *"/issues/7/comments"*) exit 0 ;;
  *"-X PUT"*"/pulls/7/merge"*) echo "${MERGE_SHA-$MERGE40}" ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;;
  *"/commits/main"*) echo 8888888888888888888888888888888888888888 ;;   # NOT the merge answer: a concurrent merge moved the branch
esac
FAKE
cat > "$t/lgs" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$T/lgs-args"; echo called >> "$T/lgs-calls"
exit "${LGS_RC-0}"
FAKE
chmod +x "$t/gh" "$t/lgs"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
printf 'src/app.py\n' > "$t/files"
export T="$t" HEAD MERGE40 DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs"
run(){ : > "$t/calls"; rm -f "$t/lgs-args" "$t/lgs-calls"; out=$(bash "$M" "$@" 2>&1); rc=$?; }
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

run --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && merged && ! posted && ok "without --gate-rc/--suite nothing is posted (old behaviour)" || bad "plain [$rc]"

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
[ "$rc" = 0 ] && merged && ! posted && grep -q "local-gate: not posted" <<<"$out" \
  && ok "a head that moved since the local gate re-gates, merges, and posts NO local-gate (that gate was of another sha)" || bad "moved [$rc $out]"

run --dry-run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && ! merged && ! posted && grep -q "DRY RUN: would post local-gate success" <<<"$out" && ok "--dry-run posts nothing and says it would" || bad "dry [$rc $out]"

LGS_RC=3 run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && grep -q "LOCAL-GATE NOT POSTED" <<<"$out" && ok "a failed post leaves the merge (exit 0) but says LOCAL-GATE NOT POSTED" || bad "postfail [$rc $out]"

MERGE_SHA=notasha run --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7
[ "$rc" = 0 ] && merged && ! posted && grep -q "LOCAL-GATE NOT POSTED" <<<"$out" && ok "an unreadable merge sha posts nothing (never on the wrong commit) and says so" || bad "badsha [$rc $out]"

grep -q -- "--jq .sha" "$t/calls" && ok "the merge commit sha comes from the merge API's answer" || bad "jq-sha"

[ "$fails" = 0 ] && echo "pr-merge-local-gate: all ok" || echo "pr-merge-local-gate: $fails FAILED"
exit "$fails"
