#!/usr/bin/env bash
# dreamteam — static checks of the CHECK plugin-cache unit pair (systemd/dreamteam-plugin-cache.{service,timer}).
# Static only: nothing is installed, enabled or started. The PATH rules are in test-unit-path.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${PCU_ROOT:-$HERE}"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }

# judge <service> <timer>: 0 when the pair is well formed
judge() {
  local s="$1" t="$2"
  [ -s "$s" ] && [ -s "$t" ] || return 1
  grep -qx 'Type=oneshot' "$s" || return 1
  grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/plugin-cache-check.sh' "$s" || return 1
  grep -qE '^TimeoutStartSec=[0-9]' "$s" || return 1
  if grep -qE '^ExecStart=.*(scratch|/tmp|/var/tmp)' "$s"; then return 1; fi
  grep -qx 'WantedBy=timers.target' "$t" || return 1
  grep -qE '^(OnCalendar|OnUnitActiveSec)=.+' "$t" || return 1
  return 0
}
S="$ROOT/systemd/dreamteam-plugin-cache.service"; T="$ROOT/systemd/dreamteam-plugin-cache.timer"
if judge "$S" "$T"; then ok; else bad "the shipped pair is well formed"; fi
if [ -f "$ROOT/scripts/plugin-cache-check.sh" ]; then ok; else bad "ExecStart names a script that exists in the repo"; fi

d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
# mut <name> <sed expr on service> <sed expr on timer>: the mutated pair must be REFUSED
mut() {
  sed "$2" "$S" > "$d/$1.service"; sed "$3" "$T" > "$d/$1.timer"
  if cmp -s "$d/$1.service" "$S" && cmp -s "$d/$1.timer" "$T"; then bad "mutant $1 was not applied"; return; fi
  if judge "$d/$1.service" "$d/$1.timer"; then bad "mutant $1 is refused"; else ok; fi
}
mut notoneshot 's/^Type=oneshot/Type=simple/' p
mut otherscript 's#plugin-cache-check.sh#claude-md-size-check.sh#' p
mut scratchpath 's#%h/Projects/dreamteam/scripts#%h/Projects/dreamteam/scratch/x#' p
mut notimeout '/^TimeoutStartSec=/d' p
mut nowantedby p '/^WantedBy=/d'
mut noschedule p '/^OnUnitActiveSec=/d'

if command -v systemd-analyze >/dev/null 2>&1; then
  u="$d/u"; mkdir -p "$u"
  cp "$T" "$u/"; sed 's#^ExecStart=.*#ExecStart=/bin/true#' "$S" > "$u/dreamteam-plugin-cache.service"
  if systemd-analyze verify "$u/dreamteam-plugin-cache.timer" "$u/dreamteam-plugin-cache.service" >/dev/null 2>&1; then ok; else bad "units verify"; fi
  printf '[Timer]\nOnCalendar=not a time\n' > "$u/broken.timer"; : > "$u/broken.service"
  if systemd-analyze verify "$u/broken.timer" >/dev/null 2>&1; then bad "positive control: a broken timer must fail verify"; else ok; fi
fi
if [ "$fail" -eq 0 ]; then echo "ALL PASS ($pass)"; exit 0; fi
echo "$fail FAIL ($pass ok)"; exit 1
