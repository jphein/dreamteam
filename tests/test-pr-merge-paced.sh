#!/usr/bin/env bash
# Tests for Flow 8ec7b781: every GitHub write scripts/pr-merge.sh makes (the merge PUT, the --merged-by comment POST, the
# --delete-branch ref DELETE) goes through scripts/gh-paced.sh beside it, the host-wide write bucket; reads go to gh
# directly. A fake `gh` serves one stamped PR and logs every call; the pacer runs for real with its state in the temp dir.
# A write reaches the fake gh only through the bucket: when the bucket cannot be taken, or there is no pacer beside the
# script, no write reaches gh at all. No network, nothing is merged for real.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmp.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  # the writes first: a POST to the comments path must not be served as the comments read
  *"-X PUT"*"/pulls/7/merge"*) echo true ;;
  *"-X POST"*"/issues/7/comments"*) echo '{"id": 1}' ;;
  *"-X DELETE"*"/git/refs/heads/br"*) exit 0 ;;
  *"/issues/7/comments"*)
    q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
    jq -n --arg b "sen-stamp: $HEAD" '[{author_association: "OWNER", body: $b}]' | jq -r "$q" ;;
  *"/compare/main...$HEAD"*) printf 'src/app.py\n' ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"--jq .merged"*) echo true ;;
  *"/git/ref/heads/br"*) echo "$HEAD" ;;
  *"/pulls/7/files"*) printf 'src/app.py\n' ;;
  # the PR row, with the default branch when the script asks for it (the base check of the default-branch change)
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;
  *"/commits/main"*) echo 1111111111 ;;
esac
FAKE
chmod +x "$t/gh"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
printf 'merged by the lane, gate green\n' > "$t/merged-by.md"
export T="$t" HEAD DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate"
export GH_PACED_STATE="$t/paced" GH_PACED_GAP=0 GH_PACED_PER_WINDOW=100000 GH_PACED_LOCK_WAIT=5 GH_PACED_WHO=test
run(){ : > "$t/calls"; out=$(bash "${SX:-$M}" "$@" o/r 7 2>&1); rc=$?; }
writes(){ grep -cE -- '-X (PUT|POST|DELETE|PATCH)' "$t/calls"; }
paced(){ [ -f "$t/paced/log" ] && wc -l < "$t/paced/log" || echo 0; }

# 1. a merge with --merged-by and --delete-branch: three writes, each one taken from the bucket (one pacer log line each)
rm -rf "$t/paced"; run --merged-by "$t/merged-by.md" --delete-branch
[ "$rc" = 0 ] && [ "$(writes)" = 3 ] && [ "$(paced)" = 3 ] \
  && ok "a merge's three writes (PUT, POST, DELETE) each went through the pacer: three writes, three pacer lines" \
  || bad "paced merge: rc=$rc writes=$(writes) paced=$(paced) out=[$out]"
grep -q $'\tapi PUT\t' "$t/paced/log" 2>/dev/null && grep -q $'\tapi POST\t' "$t/paced/log" && grep -q $'\tapi DELETE\t' "$t/paced/log" \
  && ok "the pacer's log names the PUT, the POST and the DELETE" || bad "pacer kinds: [$(cat "$t/paced/log" 2>/dev/null)]"
[ "$(grep -c . "$t/paced/log" 2>/dev/null)" = "$(writes)" ] && ! grep -qE $'\tapi GET\t' "$t/paced/log" \
  && ok "reads are not taken from the bucket" || bad "reads paced: [$(cat "$t/paced/log" 2>/dev/null)]"

# 2. the bucket cannot be taken (its state dir cannot be made): the merge is refused, exit 3, and no write reaches gh
printf 'x' > "$t/notadir"; GH_PACED_STATE="$t/notadir/paced" run --merged-by "$t/merged-by.md" --delete-branch
[ "$rc" = 3 ] && [ "$(writes)" = 0 ] && grep -qi 'pacer' <<<"$out" && grep -qi 'nothing sent\|NOT MERGED' <<<"$out" \
  && ok "the bucket not taken: NOT MERGED, exit 3, no write reached gh, the pacer named" \
  || bad "bucket refused: rc=$rc writes=$(writes) out=[$out]"

# 3. no pacer beside the script: refused before any write, exit 3, named
mkdir -p "$t/solo"; cp "$M" "$t/solo/pr-merge.sh"
SX="$t/solo/pr-merge.sh" run --merged-by "$t/merged-by.md" --delete-branch
[ "$rc" = 3 ] && [ "$(writes)" = 0 ] && grep -q 'gh-paced.sh' <<<"$out" \
  && ok "no gh-paced.sh beside the script: exit 3, no write reached gh, said by name" \
  || bad "no pacer: rc=$rc writes=$(writes) out=[$out]"

# 4. a dry run sends nothing and needs no bucket
rm -rf "$t/paced"; run --dry-run
[ "$rc" = 0 ] && [ "$(writes)" = 0 ] && [ "$(paced)" = 0 ] && ok "a dry run: no write, nothing taken from the bucket" \
  || bad "dry run: rc=$rc writes=$(writes) paced=$(paced) out=[$out]"

echo "test-pr-merge-paced: $fails failure(s)"
[ "$fails" = 0 ]
