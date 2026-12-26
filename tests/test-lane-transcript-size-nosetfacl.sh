#!/usr/bin/env bash
# test-lane-transcript-size.sh on a host with no setfacl: its access-ACL cases cannot run there, so they are a printed SKIP
# and the suite stays green; they are never a FAIL that reads like a broken check (a gate host without the acl package went
# red on exactly that). The suite runs once under a PATH that is every directory of this PATH with setfacl and getfacl left
# out (symlinks to everything else), so the case is the same on a host that has them and on one that does not.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-lnts-nofacl.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }

mkdir "$T/bin"
IFS=: read -r -a dirs <<<"$PATH"
for d in "${dirs[@]}"; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    n=${f##*/}
    case $n in setfacl|getfacl) continue ;; esac
    [ -x "$f" ] && [ ! -e "$T/bin/$n" ] && ln -s "$f" "$T/bin/$n"
  done
done
if PATH="$T/bin" command -v setfacl >/dev/null 2>&1; then bad "control: setfacl is still reachable on the stand-in PATH"
else ok "control: no setfacl on the stand-in PATH"; fi

out=$(PATH="$T/bin" bash "$HERE/tests/test-lane-transcript-size.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "the suite passes with no setfacl (rc 0)" || bad "the suite with no setfacl: rc $rc :: $(grep -m2 '^FAIL' <<<"$out" | tr '\n' '|')"
case $out in *"FAIL: access ACL"*) bad "no setfacl is a FAIL line" ;; *) ok "no setfacl is not a FAIL line" ;; esac
case $out in *"SKIP: "*"setfacl"*) ok "no setfacl is a printed SKIP that names setfacl" ;; *) bad "no SKIP line naming setfacl" ;; esac
case $out in *"lane-transcript-size: "*" passed, 0 failed"*) ok "the rest of the suite still ran and passed" ;; *) bad "the suite's summary line is missing or not 0 failed" ;; esac

echo "lane-transcript-size-nosetfacl: $pass passed, $fail failed"
[ "$fail" = 0 ]
