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
# a logging rsync: records its arguments (one per line, a blank line between calls), then runs the real one
REALRSYNC="$(command -v rsync)"; mkdir -p "$TMP/bin"
printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done >> "%s/rsync.args"\necho >> "%s/rsync.args"\nexec "%s" "$@"\n' "$TMP" "$TMP" "$REALRSYNC" > "$TMP/bin/rsync"
chmod +x "$TMP/bin/rsync"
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
grep -qx -- "--no-whole-file" "$TMP/rsync.args" && grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ! grep -qx -- "--append-verify" "$TMP/rsync.args" \
  && ok "default mode: rsync runs --partial-dir --no-whole-file, no --append-verify" || bad "default flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
grep -qx -- "--max-size=300M" "$TMP/rsync.args" && ok "default mode: the 300 MB cap reaches rsync" || bad "default cap: $(grep max-size "$TMP/rsync.args")"
[ -d "$PDIR_ROOT" ] && ok "default mode: the partial directory exists" || bad "default mode made no partial dir"
ino0=$(stat -c %i "$DEST/projA/s1.jsonl")
line 2001 >> "$SRC/projA/s1.jsonl"; touch -d '9 minutes ago' "$SRC/projA/s1.jsonl"
TRANSCRIPTS_QUIET_S=0 run >/dev/null
ino1=$(stat -c %i "$DEST/projA/s1.jsonl")
cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && [ "$ino0" != "$ino1" ] && ok "control: the default mode replaced the grown file with a new copy (inode $ino0 -> $ino1)" \
  || bad "control: default mode inode $ino0 -> $ino1, equal=$(cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && echo yes || echo no)"
# the quiet period of the default mode: a file changed just now waits
echo '{"n":1}' > "$SRC/projA/fresh.jsonl"
out=$(run); case "$out" in *"1 still being written, left for the next pass: projA/fresh.jsonl"*) ok "default mode: the 120 s quiet period still holds a fresh file back" ;; *) bad "default quiet: '$out'" ;; esac
[ ! -e "$DEST/projA/fresh.jsonl" ] && ok "default mode: the fresh file is not at the destination" || bad "default mode sent the fresh file"

# ---- append mode ----
export TRANSCRIPTS_APPEND=1
rm -rf "$PDIR_ROOT"; rm -f "$TMP/rsync.args"
line 2002 >> "$SRC/projA/s1.jsonl"; touch -d '8 minutes ago' "$SRC/projA/s1.jsonl"
ino2=$(stat -c %i "$DEST/projA/s1.jsonl"); sz2=$(stat -c %s "$DEST/projA/s1.jsonl")
out=$(run); rc=$?
ino3=$(stat -c %i "$DEST/projA/s1.jsonl")
[ "$rc" = 0 ] && cmp -s "$SRC/projA/s1.jsonl" "$DEST/projA/s1.jsonl" && [ "$ino2" = "$ino3" ] \
  && ok "append mode: the grown transcript is updated IN PLACE (inode $ino2 kept, content equal)" || bad "append in place: rc=$rc inode $ino2 -> $ino3 '$out'"
grep -qx -- "--append-verify" "$TMP/rsync.args" && ! grep -q -- "^--partial-dir" "$TMP/rsync.args" && ! grep -qx -- "--no-whole-file" "$TMP/rsync.args" \
  && ok "append mode: rsync runs --append-verify, without --partial-dir or --no-whole-file" || bad "append flags: $(tr '\n' ' ' < "$TMP/rsync.args")"
[ ! -e "$PDIR_ROOT" ] && ok "append mode: no partial directory is created" || bad "append mode created $PDIR_ROOT"
grep -qx -- "--max-size=999999M" "$TMP/rsync.args" && ok "append mode: the cap is lifted (999999 MB reaches rsync)" || bad "append cap: $(grep max-size "$TMP/rsync.args")"
case "$out" in *"fresh.jsonl"*"still being written"*|*"still being written"*"fresh.jsonl"*) bad "append mode held the fresh file back: '$out'" ;;
  *) [ -f "$DEST/projA/fresh.jsonl" ] && ok "append mode: no quiet period by default (a file changed just now is sent)" || bad "append quiet: fresh not sent: '$out'" ;; esac
# only the tail is written: the destination file's head is never rewritten (the bytes before the old size are the old bytes,
# and the write count of this pass is about the tail, not the file)
head -c "$sz2" "$DEST/projA/s1.jsonl" | cmp -s - <(head -c "$sz2" "$SRC/projA/s1.jsonl") && ok "append mode: the old part is unchanged and the tail follows it" || bad "append head differs"
# a given value still wins in append mode
rm -f "$TMP/rsync.args"; echo '{"n":2}' >> "$SRC/projA/fresh.jsonl"; line 2003 >> "$SRC/projA/s1.jsonl"; touch -d "7 minutes ago" "$SRC/projA/s1.jsonl"
out=$(TRANSCRIPTS_MAX_MB=50 TRANSCRIPTS_QUIET_S=120 run)
grep -qx -- "--max-size=50M" "$TMP/rsync.args" && ok "append mode: TRANSCRIPTS_MAX_MB still sets a cap when given" || bad "given cap: $(grep max-size "$TMP/rsync.args" 2>/dev/null)"
case "$out" in *"still being written, left for the next pass: projA/fresh.jsonl"*) ok "append mode: TRANSCRIPTS_QUIET_S still holds a fresh file back when given" ;; *) bad "given quiet: '$out'" ;; esac
# rsync's whole-file resend: a destination copy whose START differs (shorter, other bytes) ends equal to the source
printf '{"n":0,"other":"start"}\n' > "$DEST/projA/s2.jsonl"
for i in $(seq 1 50); do line "$i"; done > "$SRC/projA/s2.jsonl"; touch -d '5 minutes ago' "$SRC/projA/s2.jsonl"
run >/dev/null
cmp -s "$SRC/projA/s2.jsonl" "$DEST/projA/s2.jsonl" && ok "append mode: a destination copy with a different start is resent whole by rsync (ends equal)" || bad "verify fallback: not equal"
# rsync's --append rule, stated as a limit: a destination copy the same size or LONGER is left as it is
for i in $(seq 1 60); do line "$i"; done > "$DEST/projA/s3.jsonl"
for i in $(seq 1 10); do line "$i"; done > "$SRC/projA/s3.jsonl"; touch -d '4 minutes ago' "$SRC/projA/s3.jsonl"
want=$(sha256sum < "$DEST/projA/s3.jsonl"); run >/dev/null
[ "$(sha256sum < "$DEST/projA/s3.jsonl")" = "$want" ] && ok "append mode: a longer destination copy is left as it is (documented limit)" || bad "longer dest copy was changed"
# the mode setting itself
for v in yes 2 true " 1" -1; do
  out=$(TRANSCRIPTS_APPEND="$v" run); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_APPEND must be 0 or 1 (got '$v') · "*) ok "TRANSCRIPTS_APPEND='$v' is a fail line" ;; *) bad "bad mode '$v': '$out'" ;; esac
done
rm -f "$TMP/rsync.args"
out=$(TRANSCRIPTS_APPEND=0 TRANSCRIPTS_QUIET_S=0 run)
grep -q -- "^--partial-dir=" "$TMP/rsync.args" && ok "TRANSCRIPTS_APPEND=0 is the default mode" || bad "APPEND=0 flags: $(tr '\n' ' ' < "$TMP/rsync.args")"

echo "passed $PASS failed $FAIL"
[ "$FAIL" -eq 0 ]
