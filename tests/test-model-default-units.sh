#!/usr/bin/env bash
# dreamteam — static checks of the CHECK model-default unit pair (systemd/dreamteam-model-default.{service,timer}).
# Static only: nothing is installed, enabled or started. The PATH rules are in test-unit-path.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${MDU_ROOT:-$HERE}"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }

# names_remain <service>: 0 when ANY line names RemainAfterExit (any section, any value, a comment too). The shipped
# service must not set it at all: its default (false) is what the timer needs. Refusing every mention is the whole
# rule, so no hand-written reader of systemd's syntax decides it (xreview r1-r3 found five places where such a
# reader and systemd disagree: continuations, a space after the backslash, comments ending in a backslash, an empty
# or invalid boolean keeping the earlier value, an unfinished line at EOF). A key cannot be split across lines:
# systemd joins a continuation with a space, so "RemainAfter\<newline>Exit" is no key at all.
names_remain() { grep -q 'RemainAfterExit' "$1"; }

# judge <service> <timer>: 0 when the pair is well formed
judge() {
  local s="$1" t="$2"
  [ -s "$s" ] && [ -s "$t" ] || return 1
  grep -qx 'Type=oneshot' "$s" || return 1
  grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/model-default-check.sh' "$s" || return 1
  grep -qE '^TimeoutStartSec=[0-9]' "$s" || return 1
  if grep -qE '^ExecStart=.*(scratch|/tmp|/var/tmp)' "$s"; then return 1; fi
  # a oneshot that stays active after its first run is never started again: the service may not name RemainAfterExit
  if names_remain "$s"; then return 1; fi
  grep -qx 'WantedBy=timers.target' "$t" || return 1
  # the CHECK line and docs/CHECKS.md say "5 min after boot, then hourly": the timer must say so too.
  # OnBootSec is the first activation; without it OnUnitActiveSec has nothing to count from.
  grep -qx 'OnBootSec=5min' "$t" || return 1
  grep -qx 'OnUnitActiveSec=1h' "$t" || return 1
  if grep -qE '^OnCalendar=' "$t"; then return 1; fi
  return 0
}
S="$ROOT/systemd/dreamteam-model-default.service"; T="$ROOT/systemd/dreamteam-model-default.timer"
if judge "$S" "$T"; then ok; else bad "the shipped pair is well formed"; fi
if [ -f "$ROOT/scripts/model-default-check.sh" ]; then ok; else bad "ExecStart names a script that exists in the repo"; fi

d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
# mut <name> <sed expr on service> <sed expr on timer>: the mutated pair must be REFUSED
mut() {
  sed "$2" "$S" > "$d/$1.service"; sed "$3" "$T" > "$d/$1.timer"
  if cmp -s "$d/$1.service" "$S" && cmp -s "$d/$1.timer" "$T"; then bad "mutant $1 was not applied"; return; fi
  if judge "$d/$1.service" "$d/$1.timer"; then bad "mutant $1 is refused"; else ok; fi
}
mut notoneshot 's/^Type=oneshot/Type=simple/' p
mut otherscript 's#model-default-check.sh#claude-md-size-check.sh#' p
mut scratchpath 's#%h/Projects/dreamteam/scripts#%h/Projects/dreamteam/scratch/x#' p
mut notimeout '/^TimeoutStartSec=/d' p
mut nowantedby p '/^WantedBy=/d'
mut noschedule p '/^OnUnitActiveSec=/d'
mut daily p 's/^OnUnitActiveSec=1h/OnUnitActiveSec=1d/'
mut calendartoo p '/^OnUnitActiveSec=/a OnCalendar=daily'
# xreview r1 #1: without OnBootSec nothing ever starts the first run, so OnUnitActiveSec has nothing to count from
mut noboot p '/^OnBootSec=/d'
# xreview r1 #2: a oneshot that stays "active" after its first run is never started again by the timer
mut remainyes '/^Type=oneshot/a RemainAfterExit=yes' p
mut remaintrue '/^Type=oneshot/a RemainAfterExit=true' p
mut remain1 '/^Type=oneshot/a RemainAfterExit=1' p
mut remainon '/^Type=oneshot/a RemainAfterExit=On' p
# strict: even an explicit false value is refused (the key may not appear; the default is false)
mut remainno '/^Type=oneshot/a RemainAfterExit=no' p
# xreview r2 #1, #2 and r3: forms systemd reads as a true value, and false ones; under the strict rule every one that
# names the key is refused.
# appended <name> <text added to the end of the service> <0 accepted | 1 refused>
appended() {
  { cat "$S"; printf '%s' "$2"; } > "$d/$1.service"
  if judge "$d/$1.service" "$T"; then r=0; else r=1; fi
  if [ "$r" = "$3" ]; then ok; else bad "appended $1 is $([ "$3" = 0 ] && echo accepted || echo refused)"; fi
}
appended remaincont $'\n[Service]\nRemainAfterExit=\\\nyes\n' 1
appended remaincontspaced $'\n[Service]\nRemainAfterExit = \\\n   true\n' 1
appended remainoverride $'\n[Service]\nRemainAfterExit=yes\n\n[Service]\nRemainAfterExit=no\n' 1
appended remainreverse $'\n[Service]\nRemainAfterExit=no\n\n[Service]\nRemainAfterExit=yes\n' 1
appended remaininstall $'\n[Install]\nRemainAfterExit=yes\n' 1   # strict: any mention refuses, in any section
# xreview r3 #2-#4: forms where a hand-written reader and systemd disagree (systemd keeps the earlier true value past
# an empty or invalid boolean; strips the space after a closing backslash; drops a comment before joining)
appended remainempty $'\n[Service]\nRemainAfterExit=yes\nRemainAfterExit=\n' 1
appended remaininvalid $'\n[Service]\nRemainAfterExit=yes\nRemainAfterExit=invalid\n' 1
appended remainbackslashspace $'\n[Service]\nRemainAfterExit=\\   \nyes\n' 1
appended remaincommentcont $'\n[Service]\n# This comment is ignored \\\nRemainAfterExit=yes\n' 1
# near miss: an unrelated [Service] key appended stays ACCEPTED (the judge does not refuse every appended section)
appended unrelated $'\n[Service]\nNice=5\n' 0

if command -v systemd-analyze >/dev/null 2>&1; then
  u="$d/u"; mkdir -p "$u"
  cp "$T" "$u/"; sed 's#^ExecStart=.*#ExecStart=/bin/true#' "$S" > "$u/dreamteam-model-default.service"
  if systemd-analyze verify "$u/dreamteam-model-default.timer" "$u/dreamteam-model-default.service" >/dev/null 2>&1; then ok; else bad "units verify"; fi
  printf '[Timer]\nOnCalendar=not a time\n' > "$u/broken.timer"; : > "$u/broken.service"
  if systemd-analyze verify "$u/broken.timer" >/dev/null 2>&1; then bad "positive control: a broken timer must fail verify"; else ok; fi
fi
if [ "$fail" -eq 0 ]; then echo "ALL PASS ($pass)"; exit 0; fi
echo "$fail FAIL ($pass ok)"; exit 1
