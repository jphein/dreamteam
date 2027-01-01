#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-check-fail.sh: one mutant per rule of the CHECK-fail follower (by hand, not run.sh).
# Each mutant is a python string replace on a COPY of the repo files (the file is named per mutant); a mutant whose
# pattern is not found is NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn
# tests/test-sen-watch-check-fail.sh red. A mutant can leave a follower of its copy running (that is what a mutant that
# drops the cleanup does): after each one, processes whose command line names the mutant's copy are ended.
# Run:  bash tests/perturb-sen-watch-check-fail.sh > log 2>&1; read the log: every mutant line must say RED.
set -uo pipefail
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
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
  [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
  mkdir -p "$w/scripts/lib" "$w/tests"
  cp "$ROOT/scripts/sen-watch.sh" "$w/scripts/"
  cp "$ROOT"/scripts/lib/check-fail-dedupe.py "$ROOT"/scripts/lib/check-fail-follow.sh "$ROOT"/scripts/lib/die-with-parent.py "$w/scripts/lib/"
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
mutant always-print          $DD "announce = status == 'fail' and (rec is None or rec[1] != dig) and not (_unwritable and dig in _seen.get(name, ()))" "announce = status == 'fail'"
mutant never-print           $DD "announce = status == 'fail' and (" "announce = False and ("
mutant dedupe-ignores-detail $DD "(rec is None or rec[1] != dig)" "(rec is None or rec[1] == '')"
mutant ok-does-not-reset     $DD "        state[name] = [t, dig, cur]
        if announce:" "        if status == 'fail':
            state[name] = [t, dig, cur]
        if announce:"
mutant state-not-persisted   $DD "        if save(path, state, locked):
            _eff.clear()" "        if True:
            _eff.clear()"
mutant unknown-status-printed $DD "    if len(parts) < 3 or not NAME.match(parts[0]) or parts[1] not in ('ok', 'warn', 'fail'):
        return None" "    if len(parts) < 3 or not NAME.match(parts[0]):
        return None
    if parts[1] not in ('ok', 'warn', 'fail'):
        parts[1] = 'fail'"
mutant corrupt-state-crashes $DD "own memory of it')
        return None


_busy" "own memory of it')
        raise


_busy"
mutant name-suffix-dropped   $DD "    return t, parts[0], parts[1], parts[2]" "    return t, parts[0].replace('-serialhub', ''), parts[1], parts[2]"
mutant control-chars-printed $DD "        if CTRL.search(line):
            continue" "        pass"
# r2 #1/#2: timestamps order a replay
mutant replay-overwrites     $DD "if rec is not None and (t < rec[0] or (t == rec[0] and dig == rec[1])):" "if False:"
mutant replay-older-allowed  $DD "(t < rec[0] or " "(t < rec[0] - 600000000 or "
mutant bad-timestamp-printed $DD "    if t is None:
        return None
    if t > " "    t = t or 0
    if t > "
# r2 #3: the lock
mutant lock-fd-inherited     $FF '9>&- > "$fifo" 2>/dev/null &' '> "$fifo" 2>/dev/null &'
mutant no-follower-lock      $FF 'flock -n -E 99 9; frc=$?' 'true; frc=0'
mutant no-dedupe-lock        $DD "            fcntl.flock(lockf, fcntl.LOCK_EX)
            locked = True" "            locked = True"
mutant term-leaves-group     $FF 'kill -TERM -- "-$$" 2>/dev/null' ':'
mutant sigterm-no-cleanup    $SW "trap cf_cleanup EXIT" ":"
mutant sigterm-wrong-status  $SW "trap 'exit 143' TERM" "trap 'exit 0' TERM"
# r2 #4: delivery before commit
mutant save-before-print     $DD "        state[name] = [t, dig, cur]
        if announce:" "        state[name] = [t, dig, cur]
        save(path, state)
        if announce:"
mutant write-failure-saves   $DD "                os._exit(1)" "                pass"
# r2 #5, #6: the cap and the size
mutant cap-drops-new-name    $DD "            evict_for(state)" "            return"
mutant no-truncate           $DD "cur = full[:MAXCUR]" "cur = full"
# r2 #7: seams behind the test mode
mutant fault-seam-ungated    $DD "os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and os.environ.get('CHECK_FAIL_FAULT_AFTER_PRINT')" "os.environ.get('CHECK_FAIL_FAULT_AFTER_PRINT')"
mutant lock-fault-seam-ungated $DD "os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and os.environ.get('CHECK_FAIL_FAULT_LOCK')" "os.environ.get('CHECK_FAIL_FAULT_LOCK')"
mutant src-seam-ungated      $FF 'if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ]; then
  SRC=' 'if true; then
  SRC='
mutant sen-watch-keeps-seams $SW '|| unset SEN_WATCH_CHECK_SRC' '|| true SEN_WATCH_CHECK_SRC'
# r3
mutant identity-on-display   $DD "dig = hashlib.sha256(full.encode('utf-8', 'replace')).hexdigest()[:32]" "dig = full[:MAXCUR][:32].ljust(32)"
mutant equal-ts-ignored      $DD "(t < rec[0] or (t == rec[0] and dig == rec[1]))" "(t <= rec[0])"
mutant future-believed       $DD "if t > (time.time() + FUTURE) * 1_000_000:" "if False:"
mutant unwritable-reannounces $DD " and not (_unwritable and dig in _seen.get(name, ()))" ""
mutant unwritable-lock-crashes $DD "        lockf = open(os.devnull, 'a')" "        raise"
mutant source-not-ended      $FF 'kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null; rm -f "$fifo"' 'rm -f "$fifo"'
mutant backoff-holds-lock    $FF '  sleep "$BACKOFF" 9>&- &
  wait $!
done' '  sleep "$BACKOFF" &
  wait $!
done'
# r4
mutant offset-colonless-rejected $DD '(?:[+-]\d\d:?\d\d|Z)) \S{1,64}' '(?:[+-]\d\d:\d\d|Z)) \S{1,64}'
mutant fifo-open-before-fd-close $FF 'bash -c "$SRC" 9>&- > "$fifo" 2>/dev/null &' 'bash -c "$SRC" > "$fifo" 2>/dev/null 9>&- &'
mutant fifo-left-after-term  $FF '[ -n "$fifo" ] && rm -f "$fifo";' ''
mutant stale-fifo-kept       $FF 'rm -f "$RT"/check-fail.fifo.* 2>/dev/null' ':'
mutant fallback-last-digest-only $DD "_seen.setdefault(name, set()).add(dig)" "_seen[name] = {dig}"
mutant stale-history-decides $DD "not (_unwritable and dig in _seen.get(name, ()))" "dig not in _seen.get(name, ())"
# r5
mutant effective-state-dropped $DD "                state[k] = v" "                pass"
mutant cleanup-misses-child-pid $SW '; kill -TERM "$CF_PID" 2>/dev/null' ''
mutant unreadable-state-crashes $DD "own memory of it' % e.__class__.__name__)
        return None" "own memory of it' % e.__class__.__name__)
        raise"
# r6: setup fails open
mutant lock-setup-exits      $FF 'warn1 lock "state dir cannot hold the follower lock; running without it (two followers could double-print)"' 'exit 1'
mutant lock-outside-state    $FF 'then RT=$STATE; fi' 'then RT=$STATE; elif [ -d "${XDG_RUNTIME_DIR:-}" ] && { exec 9>"$XDG_RUNTIME_DIR/check-fail.lock"; } 2>/dev/null; then RT=$XDG_RUNTIME_DIR; fi'
mutant unusable-state-exits  $FF 'if [ -z "$RT" ]; then warn1 lock' 'if [ -z "$RT" ]; then exit 1; warn1 lock'
mutant fifo-failure-loops    $FF 'mkfifo -m 600 "$fifo" 2>/dev/null || fifo=;' 'mkfifo -m 600 "$fifo" 2>/dev/null || { sleep "$BACKOFF" 9>&-; continue; };'
# r7
mutant fallback-source-not-ended $FF 'wait $dpid
    kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
' 'wait $dpid
'
mutant fallback-waits-for-source $FF 'dpid=$!
    exec 8<&-
    wait $dpid' 'dpid=$!
    exec 8<&-
    wait'
mutant flock-error-exits     $FF '*) warn1 flock "flock failed (status $frc); running without the single-follower lock" ;;' '*) exit 1 ;;'
mutant flock-contention-ignored $FF "99) echo 'check-fail: another follower holds the lock' >&2; exit 1 ;;" '99) warn1 flock "contention ignored" ;;'
mutant flock-no-E            $FF 'flock -n -E 99 9; frc=$?' 'flock -n 9; frc=$?'
# r8
mutant lock-failure-kills    $DD "            _nolock = True
" "            raise
"
mutant unreadable-forgets    $DD "            state = {k: list(v) for k, v in _last.items()}" "            state = {}"
mutant no-nudge-for-reader   $FF "timeout 2 bash -c ': > \"\$1\"' _ \"\$fifo\" 2>/dev/null" ':'
mutant source-wait-dropped   $FF 'kill -0 "$spid" 2>/dev/null && wait -n "$spid" "$dpid" 2>/dev/null' 'wait "$dpid"'
mutant reaped-source-unseen  $FF 'kill -0 "$spid" 2>/dev/null && wait -n "$spid" "$dpid" 2>/dev/null' 'wait -n "$spid" "$dpid" 2>/dev/null'
echo "bad=$bad"; exit "$bad"
