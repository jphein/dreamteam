#!/usr/bin/env bash
# Tests for pr-merge.sh when the PR's file list cannot be read (friction L844, Flow c55f3ece): the refusal (exit 3, fail
# closed) now carries the first line of gh's own stderr, so "rate limit" and "not found" no longer look the same. A stub
# `gh` first on PATH serves the PR and fails the file-list call with a known stderr. No network, nothing is merged.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmfe.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
export DREAMTEAM_LEDGER_ROOT="$t/no-ledger-root"   # the merge ledger never reaches a real ~/Projects tree (dt#861 r1 N2)
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
mkdir -p "$t/bin"
cat > "$t/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/compare/"*|*"/pulls/7/files"*)
    if [ "${LIST_FAIL-1}" = 1 ]; then printf '%b' "${LIST_ERR-}" >&2; exit 1; fi
    cat "$T/files" ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf '%s' "$SS" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tmerged\t9999999999999999999999999999999999999999\n' ;;
  *"--jq .changed_files"*) echo "${CHANGED-2}" ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;   # the row the script's own jq asks for
  *"/commits/main"*) echo 1111111111 ;;
esac
FAKE
chmod +x "$t/bin/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
printf 'src/app.py\ndocs/README.md\n' > "$t/files"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD")
export T="$t" HEAD SS DREAMTEAM_PR_GATE="$t/gate" PATH="$t/bin:$PATH"
unset DREAMTEAM_GH
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
run(){ : > "$t/calls"; out=$(timeout -k 5 "$LIM" bash "$M" o/r 7 2>&1); rc=$?; spun; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }

ERR1='gh: API rate limit exceeded for user ID 1. (HTTP 403)'
export LIST_ERR="$ERR1\nSECOND-LINE-MARKER\n"
CHANGED=2 run
[ "$rc" = 3 ] && ! merged && grep -q "NOT MERGED: cannot read" <<<"$out" && grep -qF "$ERR1" <<<"$out" && ! grep -q SECOND-LINE-MARKER <<<"$out" \
  && ok "up to 300 files: exit 3, fail closed, the refusal names gh's first stderr line and only that line" || bad "compare path [$rc $out]"
CHANGED=400 run
[ "$rc" = 3 ] && ! merged && grep -q "NOT MERGED: cannot read the file list" <<<"$out" && grep -qF "$ERR1" <<<"$out" && ! grep -q SECOND-LINE-MARKER <<<"$out" \
  && ok "over 300 files: exit 3, fail closed, the refusal names gh's first stderr line and only that line" || bad "paginated path [$rc $out]"

export LIST_ERR=""
CHANGED=2 run
[ "$rc" = 3 ] && ! merged && grep -q "NOT MERGED: cannot read" <<<"$out" && ! grep -qE ': *$' <<<"$out" \
  && ok "an empty stderr still refuses (exit 3) with no dangling colon" || bad "empty stderr [$rc $out]"

export LIST_ERR="gh: $(printf 'x%.0s' $(seq 1 600))\n"
CHANGED=2 run
[ "$rc" = 3 ] && grep -q 'gh: xxxxxxxx' <<<"$out" && [ "$(grep -c 'NOT MERGED: cannot read' <<<"$out")" = 1 ] && [ "$(grep 'NOT MERGED: cannot read' <<<"$out" | wc -c)" -lt 520 ] \
  && ok "a long stderr line is cut, the refusal stays one short line" || bad "long stderr [$rc $(wc -c <<<"$out")]"

export LIST_ERR=$'gh: bad\rtail-after-cr\n'
CHANGED=2 run
[ "$rc" = 3 ] && grep -q 'gh: bad' <<<"$out" && ! grep -q $'\r' <<<"$out" \
  && ok "a carriage return in gh's line cannot rewrite the refusal on a terminal" || bad "cr [$rc $(printf '%s' "$out" | od -c | head -n 3)]"

# control: the list reads fine, the same harness merges (so the cases above refuse for the file list and nothing else)
LIST_FAIL=0 CHANGED=2 run
[ "$rc" = 0 ] && merged && ok "control: a readable file list merges" || bad "control [$rc $out]"

[ "$fails" = 0 ] && echo "pr-merge-filelist-error: all ok" || echo "pr-merge-filelist-error: $fails FAILED"
exit "$fails"
