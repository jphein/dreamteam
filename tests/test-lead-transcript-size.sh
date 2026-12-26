#!/usr/bin/env bash
# CHECK lead-transcript-size-host-a (scripts/lead-transcript-size-check.sh) on fixture state: a private lead record, a private
# projects dir, a private checks dir and a fixed host name. Every transcript here is SPARSE (truncate -s), so the
# suite writes and reads no real bytes however large the sizes are.
#   ok / warn / fail and their edges (exactly the limit is not over it) · the thresholds from env, from config, env
#   over config, and bad settings as a fail · no lead record, or a record without a session id, is a fail that says
#   why, never an ok · no transcript of the lead's id is a fail · a bigger, newer transcript that is NOT the lead's is
#   never reported as the lead's (and the same file IS reported once the record names it: the instrument can see) ·
#   a symlinked transcript is refused · the transcript is found by id when the session was resumed in another dir ·
#   the line's shape, the host suffix, --json (and an inherited switch ignored), a bad argument · the docs exist.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/lead-transcript-size-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-lts.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
# nothing of the caller's may pick another tree, another registry or other limits
unset CLAUDE_PLUGIN_ROOT DREAMTEAM_LANE_REGISTRY_CMD DREAMTEAM_CONFIG CHECK_LINE_JSON CHECK_LINE_ITEMS
unset DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB DREAMTEAM_LANE_TRANSCRIPT_WARN_MB DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' found in: $2)" ;; *) ok "$1" ;; esac; }

LEAD_SID=11111111-2222-4333-8444-555555555555
OTHER_SID=99999999-8888-4777-8666-555555555555
ST="$T/state"; PJ="$T/projects"; CWD="$T/lead-home"; CK="$T/checks"
mkdir -p "$ST" "$PJ" "$CWD" "$CK"; chmod 700 "$ST"
KEY=$(printf '%s' "$CWD" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "$PJ/$KEY"
record() {   # record <sid|"">: the lead record as lead-session-write.sh writes it (0600)
  { [ -z "$1" ] || printf 'session=%s\n' "$1"; printf 'pane=spire:0.0\ncwd=%s\nlaunch=bash /x/lead-launch.sh\n' "$CWD"; } > "$ST/lead.session"
  chmod 600 "$ST/lead.session"
}
sparse() { rm -f "$1"; truncate -s "$2" "$1"; }   # sparse: no data blocks, nothing real written or read
run() {   # run [env…] [-- args…]: the line in $OUT, rc in $RC
  local e=() a=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do e+=("$1"); shift; done
  [ "${1:-}" = -- ] && { shift; a=("$@"); }
  OUT=$(env -u CHECK_LINE_JSON -u CHECK_LINE_ITEMS -u DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB -u DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB \
        DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=host-a LEAD_WATCHDOG_STATE="$ST" DREAMTEAM_CLAUDE_PROJECTS="$PJ" \
        DREAMTEAM_CONFIG="$T/none.json" "${e[@]}" bash "$CHK" "${a[@]}" 2>&1); RC=$?
}
LT="$PJ/$KEY/$LEAD_SID.jsonl"
record "$LEAD_SID"

# 1 ok, warn, fail
sparse "$LT" 120000000; run
chk "ok: rc 0" "$RC" 0
has "ok: status, size and limits" "$OUT" "CHECK lead-transcript-size-host-a ok · lead transcript 120 MB (session 11111111), warn over 300 MB, fail over 500 MB ·"
chk "ok: the published file holds the line" "$(cat "$CK/lead-transcript-size-host-a.line" 2>/dev/null)" "$OUT"
sparse "$LT" 320000000; run
chk "warn: rc 0 (a line was published)" "$RC" 0
has "warn: status and size" "$OUT" "CHECK lead-transcript-size-host-a warn · lead transcript 320 MB (session 11111111), over the 300 MB warn limit"
has "warn: points at the runbook" "$OUT" "docs/LEAD-ROTATION.md"
sparse "$LT" 520000000; run
has "fail: status and size" "$OUT" "CHECK lead-transcript-size-host-a fail · lead transcript 520 MB (session 11111111), over the 500 MB limit"
has "fail: points at the runbook" "$OUT" "docs/LEAD-ROTATION.md"
# 2 the edges: exactly a limit is not over it (1 MB = 1000000 bytes)
sparse "$LT" 300000000; run; has "edge: 300000000 bytes is ok" "$OUT" "lead-transcript-size-host-a ok"
sparse "$LT" 300000001; run; has "edge: 300000001 bytes warns" "$OUT" "lead-transcript-size-host-a warn"
has "edge: one byte over is shown in bytes, not as the limit" "$OUT" "lead transcript 300000001 bytes (session"
sparse "$LT" 500000000; run; has "edge: 500000000 bytes warns, not fails" "$OUT" "lead-transcript-size-host-a warn"
sparse "$LT" 500000001; run; has "edge: 500000001 bytes fails" "$OUT" "lead-transcript-size-host-a fail"
has "edge: one byte over the fail limit is shown in bytes" "$OUT" "lead transcript 500000001 bytes (session"
# 3 the thresholds are settings: env, config, env over config, and a bad one is a fail
sparse "$LT" 120000000
run DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB=100; has "env: warn 100 MB warns on 120 MB" "$OUT" "lead-transcript-size-host-a warn"
run DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB=50 DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB=110; has "env: fail 110 MB fails on 120 MB" "$OUT" "lead-transcript-size-host-a fail"
run DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB=010 DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB=500; has "env: 010 is ten, never octal" "$OUT" "over the 10 MB warn limit"
printf '{"leadTranscript":{"warnMB":100,"failMB":400}}\n' > "$T/cfg.json"
run DREAMTEAM_CONFIG="$T/cfg.json"; has "config: warnMB 100 warns on 120 MB" "$OUT" "over the 100 MB warn limit (fail over 400 MB)"
run DREAMTEAM_CONFIG="$T/cfg.json" DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB=200; has "env beats config" "$OUT" "lead transcript 120 MB (session 11111111), warn over 200 MB, fail over 400 MB"
for v in 0 abc -5 1.5 10000001; do
  run DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB="$v"; has "env warn '$v' is a fail" "$OUT" "lead-transcript-size-host-a fail"
done
run DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB=500 DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB=500; has "warn not below fail is a fail" "$OUT" "lead-transcript-size-host-a fail"
has "warn not below fail says so" "$OUT" "below the fail limit"
printf '{"leadTranscript":{"warnMB":"100"}}\n' > "$T/cfg-bad.json"
run DREAMTEAM_CONFIG="$T/cfg-bad.json"; has "config: a string is a fail" "$OUT" "lead-transcript-size-host-a fail"
printf '{"leadTranscript":{"warnMB":100}\n' > "$T/cfg-broken.json"
run DREAMTEAM_CONFIG="$T/cfg-broken.json"; has "config: a broken base gives the defaults" "$OUT" "warn over 300 MB"
# 4 the lead's id missing is a fail with its reason, never an ok
rm -f "$ST/lead.session"; run
has "no record: fail" "$OUT" "CHECK lead-transcript-size-host-a fail ·"
has "no record: says why" "$OUT" "there is no lead.session"
hasnt "no record: never ok" "$OUT" "lead-transcript-size-host-a ok"
record ""; run
has "record without a session id: fail" "$OUT" "lead-transcript-size-host-a fail"
has "record without a session id: says why" "$OUT" "session, pane and cwd must each be there exactly once"
record "not-a-session-id"; run; has "a session= that is not an id: fail" "$OUT" "lead-transcript-size-host-a fail"
record "$LEAD_SID"; chmod 666 "$ST/lead.session"; run; has "a record others can write: fail" "$OUT" "can be written by others"
record "$LEAD_SID"
# 5 no transcript of the lead's id is a fail (an instrument that cannot see has measured nothing)
rm -f "$LT"; run
has "no transcript: fail" "$OUT" "lead-transcript-size-host-a fail"
has "no transcript: says so" "$OUT" "no transcript of the lead's session"
hasnt "no transcript: never ok" "$OUT" "lead-transcript-size-host-a ok"
has "no transcript: names the id the record gives" "$OUT" "session 11111111"
# 6 POSITIVE CONTROL: a bigger, newer transcript that is not the lead's is never reported as the lead's
sparse "$LT" 120000000; touch -d '2 hours ago' "$LT"
OT="$PJ/$KEY/$OTHER_SID.jsonl"; sparse "$OT" 900000000
[ "$OT" -nt "$LT" ] && ok "control: the other transcript is the newer one" || bad "control: the other transcript is the newer one"
run
has "control: the lead's own 120 MB is reported" "$OUT" "lead-transcript-size-host-a ok · lead transcript 120 MB (session 11111111)"
hasnt "control: the 900 MB one is not reported" "$OUT" "900 MB"
hasnt "control: the other session is not named" "$OUT" "99999999"
record "$OTHER_SID"; run
has "control: the instrument sees the big one once the record names it" "$OUT" "lead-transcript-size-host-a fail · lead transcript 900 MB (session 99999999)"
record "$LEAD_SID"; rm -f "$OT"
# 7 a symlink is refused, never followed; a directory at the name is refused
sparse "$T/elsewhere.jsonl" 120000000; rm -f "$LT"; ln -s "$T/elsewhere.jsonl" "$LT"; run
has "symlinked transcript: fail" "$OUT" "lead-transcript-size-host-a fail"
rm -f "$LT"; mkdir "$LT"; run; has "a directory at the name: fail" "$OUT" "lead-transcript-size-host-a fail"
rmdir "$LT"
# 8 resumed in another directory: found by its id, under exactly one other project dir; two is ambiguous
mkdir -p "$PJ/-somewhere-else" "$PJ/-third"; sparse "$PJ/-somewhere-else/$LEAD_SID.jsonl" 320000000; run
has "by id in another project dir: measured" "$OUT" "lead-transcript-size-host-a warn · lead transcript 320 MB"
sparse "$PJ/-third/$LEAD_SID.jsonl" 10; run
has "two transcripts of the id elsewhere: fail" "$OUT" "lead-transcript-size-host-a fail"
has "two transcripts: says how many" "$OUT" "2 transcripts of the lead's session"
sparse "$LT" 120000000; run
has "the record's own project dir wins over the others" "$OUT" "lead-transcript-size-host-a ok · lead transcript 120 MB"
rm -f "$PJ/-somewhere-else/$LEAD_SID.jsonl" "$PJ/-third/$LEAD_SID.jsonl"
# 9 the shape of the line, the host suffix, --json, arguments
sparse "$LT" 320000000; run
n=$(printf '%s' "$OUT" | awk -F' · ' '{print NF}'); chk "the line has exactly three segments" "$n" 3
OUT=$(env DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=otherhost LEAD_WATCHDOG_STATE="$ST" DREAMTEAM_CLAUDE_PROJECTS="$PJ" DREAMTEAM_CONFIG="$T/none.json" bash "$CHK" 2>&1)
has "name carries the host off the default host" "$OUT" "CHECK lead-transcript-size-otherhost warn"
rm -f "$CK/lead-transcript-size-host-a.json"
run CHECK_LINE_JSON=1; [ -e "$CK/lead-transcript-size-host-a.json" ] && bad "an inherited CHECK_LINE_JSON is ignored" || ok "an inherited CHECK_LINE_JSON is ignored"
run -- --json; chk "--json: rc 0" "$RC" 0
J="$CK/lead-transcript-size-host-a.json"
if command -v jq >/dev/null 2>&1 && [ -f "$J" ]; then
  chk "--json: the sidecar's line is the published line" "$(jq -r .line "$J")" "$(cat "$CK/lead-transcript-size-host-a.line")"
  chk "--json: items" "$(jq -c .items "$J")" "[[\"$LEAD_SID\",\"320000000\",\"300\",\"500\"]]"
else bad "--json: a sidecar was written"; fi
run -- --nope; chk "a bad argument is 22" "$RC" 22
# 10 the fixtures stayed sparse: nothing real was written for them
blocks=$(stat -c %b "$LT"); chk "the fixture holds no data blocks" "$blocks" 0
# 11 the docs
grep -q '^| lead-transcript-size ' "$HERE/docs/CHECKS.md" && ok "docs/CHECKS.md has the row" || bad "docs/CHECKS.md has the row"
R="$HERE/docs/LEAD-ROTATION.md"
[ -f "$R" ] && ok "the runbook exists" || bad "the runbook exists"
grep -qi 'a teammate never kills or rotates the lead' "$R" 2>/dev/null && ok "the runbook says a teammate never kills or rotates the lead" || bad "the runbook says a teammate never kills or rotates the lead"
echo "lead-transcript-size: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
