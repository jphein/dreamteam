#!/usr/bin/env bash
# lane-relaunch.sh --only <lane> (Flow f6601a3e): a lane it does not start says why, one line per reason that holds:
# "lane is parked" (its record says so, or the parked-lanes file names it) and "lane has no registry record". Before
# this, a parked lane with no record got only "no lane named X is registered" (parked unsaid), and a parked lane
# with a record only "parked". Hermetic: a temp registry, parked-lanes file, log and a host name of its own; --dry-run,
# so no tmux is started. The last line is "lane-relaunch-parked-unregistered: N passed, M failed"; exit 1 on any FAIL.
set -u
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
R=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/lrpu.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
mkdir -p "$T/work" "$T/checks"
P=0; F=0
ok() { P=$((P + 1)); echo "PASS: $1"; }
bad() { F=$((F + 1)); echo "FAIL: $1"; }
E=(env -u TMUX -u TMUX_PANE "DREAMTEAM_TMUX_SOCKET=lrpu-$$" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked"
   "DREAMTEAM_CLAUDE_PROJECTS=$T/projects" "DREAMTEAM_CHECK_HOST=hosta" "DREAMTEAM_CHECKS_DIR=$T/checks" "DREAMTEAM_CONFIG=$T/cfg.json"
   "LANE_RELAUNCH_LOG=$T/relaunch.log" "LANE_RELAUNCH_SCOPE=off")
echo '{}' > "$T/cfg.json"
reg() { "${E[@]}" bash "$R/scripts/lane-registry.sh" "$@" > "$T/out" 2> "$T/err"; }
rel() { "${E[@]}" bash "$R/scripts/lane-relaunch.sh" "$@" > "$T/out" 2> "$T/err"; }
printf 'sleeper   # parked by hand, never registered\nnapper2\n' > "$T/parked"
reg record napper --cwd "$T/work" --parked yes || bad "setup: record napper ($(cat "$T/err"))"
reg record napper2 --cwd "$T/work" || bad "setup: record napper2 ($(cat "$T/err"))"

rel --dry-run --only ghost; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane ghost: lane has no registry record
lane-relaunch: no lane named ghost is registered for hosta: nothing done" ] \
  && ok "no record, not parked: the one reason, then nothing done" || bad "ghost: rc=$rc [$(cat "$T/out")]"

rel --dry-run --only sleeper; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane sleeper: lane is parked
lane sleeper: lane has no registry record
lane-relaunch: no lane named sleeper is registered for hosta: nothing done" ] \
  && ok "no record and named in the parked-lanes file: both reasons" || bad "sleeper: rc=$rc [$(cat "$T/out")]"

rel --dry-run --only napper; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane napper: not started: lane is parked" ] \
  && ok "a record that says parked: the reason" || bad "napper: rc=$rc [$(cat "$T/out")]"

rel --dry-run --only napper2; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane napper2: not started: lane is parked" ] \
  && ok "a record the parked-lanes file parks: the reason" || bad "napper2: rc=$rc [$(cat "$T/out")]"

rel --dry-run; rc=$?
grep -qx "lane napper: parked" "$T/out" && grep -qx "lane napper2: parked" "$T/out" \
  && ok "the boot path keeps its own parked line" || bad "boot: rc=$rc [$(cat "$T/out")]"

echo "lane-relaunch-parked-unregistered: $P passed, $F failed"; [ "$F" = 0 ]
