#!/usr/bin/env bash
# Tests for the Sen-stamp gate in scripts/pr-merge.sh (friction row 0caf645; Sen 2026-12-15 16:00: infra, security, vault
# and CI changes merge ONLY on a Sen stamp at the head; Flow 696adf23, Sen 2026-12-23 12:4x: EVERY merge through the
# script needs one, --gated-sha included). A fake `gh` serves the PR, its files and its comments; the real gate script is
# replaced by `true` so only the stamp logic is in question. No network, nothing is merged for real.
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
  *"/compare/main...$HEAD"*) [ "${FILES_FAIL-}" = 1 ] && exit 1
    # COMPARE_PAGES: serve real compare pages and run the script's own --jq program over them, as gh does per page.
    # --paginate on compare pages the COMMITS; a later page carries no .files (eyeplus#7, 163 commits, 2026-12-21).
    q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
    if [ -n "${COMPARE_PAGES-}" ]; then
      case "$*" in *--paginate*) echo "compare must not be paginated (it pages commits)" >&2; exit 1 ;; esac
      jq -r "$q" "$T/page.1.json" || exit 1; exit 0   # the script's own filter over a real-shaped answer
    fi
    cat "$T/files" ;;   # the diff of THAT head, by sha (the stamp cases: the filter is not exercised here)
  *"/issues/7/comments"*)
    # The comments as GitHub serves them: JSON pages of {author_association, body}, the script's OWN --jq run over each
    # page with the real jq (xreview dt#637 r1 #4), page by page under --paginate (gh applies --jq per page and prints
    # each page's answer as it goes; a page that fails exits 1 after the earlier pages were printed). Without
    # $T/cpage.1.json the plain fixture $T/comments is one page: comments split on a line of ----, all by ${ASSOC-OWNER}.
    # COMMENTS_FROM=N serves $T/later/ from the Nth read on; COMMENTS_FAIL_FROM=N fails the Nth read and later ones.
    n=$(( $(cat "$T/creads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/creads"
    [ "${COMMENTS_FAIL-}" = 1 ] && exit 1
    [ -n "${COMMENTS_FAIL_FROM-}" ] && [ "$n" -ge "$COMMENTS_FAIL_FROM" ] && exit 1
    d="$T"; [ -n "${COMMENTS_FROM-}" ] && [ "$n" -ge "$COMMENTS_FROM" ] && d="$T/later"
    q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
    [ -n "$q" ] || { echo "fake: the comments are read without a --jq filter" >&2; exit 1; }
    if [ ! -f "$d/cpage.1.json" ]; then
      jq -Rs --arg a "${ASSOC-OWNER}" 'if . == "" then [] else split("\n----\n") | map({author_association: $a, body: .}) end' \
        "$d/comments" > "$T/cpage.gen.json" || exit 1
      jq -r "$q" "$T/cpage.gen.json"; exit $?
    fi
    p=1
    while [ -f "$d/cpage.$p.json" ]; do
      [ "${CPAGE_FAIL-0}" = "$p" ] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
      jq -r "$q" "$d/cpage.$p.json" || exit 1
      case "$*" in *--paginate*) ;; *) exit 0 ;; esac   # without --paginate gh reads the first page only
      p=$((p+1))
    done
    exit 0 ;;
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
run(){ : > "$t/calls"; rm -f "$t/creads"; out=$(bash "$M" "$@" o/r 7 2>&1); rc=$?; }
nopages(){ rm -f "$t"/cpage.*.json "$t"/later/cpage.*.json; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }

printf 'src/app.py\ndocs/README.md\n' > "$t/files"; : > "$t/comments"
run; [ "$rc" = 4 ] && ! merged && grep -q "no Sen stamp" <<<"$out" && ok "ordinary code with no stamp is refused too (Flow 696adf23)" || bad "ordinary [$rc $out]"
# Flow 696adf23 (dt#635 12:40): --gated-sha at the head merged with no stamp ('gate skipped: caller already cleared')
run --gated-sha "$HEAD"; [ "$rc" = 4 ] && ! merged && ! grep -q "gate skipped" <<<"$out" && grep -q "no Sen stamp" <<<"$out" \
  && ok "--gated-sha at the head with no stamp is refused, before the gate is skipped" || bad "gated-unstamped [$rc $out]"
run --dry-run --gated-sha "$HEAD"; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" \
  && ok "a dry run with no stamp says it would be refused (exit 4)" || bad "dry-unstamped [$rc $out]"
printf 'sen-stamp: %s\n' "$HEAD" > "$t/comments"
run --gated-sha "$HEAD"; [ "$rc" = 0 ] && merged && grep -q "gate skipped" <<<"$out" \
  && ok "--gated-sha with Sen's stamp (the full sha) at the head merges, the gate skipped" || bad "gated-stamped [$rc $out]"
run; [ "$rc" = 0 ] && merged && ok "ordinary code with a stamp at the head merges through the gate" || bad "ordinary-stamped [$rc $out]"
printf 'sen-stamp: 0000000\n' > "$t/comments"
run --gated-sha "$HEAD"; [ "$rc" = 4 ] && ! merged && ok "--gated-sha with a stamp at ANOTHER sha is refused" || bad "gated-oldstamp [$rc $out]"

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
printf 'src/app.py\n' > "$t/files"; : > "$t/comments"; COMMENTS_FAIL=1 run; [ "$rc" = 3 ] && ! merged && ok "unreadable comments fail closed for an ordinary PR too (exit 3)" || bad "ordinary-comments [$rc]"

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
grep -q 'author_association | IN("OWNER","MEMBER"))' "$t/calls" && ! grep -q 'COLLABORATOR' "$t/calls" && grep -q 'previous_filename' "$t/calls" && grep -q 'sha=abc1234def5678' "$t/calls" && ok "files include previous_filename, comments are filtered to OWNER/MEMBER (Flow 696adf23: a collaborator's line is no stamp) and the merge is pinned to the checked head" || bad "author-or-pin [$(grep -c . "$t/calls")]"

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
printf 'src/app.py\n' > "$t/files"; printf 'sen-stamp: %s\n' "$HEAD" > "$t/comments"; CHANGED=301 run; [ "$rc" = 0 ] && ok "an ordinary PR over 300 files, stamped, merges" || bad "big-ordinary [$rc]"
CHANGED=301 HEAD2=ffffffffffffffffffffffffffffffffffffffff run; [ "$rc" = 3 ] && ! merged && ok "over 300 files, a head that moved during the read fails closed" || bad "big-moved [$rc]"
printf 'scripts/vault-x.sh\n' > "$t/files"; printf -- '- Example:\n\n    ```\n    sen-stamp: abc1234\n    ```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "a stamp inside an indented fence (a list item) is refused (xreview #457 r3)" || bad "indented-fence [$rc]"
printf 'src/app.py\n' > "$t/files"; : > "$t/comments"; run
grep -q 'compare/main...abc1234def5678' "$t/calls" && ok "the file list is read by the head SHA (compare), not the PR's current head" || bad "compare-by-sha"

# friction row 68c073a: a gate that says NO CHECKS (exit 4, a repo without CI) must tell the caller the way through
printf '#!/bin/sh\nexit 4\n' > "$t/gate4"; chmod +x "$t/gate4"
printf 'src/app.py\n' > "$t/files"; printf 'sen-stamp: %s\n' "$HEAD" > "$t/comments"   # stamped: the gate is what is tested
DREAMTEAM_PR_GATE="$t/gate4" run
[ "$rc" = 1 ] && ! merged && grep -q -- "--gated-sha $HEAD" <<<"$out" && ok "NO CHECKS refusal names --gated-sha and the head" || bad "gated-sha hint [$rc $out]"
printf '#!/bin/sh\nexit 1\n' > "$t/gate1"; chmod +x "$t/gate1"
DREAMTEAM_PR_GATE="$t/gate1" run
[ "$rc" = 1 ] && ! grep -q -- "--gated-sha" <<<"$out" && ok "a red gate (exit 1) gets no gated-sha hint" || bad "red gate hint [$rc $out]"

# The compare answer, read once and validated by the script's own jq (xreview #585 r1+r2; eyeplus#7: 163 commits, so a
# paginated read hit a page with no .files). The fake refuses --paginate on compare and runs the real filter.
: > "$t/comments"
printf '%s' '{"files":[{"filename":"src/app.py"},{"filename":"scripts/vault-x.sh"}],"commits":[]}' > "$t/page.1.json"
CHANGED=2 COMPARE_PAGES=1 run
[ "$rc" = 4 ] && ! merged && grep -q "vault-x.sh" <<<"$out" && ok "compare answer read once; its sensitive path refuses without a stamp" || bad "compare sensitive [$rc $out]"
printf '%s' '{"files":[{"filename":"src/app.py"}]}' > "$t/page.1.json"; printf 'sen-stamp: %s\n' "$HEAD" > "$t/comments"; CHANGED=1 COMPARE_PAGES=1 run
[ "$rc" = 0 ] && merged && ok "a compare of ordinary code, stamped, merges" || bad "compare ordinary [$rc $out]"
printf '%s' '{"files":[{"filename":"src/x.py","previous_filename":"systemd/old.service"}]}' > "$t/page.1.json"; : > "$t/comments"; CHANGED=1 COMPARE_PAGES=1 run
[ "$rc" = 4 ] && ! merged && ok "a rename away from a sensitive path is seen in the compare answer" || bad "compare rename [$rc $out]"
# every one of these must refuse with exit 3 and no merge call: no file array, a short list, or an unusable entry
for a in '{"commits":[{"sha":"x"}]}' '{"files":null,"commits":[]}' '{}' '{"message":"Server Error"}' \
         '{"files":[{}]}' '{"files":[{"filename":""}]}' '{"files":[{"filename":null}]}' '{"files":["src/app.py"]}' \
         '{"files":[{"filename":"src/app.py","previous_filename":7}]}' '{"files":[{"filename":"src/app.py","previous_filename":""}]}'; do
  printf '%s' "$a" > "$t/page.1.json"; CHANGED=1 COMPARE_PAGES=1 run
  [ "$rc" = 3 ] && ! merged && ok "refuses (exit 3, no merge): $a" || bad "compare shape $a [$rc $out]"
done
printf '%s' '{"files":[{"filename":"src/app.py"}]}' > "$t/page.1.json"; CHANGED=2 COMPARE_PAGES=1 run
[ "$rc" = 3 ] && ! merged && ok "a compare listing fewer files than changed_files refuses (exit 3)" || bad "count mismatch [$rc $out]"
rm -f "$t"/page.*.json

# ── xreview dt#637 r1 ─────────────────────────────────────────────────────────────────────────────────────────────────
# #1: a stamp counts only as an UNINDENTED line (column 0) outside a top-level fence. In CommonMark a column-0 line that
# is not a lazy paragraph continuation ends any list item or block quote, so a fence inside one cannot hold it; a fence
# at 0-3 spaces is tracked, and only a closer at 0-3 spaces ends it. HTML comments, <pre>/<script>/<style>/<textarea>
# blocks and a block quote's lazy continuation hide their lines too, and a lone CR is a line ending as GitHub reads it.
printf 'scripts/vault-x.sh\n' > "$t/files"; nopages
refused(){   # refused <name> <body>: exit 4 and no merge, for a real merge AND for a dry run
  printf '%b' "$2" > "$t/comments"; run
  [ "$rc" = 4 ] && ! merged && ok "r1 #1 refused: $1" || bad "r1 #1 $1 [$rc $out]"
  run --dry-run; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #1 refused (dry run): $1" || bad "r1 #1 dry $1 [$rc $out]"
}
counts(){    # counts <name> <body>: the stamp is visible text and merges
  printf '%b' "$2" > "$t/comments"; run
  [ "$rc" = 0 ] && merged && ok "r1 #1 counts: $1" || bad "r1 #1 counts $1 [$rc $out]"
}
refused "a fence in a list item, the stamp indented inside it" '- ```\n  sen-stamp: abc1234\n  ```\n'
refused "a fence in a list item after text" '1. Example:\n   ```\n   sen-stamp: abc1234\n   ```\n'
refused "a fence in a block quote, the stamp indented after it" '> ```\n  sen-stamp: abc1234\n> ```\n'
refused "a fence in a block quote, the stamp quoted inside it" '> ```\n> sen-stamp: abc1234\n> ```\n'
refused "a 4-space indented code block" 'ruling:\n\n    sen-stamp: abc1234\n'
refused "a tab-indented code block" 'ruling:\n\n\tsen-stamp: abc1234\n'
refused "a 1-space indent" ' sen-stamp: abc1234\n'
refused "a fence whose 4-space indented closer does not close it" '```\n    ```\nsen-stamp: abc1234\n```\n'
refused "a fence whose tab-indented closer does not close it" '```\n\t```\nsen-stamp: abc1234\n```\n'
refused "a ~~~ fence is not closed by a backtick line" '~~~\n```\nsen-stamp: abc1234\n~~~\n'
refused "a closer shorter than the opener does not close it" '````\n```\nsen-stamp: abc1234\n````\n'
refused "a closer with text after it does not close it" '```\n``` not a closer\nsen-stamp: abc1234\n```\n'
refused "an HTML comment" '<!--\nsen-stamp: abc1234\n-->\n'
refused "an HTML comment opened inside a line" 'draft <!-- not yet:\nsen-stamp: abc1234\n-->\n'
refused "an HTML comment opened after an earlier one closed" '<!-- a --> and <!--\nsen-stamp: abc1234\n-->\n'
refused "a <pre> block" '<pre>\nsen-stamp: abc1234\n</pre>\n'
refused "a <SCRIPT> block (any case)" '<SCRIPT type="x">\nsen-stamp: abc1234\n</script>\n'
refused "a lazy continuation of a block quote" '> Sen said:\nsen-stamp: abc1234\n'
refused "a lone CR before a fence opener (GitHub reads it as a line ending)" 'x\r```\nsen-stamp: abc1234\n```\n'
refused "lone CRs throughout" '```\rsen-stamp: abc1234\r```\r'
counts "a column-0 line after a list item's fence (it ends the list: plain text)" '- ```\n  example\nsen-stamp: abc1234\n'
# Stated difference, toward hiding more: the tracker knows no lists, so a list item's CLOSER at 2 spaces reads as a
# top-level opener and hides what follows. A false refusal, never a false stamp (lead-stamp posts the line alone).
refused "after a list item's closed fence (its closer reads as an opener: hides more, stated)" '- ```\n  example\n  ```\nsen-stamp: abc1234\n'
counts "after a block quote and a blank line" '> Sen 12:40: yes\n\nsen-stamp: abc1234\n'
counts "after a closed HTML comment" '<!-- note --> \nsen-stamp: abc1234\n'
counts "after a closed <pre> block" '<pre>x</pre>\nsen-stamp: abc1234\n'
counts "after a closed fence" '```\nexample\n```\nsen-stamp: abc1234\n'
counts "CRLF line endings" 'ruling\r\nsen-stamp: abc1234\r\n'

# #4 and #5: the author filter and the pages, through the script's own --jq over real-shaped JSON
printf 'src/app.py\n' > "$t/files"; printf 'sen-stamp: abc1234\n' > "$t/comments"; nopages
for a in OWNER MEMBER; do ASSOC=$a run; [ "$rc" = 0 ] && merged && ok "r1 #4: a stamp by an $a counts" || bad "r1 #4 $a [$rc $out]"; done
for a in COLLABORATOR CONTRIBUTOR NONE FIRST_TIME_CONTRIBUTOR; do
  ASSOC=$a run; [ "$rc" = 4 ] && ! merged && ok "r1 #4: a stamp by a $a does not count" || bad "r1 #4 $a [$rc $out]"
done
page(){ printf '%s' "$2" > "$t/cpage.$1.json"; }
page 1 '[{"author_association":"COLLABORATOR","body":"sen-stamp: abc1234"},{"author_association":"OWNER","body":"ok"}]'; run
[ "$rc" = 4 ] && ! merged && ok "r1 #4: a collaborator's stamp beside an owner's prose does not count" || bad "r1 #4 mixed [$rc $out]"
page 1 '[{"author_association":"OWNER","body":"looks good"}]'; page 2 '[{"author_association":"MEMBER","body":"sen-stamp: abc1234"}]'; run
[ "$rc" = 0 ] && merged && ok "r1 #4: a stamp only on page 2 counts (the comments are paginated)" || bad "r1 #4 page2 [$rc $out]"
page 1 '[{"author_association":"OWNER","body":"sen-stamp: abc1234"}]'; page 2 '[{"author_association":"OWNER","body":"x"}]'; CPAGE_FAIL=2 run
[ "$rc" = 3 ] && ! merged && ok "r1 #4: a stamp on page 1 and a failing page 2: exit 3, no merge" || bad "r1 #4 page2fail [$rc $out]"
CPAGE_FAIL=2 run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #4: ... and the dry run says so (exit 3)" || bad "r1 #4 page2fail dry [$rc $out]"
nopages
for bad_json in '[{"author_association":"OWNER","body":"sen-stamp: abc1234"}' '{"message":"API rate limit exceeded"}' 'null' \
                '[{"author_association":"OWNER","body":"sen-stamp: abc1234"}]]' '[7]' '<html>502</html>'; do
  page 1 "$bad_json"; run
  [ "$rc" = 3 ] && ! merged && ok "r1 #5: malformed or unexpected comments refuse with exit 3: $bad_json" || bad "r1 #5 $bad_json [$rc $out]"
done
page 1 '[{"author_association":"OWNER","body":"sen-stamp: abc1234"}]'; page 2 '{"message":"x"}'; run
[ "$rc" = 3 ] && ! merged && ok "r1 #5: a malformed page 2 after a stamped page 1 refuses (exit 3)" || bad "r1 #5 page2 malformed [$rc $out]"
page 1 ''; run; [ "$rc" != 0 ] && ! merged && ok "r1 #5: an empty answer is no stamp (exit $rc), never a merge" || bad "r1 #5 empty [$rc $out]"
nopages

# #2: a dry run reads the head again after the stamp and the gate, and names the sha it checked
printf 'sen-stamp: abc1234\n' > "$t/comments"
run --dry-run; [ "$rc" = 0 ] && grep -q "DRY RUN: would merge (squash) o/r#7 .* at head $HEAD" <<<"$out" \
  && ok "r1 #2: the dry run's success line names the head it checked" || bad "r1 #2 names [$rc $out]"
HEAD2=ffffffffffffffffffffffffffffffffffffffff run --dry-run
[ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && grep -q "moved" <<<"$out" \
  && ok "r1 #2: a head that moved before the dry run's answer is refused (exit 3)" || bad "r1 #2 moved [$rc $out]"
HEAD2=ffffffffffffffffffffffffffffffffffffffff run --dry-run --gated-sha "$HEAD"
[ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #2: ... the gated shortcut too" || bad "r1 #2 moved gated [$rc $out]"

# #3: the comments are read again just before the merge call, with the same filter, failing closed
mkdir -p "$t/later"; : > "$t/later/comments"
COMMENTS_FROM=2 run; [ "$rc" = 4 ] && ! merged && ok "r1 #3: a stamp gone by the second read (before the merge) does not merge" || bad "r1 #3 gone [$rc $out]"
COMMENTS_FROM=2 run --gated-sha "$HEAD"; [ "$rc" = 4 ] && ! merged && ok "r1 #3: ... with --gated-sha too" || bad "r1 #3 gone gated [$rc $out]"
COMMENTS_FROM=2 run --dry-run; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #3: ... and the dry run says so" || bad "r1 #3 gone dry [$rc $out]"
printf 'sen-stamp: abc1234\n' > "$t/later/comments"; printf 'x\n' > "$t/comments"
COMMENTS_FROM=2 run; [ "$rc" = 4 ] && ! merged && ok "r1 #3: the first read still decides: no stamp then, none merged" || bad "r1 #3 first [$rc $out]"
printf 'sen-stamp: abc1234\n' > "$t/comments"
COMMENTS_FAIL_FROM=2 run; [ "$rc" = 3 ] && ! merged && ok "r1 #3: comments unreadable at the second read: exit 3, no merge" || bad "r1 #3 fail [$rc $out]"
run; [ "$rc" = 0 ] && merged && [ "$(grep -c '/issues/7/comments' "$t/calls")" = 2 ] \
  && ok "r1 #3: a merge reads the comments twice, the second after the gate" || bad "r1 #3 twice [$rc $(grep -c '/issues/7/comments' "$t/calls")]"
grep -q 'REST reads and the merge are not atomic' "$M" && ok "r1 #3: the header states the limit" || bad "r1 #3 header"
grep -q 'A new push moves the head and voids the stamp\.' "$M" && bad "r1 #6: the push claim is still unqualified" || ok "r1 #6: the push claim is qualified"
rm -rf "$t/later"

[ "$fails" = 0 ] && echo "pr-merge-stamp: all ok" || echo "pr-merge-stamp: $fails FAILED"
exit "$fails"
