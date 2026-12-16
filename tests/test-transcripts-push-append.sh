#!/usr/bin/env bash
# dreamteam tests — scripts/transcripts-push.sh append mode (TRANSCRIPTS_APPEND=1; NVMe endurance, Sen 2026-12-16).
# Pins: a grown transcript is written in place (same inode, tail only) in append mode and as a new copy in the default
# mode (the control); the copy's flags per mode; the lifted cap and quiet period, and that a given value still wins;
# no partial directory in append mode; rsync's own whole-file resend when the start differs; a longer destination
# copy left alone; a bad mode value is a fail line. Hermetic: a temp share with a stub mountpoint, a logging rsync shim.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TP="${TP:-$ROOT/scripts/transcripts-push.sh}"   # tests/perturb-transcripts-push-append.sh passes a mutant
TMP="$(mktemp -d)"; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_RUNTIME_DIR="$TMP/xrd" DREAMTEAM_CHECKS_DIR="$TMP/checks" \
       DREAMTEAM_CHECK_HOST=familiar CLAUDE_PLUGIN_ROOT="$ROOT"
mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
unset TRANSCRIPTS_APPEND TRANSCRIPTS_MAX_MB TRANSCRIPTS_QUIET_S
SRC="$TMP/src"; SHARE="$TMP/share"; DEST="$SHARE/transcripts/hostA"; mkdir -p "$SRC/projA" "$SHARE"
printf '#!/bin/sh\nexit 0\n' > "$TMP/mp"; chmod +x "$TMP/mp"
export TRANSCRIPTS_SRC="$SRC" TRANSCRIPTS_MOUNT="$SHARE" TRANSCRIPTS_MOUNTPOINT_CMD="$TMP/mp" TRANSCRIPTS_MIN_FREE_GB=0
# a logging rsync: records its arguments (one per line, a blank line between calls), runs the real one as its CHILD,
# and records the bytes that child and its own children (sender, receiver) passed to write() in total: /proc/<pid>/io
# wchar of the shim, which counts reaped children. That is the instrument for "only the tail is written": a copy of
# the whole file cannot write fewer bytes than the file holds. SHIM_FAIL=<rc> makes it fail without running rsync;
# SHIM_FAIL_CHECKSUM=<rc> fails only a verify chunk (a --checksum call) that way; SHIM_RC_CHECKSUM=<rc> runs it, then exits <rc>;
# SHIM_SLOW_CHECKSUM=<s> sleeps before a chunk; SHIM_FAIL_MAIN=<rc> fails only the appends (calls without --checksum).
export SHIMDIR="$TMP" REALRSYNC="$(command -v rsync)"; mkdir -p "$TMP/bin"
cat > "$TMP/bin/rsync" <<'SHIM'
#!/bin/sh
for a in "$@"; do printf '%s\n' "$a"; done >> "$SHIMDIR/rsync.args"; echo >> "$SHIMDIR/rsync.args"
[ -z "${SHIM_FAIL:-}" ] || exit "$SHIM_FAIL"
ck=0; for a in "$@"; do [ "$a" = --checksum ] && ck=1; done
if [ "$ck" = 1 ]; then   # a verify chunk: its file list is logged, one chunk per line (names joined by |)
  for a in "$@"; do case "$a" in --files-from=*) tr '\0' '|' < "${a#--files-from=}" >> "$SHIMDIR/vfiles"; echo >> "$SHIMDIR/vfiles" ;; esac; done
  [ -z "${SHIM_FAIL_CHECKSUM:-}" ] || exit "$SHIM_FAIL_CHECKSUM"
  [ -z "${SHIM_SLOW_CHECKSUM:-}" ] || sleep "$SHIM_SLOW_CHECKSUM"
else
  [ -z "${SHIM_FAIL_MAIN:-}" ] || exit "$SHIM_FAIL_MAIN"
fi
w0=$(awk '/^wchar:/{print $2}' /proc/$$/io)
"$REALRSYNC" "$@"; rc=$?
[ "$ck" = 0 ] || [ -z "${SHIM_RC_CHECKSUM:-}" ] || rc=$SHIM_RC_CHECKSUM
w1=$(awk '/^wchar:/{print $2}' /proc/$$/io)
echo $(( w1 - w0 )) >> "$SHIMDIR/rsync.wchar"
exit "$rc"
SHIM
chmod +x "$TMP/bin/rsync"
wsum() { awk '{s += $1} END {print s + 0}' "$TMP/rsync.wchar" 2>/dev/null || echo 0; }
run() { PATH="$TMP/bin:$PATH" bash "$TP"; }
args() { cat "$TMP/rsync.args" 2>/dev/null; }
ST="$XDG_STATE_HOME/dreamteam"
PDIR_ROOT="$SHARE/.transcripts-push-partial"

bash "$TP" --init "$DEST" >/dev/null || bad "init"
touch -d "1 hour ago" "$ST/transcripts-push.cut"   # the fixtures below carry mtimes minutes back: after the cut
sleep 1.1
line() { printf '{"n":%d,"pad":"%0200d"}\n' "$1" 0; }
for i in $(seq 1 2000); do line "$i"; done > "$SRC/projA/s1.jsonl"          # ~420 KB
touch -d '10 minutes ago' "$SRC/projA/s1.jsonl"

# ---- the control: the default mode writes a NEW copy of a grown file (a new inode under the real name) ----
rm -f "$TMP/rsync.args"
out=$(TRANSCRIPTS_QUIET_S=0 run); case "$out" in "CHECK transcripts-push ok · 1 transcripts changed since the cut, all at $DEST (1 copied this pass) · "*) ok "default mode: the first pass copies the transcript" ;; *) bad "default first pass: '$out'" ;; esac
grep -qx -- "--no-whole-file" "$TMP/rsync.args" && grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ! grep -qx -- "--append-verify" "$TMP/rsync.args" && ! grep -qx -- "--append" "$TMP/rsync.args" \
  && ok "default mode: rsync runs --partial-dir --no-whole-file, no --append or --append-verify" || bad "default flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
grep -qx -- "--max-size=300M" "$TMP/rsync.args" && ok "default mode: the 300 MB cap reaches rsync" || bad "default cap: $(grep max-size "$TMP/rsync.args")"
[ -d "$PDIR_ROOT" ] && ok "default mode: the partial directory exists" || bad "default mode made no partial dir"
ino0=$(stat -c %i "$DEST/projA/s1.jsonl")
line 2001 >> "$SRC/projA/s1.jsonl"; touch -d '9 minutes ago' "$SRC/projA/s1.jsonl"
rm -f "$TMP/rsync.wchar"; TRANSCRIPTS_QUIET_S=0 run >/dev/null
ino1=$(stat -c %i "$DEST/projA/s1.jsonl"); fsz=$(stat -c %s "$SRC/projA/s1.jsonl"); wdef=$(wsum)
cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && [ "$ino0" != "$ino1" ] && ok "control: the default mode replaced the grown file with a new copy (inode $ino0 -> $ino1)" \
  || bad "control: default mode inode $ino0 -> $ino1, equal=$(cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && echo yes || echo no)"
[ "$wdef" -ge "$fsz" ] && ok "instrument control: the default mode's copy wrote at least the whole file ($wdef bytes written, file $fsz)" \
  || bad "instrument control: the default mode wrote $wdef bytes for a $fsz-byte file: wchar cannot see the copy"
# the quiet period of the default mode: a file changed just now waits
echo '{"n":1}' > "$SRC/projA/fresh.jsonl"
out=$(run); case "$out" in *"1 still being written, left for the next pass: projA/fresh.jsonl"*) ok "default mode: the 120 s quiet period still holds a fresh file back" ;; *) bad "default quiet: '$out'" ;; esac
[ ! -e "$DEST/projA/fresh.jsonl" ] && ok "default mode: the fresh file is not at the destination" || bad "default mode sent the fresh file"

# ---- append mode (append passes: a fresh verify stamp; the verify pass has its own block below) ----
export TRANSCRIPTS_APPEND=1
VST="$ST/transcripts-push.verified"; touch "$VST"
rm -rf "$PDIR_ROOT"; rm -f "$TMP/rsync.args" "$TMP/rsync.wchar"
line 2002 >> "$SRC/projA/s1.jsonl"; touch -d '8 minutes ago' "$SRC/projA/s1.jsonl"
ino2=$(stat -c %i "$DEST/projA/s1.jsonl"); sz2=$(stat -c %s "$DEST/projA/s1.jsonl")
out=$(run); rc=$?
ino3=$(stat -c %i "$DEST/projA/s1.jsonl"); fsz=$(stat -c %s "$SRC/projA/s1.jsonl"); wapp=$(wsum)
[ "$rc" = 0 ] && cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && [ "$ino2" = "$ino3" ] \
  && ok "append mode: the grown transcript is updated IN PLACE (inode $ino2 kept, content equal)" || bad "append in place: rc=$rc inode $ino2 -> $ino3 '$out'"
# only the tail is written: the whole pass (s1's 211-byte tail plus an 8-byte new file, and rsync's own traffic between
# its processes) wrote far less than s1 holds; a copy of s1 in place would write at least $fsz bytes
[ "$wapp" -gt 0 ] && [ "$wapp" -lt $(( fsz / 4 )) ] && ok "append mode: only the tail is written ($wapp bytes written for a $fsz-byte file; the default mode wrote $wdef)" \
  || bad "append mode wrote $wapp bytes for a $fsz-byte file (want under $(( fsz / 4 )))"
grep -qx -- "--append" "$TMP/rsync.args" && ! grep -qx -- "--append-verify" "$TMP/rsync.args" && ! grep -q -- "^--partial-dir" "$TMP/rsync.args" && ! grep -qx -- "--no-whole-file" "$TMP/rsync.args" && ! grep -qx -- "--checksum" "$TMP/rsync.args" \
  && ok "append mode: rsync runs --append (never --append-verify, which resends in place), without --partial-dir, --no-whole-file or --checksum" || bad "append flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
[ ! -e "$PDIR_ROOT" ] && ok "append mode: an append pass creates no partial directory" || bad "append mode created $PDIR_ROOT"
grep -qx -- "--max-size=999999M" "$TMP/rsync.args" && ok "append mode: the cap is lifted (999999 MB reaches rsync)" || bad "append cap: $(grep max-size "$TMP/rsync.args")"
case "$out" in *"fresh.jsonl"*"still being written"*|*"still being written"*"fresh.jsonl"*) bad "append mode held the fresh file back: '$out'" ;;
  *) [ -f "$DEST/projA/fresh.jsonl" ] && ok "append mode: no quiet period by default (a file changed just now is sent)" || bad "append quiet: fresh not sent: '$out'" ;; esac
case "$out" in *"verify pass"*) bad "an append pass with a fresh stamp said verify: '$out'" ;; *) ok "a fresh verify stamp: the pass is an append pass" ;; esac
head -c "$sz2" "$DEST/projA/s1.jsonl" | cmp -s - <(head -c "$sz2" "$SRC/projA/s1.jsonl") && ok "append mode: the old part is unchanged and the tail follows it" || bad "append head differs"
# a given value still wins in append mode
rm -f "$TMP/rsync.args"; echo '{"n":2}' >> "$SRC/projA/fresh.jsonl"; line 2003 >> "$SRC/projA/s1.jsonl"; touch -d "7 minutes ago" "$SRC/projA/s1.jsonl"
out=$(TRANSCRIPTS_MAX_MB=50 TRANSCRIPTS_QUIET_S=120 run)
grep -qx -- "--max-size=50M" "$TMP/rsync.args" && ok "append mode: TRANSCRIPTS_MAX_MB still sets a cap when given" || bad "given cap: $(grep max-size "$TMP/rsync.args" 2>/dev/null)"
case "$out" in *"still being written, left for the next pass: projA/fresh.jsonl"*) ok "append mode: TRANSCRIPTS_QUIET_S still holds a fresh file back when given" ;; *) bad "given quiet: '$out'" ;; esac
# an append pass only ADDS at the end (xreview r2): a destination copy whose START differs (shorter, other bytes) keeps
# its start, untouched, and gets the source's bytes from its own length on; never a rewrite under a reader
printf '{"n":0,"other":"start"}\n' > "$DEST/projA/s2.jsonl"; s2head=$(cat "$DEST/projA/s2.jsonl"); s2len=$(stat -c %s "$DEST/projA/s2.jsonl")
for i in $(seq 1 50); do line "$i"; done > "$SRC/projA/s2.jsonl"; touch -d '5 minutes ago' "$SRC/projA/s2.jsonl"
s2ino=$(stat -c %i "$DEST/projA/s2.jsonl"); run >/dev/null
[ "$(head -c "$s2len" "$DEST/projA/s2.jsonl")" = "$s2head" ] && [ "$(stat -c %i "$DEST/projA/s2.jsonl")" = "$s2ino" ] \
  && [ "$(stat -c %s "$DEST/projA/s2.jsonl")" = "$(stat -c %s "$SRC/projA/s2.jsonl")" ] \
  && ok "append mode: a copy with a wrong start keeps its bytes (no in-place resend) and only grows to the source's size" || bad "append pass rewrote a wrong-start copy"
# what an append pass does NOT repair (rsync's --append rule): a destination copy the same size with other bytes, and a longer one
for i in $(seq 1 60); do line "$i"; done > "$DEST/projA/s3.jsonl"
for i in $(seq 1 10); do line "$i"; done > "$SRC/projA/s3.jsonl"; touch -d '4 minutes ago' "$SRC/projA/s3.jsonl"
for i in $(seq 1 20); do line "$i"; done > "$SRC/projA/s4.jsonl"; touch -d '4 minutes ago' "$SRC/projA/s4.jsonl"
for i in $(seq 101 120); do line "$i"; done > "$DEST/projA/s4.jsonl"                                  # same size, other records
want3=$(sha256sum < "$DEST/projA/s3.jsonl"); want4=$(sha256sum < "$DEST/projA/s4.jsonl"); run >/dev/null
[ "$(sha256sum < "$DEST/projA/s3.jsonl")" = "$want3" ] && [ "$(sha256sum < "$DEST/projA/s4.jsonl")" = "$want4" ] \
  && ok "control: an append pass leaves a longer copy and a same-size wrong copy as they are (what the verify pass is for)" || bad "append pass changed s3/s4"
cmp -s "$SRC/projA/s2.jsonl" "$DEST/projA/s2.jsonl" && bad "precondition: s2 already equal" || ok "control: the wrong-start copy still differs from its source before the verify pass"

# ---- the verify cycle (xreview #474 r1-r3) ----
VCUR="$ST/transcripts-push.verify-cursor"
ckcalls() { grep -cx -- "--checksum" "$TMP/rsync.args" 2>/dev/null; }
fresh_stamp() { [ -f "$VST" ] && [ -n "$(find "$VST" -maxdepth 0 -mmin -1)" ]; }
# due (stamp 25 h old), the default chunk (2048 MB): the pass appends AND checks every file in one chunk; each wrong copy
# is replaced by a new file; the cycle completes in this one pass
touch -d '25 hours ago' "$VST"; rm -f "$TMP/rsync.args" "$TMP/vfiles"; ino4=$(stat -c %i "$DEST/projA/s4.jsonl")
out=$(run); rc=$?
grep -qx -- "--append" "$TMP/rsync.args" && [ "$(ckcalls)" = 1 ] && grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ! grep -qx -- "--append-verify" "$TMP/rsync.args" \
  && ok "a due cycle: the pass appends (--append) and checks one chunk (--checksum, with the partial directory)" || bad "due cycle flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
cmp -s "$SRC/projA/s3.jsonl" "$DEST/projA/s3.jsonl" && cmp -s "$SRC/projA/s4.jsonl" "$DEST/projA/s4.jsonl" && cmp -s "$SRC/projA/s2.jsonl" "$DEST/projA/s2.jsonl" \
  && ok "verify: the longer copy, the same-size wrong copy and the wrong-start copy now equal their sources" || bad "verify did not repair: '$out'"
[ "$(stat -c %i "$DEST/projA/s4.jsonl")" != "$ino4" ] && ok "verify: a repaired file is a new file renamed over the old (a reader never sees a mix)" || bad "verify repaired in place"
case "$out" in "CHECK transcripts-push ok · "*"; verify: "*" checked this pass ("*" replaced), cycle complete"*) ok "verify: the line says how many were checked and that the cycle is complete" ;; *) bad "verify line: '$out'" ;; esac
fresh_stamp && [ ! -e "$VCUR" ] && ok "a complete cycle renews the stamp and leaves no cursor" || bad "after a complete cycle: stamp=$(stat -c %y "$VST" 2>&1) cursor=$(ls "$VCUR" 2>&1)"
rm -f "$TMP/rsync.args"; out=$(run)
[ "$(ckcalls)" = 0 ] && grep -qx -- "--append" "$TMP/rsync.args" && ok "after a complete cycle the next pass only appends" || bad "next pass: $(tr '\n' ' ' < "$TMP/rsync.args")"
rm -f "$VST" "$TMP/rsync.args"; out=$(run)
[ "$(ckcalls)" = 1 ] && fresh_stamp && ok "no stamp: a cycle runs and writes one" || bad "no stamp: '$out'"

# a cycle over several passes (chunk 0 MB: one file a pass). Every pass still appends (a cycle never stops the appends),
# the chunks walk every listed file once in name order, and wrong copies at both ends of that order are repaired.
mkdir -p "$SRC/projV"
for x in a b c d e; do for i in 1 2 3; do line "$i"; done > "$SRC/projV/$x.jsonl"; touch -d '3 minutes ago' "$SRC/projV/$x.jsonl"; done
touch "$VST"; run >/dev/null
for x in a e; do for i in 7 8 9; do line "$i"; done > "$DEST/projV/$x.jsonl"; done        # same size, other records
NF=$(cd "$SRC" && find . -type f -name '*.jsonl' -newer "$ST/transcripts-push.cut" | wc -l)
touch -d '25 hours ago' "$VST"; rm -f "$TMP/vfiles"; passes=0; complete=0; every=1
for k in $(seq 1 $(( NF + 5 ))); do
  rm -f "$TMP/rsync.args"; out=$(TRANSCRIPTS_VERIFY_CHUNK_MB=0 run); passes=$((passes + 1))
  grep -qx -- "--append" "$TMP/rsync.args" || every=0
  case "$out" in *"cycle complete"*) complete=1; break ;; esac
done
[ "$complete" = 1 ] && [ "$passes" = "$NF" ] && ok "chunk 0 MB: the cycle takes one pass per file ($passes passes for $NF files) and completes" || bad "cycle: complete=$complete passes=$passes files=$NF '$out'"
[ "$every" = 1 ] && ok "every pass of the cycle also appended (no lockout)" || bad "a cycle pass did not append"
tr -d '|' < "$TMP/vfiles" > "$TMP/vnames"
[ "$(wc -l < "$TMP/vnames")" = "$NF" ] && LC_ALL=C sort -c -u "$TMP/vnames" 2>/dev/null && ok "the chunks named every file once, in name order" || bad "chunk order: $(tr '\n' ' ' < "$TMP/vnames")"
cmp -s "$SRC/projV/a.jsonl" "$DEST/projV/a.jsonl" && cmp -s "$SRC/projV/e.jsonl" "$DEST/projV/e.jsonl" && ok "wrong copies at both ends of the order are repaired by the cycle" || bad "cycle repair a/e"
fresh_stamp && [ ! -e "$VCUR" ] && ok "the completed cycle renews the stamp and removes the cursor" || bad "after the cycle: cursor=$(cat "$VCUR" 2>&1)"

# a chunk that fails leaves the cursor where it was; the next pass checks that same chunk again (a pass killed mid-chunk
# loses that chunk's work, never the cycle)
touch -d '25 hours ago' "$VST"; rm -f "$TMP/vfiles"
TRANSCRIPTS_VERIFY_CHUNK_MB=0 run >/dev/null; cur1=$(cat "$VCUR" 2>/dev/null)
out=$(SHIM_FAIL_CHECKSUM=12 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
[ -n "$cur1" ] && [ "$(cat "$VCUR" 2>/dev/null)" = "$cur1" ] && case "$out" in "CHECK transcripts-push warn · "*"verify: rsync exit 12 on a chunk of 1 file(s), checked again next pass"*) true ;; *) false ;; esac \
  && ok "a failed chunk: the cursor stays, the line warns" || bad "failed chunk: cursor '$cur1' -> '$(cat "$VCUR" 2>&1)' '$out'"
TRANSCRIPTS_VERIFY_CHUNK_MB=0 run >/dev/null
[ "$(sed -n 2p "$TMP/vfiles")" = "$(sed -n 3p "$TMP/vfiles")" ] && [ "$(cat "$VCUR" 2>/dev/null)" != "$cur1" ] \
  && ok "the next pass checks the failed chunk again, and then the cursor moves" || bad "retry: $(tr '\n' ' ' < "$TMP/vfiles")"
# rsync exit 24 on a chunk (a file vanished at the source: nothing left to check there) counts as checked
cur2=$(cat "$VCUR" 2>/dev/null); out=$(SHIM_RC_CHECKSUM=24 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
[ "$(cat "$VCUR" 2>/dev/null)" != "$cur2" ] && case "$out" in *"checked again"*) false ;; *) true ;; esac \
  && ok "rsync exit 24 on a chunk moves the cursor on (not retried forever)" || bad "exit 24: cursor '$cur2' -> '$(cat "$VCUR" 2>&1)' '$out'"
out=$(run)
case "$out" in *"cycle complete"*) fresh_stamp && ok "the default chunk then finishes the cycle" || bad "finish: stamp" ;; *) bad "finish: '$out'" ;; esac

# a stamp that cannot be written: the cycle completes and the line warns (never an ok that hides it)
rm -f "$VST"; mkdir "$VST"; out=$(run)
case "$out" in "CHECK transcripts-push warn · "*"verify: the cycle is complete but its stamp could not be written"*) ok "an unwritable stamp (a directory there): warn, said" ;; *) bad "unwritable stamp: '$out'" ;; esac
rmdir "$VST"; run >/dev/null
# a symlinked cursor is never followed: it reads as absent (the cycle starts from the top) and is replaced by a rename
touch -d '25 hours ago' "$VST"; echo "projV/zzz" > "$TMP/ctarget"; ln -s "$TMP/ctarget" "$VCUR"; rm -f "$TMP/vfiles"
TRANSCRIPTS_VERIFY_CHUNK_MB=0 run >/dev/null
firstname=$(cd "$SRC" && find . -type f -name '*.jsonl' -newer "$ST/transcripts-push.cut" -printf '%P\n' | LC_ALL=C sort | head -n 1)
[ "$(cat "$TMP/ctarget")" = "projV/zzz" ] && [ -f "$VCUR" ] && [ ! -L "$VCUR" ] && [ "$(sed -n 1p "$TMP/vfiles")" = "$firstname|" ] \
  && ok "a symlinked cursor: target untouched, the cycle starts from the first name, the link is replaced" || bad "symlink cursor: $(sed -n 1p "$TMP/vfiles") want $firstname"
run >/dev/null

# AT MOST TWO TRIES a cycle (xreview r4): a chunk that fails twice is passed over and named; a cycle always ends
VRT="$ST/transcripts-push.verify-retry"
touch -d '25 hours ago' "$VST"; rm -f "$VCUR" "$VRT"
out1=$(SHIM_FAIL_CHECKSUM=12 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
[ ! -e "$VCUR" ] && case "$out1" in *"verify: rsync exit 12 on a chunk of 1 file(s), checked again next pass"*) true ;; *) false ;; esac \
  && ok "a first failure keeps the cursor and says the chunk is checked again" || bad "first failure: '$out1'"
out2=$(SHIM_FAIL_CHECKSUM=12 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
[ "$(cat "$VCUR" 2>/dev/null)" = "$firstname" ] && [ ! -e "$VRT" ] && case "$out2" in *"verify: a chunk of 1 file(s) from $firstname failed twice (rsync exit 12), not checked this cycle"*) true ;; *) false ;; esac \
  && ok "a second failure of the same chunk moves the cursor past it and names it" || bad "second failure: cursor=$(cat "$VCUR" 2>&1) '$out2'"
run >/dev/null
# xreview r5: a retry marker that cannot be written (a directory there) counts as the second failure, so the chunk is
# passed over at once, never retried on every pass; the marker that cannot be removed is said
touch -d '25 hours ago' "$VST"; rm -f "$VCUR" "$VRT"; mkdir "$VRT"
out=$(SHIM_FAIL_CHECKSUM=12 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
[ "$(cat "$VCUR" 2>/dev/null)" = "$firstname" ] && case "$out" in *"verify: the retry marker could not be written ($VRT), so the chunk is not tried again"*"the retry marker could not be removed"*"verify: a chunk of 1 file(s) from $firstname failed (rsync exit 12), not checked this cycle"*) true ;; *) false ;; esac \
  && ok "an unwritable retry marker: the failed chunk is passed over at once and the marker is said" || bad "unwritable marker: cursor=$(cat "$VCUR" 2>&1) '$out'"
rmdir "$VRT"; rm -f "$VCUR"; run >/dev/null
# xreview r5: a marker left when a cycle completes without its chunk (the cursor already past every name) is cleared,
# so the next cycle's first failure gets its retry
touch -d '25 hours ago' "$VST"; printf '%s' '~~past-every-name' > "$VCUR"; printf '%s' "$firstname" > "$VRT"
out=$(run)
[ ! -e "$VRT" ] && [ ! -e "$VCUR" ] && case "$out" in *"verify: cycle complete"*) true ;; *) false ;; esac \
  && ok "a stale retry marker is cleared when the cycle completes" || bad "stale marker: retry=$(cat "$VRT" 2>&1) '$out'"
touch -d '25 hours ago' "$VST"; rm -f "$VCUR"   # the marker is NOT removed here: the cycle's completion must have done it
out=$(SHIM_FAIL_CHECKSUM=12 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
case "$out" in *"verify: rsync exit 12 on a chunk of 1 file(s), checked again next pass"*) ok "... and the next cycle's first failure is retried, not passed over" ;; *) bad "after a stale marker: '$out'" ;; esac
rm -f "$VRT"; run >/dev/null
# the time bound: a chunk slower than TRANSCRIPTS_VERIFY_CHUNK_S ends (timeout 124) and counts as a failure
touch -d '25 hours ago' "$VST"; rm -f "$VCUR" "$VRT"; t0=$SECONDS
out=$(SHIM_SLOW_CHECKSUM=8 TRANSCRIPTS_VERIFY_CHUNK_S=1 TRANSCRIPTS_VERIFY_CHUNK_MB=0 run)
case "$out" in *"verify: rsync exit 124 on a chunk of 1 file(s), checked again next pass"*) [ $(( SECONDS - t0 )) -lt 8 ] && ok "a chunk past its time bound is ended (exit 124) and retried, not waited out" || bad "time bound not enforced ($(( SECONDS - t0 )) s)" ;; *) bad "slow chunk: '$out'" ;; esac
rm -f "$VRT"; run >/dev/null
# the appends' failure does not block the chunk, unless the destination was out of reach
touch -d '25 hours ago' "$VST"; rm -f "$VCUR" "$TMP/rsync.args"
out=$(SHIM_FAIL_MAIN=23 run)
[ "$(ckcalls)" = 1 ] && case "$out" in "CHECK transcripts-push fail · FAILED: rsync exit 23"*"verify: "*"cycle complete"*) true ;; *) false ;; esac \
  && ok "an append failure (rsync 23) still lets the chunk run, and the line stays fail" || bad "append 23: ckcalls=$(ckcalls) '$out'"
touch -d '25 hours ago' "$VST"; rm -f "$TMP/rsync.args"
out=$(SHIM_FAIL_MAIN=255 run)
[ "$(ckcalls)" = 0 ] && case "$out" in *"verify: no chunk this pass (the destination was out of reach: rsync exit 255)"*) true ;; *) false ;; esac \
  && ok "the destination out of reach (255): no chunk, and the line says so" || bad "append 255: ckcalls=$(ckcalls) '$out'"
# the partial directory that cannot be made: the appends still run, the line warns
rm -rf "$PDIR_ROOT"; : > "$PDIR_ROOT"; line 2004 >> "$SRC/projA/s1.jsonl"; touch -d '1 minute ago' "$SRC/projA/s1.jsonl"; rm -f "$TMP/rsync.args"
out=$(run)
grep -qx -- "--append" "$TMP/rsync.args" && cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && case "$out" in "CHECK transcripts-push warn · "*"verify: cannot create the partial directory for $DEST, chunk not checked"*) true ;; *) false ;; esac \
  && ok "no partial directory for a chunk: the appends still ran (s1 is current), and the line warns" || bad "pdir blocked appends: '$out'"
rm -f "$PDIR_ROOT"; run >/dev/null
# a chunk list that cannot be built (sort fails) makes no progress and is said
mkdir -p "$TMP/sortbin"; REALSORT=$(command -v sort)
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = -k2 ] && exit 2; done\nexec "%s" "$@"\n' "$REALSORT" > "$TMP/sortbin/sort"; chmod +x "$TMP/sortbin/sort"
touch -d '25 hours ago' "$VST"; rm -f "$VCUR" "$TMP/rsync.args"
out=$(PATH="$TMP/sortbin:$TMP/bin:$PATH" bash "$TP")
[ "$(ckcalls)" = 0 ] && [ ! -e "$VCUR" ] && ! fresh_stamp && case "$out" in "CHECK transcripts-push warn · "*"verify: the chunk list could not be built, no progress this pass"*) true ;; *) false ;; esac \
  && ok "a failed sort: no chunk, no cursor, no stamp, and a warn" || bad "sort failure: '$out'"
run >/dev/null
# a cursor that cannot be removed (a directory there) at the end of a cycle is said
touch -d '25 hours ago' "$VST"; rm -f "$VCUR"; mkdir -p "$VCUR/x"
out=$(run)
case "$out" in "CHECK transcripts-push warn · "*"verify: the cursor could not be removed"*) ok "a cursor that cannot be removed: warn, said" ;; *) bad "cursor removal: '$out'" ;; esac
rm -rf "$VCUR"

# a file over the cap is never this tool's to copy: it does not hold the cycle up (xreview r2: else every pass would
# verify while that file stays big)
touch -d "25 hours ago" "$VST"
for i in $(seq 1 6000); do line "$i"; done > "$SRC/projA/big.jsonl"; touch -d '3 minutes ago' "$SRC/projA/big.jsonl"
out=$(TRANSCRIPTS_MAX_MB=1 run)
fresh_stamp && case "$out" in *"over 1 MB not copied (token item): projA/big.jsonl"*"cycle complete"*) true ;; *) false ;; esac \
  && ok "a cycle with a file over the cap completes and still names the file" || bad "over-cap cycle: '$out'"
rm -f "$TMP/rsync.args"; TRANSCRIPTS_MAX_MB=1 run >/dev/null
[ "$(ckcalls)" = 0 ] && ok "with that file still over the cap, the next pass only appends" || bad "over-cap lockout: $(tr '\n' ' ' < "$TMP/rsync.args")"
rm -f "$SRC/projA/big.jsonl" "$DEST/projA/big.jsonl"
# TRANSCRIPTS_VERIFY_H=0: never, even with no stamp; a symlinked stamp is never followed
rm -f "$VST" "$TMP/rsync.args"; out=$(TRANSCRIPTS_VERIFY_H=0 run)
[ "$(ckcalls)" = 0 ] && [ ! -e "$VST" ] && ok "TRANSCRIPTS_VERIFY_H=0: no cycle, no stamp" || bad "VERIFY_H=0: $(tr '\n' ' ' < "$TMP/rsync.args")"
echo keep > "$TMP/vtarget"; ln -s "$TMP/vtarget" "$VST"; out=$(run)
[ "$(cat "$TMP/vtarget")" = keep ] && [ -f "$VST" ] && [ ! -L "$VST" ] && ok "a symlinked stamp: a cycle runs and replaces the link, its target untouched" || bad "symlink stamp: target=$(cat "$TMP/vtarget") '$out'"
# the default mode never verifies (no --checksum), stamp or no stamp
rm -f "$VST" "$TMP/rsync.args"; echo '{"n":4}' >> "$SRC/projA/fresh.jsonl"; touch -d '2 minutes ago' "$SRC/projA/fresh.jsonl"
out=$(TRANSCRIPTS_APPEND=0 TRANSCRIPTS_QUIET_S=0 run)
grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ! grep -qx -- "--checksum" "$TMP/rsync.args" && [ ! -e "$VST" ] && ok "TRANSCRIPTS_APPEND=0 is the default mode: no --checksum, no stamp" || bad "APPEND=0 flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
# the settings themselves
for v in yes 2 true " 1" -1 ""; do
  out=$(TRANSCRIPTS_APPEND="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_APPEND must be 0 or 1 (got '$v') · "*) ok "TRANSCRIPTS_APPEND='$v' is a fail line" ;; *) bad "bad mode '$v': '$out'" ;; esac
done
for v in x 0 -1 "" 010 12345; do
  out=$(TRANSCRIPTS_VERIFY_CHUNK_S="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_VERIFY_CHUNK_S must be a whole number of seconds, 1-9999, no leading zero (got '$v') · "*) ok "TRANSCRIPTS_VERIFY_CHUNK_S='$v' is a fail line" ;; *) bad "bad CHUNK_S '$v': '$out'" ;; esac
done
for v in x -1 "" 010 1234567; do
  out=$(TRANSCRIPTS_VERIFY_CHUNK_MB="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_VERIFY_CHUNK_MB must be a whole number of MB, 0-999999, no leading zero (got '$v') · "*) ok "TRANSCRIPTS_VERIFY_CHUNK_MB='$v' is a fail line" ;; *) bad "bad CHUNK '$v': '$out'" ;; esac
done
for v in x -1 "" 12345 010 08 00; do
  out=$(TRANSCRIPTS_VERIFY_H="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_VERIFY_H must be a whole number of hours, 0-9999, no leading zero (got '$v') · "*) ok "TRANSCRIPTS_VERIFY_H='$v' is a fail line" ;; *) bad "bad VERIFY_H '$v': '$out'" ;; esac
done

echo "passed $PASS failed $FAIL"
[ "$FAIL" -eq 0 ]
