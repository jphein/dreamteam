#!/usr/bin/env bash
# Mutation run for the one-merger-per-repo check of scripts/pr-merge.sh (docs/MANAGEMENT.md practice 11, Flow 54bd268f)
# against tests/test-pr-merge-merger.sh. By hand, not under run.sh. Each mutant is applied to a COPY of pr-merge.sh,
# mergers.conf and the suite in a temp tree, never the real files. An unmutated BASELINE runs first and must pass. A
# mutant is RED only when the suite exits 1 with at least one FAIL line; NOT APPLIED (its text is not found exactly
# once), SURVIVED (rc 0) and BROKEN (anything else, a timeout too) are problems. PERTURB_ONLY=<ERE> picks mutants.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-$HOME/.cache}/prmm-perturb.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
G = "scripts/pr-merge.sh"
C = "scripts/mergers.conf"
M = {
 "P01 no merger check":              (G, 'if [ -n "$merger" ] && [ "${AGENT_MAIL_FROM-}" != "$merger" ]; then', 'if false; then'),
 "P02 an unnamed caller passes":     (G, 'if [ -n "$merger" ] && [ "${AGENT_MAIL_FROM-}" != "$merger" ]; then',
                                         'if [ -n "$merger" ] && [ -n "${AGENT_MAIL_FROM-}" ] && [ "${AGENT_MAIL_FROM-}" != "$merger" ]; then'),
 "P03 repo matched case-blind no more": (G, '[ "${mrepo,,}" = "${repo,,}" ] && merger=$mlane', '[ "$mrepo" = "$repo" ] && merger=$mlane'),
 "P04 a lane prefix is the merger":  (G, 'if [ -n "$merger" ] && [ "${AGENT_MAIL_FROM-}" != "$merger" ]; then',
                                         'if [ -n "$merger" ] && [[ "${AGENT_MAIL_FROM-}" != "$merger"* ]]; then'),
 "P05 unreadable map reads as empty": (G, 'echo "NOT MERGED: the merger map $MERGERS cannot be read (docs/MANAGEMENT.md practice 11)" >&2; exit 3', 'map=""'),
 "P06 a repo listed twice passes":   (G, 'echo "NOT MERGED: the merger map $MERGERS lists $mrepo twice" >&2; exit 3 ;; esac', ': ;; esac'),
 "P07 a line without a lane passes": (G, 'if [ -z "$mlane" ] || [ -n "$mrest" ]; then', 'if false; then'),
 "P08 the refusal exits 0":          (G, '  exit 7\nfi\n', '  exit 0\nfi\n'),
 "P09 a dry run is exempt":          (G, 'if [ -n "$merger" ] && [ "${AGENT_MAIL_FROM-}" != "$merger" ]; then',
                                         'if [ "$DRY" = 0 ] && [ -n "$merger" ] && [ "${AGENT_MAIL_FROM-}" != "$merger" ]; then'),
 "P10 the default map is elsewhere": (G, 'MERGERS="${DREAMTEAM_MERGERS:-$HERE/mergers.conf}"', 'MERGERS="${DREAMTEAM_MERGERS:-$HERE/mergers.cfg}"'),
 "P11 the merger is not named":      (G, 'echo "NOT MERGED: $repo is merged by $merger only (scripts/mergers.conf), not by $AGENT_MAIL_FROM." >&2',
                                         'echo "NOT MERGED: $repo is not yours to merge." >&2'),
 "P12 the shipped map lacks dreamteam": (C, 'jphein/dreamteam       teamclaude\n', ''),
 "P13 the shipped map names another merger": (C, 'jphein/claude-config   nebula-management', 'jphein/claude-config   teamclaude'),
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
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/scripts" "$WORK/t/tests"
  cp "$ROOT/scripts/pr-merge.sh" "$ROOT/scripts/mergers.conf" "$WORK/t/scripts/"
  cp "$ROOT/tests/test-pr-merge-merger.sh" "$WORK/t/tests/"
}
suite() { # RC 0 = passed; 1 = failed by its own FAIL lines; 99 = BROKEN
  OUT="$(timeout -k 5 120 bash "$WORK/t/tests/test-pr-merge-merger.sh" </dev/null 2>&1)"; local r=$?
  if [ "$r" -eq 0 ]; then RC=0
  elif [ "$r" -eq 1 ] && grep -q '^FAIL:' <<<"$OUT" && grep -qE '^pr-merge-merger: [1-9][0-9]* failed$' <<<"$OUT"; then RC=1
  else RC=99; fi
}

mk; suite
if [ "$RC" -ne 0 ]; then echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep -E 'FAIL' | head; exit 2; fi
echo "BASELINE: passed"
names="$(python3 -B "$WORK/apply.py" --list)"
if [ -n "${PERTURB_ONLY:-}" ]; then
  names="$(grep -E -- "$PERTURB_ONLY" <<<"$names")" || { echo "PERTURB_ONLY: no mutant matches '$PERTURB_ONLY'; nothing was judged"; exit 2; }
fi
n=0; red=0; problems=0
while IFS= read -r name; do
  n=$((n+1)); mk
  why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; arc=$?
  if [ "$arc" -ne 0 ]; then echo "$name: NOT APPLIED ($why)"; problems=$((problems+1)); continue; fi
  suite
  if [ "$RC" -eq 1 ]; then
    red=$((red+1)); echo "$name: RED ($(grep -c '^FAIL' <<<"$OUT") failing; first: $(grep -m1 '^FAIL' <<<"$OUT" | cut -c1-110))"
  elif [ "$RC" -eq 0 ]; then echo "$name: SURVIVED"; problems=$((problems+1))
  else echo "$name: BROKEN (rc $RC)"; problems=$((problems+1)); fi
done <<< "$names"
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
