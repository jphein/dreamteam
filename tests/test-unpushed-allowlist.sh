#!/usr/bin/env bash
# The local-only allowlist: the reader and validation (scripts/lib/unpushed_allowlist.py) and the one-line-at-a-time
# editor (scripts/unpushed-local-only.sh), issue 372 part 1. Real git on throwaway repos; every path goes through the seams.
# (The CHECK's use of the list is tests/test-unpushed-commits.sh, section 5.)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H="${UNPUSHED_HELPER:-$ROOT/scripts/unpushed-local-only.sh}"
PYLIB="${UNPUSHED_LIB:-$ROOT/scripts/lib/unpushed_allowlist.py}"
T=$(mktemp -d "${TMPDIR:-/tmp}/unpushed-allowlist.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "${T:?}"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
       GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
P="$T/Projects"; V="$T/srv"; mkdir -p "$P" "$V" "$T/cfg"
LO="$T/cfg/lo.tsv"
env_() { DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" HOME="$T" "$@"; }
helper() { env_ bash "$H" "$@"; }
status() { env_ python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$LO"; }   # the reader's answer: WARN refusals, SUPPRESS rows, LISTED n, LOCALONLY n (part 2: the bundle dir and held file come first)
mk() { git init -q -b main "$1"; git -C "$1" commit -q --allow-empty -m first; }

# --- the helper
mk "$P/r1"; mk "$P/r2"; mk "$V/r3"
helper add "$P/r1" "personal letters" jp; rc=$?
[ "$rc" = 0 ] && ok || bad "add rc $rc"
awk -F '\t' -v p="$(realpath "$P/r1")" '$1==p && $2=="personal letters" && $3 ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ && $4=="jp" {f=1} END{exit !f}' "$LO" && ok || bad "line shape: $(cat "$LO" 2>&1)"
helper add "$P/r1" "again" >/dev/null 2>&1; [ "$?" = 3 ] && ok || bad "a duplicate was not refused with 3"
helper add "$P/r2" "" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "an empty reason was not refused"
helper add "$T/outside" "x" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "a path outside the roots was not refused"
mkdir -p "$T/outside"; ln -s "$T/outside" "$P/link"; helper add "$P/link" "x" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "a symlink out of the roots was not refused"
helper add relative/path "x" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "a relative path was not refused"
helper add --kind sideways "$P/r2" "x" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "a bad kind was not refused"
helper add --kind ahead "$P/r2" "third-party fork" jp >/dev/null 2>&1; [ "$?" = 0 ] && ok || bad "--kind ahead refused"
awk -F '\t' '$5=="ahead"{f=1} END{exit !f}' "$LO" && ok || bad "the kind column is missing"
[ "$(helper list | wc -l)" = 2 ] && ok || bad "list: $(helper list)"
helper remove "$P/r2" >/dev/null 2>&1; [ "$?" = 0 ] && [ "$(helper list | wc -l)" = 1 ] && ok || bad "remove"
helper remove "$P/r2" >/dev/null 2>&1; [ "$?" = 1 ] && ok || bad "removing an unlisted path was not 1"
helper >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "no verb was not 22"
# comments and foreign lines survive an edit byte for byte
printf '# decided by jp\n\nnot a real line\n' >> "$LO"; before=$(cat "$LO")
helper add "$P/r2" "again, with reason" jp >/dev/null 2>&1
{ head -c ${#before} "$LO" | cmp -s - <(printf '%s' "$before"); } && ok || bad "an edit changed bytes it does not own"
helper remove "$P/r2" >/dev/null 2>&1
# a held lock: exit 75
( exec 8>> "$LO.lock"; flock -n 8; DREAMTEAM_UNPUSHED_LOCK_WAIT=0.2 helper add "$P/r2" "x" >/dev/null 2>&1; [ "$?" = 75 ] ) && ok || bad "a held lock was not 75"
# eight concurrent edits all land
for i in 1 2 3 4 5 6 7 8; do mk "$P/c$i"; done
for i in 1 2 3 4 5 6 7 8; do helper add "$P/c$i" "concurrent $i" jp >/dev/null 2>&1 & done; wait
n=$(helper list | grep -c $'\tconcurrent '); [ "$n" = 8 ] && ok || bad "concurrent adds: $n of 8 landed"
for i in 1 2 3 4 5 6 7 8; do helper remove "$P/c$i" >/dev/null 2>&1 & done; wait
[ "$(helper list | grep -c $'\tconcurrent ')" = 0 ] && ok || bad "concurrent removes left lines"

# --- the reader: what it refuses, and the control that a good line is kept
printf '%s\tfine\t2026-12-10\tjp\n' "$(realpath "$P/r1")" > "$LO"
out=$(status); printf '%s\n' "$out" | grep -qx $'LISTED\t1' && ! printf '%s\n' "$out" | grep -q 'refused' && ok || bad "negative control: a good line was not read cleanly: $out"
# a RESOLVED path that is a delimiter or starts with a dash is refused (the unlisted look-alike is never used)
mk "$P/victim"; mkdir "$P/victim"$'\t'"suffix"; mk "$P/victim"$'\t'"suffix"
ln -s "$P/victim"$'\t'"suffix" "$P/tablink"
mkdir "$P/nl"$'\n'"dir"; mk "$P/nl"$'\n'"dir"; ln -s "$P/nl"$'\n'"dir" "$P/nllink"
mk "$P/-dash"
printf '%s\tt\t2026-12-10\tjp\n%s\tn\t2026-12-10\tjp\n%s\td\t2026-12-10\tjp\n' "$P/tablink" "$P/nllink" "$P/-dash" > "$LO"
out=$(status); rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx $'LISTED\t0' && [ "$(printf '%s\n' "$out" | grep -c 'refused')" = 3 ] && ok || bad "a tab, newline or dash-leading resolved path was not refused (rc $rc): $out"
# a control character in a PARENT directory (the directory's own name is clean): refused, cleanly (status 0, a warn on stdout)
mkdir "$P/par"$'\t'"dir"; mk "$P/par"$'\t'"dir/child"; ln -s "$P/par"$'\t'"dir/child" "$P/parlink"
printf '%s\tp\t2026-12-10\tjp\n' "$P/parlink" > "$LO"
env_ python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$LO" > "$T/st.out" 2> "$T/st.err"; rc=$?   # status and stderr too: a crash would also list nothing
[ "$rc" = 0 ] && grep -qx $'LISTED\t0' "$T/st.out" && grep -q "refused" "$T/st.out" && [ ! -s "$T/st.err" ] && ok || bad "a tab in a parent directory was not refused cleanly (rc $rc): $(cat "$T/st.out" "$T/st.err")"
# a NUL (or any control character) in ANY field is refused
mk "$P/nul"; mk "$P/ok1"; EVIL=$(realpath "$P/nul")
printf '%s\tx\0no-remote\0forged\t2026-12-10\tjp\n' "$EVIL" > "$LO"
out=$(status); printf '%s\n' "$out" | grep -qx $'LISTED\t0' && printf '%s\n' "$out" | grep -q "refused: .*control character" && ok || bad "a NUL in a reason was accepted: $out"
for bad_line in "$(printf '%s\tr\2x\t2026-12-10\tjp' "$EVIL")" "$(printf '%s\tr\t2026-12-10\tj\rp' "$EVIL")" "$(printf '%s\tr\t2026-12-10\tjp\tno-remote\1' "$EVIL")"; do
  printf '%s\n' "$bad_line" > "$LO"; status | grep -q "refused" && ok || bad "a control character in another field was accepted: $(printf '%s' "$bad_line" | od -c | head -2)"
done
out=$(helper add "$P/ok1" "a$(printf '\001')b" jp 2>&1); rc=$?; [ "$rc" = 4 ] && ok || bad "the helper accepted a control character in the reason"
printf '%s' "$out" | grep -q "tab or newline" && ok || bad "the helper's own field check did not refuse (message: $out)"
helper add "$P/ok1" "fine" "j$(printf '\001')p" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "the helper accepted a control character in who"
# the directory-name grammar: a name with a space (or a leading dot) is refused up front
mk "$P/with space"; mk "$P/.dotrepo"
printf '%s\ts\t2026-12-10\tjp\n%s\td\t2026-12-10\tjp\n' "$(realpath "$P/with space")" "$(realpath "$P/.dotrepo")" > "$LO"
[ "$(status | grep -c 'refused')" = 2 ] && ok || bad "a directory name outside [A-Za-z0-9._+-] or starting with a dot was accepted"
# a bad date, a bad kind, a duplicate and a missing reason are refused with their line numbers
printf '%s\tr\t2026-13-45\tjp\n%s\tr\t2026-12-10\tjp\tsideways\n%s\tr\t2026-12-10\tjp\n%s\tagain\t2026-12-10\tjp\n%s\t\t2026-12-10\tjp\n' \
  "$P/r1" "$P/r1" "$P/ok1" "$P/ok1" "$P/r3" > "$LO"; mk "$V/r3" 2>/dev/null
out=$(status); for w in "line 1 refused: bad date" "line 2 refused: bad kind" "line 4 refused: duplicate path" "line 5 refused: no reason"; do
  printf '%s\n' "$out" | grep -q "$w" && ok || bad "missing refusal '$w': $out"
done
printf '%s\n' "$out" | grep -qx $'LISTED\t1' && ok || bad "only the one good line should be listed: $out"
# the editor never writes through a predictable temp name: a symlink planted there is left alone, and a failed edit leaves no temp
printf '%s\n' 'import importlib.util, os, sys' 'os.getpid = lambda: 4242' \
  'if os.environ.get("DRV_FAIL_REPLACE"):' '    def _boom(*a, **k): raise OSError("boom")' '    os.replace = _boom' \
  's = importlib.util.spec_from_file_location("ual", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)' \
  'sys.exit(m.main(["x"] + sys.argv[2:]))' > "$T/drv.py"
rm -f "${LO:?}"; printf 'precious\n' > "$T/plant.target"; ln -s "$T/plant.target" "$T/cfg/.unpushed-local-only.4242.tmp"
env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/plant.target")" = precious ] && grep -q "ok1" "$LO" && ok || bad "the editor wrote through a planted symlink at its old temp name (rc $rc): $(cat "$T/plant.target")"
rm -f "${LO:?}"; DRV_FAIL_REPLACE=1 env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ -z "$(find "$T/cfg" -name '.unpushed-local-only.*' ! -name '.unpushed-local-only.4242.tmp' ! -name '*.lock')" ] && ok || bad "a failed edit left its temp file (rc $rc): $(ls -A "$T/cfg")"
# the list as a symlink is refused by the editor and ignored (with a warn) by the reader
rm -f "${LO:?}"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ok1")" > "$T/real.tsv"; ln -s "$T/real.tsv" "$LO"
helper add "$P/r1" "x" >/dev/null 2>&1; [ "$?" = 1 ] && ok || bad "the editor wrote through a symlinked list"
out=$(status); printf '%s\n' "$out" | grep -qx $'LISTED\t0' && printf '%s\n' "$out" | grep -q "symlink" && ok || bad "a symlinked list was read: $out"
rm -f "${LO:?}"

# Sen's rule: every deleting command on a variable path in these scripts, tests and probes is written with ${VAR:?}
RG="$ROOT/tests/lib/rm_guard_check.py"; SR="${CLAUDE_PLUGIN_ROOT:-$ROOT}"
printf '%s\n' 'rm -f -- "$bad"' > "$T/rg.pos"; python3 -I "$RG" "$T/rg.pos" >/dev/null 2>&1; [ "$?" = 1 ] && ok || bad "positive control: the rm guard check cannot see an unguarded rm"
printf '%s\n' 'rm -f -- "${good:?}/${x:?}"; mkdir "$y"' 'mv -T -f -- "${a:?}" "${b:?}"' 'rm -f "${G:?}/$(date)"' > "$T/rg.neg"; python3 -I "$RG" "$T/rg.neg" >/dev/null 2>&1; [ "$?" = 0 ] && ok || bad "negative control: the rm guard check flagged guarded lines"
out=$(python3 -I "$RG" "$SR/scripts/unpushed-commits-check.sh" "$SR/scripts/unpushed-local-only.sh" "$ROOT/tests/test-unpushed-allowlist.sh" "$ROOT/tests/test-unpushed-commits.sh" "$ROOT/tests/perturb-unpushed-allowlist.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && ok || bad "an unguarded deleting line: $out"

echo "unpushed-allowlist: $pass passed, $fail failed"
[ "$fail" = 0 ]
