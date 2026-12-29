#!/usr/bin/env bash
# tests/run.sh RUN_SHARD=<range> (Flow 7ce588ae): a full-suite gate is cut into tickets of at most 90 minutes, one per
# range of first letters after "test-". With RUN_SHARD set, run.sh runs only the suites scripts/split-suites.sh keeps
# for that range (tests/test-[RANGE]*.sh) plus every suite those name, down the chain (carried); it deletes nothing; it
# says on stderr "run.sh: shard RANGE: kept N, carried M, skipped K"; and its last line is the shard's own, never the full
# gate's (Oracle r1 on dreamteam#802, comment 8134369620): "SHARD RANGE PASS (n/n of T suites)" or
# "SHARD RANGE FAILED: k/n of T suites — names", T being every suite in the tree. Only scripts/shard-cover.sh prints the
# full gate's "ALL SUITES PASS (T/T)", and only when the shard lines it is given keep every suite exactly once.
# A bad RANGE (checked in the C locale) exits 1 with no suite run. RUN_SHARD unset runs every suite, as before.
# Every run here is of the REAL tests/run.sh and scripts/split-suites.sh, copied into a fixture tree of stub suites that
# only print "RAN <name>" (so no real suite runs): first a small tree with a chain of callers, then a tree with one stub
# per REAL suite carrying the names that suite's text holds, which proves the six gate ranges a-g h-k l-m n-r s-s t-z
# keep every suite exactly once.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${TMPDIR:-/tmp}/test-run-shard.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
# the fixture trees are no git checkouts: a shard run names its head through RUN_SHARD_HEAD (money r2 N1 on dreamteam#802)
FH=0123456789abcdef0123456789abcdef01234567; OH=fedcba9876543210fedcba9876543210fedcba98
trap 'rm -rf -- "$T"' EXIT

mk() { # mk <dir>: an empty fixture tree with this tree's run.sh and split-suites.sh
  rm -rf -- "$1"; mkdir -p "$1/tests" "$1/scripts" || exit 1
  cp "$R/tests/run.sh" "$1/tests/run.sh" && cp "$R/scripts/split-suites.sh" "$1/scripts/split-suites.sh" || exit 1
}
stub() { # stub <dir> <suite> <exit> [text naming other suites]: a suite that prints RAN <its name> and exits <exit>
  local d=$1 n=$2 x=$3; shift 3
  { echo '#!/usr/bin/env bash'; [ "$#" -gt 0 ] && printf '%s\n' "$@"; echo 'echo "RAN ${0##*/}"'; echo "exit $x"; } > "$d/tests/$n.sh"
}
run() { # run <dir> <out-prefix> [RUN_SHARD value | -]: run.sh in the tree; stdout, stderr, rc to <prefix>.{out,err,rc}
  local d=$1 p=$2
  # ${3--}, not ${3:--}: an empty RUN_SHARD is set, and must be refused
  if [ "${3--}" = - ]; then (cd "$d" && env -u RUN_SHARD bash tests/run.sh) >"$p.out" 2>"$p.err"; echo $? >"$p.rc"
  else (cd "$d" && RUN_SHARD="$3" RUN_SHARD_HEAD="$FH" bash tests/run.sh) >"$p.out" 2>"$p.err"; echo $? >"$p.rc"; fi
}
ran()  { grep -aoE '^RAN test-[a-z0-9-]+\.sh$' "$1.out" | sed 's/^RAN //' | LC_ALL=C sort | tr '\n' ' '; }
last() { awk 'NF {l=$0} END {print l}' "$1.out"; }

# ── 1. a small tree: alpha → klife → zeta (with .sh), beta → mu (a list, no .sh) → omega, delta, quux ──────────────
S="$T/s"
small() {
  mk "$S"
  stub "$S" test-alpha 0 'bash "$(dirname "$0")/test-klife.sh" >/dev/null'
  stub "$S" test-beta 0 'ALL="test-mu test-nosuch"   # names test-mu without .sh, as the guard-hermetic suite does (its own name left out here: that suite counts every test file naming the guard)'
  stub "$S" test-delta 0
  stub "$S" test-klife 0 '# then tests/test-zeta.sh'
  stub "$S" test-mu 0 ': test-omega.sh'
  stub "$S" test-omega 0
  stub "$S" test-quux 0
  stub "$S" test-zeta 0
}
small
run "$S" "$T/unset" -
[ "$(cat "$T/unset.rc")" = 0 ] && ok "unset: rc 0" || bad "unset: rc $(cat "$T/unset.rc")"
got=$(ran "$T/unset")
[ "$got" = "test-alpha.sh test-beta.sh test-delta.sh test-klife.sh test-mu.sh test-omega.sh test-quux.sh test-zeta.sh " ] \
  && ok "unset: every suite runs" || bad "unset: ran '$got'"
[ "$(last "$T/unset")" = "ALL SUITES PASS (8/8)" ] && ok "unset: summary ALL SUITES PASS (8/8)" || bad "unset: summary '$(last "$T/unset")'"
grep -q 'shard' "$T/unset.err" && bad "unset: a shard line on stderr: $(cat "$T/unset.err")" || ok "unset: no shard line"

run "$S" "$T/q" q
[ "$(cat "$T/q.rc")" = 0 ] && ok "q: rc 0" || bad "q: rc $(cat "$T/q.rc")"
got=$(ran "$T/q")
[ "$got" = "test-quux.sh " ] && ok "q: only test-quux.sh runs" || bad "q: ran '$got' (want test-quux.sh only)"
[ "$(last "$T/q")" = "SHARD q PASS (1/1 of 8 suites) at $FH" ] && ok "q: summary SHARD q PASS (1/1 of 8 suites) at <head>" || bad "q: summary '$(last "$T/q")'"
grep -q '^ALL SUITES PASS' "$T/q.out" && bad "q: a shard printed the full gate's line" || ok "q: no full-gate line from a shard"
grep -qxF 'run.sh: shard q: kept 1, carried 0, skipped 7' "$T/q.err" && ok "q: shard line kept 1, carried 0, skipped 7" \
  || bad "q: shard line missing or wrong: '$(head -c 300 "$T/q.err")'"

run "$S" "$T/ag" a-g
[ "$(cat "$T/ag.rc")" = 0 ] && ok "a-g: rc 0" || bad "a-g: rc $(cat "$T/ag.rc")"
got=$(ran "$T/ag")
[ "$got" = "test-alpha.sh test-beta.sh test-delta.sh test-klife.sh test-mu.sh test-omega.sh test-zeta.sh " ] \
  && ok "a-g: kept alpha beta delta, carried klife zeta (with .sh, down the chain) and mu omega (no .sh, in a list)" \
  || bad "a-g: ran '$got'"
grep -qxF 'run.sh: shard a-g: kept 3, carried 4, skipped 1' "$T/ag.err" && ok "a-g: shard line kept 3, carried 4, skipped 1" \
  || bad "a-g: shard line missing or wrong: '$(head -c 300 "$T/ag.err")'"
left=$(find "$S/tests" -maxdepth 1 -name 'test-*.sh' -printf '%f\n' | LC_ALL=C sort | tr '\n' ' ')
[ "$(wc -w <<<"$left")" = 8 ] && ok "a shard run deletes no suite" || bad "a shard run deleted a suite: $left"

# a failing suite in a shard: the shard's FAILED line, counted over the shard's suites, out of every suite in the tree
stub "$S" test-quux 3
run "$S" "$T/qf" q
[ "$(cat "$T/qf.rc")" = 1 ] && ok "q failing: rc 1" || bad "q failing: rc $(cat "$T/qf.rc")"
[ "$(last "$T/qf")" = "SHARD q FAILED: 1/1 of 8 suites — test-quux.sh at $FH" ] && ok "q failing: summary SHARD q FAILED: 1/1 of 8 suites — test-quux.sh at <head>" \
  || bad "q failing: summary '$(last "$T/qf")'"
grep -q '^FAILED: ' "$T/qf.out" && bad "q failing: a shard printed the full gate's FAILED line" || ok "q failing: no full-gate FAILED line from a shard"

# ── 2. a bad range exits 1 and runs no suite ─────────────────────────────────────────────────────────────────────
small
for r in '' A a- -a ab a-gz 'a-g]' '*' 'a g' 'g-a'; do
  run "$S" "$T/bad" "$r"
  rc=$(cat "$T/bad.rc"); got=$(ran "$T/bad")
  # the refusal names RUN_SHARD: g-a passed on to split-suites.sh keeps nothing and would exit 1 as "no suites" too
  if [ "$rc" = 1 ] && [ -z "$got" ] && ! grep -q '━━━' "$T/bad.out" && grep -q "RUN_SHARD must be" "$T/bad.out"; then ok "bad range '$r': rc 1, refused by name, no suite run"
  else bad "bad range '$r': rc $rc, ran '$got'"; fi
done
# the check runs in the C locale: in en_US.UTF-8 bash's [a-z] matches é (Oracle r1 note 4), so é was let through to
# split-suites.sh and failed later as "no test suites found" instead of by name
if LC_ALL=en_US.UTF-8 bash -c '[[ é =~ ^[a-z]$ ]]' 2>/dev/null; then
  (cd "$S" && LC_ALL=en_US.UTF-8 RUN_SHARD=é bash tests/run.sh) >"$T/bad.out" 2>"$T/bad.err"; rc=$?
  [ "$rc" = 1 ] && [ -z "$(ran "$T/bad")" ] && grep -q "RUN_SHARD must be" "$T/bad.out" \
    && ok "bad range 'é' in en_US.UTF-8: rc 1, refused by name, no suite run" || bad "bad range 'é' in en_US.UTF-8: rc $rc, out '$(head -c 200 "$T/bad.out")'"
else echo "SKIP: no en_US.UTF-8 locale on this host, where [a-z] matches é (the C-locale range check is untested here)"; fi
# listed vs counted: a split-suites.sh whose list and count disagree runs no suite (a stub that lists 1 and counts 2)
mk "$T/lc"; stub "$T/lc" test-quux 0; stub "$T/lc" test-qbert 0
printf '%s\n' '#!/usr/bin/env bash' 'echo "$1/tests/test-quux.sh"' 'echo "split-suites: range $2: kept 2, carried 0, dropped 0" >&2' > "$T/lc/scripts/split-suites.sh"
run "$T/lc" "$T/lcr" q
[ "$(cat "$T/lcr.rc")" = 1 ] && [ -z "$(ran "$T/lcr")" ] && grep -qF "split-suites.sh listed 1 suites but counted 2; no suite run" "$T/lcr.out" \
  && ok "listed 1 vs counted 2: rc 1, said, no suite run" || bad "listed vs counted: rc $(cat "$T/lcr.rc"), ran '$(ran "$T/lcr")', out '$(head -c 200 "$T/lcr.out")'"

# ── 3. the six gate ranges over the REAL suites: each suite kept by exactly one range; carried ones may repeat ──────
F="$T/f"; mk "$F"; all=""; n=0
for t in "$R"/tests/test-*.sh; do
  b=$(basename "$t" .sh); all="$all$b.sh "; n=$((n + 1))
  # the stub holds every name the real suite's text holds, as split-suites.sh reads it
  stub "$F" "$b" 0 "$(grep -ohE 'test-[a-z0-9-]*[a-z0-9]' -- "$t" | sort -u | sed 's/^/# /')"
done
all=$(printf '%s\n' $all | LC_ALL=C sort | tr '\n' ' ')
# a range ticket's copy has its other suites deleted from a git checkout: the count is the tracked one there, so a
# trimmed copy is said and skipped, never read as a broken glob; a tree with no git, or no deletions, keeps the bound
tracked=$(git -C "$R" ls-files -- 'tests/test-*.sh' 2>/dev/null | wc -l)
if [ "$tracked" -gt 100 ] && [ "$n" -lt "$tracked" ]; then
  echo "SKIP: control: a trimmed copy, $n of $tracked tracked suites present under $R/tests (a range ticket)"
else
  [ "$n" -gt 100 ] && ok "control: $n real suites stubbed" || bad "control: only $n real suites found under $R/tests"
fi
union=""; sumk=0; counts=""
for r in a-g h-k l-m n-r s-s t-z; do
  run "$F" "$T/r" "$r"
  rc=$(cat "$T/r.rc"); got=$(ran "$T/r")
  want=$(bash "$R/scripts/split-suites.sh" "$R" "$r" 2>/dev/null | sed 's#.*/##' | LC_ALL=C sort | tr '\n' ' ')
  [ "$rc" = 0 ] && [ -n "$got" ] && [ "$got" = "$want" ] && ok "range $r: rc 0, runs exactly what split-suites.sh lists for the real tree" \
    || bad "range $r: rc $rc; ran and split-suites.sh differ: $(diff <(tr ' ' '\n' <<<"$got") <(tr ' ' '\n' <<<"$want") | grep '^[<>]' | head -5 | tr '\n' ' ')"
  k=""; c=""; nk=0; nc=0
  for s in $got; do
    b=${s#test-}
    # shellcheck disable=SC2254  # the range is a bracket pattern: quoted, its "-" would be a literal
    case "${b:0:1}" in [$r]) k="$k$s "; nk=$((nk + 1)) ;; *) c="$c$s "; nc=$((nc + 1)) ;; esac
  done
  ns=$((nk + nc))
  grep -qxF "run.sh: shard $r: kept $nk, carried $nc, skipped $((n - ns))" "$T/r.err" \
    && ok "range $r: shard line kept $nk, carried $nc, skipped $((n - ns))" \
    || bad "range $r: shard line missing or wrong (want kept $nk, carried $nc, skipped $((n - ns))): '$(head -c 300 "$T/r.err")'"
  [ "$(last "$T/r")" = "SHARD $r PASS ($ns/$ns of $n suites) at $FH" ] && ok "range $r: summary SHARD $r PASS ($ns/$ns of $n suites) at <head>" || bad "range $r: summary '$(last "$T/r")'"
  cp "$T/r.out" "$T/cover-$r.log"
  # a suite kept here and already kept by an earlier range is kept twice
  dup=""; for s in $k; do case " $union " in *" $s "*) dup="$dup $s" ;; esac; done
  [ -z "$dup" ] && ok "range $r: keeps no suite an earlier range kept" || bad "range $r: kept again:$dup"
  union="$union$k"; sumk=$((sumk + nk)); counts="$counts $r:$nk+$nc"
done
union=$(printf '%s\n' $union | LC_ALL=C sort -u | tr '\n' ' ')
[ "$union" = "$all" ] && [ "$sumk" = "$n" ] && ok "the six ranges keep all $n suites, each once (kept+carried:$counts)" \
  || bad "the six ranges keep $sumk (union $(wc -w <<<"$union")) of $n suites; missing: $(comm -13 <(tr ' ' '\n' <<<"$union") <(tr ' ' '\n' <<<"$all") | tr '\n' ' ')"

# ── 3b. scripts/shard-cover.sh: the full gate's line only from shard lines that keep every suite exactly once ──────
cover() { # cover <out-prefix> <root> <log>...: shard-cover.sh over those logs; stdout+stderr, rc
  local p=$1; shift; bash "$R/scripts/shard-cover.sh" --root "$@" >"$p.out" 2>&1; echo $? >"$p.rc"
}
lg="$T/cover-a-g.log $T/cover-h-k.log $T/cover-l-m.log $T/cover-n-r.log $T/cover-s-s.log $T/cover-t-z.log"
# shellcheck disable=SC2086  # a list of log paths
cover "$T/cv" "$F" $lg
[ "$(cat "$T/cv.rc")" = 0 ] && [ "$(last "$T/cv")" = "ALL SUITES PASS ($n/$n)" ] \
  && ok "cover: the six shard logs of the real-suite tree give ALL SUITES PASS ($n/$n)" || bad "cover six: rc $(cat "$T/cv.rc"), '$(tail -c 300 "$T/cv.out")'"
# shellcheck disable=SC2046,SC2086  # a list of log paths, less the s-s one
cover "$T/cvm" "$F" $(sed 's# [^ ]*cover-s-s.log##' <<<"$lg")
[ "$(cat "$T/cvm.rc")" = 1 ] && ! grep -q '^ALL SUITES PASS' "$T/cvm.out" && grep -q 'not kept by any shard' "$T/cvm.out" && grep -q 'test-self-audit.sh' "$T/cvm.out" \
  && ok "cover: a missing shard (s-s): rc 1, the unkept suites named, no full-gate line" || bad "cover missing: rc $(cat "$T/cvm.rc"), '$(tail -c 300 "$T/cvm.out")'"
# shellcheck disable=SC2086
cover "$T/cvd" "$F" $lg "$T/cover-l-m.log"
[ "$(cat "$T/cvd.rc")" = 1 ] && ! grep -q '^ALL SUITES PASS' "$T/cvd.out" && grep -q 'kept by more than one shard' "$T/cvd.out" \
  && ok "cover: a duplicated shard (l-m twice): rc 1, said, no full-gate line" || bad "cover duplicate: rc $(cat "$T/cvd.rc"), '$(tail -c 300 "$T/cvd.out")'"
# small tree: a failing shard gives the full gate's FAILED line; a full run's log or another tree's shard is refused
small; stub "$S" test-quux 3
for r in a-g h-m n-z; do run "$S" "$T/sc-$r" "$r"; done
cover "$T/cvf" "$S" "$T/sc-a-g.out" "$T/sc-h-m.out" "$T/sc-n-z.out"
[ "$(cat "$T/cvf.rc")" = 1 ] && [ "$(last "$T/cvf")" = "FAILED: 1/8 suites — test-quux.sh" ] \
  && ok "cover: a failing shard (n-z): FAILED: 1/8 suites — test-quux.sh" || bad "cover failing: rc $(cat "$T/cvf.rc"), '$(tail -c 300 "$T/cvf.out")'"
run "$S" "$T/sc-full" -
cover "$T/cvx" "$S" "$T/sc-a-g.out" "$T/sc-h-m.out" "$T/sc-full.out"
[ "$(cat "$T/cvx.rc")" = 1 ] && ! grep -q '^ALL SUITES PASS' "$T/cvx.out" && grep -q 'no shard line' "$T/cvx.out" \
  && ok "cover: a log with no shard line (a full run's) is refused" || bad "cover full-run log: rc $(cat "$T/cvx.rc"), '$(tail -c 300 "$T/cvx.out")'"
stub "$S" test-extra 0
cover "$T/cvt" "$S" "$T/sc-a-g.out" "$T/sc-h-m.out" "$T/sc-n-z.out"
[ "$(cat "$T/cvt.rc")" = 1 ] && ! grep -qE '^(ALL SUITES PASS|FAILED: )' "$T/cvt.out" && grep -q 'of 8 suites; this tree has 9' "$T/cvt.out" \
  && ok "cover: shard lines of a tree with another suite count are refused" || bad "cover other tree: rc $(cat "$T/cvt.rc"), '$(tail -c 300 "$T/cvt.out")'"

# ── 3c. money r2 on dreamteam#802: a shard line counts only when it ends the log's LAST run (heavy-run --summary and
# --detach append to a log, so an old PASS can sit above a rerun that was cut off), and every shard names one head (N1) ──
small
for r in a-g h-m n-z; do run "$S" "$T/h-$r" "$r"; done
hl() { cover "$1" "$S" "$T/h-a-g.out" "$T/h-h-m.out" "$2"; }
gate_ok() { [ "$(cat "$1.rc")" = 0 ] && [ "$(last "$1")" = "ALL SUITES PASS (8/8)" ]; }
refused() { [ "$(cat "$1.rc")" = 1 ] && ! grep -qE '^(ALL SUITES PASS|FAILED: )' "$1.out" && grep -q "$2" "$1.out"; }
hl "$T/c0" "$T/h-n-z.out"
gate_ok "$T/c0" && ok "control: three passing shard logs of one head give ALL SUITES PASS (8/8)" || bad "c0: rc $(cat "$T/c0.rc"), '$(tail -c 300 "$T/c0.out")'"
{ cat "$T/h-n-z.out"; echo "heavy-run: exit 0 at 2026-12-27T18:00:00-0800"; } > "$T/hr-ok.log"
hl "$T/c1" "$T/hr-ok.log"
gate_ok "$T/c1" && ok "control: heavy-run's own closing line (exit 0) after the shard line is fine" || bad "c1: rc $(cat "$T/c1.rc"), '$(tail -c 300 "$T/c1.out")'"
{ echo "heavy-run: --summary run who=w3 started 2026-12-27T18:00:00-0800 id 0123456789abcdef"; cat "$T/h-n-z.out"
  echo "heavy-run: --summary end 0123456789abcdef lines 9 exit 0"; } > "$T/hr-sum.log"
hl "$T/c2" "$T/hr-sum.log"
gate_ok "$T/c2" && ok "control: a --summary block around the shard run (exit 0) is fine" || bad "c2: rc $(cat "$T/c2.rc"), '$(tail -c 300 "$T/c2.out")'"
# the red row money asked for: an old PASS, then a cut-off rerun (exit 124, no SHARD line) appended to the same log
{ cat "$T/h-n-z.out"; echo "heavy-run: exit 0 at 2026-12-27T17:00:00-0800"
  echo "heavy-run: unit heavy-run-w3-1-2.service, class small, started 2026-12-27T17:30:00-0800"
  echo "RAN test-omega.sh"; echo "Terminated"; echo "heavy-run: exit 124 at 2026-12-27T17:45:00-0800"; } > "$T/cut.log"
hl "$T/c3" "$T/cut.log"
refused "$T/c3" 'does not end the log' && ok "cover: an old PASS, then a cut-off rerun in the same log, is refused" || bad "c3 cut-off rerun: rc $(cat "$T/c3.rc"), '$(tail -c 300 "$T/c3.out")'"
# a rerun cut off before any output of its own: only heavy-run lines follow the PASS, and the last exit is 124
{ cat "$T/h-n-z.out"; echo "heavy-run: exit 0 at 2026-12-27T17:00:00-0800"
  echo "heavy-run: unit heavy-run-w3-1-2.service, class small, started 2026-12-27T17:30:00-0800"; echo "heavy-run: exit 124 at 2026-12-27T17:45:00-0800"; } > "$T/cut2.log"
hl "$T/c4" "$T/cut2.log"
refused "$T/c4" 'exit 124' && ok "cover: a PASS followed by heavy-run's exit 124 is refused" || bad "c4: rc $(cat "$T/c4.rc"), '$(tail -c 300 "$T/c4.out")'"
# two runs in one log, both PASS: one run's log only
cat "$T/h-n-z.out" "$T/h-n-z.out" > "$T/two.log"
hl "$T/c5" "$T/two.log"
refused "$T/c5" 'more than one shard line' && ok "cover: a log holding two shard runs is refused" || bad "c5: rc $(cat "$T/c5.rc"), '$(tail -c 300 "$T/c5.out")'"
# N1: a shard of another head does not join
sed "s/ at $FH\$/ at $OH/" "$T/h-n-z.out" > "$T/oh.log"
hl "$T/c6" "$T/oh.log"
refused "$T/c6" 'different heads' && ok "cover: shards of two heads are refused" || bad "c6: rc $(cat "$T/c6.rc"), '$(tail -c 300 "$T/c6.out")'"
# a shard that names no head: out of a git checkout with no RUN_SHARD_HEAD
(cd "$S" && env -u RUN_SHARD_HEAD RUN_SHARD=n-z bash tests/run.sh) > "$T/nohead.out" 2>/dev/null
[ "$(last "$T/nohead")" = "SHARD n-z PASS (3/3 of 8 suites) at unknown" ] && ok "no git, no RUN_SHARD_HEAD: the shard line says at unknown" || bad "nohead: '$(last "$T/nohead")'"
hl "$T/c7" "$T/nohead.out"
refused "$T/c7" 'names no head' && ok "cover: a shard that names no head is refused" || bad "c7: rc $(cat "$T/c7.rc"), '$(tail -c 300 "$T/c7.out")'"
# in a git checkout the head is git's own (RUN_SHARD_HEAD does not override it), and shard-cover holds a git root to its head
G="$T/g"; rm -rf -- "$G"; cp -R "$S" "$G"
git -C "$G" init -q && git -C "$G" add tests scripts && git -C "$G" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm fixture
GH=$(git -C "$G" rev-parse HEAD)
for r in a-g h-m n-z; do (cd "$G" && RUN_SHARD="$r" RUN_SHARD_HEAD="$OH" bash tests/run.sh) > "$T/g-$r.out" 2>/dev/null; done
[ "$(last "$T/g-n-z")" = "SHARD n-z PASS (3/3 of 8 suites) at $GH" ] && ok "git checkout: the shard line names git's HEAD, not RUN_SHARD_HEAD" || bad "git head: '$(last "$T/g-n-z")' (want at $GH)"
cover "$T/c8" "$G" "$T/g-a-g.out" "$T/g-h-m.out" "$T/g-n-z.out"
gate_ok "$T/c8" && ok "control: a git root's own shards give ALL SUITES PASS (8/8)" || bad "c8: rc $(cat "$T/c8.rc"), '$(tail -c 300 "$T/c8.out")'"
cover "$T/c9" "$G" "$T/h-a-g.out" "$T/h-h-m.out" "$T/h-n-z.out"
refused "$T/c9" 'not the head of' && ok "cover: shards of another head than the git root's are refused" || bad "c9: rc $(cat "$T/c9.rc"), '$(tail -c 300 "$T/c9.out")'"

# ── 3d. money r3 on dreamteam#802: after the shard line come only blank lines and at most ONE closing line of heavy-run
# (exit N, or --summary end … exit N) with the line's own exit. A rerun that STARTED after the PASS and stated no shard
# line (still queued, killed in the queue, an attached rerun that gave up or hit its cap) leaves the old PASS uncovered ──
P0="$T/h-n-z.out"; X0="heavy-run: exit 0 at 2026-12-27T17:00:00-0800"
U1="heavy-run: unit heavy-run-w3-1-2.service, class heavy, started 2026-12-27T17:30:00-0800"
{ cat "$P0"; echo "$X0"; echo "$U1"; echo "heavy-run: on this host (serialhub), class heavy"
  echo "heavy-run: waiting up to 2700s (2 heavy jobs at once on this host): w1 w2"; } > "$T/q.log"
hl "$T/d1" "$T/q.log"
refused "$T/d1" 'a later run started' && ok "cover: an old PASS and exit 0, then a rerun still queued, is refused" || bad "d1 queued rerun: rc $(cat "$T/d1.rc"), '$(tail -c 300 "$T/d1.out")'"
{ cat "$P0"; echo "$X0"; echo "$U1"; } > "$T/qk.log"
hl "$T/d2" "$T/qk.log"
refused "$T/d2" 'a later run started' && ok "cover: an old PASS and exit 0, then a rerun killed in the queue, is refused" || bad "d2 killed in queue: rc $(cat "$T/d2.rc"), '$(tail -c 300 "$T/d2.out")'"
{ cat "$P0"; echo "heavy-run: attached inside a Claude Code session: limited to 60s (its reaper kills session background shells); a long job: --detach LOG"
  echo "heavy-run: stopped after 60s (attached inside a Claude Code session); run it again with --detach LOG"; } > "$T/att.log"
hl "$T/d3" "$T/att.log"
refused "$T/d3" 'a later run started' && ok "cover: a PASS, then an attached rerun (>>) stopped at the 60 s cap, is refused" || bad "d3 attached cap: rc $(cat "$T/d3.rc"), '$(tail -c 300 "$T/d3.out")'"
{ cat "$P0"; echo "heavy-run: not acquired in 2700s; CMD not run"; } > "$T/na.log"
hl "$T/d4" "$T/na.log"
refused "$T/d4" 'a later run started' && ok "cover: a PASS, then an attached rerun (>>) that gave up in the queue, is refused" || bad "d4 gave up: rc $(cat "$T/d4.rc"), '$(tail -c 300 "$T/d4.out")'"
{ cat "$P0"; echo "$X0"; echo "heavy-run: exit 0 at 2026-12-27T17:40:00-0800"; } > "$T/x2.log"
hl "$T/d5" "$T/x2.log"
refused "$T/d5" 'a later run started' && ok "cover: two closing lines after one shard line (a second run's exit) are refused" || bad "d5 two exits: rc $(cat "$T/d5.rc"), '$(tail -c 300 "$T/d5.out")'"
{ cat "$P0"; echo; echo "$X0"; echo; echo; } > "$T/xb.log"
hl "$T/d6" "$T/xb.log"
gate_ok "$T/d6" && ok "control: blank lines around the one closing line are fine" || bad "d6: rc $(cat "$T/d6.rc"), '$(tail -c 300 "$T/d6.out")'"
# note 2: a root that is not a git top skips the root-head check, and says so; a git root does not
grep -q 'root head not checked' "$T/c0.out" && ok "cover: a root that is not a git top says the root head is not checked" || bad "d7 no-git note: '$(tail -c 300 "$T/c0.out")'"
! grep -q 'root head not checked' "$T/c8.out" && ok "cover: a git root's run does not say the root head is not checked" || bad "d8 git root note: '$(tail -c 300 "$T/c8.out")'"

# ── 4. RUN_SHARD never reaches the suites (gate dt802g 15:49: test-self-audit.sh runs a copied run.sh on its own probe
# suite in a temp root with no split-suites.sh; RUN_SHARD=s-s leaked into it, the nested run.sh sharded, found no list and
# ran nothing: 5 FAIL). A kept suite sees RUN_SHARD unset, and a suite that runs a copied run.sh runs that run's probe ──
L="$T/l"; mk "$L"
stub "$L" test-leak 0 'echo "SAW RUN_SHARD=${RUN_SHARD-unset}"'
stub "$L" test-lnest 0 'n=$(mktemp -d) || exit 9; mkdir -p "$n/tests"; cp "$(dirname "$0")/run.sh" "$n/tests/run.sh"' \
  'printf "echo RAN-PROBE\n" > "$n/tests/test-probe.sh"; (cd "$n" && bash tests/run.sh) > "$n/out" 2>&1; r=$?' \
  'echo "NESTED rc=$r probe=$(grep -c "^RAN-PROBE$" "$n/out")"; rm -rf -- "$n"'
stub "$L" test-other 0
run "$L" "$T/leak" l
[ "$(cat "$T/leak.rc")" = 0 ] && ok "l: rc 0" || bad "l: rc $(cat "$T/leak.rc") ($(last "$T/leak"))"
grep -qx 'SAW RUN_SHARD=unset' "$T/leak.out" && ok "l: a kept suite sees RUN_SHARD unset" \
  || bad "l: RUN_SHARD reached the suite: '$(grep -a '^SAW' "$T/leak.out")'"
grep -qx 'NESTED rc=0 probe=1' "$T/leak.out" && ok "l: a suite's own copied run.sh runs its probe suite (not sharded)" \
  || bad "l: nested run.sh: '$(grep -a '^NESTED' "$T/leak.out")'"
grep -q '^RAN test-other.sh$' "$T/leak.out" && bad "l: test-other.sh ran outside the shard" || ok "l: the shard still holds (test-other.sh not run)"

echo "test-run-shard: $pass passed, $fail failed"
[ "$fail" = 0 ]
