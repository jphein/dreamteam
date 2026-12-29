#!/usr/bin/env bash
# One mutant per rule of heavy-run.sh --summary / --failed (Flow 1e52c57e); tests/test-heavy-run-summary.sh must go red for each.
# and NOT through heavy-run: it is a small script's test, not a heavy job, and the tests use their own private lock.
# Each mutant run is bounded by 3 x the timed control, at least 300 s (tests/lib/perturb-control.sh; MUTANT_TIMEOUT fixes it); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-summary.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
. "$R/tests/lib/perturb-control.sh"; TMO=$(perturb_control_tmo)   # the control's bound; the mutants' comes from its time
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
# positive control: the unmutated script passes, inside the same bound, or no RED below means anything
t0=$SECONDS; runtest; rc=$?
perturb_control_done "$rc" "$((SECONDS - t0))" "the unmutated test" || exit $?
problems=0; n=0
mutant() {   # name, old text, new text (each must occur exactly once)
  local name=$1
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1))
  if ! OLD=$2 NEW=$3 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$S"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  runtest; case $? in
    0) echo "$name: NOT RED"; problems=$((problems + 1)) ;;
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
RUN='bash "$(readlink -f -- "$0")" "${rest[@]}" >&"$cw" 2>&1; r=$?'
mutant "summary: output not captured"    "$RUN" 'bash "$(readlink -f -- "$0")" "${rest[@]}"; r=$?'
mutant "summary: stderr to the pane"     "$RUN" 'bash "$(readlink -f -- "$0")" "${rest[@]}" >&"$cw"; r=$?'
mutant "summary: the run waits on its pipe" "$RUN" 'bash "$(readlink -f -- "$0")" "${rest[@]}" 2>&1 | cat >&"$cw"; r=${PIPESTATUS[0]}'
mutant "summary: log truncated"          'os.O_WRONLY | os.O_APPEND | os.O_CREAT' 'os.O_WRONLY | os.O_TRUNC | os.O_CREAT'
mutant "summary: log through a link"     'os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK' 'os.O_CREAT | os.O_NONBLOCK'
mutant "summary: log open blocks"        'os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC' 'os.O_NOFOLLOW | os.O_CLOEXEC'
mutant "summary: log not checked regular" 'if not stat.S_ISREG(os.fstat(fd).st_mode):
        print("not a regular file"' 'if False:
        print("not a regular file"'
mutant "summary: half block left"        '            os.ftruncate(fd, start)' '            pass'
mutant "summary: lines not counted"      'put(chunk); n += chunk.count(b"\n")' 'put(chunk); n += 0'
mutant "summary: exit 0 always"          '  exit "$r"
fi

# the same run again' '  exit 0
fi

# the same run again'
mutant "summary: log failure is a pass"  'if [ "$r" = 0 ] && { [ "$lw" != 0 ] || [ "$capok" != 0 ]; }; then exit 74; fi' ':'
mutant "summary: --summary passed on"    'case $drop in *" $i "*|*" $((i - 1)) "*) ;;' 'case $drop in *" nope "*) ;;'
mutant "summary: value dropped"          'SIDX+=($((${#ARGV0[@]} - $#)))' 'SIDX+=($((${#ARGV0[@]} - $# - 1)))'
mutant "summary: no start line"          '"heavy-run: --summary run who=$(clean "$WHO" 64) started' '"heavy-run: --summary RUN who=$(clean "$WHO" 64) started'
mutant "summary: tests not summed"       'tp += f[n - 3]; tf += f[n - 1]; tb = 1' 'tp = f[n - 3]; tf = f[n - 1]; tb = 1'
mutant "summary: run.sh pass unread"     'su = "suites " m " pass" }' 'su = "" }'
mutant "summary: failed suites unnamed"  'su = "suites FAILED " k (nm != "" ? ": " nm : "") }' 'su = "suites FAILED " k }'
mutant "summary: suite names raw"        'suites[^a-zA-Z0-9]*/, "", nm) == 0) nm = ""; nm = substr(nm, 1, 120); gsub(/[^ -~]/, "?", nm)' 'suites[^a-zA-Z0-9]*/, "", nm) == 0) nm = ""; nm = substr(nm, 1, 120)'
mutant "summary: shard names raw"        'suites[^a-zA-Z0-9(]*/, "", nm) == 0) nm = ""; nm = substr(nm, 1, 120); gsub(/[^ -~]/, "?", nm)' 'suites[^a-zA-Z0-9(]*/, "", nm) == 0) nm = ""; nm = substr(nm, 1, 120)'
mutant "summary: pytest unread"          'py = "pytest " m }' 'py = "" }'
mutant "summary: FAIL lines not counted" '[ "$nf" = 0 ] || {' 'true || {'
mutant "summary: no last line"           'counts="no counts; last: $(clean "${lastl:-(no output)}" 120)"' 'counts="no counts"'
mutant "summary: last line raw"          'counts="no counts; last: $(clean "${lastl:-(no output)}" 120)"' 'counts="no counts; last: ${lastl:-(no output)}"'
mutant "summary: far host not read"      's/^heavy-run: on ([^ ]+) \(.*\), class .*/\1/p' 's/^heavy-run: on ([^ ]+) \(.*\), class .*/x/;d'
mutant "summary: relative log"           'case $SUMMARY in /*) ;; *) echo "heavy-run: --summary takes an absolute log path" >&2; exit 22 ;; esac' ':'
mutant "summary: with --detach"          '[ -z "$DETACH" ] || { echo "heavy-run: --summary and --detach' 'true || { echo "heavy-run: --summary and --detach'
mutant "failed: whole log"               'sec=$(lastrun "$FAILED") ||' 'sec=$(cat -- "$FAILED") ||'
mutant "failed: start line not checked"  'sed -n "${s}{p;q}" -- "$1" | grep -q -E "^heavy-run: --summary run .* id $nonce\$" || return 1' ':'
mutant "failed: first end line"          'lines [0-9]+ exit [0-9]+$'"'"' -- "$1" 2>/dev/null | tail -n 1)' 'lines [0-9]+ exit [0-9]+$'"'"' -- "$1" 2>/dev/null | head -n 1)'
mutant "failed: pytest lines dropped"    "grep -a -E '^(FAIL: |FAILED )'" "grep -a -E '^(FAIL: )'"
mutant "failed: suite tally as a test"   "grep -a -E '^(FAIL: |FAILED )'" "grep -a -E '^(FAIL: |FAILED)'"
# xreview r2 of #633
mutant "capture: written by the job"     "$RUN" 'bash "$(readlink -f -- "$0")" "${rest[@]}" >>"$cap" 2>&1; r=$?'
mutant "capture: write failure unseen"   'err[0] = "capture write failed: " + (e.strerror or "error")' 'pass'
mutant "capture: never told to stop"     'kill -USR1 "$cpid" 2>/dev/null; waitst 300' 'waitst 300'
mutant "capture: held output unsaid"     '[ "$capheld" = 0 ] || counts=' 'true || counts='
mutant "capture: holds caller's stdout"  'exec > /dev/null 2>&1; summary_copy' 'exec 2>/dev/null; summary_copy'
mutant "capture: holds caller's fds"     'os.closerange(3, os.sysconf("SC_OPEN_MAX"))' 'pass'
mutant "failing: binary mode"            "failing() { grep -a -E" "failing() { grep -E"
mutant "failed: end line binary mode"    "e=\$(grep -a -n -E" "e=\$(grep -n -E"
mutant "failed: NUL into a variable"     'sed -n "$((s + 1)),$((ln - 1))p" -- "$1" | tr '"'\\000'"' '"'?'"'' 'sed -n "$((s + 1)),$((ln - 1))p" -- "$1"'
mutant "summary: last line NUL raw"      'lastl=$(awk '"'NF { l = \$0 } END { print l }'"' "$cap" | tr '"'\\000'"' '"'?'"')' 'lastl=$(awk '"'NF { l = \$0 } END { print l }'"' "$cap")'
mutant "summary: no separator"           '            if lastb != b"\n":' '            if False:'
mutant "failed: no-run log is 0"         'holds no --summary run" >&2; exit 22; }' 'holds no --summary run" >&2; exit 0; }'
# xreview r3 of #633
mutant "stop: capture unbounded"         'n = struct.unpack("i", fcntl.ioctl(0, termios.FIONREAD, b"\0\0\0\0"))[0]' 'n = 1 << 40'
mutant "stop: later byte kept quiet"     'held = 1 if os.read(0, 1) else 0' 'held = 0 if os.read(0, 1) else 0'
mutant "status: missing file loud"       'read -r capfail capheld capwhy 2>/dev/null < "$capst"' 'read -r capfail capheld capwhy < "$capst" 2>/dev/null'
mutant "status: dead copier waited on"   '[ "$w" -lt "$1" ] && kill -0 "$cpid" 2>/dev/null; do' '[ "$w" -lt "$1" ]; do'
mutant "summary: host NUL raw"           "class .*/\1/p' -- \"\$cap\" | tr '\\000' '?' | tail -n 1)" "class .*/\1/p' -- \"\$cap\" | tail -n 1)"
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
