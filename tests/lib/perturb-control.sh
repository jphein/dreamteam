# perturb-control.sh: sourced by tests/perturb-heavy-run*.sh. The positive control's bound, its time and the mutants'
# bound (Flow 31850fc4). A fixed default (150 s) was under the suite's own time on a loaded host (194 s), so the control
# was killed at the bound and the run was void. Now the control runs under its own generous bound, is timed, and the
# mutants' bound is derived from that time; a control killed at its bound says TIMED OUT and exits 3, never read as
# a result.
#   MUTANT_TIMEOUT=<s>          fixed bound for the control and every mutant (the old knob, unchanged meaning).
#   PERTURB_CONTROL_TIMEOUT=<s> the control's bound when MUTANT_TIMEOUT is unset (default 1200).
#   PERTURB_MUTANT_FACTOR / PERTURB_MUTANT_MIN: the mutants' bound is max(FACTOR x control seconds, MIN), default 3 and 300.
# Use: TMO=$(perturb_control_tmo) before the control; after it, perturb_control_done RC SECONDS [WHAT] || exit $?
# (it prints the control line and sets TMO for the mutants).

perturb_num() { case "${1:-}" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }

perturb_control_tmo() {
  if [ -n "${MUTANT_TIMEOUT:-}" ]; then perturb_num "$MUTANT_TIMEOUT" 150; else perturb_num "${PERTURB_CONTROL_TIMEOUT:-}" 1200; fi
}

perturb_control_done() {   # RC SECONDS [WHAT]: 0 and TMO set on a green control; 3 timed out; 1 red
  local rc=$1 secs=$2 what=${3:-the unmutated test} f m
  case $rc in
    0) ;;
    124|137) echo "CONTROL TIMED OUT: $what was killed at its ${TMO}s bound after ${secs}s: the run is void, no mutant ran (raise PERTURB_CONTROL_TIMEOUT or MUTANT_TIMEOUT)"; return 3 ;;
    *) echo "CONTROL: $what is not green (rc $rc) in ${secs}s: no mutant ran"; return 1 ;;
  esac
  if [ -n "${MUTANT_TIMEOUT:-}" ]; then
    echo "control: $what green in ${secs}s (bound ${TMO}s); mutants bound ${TMO}s (MUTANT_TIMEOUT)"
    return 0
  fi
  f=$(perturb_num "${PERTURB_MUTANT_FACTOR:-}" 3); m=$(perturb_num "${PERTURB_MUTANT_MIN:-}" 300)
  TMO=$(( f * secs > m ? f * secs : m ))
  echo "control: $what green in ${secs}s (bound $(perturb_control_tmo)s); mutants bound ${TMO}s (max(${f} x ${secs}s, ${m}s))"
}
