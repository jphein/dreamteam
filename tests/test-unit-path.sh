#!/usr/bin/env bash
# Flow row 3149cd70 (fleetwatch CHECK unit_path, 12-11): four user units run with systemd's boot PATH or a PATH
# that misses ~/.npm-global/bin, which is where claude's siblings (teamclaude) and ~/.local/bin tools live. A user
# unit has none of the user bin dirs unless its file says so. Static checks only: what a host has installed, and
# any drop-in a host adds, is the CHECK's job. For the two units that had NO PATH, every system dir comes before
# both user dirs: a user-bin file can only ADD a name, never shadow timeout, date, bash or tmux. (xreview r1 on
# dreamteam#392: each system dir against both user dirs; /usr/bin and /bin tested one by one; a PATH set by any
# spelling other than the one plain line is refused, because the suite would otherwise bless an overridden PATH.)
set -uo pipefail
ROOT="${UNITPATH_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
t() { if "${@:2}" >/dev/null 2>&1; then ok; else bad "$1"; fi; }

# The unit's [Service] environment lines. systemd applies Environment= and EnvironmentFile= in order and the later
# one wins, a quoted "PATH=..." is the same variable, and an empty Environment= clears the list. So the suite
# accepts ONE spelling only: exactly one `Environment=PATH=...` line, no other Environment line that names PATH,
# no empty `Environment=`, no EnvironmentFile=, no UnsetEnvironment=.
plain_lines() { sed -n 's/^Environment=PATH=//p' "$1"; }
single_plain_path() { [ "$(plain_lines "$1" | wc -l)" = 1 ]; }
no_other_spelling() {
  ! grep -E '^[[:space:]]*(Environment|PassEnvironment|UnsetEnvironment)[[:space:]]*=.*PATH' "$1" | grep -vq '^Environment=PATH=' \
    && ! grep -qE '^[[:space:]]*Environment[[:space:]]*=[[:space:]]*$' "$1" \
    && ! grep -qE '^[[:space:]]*EnvironmentFile[[:space:]]*=' "$1"
}
unit_path() { plain_lines "$1" | tail -1; }
has_elem() { case ":$1:" in *":$2:"*) return 0;; *) return 1;; esac; }
index_of() {  # index_of <path> <element>: 1-based position of its first occurrence, 0 when absent
  local i=0 e; IFS=: read -ra arr <<<"$1"
  for e in "${arr[@]}"; do i=$((i+1)); [ "$e" = "$2" ] && { echo "$i"; return; }; done
  echo 0
}
count_of() { local a; IFS=: read -ra a <<<"$1"; echo "${#a[@]}"; }
USR_DIRS='%h/.local/bin %h/.npm-global/bin'
SYS_DIRS='/usr/local/bin /usr/bin /bin'

for u in dreamteam-lane-liveness dreamteam-lead-watchdog dreamteam-nightly-guarded dreamteam-nightly-watch; do
  f="$ROOT/systemd/$u.service"
  t "$u.service exists" test -s "$f"
  t "$u has exactly one Environment=PATH= line" single_plain_path "$f"
  t "$u sets PATH in no other spelling (quoted, reset, EnvironmentFile)" no_other_spelling "$f"
  p=$(unit_path "$f")
  t "$u sets a PATH" test -n "$p"
  for d in $USR_DIRS $SYS_DIRS; do
    t "$u PATH has $d" has_elem "$p" "$d"
  done
  t "$u has no duplicate element" bash -c "[ \"\$(tr ':' '\n' <<<'$p' | sort | uniq -d | wc -l)\" = 0 ]"
done

# the two units that had NO PATH: every system dir before both user dirs, ~/.npm-global/bin last
for u in dreamteam-lane-liveness dreamteam-lead-watchdog; do
  p=$(unit_path "$ROOT/systemd/$u.service")
  for s in $SYS_DIRS; do
    for d in $USR_DIRS; do
      si=$(index_of "$p" "$s"); di=$(index_of "$p" "$d")
      t "$u: $s comes before $d" bash -c "[ $si -gt 0 ] && [ $di -gt $si ]"
    done
  done
  t "$u: ~/.npm-global/bin is last" bash -c "[ $(index_of "$p" '%h/.npm-global/bin') = $(count_of "$p") ]"
done

# the nightly pair keeps its own order (user dirs first, unchanged since 11-17) and gains ~/.npm-global/bin LAST
for u in dreamteam-nightly-guarded dreamteam-nightly-watch; do
  p=$(unit_path "$ROOT/systemd/$u.service")
  t "$u: ~/.npm-global/bin is last" bash -c "[ $(index_of "$p" '%h/.npm-global/bin') = $(count_of "$p") ]"
done

# negative and positive controls for the helpers themselves
if has_elem '/usr/bin:/bin' '%h/.npm-global/bin'; then bad "has_elem is false for an absent element"; else ok; fi
if has_elem '/usr/bin:/bin' '/bin'; then ok; else bad "has_elem is true for a present element"; fi
tmpd=$(mktemp -d); trap 'rm -rf -- "${tmpd:?}"' EXIT
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\nEnvironment="PATH=/x"\n' > "$tmpd/quoted.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\nEnvironment=\n' > "$tmpd/reset.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\nEnvironment=PATH=/x\n' > "$tmpd/twice.service"
printf '[Service]\nEnvironment=PATH=/usr/bin:/bin\n' > "$tmpd/plain.service"
if no_other_spelling "$tmpd/quoted.service"; then bad "a quoted PATH line is refused"; else ok; fi
if no_other_spelling "$tmpd/reset.service"; then bad "an empty Environment= reset is refused"; else ok; fi
if single_plain_path "$tmpd/twice.service"; then bad "two Environment=PATH= lines are refused"; else ok; fi
if single_plain_path "$tmpd/plain.service" && no_other_spelling "$tmpd/plain.service"; then ok; else bad "a plain single PATH line is accepted"; fi

if [ "$fail" -eq 0 ]; then echo "ALL PASS ($pass)"; exit 0; fi
echo "$fail FAIL ($pass ok)"; exit 1
