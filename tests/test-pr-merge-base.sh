#!/usr/bin/env bash
# Tests for pr-merge.sh's base-branch check (friction L851, Flow 83089b1a): a PR whose base is not the repo's default
# branch is refused (exit 22) unless --allow-base REF names that base. Stacked PRs had been squashed into a side branch
# and looked merged. A fake `gh` serves the PR (its base and the repo default), the stamp and the merge. No network.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmb.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
export DREAMTEAM_LEDGER_ROOT="$t/no-ledger-root"   # the merge ledger never reaches a real ~/Projects tree (dt#861 r1 N2)
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/compare/"*) printf 'src/app.py\n' ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf '%s' "$SS" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tmerged\t9999999999999999999999999999999999999999\n' ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in
      *default_branch*) printf 'title\t7\tbr\t%s\t%s\t%s\n' "$BASE" "$HEAD" "${DEFAULT-main}" ;;
      *) printf 'title\t7\tbr\t%s\t%s\n' "$BASE" "$HEAD" ;; esac ;;
  *"/commits/"*) echo 1111111111 ;;
esac
FAKE
chmod +x "$t/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD")
export T="$t" HEAD SS DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate"
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
run(){ : > "$t/calls"; out=$(timeout -k 5 "$LIM" bash "$M" "$@" o/r 7 2>&1); rc=$?; spun; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }

BASE=main run
[ "$rc" = 0 ] && merged && ok "base == the default branch merges (the control)" || bad "main [$rc $out]"
BASE=side run
[ "$rc" = 22 ] && ! merged && grep -q "side" <<<"$out" && grep -q "main" <<<"$out" && grep -q -- "--allow-base" <<<"$out" \
  && ok "base side, default main: refused with exit 22, nothing merged, the message names both and the flag" || bad "side [$rc $out]"
BASE=side run --dry-run
[ "$rc" = 22 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "a dry run refuses the side base too" || bad "side dry [$rc $out]"
BASE=side run --allow-base side
[ "$rc" = 0 ] && merged && ok "base side with --allow-base side merges" || bad "allowed [$rc $out]"
BASE=side run --allow-base other
[ "$rc" = 22 ] && ! merged && ok "--allow-base naming another branch does not let side through" || bad "other [$rc $out]"
BASE=main run --allow-base side
[ "$rc" = 0 ] && merged && ok "--allow-base is harmless when the base is the default" || bad "main+allow [$rc $out]"
BASE=sidebranch run --allow-base side
[ "$rc" = 22 ] && ! merged && ok "--allow-base matches the whole name, not a prefix" || bad "prefix [$rc $out]"
BASE=side DEFAULT= run --allow-base side
[ "$rc" = 3 ] && ! merged && ok "an unreadable default branch fails closed (exit 3), even with --allow-base" || bad "no default [$rc $out]"
BASE=side run --allow-base
[ "$rc" = 2 ] && ok "--allow-base with no value is a usage error" || bad "noval [$rc]"
BASE=side run --allow-base side --allow-base side
[ "$rc" = 2 ] && ok "--allow-base twice is a usage error" || bad "twice [$rc]"
BASE=side run --allow-base --dry-run
[ "$rc" = 2 ] && ok "--allow-base never eats the next flag" || bad "eats [$rc]"
BASE=main run --allow-base 'bad ref'
[ "$rc" = 2 ] && ok "--allow-base takes a branch name only" || bad "badref [$rc]"

[ "$fails" = 0 ] && echo "pr-merge-base: all ok" || echo "pr-merge-base: $fails FAILED"
exit "$fails"
