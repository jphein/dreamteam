#!/usr/bin/env bash
# scripts/shard-at.sh: one pytest shard's file list, rerun in the same order at another commit (Sen's reading rule,
# 2026-12-25: red at the base in order = pre-existing; green there = the branch's).
# Covers: (1) a file the branch adds is absent at the base commit; real pytest then aborts the whole run ("ERROR: file
# or directory not found", mempalace 769 proof1, 2026-12-25 11:24, no tests ran), so the run drops it, names it, and
# runs the rest in the same order; (2) negative control: every file present, all run in order; (3) "-" skips the shard
# and the repeats run alone at the commit and at the branch; (4) a missing list is exit 2 and runs nothing; (5) the
# meter line comes from SHARD_AT_METER; (6) the clone is back on its branch at the end.
# The python is a stub on argv: it logs its arguments and, like pytest, refuses the whole run when a file argument
# does not exist. Hermetic: a throwaway git repo under a temp dir; no real python, no real state path.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${SHARD_AT_SCRIPT:-$R/scripts/shard-at.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/tsa.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
unset SHARD_AT_LOGDIR SHARD_AT_METER

# stub python: "-B -m pytest -q -p no:cacheprovider ARGS..."; logs ARGS on one line to STUB_ARGS; a test-file ARG
# that does not exist is pytest's collection abort (rc 4, "no tests ran"); else "N passed".
cat > "$T/py" <<'SH'
#!/usr/bin/env bash
shift 6
printf '%s\n' "$*" >> "$STUB_ARGS"
for a in "$@"; do case $a in *::*) a=${a%%::*};; esac
  [ -e "$a" ] || { echo "ERROR: file or directory not found: $a"; echo; echo "no tests ran in 0.01s"; exit 4; }; done
echo "$# passed in 0.01s"
SH
chmod +x "$T/py"
export STUB_ARGS="$T/args"

G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main)
C="$T/clone"; mkdir -p "$C/tests"; cd "$C" || exit 1
"${G[@]}" init -q .
echo a > tests/test_a.py; echo b > tests/test_b.py
"${G[@]}" add tests/test_a.py tests/test_b.py; "${G[@]}" commit -q -m base
BASE=$(git rev-parse HEAD)
"${G[@]}" checkout -q -b fix/x
echo n > tests/test_new.py; "${G[@]}" add tests/test_new.py; "${G[@]}" commit -q -m new
HEADSHA=$(git rev-parse HEAD)
L="$T/gate-logs-clone"; mkdir -p "$L"

run() { : > "$STUB_ARGS"; bash "$S" "$C" "$T/py" "$@" > "$T/out" 2>&1; echo $? > "$T/rc"; }

# 1: absent at the base -> dropped, named, the rest run in order
printf '%s\n' tests/test_a.py tests/test_new.py tests/test_b.py > "$L/shard-1.txt"
run "$BASE" 1
[ "$(cat "$T/rc")" = 0 ] && ok "1: exit 0" || bad "1: exit $(cat "$T/rc")"
[ "$(cat "$STUB_ARGS")" = "tests/test_a.py tests/test_b.py" ] && ok "1: the present files run, in shard order" \
  || bad "1: pytest got [$(tr '\n' '|' < "$STUB_ARGS")]"
grep -q "^shard 1 at $BASE rc=0 2 passed" "$T/out" && ok "1: the shard ran (rc 0, 2 passed)" || bad "1: no ran line: $(grep '^shard' "$T/out")"
grep -E "absent" "$T/out" | grep -qF "tests/test_new.py" && ok "1: the dropped file is named" || bad "1: tests/test_new.py not named as absent"
grep -q "of 3" "$T/out" && ok "1: the count says 2 of 3" || bad "1: no 'of 3' count"

# 2: negative control: every file present at the base
printf '%s\n' tests/test_b.py tests/test_a.py > "$L/shard-1.txt"
run "$BASE" 1
[ "$(cat "$STUB_ARGS")" = "tests/test_b.py tests/test_a.py" ] && ok "2: all files run, in shard order" \
  || bad "2: pytest got [$(tr '\n' '|' < "$STUB_ARGS")]"
grep -q "^shard 1 at $BASE rc=0 2 passed" "$T/out" && ok "2: rc 0" || bad "2: $(grep '^shard' "$T/out")"
! grep -E "absent" "$T/out" | grep -q "tests/" && ok "2: no file named absent" || bad "2: a present file named absent"

# 3: "-" skips the shard; the repeat runs alone at the commit, then at the branch
run "$BASE" - tests/test_a.py::test_x 2
[ "$(wc -l < "$STUB_ARGS")" = 4 ] && ok "3: four repeat calls, no shard call" || bad "3: $(wc -l < "$STUB_ARGS") calls"
[ "$(grep -c "^alone x2 at .*: 2 passed" "$T/out")" = 2 ] && ok "3: two alone lines, 2 passed each" || bad "3: $(grep '^alone' "$T/out")"
! grep -q "^shard " "$T/out" && ok "3: no shard line" || bad "3: a shard ran"

# 4: a missing list is exit 2 and runs nothing
rm -f "$L/shard-7.txt"
run "$BASE" 7
[ "$(cat "$T/rc")" = 2 ] && ok "4: exit 2" || bad "4: exit $(cat "$T/rc")"
[ ! -s "$STUB_ARGS" ] && ok "4: pytest never ran" || bad "4: pytest ran"

# 5: the meter line
printf '%s\n' tests/test_a.py > "$L/shard-1.txt"
SHARD_AT_METER='echo first; echo "payload=1 cpu=0 load=2.50"' run "$BASE" 1
grep -qx "meter before: payload=1 cpu=0 load=2.50" "$T/out" && ok "5: meter line is the command's last line" || bad "5: $(grep '^meter' "$T/out")"
run "$BASE" 1
# 5b: with no meter command the line still carries the host load and says why the meter is missing. On 12-25 the
#     meter was set in front of heavy-run --detach, which forwards only PATH and HEAVY_RUN_* into the unit, so three
#     mempalace 769 runs on gpu1 logged "meter before: none" and no load at all (Sen 20:3x: an instrument gap)
grep -qE '^meter before: none \(SHARD_AT_METER unset: heavy-run --detach does not forward it; set it inside the command: -- env SHARD_AT_METER=\.\.\. bash shard-at\.sh\) loadavg [0-9.]+ [0-9.]+ [0-9.]+$' "$T/out" \
  && ok "5b: no meter command says none, why, and the host load" || bad "5b: $(grep '^meter' "$T/out")"

# 6: back on the branch at the end
[ "$(git -C "$C" branch --show-current)" = fix/x ] && [ "$(git -C "$C" rev-parse HEAD)" = "$HEADSHA" ] \
  && ok "6: the clone is back on its branch head" || bad "6: clone at $(git -C "$C" rev-parse --short HEAD) $(git -C "$C" branch --show-current)"
grep -q "^HEAD at end $HEADSHA branch fix/x" "$T/out" && ok "6: the end line names the head" || bad "6: $(grep '^HEAD at end' "$T/out")"

echo "shard-at: $pass passed, $fail failed"
[ "$fail" = 0 ]
