#!/usr/bin/env bash
# Flow row 3149cd70 (fleetwatch CHECK unit_path, 12-11): four user units run with systemd's boot PATH or a PATH
# that misses ~/.npm-global/bin, which is where claude's siblings (teamclaude) and ~/.local/bin tools live. A user
# unit has none of the user bin dirs unless its file says so. Static checks only: what a host has installed is the
# CHECK's job. The order matters for the two units that had no PATH: system dirs FIRST, user dirs after, so a
# user-bin file can only ADD a name, never shadow timeout, date, bash or tmux.
set -uo pipefail
ROOT="${UNITPATH_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
t() { if "${@:2}" >/dev/null 2>&1; then ok; else bad "$1"; fi; }

# the PATH value of a unit: the LAST Environment=PATH=... line (systemd keeps the last assignment of one variable)
unit_path() { sed -n 's/^Environment=PATH=//p' "$1" | tail -1; }
has_elem() { case ":$1:" in *":$2:"*) return 0;; *) return 1;; esac; }
index_of() {  # index_of <path> <element>: 1-based position, 0 when absent
  local i=0 e; IFS=: read -ra arr <<<"$1"
  for e in "${arr[@]}"; do i=$((i+1)); [ "$e" = "$2" ] && { echo "$i"; return; }; done
  echo 0
}

for u in dreamteam-lane-liveness dreamteam-lead-watchdog dreamteam-nightly-guarded dreamteam-nightly-watch; do
  f="$ROOT/systemd/$u.service"
  t "$u.service exists" test -s "$f"
  p=$(unit_path "$f")
  t "$u sets a PATH" test -n "$p"
  t "$u PATH reaches ~/.local/bin" has_elem "$p" '%h/.local/bin'
  t "$u PATH reaches ~/.npm-global/bin" has_elem "$p" '%h/.npm-global/bin'
  t "$u PATH keeps /usr/bin and /bin" bash -c "[ \"\$(echo '$p' | tr ':' '\n' | grep -cx -e /usr/bin -e /bin)\" = 2 ]"
done

# the two units that had NO PATH: system dirs come before every user dir
for u in dreamteam-lane-liveness dreamteam-lead-watchdog; do
  p=$(unit_path "$ROOT/systemd/$u.service")
  sys_last=$(index_of "$p" /bin)
  usr_first=$(index_of "$p" '%h/.local/bin')
  t "$u: /usr/bin and /bin come before ~/.local/bin" bash -c "[ $sys_last -gt 0 ] && [ $usr_first -gt $sys_last ]"
done

# negative control for the helper itself: an element that is not there is not found
if has_elem '/usr/bin:/bin' '%h/.npm-global/bin'; then bad "has_elem is false for an absent element"; else ok; fi
if has_elem '/usr/bin:/bin' '/bin'; then ok; else bad "has_elem is true for a present element"; fi

if [ "$fail" -eq 0 ]; then echo "ALL PASS ($pass)"; exit 0; fi
echo "$fail FAIL ($pass ok)"; exit 1
