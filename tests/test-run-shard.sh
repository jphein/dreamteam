#!/usr/bin/env bash
# dreamteam tests — tests/run.sh RUN_SHARD=k/n runs only the k-th of n slices of tests/test-*.sh (Flow row 8ee669b9).
# The full suite can outrun heavy-run's hold cap, and there was no way to split it. The slices of one n cover every
# suite exactly once whatever the caller's locale; a bad value refuses the run before any suite starts; unset or empty
# runs everything. run.sh copied into a fake tests dir runs fake suites only (it reads the suites beside itself).
# RTS_RUN: the run.sh under test (default this tree's).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${RTS_RUN:-$HERE/run.sh}"
T="$(mktemp -d)" && T="$(cd "$T" && pwd)" || { echo "run-shard: cannot make a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS: $1"; }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }

# one fake tests dir: run.sh and seven suites, each recording its own name in REC (two names whose order differs
# between the C locale and a dictionary collation: test-B.sh, test-a.sh)
SUITES="test-B.sh test-a.sh test-c.sh test-d.sh test-e.sh test-f.sh test-g.sh"
mkdir -p "$T/f/tests" && cp "$RUN" "$T/f/tests/run.sh"
for s in $SUITES; do printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s" >> "$REC"\n' "$s" > "$T/f/tests/$s"; done
ALL=$(printf '%s\n' $SUITES | LC_ALL=C sort)

# runit <tag> [VAR=value...]: run.sh with those env settings; sets RC, OUT and GOT (the suites that ran, sorted)
runit() {
  local tag=$1; shift
  mkdir -p "$T/$tag.tmp"; : > "$T/$tag.rec"
  OUT=$(env -u TMP -u TEMP -u NODE_COMPILE_CACHE -u RUN_SHARD TMPDIR="$T/$tag.tmp" REC="$T/$tag.rec" "$@" bash "$T/f/tests/run.sh" 2>&1); RC=$?
  GOT=$(LC_ALL=C sort "$T/$tag.rec")
}

# 1. unset: every suite runs (the default is all)
runit unset
[ "$RC" = 0 ] && [ "$GOT" = "$ALL" ] && ok "RUN_SHARD unset runs every suite" || bad "unset: rc=$RC" "$(tr '\n' ' ' <<< "$GOT")"
grep -q 'ALL SUITES PASS (7/7)' <<< "$OUT" && ok "unset: ALL SUITES PASS (7/7)" || bad "unset: last line" "$(tail -1 <<< "$OUT")"

# 2. empty: the same as unset
runit empty RUN_SHARD=
[ "$RC" = 0 ] && [ "$GOT" = "$ALL" ] && ok "RUN_SHARD empty runs every suite" || bad "empty: rc=$RC" "$(tr '\n' ' ' <<< "$GOT")"

# 3. 1/1 is everything
runit one RUN_SHARD=1/1
[ "$RC" = 0 ] && [ "$GOT" = "$ALL" ] && ok "RUN_SHARD=1/1 runs every suite" || bad "1/1: rc=$RC" "$(tr '\n' ' ' <<< "$GOT")"

# 4. for n = 2, 3 and 7 the slices are disjoint, none empty, and together are every suite once; each is a proper subset
for n in 2 3 7; do
  union=""; okn=1; sizes=""
  for k in $(seq 1 "$n"); do
    runit "s$k-$n" RUN_SHARD="$k/$n"
    c=$(grep -c . <<< "$GOT"); [ -n "$GOT" ] || c=0
    sizes="$sizes $k:$c"
    if [ "$RC" != 0 ] || [ "$c" -eq 0 ] || [ "$c" -ge 7 ]; then okn=0; fi
    grep -q "ALL SUITES PASS ($c/$c)" <<< "$OUT" || okn=0
    grep -q "RUN_SHARD=$k/$n: $c of 7 suites" <<< "$OUT" || okn=0
    union=$(printf '%s\n%s\n' "$union" "$GOT")
  done
  u=$(grep . <<< "$union" | LC_ALL=C sort)
  [ "$okn" = 1 ] && ok "n=$n: every slice is green, non-empty, smaller than the whole and says so (sizes$sizes)" || bad "n=$n: a slice is wrong" "sizes$sizes; $(grep -E 'RUN_SHARD|SUITES|FAILED' <<< "$OUT" | head -3)"
  [ "$u" = "$ALL" ] && ok "n=$n: the slices together are every suite exactly once" || bad "n=$n: union is not every suite once" "$(tr '\n' ' ' <<< "$u")"
done
# the slices are balanced: 7 suites in 3 slices are 3, 2, 2 (no slice more than one suite bigger than another)
s3=$(for k in 1 2 3; do grep -c . "$T/s$k-3.rec"; done | tr '\n' ' ')
[ "$s3" = "3 2 2 " ] && ok "7 suites in 3 slices are 3 2 2" || bad "the slices are not balanced" "$s3"

# 5. the slicing does not depend on the caller's locale (shards of one run may start on different hosts): 1/2 under C
#    and 2/2 under a dictionary collation still cover every suite once
DL=$(locale -a 2>/dev/null | grep -m1 -E '^[a-z]{2}_[A-Z]{2}\.(utf8|UTF-8)$' || true)
if [ -n "$DL" ]; then
  runit lc1 LC_ALL=C RUN_SHARD=1/2; a=$GOT
  runit lc2 LC_ALL="$DL" RUN_SHARD=2/2; b=$GOT
  u=$(printf '%s\n%s\n' "$a" "$b" | grep . | LC_ALL=C sort)
  [ "$u" = "$ALL" ] && ok "1/2 under C and 2/2 under $DL cover every suite once" || bad "the slicing follows the locale" "$(tr '\n' ' ' <<< "$u")"
else
  echo "SKIP: no UTF-8 locale on this host for the locale check"
fi

# 6. a bad value refuses the run, names RUN_SHARD, and no suite starts
for v in abc 0/2 3/2 1/0 0/0 1/ /2 1 1-2 1/2/3 -1/2 ' 1/2' '1/2 ' 01/2 1/02 08/9 2/x; do
  runit bad RUN_SHARD="$v"
  if [ "$RC" != 0 ] && grep -q 'RUN_SHARD' <<< "$OUT" && [ ! -s "$T/bad.rec" ] && ! grep -q 'ALL SUITES PASS' <<< "$OUT"; then
    ok "RUN_SHARD='$v' refuses the run, named, before any suite"
  else
    bad "RUN_SHARD='$v' was not refused" "rc=$RC ran=$(tr '\n' ' ' < "$T/bad.rec") $(tail -1 <<< "$OUT")"
  fi
done

# 7. more slices than suites: a slice that selects nothing fails, named, never an empty green
runit empty8 RUN_SHARD=8/8
[ "$RC" != 0 ] && grep -q 'RUN_SHARD=8/8 selects none of the 7 suites' <<< "$OUT" && ! grep -q 'ALL SUITES PASS' <<< "$OUT" \
  && ok "RUN_SHARD=8/8 of 7 suites selects nothing and fails, named" || bad "an empty slice" "rc=$RC $(tail -2 <<< "$OUT" | tr '\n' ' ')"

echo "run-shard: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
