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
  *"/compare/main...$HEAD"*) [ "${FILES_FAIL-}" = 1 ] && exit 1; cat "$T/files" ;;   # the diff of THAT head, by sha
  *"/issues/7/comments"*) [ "${COMMENTS_FAIL-}" = 1 ] && exit 1
    # one base64 line per comment; comments in the fixture are separated by a line of ----
    [ -s "$T/comments" ] && awk -v RS='\n----\n' '{ printf "%s", $0 | "base64 -w0"; close("base64 -w0"); print "" }' "$T/comments"; exit 0 ;;
  *"-X PUT"*"/pulls/7/merge"*) echo true ;;   # the --jq .merged answer of a merged PR
  *"--jq .changed_files"*) echo "${CHANGED-2}" ;;
  *"--jq .head.sha"*) echo "${HEAD2-$HEAD}" ;;
  *"/pulls/7/files"*) [ "${FILES_FAIL-}" = 1 ] && exit 1; cat "$T/files" ;;   # the big-PR path (over 300 files)
  *"/pulls/7"*) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;;
  *"/commits/main"*) echo 1111111111 ;;
esac
FAKE
chmod +x "$t/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
export T="$t" HEAD DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate"
run(){ : > "$t/calls"; out=$(bash "$M" "${REPO-o/r}" 7 2>&1); rc=$?; }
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

for p in .env .env.production .github/actions/x/action.yml scripts/vault.py; do
  printf 'src/app.py\n%s\n' "$p" > "$t/files"; : > "$t/comments"; run
  [ "$rc" = 4 ] && ok "refused without a stamp (xreview #457 r1): $p" || bad "sensitive2 $p [$rc]"
done
printf 'src/app.py\nsystemd/old.service\n' > "$t/files"; : > "$t/comments"; run   # a rename lists the OLD path as its own line
[ "$rc" = 4 ] && ok "a rename away from a sensitive path is seen by its old name" || bad "rename [$rc]"
printf 'src/app.py\n' > "$t/files"; CHANGED=3001 run; [ "$rc" = 3 ] && ! merged && ok "more than 3000 changed files: the list cannot be complete, exit 3" || bad "toomany [$rc]"
CHANGED=abc run; [ "$rc" = 3 ] && ok "a non-numeric changed_files fails closed" || bad "nan [$rc]"
printf 'scripts/vault-x.sh\n' > "$t/files"; printf '```\nsen-stamp: abc1234\n```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "a stamp line inside a code fence is refused" || bad "fence [$rc]"
printf 'sen-stamp: abc1234\n' > "$t/comments"; run
grep -q 'author_association' "$t/calls" && grep -q 'previous_filename' "$t/calls" && grep -q 'sha=abc1234def5678' "$t/calls" && ok "files include previous_filename, comments are filtered to OWNER/MEMBER/COLLABORATOR and the merge is pinned to the checked head" || bad "author-or-pin [$(grep -c . "$t/calls")]"

printf 'scripts/vault-x.sh\n' > "$t/files"
printf '~~~\nsen-stamp: abc1234\n~~~\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a stamp inside a ~~~ fence is refused (xreview #457 r2)" || bad "tilde [$rc]"
printf '````\n```\nsen-stamp: abc1234\n```\n````\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a stamp inside a longer fence holding a shorter one is refused" || bad "nested [$rc]"
printf '```\nunclosed fence\n----\n```\nsen-stamp: abc1234\n```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "an unmatched opening fence in one comment does not shift the next comment's fences (a stamp inside the second one's fence is refused)" || bad "leak [$rc]"
printf '```\nunclosed fence in the first comment\n----\nsen-stamp: abc1234\n' > "$t/comments"; run
[ "$rc" = 0 ] && ok "a legitimate stamp in a later comment still counts after an unclosed fence in an earlier one" || bad "leak2 [$rc]"
for p in scripts/pr-merge.sh scripts/pr-gate.sh scripts/cascade.sh tests/test-pr-merge-stamp.sh; do
  printf 'src/app.py\n%s\n' "$p" > "$t/files"; : > "$t/comments"; run
  [ "$rc" = 4 ] && ok "the enforcement itself needs a stamp: $p" || bad "self $p [$rc]"
done
printf 'src/app.py\nsystemd/x.service\n' > "$t/files"; : > "$t/comments"; CHANGED=301 run
[ "$rc" = 4 ] && grep -q '/pulls/7/files' "$t/calls" && ok "over 300 files the complete PR file list is used and a sensitive path still needs a stamp (xreview #457 r3)" || bad "big-sensitive [$rc]"
printf 'src/app.py\n' > "$t/files"; CHANGED=301 run; [ "$rc" = 0 ] && ok "an ordinary PR over 300 files merges" || bad "big-ordinary [$rc]"
CHANGED=301 HEAD2=ffffffffffffffffffffffffffffffffffffffff run; [ "$rc" = 3 ] && ! merged && ok "over 300 files, a head that moved during the read fails closed" || bad "big-moved [$rc]"
printf 'scripts/vault-x.sh\n' > "$t/files"; printf -- '- Example:\n\n    ```\n    sen-stamp: abc1234\n    ```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "a stamp inside an indented fence (a list item) is refused (xreview #457 r3)" || bad "indented-fence [$rc]"
printf 'src/app.py\n' > "$t/files"; : > "$t/comments"; run
grep -q 'compare/main...abc1234def5678' "$t/calls" && ok "the file list is read by the head SHA (compare), not the PR's current head" || bad "compare-by-sha"

# friction row 68c073a: a gate that says NO CHECKS (exit 4, a repo without CI) must tell the caller the way through
printf '#!/bin/sh\nexit 4\n' > "$t/gate4"; chmod +x "$t/gate4"
printf 'src/app.py\n' > "$t/files"; : > "$t/comments"
DREAMTEAM_PR_GATE="$t/gate4" run
[ "$rc" = 1 ] && ! merged && grep -q -- "--gated-sha $HEAD" <<<"$out" && ok "NO CHECKS refusal names --gated-sha and the head" || bad "gated-sha hint [$rc $out]"
printf '#!/bin/sh\nexit 1\n' > "$t/gate1"; chmod +x "$t/gate1"
DREAMTEAM_PR_GATE="$t/gate1" run
[ "$rc" = 1 ] && ! grep -q -- "--gated-sha" <<<"$out" && ok "a red gate (exit 1) gets no gated-sha hint" || bad "red gate hint [$rc $out]"

# Flow 6ea8e0bf (Sen 2026-12-19 20:2x option B, 20:3x go/ only): in jphein/lexicon.realm.watch ONLY, every change under
# go/ needs a stamp; catalog data merges on the lane's own gate (dreamteam memory feedback_catalog_data_prs_merge_on_own_gate),
# and no catalog/ path is a stamp path: the catalog-only cases below pin that.
LEX=jphein/lexicon.realm.watch
for p in go/validate.go go/schema.go go/cmd/lexicon/cmd_validate.go go/cmd/lexicon/cmd_schema.go go/validate_ids_kinds_test.go go/catalog.go go/cmd/lexicon/cmd_list.go go/go.mod; do
  printf 'catalog/projects.yaml\n%s\n' "$p" > "$t/files"; : > "$t/comments"; REPO=$LEX run
  [ "$rc" = 4 ] && ! merged && grep -q "no Sen stamp" <<<"$out" && grep -q -- "$p" <<<"$out" && ok "lexicon: refused without a stamp: $p" || bad "lexicon $p [$rc $out]"
done
printf 'go/validate.go\n' > "$t/files"; : > "$t/comments"
REPO=JPHein/Lexicon.Realm.Watch run; [ "$rc" = 4 ] && ! merged && ok "lexicon: the repo name is matched case-insensitively (GitHub's rule)" || bad "lexicon case [$rc]"
for r in o/r jphein/other jphein/lexicon.realm.watch-fork; do
  REPO=$r run; [ "$rc" = 0 ] && merged && ok "another repo ($r): go/validate.go is not a stamp path there" || bad "other repo $r [$rc $out]"
done
printf 'go/schema.go\n' > "$t/files"; REPO=jphein/other run; [ "$rc" = 0 ] && ok "another repo: go/schema.go merges" || bad "other schema [$rc]"
for f in 'catalog/projects.yaml' 'catalog/projects.yaml\ncatalog/hosts.yaml\ncatalog/accounts.yaml'; do
  printf "$f\n" > "$t/files"; : > "$t/comments"; COMMENTS_FAIL=1 REPO=$LEX run
  [ "$rc" = 0 ] && merged && ok "lexicon: a catalog data-only PR merges on the lane's own gate ($(printf "$f" | tr '\n' ' '))" || bad "lexicon catalog [$rc $out]"
done
printf 'README.md\ndocs/go/notes.md\njs/go/x.go\n' > "$t/files"; : > "$t/comments"; COMMENTS_FAIL=1 REPO=$LEX run
[ "$rc" = 0 ] && merged && ok "lexicon: paths outside go/ merge (go/ is anchored at the repo root)" || bad "lexicon outside go [$rc $out]"
printf 'go/validate.go\n' > "$t/files"; printf 'sen-stamp: abc1234\n' > "$t/comments"; REPO=$LEX run
[ "$rc" = 0 ] && merged && ok "lexicon: a validator change with a stamp at the head merges" || bad "lexicon stamped [$rc]"

[ "$fails" = 0 ] && echo "pr-merge-stamp: all ok" || echo "pr-merge-stamp: $fails FAILED"
exit "$fails"
