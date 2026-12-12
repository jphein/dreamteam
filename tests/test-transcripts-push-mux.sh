#!/usr/bin/env bash
# dreamteam tests — scripts/transcripts-push.sh opens ONE ssh login per run (scripts/lib/ssh-mux.sh), Flow row fca5321c.
# A stub ssh on PATH-by-setting (TRANSCRIPTS_SSH) models a ControlMaster: a socket FILE stands for a live master, and
# every invocation is logged as master / login (a NEW connection) / shared (rides the ControlPath) / exit.
# Seams for the mutant runner (tests/perturb-transcripts-push-mux.sh): TP (the script), TRANSCRIPTS_MUX_LIB (the lib).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TP="${TP:-$ROOT/scripts/transcripts-push.sh}"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "$T"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
export HOME="$T/home" XDG_STATE_HOME="$T/state" XDG_RUNTIME_DIR="$T/xrd" DREAMTEAM_CHECKS_DIR="$T/checks" \
       DREAMTEAM_CHECK_HOST=familiar CLAUDE_PLUGIN_ROOT="$ROOT" TRANSCRIPTS_SRC="$T/src" TRANSCRIPTS_QUIET_S=0 \
       TRANSCRIPTS_MIN_FREE_GB=0 TRANSCRIPTS_BATCH_MB=1 MUX_CTL_SECS=2 MUX_CLIENT_SECS=3
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$T/src/p" "$T/remote/t" "$T/login" "$T/log" "$T/bin"
ST="$XDG_STATE_HOME/dreamteam"; NS="$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux"
[ -z "${TRANSCRIPTS_MUX_LIB:-}" ] || export TRANSCRIPTS_MUX_LIB

# --- the stub: models ssh, runs the remote command through a real shell in $T/login (as the transcripts-push suite's shssh)
cat > "$T/bin/mssh" <<STUB
#!/bin/bash
T="$T"
args=("\$@"); cp=""; cm=""; ctl=""; f=""; i=0; n=\$#
while [ \$i -lt \$n ]; do a="\${args[\$i]}"
  case "\$a" in
    -o) v="\${args[\$((i+1))]}"; case "\$v" in ControlPath=*) cp=\${v#ControlPath=};; ControlMaster=*) cm=\${v#ControlMaster=};; esac; i=\$((i+2)); continue;;
    -O) ctl="\${args[\$((i+1))]}"; i=\$((i+2)); continue;;
    -f) f=1;; --) i=\$((i+1)); break;;
    -*) ;;
    *) break;;
  esac
  i=\$((i+1))
done
rest=("\${args[@]:\$i}")        # host, then the remote command
echo "\$*" >> "\$T/log/calls"
if [ -n "\$ctl" ]; then
  case "\$ctl" in
    check) [ -n "\${MSSH_CHECK_HANG:-}" ] && exec sleep 30; [ -n "\${MSSH_CHECK_FAIL:-}" ] && exit 255; [ -n "\$cp" ] && [ -e "\$cp" ] && { : > "\$cp.checked"; exit 0; }; exit 255;;
    exit) echo exit >> "\$T/log/logins"; [ -n "\${MSSH_EXIT_HANG:-}" ] && exec sleep 30; rm -f "\$cp" "\$cp.checked"; exit 0;;
  esac; exit 255
fi
if [ -n "\$f" ]; then   # the master open
  if [ -n "\${MSSH_FAIL_MASTER:-}" ]; then echo masterfail >> "\$T/log/logins"; exit 255; fi
  [ "\$cm" = yes ] || echo badmaster >> "\$T/log/logins"
  echo master >> "\$T/log/logins"; : > "\$cp"; exit 0
fi
if [ -n "\$cp" ]; then
  [ "\$cm" = no ] || echo badrole >> "\$T/log/logins"
  if [ -e "\$cp" ]; then
    [ -e "\$cp.checked" ] || echo premature >> "\$T/log/logins"
    echo shared >> "\$T/log/logins"
    [ -n "\${MSSH_DIE_AFTER:-}" ] && [ "\$(grep -c '^shared' "\$T/log/logins")" -ge "\$MSSH_DIE_AFTER" ] && rm -f "\$cp"
  else echo login >> "\$T/log/logins"; fi
else echo login >> "\$T/log/logins"; fi
cmd="\${rest[*]:1}"
PATH=/usr/bin:/bin; export PATH
cd "\$T/login" && exec sh -c "\$cmd"
STUB
chmod +x "$T/bin/mssh"
lg() { grep -c "^$1\$" "$T/log/logins" 2>/dev/null || true; }
mkfiles() { for n in $(seq 1 "$1"); do head -c 1100000 /dev/zero | tr '\0' x > "$T/src/p/s$n.jsonl"; done; }
reset() { : > "$T/log/logins"; : > "$T/log/calls"; rm -rf "$T/remote/t"; mkdir -p "$T/remote/t"; rm -rf "$XDG_RUNTIME_DIR"; mkdir -p "$XDG_RUNTIME_DIR"; }
run() { OUT=$(TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>"$T/err"); RC=$?; }
nsempty() { [ -z "$(ls -A "$NS" 2>/dev/null)" ]; }

DEST="far:$T/remote/t"
bash "$TP" --init "$DEST" >/dev/null 2>&1; touch -d '1 hour ago' "$ST/transcripts-push.cut"
mkfiles 30
WANT="CHECK transcripts-push ok · 30 transcripts changed since the cut, all at $DEST (30 copied this pass) · every 10 min, owner Sen"

# ===== 1. the head: ONE login for the whole run
reset; run
chk "one run, 30 batches: exactly ONE master, ZERO own logins, every other call rides it (probe, mkdir, find, df, 30 rsync)" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$(lg login)" = 0 ] && [ "$(lg shared)" -ge 34 ]'
chk "the CHECK line is exactly what it was without the mux" '[ "$OUT" = "$WANT" ]'
chk "the master: ControlMaster=yes, ControlPersist=no, keepalives, -f, and a remote sleep PAST the unit's TimeoutStartSec" \
    'grep -q -- "-o ControlMaster=yes -o ControlPersist=no -o ServerAliveInterval=15 -o ServerAliveCountMax=4 .* -f -- far sleep [0-9]*\$" "$T/log/calls" \
     && sl=$(sed -n "s/.* -f -- far sleep \([0-9]*\)\$/\1/p" "$T/log/calls" | head -1) \
     && tm=$(sed -n "s/^TimeoutStartSec=\([0-9]*\)min\$/\1/p" "$ROOT/systemd/dreamteam-transcripts-push.service") \
     && [ -n "$tm" ] && [ "$sl" -gt $((tm * 60)) ]'
chk "no client shares before a good -O check, and every client is ControlMaster=no (the stub checks each call)" '[ "$(lg premature)" = 0 ] && [ "$(lg badrole)" = 0 ] && [ "$(lg badmaster)" = 0 ]'
chk "the EXIT trap closes the master once and the run dir is gone" '[ "$(lg exit)" = 1 ] && nsempty && [ -d "$NS" ]'
chk "the rsync -e string carries the ControlPath and stays free of spaces in paths" \
    'grep "rsync --server" "$T/log/calls" | head -1 | grep -q "ControlMaster=no -o ControlPath=$NS/run\.[A-Za-z0-9]*/m " && ! printf %s "$NS" | grep -q "[^A-Za-z0-9/._-]"'
chk "the files arrived" '[ "$(find "$T/remote/t" -name "*.jsonl" | wc -l)" = 30 ]'
LOGINS_HEAD=$(( $(lg login) + $(lg master) ))

# ===== 2. the master cannot open: today's behaviour, same line
reset; MSSH_FAIL_MASTER=1 run
chk "fallback (the master cannot open): every call its own login (>=34), no ControlPath anywhere after, run ok" \
    '[ "$RC" = 0 ] && [ "$(lg masterfail)" = 1 ] && [ "$(lg shared)" = 0 ] && [ "$(lg login)" -ge 34 ] && ! grep -v -- "-f -- far sleep\| -O " "$T/log/calls" | grep -q ControlPath'
chk "fallback: the CHECK line is exactly the same and the dir is gone" '[ "$OUT" = "$WANT" ] && nsempty'
chk "fallback says so once on stderr" '[ "$(grep -c "no shared ssh master this run" "$T/err")" = 1 ]'
reset; MSSH_CHECK_FAIL=1 run
chk "a master whose -O check fails is never shared (premature/shared 0), the run goes on with own logins" '[ "$RC" = 0 ] && [ "$(lg shared)" = 0 ] && [ "$(lg login)" -ge 34 ] && [ "$OUT" = "$WANT" ] && nsempty'
reset; s0=$(date +%s); MSSH_CHECK_HANG=1 run; s1=$(date +%s)
chk "a master that never answers -O check cannot hang the run (timeout)" '[ "$RC" = 0 ] && [ $((s1-s0)) -lt 25 ] && [ "$(lg shared)" = 0 ] && [ "$OUT" = "$WANT" ]'
reset; s0=$(date +%s); MSSH_EXIT_HANG=1 run; s1=$(date +%s)
chk "a master that stalls on -O exit cannot hang the EXIT trap, the dir is still removed" '[ "$RC" = 0 ] && [ $((s1-s0)) -lt 25 ] && nsempty'
reset; MSSH_DIE_AFTER=5 run
chk "the master dying mid-run: later calls open their own logins, every client still ControlMaster=no, line unchanged" \
    '[ "$RC" = 0 ] && [ "$(lg shared)" = 5 ] && [ "$(lg login)" -ge 29 ] && [ "$(lg badrole)" = 0 ] && [ "$OUT" = "$WANT" ]'

# ===== 3. a local destination opens no master at all
mkdir -p "$T/mnt/t"; bash "$TP" --set-dest "$T/mnt/t" >/dev/null 2>&1; reset
OUT=$(TRANSCRIPTS_MOUNT="$T/mnt" TRANSCRIPTS_MOUNTPOINT_CMD=true TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>"$T/err"); RC=$?
chk "a local destination: no ssh call at all, no namespace created, same ok line" '[ "$RC" = 0 ] && [ ! -s "$T/log/calls" ] && [ ! -e "$NS" ] && case "$OUT" in "CHECK transcripts-push ok · 30 transcripts changed since the cut, all at $T/mnt/t (30 copied this pass)"*) true;; *) false;; esac'
bash "$TP" --set-dest "$DEST" >/dev/null 2>&1

# ===== 4. the namespace and the path
reset; mkdir -p "$T/elsewhere"; chmod 700 "$T/elsewhere"; ln -s "$T/elsewhere" "$NS"; run
chk "a namespace that is a symlink = no mux, nothing created through it, the run is ok" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ -z "$(ls -A "$T/elsewhere")" ] && [ "$OUT" = "$WANT" ] && ! grep -q ControlPath "$T/log/calls"'
reset; mkdir -p "$NS"; chmod 777 "$NS"; run
chk "a namespace that is ours but not 0700 = no mux, nothing created in it" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && nsempty && [ "$OUT" = "$WANT" ] && ! grep -q ControlPath "$T/log/calls"'
reset; mkdir -p "$T/x y"; OUT=$(XDG_RUNTIME_DIR="$T/x y" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a base with a space (rsync re-parses -e) = no master, the run is ok, -e untouched" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && ! grep -q ControlPath "$T/log/calls" && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/x y/dreamteam-transcripts-push-mux" 2>/dev/null)" ]'
LB="$T/$(printf 'd%.0s' $(seq 1 60))/$(printf 'e%.0s' $(seq 1 20))"; reset; mkdir -p "$LB"
OUT=$(XDG_RUNTIME_DIR="$LB" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a socket path over 80 chars = no master, the run is ok" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && ! grep -q ControlPath "$T/log/calls" && [ "$OUT" = "$WANT" ]'
reset; OUT=$(env -u XDG_RUNTIME_DIR TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "no XDG_RUNTIME_DIR: the base is \$HOME/.cache, one master" '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$(lg login)" = 0 ] && [ -d "$HOME/.cache/dreamteam-transcripts-push-mux" ] && [ -z "$(ls -A "$HOME/.cache/dreamteam-transcripts-push-mux")" ]'
rm -rf "$HOME/.cache"

# ===== 5. a killed run: its dir stays until it is old, and only then, and only inside the namespace
reset; mkdir -p "$T/fakebin"
printf '#!/bin/sh\necho $$ > "%s/rsync.pid"; sleep 30\n' "$T" > "$T/fakebin/rsync"; chmod +x "$T/fakebin/rsync"
rm -f "$T/rsync.pid"
PATH="$T/fakebin:$PATH" TRANSCRIPTS_SSH="$T/bin/mssh" setsid bash "$TP" >/dev/null 2>&1 & KP=$!
for i in $(seq 1 50); do [ -s "$T/rsync.pid" ] && break; sleep 0.2; done
kill -9 "$KP" 2>/dev/null; kill "$(cat "$T/rsync.pid" 2>/dev/null)" 2>/dev/null; wait "$KP" 2>/dev/null
LEFT=$(find "$NS" -mindepth 1 -maxdepth 1 -type d -name 'run.*' 2>/dev/null)
chk "a SIGKILLed run cannot run its trap: its master dir is still there" '[ -n "$LEFT" ] && [ "$(lg exit)" = 0 ]'
rm -f "$ST/transcripts-push.lock"
run
chk "the next run (dir 1 minute old) does not take it" '[ -d "$LEFT" ]'
mkdir -p "$NS/run.MID" "$NS/run.NEW" "$NS/keep.OLD" "$XDG_RUNTIME_DIR/run.OLD" "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux.backup"; : > "$NS/run.FILE"; ln -s "$T/elsewhere" "$NS/run.LINK"
touch -d '20 minutes ago' "$NS/run.MID"; touch -d '2 hours ago' "$LEFT" "$NS/keep.OLD" "$XDG_RUNTIME_DIR/run.OLD" "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux.backup" "$NS/run.FILE"; touch -h -d '2 hours ago' "$NS/run.LINK"
run
chk "after the master's own sleep has run out (2 h) the old run.* dir is reclaimed" '[ ! -e "$LEFT" ]'
chk "...but not a 20 min old one (its master may still be up), a fresh one, a name other than run.*, a file, a symlink, nor anything beside the namespace" \
    '[ -d "$NS/run.MID" ] && [ -d "$NS/run.NEW" ] && [ -d "$NS/keep.OLD" ] && [ -e "$NS/run.FILE" ] && [ -L "$NS/run.LINK" ] && [ -d "$XDG_RUNTIME_DIR/run.OLD" ] && [ -d "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux.backup" ] && [ -d "$T/elsewhere" ]'
chk "the run that reclaimed still shared one master and finished ok" '[ "$RC" = 0 ] && [ "$(lg login)" = 0 ]'

# ===== 6. a run stopped by TERM still closes its master (the trap is combined, not replaced)
reset; rm -f "$T/rsync.pid" "$ST/transcripts-push.lock"
PATH="$T/fakebin:$PATH" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" >/dev/null 2>&1 & KP=$!
for i in $(seq 1 50); do [ -s "$T/rsync.pid" ] && break; sleep 0.2; done
kill -TERM "$KP" 2>/dev/null; kill "$(cat "$T/rsync.pid" 2>/dev/null)" 2>/dev/null; wait "$KP" 2>/dev/null
chk "a run stopped by TERM: the master is closed (-O exit) and the run dir is gone" '[ "$(lg exit)" = 1 ] && nsempty'

echo "----"; echo "transcripts-push-mux: $PASS passed, $FAIL failed (logins on the head: $LOGINS_HEAD; master+login total)"
[ "$FAIL" -eq 0 ]
