#!/usr/bin/env bash
# dreamteam tests: every suite that runs scripts/compact-guard.sh keeps the HANDOFF rotation it launches on PreCompact
# away from real state. Each such suite is run STANDALONE (not under run.sh) on a copy of the repo, as a lane host
# would run it: HOME is a temp dir, the host's overlay lists a lane HANDOFF, and no DREAMTEAM_* seam is inherited. The
# rotation's real-path log under that HOME ($HOME/.claude/state/dreamteam/handoff-rotation.log) must stay absent, and
# the listed HANDOFF must stay as it was.
# Positive control first: the rotation run directly in that environment DOES write that log, so the instrument can see.
# $HERMETIC_SUITES narrows the suites run (default: all four). The tree under test: $HERMETIC_SRC (tests/perturb-compact-guard-hermetic.sh points it at a mutated copy), else this repo.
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

mkdir -p "$T/repo" "$T/home" "$T/w"
tar -C "$SRC" --exclude=./.git -cf - . | tar -C "$T/repo" -xf - || { echo "cannot copy $SRC"; exit 2; }
printf '## RESUME 10:00\nkeep\n## OLD\nold\n' > "$T/w/HANDOFF-a.md"; cp "$T/w/HANDOFF-a.md" "$T/handoff-before"
printf '{"handoffRotation": {"lanes": {"lanea": ["%s/HANDOFF-a.md"]}}}\n' "$T/w" > "$T/repo/config.lanehost.json"
LOG="$T/home/.claude/state/dreamteam/handoff-rotation.log"
# a lane host, standalone: a temp HOME, the host named lanehost, no seam from the caller
lanehost() {
  env -u DREAMTEAM_HANDOFF_ROTATE_LOG -u DREAMTEAM_LANE_REGISTRY -u DREAMTEAM_CONFIG -u DREAMTEAM_STATE \
      -u DREAMTEAM_CHECKS_DIR -u DREAMTEAM_CHECK_HOST -u CLAUDE_PLUGIN_ROOT -u XDG_CONFIG_HOME -u XDG_STATE_HOME \
      -u XDG_DATA_HOME -u XDG_CACHE_HOME HOME="$T/home" DREAMTEAM_HOST=lanehost "$@"
}

# positive control: the rotation itself, in this environment, logs to the temp HOME's real path
printf '{"hook_event_name":"PreCompact"}' | lanehost CLAUDE_PLUGIN_ROOT="$T/repo" python3 -I -B "$T/repo/scripts/lib/handoff_rotate.py" hook 2>/dev/null
[ -s "$LOG" ] && ok "control: in this environment the rotation writes \$HOME/.claude/state/dreamteam/handoff-rotation.log" \
  || bad "control: the rotation wrote no log in this environment (the check below would see nothing)"
rm -f -- "$LOG"

ALL="test-compact-log test-lifecycle test-palace test-handoff-rotate"
for s in ${HERMETIC_SUITES:-$ALL}; do
  [ -f "$T/repo/tests/$s.sh" ] || { bad "$s: suite not found"; continue; }
  (cd "$T/repo" && lanehost timeout 300 nice -n 10 bash "tests/$s.sh") >"$T/$s.out" 2>&1
  if [ -e "$LOG" ]; then bad "$s: wrote the real-path rotation log ($(head -c 200 "$LOG"))"; rm -f -- "$LOG"
  else ok "$s: the real-path rotation log stays absent"; fi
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
