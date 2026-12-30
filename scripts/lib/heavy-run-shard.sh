# heavy-run-shard.sh: the job's half of `heavy-run.sh --shard I/N` (Flow a923bd22, Sen 2026-12-27 03:59 (c)).
# Source it in a perturbation script, then call heavy_run_shard_take first thing in the function that runs one mutant:
#
#   . "$DREAMTEAM/scripts/lib/heavy-run-shard.sh"
#   m() { heavy_run_shard_take || return 0; ...run the mutant...; }
#
# It counts its calls (K = 1, 2, ...) and returns 0 when this ticket takes the K-th mutant, (K-1) % N + 1 == I, else 1,
# so shards 1/N .. N/N together run every mutant exactly once, each a near-equal share in the script's own order.
# HEAVY_RUN_SHARD unset or empty (no --shard): every mutant. A value heavy-run would refuse exits the job with 22.
# It must be called in the shell that runs the mutants, never in a subshell (a subshell's count is lost): with a shard
# set, a call in a subshell stops the whole job (TERM, then KILL, since a harness that traps TERM would carry on and
# read green; #793 Oracle r2). That includes a loop piped once (`for ...; do m; done | tee log`): pipe the job's
# output from outside instead (heavy-run's own --summary or --detach LOG). A harness
# that cannot source this file writes the same rule inline and names HEAVY_RUN_SHARD, which heavy-run looks for.
HEAVY_RUN_SHARD_K=0
heavy_run_shard_take() {
  [ -z "${HEAVY_RUN_SHARD:-}" ] || [ "${BASH_SUBSHELL:-0}" = 0 ] || {   # a subshell's count is lost (#793 Oracle r1 note)
    echo "heavy_run_shard_take: called in a subshell (BASH_SUBSHELL=$BASH_SUBSHELL); its count would be lost; the whole job stops" >&2; kill -TERM "$$" 2>/dev/null; sleep 1; kill -KILL "$$" 2>/dev/null; exit 22; }
  HEAVY_RUN_SHARD_K=$((HEAVY_RUN_SHARD_K + 1))
  [ -n "${HEAVY_RUN_SHARD:-}" ] || return 0
  local re='^([1-9][0-9]{0,2})/([1-9][0-9]{0,2})$'
  if ! [[ "$HEAVY_RUN_SHARD" =~ $re ]] || [ "${BASH_REMATCH[1]}" -gt "${BASH_REMATCH[2]}" ]; then
    echo "heavy_run_shard_take: HEAVY_RUN_SHARD is no I/N with 1 <= I <= N <= 999" >&2; exit 22
  fi
  [ $(( (HEAVY_RUN_SHARD_K - 1) % BASH_REMATCH[2] + 1 )) = "${BASH_REMATCH[1]}" ]
}
