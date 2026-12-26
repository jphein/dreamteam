#!/usr/bin/env bash
# Tests for pr-merge.sh --delete-branch with stacked PRs (2026-12-24 07:5x, mempalace#804): deleting a merged PR's head
# branch CLOSES every open PR based on it, and a closed PR whose head is then force-pushed (the rebase it needs) can
# never be reopened. So before the branch goes, each open PR based on it is moved to the merged PR's base; when that
# list cannot be read or one move fails, the branch is KEPT and the run says why. A fake `gh` serves everything; no
# network, nothing is merged, moved or deleted for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmrt.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
# STACKED: the numbers the open-PR list (base = br) answers, one per line; LIST_RC: that read's exit; PATCH_FAIL: a
# number whose move is refused; PATCH_BASE: the base the move answers (default: the one asked for).
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/compare/main...$HEAD"*) echo src/app.py ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf 'sen-stamp: %s' "$HEAD" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tPull Request successfully merged\t%s\n' 9999999999999999999999999999999999999999 ;;
  *"/pulls?"*"state=open"*"base=br"*)
    [ "${LIST_RC-0}" = 0 ] || { echo "gh: Server Error (HTTP 502)" >&2; exit "${LIST_RC}"; }
    printf '%s' "${STACKED-}" ;;
  *"-X PATCH"*"/pulls/"*)
    a="$*"; n=${a##*/pulls/}; n=${n%% *}   # one string first: ${*##…} would strip each argument apart
    [ "$n" = "${PATCH_FAIL-}" ] && { echo "gh: Validation Failed (HTTP 422)" >&2; exit 1; }
    echo "${PATCH_BASE-main}" ;;
  *"-X DELETE"*"/git/refs/heads/br"*) : ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;;
  *"/commits/main"*) echo 8888888888888888888888888888888888888888 ;;
esac
FAKE
chmod +x "$t/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
export T="$t" HEAD DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate"
run(){ : > "$t/calls"; out=$(bash "$M" "$@" 2>&1); rc=$?; }
deleted(){ grep -q -- "-X DELETE.*/git/refs/heads/br" "$t/calls"; }
moved(){ grep -q -- "-X PATCH.*/pulls/$1 .*base=main" "$t/calls"; }
before(){ # $1 before $2 in the call log (line numbers)
  a=$(grep -n -- "$1" "$t/calls" | head -n1 | cut -d: -f1); b=$(grep -n -- "$2" "$t/calls" | head -n1 | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }

STACKED=$'804\n' run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && moved 804 && deleted && before "-X PATCH.*/pulls/804" "-X DELETE" \
  && grep -q "moved #804 from br to main" <<<"$out" \
  && ok "an open PR based on the merged branch is moved to main BEFORE the branch is deleted" || bad "stacked [$rc $out]"

STACKED=$'804\n805\n' run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && moved 804 && moved 805 && deleted && ok "every stacked PR is moved" || bad "two [$rc $out]"

STACKED="" run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && deleted && ! grep -q -- "-X PATCH" "$t/calls" && ok "with no stacked PR the branch is deleted as before" || bad "none [$rc $out]"

STACKED=$'804\n' LIST_RC=1 run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && ! deleted && grep -q "KEPT branch br" <<<"$out" \
  && ok "an unreadable list of stacked PRs keeps the branch (the merge stands, exit 0) and says so" || bad "listfail [$rc $out]"

STACKED=$'804\n805\n' PATCH_FAIL=804 run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && ! deleted && grep -q "KEPT branch br" <<<"$out" && grep -q "#804" <<<"$out" \
  && ok "a refused move keeps the branch and names the PR" || bad "patchfail [$rc $out]"

STACKED=$'804\n' PATCH_BASE=br run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && ! deleted && grep -q "KEPT branch br" <<<"$out" \
  && ok "a move whose answer does not name the new base counts as refused" || bad "patchbase [$rc $out]"

STACKED=$'not-a-number\n' run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && ! deleted && ! grep -q -- "-X PATCH" "$t/calls" && grep -q "KEPT branch br" <<<"$out" \
  && ok "a list entry that is not a PR number keeps the branch and moves nothing" || bad "nan [$rc $out]"

STACKED=$'804\n' run --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && ! deleted && ! grep -q -- "-X PATCH" "$t/calls" && ! grep -q "/pulls?" "$t/calls" \
  && ok "without --delete-branch nothing is listed, moved or deleted" || bad "nodelete [$rc $out]"

STACKED=$'804\n' run --dry-run --delete-branch --gated-sha "$HEAD" o/r 7
[ "$rc" = 0 ] && ! deleted && ! grep -q -- "-X PATCH" "$t/calls" && grep -q "would move the open PRs based on br to main" <<<"$out" \
  && ok "--dry-run moves nothing and says it would" || bad "dry [$rc $out]"

[ "$fails" -eq 0 ] && echo "all pr-merge retarget tests passed" || { echo "$fails failed"; exit 1; }
