#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-check-fail.sh: one mutant per rule of the CHECK-fail follower (by hand, not run.sh).
# Each mutant is a python string replace on a COPY of the repo files (the file is named per mutant); a mutant whose
# pattern is not found is NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn
# tests/test-sen-watch-check-fail.sh red.
# Run:  bash tests/perturb-sen-watch-check-fail.sh > log 2>&1; read the log: every mutant line must say RED.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
bad=0
DD=scripts/lib/check-fail-dedupe.py; FF=scripts/lib/check-fail-follow.sh; SW=scripts/sen-watch.sh
mutant() {   # mutant <name> <file> <old> <new>
  local name=$1 file=$2 old=$3 new=$4 w="$r/$1"
  mkdir -p "$w/scripts/lib" "$w/tests"
  cp "$ROOT/scripts/sen-watch.sh" "$w/scripts/"
  cp "$ROOT"/scripts/lib/check-fail-dedupe.py "$ROOT"/scripts/lib/check-fail-follow.sh "$w/scripts/lib/"
  cp "$ROOT/tests/test-sen-watch-check-fail.sh" "$w/tests/"
  if ! OLD="$old" NEW="$new" python3 -I - "$w/$file" <<'PY'
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ['OLD']
if o not in s: sys.exit(1)
open(p, 'w').write(s.replace(o, os.environ['NEW'], 1))
PY
  then echo "NOT APPLIED: $name"; bad=1; return; fi
  if bash "$w/tests/test-sen-watch-check-fail.sh" > "$w/log" 2>&1; then
    echo "SURVIVED: $name (suite stayed green)"; bad=1
  else
    echo "RED: $name ($(grep -c '^FAIL' "$w/log") failing: $(grep '^FAIL' "$w/log" | head -2 | cut -c1-70 | tr '\n' ';'))"
  fi
}
mutant always-print          $DD "        if state.get(name) == cur:" "        if False:"
mutant never-print           $DD "        if status == 'fail':" "        if False:"
mutant dedupe-ignores-detail $DD "        if state.get(name) == cur:" "        if state.get(name, '')[:4] == cur[:4]:"
mutant ok-does-not-reset     $DD "        state[name] = cur
        if status == 'fail':" "        if status == 'fail':
            state[name] = cur
        if status == 'fail':"
mutant state-not-persisted   $DD "        save(path, state)
    finally" "        pass
    finally"
mutant unknown-status-printed $DD "    if len(parts) < 3 or not NAME.match(parts[0]) or parts[1] not in ('ok', 'warn', 'fail'):
        return None" "    if len(parts) < 3 or not NAME.match(parts[0]):
        return None
    if parts[1] not in ('ok', 'warn', 'fail'):
        parts[1] = 'fail'"
mutant corrupt-state-crashes $DD "        warn_once('check-fail-dedupe: state file corrupt; treated as empty')
        return {}" "        raise"
mutant name-suffix-dropped   $DD "    return parts[0], parts[1], parts[2]" "    return parts[0].replace('-serialhub', ''), parts[1], parts[2]"
mutant control-chars-printed $DD "        if CTRL.search(line):
            continue" "        pass"
# the four of xreview r1
mutant replay-no-cursor      $FF "if [ -s \"\$cursor\" ]; then printf 'journalctl --user -f -o cat --cursor-file=%q' \"\$cursor\"" "if false; then :"
mutant replay-n50-always     $FF "journalctl --user -f -o cat --cursor-file=%q' \"\$cursor\"" "journalctl --user -f -n 50 -o cat --cursor-file=%q' \"\$cursor\""
# NB: bash 5 runs an EXIT trap on a fatal TERM by itself, so dropping only the TERM trap is an EQUIVALENT mutant (green by
# nature, measured); the cleanup trap itself and the status are what the suite can pin.
mutant sigterm-no-cleanup    $SW "trap cf_cleanup EXIT" ":"
mutant sigterm-wrong-status  $SW "trap 'exit 143' TERM" "trap 'exit 0' TERM"
mutant no-follower-lock      $FF "flock -n 9 ||" "true ||"
mutant no-dedupe-lock        $DD "    fcntl.flock(lockf, fcntl.LOCK_EX)
    try:" "    try:"
mutant save-before-print     $DD "        state[name] = cur
        if status == 'fail':
            sys.stdout.write" "        state[name] = cur
        save(path, state)
        if status == 'fail':
            sys.stdout.write"
echo "bad=$bad"; exit "$bad"
