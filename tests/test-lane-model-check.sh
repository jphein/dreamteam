#!/usr/bin/env bash
# dreamteam tests — scripts/lane-model-check.sh, CHECK lane-model (JP 2026-12-27 18:30: every lane on Opus; Flow
# b6616c9d). Hermetic: a fixture home per host, a fake ssh that runs the probe with that host's home, a fake tmux that
# prints that host's panes, a private checks dir, no network. The fixture tree is hashed around every run: it only reads.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${LANEMODEL_SCRIPT:-$ROOT/scripts/lane-model-check.sh}"
TMP="$(mktemp -d)" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
F="$TMP/hosts"; HOSTS="familiar katana serialhub gpu0 gpu1"; D=.claude/state/dreamteam/lanes
mkdir -p "$TMP/bin"
cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/tmux.calls"
[ "${1:-}" = -u ] || { echo "stub: no -u: a client without UTF-8 prints _ for the candle" >&2; exit 9; }
[ -e "$HOME/TMUXHANG" ] && exec sleep 60
[ -e "$HOME/TMUXFAIL" ] && { echo "error: access denied" >&2; exit 1; }
[ -e "$HOME/panes" ] || { echo "no server running on /tmp/tmux-1000/default" >&2; exit 1; }
# a format that asks for #{pane_pid} gets it as the third field, from "$HOME/pids" (<pane>|<pid>; none = empty)
case "$*" in
  *'#{pane_pid}'*) awk -F'|' -v P="$HOME/pids" 'BEGIN { while ((getline l < P) > 0) { split(l, a, "|"); p[a[1]] = a[2] } }
    { t = $3; for (i = 4; i <= NF; i++) t = t "|" $i; print $1 "|" $2 "|" p[$1] "|" t }' "$HOME/panes" ;;
  *) cat "$HOME/panes" ;;
esac
STUB
cat > "$TMP/fakessh" <<'STUB'
#!/usr/bin/env bash
h="$1"; shift; echo "$h" >> "$FAKESSH_LOG"; d="$FAKESSH_ROOT/$h"
[ -e "$d/UNREACHABLE" ] && { echo "ssh: No route to host" >&2; exit 255; }
[ -e "$d/HANG" ] && exec sleep 60
[ -e "$d/DEAF" ] && { trap "" TERM; exec sleep 25; }
[ -e "$d/GARBAGE" ] && { cat > /dev/null; echo "Welcome to $h"; exit 0; }
[ -e "$d/CUT" ] && { HOME="$d" LANE_MODEL_HOSTNAME="$h" bash -c "$*" | head -n 1; exit 0; }
HOME="$d" LANE_MODEL_HOSTNAME="$h" exec bash -c "$*"
STUB
chmod +x "$TMP/bin/tmux" "$TMP/fakessh"
# lane <host> <name> <model> <title or -> [parked] [comm] [recorded pane]: a record, and its pane unless the title is -
lane() {
  local d="$F/$1/$D" p="${7:-$2:0.0}"; mkdir -p "$d"
  ( umask 077; printf 'name=%s\nhost=%s\npane=%s\ncwd=/w\nsid=\nmodel=%s\nparked=%s\nupdated=x\n' "$2" "$1" "$p" "$3" "${5:-no}" > "$d/$2.lane" )
  [ "$4" = - ] || printf '%s:0.0|%s|%s\n' "$2" "${6:-claude}" "$4" >> "$F/$1/panes"
}
pane() { printf '%s|%s|%s\n' "$2" "$3" "$4" >> "$F/$1/panes"; }
O='🕯 Opus 5.5 · high'; N='🕯 Sonnet 5.5 · medium'
empty_hosts() { rm -rf -- "${F:?}" "${TMP:?}/checks"; for h in $HOSTS; do mkdir -p "$F/$h/$D"; done; : > "$TMP/sshlog"; }
reset() {
  empty_hosts
  lane familiar money claude-opus-5-5 "$O"; lane katana squire claude-opus-5-5 "$O"
  lane serialhub raven-lane '' "$O"; lane gpu0 worker claude-opus-5-6 '🕯 Opus 5.6 · medium'
}
tree_hash() { find "$F" -type f ! -name tmux.calls -print0 | sort -z | xargs -0 -r sha256sum | sha256sum; }
out=""
run() {   # run [args]: $out is the output and rc=<n>
  local b a; b=$(tree_hash)
  local -a hv=("DREAMTEAM_LANE_MODEL_HOSTS=${H:-$HOSTS}"); [ "${H:-}" != default ] || hv=(-u DREAMTEAM_LANE_MODEL_HOSTS)
  out=$(env "${hv[@]}" PATH="$TMP/bin:$PATH" HOME="$F/familiar" DREAMTEAM_LANE_MODEL_SSH="$TMP/fakessh" DREAMTEAM_LANE_MODEL_LOCAL=familiar \
      LANE_MODEL_PROC='~/proc' DREAMTEAM_LANE_MODEL_TIMEOUT=3 DREAMTEAM_CHECKS_DIR="${CD:-$TMP/checks}" DREAMTEAM_CHECK_HOST=familiar FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" bash "$S" "$@" 2>&1; echo "rc=$?")
  a=$(tree_hash); [ "$a" = "$b" ] || echo "changed" >> "$TMP/snapdiffs"
}
has() { [[ "$out" == *"$1"* ]]; }

reset; run
has 'CHECK lane-model ok · 4 lanes on Opus on 5 hosts · nightly, owner Sen' && has 'rc=0' && ok "every lane on Opus (an empty record model is the fleet default): ok, exit 0" || bad "all ok" "$out"
[ "$(cat "$TMP/checks/lane-model.line" 2>/dev/null)" = "$(head -1 <<<"$out")" ] && ok "the line is published" || bad "published"
[ "$(sort "$TMP/sshlog" | tr '\n' ' ')" = "gpu0 gpu1 katana serialhub " ] && ok "the local host is read without ssh" || bad "ssh hosts" "$(cat "$TMP/sshlog")"

reset; lane katana wthree claude-sonnet-5-5 "$N"; run
has 'CHECK lane-model fail · wthree@katana runs Sonnet 5.5, record claude-sonnet-5-5; 4 of 5 lanes on Opus' && has 'rc=1' && ok "a lane on Sonnet (title and record): fail, exit 1, lane, host and both models named" || bad "sonnet" "$out"
reset; lane gpu0 wfour claude-opus-5-5 "$N"; run
has 'fail · wfour@gpu0 runs Sonnet 5.5; ' && has 'rc=1' && ok "the record says Opus but the pane runs Sonnet (a /model switch): fail" || bad "title only" "$out"
reset; lane gpu0 wfive claude-sonnet-5-6 "$O"; run
has 'fail · wfive@gpu0 record claude-sonnet-5-6; ' && has 'rc=1' && ok "the pane runs Opus but the record names Sonnet for the next start: fail" || bad "record only" "$out"
reset; lane familiar six '' "$N"; run
has 'fail · six@familiar runs Sonnet 5.5; ' && ok "no model in the record and Sonnet on the pane, on the local host: fail" || bad "local empty record" "$out"
for x in 'Haiku 5.5' 'Fable 5.2' 'Mythos 5.1' 'Opusculum 1'; do
  reset; lane gpu1 seven claude-opus-5-5 "🕯 $x · high"; run; has "fail · seven@gpu1 runs $x; " && ok "a lane on $x: fail" || bad "$x" "$out"
done
for x in opus 'opus[1m]' claude-opus-; do
  reset; lane gpu1 seven "$x" "$O"; run; has "fail · seven@gpu1 record $x; " && ok "the record model '$x' is no claude-opus id (the launch would refuse it): fail" || bad "$x" "$out"
done
reset; lane gpu1 eight 'claude-opus-5-5[1m]' '🕯 Opus 5.5 (1M context) · high'; run; has 'ok · 5 lanes on Opus' && ok "the 1M form of Opus is Opus" || bad "1m" "$out"
reset; lane gpu0 a1 claude-haiku-5-5 -; lane serialhub b2 claude-opus-5-5 "$N"; run
has 'a1@gpu0 record claude-haiku-5-5' && has 'b2@serialhub runs Sonnet 5.5' && has '4 of 6 lanes on Opus' && ok "two bad lanes on two hosts: both named" || bad "two" "$out"

# only the lane's OWN pane is judged: its teammates in the same tmux session may run Sonnet or Haiku
reset; pane serialhub raven-lane:1.0 2.1.353 "$N"; pane serialhub raven-lane:1.1 claude '🕯 Haiku 5.5 · low'; pane serialhub other:0.0 claude "$N"; run
has 'ok · 4 lanes on Opus' && has 'rc=0' && ok "teammate panes on Sonnet and Haiku, and a session nobody registered: not judged" || bad "teammates" "$out"
reset; lane gpu0 moved claude-opus-5-5 "$N" no claude moved:3.1; pane gpu0 moved:1.0 claude "$O"; run
has 'warn · moved@gpu0 unjudged (its recorded pane is gone)' && has 'rc=0' && ok "the recorded pane is gone and the session has several: unjudged, warn, never a guess" || bad "moved" "$out"
reset; lane gpu0 moved claude-opus-5-5 "$N" no claude moved:3.1; run
has 'fail · moved@gpu0 runs Sonnet 5.5' && ok "the recorded pane is gone but the session has one pane: that one is judged" || bad "one pane" "$out"

# the LIVE model is read from the lane's own claude process: its argv's --model, and the last model its transcript
# answered with (Flow f24b8ad9: a lane started with --model claude-sonnet-5-5 passed for days on its record and title)
# proc <host> <pid> <ppid> <comm> <argv...>: a process in that host's fake /proc (LANE_MODEL_PROC='~/proc')
proc() {
  local h=$1 p=$2 pp=$3 c=$4; shift 4; local d="$F/$h/proc/$p"; mkdir -p "$d"
  printf '%s (%s) S %s 1 1 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$p" "$c" "$pp" "${START:-777}" > "$d/stat"
  printf '%s\n' "$c" > "$d/comm"; printf '%s\0' "$@" > "$d/cmdline"
}
# sess <host> <pid> <sid> <cwd> [procStart]: Claude Code's sessions file for that pid
sess() { mkdir -p "$F/$1/.claude/sessions"; printf '{"pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","kind":"interactive"}\n' "$2" "$3" "$4" "${5:-777}" > "$F/$1/.claude/sessions/$2.json"; }
# tx <host> <cwd> <sid> <model|side:model>...: a transcript; side: is a sidechain (a subagent's) message
tx() {
  local h=$1 c=$2 s=$3 m sc; shift 3; local d="$F/$h/.claude/projects/${c//[^A-Za-z0-9]/-}"; mkdir -p "$d"
  for m in "$@"; do sc=false; [ "${m#side:}" = "$m" ] || { sc=true; m=${m#side:}; }
    printf '{"type":"user","isSidechain":%s,"message":{"role":"user","content":"x"}}\n{"type":"assistant","isSidechain":%s,"message":{"model":"%s","role":"assistant"}}\n' "$sc" "$sc" "$m"
  done >> "$d/$s.jsonl"
}
# live <host> <lane> <title> <argv model|-> [transcript models...]: a lane whose pane runs claude itself (pid 4100)
live() {
  local h=$1 n=$2 t=$3 am=$4; shift 4; lane "$h" "$n" claude-opus-5-5 "$t"; printf '%s:0.0|4100\n' "$n" >> "$F/$h/pids"
  if [ "$am" = - ]; then proc "$h" 4100 1 claude claude --permission-mode bypassPermissions
  else proc "$h" 4100 1 claude claude --permission-mode bypassPermissions --model "$am"; fi
  [ "$#" = 0 ] || { sess "$h" 4100 sid-$n /w/$n; tx "$h" /w/$n sid-$n "$@"; }
}
reset; live gpu0 wpid "$O" claude-sonnet-5-5 claude-sonnet-5-5; run
has 'fail · wpid@gpu0 answers claude-sonnet-5-5, started with --model claude-sonnet-5-5; 4 of 5 lanes on Opus' && has 'rc=1' \
  && ok "record Opus, a stale Opus title, the process runs Sonnet: fail, by the process" || bad "process sonnet, stale title" "$out"
reset; live gpu0 wpid '✳ Working' claude-sonnet-5-5; run
has 'fail · wpid@gpu0 started with --model claude-sonnet-5-5; ' && has 'rc=1' && ok "record Opus, no title, the process started on Sonnet: fail" || bad "process sonnet, no title" "$out"
reset; live gpu0 wpid '🕯 Opus 5.6 · medium' claude-sonnet-5-5 claude-sonnet-5-5 claude-opus-5-6; run
has 'fail · wpid@gpu0 started with --model claude-sonnet-5-5; ' && has 'rc=1' && ok "started on Sonnet, switched to Opus since (title and transcript Opus): fail, the launch broke the rule" || bad "started sonnet" "$out"
reset; live gpu0 wpid "$O" claude-opus-5-5 claude-opus-5-5 claude-sonnet-5-5; run
has 'fail · wpid@gpu0 answers claude-sonnet-5-5; ' && ok "started on Opus, last answered on Sonnet (a /model switch the title missed): fail" || bad "answers sonnet" "$out"
reset; live gpu0 wpid "$O" claude-opus-5-5 claude-opus-5-5 side:claude-haiku-5-5 side:claude-sonnet-5-5; run
has 'ok · 5 lanes on Opus' && ok "subagent (sidechain) messages on Haiku or Sonnet: not the lane's model (control)" || bad "sidechain" "$out"
reset; live gpu0 wpid '✳ Working' claude-opus-5-5 claude-opus-5-5; run
has 'ok · 5 lanes on Opus on 5 hosts' && has 'rc=0' && ok "no title, but the process started and answers on Opus: judged, ok" || bad "no title, opus process" "$out"
reset; live gpu0 wpid "$O" - claude-opus-5-5; run; has 'ok · 5 lanes on Opus' && ok "no --model on the command line, answers on Opus: ok" || bad "no argv model" "$out"
reset; live gpu0 wpid "$O" claude-opus-5-5 claude-opus-5-5; proc gpu0 4200 4100 claude claude -p --model claude-haiku-5-5 x
pane gpu0 wpid:1.0 claude "$O"; printf 'wpid:1.0|4300\n' >> "$F/gpu0/pids"; proc gpu0 4300 1 claude claude --model claude-sonnet-5-5; run
has 'ok · 5 lanes on Opus' && ok "a headless claude under the lane's, and a teammate pane on Sonnet: not the lane's process (control)" || bad "child and teammate" "$out"
reset; live gpu0 wpid "$O" claude-opus-5-5; sess gpu0 4100 sid-old /w/wpid 999; tx gpu0 /w/wpid sid-old claude-sonnet-5-5; run
has 'ok · 5 lanes on Opus' && ok "a sessions file of an earlier process with that pid (procStart differs): not read (control)" || bad "pid reuse" "$out"
reset; lane gpu0 wpid claude-opus-5-5 "$O"; printf 'wpid:0.0|4100\n' >> "$F/gpu0/pids"; proc gpu0 4100 1 bash bash -lc x
proc gpu0 4101 4100 2.1.358 claude --model=claude-sonnet-5-5; run
has 'fail · wpid@gpu0 started with --model claude-sonnet-5-5; ' && ok "claude under the pane's shell, comm a version number, --model=: found, fail" || bad "child claude" "$out"
reset; live gpu0 wpid "$O" claude-opus-5-5 claude-opus-5-5 '<synthetic>'; run
has 'ok · 5 lanes on Opus' && ok "a <synthetic> message (no model answered it): not the lane's model (control)" || bad "synthetic" "$out"
reset; lane gpu0 wpid claude-opus-5-5 "$O"; printf 'wpid:0.0|4100\n' >> "$F/gpu0/pids"; proc gpu0 4100 1 bash bash -lc x
proc gpu0 4101 4100 claude claude --model claude-opus-5-5; proc gpu0 4102 4100 claude claude --model claude-sonnet-5-5; run
has 'warn · wpid@gpu0 unjudged (its pane runs several claude processes)' && has 'rc=0' && ok "two topmost claudes in the lane's pane: unjudged, warn, never a guess" || bad "two claudes" "$out"

# not running: the record alone
reset; lane gpu0 down claude-opus-5-5 -; lane gpu0 shell claude-opus-5-5 "$N" no bash; run
has 'ok · 6 lanes on Opus on 5 hosts (2 not running: judged by the record)' && ok "a lane that is down, and one whose pane holds only a shell (an old title): judged by the record, and said" || bad "down" "$out"
reset; lane gpu0 sleeper claude-sonnet-5-5 - yes; run; has 'fail · sleeper@gpu0 record claude-sonnet-5-5' && ok "a parked lane recorded on Sonnet: fail" || bad "parked" "$out"
reset; mv "$F/gpu0/panes" "$F/gpu0/panes.off"; run; has 'ok · 4 lanes on Opus on 5 hosts (1 not running' && ok "no tmux server on a host: its lanes are not running" || bad "no server" "$out"

# what cannot be judged is warn, never ok; a known bad lane wins
for x in serialhub '🕯 Opus · high' '✳ Fixing the Sonnet test' '' 'x 🕯 Opus 5.5 · high'; do
  reset; lane gpu0 odd claude-opus-5-5 "$x"; run; has 'warn · odd@gpu0 unjudged (its pane title names no model)' && has 'rc=0' && ok "a title that names no model ('$x'): unjudged, warn" || bad "title '$x'" "$out"
done
reset; touch "$F/katana/UNREACHABLE"; run; has 'warn · katana unreachable (ssh rc 255); 3 of 3 lanes on Opus' && has 'rc=0' && ok "a host that cannot be reached: warn, named" || bad "unreachable" "$out"
reset; touch "$F/katana/UNREACHABLE"; lane gpu0 bad1 claude-sonnet-5-5 "$N"; run; has 'CHECK lane-model fail ·' && has 'katana unreachable' && has 'rc=1' && ok "a bad lane and an unreachable host: fail, both named" || bad "fail wins" "$out"
reset; touch "$F/gpu1/HANG"; t0=$(date +%s); run; has 'gpu1 unreachable (no answer in 3s)' && [ $(( $(date +%s) - t0 )) -lt 20 ] && ok "a host that never answers: bounded, warn" || bad "hang" "$out"
reset; touch "$F/gpu0/TMUXHANG"; run; has 'worker@gpu0 unjudged (its pane titles could not be read)' && ok "a tmux that never answers: that host's lanes unjudged, warn" || bad "tmux hang" "$out"
reset; touch "$F/gpu0/TMUXFAIL"; run; has 'worker@gpu0 unjudged (its pane titles could not be read)' && ok "a tmux that fails: unjudged, never 'not running'" || bad "tmux fail" "$out"
reset; touch "$F/gpu1/GARBAGE"; run; has 'gpu1 unreachable (the probe printed nothing usable)' && ok "a banner instead of the probe's answer: warn" || bad "garbage" "$out"
reset; lane gpu1 last claude-sonnet-5-5 "$N"; touch "$F/gpu1/CUT"; run; has 'warn · gpu1 unreachable (the probe' && ok "an answer cut off before its end: warn, never read as 'no lanes'" || bad "cut" "$out"
reset; mv "$F/gpu0/$D/worker.lane" "$F/gpu0/real"; ln -s "$F/gpu0/real" "$F/gpu0/$D/worker.lane"; run; has 'worker@gpu0 unjudged (its record is refused)' && ok "a record that is a symlink: unjudged" || bad "symlink" "$out"
reset; sed -i 's/^name=.*/name=else/' "$F/gpu0/$D/worker.lane"; run; has 'worker@gpu0 unjudged (its record is refused)' && ok "a record under another name: unjudged" || bad "name" "$out"
reset; sed -i '/^model=/d' "$F/gpu0/$D/worker.lane"; run; has 'worker@gpu0 unjudged (its record is refused)' && ok "a record with no model line: unjudged, not 'fleet default'" || bad "no model line" "$out"
reset; sed 's/^host=.*/host=gpu1/; s/^model=.*/model=claude-sonnet-5-5/; s/^name=.*/name=copy/' "$F/gpu0/$D/worker.lane" > "$F/gpu0/$D/copy.lane"; chmod 600 "$F/gpu0/$D/copy.lane"; run
has 'ok · 4 lanes on Opus' && ok "a record of another host (synced or copied): not this host's lane" || bad "foreign" "$out"
# a registry that cannot be read, or is not there, is not a host without lanes (review r1 on PR 827, B2)
reset; lane gpu1 hidden claude-sonnet-5-5 "$N"; chmod 000 "$F/gpu1/$D"; run; chmod 755 "$F/gpu1/$D"
has 'warn · gpu1 unjudged (its lane registry could not be read: PermissionError); 4 of 4 lanes on Opus' && has 'rc=0' && ok "a registry directory that cannot be read, a Sonnet lane in it: warn, never ok" || bad "unreadable registry" "$out"
reset; lane familiar hidden claude-sonnet-5-5 "$N"; chmod 000 "$F/familiar/$D"; run; chmod 755 "$F/familiar/$D"
has 'warn · familiar unjudged (its lane registry could not be read' && ok "…on the local host too" || bad "unreadable local registry" "$out"
reset; rmdir "$F/gpu1/$D"; run
has 'warn · gpu1 unjudged (it has no lane registry); 4 of 4 lanes on Opus' && has 'rc=0' && ok "a host with no registry directory: warn, named" || bad "missing registry" "$out"
reset; rmdir "$F/gpu1/$D"; ln -s "$F/nowhere" "$F/gpu1/$D"; run; has 'warn · gpu1 unjudged (it has no lane registry)' && ok "a registry that is a dangling link: warn" || bad "dangling registry" "$out"
reset; rmdir "$F/gpu1/$D"; : > "$F/gpu1/$D"; run; has 'warn · gpu1 unjudged (its lane registry could not be read: NotADirectoryError)' && ok "a file where the registry should be: warn" || bad "file registry" "$out"
reset; rmdir "$F/gpu1/$D"; lane gpu0 bad1 claude-sonnet-5-5 "$N"; run; has 'CHECK lane-model fail ·' && has 'gpu1 unjudged' && has 'rc=1' && ok "a bad lane and a host without a registry: fail, both named" || bad "fail wins over no registry" "$out"
reset; run; has 'ok · 4 lanes on Opus on 5 hosts' && ok "an empty registry that can be read is a host without lanes: ok (control)" || bad "empty registry" "$out"
# the default host list is every host the policy lets a lane run on, ubox0 (a dated reason) included
ORDER=$(sed -n '/^## Lane hosts/,/^## /p' "$ROOT/docs/MODEL-POLICY.md" | sed -nE 's/^[0-9]+\. ([a-z0-9, ]+).*/\1/p' | tr ',' ' ' | xargs)
[ "$(wc -w <<<"$ORDER")" -ge 6 ] && ok "the policy's host order was read ($ORDER)" || bad "policy hosts" "$ORDER"
HOSTS="$ORDER ubox0"; reset; H=default; run; unset H
[ "$(sort "$TMP/sshlog" | xargs)" = "$(tr ' ' '\n' <<<"$HOSTS" | grep -vx familiar | sort | xargs)" ] && has 'ok · 4 lanes on Opus on 7 hosts' && ok "by default every host of the policy is visited, and ubox0" || bad "default hosts" "$(sort "$TMP/sshlog" | xargs) | $out"
for far in ubox0 exchange; do
  reset; lane $far wfar claude-sonnet-5-5 "$N"; H=default; run; unset H; has "fail · wfar@$far runs Sonnet 5.5" && ok "a Sonnet lane on $far: fail" || bad "$far" "$out"
done
HOSTS="familiar katana serialhub gpu0 gpu1"
# a record that spells this host another way is judged, and never counted as ok
for x in gpu0.lan GPU0; do
  reset; sed -i "s/^host=.*/host=$x/" "$F/gpu0/$D/worker.lane"; run; has "warn · worker@gpu0 unjudged (its record names the host $x); 3 of 4 lanes on Opus" && ok "host=$x on gpu0: warn, a relaunch would not find it" || bad "host spelled $x" "$out"
  reset; lane gpu0 wspel claude-sonnet-5-5 "$N"; sed -i "s/^host=.*/host=$x/" "$F/gpu0/$D/wspel.lane"; run; has 'fail · wspel@gpu0 runs Sonnet 5.5, record claude-sonnet-5-5' && ok "host=$x and Sonnet: fail" || bad "host spelled $x, sonnet" "$out"
done
reset; sed -i 's/^host=.*/host=/' "$F/gpu0/$D/worker.lane"; run; has 'warn · worker@gpu0 unjudged (its record is refused)' && ok "a record with an empty host: unjudged" || bad "empty host" "$out"
reset; touch "$F/gpu1/DEAF"; t0=$(date +%s); run; has 'gpu1 unreachable (no answer in 3s)' && [ $(( $(date +%s) - t0 )) -lt 20 ] && ok "an ssh that ignores TERM is killed: bounded, warn" || bad "deaf ssh" "$(( $(date +%s) - t0 )) s $out"
empty_hosts; run; has 'warn · no registered lane was seen on any host' && has 'rc=0' && ok "no lane anywhere: warn (a zero is not evidence)" || bad "none" "$out"
reset; H='familiar bad;host'; run; unset H; has 'unjudged' && has 'warn' && ! grep -q ';' "$TMP/sshlog" && ok "a host name that is not one never reaches ssh" || bad "host name" "$out"
reset; lane gpu0 esc $'claude-son\x1b[31m· x' "$O"; run; [ "$(grep -c . <<<"$out")" = 2 ] && ! grep -q $'\x1b' <<<"$out" && has 'esc@gpu0' && ok "control bytes in a record reach the line escaped: one line" || bad "escape" "$(cat -v <<<"$out")"

reset; chmod 664 "$F/gpu0/$D/worker.lane"; run; has 'worker@gpu0 unjudged (its record is refused)' && ok "a record others can write: unjudged" || bad "writable" "$out"

# --local: this host only, printed, never published
reset; lane familiar bad1 claude-sonnet-5-5 "$N"; lane gpu0 bad2 claude-sonnet-5-5 "$N"; run --local
has 'lane-model fail · bad1@familiar runs Sonnet 5.5' && ! has bad2 && ! has CHECK && has 'rc=1' && [ ! -s "$TMP/sshlog" ] && [ ! -e "$TMP/checks" ] && ok "--local: this host's lanes, no ssh, no CHECK line published" || bad "--local" "$out"
reset; run --local; has 'lane-model ok · 1 lanes on Opus on 1 hosts' && has 'rc=0' && ok "--local, all on Opus: ok" || bad "--local ok" "$out"
run --what; has 'rc=22' && ok "an unknown argument: exit 22" || bad "argument" "$out"
reset; : > "$TMP/file"; CD="$TMP/file/x"; run; unset CD; has 'rc=3' && ok "a line that could not be published: exit 3" || bad "unpublished" "$out"
[ ! -s "$TMP/snapdiffs" ] && ok "no run changed the fixture (read-only)" || bad "a run changed the fixture"
grep -q '^| lane-model ' "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md has the row" || bad "docs/CHECKS.md row"

# the unit pair
U="$ROOT/systemd/dreamteam-lane-model"
if [ -s "$U.service" ] && [ -s "$U.timer" ]; then
  grep -qx 'Type=oneshot' "$U.service" && grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/lane-model-check.sh' "$U.service" && grep -qE '^TimeoutStartSec=[0-9]' "$U.service" \
    && ! grep -q RemainAfterExit "$U.service" && ok "the service runs the check once, bounded" || bad "service"
  [ "$(grep -cE '^OnCalendar=\*-\*-\* [0-9]{2}:[0-9]{2}:00$' "$U.timer")" = 1 ] && ! grep -qE '^On(Boot|UnitActive)Sec=' "$U.timer" && grep -qx 'Persistent=true' "$U.timer" \
    && grep -qx 'WantedBy=timers.target' "$U.timer" && ok "the timer is nightly, and a missed night is caught up" || bad "timer"
  if command -v systemd-analyze >/dev/null 2>&1; then
    mkdir -p "$TMP/u"; cp "$U.timer" "$TMP/u/"; sed 's#^ExecStart=.*#ExecStart=/bin/true#' "$U.service" > "$TMP/u/dreamteam-lane-model.service"
    systemd-analyze --user verify "$TMP/u/dreamteam-lane-model.timer" >/dev/null 2>&1 && ok "the units verify" || bad "units verify"
    printf '[Timer]\nOnCalendar=not a time\n' > "$TMP/u/broken.timer"; : > "$TMP/u/broken.service"
    systemd-analyze --user verify "$TMP/u/broken.timer" >/dev/null 2>&1 && bad "the verifier accepts a broken timer" || ok "the verifier refuses a broken timer (control)"
  fi
else bad "the unit pair exists"; fi
echo "lane-model: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
