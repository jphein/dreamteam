#!/usr/bin/env bash
# Tests for the closing-keyword gate in scripts/pr-merge.sh (Flow b4fe66c2; friction 515e646: a squash whose body said
# "It closes #115's listed residuals" closed an open PR unmerged). A fake `gh` serves the PR, its commits and the numbers
# named; the script's own --jq programs run over real-shaped JSON with the real jq. No network, nothing is merged.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmck.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
# numbers: 115 and 116 are OPEN pull requests, 90 a closed one, 236 an issue (404 on pulls), 50 cannot be read
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
case "$*" in
  *"/compare/main...$HEAD"*) echo src/app.py ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf 'sen-stamp: %s' "$HEAD" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tok\t\n' ;;
  *"/pulls/7/commits"*) [ "${COMMITS_FAIL-}" = 1 ] && exit 1; jq -r "$q" "$T/commits.json" ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/115 "*|*"/pulls/116 "*) echo open ;;
  *"/pulls/90 "*) echo closed ;;
  *"/pulls/236 "*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  *"/pulls/50 "*) echo "gh: Server Error (HTTP 502)" >&2; exit 1 ;;
  *"/pulls/7 "*".body"*) [ "${TEXT_FAIL-}" = 1 ] && exit 1; jq -r "$q" "$T/pr.json" ;;
  *"/pulls/7 "*) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;;
  *"/commits/main"*) echo 1111111111 ;;
  *) echo "fake: unexpected call $*" >&2; exit 9 ;;
esac
FAKE
chmod +x "$t/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
export T="$t" HEAD DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate"
pr(){ jq -n --arg t "$1" --arg b "$2" '{title: $t, body: $b}' > "$t/pr.json"; }
commits(){ jq -n '[$ARGS.positional[] | {commit: {message: .}}]' --args "$@" > "$t/commits.json"; }
run(){ : > "$t/calls"; out=$(bash "$M" "$@" o/r 7 2>&1); rc=$?; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }
refused(){ [ "$rc" = 3 ] && ! merged && grep -q "closes an open pull request.*#$1\b" <<<"$out" && grep -q -- "--allow-close $1" <<<"$out"; }
clean(){ [ "$rc" = 0 ] && merged; }
commits "a change"

pr "fix(x): y" "It closes #115's listed residuals"; run; refused 115 && ok "a body like 118's naming an open PR is refused, nothing merged" || bad "open [$rc $out]"
grep -q "closes #115" <<<"$out" && ok "the refusal quotes the phrase" || bad "phrase [$out]"
pr "fix(x): y" "Fixes #236"; run; clean && ok "the same on an issue merges (the normal use)" || bad "issue [$rc $out]"
pr "fix(x): y" "It closes #115's listed residuals"; run --allow-close 115; clean && ok "--allow-close 115 merges" || bad "allow [$rc $out]"
pr "t" "closes #115 and fixes #116"; run --allow-close 115; refused 116 && ok "--allow-close covers only the number it names" || bad "allow-one [$rc $out]"
run --allow-close 115 --allow-close 116; clean && ok "--allow-close may be given twice" || bad "allow-two [$rc $out]"
for w in close closes closed fix fixes fixed resolve resolves resolved CLOSES Fixed; do
  pr "t" "$w #115"; run; refused 115 || { bad "keyword $w [$rc $out]"; continue; }; ok "keyword $w"
done
for body in "Closes: #115" "closes:#115" "**Closes** #115" "Closes o/r#115" "closes O/R#115" "resolves GH-115" \
    "fixes https://github.com/o/r/pull/115" $'it closes\n#115' "(fixes #115)" "auto-closes #115"; do
  pr "t" "$body"; run; refused 115 && ok "form: ${body//$'\n'/ / }" || bad "form ${body//$'\n'/ / } [$rc $out]"
done
for body in "closes other/repo#115" "see #115" "prefix #115" "disclosed #115" "closes the gap in #115" "closes#115" "closes #90" "closes #7"; do
  pr "t" "$body"; run; clean && ok "merges: $body" || bad "false refusal: $body [$rc $out]"
done
pr "closes #115" ""; run; refused 115 && ok "the title is read (it is the squash message's first line)" || bad "title [$rc $out]"
pr "t" ""; commits "a change" $'second\n\nCloses #115'; run; refused 115 && ok "a commit message is read (it goes into the squash message)" || bad "commit [$rc $out]"
run --method merge; refused 115 && ok "--method merge reads the commit messages too" || bad "merge-method [$rc $out]"
commits "a change"
pr "t" "closes #115"; run --dry-run; [ "$rc" = 3 ] && ! grep -q "would merge" <<<"$out" && ok "a dry run says it would be refused" || bad "dry [$rc $out]"
pr "t" "closes #50"; run; [ "$rc" = 3 ] && ! merged && ok "a number that cannot be read refuses (fails closed)" || bad "unreadable [$rc $out]"
pr "t" "b"; TEXT_FAIL=1 run; [ "$rc" = 3 ] && ! merged && ok "an unreadable title and body refuses" || bad "text-fail [$rc $out]"
COMMITS_FAIL=1 run; [ "$rc" = 3 ] && ! merged && ok "unreadable commits refuse" || bad "commits-fail [$rc $out]"
jq -n '[range(250) | {commit: {message: "c"}}]' > "$t/commits.json"; run; [ "$rc" = 3 ] && ! merged && ok "250 commits (the API's cap) refuses: not all can be read" || bad "cap [$rc $out]"
commits "a change"
run --allow-close x; [ "$rc" = 2 ] && ! merged && ok "a non-numeric --allow-close is a usage error" || bad "allow-nan [$rc]"
run --allow-close; [ "$rc" = 2 ] && ! merged && ok "--allow-close without a number is a usage error" || bad "allow-bare [$rc]"

echo "test-pr-merge-closing: $fails failed"
[ "$fails" -eq 0 ]
