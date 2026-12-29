#!/usr/bin/env bash
# Mutation run for the sha guard, the merge verdict (friction row 2026-11-10 22:5x), the stamp on every merge (Flow 696adf23) and
# where a stamp line may stand, its second read and the dry run's head (xreview dt#637 r1) of scripts/pr-merge.sh against
# tests/test-pr-tools.sh and tests/test-pr-merge-stamp.sh. By hand, not under run.sh. Each mutant is applied to a COPY of
# the three PR scripts and the two suites in a temp tree, never the real files. An unmutated BASELINE runs first and
# must pass both suites. A mutant is RED only when a suite exits 1 with at least one FAIL line; NOT APPLIED (its text is
# not found exactly once), SURVIVED (both suites rc 0) and BROKEN (anything else, a timeout too) are problems.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-$HOME/.cache}/prm-perturb.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
G = "scripts/pr-merge.sh"
M = {
 "M01 any --gated-sha length":          (G, '[[ "$GATED_SHA" =~ ^[0-9a-fA-F]{40}$ ]] ||', 'true ||'),
 "M02 a 7-char prefix is enough":       (G, '[[ "$GATED_SHA" =~ ^[0-9a-fA-F]{40}$ ]]', '[[ "$GATED_SHA" =~ ^[0-9a-fA-F]{7,40}$ ]]'),
 "M03 no hex rule, 40 of anything":     (G, '[[ "$GATED_SHA" =~ ^[0-9a-fA-F]{40}$ ]]', '[[ "$GATED_SHA" =~ ^.{40}$ ]]'),
 "M04 no 40-hex message":               (G, 'echo "pr-merge.sh: --gated-sha needs the full 40-hex head sha (got ${#GATED_SHA} chars', 'echo "pr-merge.sh: --gated-sha is bad (got ${#GATED_SHA} chars'),
 "M05 upper case not folded":           (G, '                     GATED_SHA=${GATED_SHA,,} ;;', '                     ;;'),
 "M06 API head not checked":            (G, '[[ "$headsha" =~ ^[0-9a-f]{40}$ ]] ||', 'true ||'),
 "M07 merge exit code ignored":         (G, 'if [ "$mrc" -ne 0 ] || [ "${mline%%$\'\\t\'*}" != true ]; then', 'if [ "${mline%%$\'\\t\'*}" != true ]; then'),
 "M08 merged:true not required":        (G, 'if [ "$mrc" -ne 0 ] || [ "${mline%%$\'\\t\'*}" != true ]; then', 'if [ "$mrc" -ne 0 ]; then'),
 "M09 GitHub's words not shown":        (G, '"${code:-none reported}" "$body" "$said" "$(pr_state)" >&2\n', '"${code:-none reported}" "" "" "$(pr_state)" >&2\n'),
 "M10 stderr of the call dropped":      (G, 'merr=$(cat "$merr_f" 2>/dev/null); rm', 'merr=""; rm'),
 "M11 refusal exits 0 (the row)":       (G, '"$said" "$(pr_state)" >&2\n  exit 3\n', '"$said" "$(pr_state)" >&2\n  exit 0\n'),
 # Flow 696adf23: every merge needs Sen's stamp at the head, --gated-sha included
 "M12 stamp only for a sensitive PR":   (G, 'if [ "$stamped" != 1 ]; then', 'if [ "$stamped" != 1 ] && [ -n "$hits" ]; then'),
 "M13 --gated-sha skips the stamp":     (G, 'if [ "$stamped" != 1 ]; then', 'if [ "$stamped" != 1 ] && [ -z "$GATED_SHA" ]; then'),
 "M14 a collaborator's line counts":    (G, 'IN("OWNER","MEMBER"))', 'IN("OWNER","MEMBER","COLLABORATOR"))'),
 "M15 unreadable comments read as none": (G, '  || { echo "NOT MERGED: cannot read the comments of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }', '  || true'),
 # xreview dt#637 r1: where a stamp line may stand, the second read, the dry run's head, the pages
 "M16 an indented stamp counts again":  (G, "SIGNED_RE=$'^sen-stamp:", "SIGNED_RE=$'^[[:space:]]*sen-stamp:"),
 "M17 dry run's head re-read dropped":  (G, '  [ "$head3" = "$headsha" ] \\\n', '  true \\\n'),
 "M18 pre-merge re-read dropped":       (G, 'stamp_read || { echo "NOT MERGED: cannot read the comments of $repo#$pr again before the merge (the stamp gate fails closed)" >&2; exit 3; }\n[ "$stamped" = 1 ] || { echo "NOT MERGED: the Sen stamp at ${headsha:0:8} is gone from $repo#$pr (read again before the merge)" >&2; exit 4; }\n', ''),
 "M19 comments not paginated":          (G, '"$GH" api --paginate "repos/$repo/issues/$pr/comments"', '"$GH" api "repos/$repo/issues/$pr/comments"'),
 # xreview dt#637 r2 (r1's awk mutants M20-M23 went with the awk: closer indent, HTML comments, lone CR, lazy quote)
 "M20 text after the stamp counts":     (G, "={0,2})[[:space:]]*$'", "={0,2})([[:space:]]|$)'"),
 # no group in the replacement: bash ERE has no non-capturing group, and one more group moves BASH_REMATCH[1] off the sha
 "M21 text before the stamp counts":    (G, "SIGNED_RE=$'^sen-stamp:", "SIGNED_RE=$'^.*sen-stamp:"),
 "M22 the answer's shape not checked":  (G, '\'if type == "array" and all(.[]; type == "object" and (.author_association | type) == "string" and (.body | type) == "string") then "page", (.[] | select(.author_association | IN("OWNER","MEMBER")) | "c" + (.body | @base64)) else error("unexpected comments answer") end\'', '\'"page", (.[] | select(.author_association | IN("OWNER","MEMBER")) | "c" + (.body | @base64))\''),
 "M23 a NUL in a body dropped":         (G, " | tr '\\0' '?')", ")"),
 "M24 second read before the gate":     (G, [('stamp_read || { echo "NOT MERGED: cannot read the comments of $repo#$pr again before the merge (the stamp gate fails closed)" >&2; exit 3; }\n[ "$stamped" = 1 ] || { echo "NOT MERGED: the Sen stamp at ${headsha:0:8} is gone from $repo#$pr (read again before the merge)" >&2; exit 4; }\n', ''), ('# Gate unless the caller already cleared THIS head.', 'stamp_read || { echo "NOT MERGED: cannot read the comments of $repo#$pr again before the merge (the stamp gate fails closed)" >&2; exit 3; }\n[ "$stamped" = 1 ] || { echo "NOT MERGED: the Sen stamp at ${headsha:0:8} is gone from $repo#$pr (read again before the merge)" >&2; exit 4; }\n# Gate unless the caller already cleared THIS head.')]),
 "M25 dry run's head read first":       (G, [('  head3=$("$GH" api "repos/$repo/pulls/$pr" --jq \'.head.sha\' 2>/dev/null) || head3=""\n', ''), ('stamp_read || { echo "NOT MERGED: cannot read the comments of $repo#$pr again before the merge (the stamp gate fails closed)" >&2; exit 3; }\n[ "$stamped" = 1 ] || { echo "NOT MERGED: the Sen stamp at ${headsha:0:8} is gone from $repo#$pr (read again before the merge)" >&2; exit 4; }\n', '  head3=$("$GH" api "repos/$repo/pulls/$pr" --jq \'.head.sha\' 2>/dev/null) || head3=""\nstamp_read || { echo "NOT MERGED: cannot read the comments of $repo#$pr again before the merge (the stamp gate fails closed)" >&2; exit 3; }\n[ "$stamped" = 1 ] || { echo "NOT MERGED: the Sen stamp at ${headsha:0:8} is gone from $repo#$pr (read again before the merge)" >&2; exit 4; }\n')]),
 # Flow 9358f391: the signed stamp's head check is exact; the mutant lets a fragment of the signed sha anywhere in the head do
 "M26 a fragment anywhere in the head": (G, '[ "$sha" = "${headsha,,}" ] || continue', '[[ "${headsha,,}" == *"${sha:0:7}"* ]] || continue'),
 "M27 any other line skipped":          (G, 'c*) b64=${line#c} ;; *) return 1 ;; esac', 'c*) b64=${line#c} ;; *) continue ;; esac'),
 # friction row 2026-12-26 22:27: the PRs stacked on a branch --delete-branch removes
 "M28 stacked PRs not retargeted":      (G, '  elif ! retarget_stacked; then\n', '  elif false; then\n'),
 "M29 PATCH skipped, move claimed":     (G, 'now=$("$GH" api -X PATCH "repos/$repo/pulls/$n" -f "base=$base" --jq \'.base.ref\' 2>/dev/null) || now=""', 'now=$base'),
 "M30 a failed PATCH still deletes":    (G, 'would close it" >&2; bad=1; fi', 'would close it" >&2; fi'),
 "M31 PATCH answer not checked":        (G, 'if [ "$now" = "$base" ]; then echo "retargeted', 'if [ -n "$now" ]; then echo "retargeted'),
 "M32 a PR on another base moved too":  (G, '    [ "$b" = "$branch" ] || continue\n', '    [ -n "$b" ] || continue\n'),
 "M33 list not filtered by the branch": (G, ' -f "base=$branch" -f per_page', ' -f per_page'),
 "M34 empty list answer accepted":      (G, '    && [ -n "$list" ] \\\n', ''),
 "M35 list answer's shape unchecked":   (G, 'then "page", (.[] | [.number, .base.ref] | @tsv) else error("unexpected pulls answer") end', 'then "page", (.[] | [.number, .base.ref] | @tsv) else "page" end'),
 "M36 kept branch exits 0":             (G, '    XRC=5\n', ''),
 "M37 retargeted to a literal main":    (G, 'pulls/$n" -f "base=$base" --jq \'.base.ref\'', 'pulls/$n" -f "base=main" --jq \'.base.ref\''),
 "M38 cascade calls it a failed merge": ("scripts/cascade.sh", 'if [ "$mrc" -eq 5 ]; then', 'if false; then'),
 # Flow fb20a266 (2026-12-27; 343a0ea8 before it): every --gated-sha needs --gate-rc 0 --suite; --suite none is docs only
 "M39 --gated-sha alone merges":           (G, 'if [ -n "$GATED_SHA" ] && { [ "$HAS_RC" != 1 ] || [ "$HAS_SUITE" != 1 ]; }; then', 'if false; then'),
 "M40 a missing suite says only usage":    (G, '{ [ "$HAS_RC" != 1 ] || [ "$HAS_SUITE" != 1 ]; }', '[ "$HAS_RC" != 1 ]'),
 "M41 a missing rc says only usage":       (G, '{ [ "$HAS_RC" != 1 ] || [ "$HAS_SUITE" != 1 ]; }', '[ "$HAS_SUITE" != 1 ]'),
 "M42 --suite none unchecked":             (G, 'if [[ "${SUITE,,}" =~ ^[^a-z0-9]*none([^a-z0-9]|$) ]]; then', 'if false; then'),
 "M43 None and NONE unchecked":            (G, '"${SUITE,,}" =~', '"${SUITE}" =~'),
 "M44 file names not judged":              (G, 'if ! [[ "$f" =~ $DOCS_RE ]] || ', 'if '),
 "M45 what agents run on counts as docs":  (G, ' || [[ "$f" =~ $AGENT_RE ]]', ''),
 "M46 a sensitive path counts as docs":    (G, ' || grep -qE "$SENSITIVE_RE" <<< "$f"; then', '; then'),
 "M47 modes not judged":                   (G, '"gone "|*" 100644") ;;', '*) ;;'),
 "M48 an executable passes":               (G, '*" 100644") ;;', '*" 100644"|*" 100755") ;;'),
 "M49 a symlink passes":                   (G, '*" 100644") ;;', '*" 100644"|*" 120000") ;;'),
 "M50 a truncated tree is believed":       (G, 'if .truncated == false and (.tree', 'if (.tree'),
 "M51 a red rc accepted":                  (G, '[ "$GATE_RC" = 0 ] || {', 'true || {'),
 # Oracle r1 on dreamteam 815: names and tree paths joined by newlines let a name forge or hide an entry
 "M52 changed names not encoded":          (G, '(.filename | @json), (.previous', '.filename, (.previous'),
 "M53 tree paths not encoded":             (G, '\\(.path | @json)"', '\\"\\(.path)\\""'),
 "M54 an absent path is taken as deleted": (G, '"gone "|*" 100644") ;;', '"gone "|"here "|*" 100644") ;;'),
 "M55 over 300 files not refused":         (G, 'if [ "$nchanged" -gt 300 ]; then', 'if false; then'),
 "M56 only the bare word none checked":    (G, '=~ ^[^a-z0-9]*none([^a-z0-9]|$) ]]', '=~ ^[[:space:]]*none[[:space:]]*$ ]]'),
 "M57 an output style counts as a document": (G, '|commands|output-styles)/', '|commands)/'),
 "M58 a rename's old name not judged":     (G, ', (.previous_filename // empty | \\"gone \\" + @json)) else', ') else'),
 "M59 any directory name above docs/":     (G, '|^([A-Za-z0-9._ -]+/)*docs/', '|^(.*/)?docs/'),
 # Flow 08af72fa (2026-12-27): on a sensitive PR the suite line counts for the head it ran on only
 "M60 a suite line for another head passes": (G, 'if [ -n "$GATED_SHA" ] && [ -n "$hits" ] && [ "$GATED_SHA" != "$headsha" ]; then', 'if false; then'),
 "M61 every moved head refused":             (G, 'if [ -n "$GATED_SHA" ] && [ -n "$hits" ] && [ "$GATED_SHA" != "$headsha" ]; then', 'if [ -n "$GATED_SHA" ] && [ "$GATED_SHA" != "$headsha" ]; then'),
 "M62 a dry run lets it pass":               (G, 'if [ -n "$GATED_SHA" ] && [ -n "$hits" ] && [ "$GATED_SHA" != "$headsha" ]; then', 'if [ -n "$GATED_SHA" ] && [ -n "$hits" ] && [ "$GATED_SHA" != "$headsha" ] && [ "$DRY" -eq 0 ]; then'),
 # friction line 1288 (car-coop#28): a stale changed_files is refreshed once, by a PATCH of the base to itself
 "M63 the refresh PATCH dropped":          (G, 'now=$("$GH" api -X PATCH "repos/$repo/pulls/$pr" -f "base=$base" --jq \'.base.ref\' 2>/dev/null) || now=""\n  [ "$now" = "$base" ] || { echo "NOT MERGED: could not refresh', 'now=$base\n  [ "$now" = "$base" ] || { echo "NOT MERGED: could not refresh'),
 "M64 head not re-read across refresh":    (G, '[ "$head2" = "$headsha" ] || { echo "NOT MERGED: the head of $repo#$pr moved across the refresh', 'true || { echo "NOT MERGED: the head of $repo#$pr moved across the refresh'),
 "M65 a dry run refreshes too":            (G, 'if [ "$DRY" -eq 1 ]; then\n    echo "NOT MERGED: $repo#$pr says', 'if false; then\n    echo "NOT MERGED: $repo#$pr says'),
 "M66 any failed read refreshes":          (G, 'if ! [[ "$cmp_n" =~ ^[0-9]+$ ]] || [ "$cmp_n" = "$nchanged" ]; then', 'if false; then'),
 "M67 no validated read after refresh":    (G, '  read_files || { echo "NOT MERGED: still not', '  true || { echo "NOT MERGED: still not'),
 # dreamteam#810 Oracle N1: the base is read again before the refresh; a retargeted PR is refused, never PATCHed back
 "M68 base not re-read before refresh":    (G, '[ "$base2" = "$base" ] || { echo "NOT MERGED: $repo#$pr was retargeted', 'true || { echo "NOT MERGED: $repo#$pr was retargeted'),
 # cb11 (2026-12-29): every exit between the file list's temp file and its removal removes it (run.sh refuses a leftover)
 "M69 the temp file's EXIT trap dropped":  (G, "trap 'rm -f -- \"$lerr_f\"' EXIT\n", ''),
 # #740 (claude-config#288 / #703): one retry of a failed comments read, its pause clamped (renumbered from M60-M63, taken on main)
 "M70 a long pause not clamped":       (G, '[ "$RETRY_S" -le 30 ] || RETRY_S=3', 'true'),
 "M71 a long digit string not clamped": (G, "''|*[!0123456789]*|???*) RETRY_S=3", "''|*[!0123456789]*) RETRY_S=3"),
 "M74 a locale digit read as a digit":  (G, "''|*[!0123456789]*|???*) RETRY_S=3", "''|*[!0-9]*|???*) RETRY_S=3"),
 "M72 leading zero read as octal":     (G, 'RETRY_S=$((10#${DREAMTEAM_PR_READ_RETRY_S:-3}))', 'RETRY_S=$((${DREAMTEAM_PR_READ_RETRY_S:-3}))'),
 "M73 a failed read never retried":     (G, '  sleep "$RETRY_S"\n  stamp_at_head\n}', '  return 1\n}'),
}
if sys.argv[1] == "--list":
    print("\n".join(M)); sys.exit(0)
root, name = pathlib.Path(sys.argv[1]), sys.argv[2]
f, *rest = M[name]
pairs = rest[0] if len(rest) == 1 else [tuple(rest)]   # one (from, to) or a list of them, applied in order
p = root / f; s = p.read_text()
for a, b in pairs:
    if s.count(a) != 1:
        print(f"found {s.count(a)} times in {f}"); sys.exit(1)
    s = s.replace(a, b)
p.write_text(s)
PY

mk() {
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/scripts" "$WORK/t/tests/lib"
  # the signed stamp (Flow 9358f391): the suites make their throwaway key with tests/lib/sen-stamp-key.sh, and pr-merge.sh
  # reads scripts/lead-stamp.allowed_signers beside itself when DREAMTEAM_STAMP_SIGNERS is unset
  cp "$ROOT/scripts/pr-merge.sh" "$ROOT/scripts/pr-gate.sh" "$ROOT/scripts/cascade.sh" "$ROOT/scripts/lead-stamp.allowed_signers" "$WORK/t/scripts/"
  cp "$ROOT/tests/test-pr-tools.sh" "$ROOT/tests/test-pr-merge-stamp.sh" "$ROOT/tests/test-pr-merge-gate-line.sh" "$WORK/t/tests/"
  cp "$ROOT/tests/lib/sen-stamp-key.sh" "$WORK/t/tests/lib/"
}
suite() { # RC 0 = all passed; 1 = every failing suite failed by its own FAIL lines; anything else = BROKEN (rc 99)
  # each suite under 300 s (#740: the stamp suite's retry rows really pause, 26 s in all; with main's signed rows it ran 123-125 s on a
  # loaded gpu1, and the old 120 s bound read the BASELINE as broken)
  local o1 o2 o3 r1 r2 r3 ok1 ok2 ok3
  o1="$(timeout -k 5 300 bash "$WORK/t/tests/test-pr-tools.sh" </dev/null 2>&1)"; r1=$?
  o2="$(timeout -k 5 300 bash "$WORK/t/tests/test-pr-merge-stamp.sh" </dev/null 2>&1)"; r2=$?
  o3="$(timeout -k 5 300 bash "$WORK/t/tests/test-pr-merge-gate-line.sh" </dev/null 2>&1)"; r3=$?
  OUT="$o1"$'\n'"$o2"$'\n'"$o3"
  # test-pr-tools exits 1 with a SUMMARY line; test-pr-merge-stamp exits with its count of FAILs and says so
  ok1=0; { [ "$r1" -eq 0 ] || { [ "$r1" -eq 1 ] && grep -q '^FAIL:' <<<"$o1" && grep -q '^SUMMARY:' <<<"$o1"; }; } && ok1=1
  ok2=0; { [ "$r2" -eq 0 ] || { grep -q "^pr-merge-stamp: $r2 FAILED$" <<<"$o2" && grep -q '^FAIL:' <<<"$o2"; }; } && ok2=1
  ok3=0; { [ "$r3" -eq 0 ] || { grep -q "^pr-merge-gate-line: $r3 FAILED$" <<<"$o3" && grep -q '^FAIL:' <<<"$o3"; }; } && ok3=1
  if [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$r3" -eq 0 ]; then RC=0
  elif [ "$ok1" -eq 1 ] && [ "$ok2" -eq 1 ] && [ "$ok3" -eq 1 ]; then RC=1
  else RC=99; fi
}

mk; suite
if [ "$RC" -ne 0 ]; then echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep -E 'FAIL' | head; exit 2; fi
echo "BASELINE: $(printf '%s\n' "$OUT" | grep -E '^SUMMARY|pr-merge-(stamp|gate-line):' | tr '\n' ' ')"
red=0 problems=0 n=0
names="$(python3 -B "$WORK/apply.py" --list)" && [ -n "$names" ] || { echo "MUTANT LIST: unreadable or empty; nothing was judged"; exit 2; }
# an argument is a regex: judge only the mutants whose name matches it (so shards can run side by side)
[ $# -eq 0 ] || names="$(grep -E -- "$1" <<<"$names")" || { echo "MUTANT LIST: no name matches '$1'; nothing was judged"; exit 2; }
# PERTURB_ONLY=<ERE> reruns only the mutants whose name matches (the whole list takes ~25 min on a loaded host)
if [ -n "${PERTURB_ONLY:-}" ]; then
  names="$(grep -E -- "$PERTURB_ONLY" <<<"$names")" || { echo "PERTURB_ONLY: no mutant matches '$PERTURB_ONLY'; nothing was judged"; exit 2; }
fi
while IFS= read -r name; do
  n=$((n+1)); mk
  why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; arc=$?
  if [ "$arc" -ne 0 ]; then echo "$name: NOT APPLIED ($why)"; problems=$((problems+1)); continue; fi
  suite
  if [ "$RC" -eq 1 ] && grep -q 'FAIL' <<<"$OUT"; then
    red=$((red+1)); echo "$name: RED ($(grep -c 'FAIL' <<<"$OUT") failing; first: $(grep -m1 'FAIL' <<<"$OUT" | cut -c1-110))"
  elif [ "$RC" -eq 0 ]; then echo "$name: SURVIVED"; problems=$((problems+1))
  else echo "$name: BROKEN (rc $RC)"; problems=$((problems+1)); fi
done <<< "$names"
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
