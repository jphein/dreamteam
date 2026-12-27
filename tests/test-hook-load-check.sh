#!/usr/bin/env bash
# CHECK hook-load (scripts/hook-load-check.sh; TOOLING-FRICTION 8b026f9) on fixture session records, fixture
# transcripts and real stand-in processes (a copy of `sleep` named `claude`, so comm and start time are real), a
# private checks dir and a fixed host name. What it must hold:
#   - a live session whose process started after hooks.json last changed is ok; a change after its start makes it
#     stale (warn, named with its load time) until its transcript records a /reload-plugins after the change;
#   - a reload line from before the change, a "Reloaded:" text that is not a local_command line, and a reload further
#     back than the scan window do not count;
#   - records that are not a live interactive Claude session are not counted: a dead pid, a pid whose comm is not
#     claude, a reused pid (procStart differs), a headless kind;
#   - a stale session with no transcript is named "(no transcript)", never passed;
#   - hooks.json missing or a symlink, the sessions dir missing, a bad scan setting: fail, never ok;
#   - the line has three segments; the name carries the host off familiar; a bad argument is 22. Units are verified.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/hook-load-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-hookload.XXXXXX") || exit 1
PIDS=()
cleanup() { local p; exec 2>/dev/null; for p in "${PIDS[@]}"; do kill -KILL "$p" 2>/dev/null; done; rm -rf "${T:?}"; }
trap cleanup EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' in: $2)" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/bin" "$T/sessions" "$T/projects" "$T/checks"
# the stand-in is a copy of a sleep that still runs under another name: a multicall coreutils (uutils) dispatches on
# its own name and refuses "claude", so the GNU build is preferred where both are installed
for c in "$(command -v gnusleep 2>/dev/null)" "$(command -v sleep)"; do
  [ -n "$c" ] && cp "$c" "$T/bin/claude" && "$T/bin/claude" 0 2>/dev/null && break
  rm -f "$T/bin/claude"
done
[ -x "$T/bin/claude" ] || { echo "FAIL: no sleep binary here runs under another name (the stand-in)"; exit 1; }
HJ="$T/hooks.json"; echo '{"hooks":{}}' > "$HJ"
run() { OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=familiar DREAMTEAM_HOOK_LOAD_HOOKS="$HJ" \
  DREAMTEAM_HOOK_LOAD_SESSIONS="$T/sessions" DREAMTEAM_HOOK_LOAD_PROJECTS="$T/projects" "$@" bash "$CHK" 2>&1); RC=$?; }
tick() { local s; s=$(cat "/proc/$1/stat"); s=${s##*) }; set -- $s; printf '%s' "${20}"; }
# session <name> <bin> [kind] [procStart override]: start a stand-in, write its record; pid in $SP, transcript path in $TR
session() {
  local name=$1 bin=$2 kind=${3:-interactive} ps; "$bin" 300 & SP=$!; PIDS+=("$SP"); sleep 0.2
  ps=${4:-$(tick "$SP")}
  local cwd="$T/work/$name" sid="00000000-0000-0000-0000-$(printf '%012d' "$SP")"
  jq -n --argjson pid "$SP" --arg sid "$sid" --arg cwd "$cwd" --arg ps "$ps" --arg kind "$kind" --arg tm "$name:@1.%1" \
    '{pid:$pid, sessionId:$sid, cwd:$cwd, procStart:$ps, kind:$kind, tmux:$tm}' > "$T/sessions/$SP.json"
  TR="$T/projects/$(printf '%s' "$cwd" | sed 's/[^A-Za-z0-9]/-/g')/$sid.jsonl"; mkdir -p "$(dirname "$TR")"
  echo '{"type":"user","timestamp":"2026-01-01T00:00:00.000Z"}' > "$TR"
}
reload_line() {   # reload_line <file> <epoch>: the line /reload-plugins leaves in a transcript
  jq -nc --arg ts "$(date -u -d "@$2" +%Y-%m-%dT%H:%M:%S.000Z)" \
    '{type:"system", subtype:"local_command", content:"<local-command-stdout>Reloaded: 7 plugins · 49 hooks</local-command-stdout>", timestamp:$ts}' >> "$1"
}

# 1. Nothing live: ok, with 0.
run; chk "no live session: rc 0" "$RC" 0; has "no live session: ok, 0" "$OUT" "CHECK hook-load ok · 0 live sessions"
# 2. A session started after the change: ok.
sleep 2.1; session alpha "$T/bin/claude"; A=$SP; AT=$TR
run; has "a session started after the change: ok" "$OUT" "CHECK hook-load ok · 1 live sessions, all loaded after hooks.json changed"
chk "the published file holds the line" "$(cat "$T/checks/hook-load.line" 2>/dev/null)" "$OUT"
# 3. hooks.json changes after it started: stale, named with its load time.
sleep 2.1; touch "$HJ"; CH=$(stat -c %Z "$HJ")
run; has "a change after the start: warn" "$OUT" "CHECK hook-load warn · 1 of 1 live sessions loaded before hooks.json changed"
has "... names the session with its load time" "$OUT" "alpha ($(date -d "@$(( $(awk '$1=="btime"{print $2}' /proc/stat) + $(tick "$A") / $(getconf CLK_TCK) ))" '+%m-%d %H:%M'))"
has "... says what to do" "$OUT" "type /reload-plugins in each"
chk "exactly three segments" "$(grep -o ' · ' <<< "$OUT" | wc -l)" 2
# 4. A reload BEFORE the change does not count; a "Reloaded:" text that is not a local_command line does not count.
reload_line "$AT" "$((CH - 1))"
jq -nc --arg ts "$(date -u -d "@$((CH + 5))" +%Y-%m-%dT%H:%M:%S.000Z)" '{type:"user", message:{content:"Reloaded: 7 plugins"}, timestamp:$ts}' >> "$AT"
run; has "a reload before the change, and a user text saying Reloaded, still warn" "$OUT" "1 of 1 live sessions loaded before"
# 5. A reload after the change: ok again.
reload_line "$AT" "$((CH + 2))"
run; has "a reload after the change: ok" "$OUT" "CHECK hook-load ok · 1 live sessions"
# 6. The scan window: the same reload pushed back past 1 MB of later lines is not seen (and the warn says the window).
head -c 1500000 /dev/zero | tr '\0' 'x' | fold -w 1000 | sed 's/^/{"type":"pad","x":"/; s/$/"}/' >> "$AT"
run DREAMTEAM_HOOK_LOAD_SCAN_MB=1; has "a reload outside the scan window is not seen: warn" "$OUT" "1 of 1 live sessions loaded before"
has "... and the line names the window" "$OUT" "the last 1 MB of a transcript"
run; has "control: the default window sees it" "$OUT" "CHECK hook-load ok · 1 live sessions"
# 7. Records that are not live interactive Claude sessions are not counted.
session beta "$(command -v sleep)"            # comm is sleep
session gamma "$T/bin/claude" headless        # not interactive
session delta "$T/bin/claude" interactive 1   # procStart differs: a reused pid
session eps "$T/bin/claude"; kill -KILL "$SP"; wait "$SP" 2>/dev/null   # dead
run; has "dead, not-claude, headless and reused records are not counted" "$OUT" "CHECK hook-load ok · 1 live sessions"
# 8. A stale session with no transcript is named, never passed.
sleep 2.1; session zeta "$T/bin/claude"; rm -f "$TR"; sleep 2.1; touch "$HJ"
run; has "a stale session with no transcript: named" "$OUT" "zeta ("; has "... as no transcript" "$OUT" ", no transcript)"
has "... with alpha (its reload is older than this change) also stale" "$OUT" "2 of 2 live sessions loaded before"
# 8b. The change time is when the file changed HERE (ctime), not the mtime a sync carried over: a file that arrives
#     now with an old mtime still makes every older session stale.
reload_line "$AT" "$(( $(date +%s) + 2 ))"; sleep 3.1
touch -d '2020-01-01 00:00' "$HJ"   # mtime far back; ctime is now
run; has "an old mtime on a file that changed now: still stale (ctime)" "$OUT" "alpha ("
# 8c. xreview #475 r1: unknown is never ok, the margin holds with a readable transcript, a reload is an EVENT of the
#     right shape, a reload stamped in the future is no evidence, a transcript that cannot be read is said. Own dirs.
S2="$T/s2"; P2="$T/p2"; H2="$T/h2.json"; mkdir -p "$S2" "$P2"; echo '{}' > "$H2"
run2() { run DREAMTEAM_HOOK_LOAD_SESSIONS="$S2" DREAMTEAM_HOOK_LOAD_PROJECTS="$P2" DREAMTEAM_HOOK_LOAD_HOOKS="$H2" "$@"; }
rec2() {   # rec2 <name> <jq filter over the full record>: a live stand-in whose record is the filter's output
  "$T/bin/claude" 300 & SP=$!; PIDS+=("$SP"); sleep 0.2
  local cwd="$T/work2/$1" sid="11111111-0000-0000-0000-$(printf '%012d' "$SP")"
  jq -n --argjson pid "$SP" --arg sid "$sid" --arg cwd "$cwd" --arg ps "$(tick "$SP")" --arg tm "$1:@1.%1" \
    "{pid:\$pid, sessionId:\$sid, cwd:\$cwd, procStart:\$ps, kind:\"interactive\", tmux:\$tm} | $2" > "$S2/$SP.json"
  TR="$P2/$(printf '%s' "$cwd" | sed 's/[^A-Za-z0-9]/-/g')/$sid.jsonl"; mkdir -p "$(dirname "$TR")"
  echo '{"type":"user","timestamp":"2026-01-01T00:00:00.000Z"}' > "$TR"
}
echo '{not json' > "$S2/999999998.json"
run2; has "an unreadable record: warn, never ok" "$OUT" "CHECK hook-load warn · 1 session record(s) could not be judged: record 999999998.json unreadable"
rm -f "$S2/999999998.json"
rec2 nops 'del(.procStart)'; NP=$SP
run2; has "a live Claude with no procStart: warn, named" "$OUT" "record $NP.json has no procStart"
rm -f "$S2/$NP.json"
rec2 nokind 'del(.kind)'; NK=$SP
run2; has "a live Claude with no kind: warn, named" "$OUT" "record $NK.json has no kind"
rm -f "$S2/$NK.json"
sleep 2.1; rec2 empt '.tmux = "" | .name = "named-one"'
run2; has "an empty tmux field shifts nothing: counted, ok" "$OUT" "CHECK hook-load ok · 1 live sessions"
sleep 2.1; touch "$H2"; run2; has "... and named by its name when stale" "$OUT" "named-one ("
rm -f "$S2"/*.json
# the 1 s margin with a readable transcript and no reload: a start right after the change is still stale
touch "$H2"; rec2 margin '.'
run2; has "a start within 1 s of the change, transcript readable, no reload: stale" "$OUT" "1 of 1 live sessions loaded before"
MT=$TR; MC=$(stat -c %Z "$H2")
sleep 2.1; rm -f "$S2"/*.json; rec2 later '.'; LT=$TR
run2; has "margin control: a start 2 s after the change, margin 1: ok" "$OUT" "CHECK hook-load ok · 1 live sessions"
run2 DREAMTEAM_HOOK_LOAD_MARGIN=3600; has "the margin is applied: the same start with margin 3600 is stale" "$OUT" "1 of 1 live sessions loaded before"
reload_line "$LT" "$(( $(date +%s) - 1 ))"
run2 DREAMTEAM_HOOK_LOAD_MARGIN=3600; has "... and a verified reload after the change clears it" "$OUT" "CHECK hook-load ok · 1 live sessions"
for v in x -1 1.5 ''; do run2 DREAMTEAM_HOOK_LOAD_MARGIN="$v"; has "margin setting '$v': fail" "$OUT" "CHECK hook-load fail · the margin setting"; done
for f in "$S2"/*.json; do [ "$(jq -r .tmux "$f")" = "later:@1.%1" ] && rm -f "$f"; done
rec2 margin '.'; MT=$TR   # back to one stale session for the shape tests below
sleep 2.1; touch "$H2"; MC=$(stat -c %Z "$H2")
# a system local_command line that carries "Reloaded: " but is not the reload report (the command echo) does not count
jq -nc --arg ts "$(date -u -d "@$((MC + 1))" +%Y-%m-%dT%H:%M:%S.000Z)" \
  '{type:"system", subtype:"local_command", content:"<command-name>/reload-plugins</command-name> Reloaded: 1 hooks", timestamp:$ts}' >> "$MT"
run2; has "a local_command line that is not the stdout report: not a reload" "$OUT" "1 of 1 live sessions loaded before"
# a nested subtype in a user line does not count; a real event with spaced JSON does
jq -nc --arg ts "$(date -u -d "@$((MC + 1))" +%Y-%m-%dT%H:%M:%S.000Z)" \
  '{type:"user", subtype:"local_command", message:{subtype:"local_command", content:"<local-command-stdout>Reloaded: 1 hooks"}, timestamp:$ts}' >> "$MT"
jq -nc --arg ts "$(date -u -d "@$((MC + 1))" +%Y-%m-%dT%H:%M:%S.000Z)" \
  '{type:"user", subtype:"local_command", content:"<local-command-stdout>Reloaded: 1 hooks", timestamp:$ts}' >> "$MT"
run2; has "a user record carrying subtype and the reload text: not a reload" "$OUT" "1 of 1 live sessions loaded before"
# a reload stamped an hour ahead is no evidence
jq -nc --arg ts "$(date -u -d "@$(( $(date +%s) + 3600 ))" +%Y-%m-%dT%H:%M:%S.000Z)" \
  '{type:"system", subtype:"local_command", content:"<local-command-stdout>Reloaded: 1 hooks", timestamp:$ts}' >> "$MT"
run2; has "a reload stamped an hour in the future: not evidence" "$OUT" "1 of 1 live sessions loaded before"
printf '{"type": "system", "subtype": "local_command", "content": "<local-command-stdout>Reloaded: 1 hooks", "timestamp": "%s"}\n' \
  "$(date -u -d "@$((MC + 1))" +%Y-%m-%dT%H:%M:%S.000Z)" >> "$MT"
run2; has "a real reload event written with spaces after the colons: counted" "$OUT" "CHECK hook-load ok · 1 live sessions"
# a transcript that cannot be read is said, never passed
sleep 2.1; touch "$H2"; chmod 000 "$MT"
run2; has "an unreadable transcript: stale, said" "$OUT" ", transcript unreadable)"
chmod 600 "$MT"
# xreview #475 r2: the LAST reload event in transcript order decides, never the greatest stamp; an untrusted last
# stamp is said, and an earlier good reload is not used in its place.
sleep 2.1; touch "$H2"; MC=$(stat -c %Z "$H2")
rl() { jq -nc --arg ts "$2" '{type:"system", subtype:"local_command", content:"<local-command-stdout>Reloaded: 1 hooks", timestamp:$ts}' >> "$1"; }
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z; }
rl "$MT" "$(iso $((MC + 1)))"; rl "$MT" "$(iso $((MC - 10)))"
run2; has "two reloads, the later in the file stamped before the change: stale (the last event decides)" "$OUT" "1 of 1 live sessions loaded before"
rl "$MT" "$(iso $((MC + 1)))"; rl "$MT" "$(iso $(( $(date +%s) + 3600 )))"
run2; has "a good reload followed by a future-stamped one: stale, said" "$OUT" ", last reload stamp unreadable or in the future)"
rl "$MT" "$(iso $((MC + 1)))"; rl "$MT" "not-a-time"
run2; has "a good reload followed by an unreadable stamp: stale, said" "$OUT" ", last reload stamp unreadable or in the future)"
# xreview #475 r3: a truncated or malformed reload candidate after a good reload is an unknown barrier, said
rl "$MT" "$(iso $((MC + 1)))"; printf '{"type":"system","subtype":"local_command","content":"<local-command-stdout>Reloaded: 1 ho\n' >> "$MT"
run2; has "a good reload followed by a truncated reload record: stale, said" "$OUT" ", last reload record unreadable)"
rl "$MT" "$(iso $((MC + 1)))"; printf '\x7b"type":"system", Reloaded: \xff\xfe\n' >> "$MT"
run2; has "a good reload followed by a malformed (bad utf-8) reload record: stale, said" "$OUT" ", last reload record unreadable)"
printf '{"type":"system","subtype":"local_command","content":"<local-command-stdout>Reloaded: 1 ho\n' >> "$MT"; rl "$MT" "$(iso $((MC + 1)))"
run2; has "a truncated reload record followed by a good reload: the later readable one supersedes it, ok" "$OUT" "CHECK hook-load ok · 1 live sessions"
rl "$MT" "$(iso $((MC + 1)))"
run2; has "control: the last reload good and after the change: ok" "$OUT" "CHECK hook-load ok · 1 live sessions"
# xreview #475 r4: (a) a record is judged by its DECODED content, so a reload written with JSON escapes is still the
# last event; (b) a final record cut before or within the "Reloaded: " marker is an unknown barrier, never skipped;
# (c) a stamp with no timezone offset is not trusted (it would be read as this host's local time).
rl "$MT" "$(iso $((MC + 1)))"
printf '%s\n' '{"type":"system","subtype":"local_command","content":"<local-command-stdout>Reloaded\u003a 1 hooks","timestamp":"'"$(iso $((MC - 10)))"'"}' >> "$MT"
run2; has "a good reload followed by a JSON-escaped reload stamped before the change: stale (decoded content decides)" "$OUT" "1 of 1 live sessions loaded before"
rl "$MT" "$(iso $((MC + 1)))"; printf '%s' '{"type":"system","subtype":"local_command","content":"<local-command-std' >> "$MT"
run2; has "a good reload followed by a final record cut before the marker: stale, said" "$OUT" ", last reload record unreadable)"
printf '\n' >> "$MT"
rl "$MT" "$(iso $((MC + 1)))"; printf '%s\n' '{"type":"system","subtype":"local_command","content":"<local-command-stdout>Reload' >> "$MT"
run2; has "a good reload followed by a final record cut within the marker: stale, said" "$OUT" ", last reload record unreadable)"
rl "$MT" "$(iso $((MC + 1)))"; rl "$MT" "$(date -d "@$((MC + 1))" +%Y-%m-%dT%H:%M:%S)"
run2; has "a good reload followed by one whose stamp has no timezone: stale, said" "$OUT" ", last reload stamp unreadable or in the future)"
rl "$MT" "$(date -u -d "@$((MC + 1))" +%Y-%m-%dT%H:%M:%S+00:00)"
run2; has "control: a reload stamped with an explicit +00:00 offset: counted, ok" "$OUT" "CHECK hook-load ok · 1 live sessions"
# ENOENT from /proc is "gone" only when signal 0 agrees (hidepid hides live processes): a /proc that holds only stat
mkdir -p "$T/proc"; cp /proc/stat "$T/proc/stat"
run2 DREAMTEAM_HOOK_LOAD_PROC="$T/proc"; has "a live pid hidden from /proc: unknown, named, never ok" "$OUT" "alive but hidden from /proc"
for f in "$S2"/*.json; do HP=$(jq -r .pid "$f"); done; kill -KILL "$HP"; wait "$HP" 2>/dev/null
run2 DREAMTEAM_HOOK_LOAD_PROC="$T/proc"; has "control: a dead pid absent from /proc is gone: ok, 0" "$OUT" "CHECK hook-load ok · 0 live sessions"
# a short read (the file shrank between its size and its read) is said: the reader's function, with fstat made to lie
cat > "$T/shortread.py" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
import hook_load
real = os.fstat
class Big:
    def __init__(self, st): self.st_size = st.st_size + 100
hook_load.os.fstat = lambda fd: Big(real(fd))
import time
print(hook_load.last_reload(sys.argv[2], 1048576, time.time())[1])
PY
python3 -I "$T/shortread.py" "$HERE/scripts/lib" "$MT" > "$T/sr.out" 2>&1
chk "a short read is said, never read as whole" "$(cat "$T/sr.out")" "transcript read short"
# the reader failing is a fail line, never ok: a copy of the scripts whose reader crashes, then one that prints garbage
mkdir -p "$T/root/scripts/lib"; cp "$HERE/scripts/hook-load-check.sh" "$T/root/scripts/"; cp "$HERE/scripts/lib/check-line.sh" "$T/root/scripts/lib/"
echo 'raise SystemExit(3)' > "$T/root/scripts/lib/hook_load.py"
run2 CLAUDE_PLUGIN_ROOT="$T/root"; has "a reader that crashes: fail" "$OUT" "CHECK hook-load fail · the reader failed (exit 3)"
echo 'print("ok")' > "$T/root/scripts/lib/hook_load.py"
run2 CLAUDE_PLUGIN_ROOT="$T/root"; has "a reader that prints no fact: fail" "$OUT" "CHECK hook-load fail · the reader failed"
printf 'print("ok\\tfine")\nprint("ok\\tagain")\n' > "$T/root/scripts/lib/hook_load.py"
run2 CLAUDE_PLUGIN_ROOT="$T/root"; has "a reader that prints two lines: fail" "$OUT" "CHECK hook-load fail · the reader failed"
printf 'print("ok\\tfine")\nraise SystemExit(3)\n' > "$T/root/scripts/lib/hook_load.py"
run2 CLAUDE_PLUGIN_ROOT="$T/root"; has "a reader that prints a good line, then exits 3: fail" "$OUT" "CHECK hook-load fail · the reader failed (exit 3)"
printf 'print("ok\\t")\n' > "$T/root/scripts/lib/hook_load.py"
run2 CLAUDE_PLUGIN_ROOT="$T/root"; has "a reader that prints a status and an empty fact: fail" "$OUT" "CHECK hook-load fail · the reader failed"
# 9. Fails, never ok.
run DREAMTEAM_HOOK_LOAD_HOOKS="$T/none.json"; has "hooks.json missing: fail" "$OUT" "CHECK hook-load fail · hooks.json is missing"
ln -s "$HJ" "$T/link.json"; run DREAMTEAM_HOOK_LOAD_HOOKS="$T/link.json"; has "hooks.json a symlink: fail" "$OUT" "CHECK hook-load fail · hooks.json is missing, a symlink"
run DREAMTEAM_HOOK_LOAD_SESSIONS="$T/nosess"; has "the sessions dir missing: fail" "$OUT" "CHECK hook-load fail · the sessions dir is missing"
for v in 0 x 012 ''; do run DREAMTEAM_HOOK_LOAD_SCAN_MB="$v"; has "scan setting '$v': fail" "$OUT" "CHECK hook-load fail · the scan setting"; done
# 10. Host name and arguments.
OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=gpu0 DREAMTEAM_HOOK_LOAD_HOOKS="$HJ" DREAMTEAM_HOOK_LOAD_SESSIONS="$T/sessions" DREAMTEAM_HOOK_LOAD_PROJECTS="$T/projects" bash "$CHK" 2>&1)
has "off familiar the name carries the host" "$OUT" "CHECK hook-load-gpu0 "
bash "$CHK" extra >/dev/null 2>&1; chk "a bad argument: 22" "$?" 22
# 11. The units.
SD="$HERE/systemd"
for u in dreamteam-hook-load.service dreamteam-hook-load.timer; do [ -f "$SD/$u" ] && ok "unit $u exists" || bad "unit $u missing"; done
grep -q 'scripts/hook-load-check.sh' "$SD/dreamteam-hook-load.service" && ok "the service runs the check" || bad "the service does not run the check"
grep -q '^OnCalendar=hourly' "$SD/dreamteam-hook-load.timer" && ok "the timer is hourly" || bad "the timer is not hourly"
if command -v systemd-analyze >/dev/null 2>&1; then
  # only lines about these units: a host's own unit files can warn too (an unrelated unit is not this check's)
  v=$(systemd-analyze --user verify "$SD/dreamteam-hook-load.service" "$SD/dreamteam-hook-load.timer" 2>&1 | grep -F 'dreamteam-hook-load' | grep -v -E 'not found|Failed to prepare|is not executable|Command .* is not' )
  [ -z "$v" ] && ok "units verify" || bad "units: $v"
fi
echo "---"; echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]
