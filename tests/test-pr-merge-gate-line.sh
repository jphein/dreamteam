#!/usr/bin/env bash
# pr-merge.sh: every --gated-sha merge names the local gate's rc and suite, sensitive path or not (Sen 2026-12-27 15:52,
# Flow fb20a266; ubox0#248 merged with one suite red, disclosed but tracked nowhere). The one exception: a docs-only PR
# with no executable file may say --suite none, and still needs --gate-rc 0. A fake `gh` serves the PR, its file list and
# its git tree through the script's own --jq; nothing is merged or posted for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmgl.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
export DREAMTEAM_LEDGER_ROOT="$t/no-ledger-root"   # the merge ledger never reaches a real ~/Projects tree (dt#861 r1 N2)
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
case "$*" in
  *"/compare/main...$HEAD"*) jq -r "$q" "$T/compare.json" ;;
  *"/git/trees/$HEAD?recursive=1"*) [ -f "$T/tree.json" ] || { echo '{"message":"Not Found"}'; exit 1; }; jq -r "$q" "$T/tree.json" ;;
  *"/issues/7/comments"*) jq -n --arg b "$SS" '[{author_association: "OWNER", body: $b}]' | jq -r "$q" ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tmerged\t9999999999999999999999999999999999999999\n' ;;
  *".commit.tree.sha"*) echo 7777777777777777777777777777777777777777 ;;
  *"/pulls/7/files"*) jq '.files' "$T/compare.json" | jq -r "$q" ;;
  *"--jq .changed_files"*) jq '.files | length' "$T/compare.json" ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;   # main's base check reads the default branch in the same answer
  *"/commits/main"*) echo 8888888888888888888888888888888888888888 ;;
esac
FAKE
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "$T/lgs-args"\n' > "$t/lgs"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"
chmod +x "$t/gh" "$t/lgs" "$t/gate"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD")
export T="$t" HEAD SS DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs"
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
run(){ : > "$t/calls"; rm -f "$t/lgs-args"; out=$(timeout -k 5 "$LIM" bash "$M" "$@" o/r 7 2>&1); rc=$?; spun; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }
# pr MODE:PATH… : the PR changes these paths; mode "gone" = deleted, "PATH<OLD" = renamed from OLD (which is gone)
pr(){
  local a m p g=""; : > "$t/f"; : > "$t/e"; echo '100755 run.sh' >> "$t/e"
  for a in "$@"; do m=${a%%:*}; p=${a#*:}; echo "$p" >> "$t/f"; if [ "$m" = gone ]; then g="$g$p|"; else echo "$m ${p%%<*}" >> "$t/e"; fi; done
  jq -Rn --arg g "|$g" '{files: [inputs | split("<") | . as $n | {filename: .[0], status: (if $g | contains("|" + $n[0] + "|") then "removed" else "modified" end)} + (if .[1] then {previous_filename: .[1]} else {} end)]}' < "$t/f" > "$t/compare.json"
  jq -Rn '{truncated: false, tree: [inputs | {mode: .[0:6], path: .[7:]}]}' < "$t/e" > "$t/tree.json"
}

# ── refusal 1: --gated-sha without the gate's rc or its suite, on an ordinary PR ──
pr 100644:src/app.py
for a in "" "--gate-rc 0" "--suite x" "--dry-run" "--dry-run --gate-rc 0"; do
  # shellcheck disable=SC2086  # the flags split on purpose
  run --gated-sha "$HEAD" $a
  [ "$rc" = 2 ] && [ ! -s "$t/calls" ] && grep -qF -- "--gated-sha $HEAD --gate-rc 0 --suite" <<<"$out" && grep -q "o/r 7" <<<"$out" \
    && ok "an ordinary PR, --gated-sha with '${a:-nothing}': refused before any API call, the allowed form named" || bad "missing '$a' [$rc $out]"
done
run --gated-sha "$HEAD" --gate-rc 1 --suite "make test"; [ "$rc" = 2 ] && [ ! -s "$t/calls" ] && ok "a red suite (rc 1) is refused before any API call" || bad "red [$rc $out]"
run --gated-sha "$HEAD" --gate-rc 0 --suite "make test"; [ "$rc" = 0 ] && merged && ! grep -q "git/trees" "$t/calls" && ok "control: rc 0 and a named suite merge; no tree is read" || bad "control [$rc $out]"
run; [ "$rc" = 0 ] && merged && ok "control: a merge on the CI gate needs neither" || bad "ci [$rc $out]"

# ── refusal 2: --suite none on a PR that is not docs only ──
none(){ run --gated-sha "$HEAD" --gate-rc 0 --suite "${S-none}"; }
refused(){ local l=$1 w=$2; shift 2; pr "$@"; none; [ "$rc" = 2 ] && ! merged && grep -q "docs-only PR with no executable file" <<<"$out" && grep -qF -- "  $w" <<<"$out" \
  && ok "--suite none refused: $l" || bad "none: $l [$rc $out]"; }
refused "one code file beside a document"      src/app.py               100644:README.md 100644:src/app.py
refused "an executable .md"                    "docs/x.md (mode 100755)" 100755:docs/x.md
refused "a symlink named .md"                  "docs/x.md (mode 120000)" 120000:docs/x.md
refused "a script under docs/"                 docs/gen.py              100644:docs/gen.py
refused "a script renamed to a document"       tool.sh                  "100644:docs/tool.md<tool.sh"
refused "a deleted script"                     old.sh                   gone:old.sh
refused "requirements.txt"                     requirements.txt         100644:requirements.txt
refused "an SVG (it can hold a script)"        docs/a.svg               100644:docs/a.svg
refused "a file with no extension"             docs/Makefile            100644:docs/Makefile
refused "a document on a sensitive path"       hooks/README.md          100644:hooks/README.md
for f in skills/x/SKILL.md agents/a.md commands/c.md output-styles/lane.md CLAUDE.md AGENTS.md sub/CLAUDE.local.md; do refused "what agents run on: $f" "$f" "100644:$f"; done
for w in None "  none  " NONE "none (docs only)" none. "(none)" $'none\u00a0' "none: docs"; do S=$w refused "spelled '$w'" src/app.py 100644:src/app.py; done
# names as GitHub sends them, control characters included (Oracle r1 on dreamteam 815): prj FILES-JSON TREE-JSON,
# the tree in git's order (the plain name first)
prj(){ jq -n --argjson f "$1" '{files: $f}' > "$t/compare.json"; jq -n --argjson e "$2" '{truncated: false, tree: $e}' > "$t/tree.json"; }
refusedj(){ prj "$3" "$4"; none; [ "$rc" = 2 ] && ! merged && grep -q "docs-only PR with no executable file" <<<"$out" && grep -qF -- "$2" <<<"$out" \
  && ok "--suite none refused: $1" || bad "json: $1 [$rc $out]"; }
refusedj "an executable whose name ends in a newline, beside the plain name" 'docs/a.md\n' \
  '[{"filename":"docs/a.md\n"}]' '[{"mode":"100644","path":"docs/a.md"},{"mode":"100755","path":"docs/a.md\n"}]'
for m in 100755 120000; do
  refusedj "a newline inside a name, mode $m, beside both plain halves" 'docs/a.md\nb.md' \
    '[{"filename":"docs/a.md\nb.md"}]' '[{"mode":"100644","path":"b.md"},{"mode":"100644","path":"docs/a.md"},{"mode":"'$m'","path":"docs/a.md\nb.md"}]'
done
refusedj "a tree name that forges the line of an executable" 'docs/x.md (mode 100755)' \
  '[{"filename":"docs/x.md"}]' '[{"mode":"100644","path":"a.md\n100644 docs/x.md"},{"mode":"100644","path":"a.md\n100644 \"docs/x.md"},{"mode":"100755","path":"docs/x.md"}]'
# bytes that are not UTF-8 all arrive as U+FFFD, so two files can carry one name: no such name is a document (Oracle r2)
for m in 100755 120000; do
  refusedj "a lossy name shared with a plain file, mode $m" 'docs/a.txt' \
    '[{"filename":"\ufffd/docs/a.txt"}]' '[{"mode":"100644","path":"\ufffd/docs/a.txt"},{"mode":"'$m'","path":"\ufffd/docs/a.txt"}]'
done
refusedj "a changed document the head's tree does not list" "docs/x.md (not in the head's tree)" \
  '[{"filename":"docs/x.md","status":"modified"}]' '[{"mode":"100644","path":"README.md"}]'
jq -n '{files: [range(301) | {filename: "docs/n\(.).md"}]}' > "$t/compare.json"; jq '{truncated: false, tree: [.files[] | {mode: "100644", path: .filename}]}' "$t/compare.json" > "$t/tree.json"; none
[ "$rc" = 2 ] && ! merged && grep -q "over 300 files" <<<"$out" && ok "--suite none refused over 300 files: that list has no count to hold it to" || bad "301 [$rc $out]"
jq -n '{files: [range(300) | {filename: "docs/n\(.).md"}]}' > "$t/compare.json"; jq '{truncated: false, tree: [.files[] | {mode: "100644", path: .filename}]}' "$t/compare.json" > "$t/tree.json"; none
[ "$rc" = 0 ] && merged && ok "control: 300 plain documents merge with --suite none" || bad "300 [$rc $out]"
S="none/run.sh"; refused "a label that begins with none, and the refusal says so" "src/app.py" 100644:src/app.py; unset S
grep -qF "'none/run.sh' is read as none" <<<"$out" && ok "the refusal quotes the label it read as none" || bad "label [$out]"
pr 100644:src/app.py; run --gated-sha "$HEAD" --gate-rc 0 --suite "nonesuch-tests"
[ "$rc" = 0 ] && merged && ! grep -q "git/trees" "$t/calls" && ok "control: a suite whose name only begins with those letters is a suite" || bad "nonesuch [$rc $out]"
pr 100644:src/app.py; run --dry-run --gated-sha "$HEAD" --gate-rc 0 --suite none
[ "$rc" = 2 ] && ! grep -q "DRY RUN: would merge" <<<"$out" && ok "a dry run refuses it the same way" || bad "dry none [$rc $out]"

# ── the exception: docs only, nothing executable ──
allowed(){ local l=$1; shift; pr "$@"; none; [ "$rc" = 0 ] && merged && grep -qx "none (docs only)" "$t/lgs-args" && ok "--suite none merges: $l" || bad "docs: $l [$rc $out]"; }
allowed "Markdown, text and a picture under docs/" 100644:README.md 100644:docs/a/b.txt 100644:docs/p.png 100644:sub/docs/n.rst
allowed "a deleted document"                       gone:docs/old.md
allowed "a renamed document"                       "100644:docs/new.md<docs/old.md"
allowed "a name with a space"                      "100644:docs/a note.md"
run --gated-sha "$HEAD" --suite none; [ "$rc" = 2 ] && ! merged && ok "docs only, --suite none without --gate-rc: refused" || bad "docs no rc [$rc $out]"

# ── a tree that cannot be read whole proves nothing about modes ──
pr 100644:README.md; rm "$t/tree.json"; none; [ "$rc" = 3 ] && ! merged && ok "an unreadable tree refuses (exit 3)" || bad "no tree [$rc $out]"
pr 100755:README.md; jq '.truncated = true | .tree = []' "$t/tree.json" > "$t/x" && mv "$t/x" "$t/tree.json"; none
[ "$rc" = 3 ] && ! merged && ok "a truncated tree refuses (exit 3)" || bad "truncated [$rc $out]"

[ "$fails" = 0 ] && echo "pr-merge-gate-line: all ok" || echo "pr-merge-gate-line: $fails FAILED"
exit "$fails"
