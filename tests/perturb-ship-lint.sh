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
  '  if synced_path "$p"; then' '  if false; then' SHIP_TEMPLATE_SH
mutant "template: the helper's verdict inverted" "$ROOT/scripts/ship-template.sh" \
  '! "$LANE_WORKDIR" --check "$1"; return' '"$LANE_WORKDIR" --check "$1"; return' SHIP_TEMPLATE_SH
mutant "template: the built-in check dropped" "$ROOT/scripts/ship-template.sh" \
  'case "$p/" in "$(realpath -m -- "$HOME/Projects")"/*|"$(realpath -m -- "$HOME/.claude")"/*) return 0 ;; esac' ':' SHIP_TEMPLATE_SH
exit "$status"
