#!/usr/bin/env bash
# dreamteam - tests/perturb-heavy-run-caller.sh: one mutant per rule of THE CALLER (scripts/heavy-run.sh), by hand, not run.sh.
# Each is a string replace on a COPY of scripts/; one that does not apply exactly once, or whose run gives no count, fails the
# runner; each must turn tests/test-heavy-run-caller.sh red. JOBS at a time (default 4); ONLY_M=<regex> picks some by name.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; JOBS=${JOBS:-4}; T=tests/test-heavy-run-caller.sh; F=scripts/heavy-run.sh
mkdir -p "$HOME/.cache"; r=$(mktemp -d "$HOME/.cache/perturb-hr-caller.XXXXXX") || exit 1
trap 'rm -rf "${r:?}"' EXIT
tree() { mkdir -p "$1/tests"; cp -r "$ROOT/scripts" "$1/"; cp "$ROOT/$T" "$1/tests/"; }
run() {   # run <dir> <name> <old> <new>
  local w=$1; tree "$w"
  OLD="$3" NEW="$4" python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(1)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$w/$F" || { echo "NOT APPLIED: $2"; return; }
  timeout -k 5 150 bash "$w/$T" > "$w/log" 2>&1
  if ! grep -q ' passed, ' "$w/log"; then echo "NO RESULT: $2"
  elif grep -q '^FAIL' "$w/log"; then echo "RED: $2 ($(grep -c '^FAIL' "$w/log"): $(grep -m1 '^FAIL' "$w/log" | cut -c7-120))"
  else echo "SURVIVED: $2"; fi; }
k=0
tree "$r/base"; bash "$r/base/$T" > "$r/base/log" 2>&1 || { echo "FAIL: the unmutated copy is not green"; grep '^FAIL' "$r/base/log"; exit 1; }
mutant() {   # mutant <name> <old> <new>   (test-heavy-run-anchors.sh reads the calls below this function)
  [[ -z "${ONLY_M:-}" || $1 =~ $ONLY_M ]] || return 0
  k=$((k + 1)); run "$r/m$k" "$@" > "$r/r$(printf %02d "$k")" & [ $((k % JOBS)) = 0 ] && wait; return 0
}
mutant host-run-not-held      'run="$run && export HEAVY_RUN_CALLER=ssh"' ':'
mutant shared-connection      ' -o ControlPath=none' ''
mutant may-become-a-master    ' -o ControlMaster=no' ''
mutant unit-ended-by-silence  '"${HEAVY_RUN_CALLER_SILENT:-0}"' '"${HEAVY_RUN_CALLER_SILENT:-900}"'
mutant units-limit-dropped    '"${HEAVY_RUN_CALLER_SILENT:-0}"' '0'
mutant limit-not-sent         '[ -z "${HEAVY_RUN_CALLER_SILENT:-}" ] || run=' 'true || run='
mutant job-sees-the-limit     '; unset HEAVY_RUN_CALLER_SILENT' ''
mutant none-is-held-host      'islocal "$pick" && [ "$CALLER" != none ]; then' 'islocal "$pick"; then'
mutant none-is-held-by-hand   'elif [ "$CALLER" != none ] && [' 'elif ['
mutant none-lost-in-the-unit  '[ "$CALLER" != none ] || export HEAVY_RUN_CALLER=none' ':'
mutant no-reason-given        '|| ! caller_silent || echo' '|| true || echo'
mutant job-sees-the-marker    'unset HEAVY_RUN_CALLER ' 'export HEAVY_RUN_CALLER '
mutant no-sign-of-life        ' -o ServerAliveInterval=30 -o ServerAliveCountMax=60' ''
mutant dead-caller-ignored    'if ! alive "$CPID" "$cst" ||' 'if'
mutant silence-ignored        '"$cst" || caller_silent; then' '"$cst"; then'
mutant any-silence-is-gone    ' && [ "$a" -ge $((CBEAT * 1000)) ]' ''
mutant limit-0-is-a-limit     '[ "$CBEAT" != 0 ] && read -r cip' 'read -r cip'
mutant unreadable-is-gone     '[[ "$out" =~ lastrcv:([0-9]{1,15}) ]] || return 1' '[[ "$out" =~ lastrcv:([0-9]{1,15}) ]] || return 0'
mutant ss-failure-is-gone     '2>/dev/null) || return 1
  [[ "$out" =~ lastrcv' '2>/dev/null) || return 0
  [[ "$out" =~ lastrcv'
mutant another-connection     ' and dst = $cip and dport = :$cport' ''
mutant adopted-is-a-caller    'in systemd|init) false ;; esac' 'in systemd|init) : ;; esac'
mutant typed-run-not-held     'in sshd*) CPID=$p; break ;; esac' 'in sshd*) break ;; esac'
mutant any-run-is-held        '!= none ] && [ "$ATTACHED" = 1 ] && [ -n' '!= none ] && [ -n'
mutant nohup-is-held          '& 1)) = 1 ]; }; then' '& 1)) = 2 ]; }; then'
mutant any-parent-is-a-caller 'in sshd*) CPID' 'in *) CPID'
mutant waiter-not-recorded    '[ ! -e "$QDIR/$ME" ] || jobrec 143' '[ -e "$QDIR/$ME" ] || jobrec 143'
mutant long-job-has-no-group  '[ -z "$CPID" ] || [ "$HOLDMAX$SCAP" != 00 ] || JOB=' 'false && JOB='
mutant watcher-outlives-run   'while alive $$ "$mst"; do' 'while :; do'
wait; cat "$r"/r[0-9]*; echo "$k mutants"
[ "$(cat "$r"/r[0-9]* | grep -c '^RED: ')" = "$k" ] && echo "ALL RED" || { echo "PERTURB FAIL"; exit 1; }
