#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-check-fail.sh: one mutant per rule of the CHECK-fail follower (by hand, not run.sh).
# Each mutant is a python string replace on a COPY of the repo files (the file is named per mutant); a mutant whose
# pattern is not found is NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn
# tests/test-sen-watch-check-fail.sh red. A mutant can leave a follower of its copy running (that is what a mutant that
# drops the cleanup does): after each one, processes whose command line names the mutant's copy are ended.
# Run:  bash tests/perturb-sen-watch-check-fail.sh > log 2>&1; read the log: every mutant line must say RED.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
bad=0
DD=scripts/lib/check-fail-dedupe.py; FF=scripts/lib/check-fail-follow.sh; SW=scripts/sen-watch.sh
reap() {   # end every process group whose leader's command line names this mutant's copy
  local g me; me=$(ps -o pgid= -p $$ | tr -d ' ')
  for g in $(ps -eo pgid=,args= | awk -v p="$1/" 'index($0, p) { print $1 }' | sort -u); do
    [ "$g" = "$me" ] || kill -KILL -- "-$g" 2>/dev/null
  done
}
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
  reap "$w"
}
# the print rules
mutant always-print          $DD "(rec is None or rec[1] != cur)" "True"
mutant never-print           $DD "announce = status == 'fail' and (" "announce = False and ("
mutant dedupe-ignores-detail $DD "rec[1] != cur" "rec[1][:4] != cur[:4]"
mutant ok-does-not-reset     $DD "        state[name] = [t, cur]
        if announce:" "        if status == 'fail':
            state[name] = [t, cur]
        if announce:"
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
mutant name-suffix-dropped   $DD "    return t, parts[0], parts[1], parts[2]" "    return t, parts[0].replace('-serialhub', ''), parts[1], parts[2]"
mutant control-chars-printed $DD "        if CTRL.search(line):
            continue" "        pass"
# r2 #1/#2: timestamps order a replay
mutant replay-overwrites     $DD "if rec is not None and t <= rec[0]:" "if False:"
mutant replay-equal-ts       $DD "if rec is not None and t <= rec[0]:" "if rec is not None and t < rec[0]:"
mutant bad-timestamp-printed $DD "    if t is None:
        return None
    msg" "    t = t or 0
    msg"
# r2 #3: the lock
mutant lock-fd-inherited     $FF '"$STATE/check-fail-state.json"; } 9>&- &' '"$STATE/check-fail-state.json"; } &'
mutant no-follower-lock      $FF "flock -n 9 ||" "true ||"
mutant no-dedupe-lock        $DD "    fcntl.flock(lockf, fcntl.LOCK_EX)
    try:" "    try:"
mutant term-leaves-group     $FF 'kill -TERM -- "-$$" 2>/dev/null' ':'
mutant sigterm-no-cleanup    $SW "trap cf_cleanup EXIT" ":"
mutant sigterm-wrong-status  $SW "trap 'exit 143' TERM" "trap 'exit 0' TERM"
# r2 #4: delivery before commit
mutant save-before-print     $DD "        state[name] = [t, cur]
        if announce:" "        state[name] = [t, cur]
        save(path, state)
        if announce:"
mutant write-failure-saves   $DD "                os._exit(1)" "                pass"
# r2 #5, #6: the cap and the size
mutant cap-drops-new-name    $DD "            evict_for(state)" "            return"
mutant no-truncate           $DD "cur = ('%s %s' % (status, rest))[:MAXCUR]" "cur = ('%s %s' % (status, rest))"
# r2 #7: seams behind the test mode
mutant fault-seam-ungated    $DD "os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and " ""
mutant src-seam-ungated      $FF 'if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ]; then
  SRC=' 'if true; then
  SRC='
mutant sen-watch-keeps-seams $SW '|| unset SEN_WATCH_CHECK_SRC' '|| true SEN_WATCH_CHECK_SRC'
echo "bad=$bad"; exit "$bad"
