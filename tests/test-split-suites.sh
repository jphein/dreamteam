#!/usr/bin/env bash
# scripts/split-suites.sh: which suites one half of a split gate keeps (Sen 2026-12-27 00:5x, friction 97f73ae).
# A split keeps tests/test-[RANGE]*.sh; a kept suite that runs another suite by name (with or without .sh) needs that
# suite too, and so on down the chain, or the half fails for a reason the change never had (dt772 a-g, dt745 half one).
# Covers: the range kept, a callee carried (named with .sh, without .sh, in a variable list), a callee's callee carried,
# a cycle, a name that is no suite here ignored, a suite outside the range and uncalled dropped, --apply deleting only
# the dropped suites (nothing outside tests/test-*.sh), the summary line, a call from a DROPPED suite carrying nothing,
# and arguments (22).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/split-suites.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-split-suites.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT

tree() { # a fresh fixture tree in $T/w
  rm -rf -- "$T/w"; mkdir -p "$T/w/tests/lib"
  local t="$T/w/tests"
  printf '#!/bin/bash\nbash "$(dirname "$0")/test-lifecycle.sh"\n' > "$t/test-alpha.sh"        # calls with .sh
  printf '#!/bin/bash\nALL="test-palace test-nosuch"\nfor s in $ALL; do bash "$s.sh"; done\n' > "$t/test-beta.sh"  # list, no .sh
  printf '#!/bin/bash\nbash tests/test-zeta.sh\n' > "$t/test-lifecycle.sh"                   # callee of a callee
  printf '#!/bin/bash\nbash tests/test-beta.sh\n' > "$t/test-palace.sh"                      # a cycle back into range
  printf '#!/bin/bash\ntrue\n' > "$t/test-zeta.sh"
  printf '#!/bin/bash\nbash tests/test-omega.sh\n' > "$t/test-mu.sh"                         # out of range, uncalled
  printf '#!/bin/bash\ntrue\n' > "$t/test-omega.sh"                                          # called only by a dropped suite
  printf '#!/bin/bash\ntrue\n' > "$t/test-delta.sh"
  printf 'x\n' > "$t/run.sh"; printf 'x\n' > "$t/lib/test-helper.sh"; printf 'x\n' > "$T/w/README"
}
names() { sed 's#.*/##' | sort | tr '\n' ' '; }

# 1. the list: range a-g keeps alpha beta delta, carries lifecycle palace zeta; drops mu omega
tree
out=$(bash "$S" "$T/w" a-g 2>"$T/err"); rc=$?
[ "$rc" = 0 ] && ok "list rc 0" || bad "list rc $rc: $(cat "$T/err")"
got=$(printf '%s\n' "$out" | names)
want="test-alpha.sh test-beta.sh test-delta.sh test-lifecycle.sh test-palace.sh test-zeta.sh "
[ "$got" = "$want" ] && ok "kept and carried: $got" || bad "kept: got '$got' want '$want'"
case " $got " in *test-zeta.sh*) ok "a callee's callee is carried (alpha → lifecycle → zeta)" ;; *) bad "zeta (callee of a callee) dropped" ;; esac
case " $got " in *test-palace.sh*) ok "a callee named without .sh in a list is carried" ;; *) bad "palace (no .sh, in a list) dropped" ;; esac
case " $got " in *test-omega.sh*) bad "omega carried though only a dropped suite calls it" ;; *) ok "a dropped suite's callee is not carried" ;; esac
grep -qE '^split-suites: range a-g: kept 3, carried 3, dropped 2$' "$T/err" && ok "summary line" || bad "summary: $(cat "$T/err")"
[ -e "$T/w/tests/test-mu.sh" ] && ok "list mode deletes nothing" || bad "list mode deleted a file"

# 2. --apply deletes exactly the dropped suites, nothing else
tree
bash "$S" --apply "$T/w" a-g >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "apply rc 0" || bad "apply rc $rc"
left=$(ls "$T/w/tests" | grep '^test-' | tr '\n' ' ')
[ "$left" = "test-alpha.sh test-beta.sh test-delta.sh test-lifecycle.sh test-palace.sh test-zeta.sh " ] && ok "apply left: $left" || bad "apply left: $left"
[ -e "$T/w/tests/run.sh" ] && [ -e "$T/w/tests/lib/test-helper.sh" ] && [ -e "$T/w/README" ] && ok "apply touches nothing outside tests/test-*.sh" || bad "apply removed a non-suite file"

# 3. a single-letter range and a range with nothing calling out
tree
got=$(bash "$S" "$T/w" s-z 2>/dev/null | names)
[ "$got" = "test-zeta.sh " ] && ok "range s-z: $got" || bad "range s-z: '$got'"
got=$(bash "$S" "$T/w" m 2>/dev/null | names)
[ "$got" = "test-mu.sh test-omega.sh " ] && ok "range m carries omega: $got" || bad "range m: '$got'"

# 4. arguments
bash "$S" >/dev/null 2>&1; [ $? = 22 ] && ok "no args 22" || bad "no args not 22"
bash "$S" "$T/w" >/dev/null 2>&1; [ $? = 22 ] && ok "no range 22" || bad "no range not 22"
bash "$S" "$T/w" 'a-g]' >/dev/null 2>&1; [ $? = 22 ] && ok "bad range 22" || bad "bad range not 22"
bash "$S" "$T/nowhere" a-g >/dev/null 2>&1; [ $? = 22 ] && ok "no tests dir 22" || bad "no tests dir not 22"

echo "test-split-suites: $pass passed, $fail failed"
[ "$fail" = 0 ]
