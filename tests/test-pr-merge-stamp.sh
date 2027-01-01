#!/usr/bin/env bash
# Tests for the Sen-stamp gate in scripts/pr-merge.sh (friction row 0caf645; Sen 2026-12-15 16:00: infra, security, vault
# and CI changes merge ONLY on a Sen stamp at the head; Flow 696adf23, Sen 2026-12-23 12:4x: EVERY merge through the
# script needs one, --gated-sha included). A fake `gh` serves the PR, its files and its comments; the real gate script is
# replaced by `true` so only the stamp logic is in question. No network, nothing is merged for real.
set -uo pipefail
unset REPO   # a REPO from the caller's environment would reach run()'s ${REPO-o/r} (Oracle on #547's merge, 12-29)
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prm.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
export DREAMTEAM_LEDGER_ROOT="$t/no-ledger-root"   # the merge ledger never reaches a real ~/Projects tree (dt#861 r1 N2)
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  # friction line 1288: a PATCH of the PR's base to itself makes GitHub count changed_files again (REFRESHED_CHANGED)
  *"-X PATCH repos/o/r/pulls/7 "*) [ "${PATCH_FAIL-}" = 1 ] && exit 1; touch "$T/refreshed"; echo main ;;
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
    # COMMENTS_FROM=N serves $T/later/ from the Nth read on; COMMENTS_FAIL_FROM=N fails the Nth read and later ones;
    # COMMENTS_FAIL_AT=N fails the Nth read only (a one-off API error).
    n=$(( $(cat "$T/creads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/creads"
    [ -n "${MOVE_HEAD_AT-}" ] && [ "$n" -ge "$MOVE_HEAD_AT" ] && touch "$T/head-moved"   # this read moves the head (r2 #5)
    [ "${COMMENTS_FAIL-}" = 1 ] && exit 1
    [ -n "${COMMENTS_FAIL_FROM-}" ] && [ "$n" -ge "$COMMENTS_FAIL_FROM" ] && exit 1
    [ -n "${COMMENTS_FAIL_AT-}" ] && [ "$n" = "$COMMENTS_FAIL_AT" ] && exit 1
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
  *"--jq .changed_files"*) if [ -f "$T/refreshed" ]; then echo "${REFRESHED_CHANGED-${CHANGED-2}}"; else echo "${CHANGED-2}"; fi ;;
  *"--jq .base.ref"*) echo "${BASE2-main}" ;;   # the base read again just before a refresh (dt#810 N1)
  *"--jq .head.sha"*) if [ -f "$T/head-moved" ]; then echo eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee; else echo "${HEAD2-$HEAD}"; fi ;;
  *"/pulls/7/files"*) [ "${FILES_FAIL-}" = 1 ] && exit 1; cat "$T/files" ;;   # the big-PR path (over 300 files)
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;   # the row the script's own jq asks for
  *"/commits/main"*) echo 1111111111 ;;
esac
FAKE
printf '#!/bin/sh\nexit 0\n' | tee "$t/gate" > "$t/lgs"; chmod +x "$t/gh" "$t/gate" "$t/lgs"   # a poster that works: /bin/true run by bash is exit 126
export T="$t" HEAD DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs" DREAMTEAM_PR_READ_RETRY_S=0
# The stamp every positive case uses: SIGNED (Flow 9358f391) by a THROWAWAY key in this test's own temp dir
# (tests/lib/sen-stamp-key.sh, DREAMTEAM_STAMP_SIGNERS). SS is the body; SSF the same as a printf %b / JSON string.
. "$(dirname "$0")/lib/sen-stamp-key.sh"
sen_stamp_key "$t/sk" || bad "signed: the throwaway key could not be made"
TOK=$(sen_stamp_sig o/r 7 "$HEAD")
SS="sen-stamp: $HEAD"$'\n'"sen-stamp-sig: v1 $TOK"
SSF="sen-stamp: $HEAD\\nsen-stamp-sig: v1 $TOK"
# each run gets an empty TMPDIR, and whatever exit the script took must leave it empty (cb11: #810's refresh exits left
# pr-merge.XXXXXX files that run.sh refused the suite for; teamclaude, 2026-12-29)
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
run(){ : > "$t/calls"; rm -f "$t/creads" "$t/head-moved" "$t/refreshed"; rm -rf "$t/tmpx"; mkdir "$t/tmpx"
  out=$(TMPDIR="$t/tmpx" timeout -k 5 "$LIM" bash "$M" "$@" "${REPO-o/r}" 7 2>&1); rc=$?; spun
  local left; left=$(ls -A "$t/tmpx"); [ -z "$left" ] || bad "exit $rc left a temp file ($left): ${out:0:100}"; }
# runq: as run, under a 15 s bound: a retry pause that is not clamped stalls, 124, never a hung suite (#740)
runq(){ : > "$t/calls"; rm -f "$t/creads" "$t/head-moved" "$t/refreshed"; rm -rf "$t/tmpx"; mkdir "$t/tmpx"
  out=$(TMPDIR="$t/tmpx" timeout -k 2 15 bash ${BASHX:-} "$M" "$@" o/r 7 2>&1); rc=$?   # BASHX: shell options for one row (word-split on purpose)
  local left; left=$(ls -A "$t/tmpx"); [ -z "$left" ] || bad "exit $rc left a temp file ($left): ${out:0:100}"; }
patched(){ grep -q -- "-X PATCH repos/o/r/pulls/7 -f base=main" "$t/calls"; }
nopages(){ rm -f "$t"/cpage.*.json "$t"/later/cpage.*.json; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }

printf 'src/app.py\ndocs/README.md\n' > "$t/files"; : > "$t/comments"
run; [ "$rc" = 4 ] && ! merged && grep -q "no Sen stamp" <<<"$out" && ok "ordinary code with no stamp is refused too (Flow 696adf23)" || bad "ordinary [$rc $out]"
# Flow 696adf23 (dt#635 12:40): --gated-sha at the head merged with no stamp ('gate skipped: caller already cleared')
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 4 ] && ! merged && ! grep -q "gate skipped" <<<"$out" && grep -q "no Sen stamp" <<<"$out" \
  && ok "--gated-sha at the head with no stamp is refused, before the gate is skipped" || bad "gated-unstamped [$rc $out]"
run --dry-run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" \
  && ok "a dry run with no stamp says it would be refused (exit 4)" || bad "dry-unstamped [$rc $out]"
printf '%s\n' "$SS" > "$t/comments"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 0 ] && merged && grep -q "gate skipped" <<<"$out" \
  && ok "--gated-sha with Sen's stamp (the full sha) at the head merges, the gate skipped" || bad "gated-stamped [$rc $out]"
run; [ "$rc" = 0 ] && merged && ok "ordinary code with a stamp at the head merges through the gate" || bad "ordinary-stamped [$rc $out]"
printf 'sen-stamp: 0000000\n' > "$t/comments"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 4 ] && ! merged && ok "--gated-sha with a stamp at ANOTHER sha is refused" || bad "gated-oldstamp [$rc $out]"

for p in systemd/system/x.conf scripts/vault-rename-item.sh hooks/guard.sh .github/workflows/ci.yml deploy/Caddyfile infra/main.tf etc/foo.service etc/foo.timer sudoers.d/x scripts/host/io-shield-install .claude/settings.json; do
  printf 'src/app.py\n%s\n' "$p" > "$t/files"; : > "$t/comments"; run
  [ "$rc" = 4 ] && ! merged && grep -q "no Sen stamp" <<<"$out" && ok "refused without a stamp: $p" || bad "sensitive $p [$rc]"
done

printf 'scripts/vault-x.sh\n' > "$t/files"
printf '%s\n' "$SS" > "$t/comments"; run
[ "$rc" = 0 ] && merged && grep -q "stamp gate: sen-stamp at abc1234d" <<<"$out" && ok "a signed stamp at the head passes (Flow 9358f391: the old prefix form no longer counts)" || bad "stamped [$rc $out]"
printf 'sen-stamp: ABC1234DEF5678\n' > "$t/comments"; run; [ "$rc" = 4 ] && ! merged && ok "an old unsigned upper-case prefix is refused" || bad "upper [$rc]"
printf 'sen-stamp: 0000000\n' > "$t/comments"; run; [ "$rc" = 4 ] && ! merged && ok "a stamp at ANOTHER head (a push voided it) is refused" || bad "oldhead [$rc]"
printf 'sen-stamp: abc123\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a sha shorter than 7 is refused" || bad "short [$rc]"
printf 'I said '"$SSF"' earlier\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "the stamp must be its own line, not prose" || bad "prose [$rc]"
printf '> '"$SSF"'\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a quoted stamp line is refused" || bad "quoted [$rc]"
printf 'scripts/vault-x.sh\n' > "$t/files"; printf '%s\n' "$SS" > "$t/comments"; FILES_FAIL=1 run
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
printf 'scripts/vault-x.sh\n' > "$t/files"; printf '```\n'"$SSF"'\n```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "a stamp line inside a code fence is refused" || bad "fence [$rc]"
printf '%s\n' "$SS" > "$t/comments"; run
grep -q 'author_association | IN("OWNER","MEMBER"))' "$t/calls" && ! grep -q 'COLLABORATOR' "$t/calls" && grep -q 'previous_filename' "$t/calls" && grep -q 'sha=abc1234def5678' "$t/calls" && ok "files include previous_filename, comments are filtered to OWNER/MEMBER (Flow 696adf23: a collaborator's line is no stamp) and the merge is pinned to the checked head" || bad "author-or-pin [$(grep -c . "$t/calls")]"

printf 'scripts/vault-x.sh\n' > "$t/files"
printf '~~~\n'"$SSF"'\n~~~\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a stamp inside a ~~~ fence is refused (xreview #457 r2)" || bad "tilde [$rc]"
printf '````\n```\n'"$SSF"'\n```\n````\n' > "$t/comments"; run; [ "$rc" = 4 ] && ok "a stamp inside a longer fence holding a shorter one is refused" || bad "nested [$rc]"
printf '```\nunclosed fence\n----\n```\n'"$SSF"'\n```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "an unmatched opening fence in one comment does not shift the next comment's fences (a stamp inside the second one's fence is refused)" || bad "leak [$rc]"
printf '```\nunclosed fence in the first comment\n----\n'"$SSF"'\n' > "$t/comments"; run
[ "$rc" = 0 ] && ok "a legitimate stamp in a later comment still counts after an unclosed fence in an earlier one" || bad "leak2 [$rc]"
for p in scripts/pr-merge.sh scripts/pr-gate.sh scripts/cascade.sh tests/test-pr-merge-stamp.sh; do
  printf 'src/app.py\n%s\n' "$p" > "$t/files"; : > "$t/comments"; run
  [ "$rc" = 4 ] && ok "the enforcement itself needs a stamp: $p" || bad "self $p [$rc]"
done
printf 'src/app.py\nsystemd/x.service\n' > "$t/files"; : > "$t/comments"; CHANGED=301 run
[ "$rc" = 4 ] && grep -q '/pulls/7/files' "$t/calls" && ok "over 300 files the complete PR file list is used and a sensitive path still needs a stamp (xreview #457 r3)" || bad "big-sensitive [$rc]"
printf 'src/app.py\n' > "$t/files"; printf '%s\n' "$SS" > "$t/comments"; CHANGED=301 run; [ "$rc" = 0 ] && ok "an ordinary PR over 300 files, stamped, merges" || bad "big-ordinary [$rc]"
mkdir -p "$t/tmpd"
CHANGED=301 HEAD2=ffffffffffffffffffffffffffffffffffffffff TMPDIR="$t/tmpd" run; [ "$rc" = 3 ] && ! merged && ok "over 300 files, a head that moved during the read fails closed" || bad "big-moved [$rc]"
# that refusal leaves no temp file (run.sh refused this suite for a leftover pr-merge.XXXXXX on every gate, 12-28)
left=$(ls -A "$t/tmpd"); [ -z "$left" ] && ok "the moved-head refusal leaves no temp file behind" || bad "the moved-head refusal left a temp file: $left"
printf 'scripts/vault-x.sh\n' > "$t/files"; printf -- '- Example:\n\n    ```\n    '"$SSF"'\n    ```\n' > "$t/comments"; run
[ "$rc" = 4 ] && ok "a stamp inside an indented fence (a list item) is refused (xreview #457 r3)" || bad "indented-fence [$rc]"
printf 'src/app.py\n' > "$t/files"; : > "$t/comments"; run
grep -q 'compare/main...abc1234def5678' "$t/calls" && ok "the file list is read by the head SHA (compare), not the PR's current head" || bad "compare-by-sha"

# friction row 68c073a: a gate that says NO CHECKS (exit 4, a repo without CI) must tell the caller the way through
printf '#!/bin/sh\nexit 4\n' > "$t/gate4"; chmod +x "$t/gate4"
printf 'src/app.py\n' > "$t/files"; printf '%s\n' "$SS" > "$t/comments"   # stamped: the gate is what is tested
DREAMTEAM_PR_GATE="$t/gate4" run
[ "$rc" = 1 ] && ! merged && grep -q -- "--gated-sha $HEAD" <<<"$out" && ok "NO CHECKS refusal names --gated-sha and the head" || bad "gated-sha hint [$rc $out]"
grep -q -- "--gate-rc 0 --suite" <<<"$out" && ok "... and the suite flags it needs" || bad "suite hint [$out]"
printf '#!/bin/sh\nexit 1\n' > "$t/gate1"; chmod +x "$t/gate1"
DREAMTEAM_PR_GATE="$t/gate1" run
[ "$rc" = 1 ] && ! grep -q -- "--gated-sha" <<<"$out" && ok "a red gate (exit 1) gets no gated-sha hint" || bad "red gate hint [$rc $out]"

# The compare answer, read once and validated by the script's own jq (xreview #585 r1+r2; eyeplus#7: 163 commits, so a
# paginated read hit a page with no .files). The fake refuses --paginate on compare and runs the real filter.
: > "$t/comments"
printf '%s' '{"files":[{"filename":"src/app.py"},{"filename":"scripts/vault-x.sh"}],"commits":[]}' > "$t/page.1.json"
CHANGED=2 COMPARE_PAGES=1 run
[ "$rc" = 4 ] && ! merged && grep -q "vault-x.sh" <<<"$out" && ok "compare answer read once; its sensitive path refuses without a stamp" || bad "compare sensitive [$rc $out]"
printf '%s' '{"files":[{"filename":"src/app.py"}]}' > "$t/page.1.json"; printf '%s\n' "$SS" > "$t/comments"; CHANGED=1 COMPARE_PAGES=1 run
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

# friction line 1288 (car-coop#28, 2026-12-26): a PR stacked on another kept changed_files of the old base (68) after that
# one merged, while the compare by sha listed 29; the gate refused a stamped PR. PATCH base=<its own base> refreshed it.
printf '%s' '{"files":[{"filename":"src/app.py"}]}' > "$t/page.1.json"; printf '%s\n' "$SS" > "$t/comments"
CHANGED=2 REFRESHED_CHANGED=1 COMPARE_PAGES=1 run
[ "$rc" = 0 ] && merged && patched && grep -q "refreshing" <<<"$out" \
  && ok "a stale changed_files is refreshed once (PATCH base to itself) and the stamped PR merges" || bad "stale-refresh [$rc $out]"
CHANGED=2 COMPARE_PAGES=1 run
[ "$rc" = 3 ] && ! merged && patched && grep -q "after a refresh" <<<"$out" \
  && ok "a count still wrong after the one refresh refuses (exit 3), and says so" || bad "stale-still [$rc $out]"
CHANGED=2 REFRESHED_CHANGED=1 COMPARE_PAGES=1 run --dry-run
[ "$rc" = 3 ] && ! merged && ! patched && grep -q -- "-X PATCH repos/o/r/pulls/7 -f base=main" <<<"$out" \
  && ok "a dry run never writes: it refuses with the refresh command as the hint" || bad "stale-dry [$rc $out]"
CHANGED=2 REFRESHED_CHANGED=1 PATCH_FAIL=1 COMPARE_PAGES=1 run
[ "$rc" = 3 ] && ! merged && ok "a refresh that fails refuses (exit 3)" || bad "stale-patchfail [$rc $out]"
CHANGED=2 REFRESHED_CHANGED=1 HEAD2=ffffffffffffffffffffffffffffffffffffffff COMPARE_PAGES=1 run
[ "$rc" = 3 ] && ! merged && ok "a head that moved across the refresh refuses (exit 3)" || bad "stale-moved [$rc $out]"
# dreamteam#810 Oracle N1: a PR retargeted after the first read must not be PATCHed back to the old base
CHANGED=2 REFRESHED_CHANGED=1 BASE2=release COMPARE_PAGES=1 run
[ "$rc" = 3 ] && ! merged && ! patched && grep -q "retargeted" <<<"$out" \
  && ok "a base retargeted before the refresh is never PATCHed back: it refuses (exit 3)" || bad "stale-retargeted [$rc $out]"
printf '%s' '{"files":[{"filename":"src/app.py"},{"filename":"systemd/x.service"}]}' > "$t/page.1.json"; : > "$t/comments"
CHANGED=5 REFRESHED_CHANGED=2 COMPARE_PAGES=1 run
[ "$rc" = 4 ] && ! merged && grep -q "systemd/x.service" <<<"$out" \
  && ok "after a refresh the list is judged as usual: a sensitive path with no stamp is refused" || bad "stale-sensitive [$rc $out]"
for a in '{"files":[{}]}' '{"message":"Server Error"}'; do
  printf '%s' "$a" > "$t/page.1.json"; CHANGED=1 COMPARE_PAGES=1 run
  [ "$rc" = 3 ] && ! patched && ok "an unusable compare answer refuses with no refresh: $a" || bad "shape-nopatch $a [$rc $out]"
done
rm -f "$t"/page.*.json

# ── xreview dt#637 r1 ─────────────────────────────────────────────────────────────────────────────────────────────────
# r2 (Sen-side decision after r2's lazy-list and inline-code bodies): a comment counts only when its WHOLE body is the
# stamp, as scripts/lead-stamp --sen-stamp posts it. Any other text, quote, fence, list or markup in it, before or after,
# and it does not count; no Markdown is parsed. r1's contexts are kept as cases of "a stamp line inside a longer comment".
printf 'scripts/vault-x.sh\n' > "$t/files"; nopages
refused(){   # refused <name> <body>: exit 4 and no merge, for a real merge AND for a dry run
  printf '%b' "$2" > "$t/comments"; run
  [ "$rc" = 4 ] && ! merged && ok "refused: $1" || bad "refused $1 [$rc $out]"
  run --dry-run; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "refused (dry run): $1" || bad "refused dry $1 [$rc $out]"
}
counts(){    # counts <name> <body>: the whole body is the stamp; it merges, and a dry run says it would
  printf '%b' "$2" > "$t/comments"; run
  [ "$rc" = 0 ] && merged && ok "counts: $1" || bad "counts $1 [$rc $out]"
  run --dry-run; [ "$rc" = 0 ] && grep -q "DRY RUN: would merge" <<<"$out" && ok "counts (dry run): $1" || bad "counts dry $1 [$rc $out]"
}
L="a stamp line inside a longer comment does not count:"
refused "$L r2 #1, a lazy list continuation" '- Draft ruling:\n'"$SSF"'\n'
refused "$L r2 #2, multiline inline code" '`draft\n'"$SSF"'\n`\n'
refused "$L text after it" ''"$SSF"'\nmore text\n'
refused "$L text before it" 'ruling\n'"$SSF"'\n'
refused "$L a quote before it, a blank line between" '> Sen 12:40: yes\n\n'"$SSF"'\n'
refused "$L a quote after it" ''"$SSF"'\n\n> old\n'
refused "a leading space" ' '"$SSF"'\n'
refused "a leading newline" '\n'"$SSF"'\n'
refused "the sha on the next line" 'sen-stamp:\nabc1234\n'
refused "two spaces after the colon" 'sen-stamp:  abc1234\n'
refused "a NUL inside the sha (bash would drop it and join the halves)" ''"$SSF"'\0def\n'
# a trailing NUL is kept as a non-hex character, never read as whitespace (xreview dt#637 r4 low #5, Flow 43951817): a
# reader that turned NUL into a space would take these as the stamp line
refused "a NUL after the sha, then a newline" ''"$SSF"'\0\n'
refused "a NUL after the sha, the last byte" ''"$SSF"'\0'
refused "a NUL then spaces after the sha" ''"$SSF"'\0  \r\n'
refused "$L a fence in a list item" '- ```\n  '"$SSF"'\n  ```\n'
refused "$L a fence in a block quote" '> ```\n> '"$SSF"'\n> ```\n'
refused "$L indented code" 'ruling:\n\n    '"$SSF"'\n'
refused "$L a fence with a 4-space closer" '```\n    ```\n'"$SSF"'\n```\n'
refused "$L a closed fence before it" '```\nexample\n```\n'"$SSF"'\n'
refused "$L an HTML comment" '<!--\n'"$SSF"'\n-->\n'
refused "$L a closed HTML comment before it" '<!-- note -->\n'"$SSF"'\n'
refused "$L a <pre> block" '<pre>\n'"$SSF"'\n</pre>\n'
refused "$L a lone CR before a fence" 'x\r```\n'"$SSF"'\n```\n'
refused "$L a block quote heading before it (r2 #4: no Markdown is judged, so none is misjudged)" '> # Heading\n'"$SSF"'\n'
counts "the stamp alone" ''"$SSF"''
counts "with a trailing newline" ''"$SSF"'\n'
counts "with CRLF" ''"$SSF"'\r\n'
counts "with trailing spaces and blank lines" ''"$SSF"'  \n\n'
refused "no space after the colon (the signed form is exact)" 'sen-stamp:abc1234\n'
refused "the full sha in upper case (the signed form is lower-case, as lead-stamp posts it)" 'sen-stamp: ABC1234DEF5678ABC1234DEF5678ABC1234DEF56\nsen-stamp-sig: v1 '"$TOK"'\n'
counts "CRLF between the two lines" "sen-stamp: $HEAD\\r\\nsen-stamp-sig: v1 $TOK\\r\\n"
counts "a later comment when an earlier one holds an unclosed fence" '```\nunclosed\n----\n'"$SSF"'\n'

# #4 and #5: the author filter and the pages, through the script's own --jq over real-shaped JSON
printf 'src/app.py\n' > "$t/files"; printf '%s\n' "$SS" > "$t/comments"; nopages
for a in OWNER MEMBER; do ASSOC=$a run; [ "$rc" = 0 ] && merged && ok "r1 #4: a stamp by an $a counts" || bad "r1 #4 $a [$rc $out]"; done
for a in COLLABORATOR CONTRIBUTOR NONE FIRST_TIME_CONTRIBUTOR; do
  ASSOC=$a run; [ "$rc" = 4 ] && ! merged && ok "r1 #4: a stamp by a $a does not count" || bad "r1 #4 $a [$rc $out]"
done
page(){ printf '%s' "$2" > "$t/cpage.$1.json"; }
page 1 '[{"author_association":"COLLABORATOR","body":"'"$SSF"'"},{"author_association":"OWNER","body":"ok"}]'; run
[ "$rc" = 4 ] && ! merged && ok "r1 #4: a collaborator's stamp beside an owner's prose does not count" || bad "r1 #4 mixed [$rc $out]"
page 1 '[{"author_association":"OWNER","body":"looks good"}]'; page 2 '[{"author_association":"MEMBER","body":"'"$SSF"'"}]'; run
[ "$rc" = 0 ] && merged && ok "r1 #4: a stamp only on page 2 counts (the comments are paginated)" || bad "r1 #4 page2 [$rc $out]"
page 1 '[{"author_association":"OWNER","body":"'"$SSF"'"}]'; page 2 '[{"author_association":"OWNER","body":"x"}]'; CPAGE_FAIL=2 run
[ "$rc" = 3 ] && ! merged && ok "r1 #4: a stamp on page 1 and a failing page 2: exit 3, no merge" || bad "r1 #4 page2fail [$rc $out]"
CPAGE_FAIL=2 run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #4: ... and the dry run says so (exit 3)" || bad "r1 #4 page2fail dry [$rc $out]"
nopages
for bad_json in '[{"author_association":"OWNER","body":"'"$SSF"'"}' '{"message":"API rate limit exceeded"}' 'null' \
                '[{"author_association":"OWNER","body":"'"$SSF"'"}]]' '[7]' '<html>502</html>'; do
  page 1 "$bad_json"; run
  [ "$rc" = 3 ] && ! merged && ok "r1 #5: malformed or unexpected comments refuse with exit 3: $bad_json" || bad "r1 #5 $bad_json [$rc $out]"
done
page 1 '[{"author_association":"OWNER","body":"'"$SSF"'"}]'; page 2 '{"message":"x"}'; run
[ "$rc" = 3 ] && ! merged && ok "r1 #5: a malformed page 2 after a stamped page 1 refuses (exit 3)" || bad "r1 #5 page2 malformed [$rc $out]"
nopages; page 1 ''; run; [ "$rc" = 3 ] && ! merged && ok "r3 #1: an answer with no JSON value at all is unreadable (exit 3), never a merge" || bad "r3 #1 empty [$rc $out]"
run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r3 #1: ... and the dry run says so (exit 3)" || bad "r3 #1 empty dry [$rc $out]"
# r3 #1 (stated limit): the filter cannot see a page with no JSON value; it can only hide comments, never add a stamp,
# so a stamped page 1 and an empty page 2 still count (GitHub serves no such page)
page 1 "[{\"author_association\":\"OWNER\",\"body\":\"$SSF\"}]"; page 2 ''; run
[ "$rc" = 0 ] && merged && ok "r3 #1: an empty later page hides comments only: the stamp on page 1 still counts" || bad "r3 #1 empty p2 [$rc $out]"
nopages; mkdir -p "$t/later"; printf '%s\n' "$SS" > "$t/comments"; printf '' > "$t/later/cpage.1.json"
COMMENTS_FROM=2 run; [ "$rc" = 3 ] && ! merged && ok "r3 #1: an empty answer on the second read: exit 3, no merge" || bad "r3 #1 empty 2nd [$rc $out]"
COMMENTS_FROM=2 run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r3 #1: ... and the dry run's (exit 3)" || bad "r3 #1 empty 2nd dry [$rc $out]"
rm -rf "$t/later"; nopages
# r3 #2: the stamp is a PREFIX of the head, not a fragment anywhere in it (HEAD is abc1234def5678...)
printf 'sen-stamp: def5678\n' > "$t/comments"; run; [ "$rc" = 4 ] && ! merged && ok "r3 #2: a fragment from inside the head is no stamp (exit 4)" || bad "r3 #2 infix [$rc $out]"
run --dry-run; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r3 #2: ... nor for a dry run" || bad "r3 #2 infix dry [$rc $out]"
printf 'sen-stamp: bc1234d\n' > "$t/comments"; run; [ "$rc" = 4 ] && ! merged && ok "r3 #2: one character in from the start is no stamp" || bad "r3 #2 off-by-one [$rc $out]"
STAMP='{"author_association":"OWNER","body":"'"$SSF"'"}'
shape(){   # shape <name> <page1> [<page2>]: exit 3 and no merge, on the first read and on the second, real and dry run
  local nm=$1; nopages; mkdir -p "$t/later"
  page 1 "$2"; [ -n "${3-}" ] && page 2 "$3"
  run; [ "$rc" = 3 ] && ! merged && ok "r2 #3 first read refuses (exit 3): $nm" || bad "r2 #3 first $nm [$rc $out]"
  run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r2 #3 first read, dry run: $nm" || bad "r2 #3 first dry $nm [$rc $out]"
  mv "$t"/cpage.*.json "$t/later/"; page 1 "[$STAMP]"
  COMMENTS_FROM=2 run; [ "$rc" = 3 ] && ! merged && ok "r2 #3 second read refuses (exit 3): $nm" || bad "r2 #3 second $nm [$rc $out]"
  COMMENTS_FROM=2 run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r2 #3 second read, dry run: $nm" || bad "r2 #3 second dry $nm [$rc $out]"
  nopages; rm -rf "$t/later"
}
shape "an object, not an array, holding an OWNER stamp" "{\"unexpected\":$STAMP}"
shape "a stamped page with a null entry" "[$STAMP,null]"
shape "a stamped page with a string entry" "[$STAMP,\"x\"]"
shape "a stamped page with an entry whose body is null" "[$STAMP,{\"author_association\":\"OWNER\",\"body\":null}]"
shape "a stamped page with an entry with no author_association" "[$STAMP,{\"body\":\"x\"}]"
shape "a stamped page with a numeric author_association" "[$STAMP,{\"author_association\":7,\"body\":\"x\"}]"
shape "a stamped page 1, a malformed page 2" "[$STAMP]" '[{"author_association":"OWNER","body":"x"}'
shape "a stamped page 1, an object page 2" "[$STAMP]" '{"message":"x"}'
nopages; page 1 '[]'; run; [ "$rc" = 4 ] && ! merged && ok "r2 #3: an empty array is a readable answer with no stamp (exit 4)" || bad "r2 #3 empty array [$rc $out]"
nopages

# #2: a dry run reads the head again after the stamp and the gate, and names the sha it checked
printf '%s\n' "$SS" > "$t/comments"
run --dry-run; [ "$rc" = 0 ] && grep -q "DRY RUN: would merge (squash) o/r#7 .* at head $HEAD" <<<"$out" \
  && ok "r1 #2: the dry run's success line names the head it checked" || bad "r1 #2 names [$rc $out]"
HEAD2=ffffffffffffffffffffffffffffffffffffffff run --dry-run
[ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && grep -q "moved" <<<"$out" \
  && ok "r1 #2: a head that moved before the dry run's answer is refused (exit 3)" || bad "r1 #2 moved [$rc $out]"
HEAD2=ffffffffffffffffffffffffffffffffffffffff run --dry-run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"
[ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #2: ... the gated shortcut too" || bad "r1 #2 moved gated [$rc $out]"

# #3: the comments are read again just before the merge call, with the same filter, failing closed
mkdir -p "$t/later"; : > "$t/later/comments"
COMMENTS_FROM=2 run; [ "$rc" = 4 ] && ! merged && ok "r1 #3: a stamp gone by the second read (before the merge) does not merge" || bad "r1 #3 gone [$rc $out]"
COMMENTS_FROM=2 run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 4 ] && ! merged && ok "r1 #3: ... with --gated-sha too" || bad "r1 #3 gone gated [$rc $out]"
COMMENTS_FROM=2 run --dry-run; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r1 #3: ... and the dry run says so" || bad "r1 #3 gone dry [$rc $out]"
printf '%s\n' "$SS" > "$t/later/comments"; printf 'x\n' > "$t/comments"
COMMENTS_FROM=2 run; [ "$rc" = 4 ] && ! merged && ok "r1 #3: the first read still decides: no stamp then, none merged" || bad "r1 #3 first [$rc $out]"
printf '%s\n' "$SS" > "$t/comments"
COMMENTS_FAIL_FROM=2 run; [ "$rc" = 3 ] && ! merged && ok "r1 #3: comments unreadable at the second read: exit 3, no merge" || bad "r1 #3 fail [$rc $out]"
run; [ "$rc" = 0 ] && merged && [ "$(grep -c '/issues/7/comments' "$t/calls")" = 2 ] \
  && ok "r1 #3: a merge reads the comments twice, the second after the gate" || bad "r1 #3 twice [$rc $(grep -c '/issues/7/comments' "$t/calls")]"
# friction 2026-12-16 00:33 (claude-config#288): one comments read failed and the same read answered seconds later; a one-off
# failure is read once more before the gate fails closed, at either read; a read that keeps failing is tried twice, never more
COMMENTS_FAIL_AT=1 run; [ "$rc" = 0 ] && merged && grep -q "read again" <<<"$out" && ok "a one-off failure of the first comments read is read again and merges" || bad "retry first [$rc $out]"
COMMENTS_FAIL_AT=2 run; [ "$rc" = 0 ] && merged && ok "a one-off failure of the read before the merge is read again and merges" || bad "retry second [$rc $out]"
COMMENTS_FAIL=1 run; [ "$rc" = 3 ] && ! merged && [ "$(cat "$t/creads")" = 2 ] && ok "a read that keeps failing is tried twice, then exit 3, no merge" || bad "retry bounded [$rc reads $(cat "$t/creads" 2>/dev/null)]"
COMMENTS_FAIL_FROM=2 run; [ "$rc" = 3 ] && ! merged && [ "$(cat "$t/creads")" = 3 ] && ok "a pre-merge read that keeps failing: one retry, exit 3, no merge (#703)" || bad "retry bounded 2nd [$rc reads $(cat "$t/creads" 2>/dev/null) $out]"
for v in 99999 31 abc -1 007x 18446744073709551615; do DREAMTEAM_PR_READ_RETRY_S=$v COMMENTS_FAIL_AT=1 runq; [ "$rc" = 0 ] && merged && grep -q "read again in 3 s" <<<"$out" && ok "a pause of [$v], not 0-30 whole seconds, is the 3 s default (#703: never a long stall)" || bad "retry clamp $v [$rc $out]"; done
DREAMTEAM_PR_READ_RETRY_S=08 COMMENTS_FAIL_AT=1 runq; [ "$rc" = 0 ] && merged && grep -q "read again in 8 s" <<<"$out" && ok "a pause of 08 is 8 s (base 10, not octal)" || bad "retry 08 [$rc $out]"
# smol r1 row 3 (#740): a locale digit such as an Arabic-Indic three is no digit. In en_US.UTF-8 with globasciiranges off (the
# default of older bashes), [0-9] matches it, 10# then fails, and a failed read exited 1, not 3. [!0123456789] names the digits.
if locale -a 2>/dev/null | grep -qix "en_US.utf-\?8"; then
  BASHX="+O globasciiranges" LC_ALL=en_US.UTF-8 DREAMTEAM_PR_READ_RETRY_S="٣" COMMENTS_FAIL_AT=1 runq
  [ "$rc" = 0 ] && merged && grep -q "read again in 3 s" <<<"$out" && ok "a pause of a locale digit (٣, en_US.UTF-8, globasciiranges off) is the 3 s default" || bad "retry locale digit [$rc $out]"
else echo "SKIP: no en_US.UTF-8 locale here: the locale-digit pause row did not run"; fi
# r2 #5: a gate that deletes the stamp (as a comment deleted during a long CI gate would): the second read must see it
printf '#!/bin/sh\n: > "$T/comments"\nexit 0\n' > "$t/gate-del"; chmod +x "$t/gate-del"
printf '%s\n' "$SS" > "$t/comments"; nopages
DREAMTEAM_PR_GATE="$t/gate-del" run; [ "$rc" = 4 ] && ! merged && ok "r2 #5: a stamp deleted during the gate is seen by the second read (exit 4, no merge)" || bad "r2 #5 gate-del [$rc $out]"
printf '%s\n' "$SS" > "$t/comments"
DREAMTEAM_PR_GATE="$t/gate-del" run --dry-run; [ "$rc" = 4 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r2 #5: ... and by a dry run's" || bad "r2 #5 gate-del dry [$rc $out]"
# a second comment read that moves the head: the dry run's head read must come after it
printf '%s\n' "$SS" > "$t/comments"
MOVE_HEAD_AT=2 run --dry-run; [ "$rc" = 3 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "r2 #5: a head moved during the second comment read is seen by the dry run's head read (exit 3)" || bad "r2 #5 move-at-2 [$rc $out]"
grep -q 'REST reads and the merge are not atomic' "$M" && ok "r1 #3: the header states the limit" || bad "r1 #3 header"
grep -q 'A new push moves the head and voids the stamp\.' "$M" && bad "r1 #6: the push claim is still unqualified" || ok "r1 #6: the push claim is qualified"
rm -rf "$t/later"

# Flow 6ea8e0bf (Sen 2026-12-19 20:2x option B, 20:3x go/ only): in jphein/lexicon.realm.watch ONLY, every change under
# go/ is a schema/validator path. Since Flow 696adf23 (Sen 2026-12-23) every merge through this script needs a stamp, so
# what the go/ entry decides is how the PR is named: its go/ paths are listed in the refusal as schema/validator paths and
# counted on the stamp line. No catalog/ path is one (catalog data stays on its own gate, Sen's ruling): a catalog-only PR
# gets the plain every-merge refusal, nothing listed, and a plain stamp line. Each row below was 547's, re-asserted on main.
LEX=jphein/lexicon.realm.watch; nopages
for p in go/validate.go go/schema.go go/cmd/lexicon/cmd_validate.go go/cmd/lexicon/cmd_schema.go go/validate_ids_kinds_test.go go/catalog.go go/cmd/lexicon/cmd_list.go go/go.mod; do
  printf 'catalog/projects.yaml\n%s\n' "$p" > "$t/files"; : > "$t/comments"; REPO=$LEX run
  [ "$rc" = 4 ] && ! merged && grep -q "schema/validator paths and has no Sen stamp" <<<"$out" && grep -q -- "  $p\$" <<<"$out" \
    && ! grep -q -- "  catalog/projects.yaml\$" <<<"$out" && ok "lexicon: refused without a stamp, named as a schema/validator path: $p" || bad "lexicon $p [$rc $out]"
done
printf 'go/validate.go\n' > "$t/files"; : > "$t/comments"
REPO=JPHein/Lexicon.Realm.Watch run; [ "$rc" = 4 ] && ! merged && grep -q -- "  go/validate.go\$" <<<"$out" \
  && ok "lexicon: the repo name is matched case-insensitively (GitHub's rule): go/ is named there too" || bad "lexicon case [$rc $out]"
for r in o/r jphein/other jphein/lexicon.realm.watch-fork; do
  REPO=$r run; [ "$rc" = 4 ] && ! merged && grep -q "every merge through this script needs one" <<<"$out" && ! grep -q -- "  go/validate.go\$" <<<"$out" \
    && ok "another repo ($r): go/validate.go is not a schema/validator path there (the plain every-merge refusal)" || bad "other repo $r [$rc $out]"
done
printf 'go/schema.go\n' > "$t/files"; sen_stamp jphein/other 7 "$HEAD" > "$t/comments"; REPO=jphein/other run
[ "$rc" = 0 ] && merged && grep -q "stamp gate: sen-stamp at abc1234d found\$" <<<"$out" && ok "another repo: go/schema.go merges on a stamp, counted as no sensitive path" || bad "other schema [$rc $out]"
for f in 'catalog/projects.yaml' 'catalog/projects.yaml\ncatalog/hosts.yaml\ncatalog/accounts.yaml'; do
  printf "$f\n" > "$t/files"; : > "$t/comments"; REPO=$LEX run
  [ "$rc" = 4 ] && ! merged && grep -q "every merge through this script needs one" <<<"$out" && ! grep -q "schema/validator" <<<"$out" \
    && ok "lexicon: a catalog data-only PR is no schema/validator path (the plain refusal) ($(printf "$f" | tr '\n' ' '))" || bad "lexicon catalog [$rc $out]"
  sen_stamp "$LEX" 7 "$HEAD" > "$t/comments"; REPO=$LEX run
  [ "$rc" = 0 ] && merged && grep -q "stamp gate: sen-stamp at abc1234d found\$" <<<"$out" \
    && ok "lexicon: ... and merges on a stamp with no sensitive path counted ($(printf "$f" | tr '\n' ' '))" || bad "lexicon catalog stamped [$rc $out]"
done
printf 'README.md\ndocs/go/notes.md\njs/go/x.go\n' > "$t/files"; : > "$t/comments"; REPO=$LEX run
[ "$rc" = 4 ] && ! merged && grep -q "every merge through this script needs one" <<<"$out" && ! grep -q "schema/validator" <<<"$out" \
  && ok "lexicon: paths outside go/ are not schema/validator paths (go/ is anchored at the repo root)" || bad "lexicon outside go [$rc $out]"
printf 'go/validate.go\n' > "$t/files"; sen_stamp "$LEX" 7 "$HEAD" > "$t/comments"; REPO=$LEX run
[ "$rc" = 0 ] && merged && grep -q "stamp gate: sen-stamp at abc1234d found for 1 sensitive path(s)" <<<"$out" \
  && ok "lexicon: a validator change with a stamp at the head merges, counted as a sensitive path" || bad "lexicon stamped [$rc $out]"

# Flow 343a0ea8 (a guard PR, 2026-12-25 03:24): the stamp's condition was the full suite at the head, and the merge went
# through on --gated-sha before that line existed. --gated-sha needs --gate-rc 0 --suite <cmd> (the full-suite line);
# alone it is a usage error (exit 2) that names the allowed form. Since Flow fb20a266 that holds for every PR
# (tests/test-pr-merge-gate-line.sh); here: a stamped sensitive PR is no exception.
nopages; printf 'src/app.py\nhooks/guard.sh\n' > "$t/files"; printf '%s\n' "$SS" > "$t/comments"
run --gated-sha "$HEAD"; [ "$rc" = 2 ] && ! merged && grep -qF -- "--gated-sha $HEAD --gate-rc 0 --suite" <<<"$out" \
  && ok "a sensitive PR with --gated-sha alone is refused (exit 2), naming the allowed form" || bad "sens-gated [$rc $out]"
run --dry-run --gated-sha "$HEAD"; [ "$rc" = 2 ] && ! merged && ! grep -q "DRY RUN: would merge" <<<"$out" \
  && ok "... and a dry run says the same (exit 2)" || bad "sens-gated dry [$rc $out]"
DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs" run --gated-sha "$HEAD" --gate-rc 0 --suite "bash tests/run.sh"
[ "$rc" = 0 ] && merged && grep -q "gate skipped" <<<"$out" && ok "with --gate-rc 0 --suite the sensitive PR merges on the gated head" || bad "sens-suite [$rc $out]"
old=ffffffffffffffffffffffffffffffffffffffff   # the line counts for the head it ran on only (review of dt#799, round 2)
for d in "" --dry-run; do
  # shellcheck disable=SC2086  # no flag at all when empty
  run $d --gated-sha "$old" --gate-rc 0 --suite "bash tests/run.sh"
  [ "$rc" = 2 ] && ! merged && grep -q "the suite ran at $old; the head is now $HEAD" <<<"$out" \
    && ok "a suite line for another head is refused on a sensitive PR${d:+ ($d)}: exit 2, both shas named" || bad "sens-moved$d [$rc $out]"
done
run; [ "$rc" = 0 ] && merged && ok "a sensitive PR without --gated-sha goes through the CI gate as before" || bad "sens-ci [$rc $out]"
printf 'src/app.py\ndocs/README.md\n' > "$t/files"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 0 ] && merged && ok "an ordinary PR merges on the gated head with its suite line" || bad "plain-gated [$rc $out]"

# ---- the SIGNED sen-stamp (Flow 9358f391, Sen 2026-12-29; dt#835 r1 N2): every lane posts as the owner account, so an
# unsigned "sen-stamp: <sha>" let any lane stamp its own PR with plain gh. The stamp now carries a second line,
# "sen-stamp-sig: v1 <token>", an SSHSIG (namespace sen-stamp) over "sen-stamp v1 <owner/repo>#<N> <sha40>" by the
# lead's key, checked against the allowed_signers file ($DREAMTEAM_STAMP_SIGNERS here: a THROWAWAY key in this test's
# own temp dir, tests/lib/sen-stamp-key.sh). Nothing else counts.
mkdir -p "$t/sk2"; ssh-keygen -q -t ed25519 -N '' -C other -f "$t/sk2/key" </dev/null >/dev/null 2>&1
nopages; printf 'src/app.py\n' > "$t/files"
printf 'sen-stamp: %s\n' "$HEAD" > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && grep -q "unsigned" <<<"$out" && ok "signed: an UNSIGNED sen-stamp at the head is refused (exit 4) and named unsigned" || bad "signed-unsigned [$rc $out]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 4 ] && ! merged && ok "signed: …--gated-sha too" || bad "signed-unsigned-gated [$rc $out]"
sen_stamp o/r 7 "$HEAD" > "$t/comments"; run
[ "$rc" = 0 ] && merged && ok "signed: a stamp signed by the allowed key at the head merges (positive control)" || bad "signed-ok [$rc $out]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 0 ] && merged && ok "signed: …and on --gated-sha" || bad "signed-ok-gated [$rc $out]"
sen_stamp o/r 7 0000000000000000000000000000000000000000 > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a stamp signed in full for ANOTHER sha (a push voided it) is refused" || bad "signed-oldhead [$rc $out]"
# the head check is the whole sha: a full signed stamp for another sha that shares the head's first 7 is no stamp
sen_stamp o/r 7 abc1234000000000000000000000000000000000 > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a stamp signed in full for another sha sharing the head's first 7 is refused" || bad "signed-sameprefix [$rc $out]"
sen_stamp o/r 7 "$HEAD" "$t/sk2/key" > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a stamp signed by ANOTHER key is refused" || bad "signed-otherkey [$rc $out]"
sen_stamp o/r 8 "$HEAD" > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a signature made for another PR number is refused" || bad "signed-otherpr [$rc $out]"
sen_stamp o/x 7 "$HEAD" > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a signature made for another repo is refused" || bad "signed-otherrepo [$rc $out]"
{ printf 'sen-stamp: %s\n' "$HEAD"; sen_stamp o/r 7 0000000000000000000000000000000000000000 | tail -n 1; } > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: the head's line with a signature over another sha is refused" || bad "signed-othersha [$rc $out]"
sen_stamp o/r 7 "$HEAD" | sed '2s/v1 \(.\{20\}\)./v1 \1A/' > "$t/comments"
sen_stamp o/r 7 "$HEAD" | cmp -s - "$t/comments" && sen_stamp o/r 7 "$HEAD" | sed '2s/v1 \(.\{20\}\)./v1 \1B/' > "$t/comments"
run; [ "$rc" = 4 ] && ! merged && ok "signed: a token with one character changed is refused" || bad "signed-tamper [$rc $out]"
sig=$(sen_stamp_sig o/r 7 "${HEAD:0:7}"); printf 'sen-stamp: %s\nsen-stamp-sig: v1 %s\n' "${HEAD:0:7}" "$sig" > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a signed SHORT sha is refused (a signed stamp names the full head)" || bad "signed-short [$rc $out]"
{ sen_stamp o/r 7 "$HEAD"; printf 'also: hello\n'; } > "$t/comments"; run
[ "$rc" = 4 ] && ! merged && ok "signed: a signed stamp with any other line in the comment is refused" || bad "signed-extra [$rc $out]"
sen_stamp o/r 7 "$HEAD" > "$t/comments"; ASSOC=COLLABORATOR run
[ "$rc" = 4 ] && ! merged && ok "signed: a COLLABORATOR's signed stamp is refused" || bad "signed-collab [$rc $out]"
sen_stamp o/r 7 "$HEAD" > "$t/comments"; DREAMTEAM_STAMP_SIGNERS="$t/no-such-allowed" run
[ "$rc" = 3 ] && ! merged && grep -q "allowed" <<<"$out" && ok "signed: an allowed_signers file that cannot be read fails closed (exit 3)" || bad "signed-nofile [$rc $out]"
: > "$t/empty-allowed"; DREAMTEAM_STAMP_SIGNERS="$t/empty-allowed" run
[ "$rc" = 3 ] && ! merged && ok "signed: an EMPTY allowed_signers file fails closed (exit 3)" || bad "signed-emptyfile [$rc $out]"
grep -qE '^lead-stamp@realm namespaces="[^"]*sen-stamp[^"]*"[^ ]* ssh-ed25519 [A-Za-z0-9+/]{68}' "$(dirname "$M")/lead-stamp.allowed_signers" 2>/dev/null \
  && ok "signed: the repo ships scripts/lead-stamp.allowed_signers with the lead key for namespace sen-stamp" || bad "signed: no scripts/lead-stamp.allowed_signers line for sen-stamp"

[ "$fails" = 0 ] && echo "pr-merge-stamp: all ok" || echo "pr-merge-stamp: $fails FAILED"
exit "$fails"
