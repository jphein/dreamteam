#!/usr/bin/env bash
# dreamteam tests — scripts/transcripts-push.sh opens ONE ssh login per run (scripts/lib/ssh-mux.sh), Flow row fca5321c.
# A stub ssh on PATH-by-setting (TRANSCRIPTS_SSH) models a ControlMaster: a socket FILE stands for a live master, and
# every invocation is logged as master / login (a NEW connection) / shared (rides the ControlPath) / exit.
# Seams for the mutant runner (tests/perturb-transcripts-push-mux.sh): TP (the script), TRANSCRIPTS_MUX_LIB (the lib).
set -uo pipefail
umask 077   # the namespaces and bases the suite makes are private, as XDG_RUNTIME_DIR is (the lib refuses a group-writable base)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TP="${TP:-$ROOT/scripts/transcripts-push.sh}"
# The sockets live under a SHORT root (MUX_ROOT), so T may be as long as a per-job TMPDIR makes it (Flow 923f96dd: a
# base under mktemp passed the lib's 80-char rule and no run got a master). MR holds only the suite's socket dirs;
# it is /tmp because a short path is the point, and the trap removes it.
# The base must also be one the library TRUSTS (Flow 4ea25294): a gate's TMPDIR, made with mkdir under umask 0002, is
# 0775, and a base with a group-writable ancestor gets no mux at all (33/24 and 34 logins on the gate hosts). The
# helper asks the library's own mux_trusted and falls back to /tmp with a NOTE line.
. "$ROOT/tests/lib/trusted-tmp.sh"
TPAR="$(trusted_tmp_parent "${TMPDIR:-/tmp}")" || { echo "FAIL: no temp parent ssh-mux trusts (TMPDIR and /tmp both refused)"; exit 1; }
T="$(mktemp -d "$TPAR/pm.XXXXXX")"; MR="$(mktemp -d /tmp/dtm.XXXXXX)"
# the /tmp fallback is shared with real runs of this user (xreview r1 and r2 of 569). fb_track records a namespace only
# if it does not exist yet (one that does is never ours to remove), and the root only if it is absent at that look;
# fb_clean removes the recorded namespaces and then the root, empty only. A run that makes the same root between the
# look and our run could see its EMPTY root removed; a namespace is the sha of a fresh mktemp base, so another run
# using one of ours is not a case. INT and TERM end the suite (130/143); cleanup is the one EXIT handler, and it ends a
# background run of the script under test (KP) before removing its dirs.
FBL=""; FBROOT=""
fb_track() { [ -e "$1" ] || FBL="$FBL $1"; [ -e "${1%/*}" ] || FBROOT="${1%/*}"; }
fb_clean() { local n; for n in $FBL; do rm -rf -- "$n"; done; FBL=""; [ -z "$FBROOT" ] || rmdir -- "$FBROOT" 2>/dev/null; FBROOT=""; }
on_exit() { [ -z "${KP:-}" ] || { kill -TERM "$KP" 2>/dev/null; wait "$KP" 2>/dev/null; }
  chmod -R u+rwx "$T" "$MR" 2>/dev/null; rm -rf -- "$T" "$MR"; fb_clean; [ -z "${XB:-}" ] || rm -rf -- "$XB"; }
trap on_exit EXIT; trap 'exit 130' INT; trap 'exit 143' TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
export HOME="$T/home" XDG_STATE_HOME="$T/state" XDG_RUNTIME_DIR="$T/xrd" DREAMTEAM_CHECKS_DIR="$T/checks" \
       DREAMTEAM_CHECK_HOST=familiar CLAUDE_PLUGIN_ROOT="$ROOT" TRANSCRIPTS_SRC="$T/src" TRANSCRIPTS_QUIET_S=0 \
       TRANSCRIPTS_MIN_FREE_GB=0 TRANSCRIPTS_BATCH_MB=1 MUX_CTL_SECS=2 MUX_CLIENT_SECS=3
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$T/src/p" "$T/remote/t" "$T/login" "$T/log" "$T/bin"
export MUX_ROOT="$MR"; SR="$MR/dtmux-$(id -u)"
nsof() { printf '%s' "$1/dreamteam-transcripts-push-mux" | sha256sum | cut -c1-24; }  # the namespace of a base (96 bits, r1 finding 4)
ST="$XDG_STATE_HOME/dreamteam"; NS="$SR/$(nsof "$XDG_RUNTIME_DIR")"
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
  [ -z "\${MSSH_MASTER_DELAY:-}" ] || sleep "\$MSSH_MASTER_DELAY"
  [ -z "\${MSSH_MASTER_TICK:-}" ] || { c=\$(cat "\$T/clock"); echo \$((c + MSSH_MASTER_TICK)) > "\$T/clock"; }   # the fake pass clock (section 8)
  if [ -n "\${MSSH_FAIL_MASTER:-}" ]; then echo masterfail >> "\$T/log/logins"; exit 255; fi
  [ "\$cm" = yes ] || echo badmaster >> "\$T/log/logins"
  echo master >> "\$T/log/logins"; : > "\$cp"; exit 0
fi
if [ -n "\$cp" ]; then
  [ "\$cm" = no ] || echo badrole >> "\$T/log/logins"
  if [ -e "\$cp" ]; then
    [ -e "\$cp.checked" ] || echo premature >> "\$T/log/logins"
    if [ -n "\${MSSH_HANG_MATCH:-}" ]; then case "\${rest[*]:1}" in *"\$MSSH_HANG_MATCH"*) echo hung >> "\$T/log/logins"; exec sleep 8 9>&-;; esac; fi   # a wedged master: answers -O check, never completes a client exchange
    if [ -n "\${MSSH_PARTIAL:-}" ]; then   # a wedge that has already printed part of its answer
      case "\${rest[*]:1}" in
        *df*) echo hung >> "\$T/log/logins"; echo "Filesystem 1024-blocks Used Available Capacity Mounted"; exec sleep 8 9>&-;;
        *find*) echo hung >> "\$T/log/logins"; echo "/not/really/.swept.jsonl.AAAAAA"; exec sleep 8 9>&-;;
      esac
    fi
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
reset() { : > "$T/log/logins"; : > "$T/log/calls"; rm -rf "$T/remote/t"; mkdir -p "$T/remote/t"; rm -rf "$XDG_RUNTIME_DIR" "$SR"; mkdir -p "$XDG_RUNTIME_DIR"; }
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
     && sl=$(sed -n "s/.* -f -- far sleep \([0-9]*\)\$/\1/p" "$T/log/calls" | sed -n 1p) \
     && tm=$(sed -n "s/^TimeoutStartSec=\([0-9]*\)min\$/\1/p" "$ROOT/systemd/dreamteam-transcripts-push.service") \
     && [ -n "$tm" ] && [ "$sl" -gt $((tm * 60)) ]'
chk "no client shares before a good -O check, and every client is ControlMaster=no (the stub checks each call)" '[ "$(lg premature)" = 0 ] && [ "$(lg badrole)" = 0 ] && [ "$(lg badmaster)" = 0 ]'
chk "the EXIT trap closes the master once and the run dir is gone" '[ "$(lg exit)" = 1 ] && nsempty && [ -d "$NS" ]'
chk "the rsync -e string carries the ControlPath and stays free of spaces in paths" \
    'grep -m1 "rsync --server" "$T/log/calls" | grep -q "ControlMaster=no -o ControlPath=$NS/run\.[A-Za-z0-9]*/m " && ! printf %s "$NS" | grep -q "[^A-Za-z0-9/._-]"'
chk "the files arrived" '[ "$(find "$T/remote/t" -name "*.jsonl" | wc -l)" = 30 ]'
chk "the socket is under the short root, in the base's namespace, whatever T's length (${#T} chars)" \
    'grep -q -- "-o ControlPath=$NS/run\.[A-Za-z0-9]*/m " "$T/log/calls" && [ "$(stat -c %a "$SR")" = 700 ] && [ "$(stat -c %a "$NS")" = 700 ] && [ -z "$(ls -A "$XDG_RUNTIME_DIR")" ]'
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
reset; mkdir -p "$T/elsewhere"; chmod 700 "$T/elsewhere"; mkdir -m 700 -p "$SR"; ln -s "$T/elsewhere" "$NS"; run
chk "a namespace that is a symlink = no mux, nothing created through it, the run is ok" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ -z "$(ls -A "$T/elsewhere")" ] && [ "$OUT" = "$WANT" ] && ! grep -q ControlPath "$T/log/calls"'
reset; mkdir -p "$NS"; chmod 777 "$NS"; run
chk "a namespace that is ours but not 0700 = no mux, nothing created in it" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && nsempty && [ "$OUT" = "$WANT" ] && ! grep -q ControlPath "$T/log/calls"'
reset; mkdir -p "$T/x y"; OUT=$(XDG_RUNTIME_DIR="$T/x y" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a base with a space (rsync re-parses -e) = no master, the run is ok, -e untouched" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && ! grep -q ControlPath "$T/log/calls" && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/x y/dreamteam-transcripts-push-mux" 2>/dev/null)" ]'
LB="$T/$(printf 'd%.0s' $(seq 1 70))/$(printf 'e%.0s' $(seq 1 40))"; reset; mkdir -p "$LB"   # over 120 even when T is a 14-char /tmp/pm.XXXXXX
OUT=$(XDG_RUNTIME_DIR="$LB" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a base of ${#LB} chars (over 120) still gets ONE master: the socket is under the short root, in the long base's namespace" \
    '[ "${#LB}" -gt 120 ] && [ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$(lg login)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -d "$SR/$(nsof "$LB")" ] && [ -z "$(ls -A "$SR/$(nsof "$LB")")" ]'
LR="$MR/$(printf 'r%.0s' $(seq 1 60))"; reset; mkdir -m 700 "$LR"
OUT=$(MUX_ROOT="$LR" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a socket path over 80 chars (a long short-root parent) = no master, the run is ok" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && ! grep -q ControlPath "$T/log/calls" && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$LR/dtmux-$(id -u)/$(nsof "$XDG_RUNTIME_DIR")" 2>/dev/null)" ]'
rm -rf -- "$LR"
FBNS="/tmp/dtmux-$(id -u)/$(nsof "$LB")"; fb_track "$FBNS"; reset
OUT=$(env -u MUX_ROOT XDG_RUNTIME_DIR="$LB" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "no MUX_ROOT and a long XDG_RUNTIME_DIR: the short root falls back to /tmp, ONE master, its run dir gone after" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$(lg login)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -d "$FBNS" ] && [ -z "$(ls -A "$FBNS")" ]'
fb_clean
# the cutoff itself (xreview r2 of 558): <xdg>/dtmux-<uid>/<24 hex>/run.XXXXXX is 43 + len(uid) chars past <xdg>, so an
# XDG_RUNTIME_DIR of 80 - 43 - len(uid) chars is used, and one char more falls back to /tmp
XB="$(mktemp -d /tmp/dtx.XXXXXX)"; U=$(id -u); XL=$(( 80 - 43 - ${#U} - ${#XB} - 1 ))
if [ "$XL" -ge 1 ]; then
  X80="$XB/$(printf 'a%.0s' $(seq 1 "$XL"))"; X81="$XB/$(printf 'b%.0s' $(seq 1 $((XL + 1))))"; mkdir -m 700 "$X80" "$X81"
  fb_track "/tmp/dtmux-$U/$(nsof "$X80")"   # where X80's run lands if the cutoff is wrong (r1 of 569)
  reset; OUT=$(env -u MUX_ROOT XDG_RUNTIME_DIR="$X80" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
  chk "no MUX_ROOT, an XDG_RUNTIME_DIR whose run dir is exactly 80 chars: used, ONE master under it" \
      '[ "$(( ${#X80} + 43 + ${#U} ))" = 80 ] && [ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$OUT" = "$WANT" ] && grep -q -- "-o ControlPath=$X80/dtmux-$U/$(nsof "$X80")/run\.[A-Za-z0-9]*/m " "$T/log/calls"'
  fb_track "/tmp/dtmux-$U/$(nsof "$X81")"; reset
  OUT=$(env -u MUX_ROOT XDG_RUNTIME_DIR="$X81" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
  chk "no MUX_ROOT, an XDG_RUNTIME_DIR whose run dir would be 81 chars: the /tmp fallback, ONE master there, none under it" \
      '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$OUT" = "$WANT" ] && grep -q -- "-o ControlPath=/tmp/dtmux-$U/$(nsof "$X81")/run\.[A-Za-z0-9]*/m " "$T/log/calls" && [ ! -e "$X81/dtmux-$U" ]'
  fb_clean
else
  bad "the cutoff tests need a /tmp parent under $((80 - 43 - ${#U})) chars; $XB is ${#XB}"
fi
rm -rf -- "$XB"; XB=""
reset; mkdir -p "$T/elsewhere3"; chmod 700 "$T/elsewhere3"; ln -s "$T/elsewhere3" "$SR"; run
chk "a short root (dtmux-<uid>) that is a symlink = no mux, nothing created through it" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ -z "$(ls -A "$T/elsewhere3")" ] && [ "$OUT" = "$WANT" ] && ! grep -q ControlPath "$T/log/calls"'
rm -f -- "$SR"; reset; mkdir -m 755 "$SR"; run
chk "a short root that is ours but not 0700 = no mux, nothing created in it" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ -z "$(ls -A "$SR")" ] && [ "$OUT" = "$WANT" ]'
reset; mkdir -p "$T/wr"; chmod 777 "$T/wr"; mkdir -m 700 "$T/wr/mr"
OUT=$(MUX_ROOT="$T/wr/mr" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a short-root parent under an ancestor others can write to = no mux" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ -z "$(ls -A "$T/wr/mr")" ] && [ "$OUT" = "$WANT" ]'
reset; mkdir -m 700 "$T/s p"; OUT=$(MUX_ROOT="$T/s p" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "a short root with a space in its path (rsync re-parses -e) = no master; only the empty dtmux-<uid> root is left (made before the check), no namespace" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && ! grep -q ControlPath "$T/log/calls" && [ "$OUT" = "$WANT" ] && [ -d "$T/s p/dtmux-$(id -u)" ] && [ -z "$(ls -A "$T/s p/dtmux-$(id -u)")" ]'
reset; OUT=$(env -u XDG_RUNTIME_DIR TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?
chk "no XDG_RUNTIME_DIR: the base is \$HOME/.cache, one master, in that base's namespace" '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$(lg login)" = 0 ] && [ -d "$SR/$(nsof "$HOME/.cache")" ] && [ -z "$(ls -A "$SR/$(nsof "$HOME/.cache")")" ]'
rm -rf "$HOME/.cache"

# ===== 5. a killed run: its dir stays until it is old, and only then, and only inside the namespace
reset; mkdir -p "$T/fakebin"
printf '#!/bin/sh\necho $$ > "%s/rsync.pid"; exec sleep 30\n' "$T" > "$T/fakebin/rsync"; chmod +x "$T/fakebin/rsync"
rm -f "$T/rsync.pid"
PATH="$T/fakebin:$PATH" TRANSCRIPTS_SSH="$T/bin/mssh" setsid bash "$TP" >/dev/null 2>&1 & KP=$!
for i in $(seq 1 50); do [ -s "$T/rsync.pid" ] && break; sleep 0.2; done
kill -9 "$KP" 2>/dev/null; kill "$(cat "$T/rsync.pid" 2>/dev/null)" 2>/dev/null; wait "$KP" 2>/dev/null; KP=""
LEFT=$(find "$NS" -mindepth 1 -maxdepth 1 -type d -name 'run.*' 2>/dev/null)
chk "a SIGKILLed run cannot run its trap: its master dir is still there" '[ -n "$LEFT" ] && [ "$(lg exit)" = 0 ]'
rm -f "$ST/transcripts-push.lock"
run
chk "the next run (dir 1 minute old) does not take it" '[ -d "$LEFT" ]'
mkdir -p "$NS/run.MID" "$NS/run.NEW" "$NS/keep.OLD" "$XDG_RUNTIME_DIR/run.OLD" "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux.backup" "$SR/run.OLD" "$SR/0badc0de/run.OLD"; : > "$NS/run.FILE"; ln -s "$T/elsewhere" "$NS/run.LINK"
touch -d '20 minutes ago' "$NS/run.MID"; touch -d '2 hours ago' "$LEFT" "$NS/keep.OLD" "$XDG_RUNTIME_DIR/run.OLD" "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux.backup" "$NS/run.FILE" "$SR/run.OLD" "$SR/0badc0de/run.OLD"; touch -h -d '2 hours ago' "$NS/run.LINK"
run
chk "after the master's own sleep has run out (2 h) the old run.* dir is reclaimed" '[ ! -e "$LEFT" ]'
chk "...but not a 20 min old one (its master may still be up), a fresh one, a name other than run.*, a file, a symlink, nor anything beside the namespace" \
    '[ -d "$NS/run.MID" ] && [ -d "$NS/run.NEW" ] && [ -d "$NS/keep.OLD" ] && [ -e "$NS/run.FILE" ] && [ -L "$NS/run.LINK" ] && [ -d "$XDG_RUNTIME_DIR/run.OLD" ] && [ -d "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux.backup" ] && [ -d "$T/elsewhere" ] \
     && [ -d "$SR/run.OLD" ] && [ -d "$SR/0badc0de/run.OLD" ]'
chk "the run that reclaimed still shared one master and finished ok" '[ "$RC" = 0 ] && [ "$(lg login)" = 0 ]'

# ===== 6. a run stopped by TERM still closes its master (the trap is combined, not replaced)
reset; rm -f "$T/rsync.pid" "$ST/transcripts-push.lock"
PATH="$T/fakebin:$PATH" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" >/dev/null 2>&1 & KP=$!
for i in $(seq 1 50); do [ -s "$T/rsync.pid" ] && break; sleep 0.2; done
kill -TERM "$KP" 2>/dev/null; kill "$(cat "$T/rsync.pid" 2>/dev/null)" 2>/dev/null; wait "$KP" 2>/dev/null; KP=""
chk "a run stopped by TERM: the master is closed (-O exit) and the run dir is gone" '[ "$(lg exit)" = 1 ] && nsempty'

# ===== 7. xreview r1 #1: a WEDGED master (answers -O check, never completes a client exchange) cannot hang a client
#   Every ssh call that rides the master is bounded (MUX_CLIENT_SECS) and, on a timeout or an ssh failure, retried ONCE
#   without the mux options (the old path); the probe's retry turns the mux off for the rest of the run.
reset; s0=$(date +%s); MSSH_HANG_MATCH=test run; s1=$(date +%s)
chk "wedged master, the destination probe hangs: bounded, retried without the mux, same line as the no-mux run, run done in time" \
    '[ "$RC" = 0 ] && [ "$OUT" = "$WANT" ] && [ $((s1-s0)) -lt 40 ] && [ "$(lg hung)" = 1 ] && [ "$(lg login)" -ge 1 ] && nsempty'
reset; s0=$(date +%s); MSSH_HANG_MATCH=find run; s1=$(date +%s)
chk "wedged master, a command at the destination (the sweep) hangs: bounded, retried once without the mux, same line" \
    '[ "$RC" = 0 ] && [ "$OUT" = "$WANT" ] && [ $((s1-s0)) -lt 40 ] && [ "$(lg hung)" -ge 1 ] && [ "$(lg login)" -ge 1 ] && [ "$(find "$T/remote/t" -name "*.jsonl" | wc -l)" = 30 ]'
reset; s0=$(date +%s); MSSH_HANG_MATCH="rsync --server" TRANSCRIPTS_RSYNC_TIMEOUT=3 run; s1=$(date +%s)
chk "wedged master, an rsync batch hangs: rsync's own timeout ends it, the batch is retried once without the mux and the mux is dropped for the rest; same line, all 30 files" \
    '[ "$RC" = 0 ] && [ "$OUT" = "$WANT" ] && [ $((s1-s0)) -lt 60 ] && [ "$(lg hung)" = 1 ] && [ "$(find "$T/remote/t" -name "*.jsonl" | wc -l)" = 30 ]'

reset; s0=$(date +%s); MSSH_HANG_MATCH=/ TRANSCRIPTS_RSYNC_TIMEOUT=3 run; s1=$(date +%s)
chk "a master wedged for EVERY exchange: the first failed client drops the mux for the rest (one hung call, not one per call), same line" \
    '[ "$RC" = 0 ] && [ "$OUT" = "$WANT" ] && [ "$(lg hung)" = 1 ] && [ $((s1-s0)) -lt 40 ] && [ "$(find "$T/remote/t" -name "*.jsonl" | wc -l)" = 30 ]'

# ===== 7b. xreview r2 #2: a failed attempt's PARTIAL output never reaches the caller
#   df prints its header and stalls; the sweep prints a name and stalls; both are retried without the mux and the caller
#   sees ONLY the retry's output. A failed sweep attempt's output is discarded whole (its names are not counted as swept;
#   anything it already deleted stays deleted: temp files, an undercount of "swept", never an overcount).
reset; mkdir -p "$T/remote/t"; s0=$(date +%s); MSSH_PARTIAL=1 run; s1=$(date +%s)
chk "partial output (a df header, a swept name) before a timeout: only the retry's output is read, the line equals the no-mux line" \
    '[ "$RC" = 0 ] && [ "$OUT" = "$WANT" ] && [ "$(lg hung)" = 2 ] && [ $((s1-s0)) -lt 60 ]'
reset; mkdir -p "$T/remote/t"; echo old > "$T/remote/t/.zz.jsonl.AAAAAA"; touch -d '30 minutes ago' "$T/remote/t/.zz.jsonl.AAAAAA"; MSSH_FAIL_MASTER=1 run; NOMUX="$OUT"
reset; mkdir -p "$T/remote/t"; echo old > "$T/remote/t/.zz.jsonl.AAAAAA"; touch -d '30 minutes ago' "$T/remote/t/.zz.jsonl.AAAAAA"; MSSH_PARTIAL=1 run
chk "with a real stale temp file to sweep: the swept count and the whole line equal the no-mux run's (1 swept, not 2)" '[ "$RC" = 0 ] && [ "$OUT" = "$NOMUX" ] && case "$OUT" in *"swept 1 stale rsync temp file(s)"*) true;; *) false;; esac'

# ===== 7c. xreview r2 #1: files a failed mux attempt FINISHED are still counted; none is counted twice
#   One batch of 4. The first (mux) rsync finishes file 1 and then exits 30; the retry finishes 2-4 (1 is up to date).
RSY=$(command -v rsync); mkdir -p "$T/rsbin" "$T/src4/p"
for n in 1 2 3 4; do head -c 1100000 /dev/zero | tr '\0' "$n" > "$T/src4/p/f$n.jsonl"; done
cat > "$T/rsbin/rsync" <<RS
#!/bin/bash
# stand-in rsync: with RS_MODE set, the FIRST call that carries a ControlPath finishes only the first file of its list
# and exits 30 (rsync's I/O timeout); RS_MODE=again also removes that file at the destination, so the retry sends it
# again. Every other call is the real rsync.
if [ -n "\${RS_MODE:-}" ] && [ ! -e "$T/rs.state" ] && [[ "\$*" == *ControlPath* ]]; then
  : > "$T/rs.state"; args=(); ff=""
  for a in "\$@"; do case "\$a" in --files-from=*) ff=\${a#--files-from=}; args+=("--files-from=$T/rs.one");; *) args+=("\$a");; esac; done
  head -z -n1 "\$ff" > "$T/rs.one"; first=\$(tr -d '\0' < "$T/rs.one")
  $RSY "\${args[@]}"
  if [ "\$RS_MODE" = again ]; then dest=\${@: -1}; rm -f "\${dest#*:}\$first"; fi
  exit 30
fi
exec $RSY "\$@"
RS
chmod +x "$T/rsbin/rsync"
rs() { rm -f "$T/rs.state"; OUT=$(PATH="$T/rsbin:$PATH" TRANSCRIPTS_SRC="$T/src4" TRANSCRIPTS_BATCH_MB=100 TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?; }
W4="CHECK transcripts-push ok · 4 transcripts changed since the cut, all at $DEST (4 copied this pass) · every 10 min, owner Sen"
reset; MSSH_FAIL_MASTER=1 rs; REF4="$OUT"
reset; RS_MODE=once rs; G1="$OUT"
chk "the no-mux reference counts 4" '[ "$REF4" = "$W4" ]'
chk "attempt 1 finishes file 1 then exits 30, the retry finishes 2-4: the line says 4 copied, equal to the no-mux run's" '[ "$G1" = "$REF4" ] && [ "$(find "$T/remote/t" -name "*.jsonl" | wc -l)" = 4 ] && [ -e "$T/rs.state" ]'
reset; RS_MODE=again rs; G2="$OUT"
chk "a file BOTH attempts transferred is counted once (4, not 5)" '[ "$G2" = "$REF4" ]'

# ===== 8. xreview r1 #2: master setup time never moves the pass-budget decision
#   6 batches of one file, budget 6 s. The pass clock is a FAKE (TRANSCRIPTS_CLOCK_CMD reads $T/clock): each rsync
#   batch adds 4 and a master open with MSSH_MASTER_TICK adds its ticks, so the decision is exact under any load
#   (Flow fcc171b1: on wall time, a loaded gate host moved it). Batches start at 0 and 4 and stop at 8: 2 copied. A
#   master open that takes 3 and then FAILS, or SUCCEEDS, must change nothing: same line as with the library disabled.
RSY=$(command -v rsync); mkdir -p "$T/slowbin" "$T/src6/p"
printf '#!/bin/sh\nc=$(cat "%s/clock"); echo $((c + 4)) > "%s/clock"\nexec %s "$@"\n' "$T" "$T" "$RSY" > "$T/slowbin/rsync"
printf '#!/bin/sh\nexec cat "%s/clock"\n' "$T" > "$T/bin/clock"; chmod +x "$T/slowbin/rsync" "$T/bin/clock"
for n in 1 2 3 4 5 6; do head -c 1100000 /dev/zero | tr '\0' x > "$T/src6/p/b$n.jsonl"; done
bud() { echo "${ORIGIN:-0}" > "$T/clock"; OUT=$(PATH="$T/slowbin:$PATH" TRANSCRIPTS_SRC="$T/src6" TRANSCRIPTS_PASS_BUDGET_S=6 TRANSCRIPTS_CLOCK_CMD="${CLK:-$T/bin/clock}" TRANSCRIPTS_CLOCK_SECS=1 TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null); RC=$?; }
reset; TRANSCRIPTS_MUX_LIB="$T/nonexistent.sh" bud; REF="$OUT"
reset; MSSH_FAIL_MASTER=1 MSSH_MASTER_TICK=3 bud; GOT="$OUT"
chk "the reference run (library disabled) really is budget-limited: some batches not started, a warn" 'case "$REF" in "CHECK transcripts-push warn · 6 transcripts changed since the cut, 2 copied this pass to $DEST; 4 not started, left for the next pass"*) true;; *) false;; esac'
chk "a master open that takes 3 s then fails: the very same line and count as with the library disabled" '[ "$GOT" = "$REF" ]'
reset; MSSH_MASTER_TICK=3 bud
chk "a master open that takes 3 s and SUCCEEDS: the same budget decision too (setup is not part of the pass's clock)" '[ "$OUT" = "$REF" ]'
reset; MSSH_EXIT_HANG=1 bud
chk "a stalled -O exit at the end (teardown) is not counted either" '[ "$OUT" = "$REF" ]'
#   control on the real clock (no seam): rsync takes 2 s a batch, budget 1 s; the first batch always starts and load
#   only adds time, so exactly 1 is copied however busy the host is
mkdir -p "$T/slowbin2"; printf '#!/bin/sh\nsleep 2\nexec %s "$@"\n' "$RSY" > "$T/slowbin2/rsync"; chmod +x "$T/slowbin2/rsync"
#   (xreview PR 621 r1 #5: the seam is taken out of the control's environment, even when the caller exported one)
printf '#!/bin/sh\necho 0\n' > "$T/bin/clk-zero"; chmod +x "$T/bin/clk-zero"
reset; OUT=$(export TRANSCRIPTS_CLOCK_CMD="$T/bin/clk-zero"; PATH="$T/slowbin2:$PATH" TRANSCRIPTS_SRC="$T/src6" TRANSCRIPTS_PASS_BUDGET_S=1 TRANSCRIPTS_SSH="$T/bin/mssh" env -u TRANSCRIPTS_CLOCK_CMD bash "$TP" 2>/dev/null)
chk "without the seam the pass clock is the real one: budget 1 s, 2 s batches, 1 copied and 5 not started" 'case "$OUT" in "CHECK transcripts-push warn · 6 transcripts changed since the cut, 1 copied this pass to $DEST; 5 not started, left for the next pass"*) true;; *) false;; esac'
#   xreview PR 621 r3 #5 (Flow 29e1b87e): an exported but EMPTY seam is the real clock, as an unset one is. Budget 360 s,
#   plain rsync: all 6 copied (a seam that ran the empty command would fail closed and copy 1)
reset; OUT=$(export TRANSCRIPTS_CLOCK_CMD=""; TRANSCRIPTS_SRC="$T/src6" TRANSCRIPTS_SSH="$T/bin/mssh" bash "$TP" 2>/dev/null)
chk "an exported EMPTY seam is the real clock: all 6 copied" 'case "$OUT" in "CHECK transcripts-push ok · 6 transcripts changed since the cut, all at $DEST (6 copied this pass)"*) true;; *) false;; esac'

#   xreview PR 621 r1 #4: time before the master's setup counts against the budget. The fake clock starts at 2 (the
#   pass already ran 2 s): batches at 2 and then 6 >= 6 stop, 1 copied, whether the master open took 3 s or none.
ONE='case "$OUT" in "CHECK transcripts-push warn · 6 transcripts changed since the cut, 1 copied this pass to $DEST; 5 not started, left for the next pass"*) true;; *) false;; esac'
reset; ORIGIN=2 TRANSCRIPTS_MUX_LIB="$T/nonexistent.sh" bud
chk "a pass clock that starts at 2 (time before setup): 1 copied, 5 not started" "$ONE"
reset; ORIGIN=2 MSSH_MASTER_TICK=3 bud
chk "the same with a master open of 3 s: only the setup is taken off, the 2 s before it still count" "$ONE"
#   xreview PR 621 r1 #1-#2: a seam that fails, hangs, or prints no whole number fails CLOSED: the budget counts as
#   spent, so only the first batch (always started) runs; never all six, never an arithmetic error
printf '#!/bin/sh\nexit 1\n' > "$T/bin/clk-fail"
printf '#!/bin/sh\necho abc\n' > "$T/bin/clk-junk"
printf '#!/bin/sh\necho 3\nexit 1\n' > "$T/bin/clk-numfail"
printf '#!/bin/sh\necho 1/0\n' > "$T/bin/clk-div"
#   expr: 0+0 is arithmetic bash would accept, but not a whole number
printf '#!/bin/sh\necho 0+0\n' > "$T/bin/clk-expr"
printf '#!/bin/sh\nsleep 20\necho 0\n' > "$T/bin/clk-hang"
#   flaky: answers 0 the first time (before the master's setup), then fails: the setup's span is not a huge number
#   taken off every later reading
printf '#!/bin/sh\nn=$(cat "%s/flaky" 2>/dev/null || echo 0); echo $((n + 1)) > "%s/flaky"\n[ "$n" -eq 0 ] && echo 0 || exit 1\n' "$T" "$T" > "$T/bin/clk-flaky"
#   xreview PR 621 r2 #1: bg answers 0 and exits 0 but leaves a child holding its stdout; the reading is still
#   bounded (it fails closed) and never waits for that child. recover fails ONLY its first reading (before the
#   setup) and then reads the fake clock: one failed reading latches the budget as spent for the whole pass (#2).
printf '#!/bin/sh\nsleep 30 &\necho $! >> "%s/bgpids"\necho 0\n' "$T" > "$T/bin/clk-bg"
printf '#!/bin/sh\nn=$(cat "%s/flaky" 2>/dev/null || echo 0); echo $((n + 1)) > "%s/flaky"\n[ "$n" -eq 0 ] && exit 1\nexec cat "%s/clock"\n' "$T" "$T" "$T" > "$T/bin/clk-recover"
#   the PR 621 r2 gate's survivor ("a failed reading leaves the budget open"): late answers both setup readings and
#   fails every one after, so only the batch loop's own empty-reading check can stop the pass (the latch never fires)
printf '#!/bin/sh\nn=$(cat "%s/flaky" 2>/dev/null || echo 0); echo $((n + 1)) > "%s/flaky"\n[ "$n" -lt 2 ] || exit 1\nexec cat "%s/clock"\n' "$T" "$T" "$T" > "$T/bin/clk-late"
chmod +x "$T/bin/clk-fail" "$T/bin/clk-junk" "$T/bin/clk-numfail" "$T/bin/clk-div" "$T/bin/clk-hang" "$T/bin/clk-flaky" "$T/bin/clk-expr" "$T/bin/clk-bg" "$T/bin/clk-recover" "$T/bin/clk-late"
for c in fail junk numfail div expr hang flaky bg recover late; do
  reset; rm -f "$T/flaky"; s0=$SECONDS; CLK="$T/bin/clk-$c" bud; el=$(( SECONDS - s0 ))
  chk "a seam clock that $c: fails closed (1 copied, 5 not started)" "$ONE"
  #   every reading is bounded by TRANSCRIPTS_CLOCK_SECS (1) on both sides: a few readings, never one 20-30 s wait
  case "$c" in hang|bg) chk "a seam clock that $c: the run is bounded (${el}s, under 15)" '[ "$el" -lt 15 ]' ;; esac
  #   the clock never holds the run's lock (fd 9): with bg's children still alive, the very next run is not refused
  if [ "$c" = bg ]; then
    reset; bud
    chk "a seam clock that bg: its children alive, the next run still takes the lock (the reference line)" '[ "$OUT" = "$REF" ]'
  fi
  [ -f "$T/bgpids" ] && while read -r p; do kill "$p" 2>/dev/null; done < "$T/bgpids"; rm -f "$T/bgpids"
done

# ===== 9. xreview r1 #3: the base must be a trusted, non-replaceable path
reset; mkdir -p "$T/wa"; chmod 777 "$T/wa"; mkdir -m 700 "$T/wa/xrd"; XDG_RUNTIME_DIR="$T/wa/xrd" run
chk "an ancestor that others can write to (777, not sticky) = no mux at all, the run is ok" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/wa/xrd")" ] && ! grep -q ControlPath "$T/log/calls"'
reset; mkdir -p "$T/sb"; chmod 1777 "$T/sb"; mkdir -m 700 "$T/sb/xrd"; XDG_RUNTIME_DIR="$T/sb/xrd" run
chk "a sticky ancestor that is OURS, not root's, is not trusted (only a sticky root-owned dir like /tmp is) = no mux" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/sb/xrd")" ]'
reset; mkdir -p "$T/real/xrd"; chmod 700 "$T/real" "$T/real/xrd"; ln -s "$T/real" "$T/lnk"; XDG_RUNTIME_DIR="$T/lnk/xrd" run
chk "a base reached through a symlinked component (realpath differs) = no mux, nothing created through it" '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/real/xrd")" ]'
reset; mkdir -p "$T/ok/xrd"; chmod 700 "$T/ok" "$T/ok/xrd"; XDG_RUNTIME_DIR="$T/ok/xrd" run
chk "negative control: a private base under our own 0700 dir (below the sticky root-owned /tmp) still gets its master" '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ "$(lg login)" = 0 ] && [ "$OUT" = "$WANT" ]'
# the replacement race, through a seam: scripts/lib/ssh-mux.sh calls mux_seam_after_verify between "verified" and "used"
REALLIB="${TRANSCRIPTS_MUX_LIB:-$ROOT/scripts/lib/ssh-mux.sh}"; mkdir -p "$T/elsewhere2"; chmod 700 "$T/elsewhere2"
cat > "$T/swaplib.sh" <<SW
. "$REALLIB"
mux_seam_after_verify() { mv "$NS" "$NS.moved" && ln -s "$T/elsewhere2" "$NS"; }
SW
reset; TRANSCRIPTS_MUX_LIB="$T/swaplib.sh" run
chk "the verified namespace is renamed and replaced by a symlink between check and use: no mux, nothing left in the target, the run is ok" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/elsewhere2")" ] && ! grep -q ControlPath "$T/log/calls"'
mkdir -p "$T/pre/dreamteam-transcripts-push-mux"; chmod 700 "$T/pre" "$T/pre/dreamteam-transcripts-push-mux"
cat > "$T/swaplib2.sh" <<SW
. "$REALLIB"
mux_seam_after_verify() { mv "$XDG_RUNTIME_DIR" "$XDG_RUNTIME_DIR.moved" && ln -s "$T/pre" "$XDG_RUNTIME_DIR"; }
SW
reset; TRANSCRIPTS_MUX_LIB="$T/swaplib2.sh" run
chk "the BASE (an ancestor of the namespace) is replaced by a symlink between check and use: no mux, nothing left in the replacement" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$T/pre/dreamteam-transcripts-push-mux")" ] && ! grep -q ControlPath "$T/log/calls"'
# r1 finding 2: a swap detected AFTER mktemp is answered with no mux and no RECURSIVE cleanup (an rmdir, which removes
# only an empty dir). A recursive remove of the made dir would resolve its path through the replaced namespace and
# delete a same-named dir elsewhere. The check below proves a non-empty one survives; an empty same-named dir there
# could still go by the rmdir, which is the bound the library states.
mkdir -p "$T/victim"; chmod 700 "$T/victim"
cat > "$T/swaplib3.sh" <<SW
. "$REALLIB"
mux_seam_after_mktemp() { local n="\${MUX_DIR%/*}"; mv "\$n" "\$n.moved" && mkdir -p "$T/victim/\${MUX_DIR##*/}" && : > "$T/victim/\${MUX_DIR##*/}/keep" && ln -s "$T/victim" "\$n" && echo swapped >> "$T/log/calls"; }
SW
reset; TRANSCRIPTS_MUX_LIB="$T/swaplib3.sh" run
chk "the namespace is swapped for a symlink AFTER mktemp: no mux, the non-empty same-named dir it now points at is NOT removed, the run is ok" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && grep -qx swapped "$T/log/calls" && [ -n "$(find "$T/victim" -mindepth 2 -name keep)" ] && ! grep -q ControlPath "$T/log/calls"'
rm -rf "$T/victim"
reset; run
chk "the namespace is named with 24 hex digits of sha256 (96 bits, r1 finding 4)" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 1 ] && [ -d "$NS" ] && [[ "${NS##*/}" =~ ^[0-9a-f]{24}$ ]]'
reset

#   Flow 29e1b87e (the mutant "path characters not checked" lived): a short root with a space in its path would put the
#   space in rsync's -e string; the library refuses the socket path before it makes the namespace: no mux at all
mkdir -m 700 "$MR/s p"
reset; MUX_ROOT="$MR/s p" run
chk "a short root with a space in its path = no mux at all, no namespace made, the run is ok" \
    '[ "$RC" = 0 ] && [ "$(lg master)" = 0 ] && [ "$OUT" = "$WANT" ] && [ -z "$(ls -A "$MR/s p/dtmux-$(id -u)" 2>/dev/null)" ] && ! grep -q ControlPath "$T/log/calls"'
reset

# ===== 10. the numbers the reclaim age rests on (xreview r1 question)
SL=$(sed -n 's/^MUX_SLEEP_S=\([0-9]*\);.*/\1/p' "$TP"); SM=$(sed -n 's/.*MUX_STALE_MIN=\([0-9]*\);.*/\1/p' "$TP")
TM=$(sed -n 's/^TimeoutStartSec=\([0-9]*\)min$/\1/p' "$ROOT/systemd/dreamteam-transcripts-push.service")
chk "unit TimeoutStartSec ($TM min) < the master's sleep ($SL s) < the reclaim age ($SM min): a reclaimed dir's master is long gone" '[ -n "$SL" ] && [ -n "$SM" ] && [ -n "$TM" ] && [ $((TM*60)) -lt "$SL" ] && [ "$SL" -lt $((SM*60)) ]'

# Flow 6f636d30 (2026-12-23): under pipefail, "grep … | head -1 | …" fails whenever head exits before grep's last write:
# with SIGPIPE ignored (a systemd unit, as heavy-run's) grep exits 2 with "write error: Broken pipe"; the run.sh run gave
# that line and one red, alone the suite passed. The calls log grows with the path length, so long TMPDIRs and a loaded
# host made it likelier. grep -m1 stops reading itself. No pipeline in this suite may cut grep short with head.
chk "no grep in this suite is cut short by head under pipefail (grep -m1 instead)" \
  '! grep -vE "^[[:space:]]*#" "$0" | grep -E "grep [^|]*\| *head -(n *)?1([^0-9]|$)" | grep -vF "no grep in this suite" | grep -q .'
echo "----"; echo "transcripts-push-mux: $PASS passed, $FAIL failed (logins on the head: $LOGINS_HEAD; master+login total)"
[ "$FAIL" -eq 0 ]
