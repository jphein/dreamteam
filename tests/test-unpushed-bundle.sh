#!/usr/bin/env bash
# The local-only allowlist helper (scripts/unpushed-local-only.sh) and the weekly git-bundle run
# (scripts/unpushed-bundle.sh), issue 372. Real git on throwaway repos; every path goes through the seams.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H="${UNPUSHED_HELPER:-$ROOT/scripts/unpushed-local-only.sh}"
B="${UNPUSHED_BUNDLE:-$ROOT/scripts/unpushed-bundle.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/unpushed-bundle.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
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
bundle() { env_ bash "$B" > "$T/out" 2>&1; }
mk() { git init -q -b main "$1"; git -C "$1" commit -q --allow-empty -m first; }
files() { ls "$BD" 2>/dev/null | grep -c "^$1-[0-9]\{8\}\.bundle$"; }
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
# two (here eight) concurrent edits all land
for i in 1 2 3 4 5 6 7 8; do mk "$P/c$i"; done
for i in 1 2 3 4 5 6 7 8; do helper add "$P/c$i" "concurrent $i" jp >/dev/null 2>&1 & done; wait
n=$(helper list | grep -c $'\tconcurrent '); [ "$n" = 8 ] && ok || bad "concurrent adds: $n of 8 landed"
for i in 1 2 3 4 5 6 7 8; do helper remove "$P/c$i" >/dev/null 2>&1 & done; wait
[ "$(helper list | grep -c $'\tconcurrent ')" = 0 ] && ok || bad "concurrent removes left lines"

# --- the bundle run
printf '%s\tletters\t2026-12-10\tjp\n%s\tfork\t2026-12-10\tjp\tahead\n' "$(realpath "$P/r1")" "$(realpath "$V/r3")" > "$LO"
bundle; rc=$?
[ "$rc" = 0 ] && ok || bad "bundle rc $rc: $(cat "$T/out")"
D0=$(day)
[ -f "$BD/r1-$D0.bundle" ] && [ -f "$BD/r3-$D0.bundle" ] && ok || bad "bundles missing (every listed repo, either kind): $(ls "$BD" 2>&1)"
git -C "$P/r1" bundle verify "$BD/r1-$D0.bundle" >/dev/null 2>&1 && ok || bad "the bundle does not verify"
sz=$(stat -c %s "$BD/r1-$D0.bundle"); grep -q "r1 .*$sz" "$LOG" && ok || bad "log has no size line for r1: $(cat "$LOG" 2>&1)"
ls "$BD" | grep -q '\.tmp\|^\.' && bad "a temp file was left behind" || ok
cp "$BD/r1-$D0.bundle" "$T/first.bundle"
# a repo with a new commit: the next bundle differs and verifies
git -C "$P/r1" commit -q --allow-empty -m second; NOW=$((NOW + DAY)); D1=$(day); bundle
[ -f "$BD/r1-$D1.bundle" ] && ! cmp -s "$T/first.bundle" "$BD/r1-$D1.bundle" && ok || bad "the new bundle is missing or equals the last"
git -C "$P/r1" bundle verify "$BD/r1-$D1.bundle" >/dev/null 2>&1 && ok || bad "the new bundle does not verify"
# keep two: only that repo's own older bundles go, a foreign file stays
: > "$BD/r1-notes.txt"; : > "$BD/r1-2020.bundle"; : > "$BD/other-20200101.bundle"; : > "$BD/r11-20200101.bundle"
NOW=$((NOW + DAY)); D2=$(day); bundle
[ "$(files r1)" = 2 ] && [ ! -e "$BD/r1-$D0.bundle" ] && [ -e "$BD/r1-$D1.bundle" ] && [ -e "$BD/r1-$D2.bundle" ] && ok || bad "keep-two: $(ls "$BD")"
[ -e "$BD/r1-notes.txt" ] && [ -e "$BD/r1-2020.bundle" ] && [ -e "$BD/other-20200101.bundle" ] && [ -e "$BD/r11-20200101.bundle" ] && ok || bad "a foreign file was touched: $(ls "$BD")"
[ "$(files r3)" = 2 ] && ok || bad "r3 keep-two: $(ls "$BD")"
# over the cap: not kept, named, not a failure; the older bundles stay
git -C "$P/r1" commit -q --allow-empty -m third; NOW=$((NOW + DAY)); D3=$(day)
DREAMTEAM_BUNDLE_MAX_MB=0 env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ ! -e "$BD/r1-$D3.bundle" ] && ok || bad "an over-cap bundle was kept"
grep -q "r1 held (size)" "$LOG" && ok || bad "an over-cap repo is not named in the log: $(tail -3 "$LOG")"
[ "$rc" = 0 ] && ok || bad "held is not a failure (rc $rc)"
grep -qx r1 "$T/state/dreamteam/unpushed-bundle.held" && ok || bad "no held file: $(cat "$T/state/dreamteam/unpushed-bundle.held" 2>&1)"
[ "$(files r1)" = 2 ] && ok || bad "a held run pruned bundles: $(ls "$BD")"
bundle; [ ! -s "$T/state/dreamteam/unpushed-bundle.held" ] && ok || bad "the held file was not cleared by a run that fits"
# the cap at a real size: 1 MB holds a 2 MB (incompressible) history and keeps a small one; the default 200 MB keeps both
mk "$P/big"; head -c 2200000 /dev/urandom > "$P/big/blob"; git -C "$P/big" add blob; git -C "$P/big" commit -q -m blob
printf '%s\tbig\t2026-12-10\tjp\n' "$(realpath "$P/big")" >> "$LO"
NOW=$((NOW + DAY)); DB=$(day)
DREAMTEAM_BUNDLE_MAX_MB=1 env_ bash "$B" > "$T/out" 2>&1; rc=$?
[ ! -e "$BD/big-$DB.bundle" ] && grep -q "big held (size)" "$LOG" && grep -qx big "$T/state/dreamteam/unpushed-bundle.held" && ok || bad "a 2 MB bundle was not held at a 1 MB cap: $(ls "$BD")"
[ -e "$BD/r3-$DB.bundle" ] && [ "$rc" = 0 ] && ok || bad "a small bundle was held at 1 MB (rc $rc)"
bundle; [ -e "$BD/big-$DB.bundle" ] && ok || bad "the 2 MB bundle was not kept at the default cap"
helper remove "$P/big" >/dev/null 2>&1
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
[ ! -e "$BD/r1-$D4.bundle" ] && ok || bad "the unverified bundle was kept"
grep -q "r1 failed" "$LOG" && ok || bad "failure not logged: $(tail -3 "$LOG")"
# a held lock: 75
( exec 8>> "$T/state/dreamteam/unpushed-bundle.lock"; flock -n 8; bundle; [ "$?" = 75 ] ) && ok || bad "overlapping runs were not stopped with 75"
# an entry the helper would refuse is not bundled; a repo with no commit is skipped; no list is not an error
mk "$P/r4"; git init -q -b main "$P/empty"
printf '%s\tx\tnot-a-date\tjp\n%s\tno commits\t2026-12-10\tjp\n' "$(realpath "$P/r4")" "$(realpath "$P/empty")" > "$LO"
bundle; rc=$?; [ "$rc" = 0 ] && [ "$(files r4)" = 0 ] && [ "$(files empty)" = 0 ] && ok || bad "refused/empty entries: rc $rc $(cat "$T/out")"
rm -f "$LO"; bundle; [ "$?" = 0 ] && ok || bad "a missing list was an error"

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
grep -q '^IOSchedulingClass=idle' "$u.service" 2>/dev/null && grep -q '^Nice=15' "$u.service" 2>/dev/null && grep -q '^TimeoutStartSec=45min' "$u.service" 2>/dev/null && grep -q '^Type=oneshot' "$u.service" 2>/dev/null && ok || bad "service hardening"

echo "unpushed-bundle: $pass passed, $fail failed"
[ "$fail" = 0 ]
