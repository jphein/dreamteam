#!/usr/bin/env bash
# dreamteam tests — scripts/watch-once.sh's line filter for CHECK fleetwatch-run fail lines (friction 520878a, Sen
# 18:3x 2026-12-17). The known red (ocloud2, "outside-facing hosts not read: …") reached the lead 3x in an hour because
# the filter matched one host string, and the check line elides the host. The filter now asks realmwatch's known-red
# judge (FW_KNOWN_RED, a script printing "  known  <step>: [hosts]" / "  NEW    <step>: …", exit 0 green, 1 only the
# known red, 2 something new) and drops the line ONLY when the judge exits 1, writes nothing to stderr, prints its
# header first and then only known lines (at least one). Every other outcome (a new host, a NEW or stray line, a
# missing judge, a judge that crashes, before or after a known line, or hangs) shows the line. Every fleetwatch line
# is judged, the one naming jphein too (xreview r1, dreamteam 493).
# Hermetic: watch-once.sh runs whole in its test mode (WATCH_ONCE_SRC stands in for the watch), with a private HOME and
# state dir; the judges are fakes in a temp dir. No journal, no network, the live watch and its lock are never touched.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WOF_ROOT:-$HERE}"   # the tree under test; the red run points it at the old tree
T="$(mktemp -d)"
trap 'rm -rf -- "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
mkdir -p "$T/home" "$T/state" "$T/j"

# the real line as the check-fail follower printed it on familiar 12-17 (the dedupe state's text for fleetwatch-run)
FW='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); 6 of 22 steps failed (agent_creds, aptsources, cve_exposure, hostchecks, unitpath …): outside-facing hosts not read: … at 12-17 18:38 · realmwatch: journalctl --user -u realm-fleetwatch'
NEXT='[check-fail] CHECK next-event fail · a later event'

judge() {   # judge <name> <exit> <stdout lines…>: a fake known-red judge
  local n=$1 rc=$2; shift 2
  { echo '#!/usr/bin/env python3'; echo 'import sys'; echo 'print("run.json: 22 steps, 6 failed")'
    for l in "$@"; do printf 'print(%s)\n' "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$l")"; done
    echo "sys.exit($rc)"; } > "$T/j/$n"
}
judge known 1 "  known  hostchecks: ['ocloud2']" "  known  cve_exposure: ['ocloud2']"
judge new   2 "  known  hostchecks: ['ocloud2']" "  NEW    unitpath: outside-facing hosts not read: ocloud2, newhost"
judge green 0
judge bare1 1                                   # rc 1 but names no known step
judge mixed1 1 "  known  hostchecks: ['ocloud2']" "  NEW    unitpath: timeout"   # rc 1 yet a NEW line: never dropped
judge known0 0 "  known  hostchecks: ['ocloud2']"                                # a known line under exit 0: not exit 1
judge known2 2 "  known  hostchecks: ['ocloud2']"                                # exit 2 with known lines only: still new
printf '#!/usr/bin/env python3\nimport json\njson.load(open("/nonexistent/run.json"))\n' > "$T/j/crash"   # an uncaught exception exits 1 too
printf '#!/usr/bin/env python3\nimport time\ntime.sleep(60)\n' > "$T/j/hang"
# xreview r1 (dreamteam 493): NEW failures on a step other than unitpath, a crash after a known line, stray output
judge newother2 2 "  known  hostchecks: ['ocloud2']" "  NEW    aptsources: unexpected failure"
judge newother1 1 "  known  hostchecks: ['ocloud2']" "  NEW    aptsources: unexpected failure"   # rc 1, NEW on another step
judge stray1 1 "  known  hostchecks: ['ocloud2']" "warning: run.json is 3 h old"                 # rc 1, a line neither known nor NEW
printf '#!/usr/bin/env python3\nprint("  known  hostchecks: [\x27ocloud2\x27]", flush=True)\nraise RuntimeError("NEW unitpath failure")\n' > "$T/j/crashknown"   # exit 1, a known line on stdout, the NEW text on stderr
printf '#!/usr/bin/env python3\nimport sys\nprint("  NEW    aptsources: unexpected failure")\nprint("  known  hostchecks: [\x27ocloud2\x27]")\nsys.exit(1)\n' > "$T/j/headless1"   # rc 1, no header: a NEW line first
printf '#!/usr/bin/env python3\nimport sys\nprint("run.json: 22 steps, 1 failed")\nprint("  known  hostchecks: [\x27ocloud2\x27]")\nprint("note", file=sys.stderr)\nsys.exit(1)\n' > "$T/j/known1err"   # the known answer, plus anything on stderr

# first <judge path> [line]: the first line watch-once prints for the stream <line> (default FW), NEXT
first() {
  local l="${2:-$FW}"
  env HOME="$T/home" SEN_WATCH_STATE="$T/state" WATCH_ONCE_DEDUPE_SECS=0 WATCH_ONCE_TEST_MODE=1 FW_KNOWN_RED="$1" FW_KNOWN_RED_TIMEOUT=3 \
      WATCH_ONCE_SRC="printf '%s\n%s\n' $(printf '%q' "$l") $(printf '%q' "$NEXT"); sleep 30" \
      timeout 25 bash "$ROOT/scripts/watch-once.sh" sen 2>/dev/null
}

got=$(first "$T/j/known")
[ "$got" = "$NEXT" ] && ok "the known red (judge exit 1, known steps only) is not shown; the next event is" || bad "known red suppressed" "$got"

got=$(first "$T/j/new")
[ "$got" = "$FW" ] && ok "negative control: a new host (judge exit 2, a NEW line) is shown" || bad "new host shown" "$got"

got=$(first "$T/j/green")
[ "$got" = "$FW" ] && ok "a judge that reads the run green (exit 0) leaves the fail line shown" || bad "green judge shown" "$got"

got=$(first "$T/j/bare1")
[ "$got" = "$FW" ] && ok "exit 1 with no '  known  ' line is shown (exit 1 alone is not proof)" || bad "bare exit 1 shown" "$got"

got=$(first "$T/j/mixed1")
[ "$got" = "$FW" ] && ok "exit 1 with a NEW line beside the known ones is shown" || bad "mixed exit 1 shown" "$got"

got=$(first "$T/j/known0")
[ "$got" = "$FW" ] && ok "a known line under exit 0 is shown (only exit 1 drops)" || bad "known under exit 0 shown" "$got"

got=$(first "$T/j/known2")
[ "$got" = "$FW" ] && ok "exit 2 is shown even when every printed step is known (the exit code decides)" || bad "known under exit 2 shown" "$got"

got=$(first "$T/j/crash")
[ "$got" = "$FW" ] && ok "a judge that crashes (uncaught exception, exit 1) leaves the line shown" || bad "crashing judge shown" "$got"

got=$(first "$T/j/missing")
[ "$got" = "$FW" ] && ok "a missing judge leaves the line shown" || bad "missing judge shown" "$got"

s=$(date +%s); got=$(first "$T/j/hang"); e=$(( $(date +%s) - s ))
[ "$got" = "$FW" ] && [ "$e" -lt 15 ] && ok "a hanging judge is cut at FW_KNOWN_RED_TIMEOUT and the line shown (${e}s)" || bad "hanging judge shown in time" "$got (${e}s)"

got=$(first "$T/j/newother2")
[ "$got" = "$FW" ] && ok "exit 2 with a NEW line on another step (aptsources) is shown" || bad "NEW on another step shown (exit 2)" "$got"

got=$(first "$T/j/newother1")
[ "$got" = "$FW" ] && ok "exit 1 with a NEW line on another step (aptsources) is shown" || bad "NEW on another step shown (exit 1)" "$got"

got=$(first "$T/j/stray1")
[ "$got" = "$FW" ] && ok "exit 1 with a line that is neither known nor NEW is shown (only known lines drop)" || bad "stray line under exit 1 shown" "$got"

got=$(first "$T/j/crashknown")
[ "$got" = "$FW" ] && ok "a judge that prints a known line and then crashes (exit 1, NEW text on stderr) leaves the line shown" || bad "crash after a known line shown" "$got"

got=$(first "$T/j/headless1")
[ "$got" = "$FW" ] && ok "exit 1 whose first line is not the judge's header is shown" || bad "headerless exit 1 shown" "$got"

got=$(first "$T/j/known1err")
[ "$got" = "$FW" ] && ok "the known answer with anything on stderr is shown (stderr must be empty)" || bad "known answer with stderr shown" "$got"

# the host-string line: the judge decides it too (it used to be dropped before the judge ran)
FWJ='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); 1 of 22 steps failed (unitpath): hosts not read: jphein at 12:00; NEW unitpath failure · realmwatch: journalctl --user -u realm-fleetwatch'
got=$(first "$T/j/new" "$FWJ")
[ "$got" = "$FWJ" ] && ok "a line naming jphein is judged: a NEW answer shows it" || bad "jphein line with a NEW judge shown" "$got"
got=$(first "$T/j/known" "$FWJ")
[ "$got" = "$NEXT" ] && ok "a line naming jphein that the judge reads as only known is dropped (positive control)" || bad "jphein line with a known judge dropped" "$got"

# xreview r2 (dreamteam 493) 1: a NEW line shaped like the header ("NEW <step>: N steps, M failed") is no header
printf '#!/usr/bin/env python3\nimport sys\nprint("NEW aptsources: 22 steps, 1 failed")\nprint("  known  hostchecks: [\x27ocloud2\x27]")\nsys.exit(1)\n' > "$T/j/newhead1"
got=$(first "$T/j/newhead1")
[ "$got" = "$FW" ] && ok "exit 1 whose first line is a header-shaped NEW line is shown" || bad "header-shaped NEW shown" "$got"
printf '#!/usr/bin/env python3\nimport sys\nprint("NEW: 22 steps, 1 failed")\nprint("  known  hostchecks: [\x27ocloud2\x27]")\nsys.exit(1)\n' > "$T/j/newhead2"
got=$(first "$T/j/newhead2")
[ "$got" = "$FW" ] && ok "a first line NEW: (no space, header shape) is no header either" || bad "NEW: header shown" "$got"
printf '#!/usr/bin/env python3\nimport sys\nprint("aptsources failed: 22 steps, 1 failed")\nprint("  known  hostchecks: [\x27ocloud2\x27]")\nsys.exit(1)\n' > "$T/j/spacehead1"
got=$(first "$T/j/spacehead1")
[ "$got" = "$FW" ] && ok "a first line with a space before the counts is no header" || bad "spaced header shown" "$got"
# xreview r2 (dreamteam 493) 3: the repeat dedupe never hides a fleetwatch line the judge now answers differently. Two
# runs share one state dir within the window: shown under a green judge, then a NEW answer shows it again; the same
# answer twice is still deduped (control)
again() {   # again <state dir> <judge path>: the first line watch-once prints for FW then NEXT, dedupe on (600 s)
  env HOME="$T/home" SEN_WATCH_STATE="$1" WATCH_ONCE_DEDUPE_SECS=600 WATCH_ONCE_TEST_MODE=1 FW_KNOWN_RED="$2" FW_KNOWN_RED_TIMEOUT=3 \
      WATCH_ONCE_SRC="printf '%s\n%s\n' $(printf '%q' "$FW") $(printf '%q' "$NEXT"); sleep 30" \
      timeout 25 bash "$ROOT/scripts/watch-once.sh" sen 2>/dev/null
}
mkdir -p "$T/d1" "$T/d2" "$T/d3"
g1=$(again "$T/d3" "$T/j/newother2"); g2=$(again "$T/d3" "$T/j/new")
[ "$g1" = "$FW" ] && [ "$g2" = "$FW" ] && ok "a changed NEW answer under the same exit code shows the line again" \
  || bad "same-rc changed answer re-shown" "first [$g1] second [$g2]"
g1=$(again "$T/d1" "$T/j/green"); g2=$(again "$T/d1" "$T/j/newother2")
[ "$g1" = "$FW" ] && [ "$g2" = "$FW" ] && ok "a changed judge answer (green, then NEW) shows the line again within the dedupe window" \
  || bad "changed answer re-shown" "first [$g1] second [$g2]"
g1=$(again "$T/d2" "$T/j/newother2"); g2=$(again "$T/d2" "$T/j/newother2")
[ "$g1" = "$FW" ] && [ "$g2" = "$NEXT" ] && ok "the same judge answer twice is deduped (control)" || bad "same answer deduped" "first [$g1] second [$g2]"

# other lines never reach the judge: a judge that would drop everything leaves a non-fleetwatch line alone
OTHER='[check-fail] CHECK raven-inject fail · something'
got=$(env HOME="$T/home" SEN_WATCH_STATE="$T/state" WATCH_ONCE_DEDUPE_SECS=0 WATCH_ONCE_TEST_MODE=1 FW_KNOWN_RED="$T/j/known" \
      WATCH_ONCE_SRC="printf '%s\n' $(printf '%q' "$OTHER"); sleep 30" timeout 25 bash "$ROOT/scripts/watch-once.sh" sen 2>/dev/null)
[ "$got" = "$OTHER" ] && ok "a check-fail line of another CHECK is never judged" || bad "other CHECK shown" "$got"

echo "watch-once-filter: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
