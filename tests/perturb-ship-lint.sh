#!/usr/bin/env bash
# dreamteam — perturb-ship-lint.sh (by hand, not under run.sh): each mutant of ship-lint's reader or of the template
# must turn tests/test-ship-lint.sh red. A mutant that does not apply is reported as NOT APPLIED (it tests nothing).
set -uo pipefail
# a .py mutant must never run old bytecode (tests/test-perturb-bytecode.sh, friction row 537)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
status=0

mutant() { # name, file, python-literal old, python-literal new, env var to point at the mutant
  local name="$1" src="$2" old="$3" new="$4" seam="$5" dst="$TMP/$(basename "$2")"
  cp "$src" "$dst"
  if ! python3 -I -c 'import sys; p,o,n=sys.argv[1:4]; s=open(p).read(); assert s.count(o)==1; open(p,"w").write(s.replace(o,n))' "$dst" "$old" "$new" 2>/dev/null; then
    echo "NOT APPLIED  $name"; status=1; return
  fi
  if env "$seam=$dst" bash "$ROOT/tests/test-ship-lint.sh" >"$TMP/out" 2>&1; then
    echo "SURVIVED     $name"; status=1
  else
    echo "red (killed) $name: $(grep -c '  FAIL' "$TMP/out") failing checks"
  fi
}

mutant "R1 off (no-errexit never reported)" "$ROOT/scripts/lib/ship_lint.py" \
  'if not seen_errexit and first_stage:' 'if False:' SHIP_LINT_PY
mutant "template: red-first check dropped" "$ROOT/scripts/ship-template.sh" \
  '[ "$red" -gt 0 ] || die' 'true || die' SHIP_TEMPLATE_SH
mutant "template: staged-file check dropped" "$ROOT/scripts/ship-template.sh" \
  '[ -f "$STAGE/$f" ] || die' 'true || die' SHIP_TEMPLATE_SH
mutant "W4 off (a synced draft never warned)" "$ROOT/scripts/lib/ship_lint.py" \
  'if DRAFT.search(sm.group(0)):' 'if False:' SHIP_LINT_PY
mutant "template: the synced check dropped" "$ROOT/scripts/ship-template.sh" \
  '    0) echo "ship: $p is under a synced tree' '    9) echo "ship: $p is under a synced tree' SHIP_TEMPLATE_SH
mutant "template: the helper's verdict inverted" "$ROOT/scripts/ship-template.sh" \
  '"$LANE_WORKDIR" --check "$1" && return 1; return 0' '"$LANE_WORKDIR" --check "$1" && return 0; return 1' SHIP_TEMPLATE_SH
mutant "template: the built-in check dropped" "$ROOT/scripts/ship-template.sh" \
  'case "$p/" in "$b1"/*|"$b2"/*) return 0 ;; esac' ':' SHIP_TEMPLATE_SH
mutant "template: a failed realpath passes" "$ROOT/scripts/ship-template.sh" \
  '"$HOME/.claude") || return 2' '"$HOME/.claude") || return 1' SHIP_TEMPLATE_SH
mutant "template: the no-helper warning dropped" "$ROOT/scripts/ship-template.sh" \
  '[ -x "$LANE_WORKDIR" ] || echo "ship: lane-workdir.sh not found' '[ -x "$LANE_WORKDIR" ] || : "ship: lane-workdir.sh not found' SHIP_TEMPLATE_SH
mutant "template: a missing name below an unsearchable dir accepted" "$ROOT/scripts/ship-template.sh" \
  '[ -z "$tail" ] || { [ -d "$r" ] && [ -x "$r" ]; } || return 1' ':' SHIP_TEMPLATE_SH
mutant "template: lenient realpath -m in the fallback" "$ROOT/scripts/ship-template.sh" \
  'realpath -e -- "$p" 2>/dev/null && printf .' 'realpath -m -- "$p" 2>/dev/null && printf .' SHIP_TEMPLATE_SH
mutant "template: the sentinel dropped (a trailing newline stripped)" "$ROOT/scripts/ship-template.sh" \
  'if r=$(realpath -e -- "$p" 2>/dev/null && printf .); then' 'if r=$(realpath -e -- "$p" 2>/dev/null); then' SHIP_TEMPLATE_SH
mutant "template: a resolved name with a newline accepted" "$ROOT/scripts/ship-template.sh" \
  "case \$r in ''|*\"\$nl\"*) return 1 ;; esac" ':' SHIP_TEMPLATE_SH
mutant "template: a relative STAGE not made absolute" "$ROOT/scripts/ship-template.sh" \
  'case $STAGE in /*) ;; *) STAGE="$PWD/$STAGE" ;; esac' ':' SHIP_TEMPLATE_SH
mutant "template: a newline in a given path not refused" "$ROOT/scripts/ship-template.sh" \
  'case $p in *"$nl"*) return 1 ;; esac' ':' SHIP_TEMPLATE_SH
mutant "template: a root's trailing slash kept (a root of / matches nothing)" "$ROOT/scripts/ship-template.sh" \
  'local b1=${r1%/} b2=${r2%/}' 'local b1=$r1 b2=$r2' SHIP_TEMPLATE_SH
exit "$status"
