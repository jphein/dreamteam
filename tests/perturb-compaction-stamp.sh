#!/usr/bin/env bash
# Mutation run for the post-compaction checklist and the last-compaction stamp (plan FRICTION 266) against
# tests/test-compaction-stamp.sh. By hand, not under run.sh. Each mutant is applied to a COPY of scripts/, hooks/ and the
# suite in a temp tree, never the real files. A mutant is one or more edits, each of whose text must be found exactly
# once (else NOT APPLIED). An unmutated BASELINE runs first and must pass. A mutant is RED only when the suite exits 1
# with its summary line and a FAIL line that STARTS WITH the assertion named for that mutant; a mutant named with no
# assertion ("-") needs any FAIL line. RED BY ANOTHER ASSERTION (the named one did not fail), SURVIVED (rc 0) and BROKEN
# (anything else, a timeout too) are problems.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-$HOME/.cache}/cs-perturb.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
S = "scripts/compaction-stamp.sh"
G = "scripts/compact-guard.sh"
H = "hooks/hooks.json"
PRECHECK = 'if [ -e "$dest" ] || [ -L "$dest" ]; then is_stamp "$dest" "$sid" || say "$dest is there and is not a stamp; not replaced"; fi\n'
# name: (the assertion that must fail, or None for any FAIL line; [(file, text, replacement), ...])
M = {
 "M01 any session id is a file name":   (None, [(S, '[[ "$sid" =~ ^[A-Za-z0-9_-]{1,128}$ ]] ||', '[ -n "$sid" ] ||')]),
 "M02 a symlinked stamp dir is used (both checks gone)": ("stamp dir a symlink: written through", [
     (S, '[ ! -L "$dir" ] || say "$dir is a symlink; no stamp"', 'true'),
     (S, '[ -d "$dir" ] && [ ! -L "$dir" ] || say', '[ -d "$dir" ] || say')]),
 "M03 mv without -T and no stamp check": ("a directory at the name", [
     (S, PRECHECK, ''),
     (S, 'mv -fT -- "$tmp" "$dest"', 'mv -f -- "$tmp" "$dest"')]),
 "M04 mode left at mktemp's 0600":      (None, [(S, ' && chmod 0644 -- "$tmp"', '')]),
 "M05 no prune":                        ("prune: 31-day stamp kept", [(S, '[ $((now - m)) -ge $((days * 86400)) ]', 'false')]),
 "M06 prune a day early":               ("prune: 29-day stamp removed", [(S, '$((days * 86400))', '$(((days - 1) * 86400))')]),
 "M07 COMPACT_STAMP_DAYS ignored":      ("COMPACT_STAMP_DAYS=2", [(S, 'days="${COMPACT_STAMP_DAYS:-30}"', 'days=30')]),
 "M08 old temps not pruned":            ("prune: temps", [(S, '[ $((now - m)) -gt 600 ]', 'false')]),
 "M09 temp left on a refused write":    ("refused write", [(S, '  rm -f -- "$tmp"; say "couldn\'t write $dest"', '  say "couldn\'t write $dest"')]),
 "M10 no stamp on PostCompact":         (None, [(G, '    compaction_stamp >/dev/null || true\n', '')]),
 "M11 SessionStart from any source":    (None, [(G, "[ \"$(jf '.source')\" = compact ] || exit 0", 'true')]),
 "M12 checklist only as systemMessage": (None, [(G, '\'{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": $ctx}}\'', '\'{"systemMessage": $ctx}\'')]),
 "M13 the cwd, not the git top level":  ("line 1", [(G, 'top="$(bounded git -C "$CWD" rev-parse --show-toplevel 2>/dev/null)" || top=""', 'top=""')]),
 "M14 control characters kept":         ("unicode controls", [(G, 'gsub($re; "") | ', '')]),
 "M15 HANDOFFs oldest first":           ("line 4", [(G, 'sort -z -rn', 'sort -z -n')]),
 "M16 no checklist for the person":     (None, [(G, 'Before acting:\n$(checklist)', 'Before acting:')]),
 "M17 no CLAUDE.md fallback line":      ("no md", [(G, '  else echo "2. No CLAUDE.md at this top level (below): read the project\'s README before acting."; fenced "$(jstr "$ctop")"; fi', '  fi')]),
 "M18 hooks.json: no compact start":    (None, [(H, '"matcher": "compact",', '"matcher": "startup",')]),
 "M19 any file at the name is replaced": ("non-stamp at the name", [(S, PRECHECK, '')]),
 "M20 prune by name, content unchecked": ("prune: non-stamp .json removed", [(S, ' && is_stamp "$f" "${b%.json}"', '')]),
 "M21 prune any *.json name":           ("prune: bad name removed", [(S, '[[ "$b" =~ ^[A-Za-z0-9_-]{1,128}\\.json$ ]] && ', '')]),
 "M22 days over 3650 reset to 30":      ("COMPACT_STAMP_DAYS=99999", [(S, 'then days=3650;', 'then days=30;')]),
 "M23 days under 1 reset to 30":        ("COMPACT_STAMP_DAYS=0", [(S, 'then days=1; fi', 'then days=30; fi')]),
 "M24 prune errors silent":             ("prune error", [(S, '[ "$fails" = 0 ] || say "couldn\'t prune $fails old file(s) in $dir"', 'true')]),
 "M25 only Cc controls stripped":       ("unicode controls", [(G, "CTRL_RE='[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]'", "CTRL_RE='[\\p{Cc}]'")]),
 "M26 --wing value not shell-quoted":   ("command-shaped basename", [(G, 'printf \'%q\' "$proj"', 'printf \'%s\' "$proj"')]),
 "M27 paths not delimited":             ("quote in a path", [(G, "'$v | tojson'", "'$v'")]),
 "M28 HANDOFF records split on newlines": ("HANDOFF newline", [
     (G, "-printf '%T@ %p\\0'", "-printf '%T@ %p\\n'"),
     (G, 'sort -z -rn', 'sort -rn'),
     (G, 'head -z -n 3', 'head -n 3'),
     (G, "read -r -d '' f", 'read -r f')]),
 "M29 no shared deadline":              ("hung git", [(G, 'timeout -k 0.3 "$SECS" "$@"; }', '"$@"; }')]),
 "M30 the HANDOFF sort unbounded":      ("hung sort", [(G, '| timeout -k 0.3 "$SECS" sort -z -rn', '| sort -z -rn')]),
 "M31 values outside a fence":          ("backtick in a name", [(G, 'printf \'%s\\n\' "$f" "$@" "$f"', 'printf \'%s\\n\' "$@"')]),
 "M32 fence not longer than a backtick run": ("backtick in a name", [(G, 'while [[ "$l" == *"$f"* ]]; do f="$f\\`"; done', ':')]),
 "M33 temps pruned by name, content unchecked": ("prune: unrelated .stamp file", [(S, ' && is_stamp "$f" "" ||', ' ||')]),
 "M34 a temp's session id unchecked":   ("prune: unrelated .stamp file", [(S, 'then (.session_id | test("\\\\A[A-Za-z0-9_-]{1,128}\\\\z"))', 'then true')]),
 "M38 a temp's session id anchors not absolute": ("prune: newline session id temp removed", [(S, 'test("\\\\A[A-Za-z0-9_-]{1,128}\\\\z")', 'test("^[A-Za-z0-9_-]{1,128}$")')]),
 "M35 stamp launcher off the deadline": ("hung stamp hostname", [(G, '_now; ms=$(( (DEADLINE - _ms) / 2 )); [ "$ms" -le 3000 ] || ms=3000', '_now; ms=3000')]),
 "M36 stamp's tmux lookup off the deadline": ("stamp alone, hung tmux", [(S, '[ "$r" -ge "$tl" ] || tl=$r', 'true')]),
 "M37 PreCompact roster on the deadline": ("delayed PreCompact roster", [(G, 'if [ "$EVENT" = PreCompact ]; then bash', 'if false; then bash')]),
}
if sys.argv[1] == "--list":
    for k, (label, _) in M.items():
        print(f"{k}\t{label or '-'}")
    sys.exit(0)
root = pathlib.Path(sys.argv[1])
if sys.argv[2] == "--count":   # every edit's text, counted in the unmutated tree; nothing is written
    bad = 0
    for k, (_, edits) in M.items():
        for f, a, _b in edits:
            c = (root / f).read_text().count(a)
            if c != 1:
                bad += 1; print(f"ANCHOR {c}: {k} ({f})")
    print(f"mutants {len(M)}, edits {sum(len(e) for _, e in M.values())}, anchors not exactly once: {bad}")
    sys.exit(1 if bad else 0)
name = sys.argv[2]
_, edits = M[name]
text = {}
for f, a, b in edits:
    s = text.get(f) or (root / f).read_text()
    if s.count(a) != 1:
        print(f"found {s.count(a)} times in {f}"); sys.exit(1)
    text[f] = s.replace(a, b)
for f, s in text.items():
    (root / f).write_text(s)
PY

if [ "${1:-}" = --count ]; then python3 -B "$WORK/apply.py" "$ROOT" --count; exit $?; fi

mk() {
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/tests"
  cp -a "$ROOT/scripts" "$ROOT/hooks" "$WORK/t/"
  cp "$ROOT/config.json" "$WORK/t/" 2>/dev/null || true
  cp "$ROOT/tests/test-compaction-stamp.sh" "$WORK/t/tests/"
}
suite() { # RC 0 = passed; 1 = failed by its own FAIL lines and summary; anything else = BROKEN (rc 99)
  local r
  OUT="$(timeout -k 5 300 bash "$WORK/t/tests/test-compaction-stamp.sh" </dev/null 2>&1)"; r=$?
  if [ "$r" -eq 0 ]; then RC=0
  elif [ "$r" -eq 1 ] && grep -q '^FAIL:' <<<"$OUT" && grep -q '^compaction-stamp: [0-9]* passed, [1-9][0-9]* failed$' <<<"$OUT"; then RC=1
  else RC=99; fi
}
named_fail() { awk -v l="FAIL: $1" 'index($0, l) == 1 { f = 1 } END { exit !f }' <<<"$OUT"; }

mk; suite
if [ "$RC" -ne 0 ]; then echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep -E 'FAIL' | head; exit 2; fi
echo "BASELINE: $(printf '%s\n' "$OUT" | tail -n 1)"
red=0 problems=0 n=0
while IFS=$'\t' read -r name label; do
  n=$((n+1)); mk
  why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; arc=$?
  if [ "$arc" -ne 0 ]; then echo "$name: NOT APPLIED ($why)"; problems=$((problems+1)); continue; fi
  suite
  if [ "$RC" -eq 1 ] && { [ "$label" = - ] || named_fail "$label"; }; then
    red=$((red+1)); echo "$name: RED ($(grep -c '^FAIL' <<<"$OUT") failing; named: ${label}; first: $(grep -m1 '^FAIL' <<<"$OUT" | cut -c1-100))"
  elif [ "$RC" -eq 1 ]; then echo "$name: RED BY ANOTHER ASSERTION (wanted [$label]; first: $(grep -m1 '^FAIL' <<<"$OUT" | cut -c1-100))"; problems=$((problems+1))
  elif [ "$RC" -eq 0 ]; then echo "$name: SURVIVED"; problems=$((problems+1))
  else echo "$name: BROKEN (rc $RC)"; problems=$((problems+1)); fi
done < <(python3 -B "$WORK/apply.py" --list)
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
