#!/usr/bin/env bash
# BY HAND, not under run.sh: scripts/transcripts-push.sh against a REAL sshd (a throwaway one of this user on a loopback
# port, its own host and user keys), so the mux library runs against the real ssh client and server, not the stub.
# Counts the logins sshd itself logs ("Accepted publickey") for one pass over 12 batches: expect exactly 1.
# Needs /usr/sbin/sshd and ssh-keygen. Nothing outside the temp dir is touched.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SSHD=/usr/sbin/sshd; [ -x "$SSHD" ] || { echo "no sshd: probe skipped"; exit 0; }
T="$(mktemp -d)"; SP=""; trap '[ -z "$SP" ] || kill "$SP" 2>/dev/null; rm -rf -- "$T"' EXIT
PORT=$((20000 + RANDOM % 20000))
ssh-keygen -q -t ed25519 -N '' -f "$T/hostkey"; ssh-keygen -q -t ed25519 -N '' -f "$T/userkey"; cp "$T/userkey.pub" "$T/authorized_keys"
cat > "$T/sshd_config" <<CFG
Port $PORT
ListenAddress 127.0.0.1
HostKey $T/hostkey
AuthorizedKeysFile $T/authorized_keys
PidFile $T/sshd.pid
PasswordAuthentication no
UsePAM no
StrictModes no
LogLevel VERBOSE
CFG
"$SSHD" -f "$T/sshd_config" -E "$T/sshd.log" || { echo "sshd did not start"; exit 1; }
sleep 1; SP=$(cat "$T/sshd.pid" 2>/dev/null)
cat > "$T/ssh_config" <<CFG
Host far
  HostName 127.0.0.1
  Port $PORT
  User $(id -un)
  IdentityFile $T/userkey
  IdentitiesOnly yes
  UserKnownHostsFile /dev/null
  StrictHostKeyChecking no
CFG
printf '#!/bin/sh\nexec ssh -F "%s/ssh_config" "$@"\n' "$T" > "$T/sshw"; chmod +x "$T/sshw"
export HOME="$T/home" XDG_STATE_HOME="$T/state" XDG_RUNTIME_DIR="$T/xrd" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=familiar \
       CLAUDE_PLUGIN_ROOT="$ROOT" TRANSCRIPTS_SRC="$T/src" TRANSCRIPTS_QUIET_S=0 TRANSCRIPTS_MIN_FREE_GB=0 TRANSCRIPTS_BATCH_MB=1 TRANSCRIPTS_SSH="$T/sshw"
mkdir -p -m 700 "$XDG_RUNTIME_DIR"; mkdir -p "$HOME" "$T/src/p" "$T/remote"
bash "$ROOT/scripts/transcripts-push.sh" --init "far:$T/remote" >/dev/null; touch -d '1 hour ago' "$XDG_STATE_HOME/dreamteam/transcripts-push.cut"
for n in $(seq 1 12); do head -c 1100000 /dev/zero | tr '\0' x > "$T/src/p/s$n.jsonl"; done
out=$(bash "$ROOT/scripts/transcripts-push.sh" 2>"$T/err"); rc=$?
sleep 1
acc=$(grep -c 'Accepted publickey' "$T/sshd.log"); got=$(find "$T/remote" -name '*.jsonl' | wc -l)
left=$(ls -A "$XDG_RUNTIME_DIR/dreamteam-transcripts-push-mux" 2>/dev/null | wc -l)
echo "rc=$rc  line: $out"; echo "files at destination: $got/12  sshd logins: $acc  run dirs left: $left"
if [ "$rc" = 0 ] && [ "$got" = 12 ] && [ "$acc" = 1 ] && [ "$left" = 0 ]; then echo "PROBE OK: one login for 12 batches"; exit 0; fi
echo "PROBE FAILED"; cat "$T/err"; exit 1
