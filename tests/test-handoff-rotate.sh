#!/usr/bin/env bash
# dreamteam tests: scripts/lib/handoff_rotate.py (the PreCompact HANDOFF rotation, Flow row 45b17c44) and its call
# from scripts/compact-guard.sh. Hermetic: the config, this host's overlay, the lane registry, the HANDOFF files and
# the log are in one temp dir; the host names are fixed (DREAMTEAM_HOST / DREAMTEAM_CHECK_HOST); the clock is fixed
# (DREAMTEAM_HANDOFF_NOW). No real HANDOFF, registry or state path is named.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HR="${HANDOFF_ROTATE_PY:-$ROOT/scripts/lib/handoff_rotate.py}"
CG="${COMPACT_GUARD_SH:-$ROOT/scripts/compact-guard.sh}"
export PYTHONDONTWRITEBYTECODE=1
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-handoff-rotate.XXXXXX") || exit 2
LOCKPID=""
trap '[ -z "$LOCKPID" ] || kill "$LOCKPID" 2>/dev/null; chmod -R u+w "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
export PYTHONPYCACHEPREFIX="$T/pyc"
umask 077
# a caller's tests-only seams never reach this suite (xreview #556 r1 item 7): the runs below that use one name it
unset DREAMTEAM_HANDOFF_ROTATE_PAUSE DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT DREAMTEAM_HANDOFF_ROTATE_TRACE
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
same() { if cmp -s "$2" "$3"; then ok "$1"; else bad "$1 ($2 differs from $3)"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' in: $2)" ;; *) ok "$1" ;; esac; }

SIDA=3a1e0000-2222-4333-8444-5e5e5e5e5e5e; SIDB=aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee; SIDX=99999999-8888-4777-8666-555555555555
NOW=$(date -d '2026-12-20 12:00:00' +%s); DAY=20261220
W="$T/w"; REG="$T/reg"; mkdir -p "$W" "$REG" "$T/st"
ENVV=(CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_CONFIG="$T/config.json" DREAMTEAM_HOST=testhost DREAMTEAM_CHECK_HOST=testhost
      DREAMTEAM_LANE_REGISTRY="$REG" DREAMTEAM_LANE_REGISTRY_LOG="$T/reg.log" DREAMTEAM_HANDOFF_ROTATE_LOG="$T/log"
      DREAMTEAM_HANDOFF_NOW="$NOW")
env "${ENVV[@]}" bash "$ROOT/scripts/lane-registry.sh" record lanea --cwd "$W" --sid "$SIDA" >/dev/null 2>&1
env "${ENVV[@]}" bash "$ROOT/scripts/lane-registry.sh" record laneb --cwd "$W" --sid "$SIDB" >/dev/null 2>&1
[ "$(env "${ENVV[@]}" bash "$ROOT/scripts/lane-registry.sh" list 2>/dev/null | cut -f1 | tr '\n' ' ')" = "lanea laneb " ] \
  && ok "control: the temp registry holds lanea and laneb" || bad "control: the temp registry was not written"

# base config: rotation on, nothing listed (as shipped), no line limit given (the default, 200, is what the cases at
# 200 and 205 lines meet); the lanes are in this host's overlay, as on a real host
printf '{"handoffRotation": {"enabled": true, "lanes": {}}}\n' > "$T/config.json"
overlay() { printf '%s\n' "$1" > "$T/config.testhost.json"; }
LISTED='{"handoffRotation": {"lanes": {"lanea": ["'"$W"'/HANDOFF-a.md"], "laneb": ["'"$W"'/HANDOFF-b.md"]}}}'
overlay "$LISTED"

rot() {   # rot <sid> : the PreCompact payload through the rotation; stderr in $ERR, rc in $RC
  ERR=$(printf '{"hook_event_name":"PreCompact","session_id":"%s","cwd":"%s","trigger":"manual"}' "$1" "$W" \
        | env "${ENVV[@]}" timeout 20 python3 -I -B "$HR" hook 2>&1 >/dev/null); RC=$?
}
lastlog() { tail -n 1 "$T/log" 2>/dev/null; }
A="$W/HANDOFF-a.md"; ARC="$W/HANDOFF-a-archive-$DAY.md"

# fixtures: the RESUME block (with a level-3 heading and a fenced "## " that is NOT a heading) and the rest (older
# blocks; a byte that is not UTF-8; no newline at the very end)
{ printf '## RESUME 10:00 Sun 12-20 (lane a): the only live block\n'
  printf 'resume line 1\n### a sub-heading stays in the block\nresume line 2\n'
  printf '```\n## inside a fence: not a heading\n```\n'
  printf 'resume line 3\n'; } > "$T/keep1"
{ printf '## UPDATE 09:00 Sun 12-20\nold update \377 line\n'
  printf '## RESUME 08:00 Sun 12-20\nold resume line\nlast line without newline'; } > "$T/rest1"
cat "$T/keep1" "$T/rest1" > "$A"; chmod 640 "$A"; cp "$A" "$T/a-full"

# 1. one rotation: the HANDOFF is exactly the RESUME block; the archive is one marker line + the rest, byte for byte
rot "$SIDA"
[ "$RC" = 0 ] && ok "rotation: rc 0" || bad "rotation: rc $RC"
same "rotation: the HANDOFF keeps exactly the RESUME block" "$A" "$T/keep1"
tail -c +"$(( $(head -n 1 "$ARC" | wc -c) + 1 ))" "$ARC" > "$T/arc-body" 2>/dev/null
same "rotation: the archive holds the rest byte for byte after its marker" "$T/arc-body" "$T/rest1"
M1=$(head -n 1 "$ARC" 2>/dev/null)
has "rotation: the marker names the source file" "$M1" "<!-- handoff-rotation 2026-12-20T12:00:00"
has "rotation: the marker carries the sha256 of the moved text" "$M1" "sha256 $(sha256sum < "$T/rest1" | cut -d' ' -f1) -->"
[ "$(stat -c %a "$A")" = 640 ] && ok "rotation: the HANDOFF keeps its mode" || bad "rotation: mode $(stat -c %a "$A")"
[ "$(stat -c %a "$ARC")" = 640 ] && ok "rotation: a new archive takes the HANDOFF's mode" || bad "rotation: archive mode $(stat -c %a "$ARC" 2>&1)"
has "rotation: one log line says rotated" "$(lastlog)" "lanea $A: rotated, kept 8 lines"
[ -z "$ERR" ] && ok "rotation: a clean rotation is silent on stderr" || bad "rotation: stderr '$ERR'"
[ -z "$(find "$W" -name '.HANDOFF*' ! -name '.HANDOFF-a.md.prev' 2>/dev/null)" ] && ok "rotation: no temp file left" || bad "rotation: temp left: $(find "$W" -name '.HANDOFF*')"
cmp -s "$W/.HANDOFF-a.md.prev" "$T/a-full" && ok "rotation: the old file is kept whole as .HANDOFF-a.md.prev" || bad "rotation: .prev missing or not the old file"

# 2. a second rotation with nothing new: nothing changes, nothing is appended
cp "$ARC" "$T/arc-after-1"
rot "$SIDA"
same "second rotation, nothing new: HANDOFF unchanged" "$A" "$T/keep1"
same "second rotation, nothing new: archive unchanged (no duplicate)" "$ARC" "$T/arc-after-1"
has "second rotation, nothing new: logged as nothing to archive" "$(lastlog)" "nothing to archive"

# 3. the lane writes a new RESUME block on top: the old block is appended once, after the earlier text. Before it, a
#    writer that still held the OLD file open writes into it (now .prev): that .prev is set aside, never replaced
#    (xreview #556 r1 item 2: the one place a rotation could still drop a writer's text)
printf 'late write into the old file\n' >> "$W/.HANDOFF-a.md.prev"; cp "$W/.HANDOFF-a.md.prev" "$T/prev-written"
{ printf '## RESUME 14:00 Sun 12-20 (lane a)\nnewest line\n'; } > "$T/keep2"
cat "$T/keep2" "$T/keep1" > "$A"; cp "$A" "$T/a3-before"
rot "$SIDA"
same "rotation after a new block: the HANDOFF is the new block" "$A" "$T/keep2"
M2=$(grep -a '^<!-- handoff-rotation ' "$ARC" | tail -n 1)
{ cat "$T/arc-after-1"; printf '\n%s\n' "$M2"; cat "$T/keep1"; } > "$T/arc-want-2"
same "rotation after a new block: the archive is the old archive + newline + marker + the old block" "$ARC" "$T/arc-want-2"
[ "$(grep -ac 'old resume line' "$ARC")" = 1 ] && ok "rotation after a new block: earlier text not duplicated" || bad "duplicate in archive"
ASIDE=$(find "$W" -maxdepth 1 -name '.HANDOFF-a.md.prev-*')
[ "$(printf '%s' "$ASIDE" | grep -c .)" = 1 ] && cmp -s "$ASIDE" "$T/prev-written" \
  && ok "a .prev written after it was set aside: kept whole under a new name, never replaced" \
  || bad "a .prev written after it was set aside: not kept (set aside: '$ASIDE')"
cmp -s "$W/.HANDOFF-a.md.prev" "$T/a3-before" && ok "a .prev written after it was set aside: .prev is now the file this rotation took out" \
  || bad "a .prev written after it was set aside: .prev is not the file this rotation took out"
# xreview #556 r2 item 1: an earlier .prev is NEVER replaced or removed, whatever its timestamps say. A write followed
# by a chmod, or by `touch -m` to an older time, leaves its mtime older than its ctime, as if nobody wrote it; the
# round 1 rule then renamed the next old file over it. Each rotation below has text to move.
inW() {   # inW <file>: some regular file directly in $W is byte-identical to <file>
  local f; for f in "$W"/.HANDOFF* "$W"/HANDOFF*; do [ -f "$f" ] && cmp -s "$f" "$1" && return 0; done; return 1
}
printf 'r2: appended, then chmod\n' >> "$W/.HANDOFF-a.md.prev"; sleep 0.05; chmod 600 "$W/.HANDOFF-a.md.prev"
cp "$W/.HANDOFF-a.md.prev" "$T/prev-chmod"
{ cat "$T/keep2" "$T/keep1"; printf '## r2 step chmod\n'; } > "$A"   # each step's old file is distinct
rot "$SIDA"
same "r2 item 1, a .prev written then chmod: the HANDOFF is rotated" "$A" "$T/keep2"
inW "$T/prev-chmod" && ok "r2 item 1, a .prev written then chmod: kept whole in a named file" \
  || bad "r2 item 1, a .prev written then chmod: its text is in no file (replaced)"
has "r2 item 1: the log names where the earlier .prev is kept" "$(lastlog)" "the earlier .HANDOFF-a.md.prev is kept as .HANDOFF-a.md.prev-"
[ -z "$ERR" ] && ok "r2 item 1: keeping the earlier .prev is routine, silent on stderr" || bad "r2 item 1: stderr '$ERR'"
printf 'r2: appended, then touch -m to an older time\n' >> "$W/.HANDOFF-a.md.prev"; touch -m -d @1700000000 "$W/.HANDOFF-a.md.prev"
cp "$W/.HANDOFF-a.md.prev" "$T/prev-touch"
{ cat "$T/keep2" "$T/keep1"; printf '## r2 step touch\n'; } > "$A"; touch -m -d @1700000000 "$A"; cp "$A" "$T/a-untouched"
rot "$SIDA"
same "r2 item 1, a .prev written then touch -m: the HANDOFF is rotated" "$A" "$T/keep2"
inW "$T/prev-touch" && ok "r2 item 1, a .prev written then touch -m: kept whole in a named file" \
  || bad "r2 item 1, a .prev written then touch -m: its text is in no file (replaced)"
# control (flipped from round 1): a .prev nobody wrote since it was set aside (an old mtime, as round 1 would have
# replaced) is still kept under a new name, and .prev is then the file this rotation took out
N_ASIDE=$(find "$W" -maxdepth 1 -name '.HANDOFF-a.md.prev-*' | wc -l)
{ cat "$T/keep2" "$T/keep1"; printf '## r2 step control\n'; } > "$A"; cp "$A" "$T/a-r2-last"
rot "$SIDA"
same "control: a .prev nobody wrote: the HANDOFF is rotated" "$A" "$T/keep2"
[ "$(find "$W" -maxdepth 1 -name '.HANDOFF-a.md.prev-*' | wc -l)" = "$((N_ASIDE + 1))" ] && inW "$T/a-untouched" \
  && ok "control: a .prev nobody wrote is kept under a new name, not replaced" \
  || bad "control: a .prev nobody wrote was not kept ($(find "$W" -maxdepth 1 -name '.HANDOFF-a.md.prev-*' | wc -l) set aside, $N_ASIDE before)"
cmp -s "$W/.HANDOFF-a.md.prev" "$T/a-r2-last" && ok "control: .prev is the file this rotation took out" \
  || bad "control: .prev is not the file this rotation took out"

# 4. a run that stopped after the archive step (the archive already ends with this text under its marker): the
#    HANDOFF is rotated and the text is not appended twice
B="$W/HANDOFF-b.md"; ARCB="$W/HANDOFF-b-archive-$DAY.md"
printf '## RESUME 11:00\nb line\n' > "$T/keepb"; printf '## OLD\nb old\n' > "$T/restb"
cat "$T/keepb" "$T/restb" > "$B"
{ printf '<!-- handoff-rotation 2026-12-20T11:59:00-0800: 2 lines (12 bytes) from HANDOFF-b.md, sha256 %s -->\n' \
    "$(sha256sum < "$T/restb" | cut -d' ' -f1)"; cat "$T/restb"; } > "$ARCB"
cp "$ARCB" "$T/arcb-before"
rm -f -- "$T/trace"; ENVV+=(DREAMTEAM_HANDOFF_ROTATE_TRACE="$T/trace")
rot "$SIDB"
unset 'ENVV[${#ENVV[@]}-1]'
# the trace is compared whole: "fsync archive" is a substring of "fsync archive dir", so a substring check would pass
# with the archive's own fsync gone (the mutant "dedupe path not made durable" stayed green that way)
TRACE_WANT=$(printf 'fsync archive\nfsync archive dir')
[ "$(cat "$T/trace" 2>/dev/null)" = "$TRACE_WANT" ] \
  && ok "interrupted run: the accepted archive and its directory are fsynced before the trim (xreview #556 r1 item 3)" \
  || bad "interrupted run: trace is not exactly the archive fsync then the dir fsync: '$(cat "$T/trace" 2>/dev/null)'"
same "interrupted run: the HANDOFF is rotated" "$B" "$T/keepb"
same "interrupted run: the archive is not appended twice" "$ARCB" "$T/arcb-before"
has "interrupted run: the log says so" "$(lastlog)" "not appended twice"
# negative control: the same text under a marker with ANOTHER sha is appended (only a matching marker dedupes)
cat "$T/keepb" "$T/restb" > "$B"
{ printf '<!-- handoff-rotation 2026-12-20T11:59:00-0800: 2 lines (12 bytes) from HANDOFF-b.md, sha256 %s -->\n' \
    "0000000000000000000000000000000000000000000000000000000000000000"; cat "$T/restb"; } > "$ARCB"
rot "$SIDB"
[ "$(grep -ac '^b old' "$ARCB")" = 2 ] && ok "control: a marker with another sha does not count as archived" || bad "control: sha not checked ($(grep -ac '^b old' "$ARCB"))"

# 5. no RESUME heading / a first ## heading that is not RESUME / no ## heading: untouched, no archive, one line
for shape in "nores" "notfirst" "noh2"; do
  rm -f -- "$ARCB"
  case "$shape" in
    nores)    printf '## >>> HANDOFF Tue 12-15 22:55\nx\n## >>> HANDOFF Tue 12-15 21:16\ny\n' > "$B" ;;
    notfirst) printf '## STATE 01:04\nx\n## RESUME 10:00\ny\n## OLD\nz\n' > "$B" ;;
    noh2)     printf '# title\n### RESUME 10:00\nx\n' > "$B" ;;
  esac
  cp "$B" "$T/b-before"
  rot "$SIDB"
  same "$shape: HANDOFF untouched" "$B" "$T/b-before"
  [ ! -e "$ARCB" ] && ok "$shape: no archive made" || bad "$shape: an archive was made"
  case "$shape" in notfirst) has "$shape: logged" "$(lastlog)" "first ## heading (line 1) is not a RESUME heading";;
                   *) has "$shape: logged" "$(lastlog)" "RESUME heading";; esac
  [ -n "$ERR" ] && ok "$shape: one stderr line for the hook" || bad "$shape: silent"
done
# a fenced "## RESUME" first is not the block
printf '```\n## RESUME in a fence\n```\n## OTHER\nx\n## RESUME 10:00\ny\n' > "$B"; cp "$B" "$T/b-before"
rot "$SIDB"; same "a fenced RESUME heading is not the block: untouched" "$B" "$T/b-before"
# a title above the RESUME heading is kept with the block
printf '# HANDOFF lane b\n\n' > "$T/pre"; printf '## RESUME 12:00\nq\n' >> "$T/pre"; printf '## OLDER\nr\n' > "$T/prerest"
cat "$T/pre" "$T/prerest" > "$B"; rm -f -- "$ARCB"
rot "$SIDB"; same "a title above the RESUME heading is kept" "$B" "$T/pre"

# 6. the block is over maxResumeLines: kept whole (never cut), the rest still moved, a warning
{ printf '## RESUME big\n'; for i in $(seq 1 204); do printf 'block line %s\n' "$i"; done; } > "$T/bigkeep"
printf '## OLD\nold\n' > "$T/bigrest"
cat "$T/bigkeep" "$T/bigrest" > "$B"; rm -f -- "$ARCB"
rot "$SIDB"
same "over the line limit: the whole block is kept" "$B" "$T/bigkeep"
has "over the line limit: warned in the log" "$(lastlog)" "205 lines, over the 200-line limit: kept whole, never cut"
has "over the line limit: warned on stderr" "$ERR" "over the 200-line limit"
# boundary: exactly 200 lines is not over
{ printf '## RESUME edge\n'; for i in $(seq 1 199); do printf 'l %s\n' "$i"; done; } > "$T/edgekeep"
cat "$T/edgekeep" "$T/bigrest" > "$B"; rm -f -- "$ARCB"
rot "$SIDB"
same "exactly 200 lines: rotated" "$B" "$T/edgekeep"
hasnt "exactly 200 lines: no warning" "$(lastlog)" "over the"
# the limit is a setting
overlay '{"handoffRotation": {"maxResumeLines": 3, "lanes": {"laneb": ["'"$W"'/HANDOFF-b.md"]}}}'
cat "$T/keepb" "$T/restb" > "$B"; printf '## RESUME 4\n1\n2\n3\n' > "$T/k4"; cat "$T/k4" "$T/restb" > "$B"; rm -f -- "$ARCB"
rot "$SIDB"; has "the line limit is a setting" "$(lastlog)" "4 lines, over the 3-line limit"
overlay "$LISTED"

# 7. the archive cannot be written: the HANDOFF is untouched
cat "$T/keepb" "$T/restb" > "$B"; rm -f -- "$ARCB"; cp "$B" "$T/b-before"
: > "$ARCB"; chmod 444 "$ARCB"
rot "$SIDB"
same "read-only archive file: HANDOFF untouched" "$B" "$T/b-before"
has "read-only archive file: logged" "$(lastlog)" "not opened"
[ -n "$ERR" ] && ok "read-only archive file: one stderr line" || bad "read-only archive: silent"
chmod 644 "$ARCB"; rm -f -- "$ARCB"
chmod 555 "$W"
rot "$SIDB"
chmod 755 "$W"
same "read-only directory: HANDOFF untouched" "$B" "$T/b-before"
[ ! -e "$ARCB" ] && ok "read-only directory: no archive" || bad "read-only directory: archive made"
[ "$RC" = 0 ] && ok "read-only directory: still rc 0 (fail open)" || bad "read-only directory: rc $RC"

# 8. a lock held on the HANDOFF: skipped, untouched
python3 -I -B -c 'import fcntl, sys, time
f = open(sys.argv[1], "rb"); fcntl.flock(f, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(30)' "$B" "$T/locked" &
LOCKPID=$!   # one process holds the lock, so stopping it releases the lock
for _ in $(seq 1 50); do [ -e "$T/locked" ] && break; sleep 0.1; done
[ -e "$T/locked" ] && ok "control: the lock is held" || bad "control: the lock was never taken"
rot "$SIDB"
kill "$LOCKPID" 2>/dev/null; wait "$LOCKPID" 2>/dev/null; LOCKPID=""
same "lock held: HANDOFF untouched" "$B" "$T/b-before"
[ ! -e "$ARCB" ] && ok "lock held: no archive" || bad "lock held: archive made"
has "lock held: logged as skipped" "$(lastlog)" "locked by another process; skipped"
# negative control: the lock released, the same file rotates
rot "$SIDB"; same "control: unlocked, the same file rotates" "$B" "$T/keepb"

# 8b. what happens between the archive write and the replace (the tests-only pause, DREAMTEAM_HANDOFF_ROTATE_PAUSE):
#     the archive loses the appended text -> the HANDOFF is untouched; the HANDOFF changes -> it is untouched
paused() {   # paused <sid> <action> [VAR]: rotate, run <action> while the rotation waits (after its archive write, or
  rm -f -- "$T/pause"   # with VAR=DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT just before the swap)
  printf '{"hook_event_name":"PreCompact","session_id":"%s"}' "$1" \
    | env "${ENVV[@]}" "${3:-DREAMTEAM_HANDOFF_ROTATE_PAUSE}=$T/pause" timeout 20 python3 -I -B "$HR" hook >/dev/null 2>"$T/paused.err" &
  local pid=$!
  for _ in $(seq 1 100); do [ -e "$T/pause" ] && break; sleep 0.05; done
  if [ -e "$T/pause" ]; then eval "$2"; PAUSED=1; else PAUSED=0; fi
  rm -f -- "$T/pause"; wait "$pid"
}
rm -f -- "$ARCB"; cat "$T/keepb" "$T/restb" > "$B"; cp "$B" "$T/b-before"
paused "$SIDB" ': > "$ARCB"'
[ "$PAUSED" = 1 ] && ok "control: the rotation paused after its archive write" || bad "control: no pause"
same "archive emptied after the write: HANDOFF untouched" "$B" "$T/b-before"
has "archive emptied after the write: logged" "$(lastlog)" "does not hold the moved text after the write; HANDOFF untouched"
rm -f -- "$ARCB"
paused "$SIDB" 'printf "written meanwhile\n" >> "$B"'
cat "$T/b-before" > "$T/b-plus"; printf 'written meanwhile\n' >> "$T/b-plus"
same "HANDOFF written during the rotation: left as the writer left it" "$B" "$T/b-plus"
has "HANDOFF written during the rotation: logged" "$(lastlog)" "changed while rotating; archive holds a copy, HANDOFF untouched"
grep -aq '^b old' "$ARCB" && ok "HANDOFF written during the rotation: the archive holds the copy" || bad "no copy in the archive"
rm -f -- "$ARCB"; cat "$T/keepb" "$T/restb" > "$B"

# 8d. xreview #556 r1 items 1 and 2: the archive NAME must stay the file that was verified, and a writer that comes
#     after the second read must not be overwritten. Replaced or removed after the write: the HANDOFF is untouched.
#     Replaced just before the swap: the swap happens and the moved text goes to a recovery file. A HANDOFF replaced
#     (editor, scp) or appended just before the swap: the writer's file is what remains.
paused "$SIDB" 'printf "other\n" > "$T/swap"; mv -f "$T/swap" "$ARCB"'
same "archive replaced after the write: HANDOFF untouched" "$B" "$T/b-before"
has "archive replaced after the write: logged" "$(lastlog)" "replaced or removed while rotating; HANDOFF untouched"
rm -f -- "$ARCB"
paused "$SIDB" 'rm -f -- "$ARCB"'
same "archive removed after the write: HANDOFF untouched" "$B" "$T/b-before"
has "archive removed after the write: logged" "$(lastlog)" "replaced or removed while rotating; HANDOFF untouched"
rm -f -- "$ARCB"
paused "$SIDB" 'printf "other\n" > "$T/swap"; mv -f "$T/swap" "$ARCB"' DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT
[ "$PAUSED" = 1 ] && ok "control: the rotation paused just before its swap" || bad "control: no commit pause"
same "archive replaced before the swap: the HANDOFF is rotated" "$B" "$T/keepb"
REC=$(find "$W" -name "HANDOFF-b-archive-$DAY.md.recovered-*" | head -n 1)
[ -n "$REC" ] && grep -aq '^b old' "$REC" && ok "archive replaced before the swap: the moved text is in a recovery file" \
  || bad "archive replaced before the swap: no recovery file holding the moved text"
has "archive replaced before the swap: logged" "$(lastlog)" "was replaced during the swap"
rm -f -- "$ARCB" "$REC"; cat "$T/keepb" "$T/restb" > "$B"
printf 'a whole new file from the writer\n' > "$T/writer"
paused "$SIDB" 'cp "$T/writer" "$T/w2"; mv -f "$T/w2" "$B"' DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT
same "HANDOFF replaced before the swap: the writer's file is back in place" "$B" "$T/writer"
has "HANDOFF replaced before the swap: logged" "$(lastlog)" "after the re-read"
rm -f -- "$ARCB"; cat "$T/keepb" "$T/restb" > "$B"
paused "$SIDB" 'printf "appended meanwhile\n" >> "$B"' DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT
cat "$T/b-before" > "$T/b-plus2"; printf 'appended meanwhile\n' >> "$T/b-plus2"
same "HANDOFF appended before the swap: left as the writer left it" "$B" "$T/b-plus2"
has "HANDOFF appended before the swap: logged" "$(lastlog)" "after the re-read"
[ -z "$(find "$W" -name '.HANDOFF-b.md.rotate-*')" ] \
  && ok "writer before the swap: no temp file left" || bad "writer before the swap: $(find "$W" -name '.HANDOFF-b.md.*')"
# xreview #556 r2 item 2: what each swap back returned (our trimmed copy) is kept under a new name, never unlinked
NRB=0; for f in "$W"/.HANDOFF-b.md.rollback-*; do [ -f "$f" ] && cmp -s "$f" "$T/keepb" && NRB=$((NRB + 1)); done
[ "$NRB" = 2 ] && ok "r2 item 2: each of the two swaps back kept the trimmed copy as .rollback-*" \
  || bad "r2 item 2: $NRB of 2 trimmed copies kept as .rollback-*"
rm -f -- "$ARCB" "$W"/.HANDOFF-b.md.rollback-*; cat "$T/keepb" "$T/restb" > "$B"

# xreview #556 r2 item 2, the writer: one that opened the trimmed HANDOFF after the swap (the same file as the temp
# copy the swap puts in place: the test opens that copy during the pause just before the swap) and writes through it
# after the swap back. Its text must be in a named file, never in an unlinked one.
HELD=""
paused "$SIDB" 'HELD=$(find "$W" -maxdepth 1 -name ".HANDOFF-b.md.rotate-*"); [ -f "$HELD" ] && exec 7>>"$HELD"; printf "appended meanwhile\n" >> "$B"' DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT
[ -f "$T/b-plus2" ] && [ -n "$HELD" ] && ok "control: a descriptor to the trimmed copy was held across the swap back" \
  || bad "control: no descriptor held (HELD='$HELD')"
[ -n "$HELD" ] && { printf 'r2: written through a held descriptor after the swap back\n' >&7; exec 7>&-; }
same "r2 item 2, a writer holding the trimmed HANDOFF: the HANDOFF is the appending writer's file" "$B" "$T/b-plus2"
has "r2 item 2, a writer holding the trimmed HANDOFF: the log names the kept copy" "$(lastlog)" "the trimmed copy is kept as .HANDOFF-b.md.rollback-"
KEPT=$(grep -lF 'r2: written through a held descriptor after the swap back' "$W"/.HANDOFF-b.md.rollback-* 2>/dev/null)
[ -n "$KEPT" ] && ok "r2 item 2, a writer holding the trimmed HANDOFF: its text after the swap back is in a named file" \
  || bad "r2 item 2, a writer holding the trimmed HANDOFF: its text after the swap back is in no named file"
rm -f -- "$ARCB" "$W"/.HANDOFF-b.md.rollback-*; cat "$T/keepb" "$T/restb" > "$B"

# 8c. two registry records with this session id: ambiguous, nothing rotated
env "${ENVV[@]}" bash "$ROOT/scripts/lane-registry.sh" record lanec --cwd "$W" --sid "$SIDB" >/dev/null 2>&1
rot "$SIDB"
same "two records with one session id: nothing rotated" "$B" "$T/b-before"
has "two records with one session id: logged as ambiguous" "$(lastlog)" "ambiguous"
env "${ENVV[@]}" bash "$ROOT/scripts/lane-registry.sh" forget lanec >/dev/null 2>&1

# 8f. xreview #556 r1 item 4: the registry could not be read whole (a refused record, which may hold this very
#     session id): nothing rotated, even though laneb's own record still matches
printf 'name=laned\nhost=testhost\nsid=%s\nbogus=1\n' "$SIDB" > "$REG/laned.lane"; chmod 600 "$REG/laned.lane"
rot "$SIDB"
same "a refused registry record: nothing rotated" "$B" "$T/b-before"
has "a refused registry record: logged" "$(lastlog)" "the lane registry could not be read whole"
rm -f -- "$REG/laned.lane"

# 8g. item 4 too: "exactly one record" counts records, not lane names. Two records of ONE lane with this session id
#     (a registry stand-in prints them; the real registry keeps one file per name): ambiguous, nothing rotated.
#     Control: the stand-in printing the record once rotates, so the stand-in is what the rotation reads.
SR="$T/stubroot"; mkdir -p "$SR/scripts"; ln -s "$ROOT/scripts/lib" "$SR/scripts/lib"
cat > "$SR/scripts/lane-registry.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = list ] || exit 2
cat -- "$(dirname "${BASH_SOURCE[0]}")/rows"
STUB
ROW=$(printf 'laneb\ttesthost\tno\t%s\t%s\t-' "$SIDB" "$W")
printf '%s\n%s\n' "$ROW" "$ROW" > "$SR/scripts/rows"
ENVV+=(CLAUDE_PLUGIN_ROOT="$SR"); rot "$SIDB"
same "two records of one lane: nothing rotated" "$B" "$T/b-before"
has "two records of one lane: logged as ambiguous" "$(lastlog)" "is on 2 lane records"
printf '%s\n' "$ROW" > "$SR/scripts/rows"; rot "$SIDB"; unset 'ENVV[${#ENVV[@]}-1]'
same "control: the stand-in with one record: rotated" "$B" "$T/keepb"
rm -f -- "$ARCB" "$W/.HANDOFF-b.md.prev"; cat "$T/keepb" "$T/restb" > "$B"

# 8e. the name .prev is taken by something that is not a plain file (a directory): it is set aside, never replaced or
#     removed, and the rotation completes with the old file as .prev (before: the rename failed after the swap, the
#     log said "HANDOFF untouched" of a trimmed HANDOFF, and the old file was unlinked)
mkdir "$W/.HANDOFF-b.md.prev"; printf 'kept\n' > "$W/.HANDOFF-b.md.prev/inside"
touch -m -d @1700000000 "$W/.HANDOFF-b.md.prev"   # an old mtime changes nothing: whatever is at .prev is set aside
rot "$SIDB"
same "a directory at .prev: the HANDOFF is rotated" "$B" "$T/keepb"
has "a directory at .prev: logged as rotated" "$(lastlog)" ": rotated, kept"
[ -f "$W/.HANDOFF-b.md.prev" ] && [ ! -L "$W/.HANDOFF-b.md.prev" ] && cmp -s "$W/.HANDOFF-b.md.prev" "$T/b-before" \
  && ok "a directory at .prev: the old file is .prev" || bad "a directory at .prev: .prev is not the old file"
PD=$(find "$W" -maxdepth 1 -type d -name '.HANDOFF-b.md.prev-*')
[ -n "$PD" ] && grep -q kept "$PD/inside" 2>/dev/null && ok "a directory at .prev: set aside whole, never removed" \
  || bad "a directory at .prev: not set aside"
[ -z "$(find "$W" -maxdepth 1 -name '.HANDOFF-b.md.rotate-*')" ] && ok "a directory at .prev: no temp file left" \
  || bad "a directory at .prev: temp left: $(find "$W" -maxdepth 1 -name '.HANDOFF-b.md.rotate-*')"
[ -z "$PD" ] || rm -rf -- "$PD"
rm -rf -- "$W/.HANDOFF-b.md.prev"; rm -f -- "$ARCB"; cat "$T/keepb" "$T/restb" > "$B"

# 9. symlinks: a symlinked HANDOFF and a symlinked archive are refused; neither target changes
rm -f -- "$ARCB"
cat "$T/keepb" "$T/restb" > "$T/real-b"; cp "$T/real-b" "$T/real-b-before"
rm -f -- "$B"; ln -s "$T/real-b" "$B"
rot "$SIDB"
same "symlinked HANDOFF: the target is untouched" "$T/real-b" "$T/real-b-before"
[ -L "$B" ] && ok "symlinked HANDOFF: still a symlink" || bad "symlinked HANDOFF: replaced"
has "symlinked HANDOFF: refused in the log" "$(lastlog)" "a symlink (refused)"
rm -f -- "$B"; cat "$T/keepb" "$T/restb" > "$B"; cp "$B" "$T/b-before"
printf 'other file\n' > "$T/victim"; cp "$T/victim" "$T/victim-before"; ln -s "$T/victim" "$ARCB"
rot "$SIDB"
same "symlinked archive: HANDOFF untouched" "$B" "$T/b-before"
same "symlinked archive: the link target is untouched" "$T/victim" "$T/victim-before"
has "symlinked archive: refused in the log" "$(lastlog)" "a symlink (refused)"
rm -f -- "$ARCB"
# a FIFO where the HANDOFF should be: refused, no hang
rm -f -- "$B"; mkfifo "$B"
rot "$SIDB"
[ "$RC" = 0 ] && ok "FIFO: rc 0, no hang" || bad "FIFO: rc $RC"
has "FIFO: refused" "$(lastlog)" "not a regular file"
rm -f -- "$B"

# 10. unlisted files are never touched: another HANDOFF in the same dir; a lane with nothing listed; a session
#     that is no registered lane; a listed lane's file while ANOTHER lane's session compacts
cat "$T/keepb" "$T/restb" > "$W/HANDOFF-other.md"; cp "$W/HANDOFF-other.md" "$T/other-before"
cat "$T/keepb" "$T/restb" > "$B"; cp "$B" "$T/b-before"
cat "$T/keep2" "$T/keep1" > "$A"; cp "$A" "$T/a-before"
rot "$SIDA"
same "unlisted: another HANDOFF in the same dir untouched" "$W/HANDOFF-other.md" "$T/other-before"
same "unlisted: lane b's file untouched while lane a compacts" "$B" "$T/b-before"
same "control: lane a's own file rotated" "$A" "$T/keep2"
cat "$T/keep2" "$T/keep1" > "$A"
rot "$SIDX"
same "a session that is no registered lane: nothing rotated" "$A" "$T/a-before"
has "a session that is no registered lane: logged" "$(lastlog)" "is not a registered lane of this host"
overlay '{"handoffRotation": {"lanes": {"laneb": ["'"$W"'/HANDOFF-b.md"]}}}'
rot "$SIDA"
same "a lane with nothing listed: nothing rotated" "$A" "$T/a-before"
has "a lane with nothing listed: logged" "$(lastlog)" "lane lanea has no HANDOFF listed"

# 11. config: disabled, an invalid overlay, a listed name that is not HANDOFF*.md, a relative path, an archive name
overlay '{"handoffRotation": {"enabled": false, "lanes": {"lanea": ["'"$W"'/HANDOFF-a.md"]}}}'
rot "$SIDA"; same "disabled: nothing rotated" "$A" "$T/a-before"
overlay '{"handoffRotation": '
rot "$SIDA"; same "invalid overlay: nothing rotated" "$A" "$T/a-before"
has "invalid overlay: logged" "$(lastlog)" "config not usable"
for bad_path in "$W/CLAUDE.md" "w/HANDOFF-a.md" "$W/HANDOFF-a-archive-20261219.md" "$W/../w/HANDOFF-a.md"; do
  overlay '{"handoffRotation": {"lanes": {"lanea": ["'"$bad_path"'"]}}}'
  rot "$SIDA"; same "listed '$bad_path': nothing rotated" "$A" "$T/a-before"
  has "listed '$bad_path': refused as config" "$(lastlog)" "config not usable"
done
overlay "$LISTED"

# 12. fail open: a payload that is not JSON, or has no session id, is rc 0 with one line
ERR=$(printf 'not json' | env "${ENVV[@]}" python3 -I -B "$HR" hook 2>&1 >/dev/null); RC=$?
[ "$RC" = 0 ] && ok "not JSON: rc 0" || bad "not JSON: rc $RC"
has "not JSON: one line" "$ERR" "not JSON"
ERR=$(printf '{"hook_event_name":"PreCompact"}' | env "${ENVV[@]}" python3 -I -B "$HR" hook 2>&1 >/dev/null); RC=$?
[ "$RC" = 0 ] && ok "no session id: rc 0" || bad "no session id: rc $RC"
same "no session id: nothing rotated" "$A" "$T/a-before"

# 13. through compact-guard.sh (PreCompact): the rotation runs, the systemMessage is unchanged in shape
mkdir -p "$T/teams"
OUT=$(printf '{"hook_event_name":"PreCompact","session_id":"%s","cwd":"%s","trigger":"auto"}' "$SIDA" "$W" \
      | env "${ENVV[@]}" DREAMTEAM_TEST=1 DREAMTEAM_STATE="$T/st" DREAMTEAM_TEAMS_DIR="$T/teams" timeout 30 bash "$CG" 2>"$T/cg.err"); RC=$?
[ "$RC" = 0 ] && ok "compact-guard: rc 0" || bad "compact-guard: rc $RC"
same "compact-guard: PreCompact rotates the lane's HANDOFF" "$A" "$T/keep2"
has "compact-guard: the systemMessage is still the snapshot line" "$(printf '%s' "$OUT" | jq -r .systemMessage 2>/dev/null)" "pre-compaction snapshot written"
# PostCompact never rotates
cat "$T/keep2" "$T/keep1" > "$A"
printf '{"hook_event_name":"PostCompact","session_id":"%s","cwd":"%s"}' "$SIDA" "$W" \
  | env "${ENVV[@]}" DREAMTEAM_TEST=1 DREAMTEAM_STATE="$T/st" DREAMTEAM_TEAMS_DIR="$T/teams" timeout 30 bash "$CG" >/dev/null 2>&1
same "compact-guard: PostCompact does not rotate" "$A" "$T/a-before"
# a failing rotation never fails the hook: one stderr line, rc 0, snapshot still written
overlay '{"handoffRotation": '
printf '{"hook_event_name":"PreCompact","session_id":"%s","cwd":"%s"}' "$SIDA" "$W" \
  | env "${ENVV[@]}" DREAMTEAM_TEST=1 DREAMTEAM_STATE="$T/st" DREAMTEAM_TEAMS_DIR="$T/teams" timeout 30 bash "$CG" >"$T/cg.out" 2>"$T/cg.err"; RC=$?
[ "$RC" = 0 ] && ok "compact-guard: a failing rotation is still rc 0" || bad "compact-guard failing rotation: rc $RC"
[ "$(grep -c 'compact-guard: handoff rotation: ' "$T/cg.err")" = 1 ] && ok "compact-guard: one stderr line for the rotation" || bad "compact-guard stderr: $(cat "$T/cg.err")"
jq -e .systemMessage "$T/cg.out" >/dev/null 2>&1 && ok "compact-guard: the snapshot message is still printed" || bad "compact-guard: no systemMessage"
overlay "$LISTED"

# 8h. the temp name of this run is taken by a leftover of an earlier run (killed after its swap, so that file WAS the
# HANDOFF and may hold a writer's text): the exclusive create fails, and the cleanup must not unlink the file this run
# did not create (xreview #556 r3 item 1). The pid and the random suffix are fixed in-process to force the collision.
W8="$T/w8h"; mkdir -p "$W8"; H8="$W8/HANDOFF-c.md"
cat "$T/keep1" "$T/rest1" > "$H8"; cp "$H8" "$T/c-before"
printf 'an earlier HANDOFF with a late writer line\n' > "$W8/.HANDOFF-c.md.rotate-4242-deadbeef"
cp "$W8/.HANDOFF-c.md.rotate-4242-deadbeef" "$T/c-left"
R8=$(env "${ENVV[@]}" timeout 20 python3 -I -B -c 'import importlib.util, os, secrets, sys
import sys as _nobc; _nobc.dont_write_bytecode = True; spec = importlib.util.spec_from_file_location("hr", sys.argv[1]); hr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hr)
os.getpid = lambda: 4242
secrets.token_hex = lambda n=None: "deadbeef"
print(hr.rotate(sys.argv[2], 200, hr.now())[0])' "$HR" "$H8" 2>&1)
same "a taken temp name: the earlier run's file is kept whole" "$W8/.HANDOFF-c.md.rotate-4242-deadbeef" "$T/c-left"
same "a taken temp name: the HANDOFF is untouched" "$H8" "$T/c-before"
has "a taken temp name: reported, not rotated" "$R8" "HANDOFF untouched"

# 8i. control: with a free temp name the same in-process call rotates (the stand-ins above do not break the call)
W9="$T/w8i"; mkdir -p "$W9"; H9="$W9/HANDOFF-c.md"
cat "$T/keep1" "$T/rest1" > "$H9"
R9=$(env "${ENVV[@]}" timeout 20 python3 -I -B -c 'import importlib.util, os, secrets, sys
import sys as _nobc; _nobc.dont_write_bytecode = True; spec = importlib.util.spec_from_file_location("hr", sys.argv[1]); hr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hr)
os.getpid = lambda: 4242
secrets.token_hex = lambda n=None: "deadbeef"
print(hr.rotate(sys.argv[2], 200, hr.now())[0])' "$HR" "$H9" 2>&1)
same "control: a free temp name rotates in-process" "$H9" "$T/keep1"
has "control: reported as rotated" "$R9" "rotated, kept"

echo "handoff-rotate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
