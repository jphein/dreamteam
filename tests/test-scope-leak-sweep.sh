#!/usr/bin/env bash
# scripts/scope-leak-sweep.sh on a fake /proc, a fake cgroupfs and a stub systemctl (no real scope is read or stopped).
# Covers: a lone old `sleep infinity` in a deleted dir is LEAK; list-only stops nothing; --stop stops exactly the leaks;
# (a) two processes, or one that is not `sleep infinity`, is KEEP; (b) a young one is KEEP, and --min-age moves the line;
# (c) another process with its cwd in the dir, or equal to it, or under it deleted, is KEEP, while one in a sibling dir
# sharing the prefix (dt-gate400b beside dt-gate400) is not; a cwd of / or $HOME is KEEP; a scope not named
# dreamteam-*.scope is ignored; a refused stop is FAILED and exit 1; a scope that changes between the judgement and the
# stop is not stopped; usage errors are 22.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/scope-leak-sweep.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-scope-leak-sweep.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
P="$T/proc"; C="$T/cg"; mkdir -p "$P" "$C" "$T/bin" "$T/work"
export SCOPE_SWEEP_PROC="$P" SCOPE_SWEEP_CGROUP="$C" SCOPE_SWEEP_HZ=100 HOME="$T/home"
mkdir -p "$HOME"
echo "100000.00 1.00" > "$P/uptime"   # the host has been up 100000 s

# proc PID CWD AGE_SECONDS CMD...
proc() {
  local pid=$1 cwd=$2 age=$3; shift 3
  mkdir -p "$P/$pid"
  ln -sfn "$cwd" "$P/$pid/cwd"
  printf '%s\0' "$@" > "$P/$pid/cmdline"
  local start=$(( (100000 - age) * 100 ))
  echo "$pid (sl eep) S 1 $pid $pid 0 -1 4194304 0 0 0 0 0 0 0 0 20 0 1 0 $start 0 0" > "$P/$pid/stat"
}
# scope NAME PID...
scope() { local u=$1; shift; mkdir -p "$C/app.slice/$u"; printf '%s\n' "$@" > "$C/app.slice/$u/cgroup.procs"; echo "$u" >> "$T/units"; }
cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
case "\$*" in
  *list-units*) cat "$T/units" 2>/dev/null; echo "app-gnome-foo.scope" ;;
  *"show -p ControlGroup --value "*) u=\${@: -1}; [ -d "$C/app.slice/\$u" ] && echo "/app.slice/\$u" ;;
  *" stop "*) u=\${@: -1}; echo "\$u" >> "$T/stops"; [ -e "$T/refuse-\$u" ] && exit 1
              [ -e "$T/mutate-on-stop" ] || true; exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$T/bin/systemctl"
export PATH="$T/bin:$PATH"
reset() { rm -rf "$P"/[0-9]* "$C/app.slice" "$T/units" "$T/stops" "$T"/refuse-*; }
D="$T/work/dt-gate400"   # a clone dir; the leak's cwd is it, deleted
DEL="$D (deleted)"

# 1. a lone old sleep infinity in a deleted dir: LEAK; list-only stops nothing
reset; proc 101 "$DEL" 9000 /usr/bin/sleep infinity; scope dreamteam-dt-gate400.scope 101
out=$(bash "$S"); rc=$?
grep -q '^LEAK dreamteam-dt-gate400.scope pid=101 age=9000s cwd='"$D"'$' <<<"$out" && ok "lone old sleep: LEAK" || bad "LEAK line: $out"
[ $rc -eq 0 ] && [ ! -e "$T/stops" ] && ok "list only: nothing stopped" || bad "list only stopped something"
grep -q '1 dreamteam scope(s), 1 leak(s), list only' <<<"$out" && ok "summary line" || bad "summary: $out"
grep -q 'app-gnome' <<<"$out" && bad "a non-dreamteam scope was judged" || ok "non-dreamteam scope ignored"

# 2. --stop stops exactly the leaks
proc 102 /srv/lane 9000 /usr/bin/sleep infinity; proc 103 /srv/lane 9000 claude; scope dreamteam-lane.scope 102 103
out=$(bash "$S" --stop); rc=$?
[ "$(cat "$T/stops" 2>/dev/null)" = "dreamteam-dt-gate400.scope" ] && ok "--stop: only the leak stopped" || bad "stops: $(cat "$T/stops" 2>/dev/null)"
grep -q '^STOPPED dreamteam-dt-gate400.scope pid=101' <<<"$out" && [ $rc -eq 0 ] && ok "STOPPED line, rc 0" || bad "stop out: $out rc $rc"
grep -q '^KEEP dreamteam-lane.scope: (a) 2 processes' <<<"$out" && ok "(a) two processes: KEEP" || bad "(a) two: $out"

# 3. (a) one process that is not sleep infinity
reset; proc 201 "$DEL" 9000 /usr/bin/sleep 30; scope dreamteam-a.scope 201
grep -q '^KEEP dreamteam-a.scope: (a) not a lone sleep infinity: /usr/bin/sleep 30' <<<"$(bash "$S")" && ok "(a) sleep 30: KEEP" || bad "(a) sleep 30"

# 4. (b) young, and --min-age
reset; proc 301 "$DEL" 3600 sleep infinity; scope dreamteam-b.scope 301
grep -q '^KEEP dreamteam-b.scope: (b) 3600s old, not over 7200s' <<<"$(bash "$S")" && ok "(b) 1 h old: KEEP" || bad "(b) young"
grep -q '^LEAK dreamteam-b.scope' <<<"$(bash "$S" --min-age 1800)" && ok "(b) --min-age 1800: LEAK" || bad "(b) min-age"
grep -q '^KEEP dreamteam-b.scope: (b) 3600s old, not over 3600s' <<<"$(bash "$S" --min-age 3600)" && ok "(b) exactly the bound: KEEP" || bad "(b) bound"

# 5. (c) another process in the dir, at it, under it deleted; a sibling sharing the prefix is not inside
reset; proc 401 "$DEL" 9000 sleep infinity; proc 402 "$D/sub" 10 make test; scope dreamteam-c.scope 401
grep -q '^KEEP dreamteam-c.scope: (c) other processes in '"$D"': 402' <<<"$(bash "$S")" && ok "(c) a process under the dir: KEEP" || bad "(c) under: $(bash "$S")"
reset; proc 401 "$DEL" 9000 sleep infinity; proc 403 "$D" 10 bash; scope dreamteam-c.scope 401
grep -q '^KEEP dreamteam-c.scope: (c)' <<<"$(bash "$S")" && ok "(c) a process at the dir: KEEP" || bad "(c) at"
reset; proc 401 "$DEL" 9000 sleep infinity; proc 404 "$D/x (deleted)" 10 bash; scope dreamteam-c.scope 401
grep -q '^KEEP dreamteam-c.scope: (c)' <<<"$(bash "$S")" && ok "(c) a deleted cwd under the dir: KEEP" || bad "(c) deleted under"
reset; proc 401 "$DEL" 9000 sleep infinity; proc 407 "$DEL" 10 bash; scope dreamteam-c.scope 401
grep -q '^KEEP dreamteam-c.scope: (c)' <<<"$(bash "$S")" && ok "(c) another process at the same deleted dir: KEEP" || bad "(c) same deleted dir"
reset; proc 401 "$DEL" 9000 sleep infinity; proc 405 "${D}b" 10 bash; scope dreamteam-c.scope 401
grep -q '^LEAK dreamteam-c.scope' <<<"$(bash "$S")" && ok "(c) a sibling dt-gate400b is not inside dt-gate400" || bad "(c) prefix trap"
for wide in / "$HOME"; do
  reset; proc 406 "$wide" 9000 sleep infinity; scope dreamteam-w.scope 406
  grep -q "^KEEP dreamteam-w.scope: (c) cwd '$wide' too wide to judge" <<<"$(bash "$S")" && ok "(c) cwd $wide: KEEP" || bad "(c) wide $wide"
done

# 6. a refused stop is FAILED, exit 1
reset; proc 501 "$DEL" 9000 sleep infinity; scope dreamteam-r.scope 501; touch "$T/refuse-dreamteam-r.scope"
out=$(bash "$S" --stop); rc=$?
grep -q '^FAILED dreamteam-r.scope: stop refused' <<<"$out" && [ $rc -eq 1 ] && ok "refused stop: FAILED, rc 1" || bad "refused: $out rc $rc"

# 7. judged again just before the stop: a process that arrives in between keeps the scope
reset; proc 601 "$DEL" 9000 sleep infinity; scope dreamteam-m.scope 601
cat > "$T/bin/readlink" <<EOF
#!/bin/bash
# after the first full judgement, a gate starts in the clone
n=\$(cat "$T/rl-count" 2>/dev/null || echo 0); echo \$((n+1)) > "$T/rl-count"
if [ "\$n" -ge 1 ] && [ ! -e "$P/602" ]; then mkdir -p "$P/602"; ln -sfn "$D" "$P/602/cwd"; printf 'make\0' > "$P/602/cmdline"; fi
exec /usr/bin/readlink "\$@"
EOF
chmod +x "$T/bin/readlink"; rm -f "$T/rl-count"
out=$(bash "$S" --stop)
rm -f "$T/bin/readlink"
[ ! -e "$T/stops" ] && grep -q '^KEEP dreamteam-m.scope: changed before the stop: (c)' <<<"$out" && ok "re-judged before the stop: not stopped" || bad "race: $out / stops: $(cat "$T/stops" 2>/dev/null)"

# 8. usage
for a in "--min-age" "--min-age x" "--min-age -1" "--bogus" "--min-age 123456789"; do
  # shellcheck disable=SC2086
  bash "$S" $a > /dev/null 2>&1; rc=$?
  [ $rc -eq 22 ] && ok "usage '$a': 22" || bad "usage '$a': rc $rc"
done

echo "scope-leak-sweep: $pass passed, $fail failed"
[ $fail -eq 0 ]
