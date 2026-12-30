#!/usr/bin/env bash
# Mutation run for the one-merger-per-repo check of scripts/pr-merge.sh (practice 11 of docs/MANAGEMENT.md, pending as
# dreamteam#868; Flow 54bd268f) against tests/test-pr-merge-merger.sh, and for the stamp order rule (the newest stamp
# wins, only a MERGER line may follow it) against tests/test-pr-merge-stamp.sh. By hand, not under run.sh. Each mutant
# is applied to a COPY of the files in a temp tree, never the real ones. An unmutated BASELINE of both suites runs first
# and must pass. A mutant is RED only when its suite fails by its own FAIL lines; NOT APPLIED (its text is not found
# exactly once), SURVIVED (rc 0) and BROKEN (anything else, a timeout too) are problems. PERTURB_ONLY=<ERE> picks mutants.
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
ML = "merger"   # the suite each mutant is judged by
ST = "stamp"
PASS = '  [ "${AGENT_MAIL_FROM-}" = "$m" ] && return 0'
line = lambda r, l: "%-50s %s\n" % (r, l)
M = {
 "P01 no merger check":                (ML, G, PASS, '  return 0'),
 "P02 an unnamed caller passes":       (ML, G, PASS, '  { [ -z "${AGENT_MAIL_FROM-}" ] || [ "${AGENT_MAIL_FROM-}" = "$m" ]; } && return 0'),
 "P03 repo matched case-blind no more": (ML, G, 'local name=$1 m=${MERGER_OF[${1,,}]-}', 'local name=$1 m=${MERGER_OF[$1]-}'),
 "P04 a lane prefix is the merger":    (ML, G, PASS, '  [[ "${AGENT_MAIL_FROM-}" == "$m"* ]] && return 0'),
 "P05 an unreadable map reads as one entry": (ML, G, 'if ! map=$(cat -- "$MERGERS" 2>/dev/null); then',
                                          'if ! map=$(cat -- "$MERGERS" 2>/dev/null || echo "fallback/x x"); then'),
 "P06 a repo listed twice passes":     (ML, G, '[ -z "${MERGER_OF[${mrepo,,}]+x}" ] || { echo "NOT MERGED: the merger map $MERGERS lists $mrepo twice" >&2; exit 3; }', ':'),
 "P07 a line without a lane passes":   (ML, G, 'if [ -z "$mlane" ] || [ -n "$mrest" ]; then', 'if false; then'),
 "P08 the refusal exits 0":            (ML, G, '  exit 7\n}\nmerger_check "$repo"\n', '  exit 0\n}\nmerger_check "$repo"\n'),
 "P09 a dry run is exempt":            (ML, G, '\nmerger_check "$repo"\n', '\n[ "$DRY" = 1 ] || merger_check "$repo"\n'),
 "P10 the default map is elsewhere":   (ML, G, 'MERGERS="$MAPDIR/mergers.conf"', 'MERGERS="$MAPDIR/mergers.cfg"'),
 "P11 the merger is not named":        (ML, G, 'echo "NOT MERGED: $name is merged by $m only (scripts/mergers.conf), not by $AGENT_MAIL_FROM." >&2',
                                          'echo "NOT MERGED: $name is not yours to merge." >&2'),
 "P12 the shipped map lacks dreamteam": (ML, C, line("jphein/dreamteam", "teamclaude"), ''),
 "P13 the shipped map names another merger": (ML, C, line("jphein/claude-config", "nebula-management"), line("jphein/claude-config", "teamclaude")),
 "P14 an unlisted repo passes":        (ML, G, '    exit 7\n  fi\n' + PASS, '    return 0\n  fi\n' + PASS),
 "P15 an empty map passes":            (ML, G, '[ "${#MERGER_OF[@]}" -gt 0 ] ||', 'true ||'),
 "P16 the override needs no test switch": (ML, G, '[ "${DREAMTEAM_MERGERS_TEST-}" = 1 ] || {', 'true || {'),
 "P17 no check on the full name":      (ML, G, '[ "${fullname,,}" = "${repo,,}" ] || merger_check "$fullname"', ':'),
 "P18 an unreadable full name passes": (ML, G, '[[ "$fullname" =~ ^', '[[ -z "$fullname" || "$fullname" =~ ^'),
 "P19 the map is looked for beside a symlink": (ML, G, 'MAPDIR=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")', 'MAPDIR=$(dirname -- "${BASH_SOURCE[0]}")'),
 "P20 --check-merger checks nothing":  (ML, G, '--check-merger)  CHECK_MERGER=1; shift ;;', '--check-merger)  echo ok; exit 0 ;;'),
 "S01 any comment after the stamp keeps it": (ST, G, '      [ -n "$cand_sha" ] && after=1\n', '      :\n'),
 "S02 the oldest stamp wins":          (ST, G, '      cand_sha=${BASH_REMATCH[1]}; cand_tok=${BASH_REMATCH[2]}; after=0',
                                          '      [ -n "$cand_sha" ] || { cand_sha=${BASH_REMATCH[1]}; cand_tok=${BASH_REMATCH[2]}; }; after=0'),
 "S03 a MERGER line voids the stamp too": (ST, G, '    elif [[ $body =~ $MERGER_LINE_RE ]]; then\n      :\n', '    elif false; then\n      :\n'),
 "S04 a MERGER comment may run to more lines": (ST, G, "( [^\\r\\n]*)?$'", "( .*)?$'"),
 "S05 a voided stamp still merges":    (ST, G, '  if [ "$after" = 1 ]; then voided=1; return 0; fi', '  if [ "$after" = 1 ]; then voided=1; fi'),
}
if sys.argv[1] == "--list":
    print("\n".join(M)); sys.exit(0)
if sys.argv[1] == "--suite":
    print(M[sys.argv[2]][0]); sys.exit(0)
root, name = pathlib.Path(sys.argv[1]), sys.argv[2]
_, f, a, b = M[name]
p = root / f; s = p.read_text()
if s.count(a) != 1:
    print(f"found {s.count(a)} times in {f}"); sys.exit(1)
p.write_text(s.replace(a, b))
PY

mk() {
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/scripts" "$WORK/t/tests/lib" "$WORK/t/workflows" "$WORK/t/skills/dreamteam"
  cp "$ROOT/scripts/pr-merge.sh" "$ROOT/scripts/mergers.conf" "$ROOT/scripts/lead-stamp.allowed_signers" "$WORK/t/scripts/"
  cp "$ROOT/tests/test-pr-merge-merger.sh" "$ROOT/tests/test-pr-merge-stamp.sh" "$WORK/t/tests/"
  cp "$ROOT/tests/lib/sen-stamp-key.sh" "$ROOT/tests/lib/merger-map.sh" "$WORK/t/tests/lib/"
  cp "$ROOT/workflows/merge-cascade.js" "$ROOT/workflows/overnight.js" "$WORK/t/workflows/"
  cp "$ROOT/skills/dreamteam/SKILL.md" "$WORK/t/skills/dreamteam/"
}
suite() { # suite merger|stamp → RC 0 = passed; 1 = failed by its own FAIL lines; 99 = BROKEN
  local f=test-pr-merge-merger.sh ok='^pr-merge-merger: [1-9][0-9]* failed$'
  [ "$1" = stamp ] && { f=test-pr-merge-stamp.sh; ok='^pr-merge-stamp: [1-9][0-9]* FAILED$'; }
  OUT="$(timeout -k 5 300 bash "$WORK/t/tests/$f" </dev/null 2>&1)"; local r=$?
  if [ "$r" -eq 0 ]; then RC=0
  elif [ "$r" -lt 124 ] && grep -q '^FAIL:' <<<"$OUT" && grep -qE "$ok" <<<"$OUT"; then RC=1
  else RC=99; fi
}

for s in merger stamp; do
  mk; suite "$s"
  if [ "$RC" -ne 0 ]; then echo "BASELINE ($s): FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep -E 'FAIL' | head; exit 2; fi
done
echo "BASELINE: passed (both suites)"
names="$(python3 -B "$WORK/apply.py" --list)"
if [ -n "${PERTURB_ONLY:-}" ]; then
  names="$(grep -E -- "$PERTURB_ONLY" <<<"$names")" || { echo "PERTURB_ONLY: no mutant matches '$PERTURB_ONLY'; nothing was judged"; exit 2; }
fi
n=0; red=0; problems=0
while IFS= read -r name; do
  n=$((n+1)); mk
  why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; arc=$?
  if [ "$arc" -ne 0 ]; then echo "$name: NOT APPLIED ($why)"; problems=$((problems+1)); continue; fi
  suite "$(python3 -B "$WORK/apply.py" --suite "$name")"
  if [ "$RC" -eq 1 ]; then
    red=$((red+1)); echo "$name: RED ($(grep -c '^FAIL' <<<"$OUT") failing; first: $(grep -m1 '^FAIL' <<<"$OUT" | cut -c1-110))"
  elif [ "$RC" -eq 0 ]; then echo "$name: SURVIVED"; problems=$((problems+1))
  else echo "$name: BROKEN (rc $RC)"; problems=$((problems+1)); fi
done <<< "$names"
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
