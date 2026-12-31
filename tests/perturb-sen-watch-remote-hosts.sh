#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-remote-hosts.sh: one mutant per rule of the per-host CHECK-fail followers (by hand,
# not run.sh). Each is a string replace on a COPY of the files; one that does not apply exactly once, or whose run gives
# no count, fails the runner; each must turn tests/test-sen-watch-remote-hosts.sh red on a row of its own.
# JOBS mutants run at a time (default 4); ONLY=<regex> picks some by name. Run:  bash tests/perturb-sen-watch-remote-hosts.sh > log 2>&1
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; JOBS=${JOBS:-4}
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
FF=scripts/lib/check-fail-follow.sh; DD=scripts/lib/check-fail-dedupe.py; SW=scripts/sen-watch.sh; T=tests/test-sen-watch-remote-hosts.sh
tree() { mkdir -p "$1/scripts/lib" "$1/tests"; cp "$ROOT/$SW" "$1/scripts/"; cp "$ROOT/$FF" "$ROOT/$DD" "$ROOT/scripts/lib/die-with-parent.py" "$1/scripts/lib/"; cp "$ROOT/$T" "$1/tests/"; }
run() {   # run <dir> <name> <file> <old> <new>
  local w=$1; tree "$w"
  OLD="$4" NEW="$5" python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(1)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$w/$3" || { echo "NOT APPLIED: $2"; return; }
  TRIES=40 timeout -k 5 240 bash "$w/$T" > "$w/log" 2>&1
  if ! grep -q ' passed, ' "$w/log"; then echo "NO RESULT: $2"
  elif grep -q '^FAIL' "$w/log"; then echo "RED: $2 ($(grep -c '^FAIL' "$w/log"): $(grep -m1 '^FAIL' "$w/log" | cut -c7-100))"
  else echo "SURVIVED: $2"; fi; }
k=0
mutant() { [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0; k=$((k + 1)); run "$r/m$k" "$@" > "$r/r$(printf %02d "$k")" & [ $((k % JOBS)) = 0 ] && wait; return 0; }
tree "$r/base"; TRIES=40 bash "$r/base/$T" > "$r/base/log" 2>&1 || { echo "FAIL: the unmutated copy is not green"; grep '^FAIL' "$r/base/log"; exit 1; }
mutant one-state-dir-for-all $FF 'STATE="$STATE/hosts/$host"' ':'
mutant any-host-name         $FF '[[ $host =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]' 'true'
mutant local-journal         $FF '[ -z "$host" ] || SRC=$REMOTE' ':'
mutant ssh-can-prompt        $FF '-o BatchMode=yes ' ''
mutant dead-line-hangs       $FF '-o ServerAliveInterval=30 ' ''
mutant outage-not-said       $FF '  [ -n "$host" ] || return 0' '  return 0'
mutant outage-said-each-try  $FF ' && [ ! -e "$STATE/unread-said" ]' ''
mutant outage-said-at-once   $FF '[ $((now - since)) -ge "$UNREAD_AFTER" ]' 'true'
mutant outage-start-forgotten $FF "case \"\$since\" in ''|*[!0-9]*)" "case \"\$since\" in *)"
mutant outage-not-ended      $FF 'export CHECK_FAIL_READ_MARKS="$STATE/unread-since:$STATE/unread-said"' ':'
mutant marks-not-removed     $DD 'os.unlink(m)' 'pass'
mutant hang-is-no-outage      $DD 'signal.alarm(int(' '(int('
mutant quiet-host-dropped     $DD '            signal.alarm(0)
' ''
mutant any-line-is-a-reading  $DD "if marks and re.match(rb'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d', raw):" 'if marks:'
mutant hang-ends-with-noise   $DD 'signal.signal(signal.SIGALRM, lambda *_: os._exit(3))' 'pass'
mutant host-not-named        $DD "[:200] + ON + " "[:200] + "
mutant host-cut-off          $DD "% (name, status, rest))[:200] + ON + " "% (name, status, rest) + ON)[:200] + "
mutant no-other-host         $SW '  CFH_PIDS+=("$!")
done < <(cat "${SEN_WATCH_CHECK_HOSTS_FILE:-$HOME/.config/dreamteam/check-fail-hosts}" 2>/dev/null)' '  CFH_PIDS+=("$!")
done < /dev/null'
mutant list-elsewhere        $SW '${SEN_WATCH_CHECK_HOSTS_FILE:-$HOME/.config/dreamteam/check-fail-hosts}' '${SEN_WATCH_CHECK_HOSTS_FILE:-/dev/null}'
mutant repeats-followed      $SW '  cf_hosts="$cf_hosts$h "' '  :'
mutant this-host-over-ssh    $SW 'cf_hosts=" $(hostname -s 2>/dev/null || hostname) "' 'cf_hosts=" "'
mutant comment-is-a-host     $SW '  h=${h%%#*}' '  h=${h#"#"}'
mutant bad-name-not-said     $SW 'echo "check-fail-hosts: not a host name: $h" >&2; continue' 'continue'
mutant caller-names-the-host $SW 'unset CHECK_FAIL_HOST CHECK_FAIL_READ_MARKS' ':'
mutant followers-not-told    $SW 'for p in "${CFH_PIDS[@]}"; do kill -TERM -- "-$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; done' ':'
mutant not-tied-to-the-watch $SW 'CHECK_FAIL_HOST=$h DIE_WITH_PARENT_PPID=$CF_PARENT python3 -I "$CF_DIR/die-with-parent.py" -- bash' 'CHECK_FAIL_HOST=$h bash'
wait; cat "$r"/r[0-9]*; echo "$k mutants"
[ "$(cat "$r"/r[0-9]* | grep -c '^RED: ')" = "$k" ] && echo "ALL RED" || { echo "PERTURB FAIL"; exit 1; }
