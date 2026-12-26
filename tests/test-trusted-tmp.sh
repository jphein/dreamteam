#!/usr/bin/env bash
# dreamteam tests — tests/lib/trusted-tmp.sh picks a temp parent ssh-mux trusts (Flow 4ea25294), and
# test-transcripts-push-mux.sh builds its base through it. A gate's TMPDIR made with mkdir under umask 0002 is 0775;
# the suite built its base there, the library refused it, and the suite went 33/24 on the gate hosts.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
# The fixtures' root must itself be one the library trusts, whatever HOME the suite is given: a gate's HOME can sit
# under a group-writable job dir, and then every case below would be refused for its ancestor, not its own mode.
# The parent is the first of $HOME/.cache and /tmp that the library's own mux_trusted accepts; the root under it is
# 0700 (mktemp -d), so its fixtures differ from one another only in the modes the cases set.
PP=""
for c in "$HOME/.cache" /tmp; do
  r="$(realpath -e -- "$c" 2>/dev/null)" || continue
  if ( . "$ROOT/scripts/lib/ssh-mux.sh" > /dev/null 2>&1 && mux_trusted "$r" ); then PP="$r"; break; fi
done
[ -n "$PP" ] || { echo "FAIL: no trusted parent for the fixtures (HOME/.cache and /tmp both refused)"; exit 2; }
P="$(mktemp -d "$PP/trusted-tmp.XXXXXX")" || exit 2; trap 'chmod -R u+rwx "$P" 2>/dev/null; rm -rf -- "$P"' EXIT
chmod 700 "$P"
H="$ROOT/tests/lib/trusted-tmp.sh"
if [ -f "$H" ]; then . "$H"; else bad "tests/lib/trusted-tmp.sh exists"; fi
pick() { trusted_tmp_parent "$@" 2> "$P/err"; }

mkdir -m 700 "$P/fb"                                     # a trusted fallback the cases can name
mkdir -m 755 "$P/ok"; mkdir -m 775 "$P/gw"; mkdir -m 700 "$P/gw2"; mkdir -m 700 "$P/gw2/in"; chmod 775 "$P/gw2"
ln -s "$P/ok" "$P/link"

out=$(pick "$P/ok" "$P/fb"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$P/ok" ] && [ ! -s "$P/err" ] && ok "a 0755 dir is used as it is, no note" || bad "0755: rc $rc out '$out' err '$(cat "$P/err")'"
out=$(pick "$P/gw" "$P/fb"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$P/fb" ] && grep -q "NOTE: $P/gw is not a trusted base" "$P/err" \
  && ok "a 0775 dir (a gate's TMPDIR under umask 0002): the fallback, with a note naming it" || bad "0775: rc $rc out '$out' err '$(cat "$P/err")'"
out=$(pick "$P/gw2/in" "$P/fb"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$P/fb" ] && ok "a 0700 dir under a 0775 ancestor: the fallback" || bad "0775 ancestor: rc $rc out '$out'"
out=$(pick "$P/link" "$P/fb"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$P/ok" ] && ok "a symlink to a trusted dir: its realpath" || bad "symlink: rc $rc out '$out'"
out=$(pick "$P/absent" "$P/fb"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$P/fb" ] && ok "a missing dir: the fallback" || bad "missing: rc $rc out '$out'"
out=$(pick "$P/gw" "$P/gw"); rc=$?
[ "$rc" = 1 ] && [ -z "$out" ] && ok "neither trusted: exit 1, nothing printed" || bad "neither: rc $rc out '$out'"
out=$(pick "$P/gw"); rc=$?
[ "$rc" = 0 ] && [ "$out" = /tmp ] && ok "the default fallback is /tmp (sticky, root's)" || bad "default fallback: rc $rc out '$out'"

S="$ROOT/tests/test-transcripts-push-mux.sh"
grep -q 'trusted_tmp_parent "${TMPDIR:-/tmp}"' "$S" && ok "the push-mux suite builds its base through trusted_tmp_parent" \
  || bad "the push-mux suite does not use trusted_tmp_parent for its base"
grep -q 'mktemp -d "${TMPDIR:-/tmp}/' "$S" && bad "the push-mux suite still makes its base straight under TMPDIR" \
  || ok "no base made straight under TMPDIR in the push-mux suite"

# the fixtures never trust the HOME they are given (Flow 4ea25294): the suite itself, run with HOME under a
# group-writable ancestor this case builds (as a gate's job dir under umask 0002 is), still passes every case
if [ -z "${TRUSTED_TMP_INNER:-}" ]; then
  mkdir -m 775 "$P/g775"; mkdir -m 700 "$P/g775/h"; mkdir -m 700 "$P/g775/h/.cache"
  o=$(HOME="$P/g775/h" TRUSTED_TMP_INNER=1 bash "$0" 2>&1); rc=$?
  case "$rc:$o" in
    "0:"*"trusted-tmp: "*" passed, 0 failed"*) ok "the suite run with HOME under a 0775 ancestor still passes every case" ;;
    *) bad "HOME under a 0775 ancestor: rc $rc: $(printf '%s\n' "$o" | grep -E '^FAIL|passed' | tr '\n' ' ')" ;;
  esac
fi

echo "trusted-tmp: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
