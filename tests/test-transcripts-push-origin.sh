#!/usr/bin/env bash
# dreamteam tests — scripts/transcripts-push.sh sends only THIS host's transcripts (Flow row fa1cd859, Sen 12-18 13:4x).
# The origin rule is claude-config#302's origin_is_me: Syncthing's global record says modifiedBy is this device AND
# every version counter is this device's; anything unknown (404, HTTP 500, no version vector, API down) is not sent.
# Pins: own sent; another device's, a resumed one (mixed vector), an empty vector, a wrong-shaped answer, a 404 and a
# 500 not sent (the 500 makes the pass a warn that counts it); the API down, every lookup failing, or the phase past
# its deadline sends nothing and warns; a config found only under $XDG_CONFIG_HOME still filters; no Syncthing / src outside every folder / TRANSCRIPTS_ORIGIN=off send everything and
# say so; the API key never reaches the line. Hermetic: a stub Syncthing on loopback, a temp share, a stub mountpoint.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TP="${TP:-$ROOT/scripts/transcripts-push.sh}"
TMP="$(mktemp -d)"; SPID=""
trap '[ -z "$SPID" ] || kill "$SPID" 2>/dev/null; chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_RUNTIME_DIR="$TMP/xrd" DREAMTEAM_CHECKS_DIR="$TMP/checks" \
       DREAMTEAM_CHECK_HOST=familiar CLAUDE_PLUGIN_ROOT="$ROOT"
mkdir -p "$HOME/.claude/projects/projA" "$XDG_RUNTIME_DIR"
unset TRANSCRIPTS_APPEND TRANSCRIPTS_MAX_MB TRANSCRIPTS_QUIET_S TRANSCRIPTS_ORIGIN TRANSCRIPTS_ST_CONFIG TRANSCRIPTS_ST_API
SRC="$HOME/.claude/projects"; SHARE="$TMP/share"; DEST="$SHARE/transcripts/hostA"; mkdir -p "$SHARE"
printf '#!/bin/sh\nexit 0\n' > "$TMP/mp"; chmod +x "$TMP/mp"
export TRANSCRIPTS_SRC="$SRC" TRANSCRIPTS_MOUNT="$SHARE" TRANSCRIPTS_MOUNTPOINT_CMD="$TMP/mp" TRANSCRIPTS_MIN_FREE_GB=0 \
       TRANSCRIPTS_QUIET_S=0
KEY="k3y-$RANDOM-sekrit"; ME=AAAAAAA; OTHER=BBBBBBB

# --- the stub Syncthing: /rest/system/status and /rest/db/file from files in $STUB. modby.<rel, / as _> = the global
# modifiedBy ("ERR" = HTTP 500; "MALFORMED" = {"global": [...]}; no file = 404); ver.<rel> = the version vector,
# space-separated. A wrong key is 403. $STUB/fileerr: every file lookup is 403. $STUB/delay: seconds before each answer.
STUB="$TMP/stub"; mkdir -p "$STUB"
cat > "$TMP/stub.py" <<'PY'
import http.server, json, os, sys, urllib.parse
STUB, KEY, ME = sys.argv[1], sys.argv[2], sys.argv[3]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, code, obj):
        b = json.dumps(obj).encode(); self.send_response(code)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b)))
        self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if self.headers.get("X-API-Key") != KEY: return self.reply(403, {})
        u = urllib.parse.urlsplit(self.path); q = dict(urllib.parse.parse_qsl(u.query))
        if u.path == "/rest/system/status": return self.reply(200, {"myID": ME + "-XXXXXXX-YYYYYYY"})
        if u.path == "/rest/db/file":
            with open(os.path.join(STUB, "calls"), "a") as f: f.write(q.get("folder", "") + " " + q.get("file", "") + "\n")
            if os.path.exists(os.path.join(STUB, "fileerr")): return self.reply(403, {})
            dp = os.path.join(STUB, "delay")
            if os.path.exists(dp): import time; time.sleep(float(open(dp).read().strip() or 0))
            k = q.get("file", "").replace("/", "_"); p = os.path.join(STUB, "modby." + k)
            if not os.path.exists(p): return self.reply(404, {})
            m = open(p).read().strip()
            if m == "ERR": return self.reply(500, {})
            if m == "MALFORMED": return self.reply(200, {"global": ["unexpected"]})
            vp = os.path.join(STUB, "ver." + k)
            ver = open(vp).read().split() if os.path.exists(vp) else [m + ":1"]
            return self.reply(200, {"global": {"modifiedBy": m, "version": ver}, "local": {"size": 1}})
        self.reply(404, {})
class S(http.server.ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self, *a): pass   # a client that gave up (the deadline test) is not a stub error
s = S(("127.0.0.1", 0), H)
open(os.path.join(STUB, "port.tmp"), "w").write(str(s.server_address[1])); os.rename(os.path.join(STUB, "port.tmp"), os.path.join(STUB, "port"))
s.serve_forever()
PY
python3 "$TMP/stub.py" "$STUB" "$KEY" "$ME" & SPID=$!
for _ in $(seq 1 50); do [ -s "$STUB/port" ] && break; sleep 0.1; done
PORT=$(cat "$STUB/port" 2>/dev/null); [[ "$PORT" =~ ^[0-9]+$ ]] || { echo "FAIL: stub did not start"; exit 1; }
cfg() {   # cfg <file> <port> <folder path>
  printf '<configuration>\n<folder id="claude-config" path="%s"></folder>\n<gui enabled="true" tls="false"><address>127.0.0.1:%s</address><apikey>%s</apikey></gui>\n</configuration>\n' "$3" "$2" "$KEY" > "$1"
}
mkdir -p "$HOME/.local/state/syncthing"; CFG="$HOME/.local/state/syncthing/config.xml"
cfg "$CFG" "$PORT" "$HOME/.claude"

st()  { printf '%s\n' "$2" > "$STUB/modby.projects_projA_$1.jsonl"; [ -z "${3+x}" ] || printf '%s\n' "$3" > "$STUB/ver.projects_projA_$1.jsonl"; }
mk()  { printf '{"n":1,"s":"%s"}\n' "$1" > "$SRC/projA/$1.jsonl"; touch -d '10 minutes ago' "$SRC/projA/$1.jsonl"; }
for f in own foreign resumed emptyver unscanned err malformed; do mk "$f"; done
st own "$ME"; st foreign "$OTHER"; st resumed "$ME" "$ME:3 $OTHER:1"; st emptyver "$ME" ""; st err ERR; st malformed MALFORMED
# unscanned: no stub file -> 404
ST="$XDG_STATE_HOME/dreamteam"
bash "$TP" --init "$DEST" >/dev/null || bad "init"
touch -d "1 hour ago" "$ST/transcripts-push.cut"
sent() { ( cd "$DEST" 2>/dev/null && find . -type f -name '*.jsonl' -printf '%P\n' | sort | tr '\n' ' ' ); }
chk()  { cat "$DREAMTEAM_CHECKS_DIR"/transcripts-push* 2>/dev/null; }

# 1. the rule
out=$(bash "$TP" 2>&1); rc=$?
S=$(sent); L=$(chk)
[ "$S" = "projA/own.jsonl " ] && ok "only this host's transcript is sent (own)" || bad "sent set: [$S] rc=$rc line=[$L] out=[$out]"
for f in foreign resumed emptyver unscanned err malformed; do
  [ ! -e "$DEST/projA/$f.jsonl" ] && ok "$f is not sent" || bad "$f was sent"
done
grep -q "claude-config projects/projA/own.jsonl" "$STUB/calls" 2>/dev/null \
  && ok "the lookup names the folder id and the path below the folder root" || bad "calls: $(cat "$STUB/calls" 2>/dev/null)"
grep -q ' warn ' <<<"$L" && grep -q '1 Syncthing lookups failed' <<<"$L" \
  && ok "a failed lookup (500) makes the pass a warn that counts it" || bad "500 line: [$L]"
grep -q "2 from other hosts" <<<"$L" && grep -q "3 not known to Syncthing yet" <<<"$L" \
  && ok "the line counts other hosts' (2: foreign, resumed) and unknown (3: empty vector, 404, wrong shape) as not sent" || bad "counts: [$L]"
grep -q 'did not finish\|unreadable summary' <<<"$L" && bad "a wrong-shaped answer broke the filter: [$L]" || ok "a wrong-shaped answer is unknown, the filter finishes"
! grep -qF "$KEY" <<<"$L$out" && ok "the API key never reaches the line or the output" || bad "API key leaked"

# 2. a file that becomes known on a later pass is sent then
st unscanned "$ME"; touch "$SRC/projA/unscanned.jsonl"; touch -d '5 minutes ago' "$SRC/projA/unscanned.jsonl"
bash "$TP" >/dev/null 2>&1
[ -e "$DEST/projA/unscanned.jsonl" ] && ok "a 404 file is sent once Syncthing knows it is ours" || bad "unscanned not sent on the next pass"
rm -f "$STUB/modby.projects_projA_err.jsonl"; bash "$TP" >/dev/null 2>&1; L=$(chk)
grep -q ' ok ' <<<"$L" && ! grep -q 'lookups failed' <<<"$L" && ok "no failed lookup (a 404 is not a failure): an ok line" || bad "steady line not ok: [$L]"

# 2b. every file lookup failing while the status call works: nothing sent, a warn naming it
rm -rf "$DEST"; mkdir -p "$DEST"; : > "$STUB/fileerr"
bash "$TP" >/dev/null 2>&1; L=$(chk); rm -f "$STUB/fileerr"
[ -z "$(sent)" ] && grep -q ' warn ' <<<"$L" && grep -q 'lookups' <<<"$L" \
  && ok "every lookup failing (403): nothing sent, a warn (why=lookups), never ok" || bad "all-403: [$L] sent=[$(sent)]"

# 2c. the origin phase has one deadline: slow lookups past it send nothing and warn
rm -rf "$DEST"; mkdir -p "$DEST"; echo 0.6 > "$STUB/delay"
t0=$(date +%s); TRANSCRIPTS_ORIGIN_BUDGET_S=2 bash "$TP" >/dev/null 2>&1; t1=$(date +%s); L=$(chk); rm -f "$STUB/delay"
[ -z "$(sent)" ] && grep -q 'deadline' <<<"$L" && ok "past the phase deadline: nothing sent, a warn naming the deadline" || bad "deadline: [$L] sent=[$(sent)]"
[ $((t1 - t0)) -le 6 ] && ok "the deadline bounds the phase ($((t1 - t0)) s for a 2 s budget)" || bad "deadline took $((t1 - t0)) s"

# 2d. a config found only under $XDG_CONFIG_HOME still filters (no fail-open to nosync)
rm -rf "$DEST"; mkdir -p "$DEST" "$TMP/xdgc/syncthing"; mv "$CFG" "$TMP/xdgc/syncthing/config.xml"
XDG_CONFIG_HOME="$TMP/xdgc" bash "$TP" >/dev/null 2>&1; L=$(chk)
[ -e "$DEST/projA/own.jsonl" ] && [ ! -e "$DEST/projA/foreign.jsonl" ] \
  && ok "config only under \$XDG_CONFIG_HOME: the rule still applies" || bad "xdg config: [$L] sent=[$(sent)]"
mv "$TMP/xdgc/syncthing/config.xml" "$CFG"

# 3. the API down: nothing sent, a warn line that says why
rm -rf "$DEST"; mkdir -p "$DEST"; cfg "$CFG" 1 "$HOME/.claude"
bash "$TP" >/dev/null 2>&1; L=$(chk)
[ -z "$(sent)" ] && ok "API down: nothing is sent (unknown = not sent)" || bad "API down sent: $(sent)"
grep -q ' warn ' <<<"$L" && grep -q 'Syncthing' <<<"$L" && ok "API down is a warn line naming Syncthing" || bad "API-down line: [$L]"

# 4. a non-loopback API address is refused (the key never leaves the host)
cfg "$CFG" "$PORT" "$HOME/.claude"; sed -i 's#127.0.0.1:#10.9.8.7:#' "$CFG"
bash "$TP" >/dev/null 2>&1; L=$(chk)
[ -z "$(sent)" ] && grep -q 'notloopback' <<<"$L" && ok "a non-loopback API address: nothing sent, said" || bad "non-loopback: [$L] sent=[$(sent)]"

# 5. no Syncthing on this host: nothing can have been received, everything is sent, and the line says so
rm -f "$CFG"; bash "$TP" >/dev/null 2>&1; L=$(chk)
[ "$(sent)" = "projA/emptyver.jsonl projA/err.jsonl projA/foreign.jsonl projA/malformed.jsonl projA/own.jsonl projA/resumed.jsonl projA/unscanned.jsonl " ] \
  && ok "no Syncthing config: every transcript is sent" || bad "nosync sent: [$(sent)]"
! grep -q 'origin' <<<"$L" && ok "the nosync line is the line from before the filter (nothing can have been received)" || bad "nosync line: [$L]"

# 6. src outside every Syncthing folder: everything is sent, said
rm -rf "$DEST"; mkdir -p "$DEST"; cfg "$CFG" "$PORT" "$TMP/elsewhere"
bash "$TP" >/dev/null 2>&1; L=$(chk)
[ -e "$DEST/projA/foreign.jsonl" ] && grep -q 'in no Syncthing folder' <<<"$L" && ok "src in no folder: everything is sent, said" || bad "nofolder: [$L] sent=[$(sent)]"

# 7. the switch: TRANSCRIPTS_ORIGIN=off sends everything and the line says the filter is off
rm -rf "$DEST"; mkdir -p "$DEST"; cfg "$CFG" "$PORT" "$HOME/.claude"
TRANSCRIPTS_ORIGIN=off bash "$TP" >/dev/null 2>&1; L=$(chk)
[ -e "$DEST/projA/foreign.jsonl" ] && grep -q 'origin filter off' <<<"$L" && ok "TRANSCRIPTS_ORIGIN=off: everything sent, said" || bad "off: [$L]"
TRANSCRIPTS_ORIGIN=bogus bash "$TP" >/dev/null 2>&1; L=$(chk)
grep -q ' fail ' <<<"$L" && ok "a bad TRANSCRIPTS_ORIGIN value is a fail line" || bad "bogus origin: [$L]"

# 8. parity with claude-config#302 origin_is_me (the same table both tools must agree on)
par=$(python3 - "$ROOT/scripts/lib" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); from st_origin import origin_is_me as f
me = "AAAAAAA"; cases = [
  ({"global": {"modifiedBy": me, "version": [me + ":1"]}}, True),
  ({"global": {"modifiedBy": "BBBBBBB", "version": ["BBBBBBB:1"]}}, False),
  ({"global": {"modifiedBy": "BBBBBBB", "version": [me + ":1"]}}, False),
  ({"global": {"modifiedBy": me, "version": [me + ":3", "BBBBBBB:1"]}}, False),
  ({"global": {"modifiedBy": me, "version": []}}, False),
  ({"global": {"modifiedBy": me}}, False), ({}, False)]
print(sum(f(d, me) == want for d, want in cases), len(cases))
PY
)
[ "$par" = "7 7" ] && ok "origin_is_me agrees with the claude-config#302 table (7/7)" || bad "parity: $par"
wf=$(python3 -I - "$ROOT/scripts/lib" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); from st_origin import well_formed as f
cases = [({"global": {"modifiedBy": "A", "version": ["A:1"]}}, True), ({"global": ["unexpected"]}, False),
  ({"global": {"modifiedBy": 3, "version": ["A:1"]}}, False), ({"global": {"version": "A:1"}}, False),
  ({"global": {"version": [1]}}, False), ({"global": {"version": []}}, False), ([], False), ({}, False)]
print(sum(f(d) == want for d, want in cases), len(cases))
PY
)
[ "$wf" = "8 8" ] && ok "well_formed accepts only the documented shape (8/8)" || bad "well_formed: $wf"

echo "test-transcripts-push-origin: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
