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
# there is no remove verb in this part: usage, exit 22 (a hand edit drops a line)
helper remove "$P/r2" >/dev/null 2>"$T/rm.err"; [ "$?" = 22 ] && grep -q "usage: .*add .*| list" "$T/rm.err" && ! grep -q remove "$T/rm.err" && ok || bad "remove did not exit 22 with the add | list usage line: $(cat "$T/rm.err")"
[ "$(helper list | wc -l)" = 2 ] && ok || bad "a refused remove changed the list"
grep -a -v "third-party fork" "$LO" > "$T/lo.keep"; cat -- "$T/lo.keep" > "$LO"; [ "$(helper list | wc -l)" = 1 ] && ok || bad "list after a hand edit"
helper >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "no verb was not 22"
# comments and foreign lines survive an edit byte for byte
printf '# decided by jp\n\nnot a real line\n' >> "$LO"; before=$(cat "$LO")
helper add "$P/r2" "again, with reason" jp >/dev/null 2>&1
{ head -c ${#before} "$LO" | cmp -s - <(printf '%s' "$before"); } && ok || bad "an edit changed bytes it does not own"
grep -a -v "again, with reason" "$LO" > "$T/lo.keep"; cat -- "$T/lo.keep" > "$LO"
# a held lock: exit 75
( exec 8>> "$LO.lock"; flock -n 8; DREAMTEAM_UNPUSHED_LOCK_WAIT=0.2 helper add "$P/r2" "x" >/dev/null 2>&1; [ "$?" = 75 ] ) && ok || bad "a held lock was not 75"
# eight concurrent edits all land
for i in 1 2 3 4 5 6 7 8; do mk "$P/c$i"; done
for i in 1 2 3 4 5 6 7 8; do helper add "$P/c$i" "concurrent $i" jp >/dev/null 2>&1 & done; wait
n=$(helper list | grep -c $'\tconcurrent '); [ "$n" = 8 ] && ok || bad "concurrent adds: $n of 8 landed"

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
  '_REAL_REPLACE = os.replace' \
  'def _swap(): _REAL_REPLACE(os.environ["DRV_SWAP_NEW"], m.LIST)   # put the prepared file or symlink in the list'"'"'s place' \
  'if os.environ.get("DRV_SWAP_AFTER_LOCK"):' '    _fl = m.fcntl.flock' \
  '    def _flock(fd, op):' '        r = _fl(fd, op)' '        if op & m.fcntl.LOCK_EX: _swap()' '        return r' '    m.fcntl.flock = _flock' \
  'if os.environ.get("DRV_SWAP_AFTER_READ"):' '    _mk = m.tempfile.mkstemp' \
  '    def _mkstemp(*a, **k):' '        r = _mk(*a, **k); _swap(); return r' '    m.tempfile.mkstemp = _mkstemp' \
  'if os.environ.get("DRV_REALPATH_RAISES"):   # what realpath does with an embedded NUL on some Python versions' '    _rp = m.os.path.realpath' \
  '    def _realpath(p, *a, **k):' '        if "\0" in str(p): raise ValueError("embedded null byte")' '        return _rp(p, *a, **k)' '    m.os.path.realpath = _realpath' \
  'if os.environ.get("DRV_SWAP_BEFORE_REPLACE"):   # an external swap right after the final lstat' '    _rep = m.os.replace' \
  '    def _replace(a, b):' '        _swap(); return _rep(a, b)' '    m.os.replace = _replace' \
  'sys.exit(m.main(["x"] + sys.argv[2:]))' > "$T/drv.py"
rm -f "${LO:?}"; printf 'precious\n' > "$T/plant.target"; ln -s "$T/plant.target" "$T/cfg/.unpushed-local-only.4242.tmp"
env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/plant.target")" = precious ] && grep -q "ok1" "$LO" && ok || bad "the editor wrote through a planted symlink at its old temp name (rc $rc): $(cat "$T/plant.target")"
rm -f "${LO:?}"; DRV_FAIL_REPLACE=1 env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ -z "$(find "$T/cfg" -name '.unpushed-local-only.*' ! -name '.unpushed-local-only.4242.tmp' ! -name '*.lock')" ] && ok || bad "a failed edit left its temp file (rc $rc): $(ls -A "$T/cfg")"
# --- review round 5 (xreview on Part 1 at 325af99)
# (1) the documented shape: 4 fields, or 5 with a valid kind, and a non-empty who; a malformed record never lists a repo
RP=$(realpath "$P/ok1")
for shape in "$(printf '%s\treason\t2026-12-10' "$RP")" "$(printf '%s\treason\t2026-12-10\t' "$RP")" "$(printf '%s\treason\t2026-12-10\t \t' "$RP")" \
             "$(printf '%s\treason\t2026-12-10\tjp\tahead\textra' "$RP")" "$(printf '%s\treason\t2026-12-10\tjp\t' "$RP")" "$(printf '%s\treason\t2026-12-10\tjp\tahead\t' "$RP")"; do
  printf '%s\n' "$shape" > "$LO"; out=$(status)
  printf '%s\n' "$out" | grep -qx $'LISTED\t0' && printf '%s\n' "$out" | grep -q "refused" && ok || bad "a malformed record was accepted: $(printf '%s' "$shape" | od -c | tail -3 | head -2) -> $out"
done
printf '%s\treason\t2026-12-10\tjp\n%s\treason\t2026-12-10\tjp\tahead\n' "$RP" "$(realpath "$P/r1")" > "$LO"; out=$(status)
printf '%s\n' "$out" | grep -qx $'LISTED\t2' && ! printf '%s\n' "$out" | grep -q refused && ok || bad "negative control: a 4-field and a 5-field record were not both read: $out"
# the helper never writes a record without a who
helper add "$P/r3x" "x" "" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "the helper wrote a record with an empty who"
# (2) nothing is trimmed before validation: a trailing CR is a control character (one before the newline too: CRLF is refused, by design)
for tail_ in 'jp\r\r\n' 'jp\r\n' 'jp\r'; do
  printf "%s\\treason\\t2026-12-10\\t$tail_" "$RP" > "$LO"; out=$(status)
  printf '%s\n' "$out" | grep -qx $'LISTED\t0' && printf '%s\n' "$out" | grep -q "control character" && ok || bad "a record ending in $tail_ was accepted: $out"
done
printf '%s\treason\t2026-12-10\tjp\n' "$RP" > "$LO"; [ "$(status | grep -c '^LISTED.1$')" = 1 ] && ok || bad "negative control: a plain record was refused"
# (3) the editor opens the live list under the lock, O_NOFOLLOW: a symlink swapped in after the lock was taken is a refusal
printf '%s\tforeign\t2026-12-10\tjp\n' "$(realpath "$P/r1")" > "$T/lock.target"; LT=$(cat "$T/lock.target"); ln -sf "$T/lock.target" "$T/swap.link"
for verb in add; do
  printf '%s\tby decision\t2026-12-10\tjp\n' "$(realpath "$P/r1")" > "$LO"
  args=("$P/ok1" "by decision" jp)
  ln -sf "$T/lock.target" "$T/swap.link"
  DRV_SWAP_AFTER_LOCK=1 DRV_SWAP_NEW="$T/swap.link" env_ python3 -I "$T/drv.py" "$PYLIB" "$verb" "${args[@]}" >/dev/null 2>&1; rc=$?
  [ "$rc" != 0 ] && [ "$(cat "$T/lock.target")" = "$LT" ] && [ -L "$LO" ] && ok || bad "$verb: a symlink swapped in after the lock was followed or replaced (rc $rc; symlink still there: $([ -L "$LO" ] && echo yes || echo no); target: $(cat "$T/lock.target"))"
  rm -f "${LO:?}"
done
# a swap between the read and the replace (a symlink, or another regular file) is a refusal and writes nothing
for kind_ in symlink regular; do
  printf '%s\tby decision\t2026-12-10\tjp\n' "$(realpath "$P/r1")" > "$LO"; printf 'other\n' > "$T/other.reg"
  if [ "$kind_" = symlink ]; then ln -sf "$T/lock.target" "$T/swap.new"; else cp "$T/other.reg" "$T/swap.new"; fi
  DRV_SWAP_AFTER_READ=1 DRV_SWAP_NEW="$T/swap.new" env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "by decision" jp >/dev/null 2>&1; rc=$?
  if [ "$kind_" = symlink ]; then keep=$([ -L "$LO" ] && echo yes); else keep=$([ "$(cat "$LO")" = other ] && echo yes); fi
  [ "$rc" != 0 ] && [ "$keep" = yes ] && [ "$(cat "$T/lock.target")" = "$LT" ] && [ -z "$(find "$T/cfg" -name '.unpushed-local-only.*' ! -name '.unpushed-local-only.4242.tmp' ! -name '*.lock')" ] && ok || bad "a $kind_ swapped in after the read was replaced or left a temp (rc $rc): $(ls -A "$T/cfg")"
  rm -f "${LO:?}"
done
# a FIFO as the list is refused by both and never blocks
mkfifo "$LO"
: > "$T/empty.findings"; out=$(timeout 10 env DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" HOME="$T" python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$T/empty.findings" 2>&1); printf '%s\n' "$out" | grep -q "not a regular file" && ok || bad "a FIFO list was read: $out"
helper_rc=$(timeout 10 env DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" HOME="$T" bash "$H" add "$P/ok1" "x" jp >/dev/null 2>&1; echo $?)
[ "$helper_rc" = 1 ] && ok || bad "the editor on a FIFO list: rc $helper_rc"
rm -f "${LO:?}"
# --- review round 6 (xreview round 2 on Part 1 at aa5fa2e)
# (1) the lock file: a FIFO (no reader), a directory, a hard link and a symlink are refused, never waited on (timeout 2: a hang is rc 124)
printf '%s\tby decision\t2026-12-10\tjp\n' "$(realpath "$P/r1")" > "$LO"; : > "$T/lock.victim"
for lk in fifo dir hardlink symlink; do
  rm -rf "${LO:?}.lock"
  case "$lk" in fifo) mkfifo "$LO.lock" ;; dir) mkdir "$LO.lock" ;; hardlink) ln "$T/lock.victim" "$LO.lock" ;; symlink) ln -s "$T/lock.victim" "$LO.lock" ;; esac
  timeout 2 env DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" HOME="$T" bash "$H" add "$P/ok1" "x" jp >/dev/null 2>"$T/lk.err"; rc=$?
  [ "$rc" = 1 ] && [ -s "$T/lk.err" ] && ! grep -q "ok1" "$LO" && [ ! -s "$T/lock.victim" ] && ok || bad "a $lk lock file was not refused cleanly (rc $rc; 124 is a hang): $(cat "$T/lk.err")"
  rm -rf "${LO:?}.lock"
done
timeout 2 env DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" HOME="$T" bash "$H" add "$P/ok1" "x" jp >/dev/null 2>&1; [ "$?" = 0 ] && ok || bad "negative control: a plain lock file did not work"
rm -f "${LO:?}"
# (2) an existing record is validated before anything is done with it: a NUL in its PATH, a bad date, a malformed line
printf '# keep me\n\n%s\0x\treason\t2026-12-10\tjp\n%s\tr\t2026-13-45\tjp\n%s\tr\t2026-12-10\tjp\r\nnot a record\n%s\tfirst\t2026-12-10\tjp\n%s\tsecond\t2026-12-10\tjp\tahead\n' \
  "$(realpath "$P/ok1")" "$(realpath "$P/ok1")" "$(realpath "$P/r2")" "$(realpath "$P/r1")" "$(realpath "$V/r3")" > "$LO"
cp "$LO" "$T/lo.orig"
# a valid add of a repo whose only existing row is a refused one (bad date) is not a duplicate; a NUL-path row cannot crash the editor
DRV_REALPATH_RAISES=1 env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "now decided" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q $'\tnow decided\t' "$LO" && ok || bad "a valid add was blocked by a refused record (rc $rc): exit 3 is the bad-date row counted as listed, 1 is a crash"
# the reader agrees: the refused rows are warned about and only the valid ones are listed
cp "$T/lo.orig" "$LO"; out=$(status); printf '%s\n' "$out" | grep -qx $'LISTED\t2' && [ "$(printf '%s\n' "$out" | grep -c refused)" = 4 ] && ok || bad "the reader's view of the mixed list differs: $out"
rm -f "${LO:?}"
# --- review round 7 (xreview round 3 on Part 1 at 8170fe5): one duplicate rule, and the documented swap limit
R1=$(realpath "$P/r1"); R2=$(realpath "$P/r2"); R3=$(realpath "$P/ok1")
A1="$R1\ta\t2026-12-10\tjp"; A2="$R2\tb\t2026-12-10\tjp"; A3="$R3\tc\t2026-12-10\tjp"
# one duplicate rule: the first valid record for a path is the accepted one, a later one is refused; add sees the accepted one
printf "$A1\n$R1\tsecond\t2026-12-10\tjp\n" > "$LO"; out=$(status)
printf '%s\n' "$out" | grep -qx $'LISTED\t1' && printf '%s\n' "$out" | grep -q "line 2 refused: duplicate path" && ok || bad "status on a duplicate pair: $out"
helper add "$P/r1" "again" >/dev/null 2>&1; [ "$?" = 3 ] && ok || bad "add did not see the accepted record as a duplicate"
# the documented limit: a swap right after the final lstat is overwritten, never merged, and leaves no temp (outside the lock's contract)
printf "$A1\n" > "$LO"; printf 'FOREIGN\n' > "$T/swap.foreign"
DRV_SWAP_BEFORE_REPLACE=1 DRV_SWAP_NEW="$T/swap.foreign" env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ok1" "c" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ! grep -q FOREIGN "$LO" && grep -q "^$R1"$'\t' "$LO" && grep -q "^$R3"$'\t' "$LO" && [ -z "$(find "$T/cfg" -name '.unpushed-local-only.*' ! -name '.unpushed-local-only.4242.tmp' ! -name '*.lock')" ] && ok || bad "a swap after the final lstat: rc $rc, content: $(cat "$LO"), temps: $(ls -A "$T/cfg")"
rm -f "${LO:?}"
# the findings file handed to `status` is opened like the list: a FIFO there is not waited on
printf '%s\tby decision\t2026-12-10\tjp\n' "$(realpath "$P/r1")" > "$LO"; rm -f "${T:?}/findings.fifo"; mkfifo "$T/findings.fifo"
out=$(timeout 5 env DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" HOME="$T" python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$T/findings.fifo" 2>&1); rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx $'LISTED\t1' && ok || bad "status hung or failed on a FIFO findings file (rc $rc; 124 is a hang): $out"
rm -f "${T:?}/findings.fifo" "${LO:?}"
# the list as a symlink is refused by the editor and ignored (with a warn) by the reader
rm -f "${LO:?}"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ok1")" > "$T/real.tsv"; ln -s "$T/real.tsv" "$LO"
helper add "$P/r1" "x" >/dev/null 2>&1; [ "$?" = 1 ] && ok || bad "the editor wrote through a symlinked list"
out=$(status); printf '%s\n' "$out" | grep -qx $'LISTED\t0' && printf '%s\n' "$out" | grep -q "symlink" && ok || bad "a symlinked list was read: $out"
rm -f "${LO:?}"

# --- issue 377 (follow-ups of the PR 375 review)
# F8: a listed path must be canonical. A listed path that later became a symlink is REFUSED, never resolved again to excuse what it now points to.
mk "$P/f8"; mk "$P/f8other"; RF8=$(realpath "$P/f8"); RO8=$(realpath "$P/f8other")
printf '%s\tby decision\t2026-12-10\tjp\n' "$RF8" > "$LO"; printf 'no-remote\t%s\t1\t1700000000\n' "$RO8" > "$T/f8.findings"
out=$(env_ python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$T/f8.findings"); printf '%s\n' "$out" | grep -qx $'LISTED\t1' && ! printf '%s\n' "$out" | grep -q SUPPRESS && ok || bad "F8 control: a canonical line was not read, or excused another repo: $out"
mv "$P/f8" "$P/f8moved"; ln -s "$P/f8other" "$P/f8"
out=$(env_ python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$T/f8.findings")
! printf '%s\n' "$out" | grep -q SUPPRESS && printf '%s\n' "$out" | grep -q "line 1 refused: path is not canonical" && printf '%s\n' "$out" | grep -qx $'LISTED\t0' && ok || bad "F8: a listed path that became a symlink excused the repo it points to: $out"
for spelled in "$P/./f8moved" "$P//f8moved" "$P/f8moved/" "$P/f8other/../f8moved"; do
  printf '%s\tr\t2026-12-10\tjp\n' "$spelled" > "$LO"; out=$(status)
  printf '%s\n' "$out" | grep -q "refused: path is not canonical" && ok || bad "F8: a non-canonical spelling ($spelled) was accepted: $out"
done
# add still takes a spelling that resolves inside the roots, and records the canonical path, which the reader then accepts
rm -f "${LO:?}"; ln -s "$P/f8moved" "$P/f8alias"; helper add "$P/f8alias" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && awk -F '\t' -v p="$(realpath "$P/f8moved")" '$1==p {f=1} END{exit !f}' "$LO" && status | grep -qx $'LISTED\t1' && ok || bad "F8: add through an alias inside the roots did not record the canonical path (rc $rc): $(cat "$LO")"
rm -f "${LO:?}"
# (a) bundles_of anchors with \Z: a file whose name is a bundle name plus a newline is not a bundle (no false measurement warn, no date)
mk "$P/zz"; RZ=$(realpath "$P/zz"); SZ="zz-$(printf %s "$RZ" | sha256sum | cut -c1-32)"; mkdir -p "$T/zb"; printf '%s\n' "$RZ" > "$T/zb/$SZ.path"
: > "$T/zb/$SZ-20261215.bundle"$'\n'
printf '%s\tr\t2026-12-10\tjp\n' "$RZ" > "$LO"; out=$(env_ python3 -I "$PYLIB" status "$T/zb" "$T/no-held" "$T/no-findings")
printf '%s\n' "$out" | grep -q "not bundled: zz" && ! printf '%s\n' "$out" | grep -q "measurement failed" && ! printf '%s\n' "$out" | grep -q '^BUNDLED' && ok || bad "(a): a name ending in a newline was read as a bundle: $out"
rm -f "${LO:?}"
# no-bundle: a kind that excuses the AHEAD finding only, and is never bundled, so never "not bundled" or "stale"
mk "$P/nb"; mk "$P/nb2"; RNB=$(realpath "$P/nb"); RNB2=$(realpath "$P/nb2")
helper add --kind no-bundle "$P/nb" "shallow upstream clone, no local work" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && awk -F '\t' -v p="$RNB" '$1==p && $5=="no-bundle" {f=1} END{exit !f}' "$LO" && ok || bad "no-bundle: add refused or wrote no kind column (rc $rc): $(cat "$LO")"
helper add --kind no-bundle "$P/nb2" "no remote either" jp >/dev/null 2>&1
printf 'ahead\t%s\t3\t1700000000\nno-remote\t%s\t1\t1700000000\n' "$RNB" "$RNB2" > "$T/nb.findings"
out=$(env_ python3 -I "$PYLIB" status "$T/no-bundles" "$T/no-held" "$T/nb.findings")
printf '%s\n' "$out" | grep -qx "SUPPRESS"$'\t'"ahead"$'\t'"$RNB" && ok || bad "no-bundle: the ahead finding was not excused: $out"
! printf '%s\n' "$out" | grep -q "SUPPRESS.*$RNB2" && ok || bad "no-bundle: a NO-REMOTE finding was excused (that history would have no copy): $out"
! printf '%s\n' "$out" | grep -qE "not bundled|stale bundle" && printf '%s\n' "$out" | grep -qx $'LISTED\t2' && ok || bad "no-bundle: a never-bundled repo was warned about as not bundled: $out"
rm -f "${LO:?}"

# Sen's rule: every deleting command on a variable path in these scripts, tests and probes is written with ${VAR:?}
RG="$ROOT/tests/lib/rm_guard_check.py"; SR="${CLAUDE_PLUGIN_ROOT:-$ROOT}"
printf '%s\n' 'rm -f -- "$bad"' > "$T/rg.pos"; python3 -I "$RG" "$T/rg.pos" >/dev/null 2>&1; [ "$?" = 1 ] && ok || bad "positive control: the rm guard check cannot see an unguarded rm"
printf '%s\n' 'rm -f -- "${good:?}/${x:?}"; mkdir "$y"' 'mv -T -f -- "${a:?}" "${b:?}"' 'rm -f "${G:?}/$(date)"' > "$T/rg.neg"; python3 -I "$RG" "$T/rg.neg" >/dev/null 2>&1; [ "$?" = 0 ] && ok || bad "negative control: the rm guard check flagged guarded lines"
out=$(python3 -I "$RG" "$SR/scripts/unpushed-commits-check.sh" "$SR/scripts/unpushed-local-only.sh" "$ROOT/tests/test-unpushed-allowlist.sh" "$ROOT/tests/test-unpushed-commits.sh" "$ROOT/tests/perturb-unpushed-allowlist.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && ok || bad "an unguarded deleting line: $out"

echo "unpushed-allowlist: $pass passed, $fail failed"
[ "$fail" = 0 ]
