#!/usr/bin/env bash
# dreamteam tests — scripts/fleet-mount.sh scratch-ignore / scratch-check (Flow row 1777a3e4): a project's scratch
# that is a symlink into the fleet share reaches this host over NFS ONLY, so Syncthing must ignore it here.
# Covers: scratch-ignore appends `/<p>/scratch` for every ~/Projects/<p>/scratch symlink whose target is under the
# mount point, once (idempotent: a second run changes nothing, a line already there is not repeated, with or
# without the (?d) prefix); a scratch that is a plain dir, or a symlink elsewhere, gets no line; the target is read
# with readlink and never resolved (the share is never touched); a .stignore that is a symlink, or a project name
# with other characters, is refused; a missing .stignore is created; root is refused. scratch-check: ok when every
# such scratch has its line, fail naming each one that has not, ok "none" with no such scratch, and the CHECK line
# is published by the shared writer. install runs scratch-ignore as the invoking user (stub runner). Usage stays 2.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/scripts/fleet-mount.sh"
TMP="$(mktemp -d)"; trap 'rm -rf -- "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
MP="$TMP/share/fleet"   # the mount point as the script sees it (never mounted here)
mkdir -p "$TMP/bin" "$TMP/checks"
export FLEET_SHARE_MOUNTPOINT="$MP" FLEET_MOUNT_SKIP_ROOT=1 DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=hostx
fresh() {   # a projects dir: a, b symlinked into the share; c a plain dir; d a symlink elsewhere
  P="$TMP/$1"; rm -rf "$P"; mkdir -p "$P/a" "$P/b" "$P/c/scratch" "$P/d" "$P/e"
  ln -s "$MP/scratch/a" "$P/a/scratch"; ln -s "$MP/scratch/b" "$P/b/scratch"; ln -s "/elsewhere/d" "$P/d/scratch"
  printf '// existing\n(?d)tmp\n' > "$P/.stignore"
}
run() { FLEET_MOUNT_PROJECTS="$P" bash "$S" "$@"; }
lines() { grep -cxF -- "$1" "$P/.stignore"; }

# 1. adds exactly the two share-backed lines
fresh one; out=$(run scratch-ignore 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(lines /a/scratch)" = 1 ] && [ "$(lines /b/scratch)" = 1 ] && ! grep -q '/c/scratch\|/d/scratch\|/e/scratch' "$P/.stignore" \
  && grep -qx '(?d)tmp' "$P/.stignore" && ok "scratch-ignore: one line per share-backed scratch, nothing else, old lines kept" \
  || bad "add: rc=$rc out=[$out] file=[$(cat "$P/.stignore")]"
# 2. idempotent
h1=$(sha256sum < "$P/.stignore"); out=$(run scratch-ignore 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(sha256sum < "$P/.stignore")" = "$h1" ] && ok "scratch-ignore twice: the file is unchanged" || bad "idempotent: rc=$rc [$out]"
# 3. a line already there (also with (?d)) is not repeated
fresh two; printf '/a/scratch\n(?d)/b/scratch\n' >> "$P/.stignore"; h1=$(sha256sum < "$P/.stignore")
out=$(run scratch-ignore 2>&1)
[ "$(sha256sum < "$P/.stignore")" = "$h1" ] && ok "lines already present (plain or (?d)) are not repeated" || bad "present: [$(cat "$P/.stignore")]"
# 3b. a .stignore whose last line has no newline: the old line stays whole, the new one is its own line
fresh twob; printf '// existing\n(?d)tmp' > "$P/.stignore"; run scratch-ignore >/dev/null 2>&1
grep -qx '(?d)tmp' "$P/.stignore" && [ "$(lines /a/scratch)" = 1 ] && ok "no final newline: the last old line is not glued to a new one" \
  || bad "no newline: [$(cat "$P/.stignore")]"
# 4. the share is never resolved: a target under the mount point that does not exist still gets its line
fresh three; [ ! -e "$MP" ] && run scratch-ignore >/dev/null 2>&1 && [ "$(lines /a/scratch)" = 1 ] && [ ! -e "$MP" ] \
  && ok "the target is read, never resolved (the mount point is not touched)" || bad "resolve"
# 5. a symlinked .stignore is refused, its target untouched
fresh four; printf 'x\n' > "$TMP/elsewhere.stignore"; rm -f "$P/.stignore"; ln -s "$TMP/elsewhere.stignore" "$P/.stignore"
out=$(run scratch-ignore 2>&1); rc=$?
[ "$rc" = 3 ] && [ "$(cat "$TMP/elsewhere.stignore")" = x ] && ok "a symlinked .stignore is refused (3), its target untouched" || bad "symlink: rc=$rc [$out]"
# 6. a project name with other characters gets no line and is named
fresh five; mkdir -p "$P/we ird"; ln -s "$MP/scratch/weird" "$P/we ird/scratch"
out=$(run scratch-ignore 2>&1); rc=$?
! grep -q 'we ird' "$P/.stignore" && grep -q 'we ird' <<<"$out" && [ "$(lines /a/scratch)" = 1 ] \
  && ok "a project name outside [A-Za-z0-9._-] gets no line and is named" || bad "weird: rc=$rc [$out]"
# 7. no .stignore yet: created
fresh six; rm -f "$P/.stignore"; run scratch-ignore >/dev/null 2>&1
[ -f "$P/.stignore" ] && [ "$(lines /a/scratch)" = 1 ] && ok "a missing .stignore is created" || bad "create"
# 8. root is refused (the file is the user's)
fresh seven; out=$(FLEET_MOUNT_SKIP_ROOT=0 FLEET_MOUNT_UID=0 FLEET_MOUNT_PROJECTS="$P" bash "$S" scratch-ignore 2>&1); rc=$?
[ "$rc" = 2 ] && ! grep -q '/a/scratch' "$P/.stignore" && ok "scratch-ignore as root is refused (2)" || bad "root: rc=$rc [$out]"

# 9. scratch-check: fail naming the missing ones, then ok after scratch-ignore
fresh eight; out=$(run scratch-check 2>&1); rc=$?
L=$(cat "$TMP/checks/scratch-ignore-hostx.line" 2>/dev/null)
[ "$rc" = 1 ] && grep -q 'CHECK scratch-ignore-hostx fail' <<<"$L" && grep -q '/a/scratch' <<<"$L" && grep -q '/b/scratch' <<<"$L" \
  && ! grep -q '/c/scratch' <<<"$L" && ok "scratch-check: fail naming every share-backed scratch without its line" || bad "check fail: rc=$rc [$out] [$L]"
run scratch-ignore >/dev/null 2>&1; out=$(run scratch-check 2>&1); rc=$?
L=$(cat "$TMP/checks/scratch-ignore-hostx.line" 2>/dev/null)
[ "$rc" = 0 ] && grep -q 'CHECK scratch-ignore-hostx ok' <<<"$L" && grep -q '2 ' <<<"$L" && ok "scratch-check: ok once every line is there" || bad "check ok: rc=$rc [$L]"
# 9b. only one missing: named alone
sed -i '\#^/b/scratch$#d' "$P/.stignore"; run scratch-check >/dev/null 2>&1
L=$(cat "$TMP/checks/scratch-ignore-hostx.line" 2>/dev/null)
grep -q ' fail ' <<<"$L" && grep -q '/b/scratch' <<<"$L" && ! grep -q '/a/scratch' <<<"$L" && ok "scratch-check names only the missing one" || bad "one missing: [$L]"
# 10. no share-backed scratch: ok, none
P="$TMP/nine"; rm -rf "$P"; mkdir -p "$P/c/scratch"; out=$(run scratch-check 2>&1); rc=$?
L=$(cat "$TMP/checks/scratch-ignore-hostx.line" 2>/dev/null)
[ "$rc" = 0 ] && grep -q ' ok ' <<<"$L" && grep -qi 'no scratch' <<<"$L" && ok "scratch-check with no share-backed scratch: ok, says none" || bad "none: rc=$rc [$L]"

# 11. install runs scratch-ignore as the invoking user (stub runner records the call)
R="$TMP/root"; mkdir -p "$R/usr/sbin"; printf '#!/bin/sh\n' > "$R/usr/sbin/mount.nfs4"; chmod +x "$R/usr/sbin/mount.nfs4"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/sc"; chmod +x "$TMP/bin/sc"
printf '#!/bin/sh\necho "$*" >> %s/asuser.log\n' "$TMP" > "$TMP/bin/asuser"; chmod +x "$TMP/bin/asuser"
fresh ten
out=$(FLEET_MOUNT_ROOT="$R" FLEET_MOUNT_SYSTEMCTL="$TMP/bin/sc" FLEET_MOUNT_ESCAPE=systemd-escape SUDO_USER=someone \
  FLEET_MOUNT_USER_HOME="$TMP/uh" FLEET_MOUNT_AS_USER="$TMP/bin/asuser" FLEET_MOUNT_PROJECTS="$P" bash "$S" install 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q 'someone .*scratch-ignore' "$TMP/asuser.log" 2>/dev/null \
  && grep -qF "FLEET_MOUNT_SCRATCH_LOCK=$TMP/uh/.cache/fleet-mount-scratch.lock" "$TMP/asuser.log" && grep -qF "FLEET_MOUNT_TMPDIR=$TMP/uh/.cache" "$TMP/asuser.log" \
  && ok "install runs scratch-ignore as the invoking user, lock and temp under that user's home" \
  || bad "install: rc=$rc [$out] log=[$(cat "$TMP/asuser.log" 2>&1)]"
# 11b. install with no invoking user says so and still succeeds
: > "$TMP/asuser.log"
out=$(FLEET_MOUNT_ROOT="$R" FLEET_MOUNT_SYSTEMCTL="$TMP/bin/sc" FLEET_MOUNT_ESCAPE=systemd-escape SUDO_USER= \
  FLEET_MOUNT_AS_USER="$TMP/bin/asuser" FLEET_MOUNT_PROJECTS="$P" bash "$S" install 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -s "$TMP/asuser.log" ] && grep -q 'scratch-ignore' <<<"$out" && ok "install without SUDO_USER names the step it did not run" \
  || bad "install nouser: rc=$rc [$out]"

# 13. first match wins (review r1, 1): a line AFTER a negation does not count, and new lines go BEFORE the first one
fresh neg; printf '// existing\n!.env.example\n(?d)tmp\n/a/scratch\n' > "$P/.stignore"
out=$(run scratch-check 2>&1); rc=$?
L=$(cat "$TMP/checks/scratch-ignore-hostx.line" 2>/dev/null)
[ "$rc" = 1 ] && grep -q '/a/scratch' <<<"$L" && ok "a scratch line after a ! line is not counted (first match wins)" || bad "neg check: rc=$rc [$L]"
run scratch-ignore >/dev/null 2>&1
na=$(grep -nxF -- '/a/scratch' "$P/.stignore" | head -n 1 | cut -d: -f1); nb=$(grep -nxF -- '/b/scratch' "$P/.stignore" | cut -d: -f1)
nn=$(grep -nxF -- '!.env.example' "$P/.stignore" | cut -d: -f1)
[ -n "$na" ] && [ -n "$nb" ] && [ -n "$nn" ] && [ "$na" -lt "$nn" ] && [ "$nb" -lt "$nn" ] && grep -qx '(?d)tmp' "$P/.stignore" \
  && ok "scratch-ignore puts the lines before the first ! line" || bad "neg order: [$(cat "$P/.stignore")]"
out=$(run scratch-check 2>&1); rc=$?
[ "$rc" = 0 ] && ok "then scratch-check reads ok" || bad "neg ok: rc=$rc [$(cat "$TMP/checks/scratch-ignore-hostx.line")]"
h1=$(sha256sum < "$P/.stignore"); run scratch-ignore >/dev/null 2>&1
[ "$(sha256sum < "$P/.stignore")" = "$h1" ] && ok "and a second run changes nothing" || bad "neg idempotent: [$(cat "$P/.stignore")]"
# 13b. a prefixed negation ((?d)!) and an #include count as the same barrier
fresh neg2; printf '#include more\n(?i)!foo\n' > "$P/.stignore"; run scratch-ignore >/dev/null 2>&1
na=$(grep -nxF -- '/a/scratch' "$P/.stignore" | cut -d: -f1); ni=$(grep -nxF -- '#include more' "$P/.stignore" | cut -d: -f1)
[ -n "$na" ] && [ -n "$ni" ] && [ "$na" -lt "$ni" ] \
  && ok "an #include and a prefixed ! line are barriers too: the lines go above them" || bad "include: [$(cat "$P/.stignore")]"
# 13c. the mode and owner of the file are kept
fresh mode; chmod 640 "$P/.stignore"; printf '!x\n' >> "$P/.stignore"; run scratch-ignore >/dev/null 2>&1
[ "$(stat -c %a "$P/.stignore")" = 640 ] && [ ! -L "$P/.stignore" ] && ok "the rewrite keeps the file's mode" || bad "mode: $(stat -c %a "$P/.stignore")"

# 14. a relative link into the share is seen (review r1, 3)
fresh rel; mkdir -p "$P/r"; ln -s "../../share/fleet/scratch/r" "$P/r/scratch"
FLEET_MOUNT_PROJECTS="$P" bash "$S" scratch-ignore >/dev/null 2>&1
[ "$(lines /r/scratch)" = 1 ] && [ ! -e "$MP" ] && ok "a relative link into the share gets its line (read lexically, not resolved)" || bad "relative: [$(cat "$P/.stignore")]"

# 15. one run at a time (review r1, 4)
fresh lock; ( flock -x 7; sleep 3 ) 7>"$TMP/fm.lock" & hp=$!; sleep 0.3
out=$(FLEET_MOUNT_SCRATCH_LOCK="$TMP/fm.lock" FLEET_MOUNT_LOCK_WAIT=1 FLEET_MOUNT_PROJECTS="$P" bash "$S" scratch-ignore 2>&1); rc=$?
wait "$hp" 2>/dev/null
[ "$rc" = 3 ] && ! grep -q '/a/scratch' "$P/.stignore" && grep -q 'lock' <<<"$out" && ok "a held lock: 3, nothing written" || bad "lock: rc=$rc [$out]"

# 16. the CHECK says what it measures: the line, not the outcome (review r1, 2)
fresh say; run scratch-ignore >/dev/null 2>&1; run scratch-check >/dev/null 2>&1
L=$(cat "$TMP/checks/scratch-ignore-hostx.line" 2>/dev/null)
grep -q 'has its ignore line' <<<"$L" && ! grep -q 'ignored by Syncthing' <<<"$L" && ok "the ok line says the line is there, not that Syncthing obeys it" || bad "wording: [$L]"

# 17. a write that fails half way (review r2, 1): the file is put back, the backup and the new text are kept and named
fresh wfail; printf '!x\n' >> "$P/.stignore"; h0=$(sha256sum < "$P/.stignore")
printf '#!/bin/sh\nprintf "partial\\n"\nexit 1\n' > "$TMP/bin/badwrite"; chmod +x "$TMP/bin/badwrite"
out=$(FLEET_MOUNT_WRITE="$TMP/bin/badwrite" FLEET_MOUNT_TMPDIR="$TMP/wt" FLEET_MOUNT_PROJECTS="$P" bash "$S" scratch-ignore 2>&1); rc=$?
bk=$(ls "$TMP/wt"/fleet-mount-stignore-backup.* 2>/dev/null | head -n 1); nt=$(ls "$TMP/wt"/fleet-mount-stignore.?????? 2>/dev/null | head -n 1)
[ "$rc" = 3 ] && [ "$(sha256sum < "$P/.stignore")" = "$h0" ] && [ -n "$bk" ] && [ -n "$nt" ] && grep -qF -- "$bk" <<<"$out" && grep -qF -- "$nt" <<<"$out" \
  && grep -q '/a/scratch' "$nt" && ok "a failed write: 3, the file restored, backup and new text kept and named" || bad "wfail: rc=$rc [$out] bk=[$bk] nt=[$nt] file=[$(cat "$P/.stignore")]"
# 17b. a good write leaves no backup or temp file behind
fresh wok; FLEET_MOUNT_TMPDIR="$TMP/wt2" FLEET_MOUNT_PROJECTS="$P" bash "$S" scratch-ignore >/dev/null 2>&1
[ -z "$(ls -A "$TMP/wt2" 2>/dev/null | grep -v '\.lock$')" ] && [ "$(lines /a/scratch)" = 1 ] && ok "a good write leaves no backup or temp file" || bad "wok: [$(ls -A "$TMP/wt2")]"
# 18. the header comment is written once (review r2, 2)
fresh head1; run scratch-ignore >/dev/null 2>&1; mkdir -p "$P/f"; ln -s "$MP/scratch/f" "$P/f/scratch"; run scratch-ignore >/dev/null 2>&1
[ "$(grep -c '^// fleet-mount.sh scratch-ignore:' "$P/.stignore")" = 1 ] && [ "$(lines /f/scratch)" = 1 ] && ok "a later project adds its line, not a second header" || bad "header: [$(cat "$P/.stignore")]"

# 12. usage
out=$(bash "$S" scratch-nonsense 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q 'scratch-ignore' <<<"$out" && ok "an unknown mode is 2 and the usage names the new modes" || bad "usage: rc=$rc [$out]"

echo "----"; echo "fleet-mount scratch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
