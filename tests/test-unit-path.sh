#!/usr/bin/env bash
# Flow row 3149cd70 (fleetwatch CHECK unit_path, 12-11): four user units run with systemd's boot PATH or a PATH
# that misses ~/.npm-global/bin, which is where claude's siblings (teamclaude) and ~/.local/bin tools live. A user
# unit has none of the user bin dirs unless its file says so. Static checks only: what a host has installed, and
# any drop-in a host adds, is the CHECK's job. For the two units that had NO PATH, every system dir comes before
# both user dirs: a user-bin file can only ADD a name, never shadow timeout, date, bash or tmux.
# xreview dreamteam#392 r1+r2: each system dir against both user dirs; /usr/bin and /bin one by one; ONE spelling of
# the PATH line only (no quoted form, no reset, no EnvironmentFile, and no second assignment on the same line, which
# systemd would read as two); no empty component (a trailing ':' is the current directory); the PATH value is never
# put into shell source: it is only ever an argument of a function.
set -uo pipefail
ROOT="${UNITPATH_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
t() { if "${@:2}" >/dev/null 2>&1; then ok; else bad "$1"; fi; }

plain_lines() { sed -n 's/^Environment=PATH=//p' "$1"; }
# exactly one plain line, and its value is ONE assignment: no whitespace and no '=' (a second NAME=value on the
# line would be a second assignment for systemd, and the later one wins)
single_plain_path() {
  [ "$(plain_lines "$1" | wc -l)" = 1 ] || return 1
  case "$(plain_lines "$1")" in *[[:space:]=]*) return 1;; esac
  return 0
}
no_other_spelling() {
  if grep -E '^[[:space:]]*(Environment|PassEnvironment|UnsetEnvironment)[[:space:]]*=.*PATH' "$1" | grep -vq '^Environment=PATH='; then return 1; fi
  if grep -qE '^[[:space:]]*Environment[[:space:]]*=[[:space:]]*$' "$1"; then return 1; fi
  if grep -qE '^[[:space:]]*EnvironmentFile[[:space:]]*=' "$1"; then return 1; fi
  return 0
}
unit_path() { plain_lines "$1" | tail -1; }
has_elem() { case ":$1:" in *":$2:"*) return 0;; *) return 1;; esac; }
no_empty_component() { case ":$1:" in *"::"*) return 1;; esac; [ -n "$1" ]; }
last_elem_is() { [ "${1##*:}" = "$2" ]; }
index_of() {  # index_of <path> <element>: 1-based position of its first occurrence, 0 when absent (string ops only)
  local rest="$1:" i=0 e
  while [ -n "$rest" ]; do
    e=${rest%%:*}; rest=${rest#*:}; i=$((i+1))
    [ "$e" = "$2" ] && { echo "$i"; return; }
  done
  echo 0
}
no_duplicate() {
  local rest="$1:" e seen=":"
  while [ -n "$rest" ]; do
    e=${rest%%:*}; rest=${rest#*:}
    case "$seen" in *":$e:"*) return 1;; esac
    seen="$seen$e:"
  done
  return 0
}
before() {  # before <path> <first> <second>: both present, <first> earlier
  local a b; a=$(index_of "$1" "$2"); b=$(index_of "$1" "$3")
  [ "$a" -gt 0 ] && [ "$b" -gt "$a" ]
}
USR_DIRS='%h/.local/bin %h/.npm-global/bin'
SYS_DIRS='/usr/local/bin /usr/bin /bin'

for u in dreamteam-lane-liveness dreamteam-lead-liveness-check dreamteam-lead-watchdog dreamteam-nightly-guarded dreamteam-nightly-watch dreamteam-plugin-cache dreamteam-model-default dreamteam-lane-model; do
  f="$ROOT/systemd/$u.service"
  t "$u.service exists" test -s "$f"
  t "$u has exactly one Environment=PATH= line holding one assignment" single_plain_path "$f"
  t "$u sets PATH in no other spelling (quoted, reset, EnvironmentFile)" no_other_spelling "$f"
  p=$(unit_path "$f")
  t "$u sets a PATH with no empty component" no_empty_component "$p"
  for d in $USR_DIRS $SYS_DIRS; do
    t "$u PATH has $d" has_elem "$p" "$d"
  done
  t "$u has no duplicate element" no_duplicate "$p"
  t "$u: ~/.npm-global/bin is the last component" last_elem_is "$p" '%h/.npm-global/bin'
done

# the units that had NO PATH (and plugin-cache, model-default and lane-model, written the same way): every system dir before both user dirs
for u in dreamteam-lane-liveness dreamteam-lead-liveness-check dreamteam-lead-watchdog dreamteam-plugin-cache dreamteam-model-default dreamteam-lane-model; do
  p=$(unit_path "$ROOT/systemd/$u.service")
  for s in $SYS_DIRS; do
    for d in $USR_DIRS; do
      t "$u: $s comes before $d" before "$p" "$s" "$d"
    done
  done
done

# controls for the helpers themselves, positive and negative
if has_elem '/usr/bin:/bin' '%h/.npm-global/bin'; then bad "has_elem is false for an absent element"; else ok; fi
if has_elem '/usr/bin:/bin' '/bin'; then ok; else bad "has_elem is true for a present element"; fi
if no_empty_component '/usr/bin:/bin:'; then bad "a trailing ':' is refused"; else ok; fi
if no_empty_component '/usr/bin::/bin'; then bad "'::' is refused"; else ok; fi
if no_empty_component ':/usr/bin'; then bad "a leading ':' is refused"; else ok; fi
if no_empty_component '/usr/bin:/bin'; then ok; else bad "a clean PATH is accepted"; fi
if no_duplicate '/bin:/usr/bin:/bin'; then bad "a duplicate is refused"; else ok; fi
if last_elem_is '/a:/b:' '/b'; then bad "a trailing empty component is not the last element"; else ok; fi
if before '/usr/bin:/bin' /bin /usr/bin; then bad "before is false when the order is wrong"; else ok; fi
# a PATH holding shell syntax is only an argument: nothing runs, and it still counts as one (odd) component
sentinel=$(mktemp -u); inj="/bin:\$(touch $sentinel):%h/.local/bin"
has_elem "$inj" '%h/.local/bin' >/dev/null; no_duplicate "$inj" >/dev/null; before "$inj" /bin '%h/.local/bin' >/dev/null
if [ -e "$sentinel" ]; then bad "a PATH value is never executed"; rm -f -- "$sentinel"; else ok; fi

tmpd=$(mktemp -d); trap 'rm -rf -- "${tmpd:?}"' EXIT
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\nEnvironment="PATH=/x"\n' > "$tmpd/quoted.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\nEnvironment=\n' > "$tmpd/reset.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\nEnvironment=PATH=/x\n' > "$tmpd/twice.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin OTHER=1 PATH=/x\n' > "$tmpd/sameline.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\n' > "$tmpd/plain.service"
if no_other_spelling "$tmpd/quoted.service"; then bad "a quoted PATH line is refused"; else ok; fi
if no_other_spelling "$tmpd/reset.service"; then bad "an empty Environment= reset is refused"; else ok; fi
if single_plain_path "$tmpd/twice.service"; then bad "two Environment=PATH= lines are refused"; else ok; fi
if single_plain_path "$tmpd/sameline.service"; then bad "a second assignment on the PATH line is refused"; else ok; fi
if single_plain_path "$tmpd/plain.service" && no_other_spelling "$tmpd/plain.service"; then ok; else bad "a plain single PATH line is accepted"; fi

if [ "$fail" -eq 0 ]; then echo "ALL PASS ($pass)"; exit 0; fi
echo "$fail FAIL ($pass ok)"; exit 1
