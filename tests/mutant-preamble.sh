# shellcheck shell=bash
# mutant-preamble.sh: the first thing a mutant runner here (perturb-*) does, before it makes a file or starts a suite:
#   bash    . "$(dirname "$0")/mutant-preamble.sh" "$@" || exit 2
# (the same preamble as claude-config's hooks/tests/mutant-preamble.sh, #739, reading THIS tree's heavy-run.sh.)
# Any argument is refused (2): a runner that takes one reads it first and passes on only what it does not know. On a gate host the
# mutants run only inside a heavy-run --small or --long ticket; a bare run is refused (2).
if [ "$#" -gt 0 ]; then
  printf 'usage: %s does not take: %s (the top of the file says what it takes); nothing was run\n' "${0##*/}" "$(printf '%q ' "$@")" >&2; exit 2
fi
mutant_hr=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/heavy-run.sh
# Inside a ticket: a process above this one is a heavy-run that holds a --small or --long slot now: the small lock or a small slot
# K (LOCK.K, the small class has slots), or the long lock (the long class has one slot, so a long LOCK.K is no ticket). The lock
# is the proof, read from /proc. The heavy slot does not count: heavy-run takes no mutants there. A lock that is
# not the usual one does not either. The usual ones are read from heavy-run's own text; not found there, no run counts as a ticket.
mutant_in_ticket() {
  local p=$PPID cmd l fd k locks
  mapfile -t locks < <(grep -oE '\{HEAVY_RUN_SMALL_LOCK:-\$HOME/[^}"]+' "$mutant_hr" | sed 's/^[^/]*//' | sort -u \
    | while read -r l; do for k in "" .2 .3 .4 .5 .6 .7 .8; do printf '%s%s\n' "$l" "$k"; done; done
    grep -oE '\{HEAVY_RUN_LONG_LOCK:-\$HOME/[^}"]+' "$mutant_hr" | sed 's/^[^/]*//' | sort -u)
  while [ "${p:-0}" -gt 1 ]; do
    cmd=(); mapfile -d '' -t cmd < "/proc/$p/cmdline"
    if [ "$(basename -- "${cmd[1]:-none}")" = heavy-run.sh ]; then
      for l in "${locks[@]}"; do
        for fd in "/proc/$p/fd/"*; do
          [ "$fd" -ef "$HOME$l" ] && grep -qE 'FLOCK +ADVISORY +WRITE' "/proc/$p/fdinfo/${fd##*/}" && return 0
        done
      done
    fi
    p=$(awk '$1 == "PPid:" { print $2 }' "/proc/$p/status")
  done 2>/dev/null
  return 1
}
# A bare run: is this a gate host? heavy-run answers with its own list: --small never runs on a gate host that is no lane host, and
# with no lane hosts that is every gate host. --probe runs nothing; it answers free (0), low on disk (5) or busy (75). Any other
# answer (22: a gate host, or a list or host name it cannot read; no heavy-run; a timeout) means no mutant runs.
if ! mutant_in_ticket; then
  mutant_rc=0; mutant_why=$(HEAVY_RUN_LANE_HOSTS="" timeout -k 2 20 bash "$mutant_hr" --probe --small 2>&1) || mutant_rc=$?
  case $mutant_rc in
    0|5|75) ;;
    *) mutant_why=${mutant_why%%$'\n'*}; mutant_why=${mutant_why%%;*}
       printf 'no mutant runs here outside a heavy-run --small or --long ticket: heavy-run does not clear this host (rc %s): %s\nin a ticket: heavy-run.sh --small --who NAME --detach LOG -- bash %s\n' \
         "$mutant_rc" "${mutant_why:0:300}" "$0" >&2; exit 2 ;;
  esac
fi
unset -f mutant_in_ticket; unset mutant_hr mutant_rc mutant_why
