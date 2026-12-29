#!/usr/bin/env bash
# The local-only allowlist helper (scripts/unpushed-local-only.sh) and the weekly git-bundle run
# (scripts/unpushed-bundle.sh), issue 372. Real git on throwaway repos; every path goes through the seams.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H="${UNPUSHED_HELPER:-$ROOT/scripts/unpushed-local-only.sh}"
B="${UNPUSHED_BUNDLE:-$ROOT/scripts/unpushed-bundle.sh}"
PYLIB="${UNPUSHED_LIB:-$ROOT/scripts/lib/unpushed_allowlist.py}"
T=$(mktemp -d "${TMPDIR:-/tmp}/unpushed-bundle.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "${T:?}"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
REALGIT=$(command -v git)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
       GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
NOW=1800000000; DAY=86400
P="$T/Projects"; V="$T/srv"; mkdir -p "$P" "$V" "$T/state" "$T/cfg" "$T/bin"
LO="$T/cfg/lo.tsv"; BD="$T/bundles"; LOG="$T/state/dreamteam/unpushed-bundle.log"
env_() { DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" DREAMTEAM_BUNDLE_DIR="$BD" \
         XDG_STATE_HOME="$T/state" DREAMTEAM_NOW="$NOW" HOME="$T" "$@"; }
helper() { env_ bash "$H" "$@"; }
unlist() { grep -a -v "^$(realpath "$1")"$'\t' "$LO" > "$T/lo.keep"; cat -- "$T/lo.keep" > "$LO"; }   # a hand edit, as a person would (the remove verb is tested in test-unpushed-allowlist.sh)
bundle() { env_ bash "$B" > "$T/out" 2>&1; }
mk() { git init -q -b main "$1"; git -C "$1" commit -q --allow-empty -m first; }
st() { local r; r=$(realpath "$1"); printf "%s-%s" "$(basename "$r")" "$(printf %s "$r" | sha256sum | cut -c1-32)"; }
bf() { printf "%s/%s-%s.bundle" "$BD" "$(st "$1")" "$2"; }
files() { ls "$BD" 2>/dev/null | grep -c "^$(st "$1")-[0-9]\{8\}\.bundle$"; }
leftovers() { find "$1" -mindepth 1 -maxdepth 1 \( -name ".*" ! -name .unpushed-bundle-tmp -o -name "*.tmp*" \); find "$1/.unpushed-bundle-tmp" -mindepth 1 2>/dev/null; }
day() { date -u -d "@$NOW" +%Y%m%d; }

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
unlist "$P/r2"; [ "$(helper list | wc -l)" = 1 ] && ok || bad "unlist"
helper >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "no verb was not 22"
# comments and foreign lines survive an edit byte for byte
printf '# decided by jp\n\nnot a real line\n' >> "$LO"; before=$(cat "$LO")
helper add "$P/r2" "again, with reason" jp >/dev/null 2>&1
{ head -c ${#before} "$LO" | cmp -s - <(printf '%s' "$before"); } && ok || bad "an edit changed bytes it does not own"
unlist "$P/r2"
# a held lock: exit 75
( exec 8>> "$LO.lock"; flock -n 8; DREAMTEAM_UNPUSHED_LOCK_WAIT=0.2 helper add "$P/r2" "x" >/dev/null 2>&1; [ "$?" = 75 ] ) && ok || bad "a held lock was not 75"
# two (here eight) concurrent edits all land
for i in 1 2 3 4 5 6 7 8; do mk "$P/c$i"; done
for i in 1 2 3 4 5 6 7 8; do helper add "$P/c$i" "concurrent $i" jp >/dev/null 2>&1 & done; wait
n=$(helper list | grep -c $'\tconcurrent '); [ "$n" = 8 ] && ok || bad "concurrent adds: $n of 8 landed"
for i in 1 2 3 4 5 6 7 8; do unlist "$P/c$i"; done
[ "$(helper list | grep -c $'\tconcurrent ')" = 0 ] && ok || bad "concurrent removes left lines"

# --- the bundle run
printf '%s\tletters\t2026-12-10\tjp\n%s\tfork\t2026-12-10\tjp\tahead\n' "$(realpath "$P/r1")" "$(realpath "$V/r3")" > "$LO"
bundle; rc=$?
[ "$rc" = 0 ] && ok || bad "bundle rc $rc: $(cat "$T/out")"
D0=$(day)
[ -f "$(bf "$P/r1" $D0)" ] && [ -f "$(bf "$V/r3" $D0)" ] && ok || bad "bundles missing (every listed repo, either kind): $(ls "$BD" 2>&1)"
git -C "$P/r1" bundle verify "$(bf "$P/r1" $D0)" >/dev/null 2>&1 && ok || bad "the bundle does not verify"
sz=$(stat -c %s "$(bf "$P/r1" $D0)"); grep -q "r1 .*$sz" "$LOG" && ok || bad "log has no size line for r1: $(cat "$LOG" 2>&1)"
[ -z "$(leftovers "$BD")" ] && ok || bad "a temp file was left behind: $(ls -A "$BD")"
cp "$(bf "$P/r1" $D0)" "$T/first.bundle"
# a repo with a new commit: the next bundle differs and verifies
git -C "$P/r1" commit -q --allow-empty -m second; NOW=$((NOW + DAY)); D1=$(day); bundle
[ -f "$(bf "$P/r1" $D1)" ] && ! cmp -s "$T/first.bundle" "$(bf "$P/r1" $D1)" && ok || bad "the new bundle is missing or equals the last"
git -C "$P/r1" bundle verify "$(bf "$P/r1" $D1)" >/dev/null 2>&1 && ok || bad "the new bundle does not verify"
# keep two: only that repo's own older bundles go, a foreign file stays. $S1-2020.bundle is a VALID r1 bundle under a name that is
# not <stem>-<8 digits>, so only the name keeps it out of the prune (an empty one would be left as invalid by bundle-ok anyway)
S1=$(st "$P/r1"); : > "$BD/$S1-notes.txt"; cp "$T/first.bundle" "$BD/$S1-2020.bundle"; : > "$BD/other-20200101.bundle"; : > "$BD/r1-20200101.bundle"; : > "$BD/${S1}1-20200101.bundle"
NOW=$((NOW + DAY)); D2=$(day); bundle
[ "$(files "$P/r1")" = 2 ] && [ ! -e "$(bf "$P/r1" $D0)" ] && [ -e "$(bf "$P/r1" $D1)" ] && [ -e "$(bf "$P/r1" $D2)" ] && ok || bad "keep-two: $(ls "$BD")"
[ -e "$BD/$S1-notes.txt" ] && [ -e "$BD/$S1-2020.bundle" ] && [ -e "$BD/other-20200101.bundle" ] && [ -e "$BD/r1-20200101.bundle" ] && [ -e "$BD/${S1}1-20200101.bundle" ] && ok || bad "a foreign file was touched: $(ls "$BD")"
[ "$(files "$V/r3")" = 2 ] && ok || bad "r3 keep-two: $(ls "$BD")"
# over the cap: not kept, named, not a failure; the older bundles stay
git -C "$P/r1" commit -q --allow-empty -m third; NOW=$((NOW + DAY)); D3=$(day)
DREAMTEAM_BUNDLE_MAX_MB=0 env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ ! -e "$(bf "$P/r1" $D3)" ] && ok || bad "an over-cap bundle was kept"
grep -q "r1 held (size)" "$LOG" && ok || bad "an over-cap repo is not named in the log: $(tail -3 "$LOG")"
[ "$rc" = 0 ] && ok || bad "held is not a failure (rc $rc)"
grep -qx "$(st "$P/r1")" "$T/state/dreamteam/unpushed-bundle.held" && ok || bad "no held file: $(cat "$T/state/dreamteam/unpushed-bundle.held" 2>&1)"
[ "$(files "$P/r1")" = 2 ] && ok || bad "a held run pruned bundles: $(ls "$BD")"
bundle; [ ! -s "$T/state/dreamteam/unpushed-bundle.held" ] && ok || bad "the held file was not cleared by a run that fits"
# the cap at a real size: 1 MB holds a 2 MB (incompressible) history and keeps a small one; the default 200 MB keeps both
mk "$P/big"; head -c 2200000 /dev/urandom > "$P/big/blob"; git -C "$P/big" add blob; git -C "$P/big" commit -q -m blob
printf '%s\tbig\t2026-12-10\tjp\n' "$(realpath "$P/big")" >> "$LO"
NOW=$((NOW + DAY)); DB=$(day)
DREAMTEAM_BUNDLE_MAX_MB=1 env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ ! -e "$(bf "$P/big" $DB)" ] && grep -q "big held (size)" "$LOG" && grep -qx "$(st "$P/big")" "$T/state/dreamteam/unpushed-bundle.held" && ok || bad "a 2 MB bundle was not held at a 1 MB cap: $(ls "$BD")"
[ -e "$(bf "$V/r3" $DB)" ] && [ "$rc" = 0 ] && ok || bad "a small bundle was held at 1 MB (rc $rc)"
bundle; [ -e "$(bf "$P/big" $DB)" ] && ok || bad "the 2 MB bundle was not kept at the default cap"
unlist "$P/big"
# a bundle that does not verify is removed and the run fails
cat > "$T/bin/git" <<EOS
#!/usr/bin/env bash
case " \$* " in *" bundle verify "*) exit 1 ;; esac
exec "$REALGIT" "\$@"
EOS
chmod +x "$T/bin/git"
git -C "$P/r1" commit -q --allow-empty -m fourth; NOW=$((NOW + DAY)); D4=$(day)
PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && ok || bad "a failed verify did not fail the run"
[ ! -e "$(bf "$P/r1" $D4)" ] && ok || bad "the unverified bundle was kept"
grep -q "r1 failed" "$LOG" && ok || bad "failure not logged: $(tail -3 "$LOG")"
# a held lock: 75
( exec 8>> "$T/state/dreamteam/unpushed-bundle.lock"; flock -n 8; bundle; [ "$?" = 75 ] ) && ok || bad "overlapping runs were not stopped with 75"
# an entry the helper would refuse is not bundled; a repo with no commit is skipped; no list is not an error
mk "$P/r4"; git init -q -b main "$P/empty"
printf '%s\tx\tnot-a-date\tjp\n%s\tno commits\t2026-12-10\tjp\n' "$(realpath "$P/r4")" "$(realpath "$P/empty")" > "$LO"
bundle; rc=$?; [ "$rc" = 0 ] && [ "$(files "$P/r4")" = 0 ] && [ "$(files "$P/empty")" = 0 ] && ok || bad "refused/empty entries: rc $rc $(cat "$T/out")"
rm -f "${LO:?}"; bundle; [ "$?" = 0 ] && ok || bad "a missing list was an error"

# --- review round 1 (xreview 375 r1)
# (7) the leftover assertion can see a hidden temp file: plant one in a scratch dir and require it to be found
mkdir -p "$T/ctl/.unpushed-bundle-tmp"; : > "$T/ctl/.v1-12345678-20270101.tmp.AbC123"
[ -n "$(leftovers "$T/ctl")" ] && ok || bad "positive control: the leftover assertion cannot see a hidden temp file"
: > "$T/ctl/.unpushed-bundle-tmp/v1.AbC123"; rm -f "${T:?}/ctl/.v1-12345678-20270101.tmp.AbC123"; [ -n "$(leftovers "$T/ctl")" ] && ok || bad "positive control: the leftover assertion cannot see a file in the temp dir"
rm -f "${T:?}/ctl/.unpushed-bundle-tmp/v1.AbC123"; [ -z "$(leftovers "$T/ctl")" ] && ok || bad "negative control: an empty temp dir has leftovers"
# (3) one directory name in two roots: separate names, never each other's bundle, across runs
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/same"; mk "$V/same"; git -C "$V/same" commit -q --allow-empty -m other
printf '%s\tp\t2026-12-10\tjp\n%s\tv\t2026-12-10\tjp\n' "$(realpath "$P/same")" "$(realpath "$V/same")" > "$LO"
NOW=$((NOW + DAY)); DS=$(day); bundle; rc=$?
[ "$rc" = 0 ] && [ -f "$(bf "$P/same" $DS)" ] && [ -f "$(bf "$V/same" $DS)" ] && [ "$(bf "$P/same" $DS)" != "$(bf "$V/same" $DS)" ] && ok || bad "two listed repos with one name: rc $rc, $(ls "$BD")"
git -C "$P/same" bundle verify "$(bf "$P/same" $DS)" >/dev/null 2>&1 && git -C "$V/same" bundle verify "$(bf "$V/same" $DS)" >/dev/null 2>&1 && ok || bad "a same-named repo's bundle does not verify against its own repo"
cp "$(bf "$P/same" $DS)" "$T/same-p.bundle"
# the entry is replaced by the other repo, same day: the first repo's bundle is not overwritten
printf '%s\tv only\t2026-12-10\tjp\n' "$(realpath "$V/same")" > "$LO"; git -C "$V/same" commit -q --allow-empty -m third; bundle
cmp -s "$T/same-p.bundle" "$(bf "$P/same" $DS)" && ok || bad "replacing the listed repo by a same-named one overwrote the first one's bundle"
for k in 1 2 3; do NOW=$((NOW + DAY)); git -C "$V/same" commit -q --allow-empty -m "v$k"; bundle; done
[ "$(files "$P/same")" = 1 ] && cmp -s "$T/same-p.bundle" "$(bf "$P/same" $DS)" && [ "$(files "$V/same")" = 2 ] && ok || bad "a later run pruned or touched the other same-named repo: $(ls "$BD")"
# (2) a RESOLVED path that is a delimiter or starts with a dash is refused; the unlisted look-alike is not bundled
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/victim"; mkdir "$P/victim"$'\t'"suffix"; mk "$P/victim"$'\t'"suffix"
ln -s "$P/victim"$'\t'"suffix" "$P/tablink"
mkdir "$P/nl"$'\n'"dir"; mk "$P/nl"$'\n'"dir"; ln -s "$P/nl"$'\n'"dir" "$P/nllink"
mk "$P/-dash"
printf '%s\tt\t2026-12-10\tjp\n%s\tn\t2026-12-10\tjp\n%s\td\t2026-12-10\tjp\n' "$P/tablink" "$P/nllink" "$P/-dash" > "$LO"
bundle; rc=$?
[ -z "$(ls "$BD" | grep "^victim")" ] && ok || bad "a symlink resolving to victim<TAB>suffix selected the unlisted victim: $(ls "$BD")"
[ -z "$(ls "$BD")" ] && ok || bad "a refused resolved path was bundled: $(ls "$BD")"
n=$(grep -c "allowlist.*refused" "$LOG"); [ "$n" -ge 3 ] && ok || bad "refusals not logged ($n): $(tail -5 "$LOG")"
printf '%s\tt\t2026-12-10\tjp\n' "$P/tablink" > "$LO"; echo "$(env_ python3 -I "$PYLIB" entries 2>&1 >/dev/null)" | grep -q "refused" && ok || bad "entries did not refuse the tab-resolving path on stderr"
# (1) the log: a symlink, a directory, or a file that is not ours is never written through
rm -rf "${BD:?}"; mk "$P/lg"; printf '%s\tlg\t2026-12-10\tjp\n' "$(realpath "$P/lg")" > "$LO"
: > "$T/victim.file"; rm -f "${LOG:?}"; ln -s "$T/victim.file" "$LOG"; bundle; rc=$?
[ "$rc" != 0 ] && [ ! -s "$T/victim.file" ] && ok || bad "the log symlink was written through or the run went on (rc $rc, victim: $(cat "$T/victim.file"))"
rm -f "${LOG:?}"; ln -s "$T/nowhere.file" "$LOG"; bundle; rc=$?
[ "$rc" != 0 ] && [ ! -e "$T/nowhere.file" ] && ok || bad "a dangling log symlink created its target (rc $rc)"
rm -f "${LOG:?}"; mkdir "$LOG"; bundle; rc=$?; [ "$rc" != 0 ] && ok || bad "a directory as the log was accepted"
rmdir "${LOG:?}"; bundle; [ -s "$LOG" ] && ok || bad "no log written on a clean path"
rm -f "${T:?}/state/dreamteam/unpushed-bundle.lock"; ln -s "$T/victim.file" "$T/state/dreamteam/unpushed-bundle.lock"; bundle; rc=$?
[ "$rc" != 0 ] && ok || bad "a symlinked lock file was accepted"; rm -f "${T:?}/state/dreamteam/unpushed-bundle.lock"
# (4)(5) a rename that fails; a verify that fails; nothing unverified ever has a final name
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/m1"; printf '%s\tm\t2026-12-10\tjp\n' "$(realpath "$P/m1")" > "$LO"
NOW=$((NOW + DAY)); DM=$(day); bundle; cp "$(bf "$P/m1" $DM)" "$T/m1.before"
git -C "$P/m1" commit -q --allow-empty -m newer
rm -f "${T:?}/bin/git"   # no leftover verify-failing stub: the rename must be the only failure here
cat > "$T/bin/mv" <<EOS
#!/usr/bin/env bash
case "\$*" in *.bundle) exit 1 ;; esac
exec /usr/bin/mv "\$@"
EOS
chmod +x "$T/bin/mv"
PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && ok || bad "a failed rename did not fail the run"
tail -n 1 "$LOG" | grep -q " m1 failed" && ok || bad "a failed rename was not logged as a failure: $(tail -2 "$LOG")"
[ -z "$(leftovers "$BD")" ] && ok || bad "a failed rename left a temp file: $(ls -A "$BD")"
cmp -s "$T/m1.before" "$(bf "$P/m1" $DM)" && ok || bad "a failed rename disturbed the previous bundle"
rm -f "${T:?}/bin/mv"
cat > "$T/bin/git" <<EOS
#!/usr/bin/env bash
case " \$* " in *" bundle verify "*) ls -A "$BD" > "$T/seen.during.verify"; exit 1 ;; esac
exec "$REALGIT" "\$@"
EOS
chmod +x "$T/bin/git"
PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && cmp -s "$T/m1.before" "$(bf "$P/m1" $DM)" && ok || bad "a failed verify (rc $rc) destroyed or replaced the same-day verified bundle"
[ -z "$(leftovers "$BD")" ] && ok || bad "a failed verify left a temp file: $(ls -A "$BD")"
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/v1"; printf '%s\tv\t2026-12-10\tjp\n' "$(realpath "$P/v1")" > "$LO"; rm -f "${T:?}/seen.during.verify"
PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1
grep -q -- '-[0-9]\{8\}\.bundle' "$T/seen.during.verify" && bad "a final bundle name was visible while its bundle was still unverified: $(cat "$T/seen.during.verify")" || ok
[ -s "$T/seen.during.verify" ] && ok || bad "the stub saw nothing (it cannot prove the control): verify was not reached"
rm -f "${T:?}/bin/git"
# (5) a run killed during verify leaves no temp file and no final name
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/k1"; printf '%s\tk\t2026-12-10\tjp\n' "$(realpath "$P/k1")" > "$LO"
cat > "$T/bin/git" <<EOS
#!/usr/bin/env bash
case " \$* " in *" bundle verify "*) kill -TERM \$PPID; sleep 2; exit 1 ;; esac
exec "$REALGIT" "\$@"
EOS
chmod +x "$T/bin/git"; NOW=$((NOW + DAY)); DK=$(day)
PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && [ -z "$(leftovers "$BD")" ] && [ ! -e "$(bf "$P/k1" $DK)" ] && ok || bad "a run killed during verify left files (rc $rc): $(ls -A "$BD")"
rm -f "${T:?}/bin/git"
# a control character in a PARENT directory (the directory's own name is clean): the reader refuses it, the entry is never emitted
mkdir "$P/par"$'\t'"dir"; mk "$P/par"$'\t'"dir/child"; ln -s "$P/par"$'\t'"dir/child" "$P/parlink"
printf '%s\tp\t2026-12-10\tjp\n' "$P/parlink" > "$LO"
env_ python3 -I "$PYLIB" entries > "$T/ent.out" 2> "$T/ent.err"; rc=$?   # the reader's own status and stderr, not only its stdout byte count (a crash would also print nothing)
[ "$rc" = 0 ] && [ ! -s "$T/ent.out" ] && grep -q "refused" "$T/ent.err" && ok || bad "the reader did not refuse a tab in a parent directory cleanly (rc $rc, stdout $(wc -c < "$T/ent.out") bytes, stderr: $(head -c 200 "$T/ent.err"))"
# --- review round 2 (xreview 375 r2)
TD=.unpushed-bundle-tmp
stem32() { printf '%s' "$(basename "$1")-$(printf %s "$1" | sha256sum | cut -c1-32)"; }
# (1) a NUL (or any control character) in ANY allowlist field is refused, so no record can be forged through the stream
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/nul"; mk "$P/ok1"; mk "$T/outside-repo"
EVIL=$(realpath "$P/nul")
{ printf '%s\tx\0no-remote\0first-1234\0%s\0x\t2026-12-10\tjp\n' "$EVIL" "$(realpath "$T/outside-repo")"; printf '%s\tfine\t2026-12-10\tjp\n' "$(realpath "$P/ok1")"; } > "$LO"
bundle; rc=$?
[ "$(ls "$BD" | grep -c -- '-[0-9a-f]\{32\}-[0-9]\{8\}\.bundle$')" = 1 ] && [ -f "$(bf "$P/ok1" "$(day)")" ] && ok || bad "a NUL-bearing reason reached the filesystem or the good line was lost: $(ls -A "$BD")"
grep -q "refused: .*control character" "$LOG" && ok || bad "a NUL in a reason is not refused with a warn: $(tail -3 "$LOG")"
for bad_line in "$(printf '%s\tr\2x\t2026-12-10\tjp' "$EVIL")" "$(printf '%s\tr\t2026-12-10\tj\rp' "$EVIL")" "$(printf '%s\tr\t2026-12-10\tjp\tno-remote\1' "$EVIL")"; do
  printf '%s\n' "$bad_line" > "$LO"; env_ python3 -I "$PYLIB" entries 2>&1 >/dev/null | grep -q "refused" && ok || bad "a control character in another field was accepted: $(printf '%s' "$bad_line" | od -c | head -2)"
done
out=$(helper add "$P/ok1" "a$(printf '\001')b" jp 2>&1); rc=$?; [ "$rc" = 4 ] && ok || bad "the helper accepted a control character in the reason"
printf '%s' "$out" | grep -q "tab or newline" && ok || bad "the helper's own field check did not refuse (message: $out)"
helper add "$P/ok1" "fine" "j$(printf '\001')p" >/dev/null 2>&1; [ "$?" = 4 ] && ok || bad "the helper accepted a control character in who"
# the reader's directory-name grammar: a name with a space (or a leading dot) is refused up front
mk "$P/with space"; mk "$P/.dotrepo"
printf '%s\ts\t2026-12-10\tjp\n%s\td\t2026-12-10\tjp\n' "$(realpath "$P/with space")" "$(realpath "$P/.dotrepo")" > "$LO"
env_ python3 -I "$PYLIB" entries 2>&1 >/dev/null | grep -c "refused" | grep -qx 2 && ok || bad "a directory name outside [A-Za-z0-9._+-] or starting with a dot was accepted"
# nothing is trusted from the reader: a hand-built record stream (path, reason, kind, stem; NUL-terminated) is re-validated
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/hb"; HB=$(realpath "$P/hb"); mk "$T/hbout"; HO=$(realpath "$T/hbout")
rec() { printf '%s\0%s\0%s\0%s\0' "$1" "r" "${3:-no-remote}" "$2"; }
mk "$P/hb2"; HB2=$(realpath "$P/hb2"); mk "$P/hb3"; HB3=$(realpath "$P/hb3")
{ rec "$HO" "$(stem32 "$HO")"                       # a repo outside the roots, with a correct stem
  rec "$HB" "../../victim-$(printf %032d 0)"        # a stem with a slash
  rec "$HB" ".hidden-$(printf %032d 0)"             # a stem starting with a dot
  rec "$HB" "-dash-$(printf %032d 0)"               # a stem starting with a dash
  rec "$HB" "hb-$(printf %032d 0)"                  # a well-formed stem that is not this path's
  rec "$HB" "hb-$(printf %031d 0)"                  # too short
  rec "hb" "hb-$(printf %032d 0)"                   # a relative path
  rec "$P/../Projects/hb" "$(stem32 "$P/../Projects/hb")"   # not canonical
  rec "$HB3" "$(stem32 "$HB3")" sideways            # a kind that does not exist (its own repo: it must leave no bundle)
  printf '%s\0%s\0%s\0%s\0' "$HB2" $'r\002x' no-remote "$(stem32 "$HB2")"   # a control character in the reason
  rec "$HB" "$(stem32 "$HB")"                       # the one good record
} > "$T/records"
DREAMTEAM_BUNDLE_RECORDS="$T/records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$(ls "$BD" | grep -c '\.bundle$')" = 1 ] && [ -f "$(bf "$P/hb" "$(day)")" ] && ok || bad "a forged record reached the filesystem, or the good record was lost: $(ls -A "$BD")"
[ "$rc" != 0 ] && ok || bad "refused records did not fail the run (rc $rc)"
[ "$(grep -c 'refused record' "$LOG")" -ge 8 ] && ok || bad "refused records are not logged ($(grep -c 'refused record' "$LOG")): $(tail -12 "$LOG")"
grep -q "refused record (path is not canonical)" "$LOG" && grep -q "refused record (path is not under a root)" "$LOG" && grep -q "refused record (kind)" "$LOG" && ok || bad "a refusal reason is missing from the log (the repository pin would hide a missing record check): $(grep "refused record" "$LOG" | cut -c1-110 | head -12)"
[ -z "$(find "$T" -maxdepth 1 -name 'victim-*')" ] && [ ! -e "$BD/../victim-00000000000000000000000000000000-$(day).bundle" ] && ok || bad "a record escaped DEST"
# a stream that stops in the middle of a record is a failure, not a silent drop
{ rec "$HB" "$(stem32 "$HB")"; printf '%s\0%s\0' "$HB" "half"; } > "$T/records"
DREAMTEAM_BUNDLE_RECORDS="$T/records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "malformed" "$LOG" && ok || bad "a truncated record stream was accepted (rc $rc)"
# (2) temp files live in one directory of the script's own; only that directory is swept
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/v1"; printf '%s\tv\t2026-12-10\tjp\n' "$(realpath "$P/v1")" > "$LO"
: > "$BD/.notes.tmp.ABCDEF"; : > "$BD/.v1-12345678-20270101.tmp.AbC123"; : > "$BD/.keep"; : > "$BD/foo.tmp.QWERTY"
bundle
[ -d "$BD/$TD" ] && [ "$(stat -c %a "$BD/$TD")" = 700 ] && ok || bad "no private temp dir $TD (mode $(stat -c %a "$BD/$TD" 2>&1))"
[ -e "$BD/.notes.tmp.ABCDEF" ] && [ -e "$BD/.v1-12345678-20270101.tmp.AbC123" ] && [ -e "$BD/.keep" ] && [ -e "$BD/foo.tmp.QWERTY" ] && ok || bad "a file outside the temp dir was removed: $(ls -A "$BD")"
: > "$BD/$TD/stale.AbC123"; bundle
[ ! -e "$BD/$TD/stale.AbC123" ] && ok || bad "a stale temp file inside the temp dir was not swept"
[ -e "$BD/.notes.tmp.ABCDEF" ] && ok || bad "the sweep touched a foreign file again"
[ -z "$(leftovers "$BD")" ] || [ "$(leftovers "$BD" | grep -vc 'notes\|AbC123\|keep\|foo.tmp')" = 0 ] && ok || bad "temp leftovers: $(leftovers "$BD")"
# the temp dir is never a symlink, never someone else's
rm -rf "${BD:?}/${TD:?}"; mkdir "$T/elsewhere"; : > "$T/elsewhere/precious"; ln -s "$T/elsewhere" "$BD/$TD"; bundle; rc=$?
[ "$rc" != 0 ] && [ -e "$T/elsewhere/precious" ] && [ -z "$(ls -A "$T/elsewhere" | grep -v precious)" ] && ok || bad "a symlinked temp dir was followed (rc $rc): $(ls -A "$T/elsewhere")"
rm -f "${BD:?}/${TD:?}"; bundle; [ -d "$BD/$TD" ] && [ ! -L "$BD/$TD" ] && ok || bad "the temp dir was not recreated"
# (3) 128-bit stems and a recorded owner
S=$(st "$P/v1"); [[ "$S" =~ ^v1-[0-9a-f]{32}$ ]] && ok || bad "the stem is not name-32hex: $S"
[ -f "$BD/$S.path" ] && [ "$(cat "$BD/$S.path")" = "$(realpath "$P/v1")" ] && ok || bad "no owner record $S.path naming the canonical path: $(ls -A "$BD")"
# a stem whose record names another path is a failure, not an overwrite; its bundles are not pruned
D1=$(day); cp "$(bf "$P/v1" $D1)" "$T/v1.same"
printf '%s\n' "/somewhere/else/v1" > "$BD/$S.path"
for d in 20260101 20260102 20260103; do : > "$BD/$S-$d.bundle"; done
NOW=$((NOW + DAY)); git -C "$P/v1" commit -q --allow-empty -m more; bundle; rc=$?
[ "$rc" != 0 ] && ok || bad "a stem owned by another path did not fail the run"
grep -q "v1 failed owner" "$LOG" && ok || bad "the owner mismatch is not logged: $(tail -2 "$LOG")"
[ ! -e "$(bf "$P/v1" "$(day)")" ] && cmp -s "$T/v1.same" "$(bf "$P/v1" $D1)" && [ -e "$BD/$S-20260101.bundle" ] && ok || bad "an owner mismatch overwrote or pruned: $(ls -A "$BD")"
printf '%s\n' "$(realpath "$P/v1")" > "$BD/$S.path"; bundle; [ "$?" = 0 ] && [ -e "$(bf "$P/v1" "$(day)")" ] && ok || bad "the rightful owner was refused"
# bundles of a stem with no owner record at all are not adopted
rm -f "${BD:?}/${S:?}.path"; NOW=$((NOW + DAY)); bundle; rc=$?
[ "$rc" != 0 ] && [ ! -e "$(bf "$P/v1" "$(day)")" ] && grep -q "v1 failed owner" "$LOG" && ok || bad "bundles with no owner record were adopted (rc $rc)"
rm -rf "${BD:?}"; mkdir "$BD"; bundle; [ -f "$BD/$S.path" ] && ok || bad "a first run did not write the owner record"
# (4) the held-state publish is its own failure
rm -rf "${BD:?}"; mkdir "$BD"; rm -rf "${T:?}/state/dreamteam/unpushed-bundle.held"; mkdir "$T/state/dreamteam/unpushed-bundle.held"
bundle; rc=$?
[ "$rc" != 0 ] && grep -q "held list failed" "$LOG" && ok || bad "a held-list publish that failed did not fail the run (rc $rc): $(tail -2 "$LOG")"
[ -f "$(bf "$P/v1" "$(day)")" ] && ok || bad "the bundle itself was not made while the held list failed"
rmdir "${T:?}/state/dreamteam/unpushed-bundle.held"; bundle; [ "$?" = 0 ] && ok || bad "the run did not recover once the held path was free"
# --- review round 3 (oracle on 8f849c5)
# (1) the ownership decision with a listing larger than the pipe buffer: `ls | grep -q` under pipefail died on SIGPIPE (141) and adopted
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/aaa"; printf '%s\ta\t2026-12-10\tjp\n' "$(realpath "$P/aaa")" > "$LO"
SA=$(st "$P/aaa"); : > "$BD/$SA-20200101.bundle"
fill=$(printf 'z%.0s' $(seq 1 150))
( cd "$BD" && for i in $(seq 1 1500); do printf 'zfill%05d-%s.dat\0' "$i" "$fill"; done | xargs -0 touch -- )
[ "$(ls -1 "$BD" | wc -c)" -gt 131072 ] && ok || bad "positive control: the listing is not larger than the pipe buffer"
bundle; rc=$?
[ "$rc" != 0 ] && grep -q "aaa failed owner" "$LOG" && [ ! -e "$BD/$SA.path" ] && [ ! -e "$(bf "$P/aaa" "$(day)")" ] && ok || bad "a big listing made the ownership check adopt bundles with no record (rc $rc): $(tail -2 "$LOG")"
# (3) a clock behind a newer-dated older bundle: the bundle made in this run is never the one pruned
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ccc"; printf '%s\tc\t2026-12-10\tjp\n' "$(realpath "$P/ccc")" > "$LO"
SC=$(st "$P/ccc"); bundle
cur=$(basename "$(bf "$P/ccc" "$(day)")"); cp "$BD/$cur" "$T/good.bundle"; rm -f "${BD:?}/${cur:?}"
for d in 20990101 20980101; do cp "$T/good.bundle" "$BD/$SC-$d.bundle"; done   # VERIFIED bundles (copies of a good one): only these may take or lose retention slots
bundle; rc=$?
[ "$rc" = 0 ] && [ -e "$(bf "$P/ccc" "$(day)")" ] && ok || bad "the bundle made in this run was pruned or the run failed (rc $rc): $(ls "$BD")"
[ -e "$BD/$SC-20990101.bundle" ] && [ ! -e "$BD/$SC-20980101.bundle" ] && ok || bad "the two newest by name date are not this run's and the newest other: $(ls "$BD")"
# (6) a file whose NAME holds a newline and then a valid bundle name takes no keep slot, and is left alone
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ddd"; printf '%s\td\t2026-12-10\tjp\n' "$(realpath "$P/ddd")" > "$LO"
SD=$(st "$P/ddd"); bundle; cur=$(basename "$(bf "$P/ddd" "$(day)")"); cp "$BD/$cur" "$T/good2.bundle"; rm -f "${BD:?}/${cur:?}"
for d in 20200101 20200102; do cp "$T/good2.bundle" "$BD/$SD-$d.bundle"; done
FAKE="junk"$'\n'"$SD-99999999.bundle"; : > "$BD/$FAKE"
bundle; rc=$?
[ -e "$BD/$SD-20200102.bundle" ] && [ ! -e "$BD/$SD-20200101.bundle" ] && [ -e "$BD/$FAKE" ] && ok || bad "a newline in a file name faked a bundle or was deleted: $(ls -A "$BD" | od -c | head -3)"
# the same name in the ownership decision: only the fake, no real bundle and no record: the stem is NOT owned by it, so the run owns it
rm -rf "${BD:?}"; mkdir "$BD"; : > "$BD/$FAKE"; bundle; rc=$?
[ "$rc" = 0 ] && [ -f "$BD/$SD.path" ] && ok || bad "a newline-named file counted as bundles of the stem (rc $rc): $(tail -2 "$LOG")"
# (5) a directory appearing at the owner record's name must not receive a stray link (ln -T)
rm -rf "${BD:?}"; mkdir "$BD"; printf '%s\n' '#!/bin/sh' 'for a in "$@"; do last=$a; done' 'mkdir -p -- "$last"' 'exec /usr/bin/ln "$@"' > "$T/bin/ln"; chmod +x "$T/bin/ln"
PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ -d "$BD/$SD.path" ] && [ -z "$(ls -A "$BD/$SD.path")" ] && ok || bad "a link was put inside a directory that appeared at the owner record: $(ls -A "$BD/$SD.path" 2>&1)"
[ "$rc" != 0 ] && grep -q "ddd failed owner" "$LOG" && ok || bad "a directory at the owner record did not fail the run (rc $rc)"
rm -f "${T:?}/bin/ln"
# (F4) the list editor never writes through a predictable temp name: a symlink planted there is left alone, and a failed edit leaves no temp
printf '%s\n' 'import importlib.util, os, sys' 'os.getpid = lambda: 4242' \
  'if os.environ.get("DRV_FAIL_REPLACE"):' '    def _boom(*a, **k): raise OSError("boom")' '    os.replace = _boom' \
  's = importlib.util.spec_from_file_location("ual", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)' \
  'sys.exit(m.main(["x"] + sys.argv[2:]))' > "$T/drv.py"
rm -f "${LO:?}"; mkdir -p "$T/cfg"; printf 'precious\n' > "$T/plant.target"; ln -s "$T/plant.target" "$T/cfg/.unpushed-local-only.4242.tmp"
env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ddd" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/plant.target")" = precious ] && grep -q "ddd" "$LO" && ok || bad "the editor wrote through a planted symlink at its old temp name (rc $rc): $(cat "$T/plant.target")"
rm -f "${LO:?}"; DRV_FAIL_REPLACE=1 env_ python3 -I "$T/drv.py" "$PYLIB" add "$P/ddd" "by decision" jp >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ -z "$(find "$T/cfg" -name '.unpushed-local-only.*' ! -name '.unpushed-local-only.4242.tmp' ! -name '*.lock')" ] && ok || bad "a failed edit left its temp file (rc $rc): $(ls -A "$T/cfg")"
# --- review round 4 (xreview r3 on 61e4a95)
# (1) a foreign repository selection in the environment cannot change what is bundled
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/gd"; mk "$P/gother"; git -C "$P/gother" commit -q --allow-empty -m "other history"
printf '%s\tg\t2026-12-10\tjp\n' "$(realpath "$P/gd")" > "$LO"
GIT_DIR="$(realpath "$P/gother")/.git" GIT_WORK_TREE="$(realpath "$P/gother")" env_ bash "$B" > "$T/out" 2>&1; rc=$?
GD_HEAD=$(git -C "$P/gd" rev-parse HEAD); GO_HEAD=$(git -C "$P/gother" rev-parse HEAD)
BH=$(git bundle list-heads "$(bf "$P/gd" "$(day)")" 2>/dev/null)
[ "$rc" = 0 ] && printf '%s\n' "$BH" | grep -q "$GD_HEAD" && ! printf '%s\n' "$BH" | grep -q "$GO_HEAD" && ok || bad "a GIT_DIR in the environment changed what was bundled (rc $rc): $BH"
# (2) the end of the record stream is checked where it happens
{ rec "$HB" "$(stem32 "$HB")"; printf 'unterminated-path'; } > "$T/records"; : > "$LOG"
DREAMTEAM_BUNDLE_RECORDS="$T/records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "malformed" "$LOG" && ok || bad "a complete record then an unterminated path was accepted (rc $rc)"
printf 'no separators at all' > "$T/records"; : > "$LOG"
DREAMTEAM_BUNDLE_RECORDS="$T/records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "malformed" "$LOG" && ok || bad "a non-empty stream with no NULs passed and did nothing (rc $rc)"
{ rec "$HB" "$(stem32 "$HB")"; printf '%s\0%s\0%s' "$HB" "r" "no-remote"; } > "$T/records"; : > "$LOG"
DREAMTEAM_BUNDLE_RECORDS="$T/records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "malformed" "$LOG" && ok || bad "a record cut after its third field was accepted (rc $rc)"
: > "$T/records"; DREAMTEAM_BUNDLE_RECORDS="$T/records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" = 0 ] && ok || bad "an empty stream is not a failure (negative control; rc $rc)"
# (4) the size cap is a decimal number: 010 is ten, 08 is eight (bash arithmetic reads them as octal and as an error)
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/big"; head -c 7340032 /dev/urandom > "$P/big/blob.bin"; git -C "$P/big" add blob.bin; git -C "$P/big" commit -q -m blob
printf '%s\tb\t2026-12-10\tjp\n' "$(realpath "$P/big")" > "$LO"
DREAMTEAM_BUNDLE_MAX_MB=1000 env_ bash "$B" > "$T/out" 2>&1; sz=$(stat -c %s "$(bf "$P/big" "$(day)")" 2>/dev/null || echo 0)
[ "$sz" -gt 8388608 ] && [ "$sz" -lt 10485760 ] && ok || bad "positive control: the test bundle is $sz bytes, not between 8 and 10 MiB (octal 010 = 8 and decimal 10 cannot be told apart)"
rm -rf "${BD:?}"; mkdir "$BD"
DREAMTEAM_BUNDLE_MAX_MB=010 env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" = 0 ] && [ -f "$(bf "$P/big" "$(day)")" ] && ok || bad "a 9 MB-class bundle under a cap of 010 (ten) MB was not kept (rc $rc; BD: $(ls -A "$BD" | tr "\n" " "); LO: $(cat "$LO")): $(tail -c 300 "$T/out") / $(tail -2 "$LOG")"
rm -rf "${BD:?}"; mkdir "$BD"; DREAMTEAM_BUNDLE_MAX_MB=08 env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q "big held (size)" "$LOG" && ok || bad "a cap of 08 was an error or did not hold a 9 MB-class bundle (rc $rc): $(tail -2 "$LOG")"
rm -rf "${P:?}/big"
# --- review round 5 (xreview round 4 on b6995db; Part 2)
# (1) a hard-linked log or lock (an existing file with st_nlink above 1) is refused and the other name is never written
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/hl"; printf '%s\th\t2026-12-10\tjp\n' "$(realpath "$P/hl")" > "$LO"
: > "$T/victim.hl"; rm -f "${LOG:?}"; ln "$T/victim.hl" "$LOG"
bundle; rc=$?
[ "$rc" != 0 ] && [ ! -s "$T/victim.hl" ] && ok || bad "a hard-linked log was written through (rc $rc): $(cat "$T/victim.hl")"
rm -f "${LOG:?}"; LK="$T/state/dreamteam/unpushed-bundle.lock"; rm -f "${LK:?}"; ln "$T/victim.hl" "$LK"
bundle; rc=$?
[ "$rc" != 0 ] && [ -z "$(ls -A "$BD" | grep -v '^\.unpushed-bundle-tmp$')" ] && ok || bad "a hard-linked lock was accepted (rc $rc): $(ls -A "$BD")"
rm -f "${LK:?}"; bundle; [ "$?" = 0 ] && [ -s "$LOG" ] && ok || bad "negative control: a plain log and lock did not work"
# (2) the record input is opened explicitly: missing, unreadable and a directory are failed runs, an empty file is not
: > "$LOG"; DREAMTEAM_BUNDLE_RECORDS="$T/no-such-records" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "cannot open the record input" "$LOG" && ok || bad "a missing record input gave a green run (rc $rc)"
: > "$T/rec.unreadable"; chmod 000 "$T/rec.unreadable"; : > "$LOG"; DREAMTEAM_BUNDLE_RECORDS="$T/rec.unreadable" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "cannot open the record input" "$LOG" && ok || bad "an unreadable record input gave a green run (rc $rc)"
mkdir -p "$T/rec.dir"; : > "$LOG"; DREAMTEAM_BUNDLE_RECORDS="$T/rec.dir" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "cannot open the record input" "$LOG" && ok || bad "a directory as the record input gave a green run (rc $rc)"
: > "$T/rec.empty"; DREAMTEAM_BUNDLE_RECORDS="$T/rec.empty" env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" = 0 ] && ok || bad "negative control: an empty record input is not a failure (rc $rc)"
# (3) "no commits" only for a genuinely unborn repository; every other git failure fails the run
rm -rf "${BD:?}"; mkdir "$BD"; git init -q -b main "$P/unb"; mk "$P/chead"; mk "$P/mobj"; mk "$P/unrd"; mk "$P/good5"
printf 'garbage\n' > "$P/chead/.git/HEAD"                                                  # a corrupt HEAD
printf '%s\n' 1111111111111111111111111111111111111111 > "$P/mobj/.git/refs/heads/main"   # a ref naming an object that is not there
rm -f "${P:?}/mobj/.git/packed-refs"; chmod 000 "$P/unrd/.git/HEAD"                        # unreadable metadata
for r in unb chead mobj unrd good5; do printf '%s\t%s\t2026-12-10\tjp\n' "$(realpath "$P/$r")" "$r"; done > "$LO"
: > "$LOG"; bundle; rc=$?
[ "$rc" != 0 ] && ok || bad "a corrupt or unreadable repository did not fail the run (rc $rc)"
grep -q " unb skipped no commits" "$LOG" && ok || bad "a genuinely unborn repository is not skipped as no commits: $(cat "$LOG")"
for r in chead mobj unrd; do
  grep -q " $r failed repository unreadable" "$LOG" && ! grep -q " $r skipped" "$LOG" && ok || bad "$r: a git failure was not a failure (or was called no commits): $(grep " $r " "$LOG")"
done
[ -f "$(bf "$P/good5" "$(day)")" ] && ok || bad "the good repository was not bundled beside the broken ones"
chmod 600 "$P/unrd/.git/HEAD"
# (4) the repository is pinned: replaced between validation and use, it is not bundled (a stub git does the replacement deterministically)
printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >> "$SWAP_LOG"' 'do=0' \
  'case " $* " in *" rev-parse --verify "*) [ "$SWAP_ON" = verify ] && do=1 ;; *" bundle create "*) [ "$SWAP_ON" = create ] && do=1 ;; esac' \
  'if [ "$do" = 1 ] && [ ! -e "$SWAP_FLAG" ]; then' '  : > "$SWAP_FLAG"' \
  '  if [ "$SWAP_KIND" = link ]; then mv "$SWAP_REPO" "$SWAP_REPO.orig"; ln -s "$SWAP_OTHER" "$SWAP_REPO"' \
  '  elif [ "$SWAP_KIND" = selflink ]; then mv "$SWAP_REPO" "$SWAP_REPO.orig"; ln -s "$SWAP_REPO.orig" "$SWAP_REPO"' \
  '  else mv "$SWAP_REPO/.git" "$SWAP_REPO/.git.orig"; cp -a "$SWAP_OTHER/.git" "$SWAP_REPO/.git"; fi' 'fi' \
  "exec \"$REALGIT\" \"\$@\"" > "$T/bin/git"; chmod +x "$T/bin/git"
swap_case() {   # swap_case <on> <kind>: list repo sw, swap it for repo swo at the named call
  rm -rf "${BD:?}" "${P:?}/sw" "${P:?}/sw.orig" "${P:?}/swo" "${T:?}/swap.flag" "${T:?}/swap.log"; mkdir "$BD"; mk "$P/sw"; mk "$P/swo"; : > "$LOG"
  git -C "$P/swo" commit -q --allow-empty -m "the other repository"
  printf '%s\ts\t2026-12-10\tjp\n' "$(realpath "$P/sw")" > "$LO"
  SWAP_ON=$1 SWAP_KIND=$2 SWAP_REPO="$(realpath "$P/sw")" SWAP_OTHER="$(realpath "$P/swo")" SWAP_FLAG="$T/swap.flag" SWAP_LOG="$T/swap.log" \
    PATH="$T/bin:$PATH" env_ bash "$B" > "$T/out" 2>&1; rc=$?
}
swap_case verify link
[ "$rc" != 0 ] && grep -q "sw failed repository changed before bundling" "$LOG" && ok || bad "a repo replaced by a symlink after validation was not refused before bundling (rc $rc): $(tail -3 "$LOG")"
! grep -q "bundle create" "$T/swap.log" && [ -z "$(ls "$BD" | grep '\.bundle$')" ] && ok || bad "git bundle create ran (or a bundle exists) for a replaced repo: $(ls -A "$BD")"
swap_case create link
[ "$rc" != 0 ] && grep -q "sw failed repository changed during bundling" "$LOG" && [ -z "$(ls "$BD" | grep '\.bundle$')" ] && [ -z "$(ls -A "$BD/.unpushed-bundle-tmp")" ] && ok || bad "a repo replaced by a symlink during bundling got a bundle or left a temp (rc $rc): $(ls -A "$BD" "$BD/.unpushed-bundle-tmp")"
swap_case create selflink   # the path becomes a symlink to the very same repository (same .git identity): only the symlink/canonical-path check can see it
[ "$rc" != 0 ] && grep -q "sw failed repository changed during bundling" "$LOG" && [ -z "$(ls "$BD" | grep '\.bundle$')" ] && ok || bad "a repo path turned into a symlink to the same repository got a bundle (rc $rc): $(tail -3 "$LOG")"
swap_case create gitdir
[ "$rc" != 0 ] && grep -q "sw failed repository changed during bundling" "$LOG" && [ -z "$(ls "$BD" | grep '\.bundle$')" ] && ok || bad "a repo whose .git was replaced during bundling got a bundle (rc $rc): $(tail -3 "$LOG")"
rm -f "${T:?}/bin/git"
# negative control: the same flow with no swap bundles normally
rm -rf "${BD:?}"; mkdir "$BD"; bundle; [ "$?" = 0 ] && [ -f "$(bf "$P/sw" "$(day)")" ] && ok || bad "negative control: an unswapped repo was not bundled (rc $?)"
# --- review round 6 on PR 379 (xreview round 1; Sen 23:29 ruling B)
cut_after_header() {   # cut_after_header <bundle> <out>: the file cut a few bytes into its PACK payload (what `git bundle verify` and `list-heads` still accept)
  local off; off=$(grep -a -b -m1 -o '^PACK' "$1" | sed -n 1p | cut -d: -f1); head -c $((off + 16)) "$1" > "$2"
}
# (5) an invalid file (empty, truncated; future-dated) takes none of the two retention slots and cannot evict a good older bundle
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ret1"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret1")" > "$LO"
SR=$(st "$P/ret1"); bundle; cur=$(basename "$(bf "$P/ret1" "$(day)")"); cp "$BD/$cur" "$T/ret.good"; rm -f "${BD:?}/${cur:?}"
cp "$T/ret.good" "$BD/$SR-20200101.bundle"; cp "$T/ret.good" "$BD/$SR-20190101.bundle"      # a good older bundle, and a still older one (the one that may go)
: > "$BD/$SR-20990101.bundle"; cut_after_header "$T/ret.good" "$BD/$SR-20980101.bundle"      # a zero-byte and a truncated file, both future-dated
bundle; rc=$?
[ "$rc" = 0 ] && [ -e "$(bf "$P/ret1" "$(day)")" ] && [ -e "$BD/$SR-20200101.bundle" ] && ok || bad "an invalid newer file evicted the good older bundle or failed the run (rc $rc): $(ls "$BD" | tr '\n' ' ')"
[ ! -e "$BD/$SR-20190101.bundle" ] && ok || bad "negative control: a verified third bundle was not pruned: $(ls "$BD" | tr '\n' ' ')"
[ -e "$BD/$SR-20990101.bundle" ] && [ -e "$BD/$SR-20980101.bundle" ] && grep -q "invalid bundle left in place" "$LOG" && ok || bad "the invalid files were deleted or not logged: $(ls "$BD" | tr '\n' ' ') / $(tail -3 "$LOG")"
# the lib's bundle-ok verb: complete bundle yes; empty, cut off after the header, garbage no
python3 -I "$PYLIB" bundle-ok "$P/ret1" "$T/ret.good" && ok || bad "bundle-ok refused a good bundle"
for badb in "$BD/$SR-20990101.bundle" "$BD/$SR-20980101.bundle"; do python3 -I "$PYLIB" bundle-ok "$P/ret1" "$badb" && bad "bundle-ok accepted $(basename "$badb")" || ok; done
printf 'not a bundle at all\n' > "$T/ret.garbage"; python3 -I "$PYLIB" bundle-ok "$P/ret1" "$T/ret.garbage" && bad "bundle-ok accepted garbage" || ok
# the pack's trailing checksum is what catches a payload cut or damaged late (a cut near the header is already too short): drop the last bytes, flip a byte
head -c $(( $(stat -c %s "$T/ret.good") - 5 )) "$T/ret.good" > "$T/ret.cut5"; python3 -I "$PYLIB" bundle-ok "$P/ret1" "$T/ret.cut5" && bad "bundle-ok accepted a bundle missing its last 5 bytes" || ok
off=$(grep -a -b -m1 -o '^PACK' "$T/ret.good" | sed -n 1p | cut -d: -f1); { head -c $((off + 20)) "$T/ret.good"; printf 'X'; tail -c +$((off + 22)) "$T/ret.good"; } > "$T/ret.flip"
[ "$(stat -c %s "$T/ret.flip")" = "$(stat -c %s "$T/ret.good")" ] && ! cmp -s "$T/ret.flip" "$T/ret.good" && ok || bad "test setup: the flipped bundle must differ in content and not in size"
python3 -I "$PYLIB" bundle-ok "$P/ret1" "$T/ret.flip" && bad "bundle-ok accepted a bundle with a damaged payload byte" || ok
git -C "$P/ret1" bundle verify "$BD/$SR-20980101.bundle" >/dev/null 2>&1 && ok || bad "positive control: git bundle verify no longer accepts a bundle cut after its header (the premise of this fix)"
# (4) a BARE repository is bundled (it has no .git child to pin: the pin is the real git directory)
rm -rf "${BD:?}" "${P:?}/bare5.git"; mkdir "$BD"; mk "$P/src5"; git clone -q --bare "$P/src5" "$P/bare5.git"; printf '%s\tb\t2026-12-10\tjp\n' "$(realpath "$P/bare5.git")" > "$LO"
bundle; rc=$?
[ "$rc" = 0 ] && [ -f "$(bf "$P/bare5.git" "$(day)")" ] && git -C "$P/bare5.git" bundle verify "$(bf "$P/bare5.git" "$(day)")" >/dev/null 2>&1 && ok || bad "a bare repository was not bundled (rc $rc): $(tail -2 "$LOG")"
# --- round 2 on PR 379 (xreview round 2; Sen's recommendation A)
bundle_t() { env_ timeout 60 bash "$B" > "$T/out" 2>&1; }   # a run under an EXTERNAL timeout: a hang is rc 124
# (1) a FIFO, or a symlink to one (or to a regular file), named like a bundle never blocks the run and is invalid; a good older bundle survives
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ret4"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret4")" > "$LO"
S4=$(st "$P/ret4"); bundle; cur=$(basename "$(bf "$P/ret4" "$(day)")"); cp "$BD/$cur" "$T/ret4.good"; rm -f "${BD:?}/${cur:?}"
cp "$T/ret4.good" "$BD/$S4-20200101.bundle"; mkfifo "$BD/$S4-20990101.bundle"; mkfifo "$T/ff4.fifo"; ln -s "$T/ff4.fifo" "$BD/$S4-20980101.bundle"
ln -s "$T/ret4.good" "$BD/$S4-20970101.bundle"
bundle_t; rc=$?
[ "$rc" != 124 ] && ok || bad "the weekly run hung on a FIFO named like a bundle (rc 124)"
[ "$rc" = 0 ] && [ -e "$(bf "$P/ret4" "$(day)")" ] && [ -e "$BD/$S4-20200101.bundle" ] && ok || bad "a FIFO / symlink named like a bundle failed the run or evicted the good older bundle (rc $rc): $(ls "$BD" | tr '\n' ' ')"
[ -p "$BD/$S4-20990101.bundle" ] && [ -L "$BD/$S4-20980101.bundle" ] && [ -L "$BD/$S4-20970101.bundle" ] && ok || bad "a FIFO or a symlink was removed or replaced"
for badb in "$BD/$S4-20990101.bundle" "$BD/$S4-20980101.bundle" "$BD/$S4-20970101.bundle"; do
  timeout 5 python3 -I "$PYLIB" bundle-ok "$P/ret4" "$badb"; rc=$?
  [ "$rc" = 1 ] && ok || bad "bundle-ok on $(basename "$badb") (a FIFO or a symlink): rc $rc, want 1 (124 is a hang)"
done
timeout 5 python3 -I "$PYLIB" bundle-ok "$P/ret4" "$T/ret4.good" && ok || bad "negative control: a valid regular bundle was refused"
# (3) the invalid files are BOUNDED: at most 3 stay; the oldest beyond that MOVE (never deleted) into invalid/ under collision-safe names;
# the verified bundles and their two slots are never touched; a second run changes nothing
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ret5"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret5")" > "$LO"
S5=$(st "$P/ret5"); bundle; cur=$(basename "$(bf "$P/ret5" "$(day)")"); cp "$BD/$cur" "$T/ret5.good"; rm -f "${BD:?}/${cur:?}"
cp "$T/ret5.good" "$BD/$S5-20200101.bundle"
for d in 20990101 20990102 20990103 20990104 20990105 20990106; do : > "$BD/$S5-$d.bundle"; done
mkdir -m 700 "$BD/invalid"; : > "$BD/invalid/$S5-20990101.bundle"        # a name that is already taken in invalid/
bundle; rc=$?
top=$(find "$BD" -maxdepth 1 -type f -name "$S5-*.bundle" -size 0 | wc -l); moved=$(find "$BD/invalid" -type f | wc -l)
[ "$rc" = 0 ] && [ "$top" = 3 ] && [ "$moved" = 4 ] && ok || bad "the bound of 3 invalid files did not hold (rc $rc): $top beside, $moved in invalid/: $(ls "$BD" "$BD/invalid" | tr '\n' ' ')"
[ -e "$BD/$S5-20990106.bundle" ] && [ -e "$BD/$S5-20990105.bundle" ] && [ -e "$BD/$S5-20990104.bundle" ] && [ ! -e "$BD/$S5-20990103.bundle" ] && [ -e "$BD/invalid/$S5-20990103.bundle" ] && [ -e "$BD/invalid/$S5-20990101.bundle.1" ] && ok || bad "the wrong invalid files moved, or a name collided: $(ls "$BD" "$BD/invalid" | tr '\n' ' ')"
cmp -s "$BD/$S5-20200101.bundle" "$T/ret5.good" && [ -e "$(bf "$P/ret5" "$(day)")" ] && ok || bad "a verified bundle was touched"
grep -q "invalid bundle moved to invalid/" "$LOG" && ok || bad "the move was not logged: $(tail -4 "$LOG")"
before=$(ls -R "$BD" | md5sum); bundle; after=$(ls -R "$BD" | md5sum); [ "$before" = "$after" ] && ok || bad "a second run changed the directory (not idempotent)"
# invalid/ as a symlink (not ours to fill): nothing moves, and the run FAILS (issue 377: the bound of 3 is not kept), saying so
rm -rf "${BD:?}" "${T:?}/elsewhere6"; mkdir "$BD" "$T/elsewhere6"; mk "$P/ret6"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret6")" > "$LO"
S6=$(st "$P/ret6"); bundle; ln -s "$T/elsewhere6" "$BD/invalid"
for d in 20990101 20990102 20990103 20990104 20990105; do : > "$BD/$S6-$d.bundle"; done
bundle; rc=$?
[ "$rc" = 1 ] && [ -z "$(ls -A "$T/elsewhere6")" ] && [ "$(find "$BD" -maxdepth 1 -type f -name "$S6-*.bundle" -size 0 | wc -l)" = 5 ] && grep -q "failed invalid bundle could not be moved to invalid/" "$LOG" && ok || bad "invalid/ as a symlink was followed, or the run did not fail when the bound could not be kept (rc $rc): $(ls -A "$T/elsewhere6")"
# --- round 3 on PR 379 (xreview round 3; Sen 08:33: findings 1 and 3)
# (1) a verifier that TIMES OUT is no verdict: the existing good bundles stay where they are, are not moved, not called invalid; the run FAILS naming them
mkdir -p "$T/gstub3"; printf '%s\n' '#!/bin/sh' 'case " $* " in *" bundle verify "*) case "$*" in *.unpushed-bundle-tmp*) ;; *) sleep 5 ;; esac ;; esac' "exec \"$REALGIT\" \"\$@\"" > "$T/gstub3/git"; chmod +x "$T/gstub3/git"
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ret7"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret7")" > "$LO"
S7=$(st "$P/ret7"); bundle; cur=$(basename "$(bf "$P/ret7" "$(day)")"); cp "$BD/$cur" "$T/ret7.good"; rm -f "${BD:?}/${cur:?}"
for d in 20200101 20190101 20180101 20170101; do cp "$T/ret7.good" "$BD/$S7-$d.bundle"; done
: > "$LOG"; PATH="$T/gstub3:$PATH" DREAMTEAM_GIT_TIMEOUT=1 env_ timeout 120 bash "$B" > "$T/out" 2>&1; rc=$?
[ "$rc" != 0 ] && [ "$rc" != 124 ] && ok || bad "a verifier that timed out on existing bundles did not fail the run loudly (rc $rc)"
n=0; for d in 20200101 20190101 20180101 20170101; do cmp -s "$BD/$S7-$d.bundle" "$T/ret7.good" && n=$((n+1)); done
[ "$n" = 4 ] && [ ! -e "$BD/invalid" ] && ok || bad "an unmeasured good bundle was moved, deleted or changed ($n of 4 intact): $(ls -A "$BD" | tr '\n' ' ')"
[ -e "$(bf "$P/ret7" "$(day)")" ] && grep -q "could not be verified" "$LOG" && grep -q "$S7-20200101.bundle" "$LOG" && ! grep -q "invalid bundle" "$LOG" && ok || bad "the unmeasured files were not named, or were logged as invalid: $(tail -5 "$LOG")"
python3 -I "$PYLIB" bundle-ok "$P/ret7" "$BD/$S7-20200101.bundle"; [ "$?" = 0 ] && ok || bad "negative control: without the failing verifier the good bundle is not accepted"
PATH="$T/gstub3:$PATH" DREAMTEAM_GIT_TIMEOUT=1 python3 -I "$PYLIB" bundle-ok "$P/ret7" "$BD/$S7-20200101.bundle"; [ "$?" = 2 ] && ok || bad "bundle-ok on a timed-out verification must answer 2 (could not be measured), not 0 or 1"
bundle; [ "$?" = 0 ] && ok || bad "negative control: the run without the failing verifier did not succeed"
# (3) an EXISTING invalid/ is made private first: 0755 and 0777 become 0700 (read back) before anything moves
for mode in 755 777; do
  rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ret8"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret8")" > "$LO"
  S8=$(st "$P/ret8"); bundle; for d in 20990101 20990102 20990103 20990104 20990105 20990106; do : > "$BD/$S8-$d.bundle"; done
  mkdir "$BD/invalid"; chmod "$mode" "$BD/invalid"; bundle; rc=$?
  [ "$rc" = 0 ] && [ "$(stat -c %a "$BD/invalid")" = 700 ] && [ "$(find "$BD/invalid" -type f | wc -l)" = 3 ] && [ "$(find "$BD" -maxdepth 1 -type f -name "$S8-*.bundle" -size 0 | wc -l)" = 3 ] && ok || bad "an existing invalid/ of mode $mode was not made 0700 before the move (rc $rc, mode $(stat -c %a "$BD/invalid")): $(ls "$BD" "$BD/invalid" | tr '\n' ' ')"
done
# --- round 4 on PR 379 (xreview round 4: Sen's fix A carried through: an unmeasured PAYLOAD is no verdict either)
printf '%s\n' 'import importlib.util, os, sys, errno' 's = importlib.util.spec_from_file_location("ual", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)' \
  'if os.environ.get("DRV_READ_EIO"):' '    def _fd(*a, **k): raise OSError(errno.EIO, "injected read error")' '    m.os.fdopen = _fd' 'if os.environ.get("DRV_CRASH"):' '    def _boom(*a, **k): raise RuntimeError("injected crash")' '    m.bundle_state = _boom' 'sys.exit(m.main(["x"] + sys.argv[2:]))' > "$T/drv9.py"
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/ret9"; printf '%s\tr\t2026-12-10\tjp\n' "$(realpath "$P/ret9")" > "$LO"
S9=$(st "$P/ret9"); bundle; cur=$(basename "$(bf "$P/ret9" "$(day)")"); cp "$BD/$cur" "$T/ret9.good"; rm -f "${BD:?}/${cur:?}"
# an OSError while READING a valid bundle (EIO, injected into the payload reader) is exit 2, never 1; without the injection the same file is 0
DRV_READ_EIO=1 python3 -I "$T/drv9.py" "$PYLIB" bundle-ok "$P/ret9" "$T/ret9.good"; [ "$?" = 2 ] && ok || bad "an EIO while reading a valid bundle was not 'could not be measured' (exit 2)"
python3 -I "$T/drv9.py" "$PYLIB" bundle-ok "$P/ret9" "$T/ret9.good"; [ "$?" = 0 ] && ok || bad "negative control: the same valid bundle without the injected read error is not accepted"
DRV_CRASH=1 python3 -I "$T/drv9.py" "$PYLIB" bundle-ok "$P/ret9" "$T/ret9.good" 2>/dev/null; [ "$?" = 2 ] && ok || bad "a crash inside bundle-ok was not 'could not be measured' (exit 2): a traceback must not read as invalid (exit 1)"
if [ "$(id -u)" != 0 ]; then
  # a real EACCES: four valid older bundles that cannot be read. No verdict: none moves, none is deleted, none is called invalid, the run FAILS naming them
  for d in 20200101 20190101 20180101 20170101; do cp "$T/ret9.good" "$BD/$S9-$d.bundle"; chmod 000 "$BD/$S9-$d.bundle"; done
  python3 -I "$PYLIB" bundle-ok "$P/ret9" "$BD/$S9-20200101.bundle"; [ "$?" = 2 ] && ok || bad "an unreadable (EACCES) valid bundle was not 'could not be measured' (exit 2)"
  : > "$LOG"; bundle; rc=$?
  for d in 20200101 20190101 20180101 20170101; do chmod 600 "$BD/$S9-$d.bundle"; done
  n=0; for d in 20200101 20190101 20180101 20170101; do cmp -s "$BD/$S9-$d.bundle" "$T/ret9.good" && n=$((n+1)); done
  [ "$rc" != 0 ] && [ "$n" = 4 ] && [ ! -e "$BD/invalid" ] && grep -q "could not be verified" "$LOG" && ! grep -q "invalid bundle" "$LOG" && ok || bad "unreadable valid bundles were moved, deleted, called invalid, or the run succeeded (rc $rc, $n of 4 intact): $(tail -5 "$LOG")"
  bundle; [ "$?" = 0 ] && ok || bad "negative control: once readable again the same directory is a successful run"
fi
# the refused FILE TYPES stay invalid (decided by lstat/fstat, not by an errno): a FIFO and a symlink answer 1
mkfifo "$T/neg9.fifo"; timeout 5 python3 -I "$PYLIB" bundle-ok "$P/ret9" "$T/neg9.fifo"; [ "$?" = 1 ] && ok || bad "a FIFO is no longer invalid (exit 1)"
ln -sf "$T/ret9.good" "$T/neg9.link"; timeout 5 python3 -I "$PYLIB" bundle-ok "$P/ret9" "$T/neg9.link"; [ "$?" = 1 ] && ok || bad "a symlink is no longer invalid (exit 1)"
# Sen's rule: every deleting command on a variable path in these scripts, tests and probes is written ${VAR:?}
RG="$ROOT/tests/lib/rm_guard_check.py"; SR="${CLAUDE_PLUGIN_ROOT:-$ROOT}"
printf '%s\n' 'rm -f -- "$bad"' > "$T/rg.pos"; python3 -I "$RG" "$T/rg.pos" >/dev/null 2>&1; [ "$?" = 1 ] && ok || bad "positive control: the rm guard check cannot see an unguarded rm"
printf '%s\n' 'rm -f -- "${good:?}/${x:?}"; mkdir "$y"' 'mv -T -f -- "${a:?}" "${b:?}"' 'rm -f "${G:?}/$(date)"' > "$T/rg.neg"; python3 -I "$RG" "$T/rg.neg" >/dev/null 2>&1; [ "$?" = 0 ] && ok || bad "negative control: the rm guard check flagged guarded lines"
out=$(python3 -I "$RG" "$SR/scripts/unpushed-bundle.sh" "$SR/scripts/unpushed-commits-check.sh" "$ROOT/tests/test-unpushed-bundle.sh" "$ROOT/tests/test-unpushed-commits.sh" "$ROOT/tests/perturb-unpushed-allowlist.sh" "$ROOT/tests/probe-unpushed-bundle-unit.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && ok || bad "an unguarded deleting line: $out"
# --- issue 377
# F11: the bundle dir may not be, or lie inside, a root (the inspected, synced trees): 22, nothing created; also when spelled through a symlink
for bd_ in "$P/bundles-in-root" "$V" ; do
  rm -rf "${P:?}/bundles-in-root"; DREAMTEAM_BUNDLE_DIR="$bd_" DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" XDG_STATE_HOME="$T/state" DREAMTEAM_NOW="$NOW" HOME="$T" bash "$B" > "$T/f11.out" 2>&1; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$P/bundles-in-root" ] && grep -q "lies inside a root" "$T/f11.out" && ok || bad "F11: a bundle dir inside a root ($bd_) was used (rc $rc): $(cat "$T/f11.out")"
done
ln -sfn "$P" "$T/plink"
DREAMTEAM_BUNDLE_DIR="$T/plink/viaalias" DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$LO" XDG_STATE_HOME="$T/state" DREAMTEAM_NOW="$NOW" HOME="$T" bash "$B" > "$T/f11.out" 2>&1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$P/viaalias" ] && ok || bad "F11: a bundle dir spelled through a symlink into a root was used (rc $rc): $(cat "$T/f11.out")"
rm -f "${T:?}/plink"
# no-bundle: listed, never bundled, never held, no owner record; the run succeeds
rm -rf "${BD:?}"; mkdir "$BD"; mk "$P/nbx"; printf '%s\tshallow upstream clone\t2026-12-10\tjp\tno-bundle\n' "$(realpath "$P/nbx")" > "$LO"
bundle; rc=$?
[ "$rc" = 0 ] && [ "$(files "$P/nbx")" = 0 ] && [ ! -e "$BD/$(st "$P/nbx").path" ] && grep -q "nbx skipped no-bundle by decision" "$LOG" && ! grep -q "$(st "$P/nbx")" "$T/state/dreamteam/unpushed-bundle.held" && ok || bad "no-bundle: the repo was bundled, held or recorded (rc $rc): $(ls "$BD") / $(tail -2 "$LOG")"

# --- units
if command -v systemd-analyze >/dev/null 2>&1; then
  d="$T/units"; mkdir "$d"; cp "$ROOT/systemd/dreamteam-unpushed-bundle.service" "$ROOT/systemd/dreamteam-unpushed-bundle.timer" "$d/"
  out=$(SYSTEMD_UNIT_PATH="$d:" systemd-analyze --user verify "$d/dreamteam-unpushed-bundle.timer" 2>&1); rc=$?
  [ "$rc" = 0 ] && ! printf '%s\n' "$out" | grep -q 'unpushed-bundle' && ok || bad "units: rc=$rc ${out:0:160}"
  sed -i 's/^OnCalendar=.*/OnCalendar=not a time/' "$d/dreamteam-unpushed-bundle.timer"
  out=$(SYSTEMD_UNIT_PATH="$d:" systemd-analyze --user verify "$d/dreamteam-unpushed-bundle.timer" 2>&1); rc=$?
  { [ "$rc" != 0 ] || printf '%s\n' "$out" | grep -q 'unpushed-bundle'; } && ok || bad "verify accepted a broken timer (control)"
fi
u="$ROOT/systemd/dreamteam-unpushed-bundle"
grep -q '^OnCalendar=Sun \*-\*-\* 04:30' "$u.timer" 2>/dev/null && grep -q '^Persistent=true' "$u.timer" 2>/dev/null && ok || bad "timer is not weekly Sun 04:30 persistent"
grep -q "^IOSchedulingClass=idle" "$u.service" && grep -q "^Nice=15" "$u.service" && grep -q "^TimeoutStartSec=45min" "$u.service" && grep -q "^Type=oneshot" "$u.service" && ok || bad "service scheduling: idle I/O, Nice 15, 45 min, oneshot"
sb=1; for d in NoNewPrivileges=yes RestrictAddressFamilies=AF_UNIX SystemCallFilter=@system-service RestrictNamespaces=yes LockPersonality=yes RestrictRealtime=yes RestrictSUIDSGID=yes UMask=0077; do grep -qx "$d" "$u.service" || { sb=0; bad "the service does not set $d"; }; done; [ "$sb" = 1 ] && ok
# a user unit on a host with no mount namespace ignores these silently: the service must not claim them (see its comment and tests/probe-unpushed-bundle-unit.sh)
! grep -qE "^(ProtectSystem|PrivateTmp|ReadWritePaths|InaccessiblePaths)=" "$u.service" && ok || bad "the service lists a filesystem directive that a user unit here silently ignores"

echo "unpushed-bundle: $pass passed, $fail failed"
[ "$fail" = 0 ]
