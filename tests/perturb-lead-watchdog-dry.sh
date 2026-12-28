#!/usr/bin/env bash
# dreamteam - tests/perturb-lead-watchdog-dry.sh: one mutant per rule of lead-watchdog.sh --dry-run [--as-if-down]
# (Flow row f5640d41). By hand, not under run.sh. Each mutant is a python string replace on a COPY of the whole working
# tree (every file git lists, tracked or not ignored); a mutant whose pattern is not found exactly once is NOT APPLIED
# and FAILS the runner (it tests nothing); a mutant must turn tests/test-lead-watchdog.sh red. The UNMUTATED copy runs
# first and must be green, else the runner stops.
# Run:  bash tests/perturb-lead-watchdog-dry.sh > log 2>&1; every mutant line must say "red".  ONLY='^D(1|4) ' runs a subset.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-wddry.XXXXXX")
trap 'rm -rf "$work"' EXIT
bad=0

copy() {  # a fresh copy of the working tree at $1
    rm -rf "$1"; mkdir -p "$1"
    ( cd "$here" && git ls-files -z -co --exclude-standard | tar --null -T - -cf - ) | tar -xf - -C "$1"
}
copy "$work/base"
if ! base=$(bash "$work/base/tests/test-lead-watchdog.sh" 2>&1); then
    echo "BASELINE NOT GREEN: the unmutated copy fails; no mutant can be judged:"; grep '^FAIL' <<<"$base" | head -5
    exit 1
fi
echo "baseline: $(tail -1 <<<"$base")"

mutant() {  # <name> <file relative to the repo> <old> <new>
    local name=$1 rel=$2 old=$3 new=$4 m="$work/m" out rc
    [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
    copy "$m"
    if ! python3 -I - "$m/$rel" "$old" "$new" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
    then
        echo "NOT APPLIED: $name"; bad=1; return
    fi
    out=$(bash "$m/tests/test-lead-watchdog.sh" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && grep -q '^FAIL' <<<"$out"; then
        echo "$name: red ($(grep -c '^FAIL' <<<"$out") failing: $(grep '^FAIL' <<<"$out" | cut -c6-70 | tr '\n' ';'))"
    else
        echo "$name: SURVIVED (rc=$rc)"; bad=1
    fi
}

W=scripts/lead-watchdog.sh
mutant "D1 a dry run makes the state and checks dirs" $W '[ "$DRY" = 1 ] || mkdir -p "$STATE" "$CHECKS"' 'mkdir -p "$STATE" "$CHECKS"'
mutant "D2 a dry run writes the check line" $W 'dry "would report: CHECK lead-liveness $1 · $2"; return 0; fi' 'dry "would report: CHECK lead-liveness $1 · $2"; fi'
mutant "D3 a dry run sends the mail" $W 'dry "would mail sen: $1"; return 0; fi' 'dry "would mail sen: $1"; fi'
mutant "D4 a dry run opens and takes the lock" $W $'if [ "$DRY" = 1 ]; then\n    dry "lock:' $'if false; then\n    dry "lock:'
mutant "D5 a dry run rewrites the relaunch history" $W 'if [ "$DRY" = 1 ]; then   # counted, never rewritten' 'if false; then   # counted, never rewritten'
mutant "D6 a dry run rewrites a stale lead.session" $W $'if [ "$DRY" = 1 ]; then\n        dry "would rewrite' $'if false; then\n        dry "would rewrite'
mutant "D7 a dry run goes on to make and type" $W '[ "$DRY" = 1 ] && dry_plan' ':'
mutant "D8 as if down, the gate stops on the live lead" $W 'if [ "$ASIF" = 1 ] && [ "$DRY" = 1 ]; then  # dry run, as if down' 'if false; then  # dry run, as if down'
mutant "D9 as if down, step 1 still reports the live pane" $W $'if [ "$ASIF" = 1 ] && [ "$DRY" = 1 ]; then\n        dry "step 1:' $'if false; then\n        dry "step 1:'
mutant "D10 --as-if-down accepted without --dry-run" $W '[ "$ASIF" = 1 ] && [ "$DRY" = 0 ] && {' 'false && {'
mutant "D11 an unknown argument is ignored" $W '*) echo "lead-watchdog: usage: lead-watchdog.sh [--dry-run [--as-if-down]]" >&2; exit 2 ;;' '*) ;;'
mutant "D12 the plan omits the line it would type" $W 'then the line: bash $LAUNCHER $STATE_REAL, then Enter' 'then the line, then Enter'
mutant "D13 a dry run runs the test hook" $W 'hook() { [ "$DRY" = 1 ] && return 0' 'hook() { false && return 0'
mutant "D14 a dry run decides from the stale record" $W '        DRY_SID=$sid; DRY_PANE=$LEAD_HOME_PANE; DRY_CWD=$cwd' '        :'
mutant "D15 a dry run rereads the record it replaced in memory" $W '        if [ -n "$DRY_SID" ]; then ln="launch=bash' '        ln=$(grep -m1 "^launch=" "$STATE/lead.session" 2>/dev/null); if [ -n "$DRY_SID" ]; then ln="launch=bash'
[ "$bad" = 0 ] && echo "ALL MUTANTS red" || echo "SOME MUTANTS NOT red"
exit "$bad"
