#!/usr/bin/env bash
# dreamteam tests: every suite that runs scripts/compact-guard.sh keeps the HANDOFF rotation it launches on PreCompact
# away from real state. Each such suite is run STANDALONE (not under run.sh) on a copy of the repo, as a lane host
# would run it: HOME is a temp dir, the host's overlay lists a lane HANDOFF, and every other DREAMTEAM_* seam the
# rotation reads is INHERITED pointing at a trap (xreview #556 r1 item 7): a config whose host overlays are FIFOs that
# mark a read, and a registry log, a trace file and two pause flags in a dir nothing may write. Each suite must pass
# (rc 0), leave the rotation's real-path log under that HOME ($HOME/.claude/state/dreamteam/handoff-rotation.log)
# absent, leave the trap dir empty and the listed HANDOFF as it was.
# Positive controls first: the rotation run directly in that environment DOES write that log, and does read the
# inherited config, so each instrument can see. The script overrides test-handoff-rotate honors (HANDOFF_ROTATE_PY,
# COMPACT_GUARD_SH) are exported here pointing at trap scripts that mark when run, as a caller might leave them; the
# wrapper clears them (xreview #556 r2 item 5), and a mark fails the suite's check. The repo copy's `git init` reads
# no global or system git config and no inherited GIT_* variable.
# What this proves is bounded: the seams named in lanehost() and traps() below, not every inherited variable.
# $HERMETIC_SUITES narrows the suites run (default: all five). The tree under test: $HERMETIC_SRC (tests/perturb-compact-guard-hermetic.sh points it at a mutated copy), else this repo.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${HERMETIC_SRC:-$ROOT}"
export PYTHONDONTWRITEBYTECODE=1
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-cg-hermetic.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
export PYTHONPYCACHEPREFIX="$T/pyc"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

mkdir -p "$T/repo" "$T/home" "$T/w" "$T/trap"
tar -C "$SRC" --exclude=./.git -cf - . | tar -C "$T/repo" -xf - || { echo "cannot copy $SRC"; exit 2; }
GITU=(); for v in $(compgen -e); do case "$v" in GIT_*) GITU+=(-u "$v");; esac; done   # no inherited GIT_* reaches it
env "${GITU[@]}" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$T/repo" init -q \
  || { echo "cannot git init the copy"; exit 2; }   # compact-guard's snapshot names the branch
printf '## RESUME 10:00\nkeep\n## OLD\nold\n' > "$T/w/HANDOFF-a.md"; cp "$T/w/HANDOFF-a.md" "$T/handoff-before"
printf '{"handoffRotation": {"lanes": {"lanea": ["%s/HANDOFF-a.md"]}}}\n' "$T/w" > "$T/repo/config.lanehost.json"
# the trap config: a base that is one JSON object, and for every host name a suite may use an overlay that is a FIFO.
# Whoever opens one to read it leaves a mark in $T/trap (the writer below opens the FIFO, which waits for a reader,
# then marks) and reads text that is not JSON. Each writer stops when its FIFO is gone, and the EXIT trap stops it by pid.
mkdir -p "$T/trapcfg"; printf '{}\n' > "$T/trapcfg/config.json"
TRAP_PIDS=()
trap 'kill "${TRAP_PIDS[@]}" 2>/dev/null; rm -rf -- "$T"' EXIT
for h in lanehost dreamteam-test testhost; do
  f="$T/trapcfg/config.$h.json"; mkfifo "$f" || { echo "cannot make $f"; exit 2; }
  ( trap '' PIPE   # a reader that closes early must not end the writer
    while [ -p "$f" ]; do { : > "$T/trap/read-config.$h"; printf '{"handoffRotation": '; } > "$f"; done ) 2>/dev/null &
  TRAP_PIDS+=("$!")
done
LOG="$T/home/.claude/state/dreamteam/handoff-rotation.log"
# the script overrides a caller may have left set: each points at a trap that marks $T/trap when run
mkdir -p "$T/trapbin"
printf 'open(%s, "w").close()\n' "'$T/trap/ran-HANDOFF_ROTATE_PY'" > "$T/trapbin/handoff_rotate.py"
printf ': > %q\n' "$T/trap/ran-COMPACT_GUARD_SH" > "$T/trapbin/compact-guard.sh"
export HANDOFF_ROTATE_PY="$T/trapbin/handoff_rotate.py" COMPACT_GUARD_SH="$T/trapbin/compact-guard.sh"
# a lane host, standalone: a temp HOME, the host named lanehost, no seam from the caller but the traps
lanehost() {
  env -u DREAMTEAM_HANDOFF_ROTATE_LOG -u DREAMTEAM_LANE_REGISTRY -u DREAMTEAM_CONFIG -u DREAMTEAM_STATE \
      -u DREAMTEAM_CHECKS_DIR -u DREAMTEAM_CHECK_HOST -u CLAUDE_PLUGIN_ROOT -u XDG_CONFIG_HOME -u XDG_STATE_HOME \
      -u XDG_DATA_HOME -u XDG_CACHE_HOME -u DREAMTEAM_LANE_REGISTRY_LOG -u DREAMTEAM_HANDOFF_ROTATE_PAUSE \
      -u DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT -u DREAMTEAM_HANDOFF_ROTATE_TRACE \
      -u HANDOFF_ROTATE_PY -u COMPACT_GUARD_SH HOME="$T/home" DREAMTEAM_HOST=lanehost "$@"
}
traps() {   # traps <cmd…>: lanehost, with the seams a suite must clear for itself inherited, each pointing at a trap
  lanehost DREAMTEAM_CONFIG="$T/trapcfg/config.json" DREAMTEAM_LANE_REGISTRY_LOG="$T/trap/registry.log" \
    DREAMTEAM_HANDOFF_ROTATE_TRACE="$T/trap/trace" DREAMTEAM_HANDOFF_ROTATE_PAUSE="$T/trap/pause" \
    DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT="$T/trap/pause-commit" "$@"
}

# positive controls: the rotation itself, in this environment, logs to the temp HOME's real path; and with the traps
# inherited it reads the trap config (so a suite that does not clear it is seen)
printf '{"hook_event_name":"PreCompact"}' | lanehost CLAUDE_PLUGIN_ROOT="$T/repo" python3 -I -B "$T/repo/scripts/lib/handoff_rotate.py" hook 2>/dev/null
[ -s "$LOG" ] && ok "control: in this environment the rotation writes \$HOME/.claude/state/dreamteam/handoff-rotation.log" \
  || bad "control: the rotation wrote no log in this environment (the check below would see nothing)"
rm -f -- "$LOG"
CTL=$(printf '{"hook_event_name":"PreCompact"}' | traps CLAUDE_PLUGIN_ROOT="$T/repo" DREAMTEAM_HANDOFF_ROTATE_LOG="$T/ctl.log" \
      timeout 30 python3 -I -B "$T/repo/scripts/lib/handoff_rotate.py" hook 2>&1 >/dev/null)
if [ -e "$T/trap/read-config.lanehost" ]; then case "$CTL" in *"config not usable"*) ok "control: an inherited DREAMTEAM_CONFIG reaches the rotation, and its read leaves a mark" ;;
  *) bad "control: the trap overlay was read but the rotation did not say so ('$CTL')" ;; esac
else bad "control: the trap config left no mark ('$CTL'): the check below would see nothing"; fi
rm -f -- "$T/trap/read-config.lanehost"
# the override traps mark when run the way test-handoff-rotate runs HR and CG
python3 -I -B "$HANDOFF_ROTATE_PY" hook </dev/null >/dev/null 2>&1; bash "$COMPACT_GUARD_SH" </dev/null >/dev/null 2>&1
[ -e "$T/trap/ran-HANDOFF_ROTATE_PY" ] && [ -e "$T/trap/ran-COMPACT_GUARD_SH" ] \
  && ok "control: the inherited HANDOFF_ROTATE_PY and COMPACT_GUARD_SH traps leave a mark when run" \
  || bad "control: an override trap left no mark ($(ls -A "$T/trap" | tr '\n' ' ')): the check below would see nothing"
rm -f -- "$T/trap/ran-HANDOFF_ROTATE_PY" "$T/trap/ran-COMPACT_GUARD_SH"

ALL="test-compact-log test-lifecycle test-palace test-handoff-rotate test-compaction-stamp"
for s in ${HERMETIC_SUITES:-$ALL}; do
  [ -f "$T/repo/tests/$s.sh" ] || { bad "$s: suite not found"; continue; }
  (cd "$T/repo" && traps timeout 300 nice -n 10 bash "tests/$s.sh") >"$T/$s.out" 2>&1; rc=$?
  [ "$rc" = 0 ] && ok "$s: passes standalone with the traps inherited" \
    || bad "$s: rc $rc standalone with the traps inherited ($(grep -m 3 '^FAIL' "$T/$s.out" | tr '\n' ' ' | cut -c1-300))"
  if [ -e "$LOG" ]; then bad "$s: wrote the real-path rotation log ($(head -c 200 "$LOG"))"; rm -f -- "$LOG"
  else ok "$s: the real-path rotation log stays absent"; fi
  if [ -z "$(ls -A "$T/trap")" ]; then ok "$s: no inherited seam was used (nothing written to one, the trap config never read)"
  else bad "$s: used an inherited seam: $(ls -A "$T/trap" | tr '\n' ' ')"; rm -rf -- "${T:?}/trap"; mkdir -p "$T/trap"; fi
  cmp -s "$T/w/HANDOFF-a.md" "$T/handoff-before" && ok "$s: the overlay's listed HANDOFF is untouched" \
    || { bad "$s: the listed HANDOFF changed"; cp "$T/handoff-before" "$T/w/HANDOFF-a.md"; }
done

# every suite that names compact-guard.sh is in ALL (a new one must be added there, and so proven)
miss=""
for f in "$SRC"/tests/test-*.sh; do
  b=$(basename "$f" .sh); [ "$b" = test-compact-guard-hermetic ] && continue
  grep -q 'compact-guard' "$f" || continue
  case " $ALL " in *" $b "*) ;; *) miss="$miss $b";; esac
done
[ -z "$miss" ] && ok "every suite that runs compact-guard.sh is checked here" || bad "suites that run compact-guard.sh but are not checked:$miss"

echo "compact-guard hermetic: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
