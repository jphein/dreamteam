#!/usr/bin/env bash
# pr-merge.sh: every merge appends one line to the merged repo's synced tree, scratch/pr-merge/merged-<host>.tsv (time,
# repo, pr, merge sha, the paced user), one file per host so Syncthing never sees two writers, and reminds the merger to
# align a tree with its own .git (realmwatch row 7fb540de, Sen 2026-12-29 22:18: rw#941 merged with no align, and who had
# merged it took a hunt). realmwatch's CHECK tree-behind-head reads every host's file. A fake `gh` serves the PR; nothing
# is merged or posted for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmled.XXXXXX"); trap 'chmod -R u+w "${t:?}" 2>/dev/null; rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
MSHA=9999999999999999999999999999999999999999
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
case "$*" in
  *"/compare/main...$HEAD"*) jq -r "$q" "$T/compare.json" ;;
  *"/git/trees/$HEAD?recursive=1"*) jq -r "$q" "$T/tree.json" ;;
  *"/issues/7/comments"*) jq -n --arg b "$SS" '[{author_association: "OWNER", body: $b}]' | jq -r "$q" ;;
  *"-X PUT"*"/pulls/7/merge"*) if [ -f "$T/refuse" ]; then printf 'false\tnot mergeable\t\n'; else printf 'true\tmerged\t%s\n' "$MSHA"; fi ;;
  *".commit.tree.sha"*) echo 7777777777777777777777777777777777777777 ;;
  *"/pulls/7/files"*) jq '.files' "$T/compare.json" | jq -r "$q" ;;
  *"--jq .changed_files"*) jq '.files | length' "$T/compare.json" ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;
  *"/commits/main"*) echo "$MSHA" ;;
esac
FAKE
printf '#!/bin/sh\nexit 0\n' > "$t/lgs"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"
chmod +x "$t/gh" "$t/lgs" "$t/gate"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD")
jq -n '{files: [{filename: "src/app.py", status: "modified"}]}' > "$t/compare.json"
jq -n '{truncated: false, tree: [{mode: "100644", path: "src/app.py"}]}' > "$t/tree.json"
export T="$t" HEAD MSHA SS DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs" \
  DREAMTEAM_LEDGER_ROOT="$t/projects" DREAMTEAM_LEDGER_HOST=hostA
unset ASK_WHO
L="$t/projects/r/scratch/pr-merge/merged-hostA.tsv"
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
run(){ : > "$t/calls"; out=$(GH_PACED_WHO="${WHO-realmwatch}" timeout -k 5 "$LIM" bash "$M" --gated-sha "$HEAD" --gate-rc 0 --suite "make test" o/r 7 2>&1); rc=$?; spun; }

# ── the ledger line ──
mkdir -p "$t/projects/r"
run
IFS=$'\t' read -r when repo pr sha who < "$L" 2>/dev/null
[ "$rc" = 0 ] && [ "$(wc -l < "$L" 2>/dev/null)" = 1 ] && [ "$repo $pr $sha $who" = "o/r 7 $MSHA realmwatch" ] \
  && [[ "$when" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[-+][0-9]{4}$ ]] && grep -qxF "ledger: $L (realmwatch)" <<<"$out" \
  && ok "a merge appends time, repo, pr, merge sha and the paced user to merged-<host>.tsv" || bad "line [$rc $(cat "$L" 2>&1) $out]"
run
[ "$(wc -l < "$L")" = 2 ] && ok "a second merge appends; the first line stays" || bad "append [$(cat "$L")]"
DREAMTEAM_LEDGER_HOST=hostB run
[ -s "$t/projects/r/scratch/pr-merge/merged-hostB.tsv" ] && [ "$(wc -l < "$L")" = 2 ] && ok "another host writes its own file" || bad "host"

# ── the merger's name: the paced user, else ASK_WHO, else empty; never a tab, space or control character ──
rm -f "$L"; WHO=$'mo ney;\t\e[31m' run
IFS=$'\t' read -r _ _ _ _ who < "$L"; [ "$(awk -F'\t' '{print NF}' "$L")" = 5 ] && [ "$who" = "money31m" ] && ok "a name is reduced to plain characters, five fields kept" || bad "name [$(cat -A "$L")]"
rm -f "$L"; WHO="" ASK_WHO=plan-chat run
IFS=$'\t' read -r _ _ _ _ who < "$L"; [ "$who" = plan-chat ] && ok "ASK_WHO names the merger when GH_PACED_WHO is unset" || bad "ask_who [$(cat "$L")]"
rm -f "$L"; WHO="" run
[ "$(awk -F'\t' '{print NF}' "$L")" = 5 ] && [ -z "$(cut -f5 "$L")" ] && grep -q "merger unnamed" <<<"$out" && ok "no name: the field is empty and the output says so" || bad "noname [$(cat -A "$L") $out]"

# a name with no plain character at all is never written empty (dt#861 r1 N3): ASK_WHO, else the word unknown
rm -f "$L"; WHO=$'\u00e9\u00e0\u00fc\u2192' ASK_WHO=plan-chat run
IFS=$'\t' read -r _ _ _ _ who < "$L"; [ "$who" = plan-chat ] && grep -qF "ledger: $L (plan-chat, the name given had no plain characters)" <<<"$out" \
  && ok "an all-non-ASCII name falls back to ASK_WHO, and says so" || bad "nonascii-ask [$(cat -A "$L") $out]"
rm -f "$L"; WHO=$'\u00e9\u00e0\u00fc\u2192' run
IFS=$'\t' read -r _ _ _ _ who < "$L"; [ "$who" = unknown ] && ok "an all-non-ASCII name with no ASK_WHO is written as unknown" || bad "nonascii-unknown [$(cat -A "$L")]"

# ── the file itself: created 0600; a FIFO, a symlink or a directory there is refused, never waited on or followed ──
rm -f "$L"; run
[ "$(stat -c %a "$L")" = 600 ] && ok "a new ledger file is created 0600" || bad "mode [$(stat -c %a "$L")]"
rm -f "$L"; mkfifo "$L"; s=$SECONDS; run
[ "$rc" = 0 ] && [ $((SECONDS - s)) -lt 30 ] && [ -p "$L" ] && grep -q "^LEDGER NOT WRITTEN: $L: cannot open it: .* (the merge stands)$" <<<"$out" \
  && grep -q "^MERGED " <<<"$out" && ok "a FIFO with no reader: refused at once, one line, the merge stands" || bad "fifo [$rc $((SECONDS - s))s $out]"
exec 7<>"$L"; s=$SECONDS; run; exec 7>&-
[ "$rc" = 0 ] && [ $((SECONDS - s)) -lt 30 ] && grep -qF "LEDGER NOT WRITTEN: $L: not a regular file, refused (the merge stands)" <<<"$out" \
  && ok "a FIFO with a reader: refused as not a regular file, nothing written" || bad "fifo-reader [$rc $out]"
rm -f "$L"; echo "untouched" > "$t/elsewhere"; ln -s "$t/elsewhere" "$L"; run
[ "$rc" = 0 ] && [ "$(cat "$t/elsewhere")" = untouched ] && grep -q "^LEDGER NOT WRITTEN: $L: cannot open it: " <<<"$out" \
  && ok "a symlink at the ledger path is not followed: its target is untouched" || bad "symlink [$rc $(cat "$t/elsewhere") $out]"
rm -f "$L"; mkdir "$L"; run
[ "$rc" = 0 ] && grep -q "^LEDGER NOT WRITTEN: $L: cannot open it: " <<<"$out" && ok "a directory there: refused, the merge stands" || bad "dir [$rc $out]"
rmdir "$L"

# ── every other suite that runs pr-merge.sh points the ledger at its own temp dir, never a real ~/Projects tree (N2) ──
here=$(dirname "$0"); miss=""
for f in "$here"/test-pr-merge-*.sh "$here"/test-pr-tools.sh "$here"/test-cascade-local-gate.sh; do
  [ "$(basename "$f")" = test-pr-merge-ledger.sh ] && continue
  grep -q 'pr-merge' "$f" || continue
  grep -qE '^export DREAMTEAM_LEDGER_ROOT="\$(t|TMP)/' "$f" || miss+=" $(basename "$f")"
done
[ -z "$miss" ] && ok "the other pr-merge suites set a temp ledger root" || bad "unhermetic:$miss"

# ── no tree here, an unwritable tree, a refused merge ──
rm -rf "$t/projects/r"; run
[ "$rc" = 0 ] && [ ! -e "$t/projects/r" ] && grep -q "ledger: skipped (no $t/projects/r on this host)" <<<"$out" && ok "no tree of the repo on this host: skipped and said, nothing created" || bad "notree [$rc $out]"
mkdir -p "$t/projects/r"; chmod 555 "$t/projects/r"; run
[ "$rc" = 0 ] && grep -q "LEDGER NOT WRITTEN" <<<"$out" && ok "a write that fails is said; the merge still exits 0" || bad "ro [$rc $out]"
chmod 755 "$t/projects/r"; touch "$t/refuse"; run
[ "$rc" = 3 ] && [ ! -e "$L" ] && ok "a refused merge writes no line" || bad "refused [$rc $(cat "$L" 2>&1)]"
rm -f "$t/refuse"

# ── the align reminder: only for a tree with its own .git ──
run; ! grep -q "^align:" <<<"$out" && ok "no .git: no align line" || bad "align-none [$out]"
mkdir -p "$t/projects/r/.git"; run
grep -qF "align: $t/projects/r is behind main until aligned: ~/.claude/scripts/align-synced-tree.sh --require-clean $t/projects/r main" <<<"$out" \
  && ok "a tree with .git: the merger is told to align it" || bad "align [$out]"

echo "fails=$fails"; [ "$fails" = 0 ]
