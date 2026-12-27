#!/usr/bin/env bash
# dreamteam tests — scripts/claude-mem.py measures each Claude Code process by kind (session | teammate) as RSS + swap,
# so the memory budget is derived from numbers. Runs on a FAKE process table (DREAMTEAM_PROC_ROOT): never the host's.
# Pins: which processes count and as what (helpers, the browser bridge and other binaries do not); swap is counted;
# n / total / mean / lower-median p50 / max; an empty kind; --list and --json; a vanished process is skipped; an
# unlistable table is exit 1; a bad argument is exit 22.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CM="$ROOT/scripts/claude-mem.py"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
T="$(mktemp -d)" || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "${T:?}"' EXIT
HZ=$(getconf CLK_TCK)

# mkproc <root> <pid> <exe> <rss kB> <swap kB> <age s> <argv...>
mkproc() {
  local r=$1 pid=$2 exe=$3 rss=$4 swp=$5 age=$6; shift 6
  mkdir -p "$r/$pid"
  ln -s "$exe" "$r/$pid/exe"
  printf '%s\0' "$@" > "$r/$pid/cmdline"
  printf 'Name:\tx\nVmRSS:\t%s kB\nVmSwap:\t%s kB\n' "$rss" "$swp" > "$r/$pid/status"
  local start=$(( (100000 - age) * HZ ))
  printf '%s (x y) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 %s 20 21\n' "$pid" "$start" > "$r/$pid/stat"
}
P="$T/proc"; mkdir -p "$P"; printf '100000.00 5.00\n' > "$P/uptime"
V=/home/u/.local/share/claude/versions/9.9.9
mkproc "$P" 101 "$V" 1048576 524288 7200 "$V" --resume aaaa --permission-mode x        # session 1536
mkproc "$P" 102 /home/u/.local/bin/claude 512000 0 3600 /home/u/.local/bin/claude --chrome  # session 500 (fresh)
mkproc "$P" 103 "$V" 204800 102400 0 "$V" --agent-id a@session-1 --agent-name a         # teammate 300
mkproc "$P" 104 "$V" 409600 0 0 "$V" --agent-id b@session-1 --agent-name b              # teammate 400
mkproc "$P" 105 "$V" 3072 0 0 ugrep -G --hidden x                                         # helper: not counted
mkproc "$P" 106 "$V" 4096 0 0 /home/u/.local/bin/claude --chrome-native-host              # bridge: not counted
mkproc "$P" 107 /usr/bin/python3 999999 0 0 python3 claude --resume x                     # not the binary
mkproc "$P" 108 "$V" 102400 0 0 "$V" --agent-id c@session-2                               # teammate 100
mkdir -p "$P/109"; ln -s "$V" "$P/109/exe"; printf '%s\0' "$V" > "$P/109/cmdline"         # vanished: no status
mkdir -p "$P/self"                                                                        # not a pid

out=$(DREAMTEAM_PROC_ROOT="$P" python3 "$CM"); rc=$?
[ "$rc" = 0 ] && ok "a fake table measures (rc 0)" || bad "rc $rc on a fake table"
grep -qx 'session n=2 total=2036 mean=1018 p50=500 max=1536' <<<"$out" && ok "sessions: resumed + fresh counted, swap included, lower median" || bad "session line: $(grep '^session' <<<"$out")"
grep -qx 'teammate n=3 total=800 mean=266 p50=300 max=400' <<<"$out" && ok "teammates: --agent-id, three of them, integer mean" || bad "teammate line: $(grep '^teammate' <<<"$out")"
[ "$(wc -l <<<"$out")" = 2 ] && ok "text output is two lines without --list" || bad "text output has $(wc -l <<<"$out") lines"

lst=$(DREAMTEAM_PROC_ROOT="$P" python3 "$CM" --list)
printf '%s\n' "$lst" | head -1 | grep -qx $'101\tsession\t1024\t512\t1536\t2' && ok "--list: largest first, rss/swap/size MiB, age 2 h" || bad "--list first line: $(head -1 <<<"$lst")"
for pid in 105 106 107 109; do
  grep -q "^$pid"$'\t' <<<"$lst" && bad "pid $pid listed (helper, bridge, other binary or vanished)" || ok "pid $pid not counted"
done
[ "$(grep -c $'\t' <<<"$lst")" = 5 ] && ok "--list has five process lines" || bad "--list has $(grep -c $'\t' <<<"$lst") process lines"

js=$(DREAMTEAM_PROC_ROOT="$P" python3 "$CM" --json)
jq -e '.kinds.session.n == 2 and .kinds.teammate.max == 400 and (.procs | length) == 5 and .procs[0].pid == 101 and .procs[0].age_h == 2' <<<"$js" >/dev/null \
  && ok "--json: kinds and procs" || bad "--json: $js"

E="$T/empty"; mkdir -p "$E"; printf '1.0 1.0\n' > "$E/uptime"
eo=$(DREAMTEAM_PROC_ROOT="$E" python3 "$CM"); rc=$?
[ "$rc" = 0 ] && grep -qx 'teammate n=0 total=0 mean=- p50=- max=-' <<<"$eo" && ok "no process: rc 0 and dashes (zero is a measurement)" || bad "empty table: rc $rc, $eo"
jq -e '.kinds.session.mean == null' <<<"$(DREAMTEAM_PROC_ROOT="$E" python3 "$CM" --json)" >/dev/null && ok "--json: an empty kind has null mean" || bad "--json empty kind"

DREAMTEAM_PROC_ROOT="$T/nope" python3 "$CM" >/dev/null 2>"$T/err"; rc=$?
[ "$rc" = 1 ] && grep -q 'cannot list the process table' "$T/err" && ok "unlistable table: exit 1 with the reason" || bad "unlistable table: rc $rc"
DREAMTEAM_PROC_ROOT="$P" python3 "$CM" --nope >/dev/null 2>&1; rc=$?
[ "$rc" = 22 ] && ok "bad argument: exit 22" || bad "bad argument: rc $rc"

# the real table: a measurement, whatever it finds (the suite runs under a private HOME, the table is the host's)
python3 "$CM" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "the real process table measures (rc 0)" || bad "the real process table: rc $rc"

echo "claude-mem tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
