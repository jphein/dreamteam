#!/usr/bin/env bash
# dreamteam tests — tests/run.sh gives every suite a TMPDIR of its own and fails a suite that leaves anything in it.
# A suite's temp files belong to the suite: one left behind fills the host's /tmp (a RAM disk on the lead host), and a
# shared TMPDIR hides which suite left it. run.sh copied into a fake tests dir runs fake suites only (it reads the
# suites beside itself), with the caller's TMPDIR pointed at a private dir here, so nothing reaches the real /tmp.
# RTT_RUN: the run.sh under test (default this tree's).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${RTT_RUN:-$HERE/run.sh}"
T="$(mktemp -d)" && T="$(cd "$T" && pwd)" || { echo "run-tmpdir: cannot make a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS: $1"; }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }

# fake <name> <suite...>: a tests dir holding run.sh and the given suites (each "file=body")
fake() {
  local d="$T/$1" s; shift
  mkdir -p "$d/tests" && cp "$RUN" "$d/tests/run.sh"
  for s in "$@"; do printf '#!/usr/bin/env bash\n%s\n' "${s#*=}" > "$d/tests/${s%%=*}"; done
}
# runit <name>: run.sh of that fake dir, the caller's TMPDIR a private dir of its own and NODE_COMPILE_CACHE unset (as
# under a gate unit); sets RC, OUT and CT (that dir)
runit() {
  CT="$T/$1.tmp"; mkdir -p "$CT"
  OUT=$(env -u TMP -u TEMP -u NODE_COMPILE_CACHE TMPDIR="$CT" REC="$T/$1.rec" bash "$T/$1/tests/run.sh" 2>&1); RC=$?
}

# 1. a suite that leaves an entry in its TMPDIR fails the run, named with the entry; a clean one beside it passes
fake leave 'test-a-clean.sh=d=$(mktemp -d); rm -rf "$d"; exit 0' \
           'test-b-leaves.sh=mktemp "${TMPDIR:-/tmp}/left-behind.XXXXXX" > /dev/null; mkdir -p "$TMPDIR/also-left"; exit 0'
runit leave
[ "$RC" != 0 ] && ok "a suite that leaves a temp entry fails the run" || bad "a suite that leaves a temp entry: run.sh exit $RC" "$(tail -3 <<< "$OUT")"
grep -q 'test-b-leaves.sh.*left 2 temp entries: .*left-behind\.' <<< "$OUT" \
  && ok "the failure names the suite, the count and the entry" || bad "the leftover is not named" "$(grep -i -E 'left|b-leaves' <<< "$OUT" | head -3)"
grep -q 'FAILED: 1/2 suites' <<< "$OUT" && ok "it is counted like a failed suite (1/2)" || bad "not counted as one failed suite" "$(tail -1 <<< "$OUT")"
grep -q 'test-a-clean.sh: OK' <<< "$OUT" && ok "the clean suite beside it is OK" || bad "the clean suite is not OK" "$(grep a-clean <<< "$OUT")"
left=$(find "$CT" -mindepth 1 | head -3)
[ -z "$left" ] && ok "nothing is left in the caller's TMPDIR after the run" || bad "the run left entries in the caller's TMPDIR" "$left"

# 2. only clean suites: the run passes
fake clean 'test-a-clean.sh=d=$(mktemp -d); f=$(mktemp); rm -rf "$d" "$f"; exit 0'
runit clean
[ "$RC" = 0 ] && grep -q 'ALL SUITES PASS (1/1)' <<< "$OUT" && ok "a clean suite passes" || bad "a clean suite: exit $RC" "$(tail -3 <<< "$OUT")"

# 3. each suite sees its own TMPDIR (and TMP and TEMP the same), under run.sh's private dir, not the caller's TMPDIR
fake own 'test-a.sh=printf "a %s %s %s\n" "$TMPDIR" "${TMP:-}" "${TEMP:-}" >> "$REC"' \
         'test-b.sh=printf "b %s %s %s\n" "$TMPDIR" "${TMP:-}" "${TEMP:-}" >> "$REC"'
runit own
read -r _ ta tma tea < <(grep '^a ' "$T/own.rec"); read -r _ tb _ _ < <(grep '^b ' "$T/own.rec")
[ -n "${ta:-}" ] && [ -n "${tb:-}" ] && [ "$ta" != "$tb" ] && ok "two suites see two different TMPDIRs" || bad "the suites share a TMPDIR" "a=${ta:-} b=${tb:-}"
case "${ta:-}" in "$CT"/*/tmp/*/test-a.sh) ok "a suite's TMPDIR is <run.sh's private dir>/tmp/<padding>/<suite>" ;; *) bad "suite a's TMPDIR" "${ta:-} (caller's TMPDIR $CT)" ;; esac
[ "${tma:-}" = "${ta:-x}" ] && [ "${tea:-}" = "${ta:-x}" ] && ok "TMP and TEMP are the suite's TMPDIR too" || bad "TMP/TEMP differ" "TMP=${tma:-} TEMP=${tea:-} TMPDIR=${ta:-}"
[ -n "${ta:-}" ] && [ ! -e "$ta" ] && ok "the suite's TMPDIR is gone after the run" || bad "the suite's TMPDIR is still there" "${ta:-}"

# 4. node's compile cache (module.enableCompileCache() with NODE_COMPILE_CACHE unset writes <os.tmpdir()>/node-compile-cache)
#    is not a suite's leftover: run.sh points it at its own private dir, outside every suite's TMPDIR (a gate run of the
#    full suite once failed test-overnight-workflow on exactly that entry)
fake ncc 'test-a-node.sh=c="${NODE_COMPILE_CACHE:-$TMPDIR/node-compile-cache}"; mkdir -p "$c"; printf "%s\n" "$c" >> "$REC"; exit 0'
runit ncc
read -r nc < "$T/ncc.rec" 2>/dev/null || nc=""
[ "$RC" = 0 ] && ok "a suite that uses node's compile cache leaves no temp entry" || bad "node's compile cache fails the suite: exit $RC" "$(grep -E 'FAILED|left' <<< "$OUT" | head -2)"
case "$nc" in "$CT"/*/tmp/*|"") bad "NODE_COMPILE_CACHE is inside a suite's TMPDIR, or unset" "$nc" ;; "$CT"/*) ok "NODE_COMPILE_CACHE is run.sh's own, outside the suites' TMPDIRs" ;; *) bad "NODE_COMPILE_CACHE is outside run.sh's private dir" "$nc" ;; esac

# 5. a suite's tests hold at any TMPDIR path length: run.sh pads each suite's TMPDIR to at least RUN_TMPDIR_MIN characters
#    (default 96, about what heavy-run's private TMPDIR plus run.sh's own dir already gives), so a test that only holds on
#    a short temp path fails on every host, not only under heavy-run (2026-12-22: three teamclaude security-scan tests
#    overflowed a fixed bound by the temp path's length under heavy-run and passed everywhere else)
fake plen 'test-a.sh=printf "%s\n" "$TMPDIR" >> "$REC"; d=$(mktemp -d); rm -rf "$d"; exit 0'
runit plen
read -r pl < "$T/plen.rec" 2>/dev/null || pl=""
[ "${#pl}" -ge 96 ] && ok "by default a suite's TMPDIR is at least 96 characters (${#pl})" || bad "the default TMPDIR is shorter than 96" "${#pl}: $pl"
[ "$RC" = 0 ] && ok "a clean suite passes at that length" || bad "a clean suite at the padded length: exit $RC" "$(tail -2 <<< "$OUT")"
rm -f "$T/plen.rec"; CT="$T/plen2.tmp"; mkdir -p "$CT"
OUT=$(env -u TMP -u TEMP -u NODE_COMPILE_CACHE TMPDIR="$CT" REC="$T/plen.rec" RUN_TMPDIR_MIN=160 bash "$T/plen/tests/run.sh" 2>&1); RC=$?
read -r pl < "$T/plen.rec" 2>/dev/null || pl=""
[ "${#pl}" -ge 160 ] && ok "RUN_TMPDIR_MIN=160 gives at least 160 characters (${#pl})" || bad "RUN_TMPDIR_MIN=160 not honoured" "${#pl}: $pl"
[ -z "$(find "$CT" -mindepth 1 | head -1)" ] && ok "the padding is gone with the run" || bad "the padding dir is left in the caller's TMPDIR" "$(find "$CT" -mindepth 1 | head -3)"
# a suite that only holds on a short path fails the run
fake short 'test-a-short.sh=[ "${#TMPDIR}" -lt 80 ]'
runit short
[ "$RC" != 0 ] && ok "a suite that needs a short TMPDIR fails the run" || bad "a short-path-only suite passed" "$(tail -2 <<< "$OUT")"
mkdir -p "$T/plen3"; bad_min=$(env -u TMP -u TEMP TMPDIR="$T/plen3" RUN_TMPDIR_MIN=abc bash "$T/plen/tests/run.sh" 2>&1); brc=$?
[ "$brc" != 0 ] && grep -q 'RUN_TMPDIR_MIN' <<< "$bad_min" && ok "a RUN_TMPDIR_MIN that is not a number refuses the run, named" || bad "RUN_TMPDIR_MIN=abc" "rc=$brc $(tail -1 <<< "$bad_min")"

# 6. every dir run.sh makes for a suite's TMPDIR (tmp, the padding, the suite's own) is writable by its owner alone,
#    whatever the caller's umask: ssh-mux refuses a base with a group- or other-writable dir above it, so under umask
#    002 a padded TMPDIR gave no run of test-transcripts-push-mux a master (2026-12-23: 33/24 under run.sh, 57/0 alone)
fake mode 'test-a.sh=d=$TMPDIR; while [ "$d" != "$STOP" ] && [ "$d" != / ]; do printf "%s %s\n" "$(stat -c %a "$d")" "$d" >> "$REC"; d=$(dirname "$d"); done'
CT="$T/mode.tmp"; mkdir -p "$CT"
OUT=$( umask 002; env -u TMP -u TEMP -u NODE_COMPILE_CACHE TMPDIR="$CT" REC="$T/mode.rec" STOP="$CT" bash "$T/mode/tests/run.sh" 2>&1 ); RC=$?
nd=$(grep -c '' "$T/mode.rec" 2>/dev/null); nd=${nd:-0}
gw=$(awk '{ m = $1; g = int(m / 10) % 10; o = m % 10; if (g == 2 || g == 3 || g == 6 || g == 7 || o == 2 || o == 3 || o == 6 || o == 7) print }' "$T/mode.rec" 2>/dev/null | head -3)
[ "$nd" -ge 4 ] && ok "under umask 002 the suite saw its TMPDIR and the dirs above it ($nd dirs)" || bad "the mode walk read too few dirs" "$nd: $(cat "$T/mode.rec" 2>/dev/null | head -3)"
[ "$nd" -ge 4 ] && [ -z "$gw" ] && ok "none of them is group- or other-writable" || bad "a dir above the suite's TMPDIR is group- or other-writable" "$gw"
[ "$RC" = 0 ] && ok "the run passes" || bad "the mode run: exit $RC" "$(tail -2 <<< "$OUT")"

echo "run-tmpdir: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
