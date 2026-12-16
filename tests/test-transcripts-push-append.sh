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
# the whole file cannot write fewer bytes than the file holds. SHIM_FAIL=<rc> makes it fail without running rsync.
export SHIMDIR="$TMP" REALRSYNC="$(command -v rsync)"; mkdir -p "$TMP/bin"
cat > "$TMP/bin/rsync" <<'SHIM'
#!/bin/sh
for a in "$@"; do printf '%s\n' "$a"; done >> "$SHIMDIR/rsync.args"; echo >> "$SHIMDIR/rsync.args"
[ -z "${SHIM_FAIL:-}" ] || exit "$SHIM_FAIL"
w0=$(awk '/^wchar:/{print $2}' /proc/$$/io)
"$REALRSYNC" "$@"; rc=$?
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

# ---- the verify pass (xreview #474 r1) ----
# due (stamp 25 h old): whole-file checksums, the default mode's copy, the two wrong copies replaced by a new file each
touch -d '25 hours ago' "$VST"; rm -f "$TMP/rsync.args"; ino4=$(stat -c %i "$DEST/projA/s4.jsonl")
out=$(run); rc=$?
grep -qx -- "--checksum" "$TMP/rsync.args" && grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ! grep -qx -- "--append-verify" "$TMP/rsync.args" && ! grep -qx -- "--append" "$TMP/rsync.args" \
  && ok "verify pass: rsync runs --checksum with the partial directory, no --append or --append-verify" || bad "verify flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
cmp -s "$SRC/projA/s3.jsonl" "$DEST/projA/s3.jsonl" && cmp -s "$SRC/projA/s4.jsonl" "$DEST/projA/s4.jsonl" && cmp -s "$SRC/projA/s2.jsonl" "$DEST/projA/s2.jsonl" \
  && ok "verify pass: the longer copy, the same-size wrong copy and the wrong-start copy now equal their sources" || bad "verify pass did not repair: '$out'"
[ "$(stat -c %i "$DEST/projA/s4.jsonl")" != "$ino4" ] && ok "verify pass: a repaired file is a new file renamed over the old (a reader never sees a mix)" || bad "verify repaired in place"
case "$out" in "CHECK transcripts-push ok · "*"verify pass (whole-file checksums): "*" replaced or updated"*) ok "verify pass: the line says so" ;; *) bad "verify line: '$out'" ;; esac
[ -n "$(find "$VST" -maxdepth 0 -mmin -1)" ] && ok "verify pass: a complete pass renews the stamp" || bad "stamp not renewed"
rm -f "$TMP/rsync.args"; out=$(run)
grep -qx -- "--append" "$TMP/rsync.args" && ok "after a verify pass the next pass appends again" || bad "next pass flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
# no stamp at all: due
rm -f "$VST" "$TMP/rsync.args"; out=$(run)
grep -qx -- "--checksum" "$TMP/rsync.args" && [ -f "$VST" ] && ok "no stamp: the pass verifies and writes one" || bad "no stamp: $(tr '\n' ' ' < "$TMP/rsync.args")"
# a verify pass that fails does not renew the stamp; the next pass verifies again
touch -d '25 hours ago' "$VST"; echo '{"n":3}' >> "$SRC/projA/fresh.jsonl"
out=$(SHIM_FAIL=12 run)
[ -z "$(find "$VST" -maxdepth 0 -mmin -1)" ] && case "$out" in *"verify pass did not cover every file"*) true ;; *) false ;; esac \
  && ok "a failed verify pass keeps the old stamp and says so" || bad "failed verify: '$out' stamp=$(stat -c %y "$VST")"
rm -f "$TMP/rsync.args"; run >/dev/null
grep -qx -- "--checksum" "$TMP/rsync.args" && ok "after a failed verify pass the next pass verifies again" || bad "re-verify flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
# a file over the cap is never this tool's to copy: it does not keep the verify pass due (xreview r2: else every pass
# would verify, copying whole files, while that file stays big)
touch -d "25 hours ago" "$VST"
for i in $(seq 1 6000); do line "$i"; done > "$SRC/projA/big.jsonl"; touch -d '3 minutes ago' "$SRC/projA/big.jsonl"
out=$(TRANSCRIPTS_MAX_MB=1 run)
[ -n "$(find "$VST" -maxdepth 0 -mmin -1)" ] && case "$out" in *"over 1 MB not copied (token item): projA/big.jsonl"*"verify pass (whole-file checksums)"*) true ;; *) false ;; esac \
  && ok "a verify pass with a file over the cap renews the stamp and still names the file" || bad "over-cap verify: '$out'"
rm -f "$TMP/rsync.args"; TRANSCRIPTS_MAX_MB=1 run >/dev/null
grep -qx -- "--append" "$TMP/rsync.args" && ok "with that file still over the cap, the next pass appends (no verify lockout)" || bad "over-cap lockout: $(tr '\n' ' ' < "$TMP/rsync.args")"
rm -f "$SRC/projA/big.jsonl" "$DEST/projA/big.jsonl"
# the verify pass is ONE rsync over the whole list, whatever the batch size and the budget (xreview r2: a budget-cut
# verify restarting from the top could starve the files at the end); an append pass with the same settings batches
for i in 5 6 7 8; do line "$i" >> "$SRC/projA/s$i.jsonl"; touch -d '2 minutes ago' "$SRC/projA/s$i.jsonl"; done
touch -d "25 hours ago" "$VST"; rm -f "$TMP/rsync.args"
out=$(TRANSCRIPTS_BATCH_MB=0 TRANSCRIPTS_PASS_BUDGET_S=1 run)
calls=$(grep -c -- "^--files-from=" "$TMP/rsync.args")
[ "$calls" = 1 ] && [ -n "$(find "$VST" -maxdepth 0 -mmin -1)" ] && ok "a verify pass is one rsync (batch 0 MB, budget 1 s: 1 call) and renews the stamp" || bad "verify batches: $calls calls '$out'"
for i in 5 6 7 8; do line 9 >> "$SRC/projA/s$i.jsonl"; touch -d '1 minute ago' "$SRC/projA/s$i.jsonl"; done
rm -f "$TMP/rsync.args"; TRANSCRIPTS_BATCH_MB=0 run >/dev/null
calls=$(grep -c -- "^--files-from=" "$TMP/rsync.args")
[ "$calls" -gt 1 ] && ok "control: an append pass with batch 0 MB makes one rsync per file ($calls calls)" || bad "append batches: $calls calls"
# TRANSCRIPTS_VERIFY_H=0: never, even with no stamp; a symlinked stamp is never followed
rm -f "$VST" "$TMP/rsync.args"; out=$(TRANSCRIPTS_VERIFY_H=0 run)
grep -qx -- "--append" "$TMP/rsync.args" && [ ! -e "$VST" ] && ok "TRANSCRIPTS_VERIFY_H=0: no verify pass, no stamp" || bad "VERIFY_H=0: $(tr '\n' ' ' < "$TMP/rsync.args")"
echo keep > "$TMP/vtarget"; ln -s "$TMP/vtarget" "$VST"; out=$(run)
[ "$(cat "$TMP/vtarget")" = keep ] && [ -f "$VST" ] && [ ! -L "$VST" ] && ok "a symlinked stamp: the pass verifies and replaces the link, its target untouched" || bad "symlink stamp: target=$(cat "$TMP/vtarget") '$out'"
# the default mode never verifies (no --checksum), stamp or no stamp
rm -f "$VST" "$TMP/rsync.args"; echo '{"n":4}' >> "$SRC/projA/fresh.jsonl"; touch -d '2 minutes ago' "$SRC/projA/fresh.jsonl"
out=$(TRANSCRIPTS_APPEND=0 TRANSCRIPTS_QUIET_S=0 run)
grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ! grep -qx -- "--checksum" "$TMP/rsync.args" && [ ! -e "$VST" ] && ok "TRANSCRIPTS_APPEND=0 is the default mode: no --checksum, no stamp" || bad "APPEND=0 flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
# the settings themselves
for v in yes 2 true " 1" -1 ""; do
  out=$(TRANSCRIPTS_APPEND="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_APPEND must be 0 or 1 (got '$v') · "*) ok "TRANSCRIPTS_APPEND='$v' is a fail line" ;; *) bad "bad mode '$v': '$out'" ;; esac
done
for v in x -1 "" 12345 010 08 00; do
  out=$(TRANSCRIPTS_VERIFY_H="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_VERIFY_H must be a whole number of hours, 0-9999, no leading zero (got '$v') · "*) ok "TRANSCRIPTS_VERIFY_H='$v' is a fail line" ;; *) bad "bad VERIFY_H '$v': '$out'" ;; esac
done

echo "passed $PASS failed $FAIL"
[ "$FAIL" -eq 0 ]
