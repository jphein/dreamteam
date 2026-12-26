#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of quota_resume.py's take-over of Claude Code's own resume (a pane
# walled mid-turn, "Continuing automatically at <time> · Esc to cancel", while a seat serves: Escape, a re-read, then
# the empty-box path), applied to a COPY of the tree in a scratch root; each must turn tests/test-quota-resume.sh red.
# A mutation whose text is not found exactly once prints NOT APPLIED and fails the harness.
#   tests/perturb-quota-resume-autocont.sh             every mutant, against the suite
#   APPLY_ONLY=1 tests/perturb-quota-resume-autocont.sh  only that each applies (no suite run)
set -uo pipefail
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-qr-autocont.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
red=0; notred=0; na=0; P=scripts/quota_resume.py
copy() { rm -rf -- "${T:?}/root"; mkdir -p "$T/root" && cp -r "$R/scripts" "$R/tests" "$R/systemd" "$T/root/" || exit 2; }   # the suite reads the unit files too
suites() { bash "$T/root/tests/test-quota-resume.sh" >/dev/null 2>&1; }
m() {   # m <label> <old> <new>      (ONLY=<regex> runs just the labels that match)
  [ -z "${ONLY:-}" ] || [[ "$1" =~ $ONLY ]] || return 0
  copy
  OLD="$2" NEW="$3" python3 -I - "$T/root/$P" <<'PY'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
PY
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if [ "${APPLY_ONLY:-}" = 1 ]; then echo "$1: applies"; return; fi
  if timeout 600 bash -c "$(declare -f suites); T='$T'; suites"; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
if [ "${APPLY_ONLY:-}" != 1 ]; then
  copy; suites || { echo "control: the suite is RED on the unmutated copy"; exit 2; }
  echo "control: test-quota-resume.sh is green on the unmutated copy"
fi
m "no Escape: straight to the text"           'if not keys(pid, "Escape"):' 'if False:'
m "Escape is not a try (no debounce)"         '        state[key] = now
        time.sleep(SEAT_KEY_GAP)
        post_raw = capture(pid)' '        time.sleep(SEAT_KEY_GAP)
        post_raw = capture(pid)'
m "the resume still up after Escape is typed into" 'elif post["continuing"]:' 'elif False:'
m "a working pane after Escape is typed into" 'if (post is None or post["working"]) and any(' 'if False and any('
m "a box not empty after Escape is typed into" 'elif pane_state(post_raw)[3] not in ("empty", "ghost"):' 'elif False:'
m "a box not the composer after Escape is typed into" 'elif not_a_composer(post_raw):' 'elif False:'
m "taken over with no seat serving"           '    if not serves:
        log(f"hold {pid}: seat wall, {held}; no key sent")' '    if not serves and not cont:
        log(f"hold {pid}: seat wall, {held}; no key sent")'
m "Escape on a box with words in it"          'if cont and (v["dialog"] or pane_state(raw)[3] not in ("empty", "ghost")):' 'if cont and v["dialog"]:'
m "the recapture ignores the continuing line" 'again["dialog"] or again["continuing"] != cont' 'again["dialog"]'
m "the gap still needs the notice"            'need_seat = False     #' 'need_seat = True     #'
m "no seat serving, the old words lost"       '(f"Claude Code resumes it at {cont}: not typed into" if cont else held)' 'held'
echo "red: $red · still green: $notred · not applied: $na"
[ "$notred" = 0 ] && [ "$na" = 0 ]
