#!/usr/bin/env bash
# Mutation run for the post-compaction checklist and the last-compaction stamp (plan FRICTION 266) against
# tests/test-compaction-stamp.sh. By hand, not under run.sh. Each mutant is applied to a COPY of scripts/, hooks/ and the
# suite in a temp tree, never the real files. An unmutated BASELINE runs first and must pass. A mutant is RED only when
# the suite exits 1 with at least one FAIL line and its summary line; NOT APPLIED (its text is not found exactly once),
# SURVIVED (rc 0) and BROKEN (anything else, a timeout too) are problems.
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
M = {
 "M01 any session id is a file name":   (S, '[[ "$sid" =~ ^[A-Za-z0-9_-]{1,128}$ ]] ||', '[ -n "$sid" ] ||'),
 "M02 a symlinked stamp dir is used":   (S, '[ ! -L "$dir" ] || say "$dir is a symlink; no stamp"', 'true'),
 "M03 mv without -T":                   (S, 'mv -fT -- "$tmp"', 'mv -f -- "$tmp"'),
 "M04 mode left at mktemp's 0600":      (S, ' && chmod 0644 -- "$tmp"', ''),
 "M05 no prune":                        (S, '-mtime "+$((days - 1))"', '-mtime +99999'),
 "M06 prune a day early":               (S, '-mtime "+$((days - 1))"', '-mtime "+$((days - 2))"'),
 "M07 COMPACT_STAMP_DAYS ignored":      (S, 'days="${COMPACT_STAMP_DAYS:-30}"', 'days=30'),
 "M08 old temps not pruned":            (S, " -o \\( -name '.stamp.*' -mmin +10 \\)", ""),
 "M09 temp left on a refused write":    (S, '  rm -f -- "$tmp"; say "couldn\'t write $dir/$sid.json"', '  say "couldn\'t write $dir/$sid.json"'),
 "M10 no stamp on PostCompact":         (G, '    compaction_stamp >/dev/null || true\n', ''),
 "M11 SessionStart from any source":    (G, "[ \"$(jf '.source')\" = compact ] || exit 0", 'true'),
 "M12 checklist only as systemMessage": (G, '\'{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": $ctx}}\'', '\'{"systemMessage": $ctx}\''),
 "M13 the cwd, not the git top level":  (G, 'top="$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null)" || top=""', 'top=""'),
 "M14 control characters kept":         (G, "clean() { printf '%s' \"$1\" | tr -d '\\000-\\037\\177' | cut -c1-200; }", "clean() { printf '%s' \"$1\"; }"),
 "M15 HANDOFFs oldest first":           (G, '| sort -rn |', '| sort -n |'),
 "M16 no checklist for the person":     (G, 'Before acting: $(checklist | tr \'\\n\' \' \')', 'Before acting:'),
 "M17 no CLAUDE.md fallback line":      (G, '  else echo "2. No CLAUDE.md at $(clean "$top"): read the project\'s README before acting."; fi', '  fi'),
 "M18 hooks.json: no compact start":    (H, '"matcher": "compact",', '"matcher": "startup",'),
}
if sys.argv[1] == "--list":
    print("\n".join(M)); sys.exit(0)
root, name = pathlib.Path(sys.argv[1]), sys.argv[2]
f, a, b = M[name]
p = root / f; s = p.read_text()
if s.count(a) != 1:
    print(f"found {s.count(a)} times in {f}"); sys.exit(1)
p.write_text(s.replace(a, b))
PY

mk() {
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/tests"
  cp -a "$ROOT/scripts" "$ROOT/hooks" "$WORK/t/"
  cp "$ROOT/config.json" "$WORK/t/" 2>/dev/null || true
  cp "$ROOT/tests/test-compaction-stamp.sh" "$WORK/t/tests/"
}
suite() { # RC 0 = passed; 1 = failed by its own FAIL lines and summary; anything else = BROKEN (rc 99)
  local r
  OUT="$(timeout -k 5 180 bash "$WORK/t/tests/test-compaction-stamp.sh" </dev/null 2>&1)"; r=$?
  if [ "$r" -eq 0 ]; then RC=0
  elif [ "$r" -eq 1 ] && grep -q '^FAIL:' <<<"$OUT" && grep -q '^compaction-stamp: [0-9]* passed, [1-9][0-9]* failed$' <<<"$OUT"; then RC=1
  else RC=99; fi
}

mk; suite
if [ "$RC" -ne 0 ]; then echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep -E 'FAIL' | head; exit 2; fi
echo "BASELINE: $(printf '%s\n' "$OUT" | tail -n 1)"
red=0 problems=0 n=0
while IFS= read -r name; do
  n=$((n+1)); mk
  why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; arc=$?
  if [ "$arc" -ne 0 ]; then echo "$name: NOT APPLIED ($why)"; problems=$((problems+1)); continue; fi
  suite
  if [ "$RC" -eq 1 ]; then
    red=$((red+1)); echo "$name: RED ($(grep -c '^FAIL' <<<"$OUT") failing; first: $(grep -m1 '^FAIL' <<<"$OUT" | cut -c1-110))"
  elif [ "$RC" -eq 0 ]; then echo "$name: SURVIVED"; problems=$((problems+1))
  else echo "$name: BROKEN (rc $RC)"; problems=$((problems+1)); fi
done < <(python3 -B "$WORK/apply.py" --list)
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
