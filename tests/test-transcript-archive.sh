#!/usr/bin/env bash
# scripts/transcript-archive.sh: move this host's big, finished, mined transcripts to the archive (Flow row de3e7154).
# Covers: dry run is the default and touches nothing; --real moves a file (copy, sha256 proven on both sides, a
# 1-line .archived marker, then the source removed); a file under the size floor is not listed; every guard keeps
# the file where it is and says why: live by a sessions/<pid>.json of a running pid, by a lane-registry record (any
# host), by lead.session; another host's file by Syncthing's record; changed within the quiet window; held open by a
# process; palace 0 drawers, palace unreachable, mining lag over the bound; free space at the archive under the
# floor; a copy that does not match; a source that changed after the copy; a name already at the archive with other
# content; a symlinked transcript. A remote destination goes over ssh (stubbed); usage errors are 2. After a move the
# local Syncthing is asked once to scan the removed file and its marker (stubbed; the real st_origin.py --scan request
# against a loopback stand-in), never on a dry run or a failed move, and a scan that fails leaves the move done.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/transcript-archive.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${TMPDIR:-/tmp}/ta-test.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"

# curl stub: the palace answer for a path comes from $T/palace/<basename>.json; none = an HTTP failure.
# Each call appends its argv (one arg per line) to $TA_TEST_CURLARGV, and a config read with `-K -` to $TA_TEST_CURLCFG.
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
[ -z "${TA_TEST_CURLARGV:-}" ] || { printf '%s\n' "$@"; echo "--"; } >> "$TA_TEST_CURLARGV"
[ -z "${TA_TEST_CURLENV:-}" ] || env >> "$TA_TEST_CURLENV"   # what curl inherits
k=0; prev=""; for a in "$@"; do [ "$prev $a" != "-K -" ] || k=1; prev=$a; done
if [ "$k" = 1 ]; then cfg=$(cat); [ -z "${TA_TEST_CURLCFG:-}" ] || printf '%s\n' "$cfg" >> "$TA_TEST_CURLCFG"
elif [ "${TA_TEST_CURL_EATS:-0}" != 0 ]; then cat > /dev/null; fi   # a reader of stdin inside the loop
p=""; for a in "$@"; do case "$a" in path=*) p=${a#path=};; esac; done
f="$TA_TEST_PALACE/$(basename "$p").json"
[ -f "$f" ] || exit 22
cat "$f"
EOF
# lane-registry stub: rows from $TA_TEST_REG (name host parked sid cwd model, tab-separated).
cat > "$T/bin/lane-registry" <<'EOF'
#!/usr/bin/env bash
[ "$1 ${2:-}" = "list --all" ] || exit 2
cat "$TA_TEST_REG" 2>/dev/null; exit 0
EOF
# ssh stub: run the remote command here (the destination path is a local dir in the tests).
cat > "$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
n=0
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -n) n=1; shift;; --) shift; break;; -*) shift;; *) shift; break;; esac; done
echo "n=$n $*" >> "$TA_TEST_SSHLOG"
case "$*" in rsync\ --server*) exec bash -c "$*";; esac   # rsync's own channel: stdin is the protocol
[ "$n" = 1 ] || [ "${TA_TEST_SSH_EATS:-0}" = 0 ] || cat > /dev/null   # real ssh forwards (reads) its stdin unless -n
exec bash -c "$*" < /dev/null
EOF
# Syncthing scan stub (TA_SCAN_CMD): logs its argv on one line, then whether the source and its marker exist at the
# moment of the call; exits $TA_TEST_SCAN_RC (default 0). Never the real Syncthing.
cat > "$T/bin/st-scan" <<'EOF'
#!/usr/bin/env bash
src=""; a=("$@"); for ((i = 0; i < ${#a[@]}; i++)); do [ "${a[i]}" != --src ] || src=${a[i+1]}; done
{ echo "argv: $*"
  for r in "$@"; do case "$r" in */*.jsonl) [ -e "$src/$r" ] && echo "exists $r" || echo "gone $r";; */*.archived) [ -e "$src/$r" ] && echo "exists $r" || echo "gone $r";; esac; done
} >> "$TA_TEST_SCANLOG"
exit "${TA_TEST_SCAN_RC:-0}"
EOF
chmod +x "$T/bin/"*

setup() {   # fresh tree: src/<proj>/<sid>.jsonl of $2 bytes (default 300), old enough, mined
  local c=$1
  C="$T/$c"; rm -rf "$C"; mkdir -p "$C/src/-p-one" "$C/dest" "$C/palace" "$C/sessions" "$C/state"
  SID=aaaaaaaa-1111-2222-3333-444444444444
  F="$C/src/-p-one/$SID.jsonl"
  head -c "${2:-300}" /dev/urandom | base64 -w0 > "$F"; echo >> "$F"
  touch -d '3 days ago' "$F"
  printf '{"exists":true,"drawers":12,"lag_s":0}\n' > "$C/palace/$SID.jsonl.json"
  : > "$C/reg"; : > "$C/sshlog"; : > "$C/scanlog"
}
run() {   # run the script with the case's seams; output in $OUT, status in $RC
  OUT=$(env PATH="$T/bin:$PATH" TA_MIN_FREE_GB=0 TA_TEST_PALACE="$C/palace" TA_TEST_REG="$C/reg" TA_TEST_SSHLOG="$C/sshlog" \
    TA_SRC="$C/src" TA_DEST="${DEST:-$C/dest}" TA_HOST=hostx TA_MIN_BYTES=100 TA_ORIGIN=off \
    TA_PALACE_ENV="$C/penv" TA_PALACE_URL=http://palace.test TA_SESSIONS="$C/sessions" TA_LEAD_SESSION="$C/state/lead.session" \
    TA_REGISTRY="$T/bin/lane-registry" TA_LOCK="$C/lock" TA_SCAN_CMD="${SCAN_CMD-$T/bin/st-scan}" TA_TEST_SCANLOG="$C/scanlog" \
    ${EXTRA_ENV:-} bash "$S" "$@" < /dev/null 2>&1); RC=$?
}
printf 'PALACE_API_KEY=k\n' > "$T/penv0"
fresh() { setup "$@"; cp "$T/penv0" "$C/penv"; }
kept() {  # $1 label, $2 expected reason fragment
  if [ -f "$F" ] && [ ! -e "$F.archived" ] && [ -z "$(ls -A "$C/dest")" ] && grep -q -- "$2" <<<"$OUT"; then ok "$1"
  else bad "$1 (rc=$RC) $OUT"; fi
}

# 1. dry run is the default
fresh dry
run
if [ "$RC" = 0 ] && [ -f "$F" ] && [ -z "$(ls -A "$C/dest")" ] && grep -q "would archive .*$SID.jsonl" <<<"$OUT" \
   && grep -q 'dry run' <<<"$OUT"; then ok "dry run is the default: listed, nothing copied or removed"
else bad "dry default (rc=$RC) $OUT"; fi
[ ! -s "$C/scanlog" ] && ok "dry run: no Syncthing scan asked" || bad "dry run asked a scan: $(cat "$C/scanlog")"

# 2. --real moves it
fresh real
want=$(sha256sum < "$F" | cut -d' ' -f1)
run --real
D="$C/dest/hostx/-p-one/$SID.jsonl"
if [ "$RC" = 0 ] && [ ! -e "$F" ] && [ -f "$D" ] && [ "$(sha256sum < "$D" | cut -d' ' -f1)" = "$want" ] \
   && [ -f "$F.archived" ] && [ "$(wc -l < "$F.archived")" = 1 ] && grep -q "$want" "$F.archived" \
   && grep -q "archived .*$SID.jsonl" <<<"$OUT"; then ok "--real: copied, sha256 proven, marker, source removed"
else bad "--real move (rc=$RC) $OUT"; fi
# 2b. after the move the local Syncthing is asked to scan the removed file and its marker, once, after the removal:
# other hosts would otherwise keep the file until their next rescan (Flow row 637922f6)
if [ "$(grep -c '^argv:' "$C/scanlog")" = 1 ] && grep -q -- "^argv: .*--src $C/src " "$C/scanlog" \
   && grep -qx "gone -p-one/$SID.jsonl" "$C/scanlog" && grep -qx "exists -p-one/$SID.jsonl.archived" "$C/scanlog" \
   && grep -qi "syncthing.*scan" <<<"$OUT"; then ok "--real: Syncthing asked once to scan the removed file and its marker, after the removal"
else bad "scan after the move (rc=$RC): $(cat "$C/scanlog") | $OUT"; fi
# 2c. the scan cannot be asked: the move stands (rc 0), and the line says other hosts wait for their rescan
fresh scanfail
EXTRA_ENV="TA_TEST_SCAN_RC=1" run --real; EXTRA_ENV=""
if [ "$RC" = 0 ] && [ ! -e "$F" ] && [ -f "$F.archived" ] && grep -q '^argv:' "$C/scanlog" && grep -q "next rescan" <<<"$OUT" \
   && grep -q "1 archived" <<<"$OUT"; then ok "a scan that fails leaves the move done (rc 0) and says other hosts wait for their rescan"
else bad "scan failure (rc=$RC): $(cat "$C/scanlog") | $OUT"; fi
# 2d. TA_SCAN=off: no scan asked (control for the seam)
fresh scanoff
EXTRA_ENV="TA_SCAN=off" run --real; EXTRA_ENV=""
if [ "$RC" = 0 ] && [ ! -e "$F" ] && [ ! -s "$C/scanlog" ]; then ok "TA_SCAN=off: moved, no scan asked"
else bad "scan off (rc=$RC): $(cat "$C/scanlog") | $OUT"; fi

# 3. under the size floor: not a candidate
fresh small 30
run --real
if [ -f "$F" ] && [ -z "$(ls -A "$C/dest")" ] && ! grep -q "$SID" <<<"$OUT"; then ok "a file under the floor is not listed"
else bad "size floor (rc=$RC) $OUT"; fi

# 4. live by a sessions file of a running pid
fresh live1
printf '{"sessionId":"%s","pid":%s}\n' "$SID" "$$" > "$C/sessions/$$.json"
run --real; kept "live by a running session's sessions file: kept" "live"
# 4b. a sessions file of a dead pid does not protect (control)
fresh live1b
printf '{"sessionId":"%s","pid":%s}\n' "$SID" 999999 > "$C/sessions/999999.json"
run --real
if [ ! -e "$F" ] && [ -f "$F.archived" ]; then ok "a dead pid's sessions file does not keep it (control)"
else bad "dead pid control (rc=$RC) $OUT"; fi

# 5. any lane-registry record names it (any host)
fresh live2
printf 'lanex\tother\tno\t%s\t/x\t-\n' "$SID" > "$C/reg"
run --real; kept "a lane-registry record (another host) keeps it" "lane"
# 5b. registry unreadable: nothing moves
fresh live2b
EXTRA_ENV="TA_REGISTRY=$T/bin/nosuch" run --real; EXTRA_ENV=""
kept "an unreadable lane registry keeps everything" "registry"

# 6. lead.session names it
fresh live3
printf 'session=%s\npane=%%1\n' "$SID" > "$C/state/lead.session"
run --real; kept "lead.session keeps it" "lead"

# 7. another host's file (origin stub says foreign)
fresh foreign
cat > "$C/origin" <<'EOF'
#!/usr/bin/env bash
echo "$*" > "$(dirname "$0")/origin.args"
cat > /dev/null; s=; while [ $# -gt 0 ]; do [ "$1" = --summary ] && s=$2; shift; done
echo "mode=syncthing kept=0 foreign=1 unknown=0 failed=0" > "$s"
EOF
chmod +x "$C/origin"
EXTRA_ENV="TA_ORIGIN=syncthing TA_ORIGIN_CMD=$C/origin" run --real; EXTRA_ENV=""
kept "another host's transcript is listed, never moved" "another host"
grep -q -- '--last-writer' "$C/origin.args" && ok "the origin filter is asked for the last-writer rule" || bad "origin args: $(cat "$C/origin.args" 2>&1)"
# 7b. origin unknown (error mode): nothing moves
cat > "$C/origin" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; s=; while [ $# -gt 0 ]; do [ "$1" = --summary ] && s=$2; shift; done
echo "mode=error kept=0 foreign=0 unknown=0 failed=0 why=status" > "$s"
EOF
EXTRA_ENV="TA_ORIGIN=syncthing TA_ORIGIN_CMD=$C/origin" run --real; EXTRA_ENV=""
if [ -f "$F" ] && [ -z "$(ls -A "$C/dest")" ] && [ "$RC" != 0 ]; then ok "origin unknown: nothing moved, non-zero"
else bad "origin error (rc=$RC) $OUT"; fi

# 8. changed within the quiet window
fresh recent; touch "$F"
run --real; kept "a file changed within the quiet window is kept" "changed"

# 9. held open by a process
fresh open
( exec 7<"$F"; sleep 30 ) & hp=$!
sleep 0.3
run --real; kept "a file some process holds open is kept" "open"
kill "$hp" 2>/dev/null; wait "$hp" 2>/dev/null

# 10. palace: 0 drawers / unreachable / lag over the bound
fresh p0; printf '{"exists":true,"drawers":0,"lag_s":0}\n' > "$C/palace/$SID.jsonl.json"
run --real; kept "palace 0 drawers keeps it" "0 drawers"
fresh pdown; rm -f "$C/palace/$SID.jsonl.json"
run --real; kept "palace unreachable keeps it" "palace"
fresh plag; printf '{"exists":true,"drawers":9,"lag_s":90000}\n' > "$C/palace/$SID.jsonl.json"
run --real; kept "palace mining lag over the bound keeps it" "lag"
fresh pnokey; rm -f "$C/penv"
run --real; kept "no palace key keeps it" "key"

# 11. free space at the archive under the floor
fresh full
EXTRA_ENV="TA_MIN_FREE_GB=999999999" run --real; EXTRA_ENV=""
kept "free space under the floor keeps it" "free"

# 12. a copy that does not match: source kept, no marker, rc 1
fresh mismatch
cat > "$T/bin/rsync-bad" <<'EOF'
#!/usr/bin/env bash
src=""; for a in "$@"; do case "$a" in -*) ;; *) [ -z "$src" ] && src=$a || dst=$a;; esac; done
mkdir -p "$(dirname "$dst")"; printf 'not the same\n' > "$dst"
EOF
chmod +x "$T/bin/rsync-bad"
EXTRA_ENV="TA_RSYNC=$T/bin/rsync-bad" run --real; EXTRA_ENV=""
if [ -f "$F" ] && [ ! -e "$F.archived" ] && [ "$RC" = 1 ] && grep -q "sha256" <<<"$OUT"; then ok "a copy that does not match keeps the source (rc 1)"
else bad "mismatch (rc=$RC) $OUT"; fi
[ ! -s "$C/scanlog" ] && ok "a failed move asks no Syncthing scan" || bad "failed move asked a scan: $(cat "$C/scanlog")"

# 13. the source changed after the copy
fresh grew
cat > "$T/bin/rsync-grow" <<'EOF'
#!/usr/bin/env bash
src=""; for a in "$@"; do case "$a" in -*) ;; *) [ -z "$src" ] && src=$a || dst=$a;; esac; done
mkdir -p "$(dirname "$dst")"; cp "$src" "$dst"; echo more >> "$src"
EOF
chmod +x "$T/bin/rsync-grow"
EXTRA_ENV="TA_RSYNC=$T/bin/rsync-grow" run --real; EXTRA_ENV=""
if [ -f "$F" ] && [ ! -e "$F.archived" ] && [ "$RC" = 1 ] && grep -q "changed" <<<"$OUT"; then ok "a source that changed after the copy is kept (rc 1)"
else bad "grew (rc=$RC) $OUT"; fi

# 14. a different file of that name already at the archive
fresh clash; mkdir -p "$C/dest/hostx/-p-one"; printf 'other\n' > "$C/dest/hostx/-p-one/$SID.jsonl"
run --real
if [ -f "$F" ] && [ ! -e "$F.archived" ] && [ "$(cat "$C/dest/hostx/-p-one/$SID.jsonl")" = other ] && grep -q "already" <<<"$OUT"; then
  ok "a different file already at the archive is never overwritten"
else bad "clash (rc=$RC) $OUT"; fi

# 15. a symlinked transcript is refused
fresh link; mv "$F" "$C/real.jsonl"; ln -s "$C/real.jsonl" "$F"
run --real
if [ -L "$F" ] && [ -f "$C/real.jsonl" ] && [ -z "$(ls -A "$C/dest")" ]; then ok "a symlinked transcript is not followed"
else bad "symlink (rc=$RC) $OUT"; fi

# 16. remote destination over ssh
fresh remote
DEST="fakehost:$C/dest" run --real; DEST=""
if [ "$RC" = 0 ] && [ ! -e "$F" ] && [ -f "$C/dest/hostx/-p-one/$SID.jsonl" ] && grep -q sha256sum "$C/sshlog"; then
  ok "a host:/dir destination goes over ssh, sha256 taken there"
else bad "remote (rc=$RC) $OUT"; fi

# 16b. no destination configured: 2, nothing touched
fresh nodest
printf '{}' > "$C/cfg.json"
OUT=$(env PATH="$T/bin:$PATH" TA_SRC="$C/src" TA_HOST=hostx TA_CONFIG="$C/cfg.json" TA_LOCK="$C/lock" bash "$S" --real 2>&1); RC=$?
if [ "$RC" = 2 ] && [ -f "$F" ] && grep -q "no archive destination" <<<"$OUT"; then ok "no destination configured: 2, nothing touched"
else bad "no dest (rc=$RC) $OUT"; fi

# 16c. several candidates with a destination over ssh: an ssh that reads stdin must not eat the list
fresh remote2
G="$C/src/-p-one/bbbbbbbb-1111-2222-3333-444444444444.jsonl"
head -c 300 /dev/urandom | base64 -w0 > "$G"; touch -d '3 days ago' "$G"
printf '{"exists":true,"drawers":5,"lag_s":0}\n' > "$C/palace/bbbbbbbb-1111-2222-3333-444444444444.jsonl.json"
DEST="fakehost:$C/dest" EXTRA_ENV="TA_TEST_SSH_EATS=1 TA_TEST_CURL_EATS=1" run --real; DEST=""; EXTRA_ENV=""
if [ "$RC" = 0 ] && [ ! -e "$F" ] && [ ! -e "$G" ] && [ "$(ls "$C/dest/hostx/-p-one" | wc -l)" = 2 ] && grep -q "2 archived" <<<"$OUT"; then
  ok "two candidates, stdin readers in the loop: both archived (the list is on its own fd)"
else bad "remote2 (rc=$RC) $OUT"; fi
if grep -v ' rsync --server' "$C/sshlog" | grep -q . && ! grep -v ' rsync --server' "$C/sshlog" | grep -qv '^n=1 '; then
  ok "every command at the destination runs ssh -n"
else bad "ssh without -n: $(grep -v '^n=1 ' "$C/sshlog" | head -3)"; fi

# 16d. the last-writer rule (st_origin.py --last-writer) against the strict one
lw=$(python3 -I - "$R/scripts/lib" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); from st_origin import last_writer_is_me as f, origin_is_me as o
me, B = "AAAAAAA", "BBBBBBB"
g = lambda m, v: {"global": {"modifiedBy": m, "version": v}}
cases = [(g(me, [me + ":1"]), True), (g(me, [B + ":1", me + ":2"]), True), (g(B, [me + ":1", B + ":2"]), False),
  (g(B, [B + ":1"]), False), (g(me, []), False), ({"global": {"modifiedBy": me}}, False), ({}, False)]
print(sum(f(d, me) == w for d, w in cases), len(cases), o(g(me, [B + ":1", me + ":2"]), me))
PY
)
[ "$lw" = "7 7 False" ] && ok "last writer: modifiedBy me keeps a mixed vector, the strict rule still refuses it (7/7)" || bad "last-writer table: $lw"

# 16e. the real scan request (st_origin.py --scan, the default TA_SCAN_CMD) against a stand-in Syncthing on loopback:
# one POST /rest/db/scan with the folder id, one sub per path (the folder's prefix in front), the API key in a header.
cat > "$T/st.py" <<'PY'
import http.server, os, sys
d = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def _rec(self):
        with open(f"{d}/reqs", "a") as f:
            f.write(f"{self.command} {self.path} key={self.headers.get('X-API-Key', '<none>')}\n")
        code = 500 if os.path.exists(f"{d}/fail") else 200
        self.send_response(code); self.send_header("Content-Length", "0"); self.end_headers()
    do_GET = do_POST = _rec
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(f"{d}/port.tmp", "w") as f:
    f.write(str(s.server_port))
os.rename(f"{d}/port.tmp", f"{d}/port")
s.serve_forever()
PY
mkdir -p "$T/st"; python3 -I "$T/st.py" "$T/st" & STPID=$!
for _ in $(seq 200); do [ -s "$T/st/port" ] && break; sleep 0.025; done
STPORT=$(cat "$T/st/port" 2>/dev/null || true)
stcfg() {   # $1 folder path
  printf '<configuration><folder id="claude-x" path="%s"></folder><gui tls="false"><address>127.0.0.1:%s</address><apikey>fixture-st-key</apikey></gui></configuration>\n' "$1" "$STPORT" > "$C/st.xml"
}
fresh streal; stcfg "$C"; rm -f "$T/st/reqs"
SCAN_CMD="" EXTRA_ENV="TRANSCRIPTS_ST_CONFIG=$C/st.xml" run --real; unset SCAN_CMD
want="POST /rest/db/scan?folder=claude-x&sub=src%2F-p-one%2F$SID.jsonl&sub=src%2F-p-one%2F$SID.jsonl.archived key=fixture-st-key"
if [ -n "$STPORT" ] && [ "$RC" = 0 ] && [ ! -e "$F" ] && [ "$(cat "$T/st/reqs" 2>/dev/null)" = "$want" ]; then
  ok "the default scan: one POST /rest/db/scan, folder id, both paths under the folder's prefix, key in the header"
else bad "real scan (port=$STPORT rc=$RC): $(cat "$T/st/reqs" 2>&1) | $OUT"; fi
# Syncthing answers 500: the move stands, the line says the scan was not asked
fresh stfail; stcfg "$C"; rm -f "$T/st/reqs"; : > "$T/st/fail"
SCAN_CMD="" EXTRA_ENV="TRANSCRIPTS_ST_CONFIG=$C/st.xml" run --real; unset SCAN_CMD; rm -f "$T/st/fail"
if [ "$RC" = 0 ] && [ ! -e "$F" ] && grep -q '^POST /rest/db/scan' "$T/st/reqs" 2>/dev/null && grep -q "next rescan" <<<"$OUT"; then
  ok "Syncthing refusing the scan leaves the move done and says so"
else bad "scan 500 (rc=$RC): $(cat "$T/st/reqs" 2>&1) | $OUT"; fi
# the source lies in no Syncthing folder: no request at all (control: the same server, another folder path)
fresh stnofolder; stcfg "$T/elsewhere"; rm -f "$T/st/reqs"
SCAN_CMD="" EXTRA_ENV="TRANSCRIPTS_ST_CONFIG=$C/st.xml" run --real; unset SCAN_CMD
if [ "$RC" = 0 ] && [ ! -e "$F" ] && [ ! -e "$T/st/reqs" ]; then ok "a source in no Syncthing folder: moved, no scan request"
else bad "nofolder scan (rc=$RC): $(cat "$T/st/reqs" 2>&1) | $OUT"; fi
# a path that climbs out of the folder is never sent
rm -f "$T/st/reqs"; stcfg "$C"
o=$(TRANSCRIPTS_ST_CONFIG="$C/st.xml" python3 -I "$R/scripts/lib/st_origin.py" --scan --src "$C/src" -- "../x.jsonl" 2>&1); r=$?
if [ "$r" != 0 ] && [ ! -e "$T/st/reqs" ]; then ok "a scan path with .. is refused, nothing sent"
else bad "scan .. (rc=$r): $o $(cat "$T/st/reqs" 2>&1)"; fi
kill "$STPID" 2>/dev/null; wait "$STPID" 2>/dev/null

# 17. usage
fresh usage
run --bogus
if [ "$RC" = 2 ] && [ -f "$F" ]; then ok "an unknown flag is 2, nothing touched"; else bad "usage (rc=$RC) $OUT"; fi

# 18. the palace key never rides in curl's argv (ps shows argv to every user); it reaches curl as a config on stdin.
# Positive control: the key IS in that config, and the run still reads the palace (the file is listed as would-move).
fresh keyargv; printf 'PALACE_API_KEY=fixture-not-a-key\n' > "$C/penv"; : > "$C/argv"; : > "$C/cfg"
EXTRA_ENV="TA_TEST_CURLARGV=$C/argv TA_TEST_CURLCFG=$C/cfg" run; EXTRA_ENV=""
if [ -s "$C/argv" ] && ! grep -q 'fixture-not-a-key' "$C/argv"; then ok "the palace key is not in curl's argv"
else bad "key in argv (or curl never ran): $(tr '\n' ' ' < "$C/argv")"; fi
if grep -qx 'header = "X-API-Key: fixture-not-a-key"' "$C/cfg" && [ "$RC" = 0 ] && grep -q "would archive .*$SID.jsonl" <<<"$OUT"; then ok "the key reaches curl in a -K - config, and the palace answer is used"
else bad "config (rc=$RC): $(cat "$C/cfg") | $OUT"; fi
# a key a curl config line cannot carry as written: quote and backslash are escaped, never cut the header short
fresh keyq; printf 'PALACE_API_KEY=a"b\\c\n' > "$C/penv"; : > "$C/cfg"
EXTRA_ENV="TA_TEST_CURLCFG=$C/cfg" run; EXTRA_ENV=""
if grep -qxF 'header = "X-API-Key: a\"b\\c"' "$C/cfg"; then ok "a quote or backslash in the key is escaped in the config"; else bad "escape: $(cat "$C/cfg")"; fi
fresh keycr; printf 'PALACE_API_KEY=ab\rc\n' > "$C/penv"; : > "$C/cfg"
EXTRA_ENV="TA_TEST_CURLCFG=$C/cfg" run --real; EXTRA_ENV=""
if [ -s "$C/cfg" ]; then bad "a control character in the key: curl was called: $(cat -A "$C/cfg")"
else kept "a control character in the key: no call, the file is kept" "control character"; fi
# a NUL in the key: $( ) drops it, so the check must look at the raw line, not the value read into the shell
fresh keynul; printf 'PALACE_API_KEY=ab\0c\n' > "$C/penv"; : > "$C/cfg"
EXTRA_ENV="TA_TEST_CURLCFG=$C/cfg" run --real; EXTRA_ENV=""
if [ -s "$C/cfg" ]; then bad "a NUL in the key: curl was called: $(cat -A "$C/cfg")"
else kept "a NUL in the key: no call, the file is kept" "control character"; fi

# 19. the key is never in a child's environment: not by allexport (SHELLOPTS in the environment turns on set -a),
# not by an inherited exported KEY or kq (an assignment keeps the export flag). Control: curl ran and env was read.
fresh keyallexport; printf 'PALACE_API_KEY=fixture-not-a-key\n' > "$C/penv"; : > "$C/env"
EXTRA_ENV="TA_TEST_CURLENV=$C/env SHELLOPTS=allexport" run; EXTRA_ENV=""
if grep -q '^PATH=' "$C/env" && ! grep -q 'fixture-not-a-key' "$C/env"; then ok "allexport does not put the key in curl's environment"
else bad "allexport: key in curl env (or curl never ran): $(grep -c . "$C/env") lines"; fi
fresh keyinherit; printf 'PALACE_API_KEY=fixture-not-a-key\n' > "$C/penv"; : > "$C/env"
EXTRA_ENV="TA_TEST_CURLENV=$C/env KEY=inherited kq=inherited" run; EXTRA_ENV=""
if grep -q '^PATH=' "$C/env" && ! grep -q 'fixture-not-a-key' "$C/env" && ! grep -qE '^(KEY|kq)=' "$C/env"; then
  ok "an inherited exported KEY or kq is not passed on, and the key is not in curl's environment"
else bad "inherited export: $(grep -E '^(KEY|kq)=' "$C/env" | sed 's/=.*/=…/' | tr '\n' ' ')"; fi
# xtrace from the environment (as bash -x) would print the key's assignments and its printf: never in the output.
# Control: the trace is on (lines start with +) and the palace answer is still used. (xreview #601 r2)
fresh keyxtrace; printf 'PALACE_API_KEY=fixture-not-a-key\n' > "$C/penv"
EXTRA_ENV="SHELLOPTS=xtrace" run; EXTRA_ENV=""
if grep -q '^+' <<<"$OUT" && grep -q "would archive .*$SID.jsonl" <<<"$OUT" && ! grep -q 'fixture-not-a-key' <<<"$OUT"; then
  ok "xtrace from the environment does not print the key"
else bad "xtrace: key in the output (or no trace, or no palace answer): $(grep -c 'fixture-not-a-key' <<<"$OUT") hits"; fi
# the key line is read ONCE and validated as read: two reads let a file replaced between them pass a check meant for
# the other (xreview #601 r2). A sed stub counts the reads of the env file. Control: the palace answer is used.
RSED=$(command -v sed); mkdir -p "$T/sedbin"
cat > "$T/sedbin/sed" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do [ "$a" != "$TA_TEST_PENV" ] || echo read >> "$TA_TEST_SEDLOG"; done
exec "$TA_REAL_SED" "$@"
EOF
chmod +x "$T/sedbin/sed"
fresh keyonce; printf 'PALACE_API_KEY=fixture-not-a-key\n' > "$C/penv"; : > "$C/sedlog"
EXTRA_ENV="PATH=$T/sedbin:$T/bin:$PATH TA_REAL_SED=$RSED TA_TEST_PENV=$C/penv TA_TEST_SEDLOG=$C/sedlog" run; EXTRA_ENV=""
if [ "$(grep -c . "$C/sedlog")" = 1 ] && grep -q "would archive .*$SID.jsonl" <<<"$OUT"; then ok "the key line is read once"
else bad "key reads: $(grep -c . "$C/sedlog") (rc=$RC) $OUT"; fi

# 20. real curl against a local server, inspected live: the server holds the request until the wrapper has read the
# running curl's /proc cmdline and environ. Keys with a quote, a backslash and a trailing backslash must arrive exact.
RCURL=$(command -v curl || true)
if [ -z "$RCURL" ] || ! command -v python3 > /dev/null; then bad "real-curl case needs curl and python3 on PATH"
else
  mkdir -p "$T/rbin" "$T/srv"
  cat > "$T/srv.py" <<'PY'
import http.server, os, sys, time
d = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(f"{d}/keys", "a", encoding="utf-8", errors="surrogateescape") as f:
            f.write(self.headers.get("X-API-Key", "<none>") + "\n")
        open(f"{d}/got", "w").close()
        for _ in range(200):
            if os.path.exists(f"{d}/go"):
                break
            time.sleep(0.025)
        b = b'{"exists":true,"drawers":12,"lag_s":0}\n'
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(f"{d}/port.tmp", "w") as f:
    f.write(str(s.server_port))
os.rename(f"{d}/port.tmp", f"{d}/port")
s.serve_forever()
PY
  cat > "$T/rbin/curl" <<'EOF'
#!/usr/bin/env bash
# start the real curl, wait until the server holds its request, read the live process, then let the server answer
exec 3<&0
"$TA_REAL_CURL" "$@" <&3 & p=$!
for _ in $(seq 200); do [ -e "$TA_SRV/got" ] && break; sleep 0.025; done
tr '\0' '\n' < "/proc/$p/cmdline" > "$TA_SRV/argv" 2>/dev/null
tr '\0' '\n' < "/proc/$p/environ" > "$TA_SRV/env" 2>/dev/null
: > "$TA_SRV/go"
wait "$p"
EOF
  chmod +x "$T/rbin/curl"
  python3 -I "$T/srv.py" "$T/srv" & SRVPID=$!
  for _ in $(seq 200); do [ -s "$T/srv/port" ] && break; sleep 0.025; done
  PORT=$(cat "$T/srv/port" 2>/dev/null || true)
  # a default curlrc that traces every transfer (xreview #601 r2): control first, real curl does read it from CURL_HOME
  mkdir -p "$T/rc0"; printf 'trace-ascii = "%s"\n' "$T/rc0/trace" > "$T/rc0/.curlrc"; : > "$T/srv/go"
  CURL_HOME="$T/rc0" HOME="$T/rc0" XDG_CONFIG_HOME="$T/rc0" http_proxy= all_proxy= no_proxy=127.0.0.1 \
    "$RCURL" -s -o /dev/null --max-time 10 "http://127.0.0.1:$PORT/status/source?path=control" 2>/dev/null
  if [ -s "$T/rc0/trace" ]; then ok "control: real curl reads a default curlrc that traces"
  else bad "control: the curlrc trace was not written, so the -q cases below prove nothing"; fi
  n=0
  for k in 'a"b\c' 'end\' '"\\"' 'plain-fixture-key'; do
    n=$((n + 1)); fresh "realcurl$n"; printf 'PALACE_API_KEY=%s\n' "$k" > "$C/penv"
    printf 'trace-ascii = "%s"\n' "$C/trace" > "$C/.curlrc"
    rm -f "$T/srv/got" "$T/srv/go" "$T/srv/keys" "$T/srv/argv" "$T/srv/env"
    EXTRA_ENV="PATH=$T/rbin:$PATH HOME=$C CURL_HOME=$C XDG_CONFIG_HOME=$C TA_REAL_CURL=$RCURL TA_SRV=$T/srv \
      TA_PALACE_URL=http://127.0.0.1:$PORT http_proxy= HTTP_PROXY= all_proxy= ALL_PROXY= NO_PROXY=127.0.0.1 \
      no_proxy=127.0.0.1 SHELLOPTS=allexport:xtrace KEY=inherited kq=inherited" run
    EXTRA_ENV=""
    if [ -n "$PORT" ] && [ "$(cat "$T/srv/keys" 2>/dev/null)" = "$k" ] && grep -q "would archive .*$SID.jsonl" <<<"$OUT" \
       && grep -q '^-K$' "$T/srv/argv" && grep -q '^PATH=' "$T/srv/env" && [ ! -e "$C/trace" ] \
       && ! grep -qF -- "$k" "$T/srv/argv" && ! grep -qF -- "$k" "$T/srv/env" && ! grep -qF -- "$k" <<<"$OUT"; then
      ok "real curl $n: the server got the key exact; the live curl's argv and environ, the output and no curlrc trace hold it"
    else bad "real curl $n (port=$PORT rc=$RC): keys=$(cat -A "$T/srv/keys" 2>/dev/null) argv-lines=$(grep -c . "$T/srv/argv" 2>/dev/null) trace=$([ -e "$C/trace" ] && echo written || echo none) | $(tail -3 <<<"$OUT")"; fi
  done
  kill "$SRVPID" 2>/dev/null; wait "$SRVPID" 2>/dev/null
fi

echo "transcript-archive: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
