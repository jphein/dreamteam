#!/usr/bin/env bash
# scripts/lane-tmp-run.sh: a job gets a PRIVATE TMPDIR (and PYTHONPYCACHEPREFIX) under the lane's cache on disk, never a
# RAM-backed /tmp, and the directory is removed on every way out. On the lead host /tmp is a 512 MB tmpfs: mutant and
# gate runs left 27 directories of 10-25 MB each there, and test runs about 1,600 more; it failed a backup (2026-12-20).
# Covers: the job's TMPDIR, PYTHONPYCACHEPREFIX and LANE_TMP sit under the base and are gone after success, failure and a
# job killed by a signal; the job's exit status is passed through; TERM, INT and HUP to the wrapper remove the directory
# and kill the job; the job starts with SIGINT and SIGQUIT at their default (an async job in bash would ignore them); a
# tmpfs base is refused (78) unless allowed, and the command never runs; a base that cannot be made is 70; no command is
# 64; the default TMPDIR is ~/.cache/hr/<6-char id>, 17 bytes after HOME (25 where HOME is /home/<5 chars>), so a unix
# socket a job makes under it fits the 108-byte limit (raven's tmux socket under the old ~/.cache/<lane>/tmp/run.XXXXXX
# was 132, 2026-12-20); LANE and HEAVY_RUN_WHO no longer shape the path; a TMPDIR of 40 bytes or more is said.
# LTR_SCRIPT runs the checks on a mutant copy (tests/perturb-lane-tmp-run.sh).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${LTR_SCRIPT:-$R/scripts/lane-tmp-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/tlr.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BG=""
cleanup() { [ -n "$BG" ] && kill "$BG" 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
cd -- "$T" || exit 1
unset LANE HEAVY_RUN_WHO LANE_TMP_ALLOW_TMPFS
B="$T/base"
export LANE_TMP_BASE="$B"
# df is a PATH shim for the whole suite: the tmpfs check reads df, and this test's own directory may itself be on a tmpfs
# (XDG_RUNTIME_DIR). It says ext4 unless STUB_FSTYPE says otherwise (section 5).
mkdir -p "$T/shim"
printf '#!/bin/sh\nprintf "Type\\n%%s\\n" "${STUB_FSTYPE:-ext4}"\n' > "$T/shim/df"; chmod +x "$T/shim/df"
export PATH="$T/shim:$PATH"
empty() { [ -d "$1" ] && [ -z "$(ls -A -- "$1")" ]; }
waitfor() { local _i; for _i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }
gone() { local _i; for _i in $(seq 1 60); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.05; done; return 1; }

# 1. success: TMPDIR under the base, PYTHONPYCACHEPREFIX inside it, LANE_TMP the same dir; all gone after
bash "$S" bash -c 'echo "$TMPDIR"; echo "$PYTHONPYCACHEPREFIX"; echo "$LANE_TMP"; touch "$TMPDIR/x"' > "$T/o1" 2> "$T/e1"; rc=$?
{ read -r t1; read -r p1; read -r l1; } < "$T/o1"
[ $rc -eq 0 ] && ok "success: rc 0" || bad "success: rc $rc $(cat "$T/e1")"
[[ "$t1" =~ ^"$B"/[A-Za-z0-9]{6}$ ]] && ok "TMPDIR is a fresh dir under the base ($t1)" || bad "TMPDIR '$t1' not <base>/<6-char id> ($B)"
case "$p1" in "$t1"/*) ok "PYTHONPYCACHEPREFIX is inside TMPDIR" ;; *) bad "PYTHONPYCACHEPREFIX '$p1' not inside '$t1'" ;; esac
[ "$l1" = "$t1" ] && ok "LANE_TMP names the same dir" || bad "LANE_TMP '$l1' != '$t1'"
[ -n "$t1" ] && [ ! -e "$t1" ] && empty "$B" && ok "the dir is gone after success, the base left empty" || bad "after success: $(ls -A "$B" 2>&1)"

# 2. the job's exit status is passed through; the dir is gone after a failure too
for want in 0 7 42 1; do
  bash "$S" bash -c "touch \"\$TMPDIR/x\"; exit $want" 2>/dev/null; rc=$?
  [ $rc -eq "$want" ] && empty "$B" && ok "status $want passed through, dir gone" || bad "status $want: rc $rc, base $(ls -A "$B")"
done
bash "$S" bash -c 'touch "$TMPDIR/x"; kill -KILL $$' 2>/dev/null; rc=$?
[ $rc -eq 137 ] && empty "$B" && ok "a job killed by SIGKILL: 137, dir gone" || bad "killed job: rc $rc, base $(ls -A "$B")"

# 3. TERM, INT and HUP to the wrapper: the dir is removed and the job is killed. The wrapper is started with INT and HUP
#    at their default (an async command in this test would inherit INT ignored, and a trap cannot catch that).
for sig in TERM INT HUP; do
  rm -f "$T/jobpid"
  env --default-signal=INT,HUP bash "$S" bash -c 'touch "$TMPDIR/x"; echo $$ > "$0"; exec sleep 30' "$T/jobpid" 2>/dev/null & BG=$!
  waitfor "[ -s '$T/jobpid' ]" || bad "$sig: the job never started"
  jobp=$(cat "$T/jobpid" 2>/dev/null)
  kill -"$sig" "$BG"; wait "$BG"; rc=$?; BG=""
  case $sig in TERM) want=143 ;; *) want=130 ;; esac
  [ $rc -eq "$want" ] && ok "$sig to the wrapper: rc $want" || bad "$sig to the wrapper: rc $rc"
  empty "$B" && ok "$sig to the wrapper: the dir is gone" || bad "$sig: base holds $(ls -A "$B")"
  [ -n "$jobp" ] && gone "$jobp" && ok "$sig to the wrapper: the job ($jobp) is killed too" || { bad "$sig: the job $jobp outlived the wrapper"; kill "$jobp" 2>/dev/null; }
done

# 4. the job starts with SIGINT and SIGQUIT at their default, even though the wrapper runs it in the background
bash "$S" bash -c 'grep "^SigIgn:" /proc/$$/status' > "$T/o4" 2>/dev/null
ign=$(awk '{print $2}' "$T/o4")
if [ -n "$ign" ] && [ $(( 0x$ign & 0x6 )) -eq 0 ]; then ok "the job's SIGINT and SIGQUIT are not ignored (SigIgn $ign)"
else bad "the job ignores SIGINT or SIGQUIT (SigIgn '${ign}')"; fi

# 5. a tmpfs base is refused (78), the command never runs and the new base is not left behind; allowed when asked.
#    df is the PATH shim above, so the check is the script's reading of df, not this host's mounts.
STUB_FSTYPE=tmpfs LANE_TMP_BASE="$T/tb" bash "$S" touch "$T/ran5" 2> "$T/e5"; rc=$?
[ $rc -eq 78 ] && ok "a tmpfs base: 78" || bad "tmpfs base: rc $rc"
[ ! -e "$T/ran5" ] && ok "a tmpfs base: the command never ran" || bad "tmpfs base: the command ran"
grep -q 'tmpfs' "$T/e5" && ok "a tmpfs base: said" || bad "tmpfs base said: $(cat "$T/e5")"
[ ! -e "$T/tb" ] && ok "a tmpfs base: the base it made is removed" || bad "tmpfs base: $T/tb left behind"
STUB_FSTYPE=tmpfs LANE_TMP_ALLOW_TMPFS=1 LANE_TMP_BASE="$T/tb" bash "$S" touch "$T/ran5b" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran5b" ] && ok "a tmpfs base with LANE_TMP_ALLOW_TMPFS=1 runs" || bad "allowed tmpfs: rc $rc"
STUB_FSTYPE=ext4 LANE_TMP_BASE="$T/tb" bash "$S" touch "$T/ran5c" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran5c" ] && ok "control: the same shim saying ext4 runs" || bad "ext4 control: rc $rc"

# 6. a base that cannot be made: 70, the command never runs; no command: 64
: > "$T/afile"
LANE_TMP_BASE="$T/afile/sub" bash "$S" touch "$T/ran6" 2>/dev/null; rc=$?
[ $rc -eq 70 ] && [ ! -e "$T/ran6" ] && ok "a base that cannot be made: 70, the command never ran" || bad "unmakeable base: rc $rc"
bash "$S" 2>/dev/null; rc=$?
[ $rc -eq 64 ] && ok "no command: 64" || bad "no command: rc $rc"

# 7. the default TMPDIR is ~/.cache/hr/<id>: on disk (XDG_RUNTIME_DIR is a tmpfs, refused above) and short, so a unix
#    socket under it fits 108 bytes. The length is pinned: 17 bytes after HOME. LANE and HEAVY_RUN_WHO do not shape it.
h="$T/home"; mkdir -p "$h"
dflt() { env -u LANE_TMP_BASE "$@" HOME="$h" bash "$S" bash -c 'echo "$TMPDIR"' 2>/dev/null; }   # "$@": -u first
t=$(dflt -u LANE -u HEAVY_RUN_WHO)
[[ "$t" =~ ^"$h"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && ok "default TMPDIR: ~/.cache/hr/<6-char id> (${t#"$h/"})" || bad "default TMPDIR: '$t'"
[ $(( ${#t} - ${#h} )) -eq 17 ] && ok "default TMPDIR: 17 bytes after HOME (25 for a HOME of 8 bytes, under 40)" \
  || bad "default TMPDIR: $(( ${#t} - ${#h} )) bytes after HOME, not 17"
for e in LANE=testlane HEAVY_RUN_WHO=whoz LANE=../escape 'LANE=x y'; do
  t=$(dflt "$e")
  [[ "$t" =~ ^"$h"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && ok "$e: the same short default (${t#"$h/"})" || bad "$e: '$t'"
done
left=("$h/.cache/hr"/*); [ ! -e "${left[0]}" ] && ok "no run dir is left under the default base" || bad "left: ${left[*]}"
made=("$h/.cache"/*); [ "${made[*]}" = "$h/.cache/hr" ] && [ ! -e "$h/escape" ] && ok "nothing made under ~/.cache but hr" || bad "made: ${made[*]}"
# a long TMPDIR still runs, and its length is said; a short one says nothing
hl="$T/$(printf 'L%.0s' $(seq 1 40))"; mkdir -p "$hl"
t=$(env -u LANE_TMP_BASE HOME="$hl" bash "$S" bash -c 'echo "$TMPDIR"' 2> "$T/e7l"); rc=$?
[ $rc -eq 0 ] && [ -n "$t" ] && grep -q "TMPDIR $t is ${#t} bytes" "$T/e7l" && ok "a TMPDIR of ${#t} bytes runs and is said" \
  || bad "long TMPDIR: rc $rc '$t' $(cat "$T/e7l")"
# the bound itself: a base sized so the TMPDIR is exactly 39 bytes says nothing, exactly 40 is said
pad=$(( 40 - ${#T} - 8 ))
if [ "$pad" -ge 2 ]; then
  pb="$T/$(printf 'b%.0s' $(seq 1 "$pad"))"
  t=$(LANE_TMP_BASE="${pb%b}" bash "$S" bash -c 'echo "$TMPDIR"' 2> "$T/e7s"); rc=$?
  [ $rc -eq 0 ] && [ ${#t} -eq 39 ] && [ ! -s "$T/e7s" ] && ok "a TMPDIR of 39 bytes says nothing" || bad "39-byte TMPDIR: rc $rc '$t' (${#t}) $(cat "$T/e7s")"
  t=$(LANE_TMP_BASE="$pb" bash "$S" bash -c 'echo "$TMPDIR"' 2> "$T/e7b"); rc=$?
  [ $rc -eq 0 ] && [ ${#t} -eq 40 ] && grep -q "TMPDIR $t is 40 bytes" "$T/e7b" && ok "a TMPDIR of 40 bytes is said" || bad "40-byte TMPDIR: rc $rc '$t' (${#t}) $(cat "$T/e7b")"
else echo "NOTE: this test's dir ($T) is too long for the 39/40-byte bound cases; not run"; fi

echo "lane-tmp-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
