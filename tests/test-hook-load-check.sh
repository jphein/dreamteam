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
cp "$(command -v sleep)" "$T/bin/claude"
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
  v=$(systemd-analyze --user verify "$SD/dreamteam-hook-load.service" "$SD/dreamteam-hook-load.timer" 2>&1 | grep -v -E 'not found|Failed to prepare|is not executable|Command .* is not' )
  [ -z "$v" ] && ok "units verify" || bad "units: $v"
fi
echo "---"; echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]
