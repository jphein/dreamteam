#!/usr/bin/env bash
# Tests for the Sen-stamp gate in scripts/pr-merge.sh (friction row 0caf645; Sen 2026-12-15 16:00: infra, security, vault
# and CI changes merge ONLY on a Sen stamp at the head). A fake `gh` serves the PR, its files and its comments; the real
# gate script is replaced by `true` so only the stamp logic is in question. No network, nothing is merged for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prm.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/pulls/7/files"*) [ "${FILES_FAIL-}" = 1 ] && exit 1; cat "$T/files" ;;
  *"/issues/7/comments"*) [ "${COMMENTS_FAIL-}" = 1 ] && exit 1; cat "$T/comments" ;;
  *"-X PUT"*"/pulls/7/merge"*) echo MERGESHA ;;
  *"/pulls/7"*) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;;
  *"/commits/main"*) echo 1111111111 ;;
esac
FAKE
chmod +x "$t/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
export T="$t" HEAD DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate"
run(){ : > "$t/calls"; out=$(bash "$M" o/r 7 2>&1); rc=$?; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }

printf 'src/app.py\ndocs/README.md\n' > "$t/files"; : > "$t/comments"
run; [ "$rc" = 0 ] && merged && ok "ordinary code merges with no stamp" || bad "ordinary [$rc $out]"

for p in systemd/system/x.conf scripts/vault-rename-item.sh hooks/guard.sh .github/workflows/ci.yml deploy/Caddyfile infra/main.tf etc/foo.service etc/foo.timer sudoers.d/x scripts/host/io-shield-install .claude/settings.json; do
  printf 'src/app.py\n%s\n' "$p" > "$t/files"; : > "$t/comments"; run
  [ "$rc" = 4 ] && ! merged && grep -q "no Sen stamp" <<<"$out" && ok "refused without a stamp: $p" || bad "sensitive $p [$rc]"
done

printf 'scripts/vault-x.sh\n' > "$t/files"
printf 'ruling\nsen-stamp: abc1234\n' > "$t/comments"; run
[ "$rc" = 0 ] && merged && grep -q "stamp gate: sen-stamp at abc1234d" <<<"$out" && ok "a stamp line with a prefix of the head passes" || bad "stamped [$rc $out]"
printf 'sen-stamp: ABC1234DEF5678\n' > "$t/comments"; run; [ "$rc" = 0 ] && ok "upper-case sha is accepted" || bad "upper [$rc]"
printf 'sen-stamp: 0000000\n' > "$t/comments"; run; [ "$rc" = 4 ] && ! merged && ok "a stamp at ANOTHER head (a push voided it) is refused" || bad "oldhead [$rc]"
printf 'sen-stamp: abc123\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a sha shorter than 7 is refused" || bad "short [$rc]"
printf 'I said sen-stamp: abc1234 earlier\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "the stamp must be its own line, not prose" || bad "prose [$rc]"
printf '> sen-stamp: abc1234\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a quoted stamp line is refused" || bad "quoted [$rc]"
printf 'scripts/vault-x.sh\n' > "$t/files"; printf 'sen-stamp: abc1234\n' > "$t/comments"; FILES_FAIL=1 run
[ "$rc" = 3 ] && ! merged && ok "an unreadable file list fails closed (exit 3)" || bad "filesfail [$rc]"
COMMENTS_FAIL=1 run; [ "$rc" = 3 ] && ! merged && ok "unreadable comments fail closed (exit 3)" || bad "commentsfail [$rc]"
printf 'src/app.py\n' > "$t/files"; : > "$t/comments"; COMMENTS_FAIL=1 run; [ "$rc" = 0 ] && ok "comments are not read for an ordinary PR" || bad "ordinary-comments [$rc]"

[ "$fails" = 0 ] && echo "pr-merge-stamp: all ok" || echo "pr-merge-stamp: $fails FAILED"
exit "$fails"
