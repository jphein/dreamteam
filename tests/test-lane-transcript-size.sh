#!/usr/bin/env bash
# CHECK lane-transcript-size-host-a (scripts/lane-transcript-size-check.sh) on fixture state: a fake registry listing (the
# registry script is a seam), a private projects dir, a private checks dir and a fixed host name; one block runs the
# REAL lane-registry.sh on a private registry dir. Every transcript here is SPARSE (truncate -s), so the suite writes
# and reads no real bytes however large the sizes are.
#   ok / warn / fail and their edges (exactly the limit is not over it) · several lanes named largest first, and the
#   fail and warn groups both named · a lane without a session id, without a transcript, with a symlink or with two
#   transcripts of its id is "not judged" and a fail, never ok · a bigger, newer transcript that is NOT the lane's is
#   never reported (and IS once the record names it: the instrument can see) · resumed in another dir: found by id ·
#   a registry that cannot be listed is a fail, refused records a warn · no lane registered is ok · the limits from
#   env, config, env over config, and bad settings as a fail · the real registry, parked lanes included · the line's
#   shape, the host suffix, --json (and an inherited switch ignored), a bad argument · the lead check still reads the
#   lead only · the docs exist.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/lane-transcript-size-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-lnts.XXXXXX") || exit 1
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

SA=aaaaaaaa-1111-4111-8111-111111111111; SB=bbbbbbbb-2222-4222-8222-222222222222
SC=cccccccc-3333-4333-8333-333333333333; SX=99999999-8888-4777-8666-555555555555
PJ="$T/projects"; CK="$T/checks"; WA="$T/home-a"; WB="$T/home-b"; WC="$T/home-c"
mkdir -p "$PJ" "$CK" "$WA" "$WB" "$WC"
key() { printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g'; }
for w in "$WA" "$WB" "$WC"; do mkdir -p "$PJ/$(key "$w")"; done
TA="$PJ/$(key "$WA")/$SA.jsonl"; TB="$PJ/$(key "$WB")/$SB.jsonl"; TC="$PJ/$(key "$WC")/$SC.jsonl"
sparse() { rm -f "$1"; truncate -s "$2" "$1"; }   # sparse: no data blocks, nothing real written or read
# the fake registry: prints $T/listing and exits with the number in $T/lrc (lane-registry.sh list's own shape:
# name, host, parked, sid or -, cwd, model or -)
FAKE="$T/fake-registry.sh"
printf '#!/usr/bin/env bash\n[ "$1" = list ] || exit 22\ncat "%s/listing" 2>/dev/null\ncat "%s/lerr" >&2 2>/dev/null\nexit "$(cat "%s/lrc" 2>/dev/null || echo 0)"\n' "$T" "$T" "$T" > "$FAKE"
lanes() {   # lanes <name:sid:cwd>…: the listing, rc 0
  : > "$T/listing"; : > "$T/lerr"; echo 0 > "$T/lrc"
  local a n s c; for a in "$@"; do IFS=: read -r n s c <<<"$a"; printf '%s\thost-a\tno\t%s\t%s\t-\n' "$n" "$s" "$c" >> "$T/listing"; done
}
run() {   # run [env…] [-- args…]: the line in $OUT, rc in $RC
  local e=() a=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do e+=("$1"); shift; done
  [ "${1:-}" = -- ] && { shift; a=("$@"); }
  OUT=$(env -u CHECK_LINE_JSON -u CHECK_LINE_ITEMS -u DREAMTEAM_LANE_TRANSCRIPT_WARN_MB -u DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB \
        DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=host-a DREAMTEAM_CLAUDE_PROJECTS="$PJ" \
        DREAMTEAM_LANE_REGISTRY_CMD="$FAKE" DREAMTEAM_CONFIG="$T/none.json" "${e[@]}" bash "$CHK" "${a[@]}" 2>&1); RC=$?
}

# 1 ok, warn, fail
lanes "lane-a:$SA:$WA" "lane-b:$SB:$WB"
sparse "$TA" 120000000; sparse "$TB" 80000000; run
chk "ok: rc 0" "$RC" 0
has "ok: count, largest and limits" "$OUT" "CHECK lane-transcript-size-host-a ok · 2 lanes, largest 120 MB (lane-a), warn over 300 MB, fail over 500 MB · hourly, owner Sen"
chk "ok: the published file holds the line" "$(cat "$CK/lane-transcript-size-host-a.line" 2>/dev/null)" "$OUT"
sparse "$TB" 320000000; run
chk "warn: rc 0 (a line was published)" "$RC" 0
has "warn: names the lane and its size" "$OUT" "CHECK lane-transcript-size-host-a warn · 1 of 2 lanes over the 300 MB warn limit: lane-b 320 MB (fail over 500 MB)"
has "warn: points at the runbook" "$OUT" "docs/LANE-ROTATION.md"
hasnt "warn: the lane under the limit is not named" "$OUT" "lane-a"
sparse "$TA" 520000000; run
has "fail: both groups named" "$OUT" "CHECK lane-transcript-size-host-a fail · 1 of 2 lanes over the 500 MB limit: lane-a 520 MB; 1 over the 300 MB warn limit: lane-b 320 MB"
has "fail: points at the runbook" "$OUT" "rotate each at its first quiet point: docs/LANE-ROTATION.md"
# 2 several lanes over: largest first
lanes "lane-a:$SA:$WA" "lane-b:$SB:$WB" "lane-c:$SC:$WC"
sparse "$TA" 600000000; sparse "$TB" 1300000000; sparse "$TC" 700000000; run
has "fail: largest first" "$OUT" "3 of 3 lanes over the 500 MB limit: lane-b 1300 MB, lane-c 700 MB, lane-a 600 MB"
# 3 the edges: exactly a limit is not over it (1 MB = 1000000 bytes)
lanes "lane-a:$SA:$WA"
sparse "$TA" 300000000; run; has "edge: 300000000 bytes is ok" "$OUT" "lane-transcript-size-host-a ok"
sparse "$TA" 300000001; run; has "edge: 300000001 bytes warns" "$OUT" "lane-transcript-size-host-a warn"
has "edge: one byte over is shown in bytes, not as the limit" "$OUT" "over the 300 MB warn limit: lane-a 300000001 bytes"
sparse "$TA" 500000000; run; has "edge: 500000000 bytes warns, not fails" "$OUT" "lane-transcript-size-host-a warn"
sparse "$TA" 500000001; run; has "edge: 500000001 bytes fails" "$OUT" "lane-transcript-size-host-a fail"
has "edge: one byte over the fail limit is shown in bytes" "$OUT" "over the 500 MB limit: lane-a 500000001 bytes"
lanes "lane-a:$SA:$WA" "lane-b:$SB:$WB"
sparse "$TA" 120100000; sparse "$TB" 120400000; run
has "largest is chosen by bytes, not by rounded MB" "$OUT" "largest 120 MB (lane-b)"
lanes "lane-a:$SA:$WA"
# an access ACL on the project dir is refused without being read; a default ACL alone grants nothing on the dir
lanes "lane-a:$SA:$WA" "lane-b:$SB:$WB"; sparse "$TA" 120000000; sparse "$TB" 80000000
D="$PJ/$(key "$WB")"; mode=$(stat -c %a "$D")
if ! command -v setfacl >/dev/null 2>&1; then
  echo "SKIP: no setfacl on this host (the acl package): the access-ACL and default-ACL cases did not run"
elif setfacl -m u:nobody:rwx "$D" 2>/dev/null; then
  run; has "a project dir with an access ACL: fail" "$OUT" "lane-b (session bbbbbbbb: its project dir is not this user's alone to write)"
  setfacl -b "$D"; chmod "$mode" "$D"
  setfacl -d -m u:nobody:rwx "$D"; run; has "a default ACL alone is fine" "$OUT" "lane-transcript-size-host-a ok"
  setfacl -k "$D"
else bad "access ACL: setfacl is needed, on a filesystem with ACLs"; fi
lanes "lane-a:$SA:$WA"
# the ACL question itself, with the system call stubbed: no xattrs at all is "no ACL" by design; any other error refuses
P=$(python3 -I -B - "$HERE/scripts/lib" "$D" 2>&1 <<'PY'
import errno, os, sys
sys.path.insert(0, sys.argv[1])
import transcript_open as t
def raising(code):
    def f(fd):
        raise OSError(code, os.strerror(code))
    return f
out = []
for code in (errno.ENOTSUP, errno.EOPNOTSUPP, errno.EACCES, errno.EIO):
    t.os.listxattr = raising(code)
    try:
        out.append(str(t.has_access_acl(0)))
    except OSError:
        out.append("raises")
t.os.listxattr = raising(errno.EIO)
root, sub = os.path.split(sys.argv[2])
out.append(t.judge(root, sub, "x.jsonl"))
print(*out)
PY
)
chk "xattr errors: unsupported is no ACL, permission and I/O errors refuse" "$P" "False False raises raises link"
# 4 a lane that cannot be judged is a fail with its reason, never an ok
sparse "$TA" 120000000; sparse "$TB" 80000000
lanes "lane-a:$SA:$WA" "lane-n:-:$WB"; run
has "no session id: fail" "$OUT" "CHECK lane-transcript-size-host-a fail ·"
has "no session id: says why" "$OUT" "not judged: lane-n (no session id in its record)"
hasnt "no session id: never ok" "$OUT" "lane-transcript-size-host-a ok"
lanes "lane-a:$SA:$WA" "lane-m:$SX:$WB"; run
has "no transcript: fail" "$OUT" "lane-transcript-size-host-a fail"
has "no transcript: names the lane and the id" "$OUT" "not judged: lane-m (no transcript of session 99999999)"
hasnt "no transcript: no rotation advice when nothing is over" "$OUT" "rotate each"
lanes "lane-a:$SA:$WA" "lane-b:$SB:$WB"
sparse "$T/elsewhere.jsonl" 120000000; rm -f "$TB"; ln -s "$T/elsewhere.jsonl" "$TB"; run
has "symlinked transcript: fail" "$OUT" "lane-transcript-size-host-a fail"
has "symlinked transcript: says so" "$OUT" "lane-b (session bbbbbbbb: a symlink, not a plain file or unreadable)"
rm -f "$TB"; mkdir "$TB"; run; has "a directory at the name: fail" "$OUT" "lane-b (session bbbbbbbb: not a regular file)"
rmdir "$TB"; mkfifo "$TB"
OUT=$(DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=host-a DREAMTEAM_CLAUDE_PROJECTS="$PJ" DREAMTEAM_LANE_REGISTRY_CMD="$FAKE" \
  DREAMTEAM_CONFIG="$T/none.json" timeout --kill-after=2 20 bash "$CHK" 2>&1); RC=$?
chk "a FIFO at the name: the check ends by itself" "$RC" 0
has "a FIFO at the name: not a regular file" "$OUT" "lane-b (session bbbbbbbb: not a regular file)"
rm -f "$TB"; sparse "$TB" 80000000
# a project directory that is a symlink is refused, as the file is
mv "$PJ/$(key "$WB")" "$T/moved-b"; ln -s "$T/moved-b" "$PJ/$(key "$WB")"; run
has "a symlinked project dir: fail" "$OUT" "lane-b (session bbbbbbbb: a symlink, not a plain file or unreadable)"
rm -f "$PJ/$(key "$WB")"; mv "$T/moved-b" "$PJ/$(key "$WB")"
chmod o+w "$PJ/$(key "$WB")"; run
has "a project dir anyone can write: fail" "$OUT" "lane-b (session bbbbbbbb: its project dir is not this user's alone to write)"
chmod o-w "$PJ/$(key "$WB")"
# group-write: refused for a group others could be in, taken for this user's private group (umask 002 makes such dirs)
other=""; for g in $(id -G); do [ "$g" = "$(id -g)" ] || { other=$g; break; }; done
if [ -n "$other" ] && chgrp "$other" "$PJ/$(key "$WB")" 2>/dev/null; then
  chmod g+w "$PJ/$(key "$WB")"; run
  has "a project dir a shared group can write: fail" "$OUT" "lane-b (session bbbbbbbb: its project dir is not this user's alone to write)"
  chgrp "$(id -g)" "$PJ/$(key "$WB")"; chmod g-w "$PJ/$(key "$WB")"
else bad "a shared group to test with: this user needs a second group"; fi
# who else is in the primary group cannot be staged without root: the opener's own question, asked with stubbed tables
P=$(python3 -I -B - "$HERE/scripts/lib" <<'PY' 2>&1
import collections, os, sys
sys.path.insert(0, sys.argv[1])
import transcript_open as t
G = collections.namedtuple("G", "gr_name gr_mem")
U = collections.namedtuple("U", "pw_name pw_uid pw_gid")
me = U("me", os.getuid(), os.getgid())
t.pwd.getpwuid = lambda uid: me
def ask(members, users, gid=os.getgid()):
    t.grp.getgrgid = lambda g: G("g", members)
    t.pwd.getpwall = lambda: users
    return t.private_group(gid)
print(ask([], [me]), ask(["me"], [me]), ask(["you"], [me]), ask([], [me, U("you", me.pw_uid + 1, me.pw_gid)]), ask([], [me], me.pw_gid + 1))
PY
)
chk "private group: only the user's primary group with nobody else in it" "$P" "True True False False False"
# the race: a symlink put at the name just before the open (a DEBUG trap makes the moment exact)
sparse "$TB" 80000000; sparse "$T/elsewhere.jsonl" 1000
OUT=$(set -T; . "$HERE/scripts/lib/transcript-size.sh"
  trap 'case $BASH_COMMAND in *"exec 3<"*|*"python3 -I"*) [ -L "$TB" ] || { rm -f "$TB"; ln -s "$T/elsewhere.jsonl" "$TB"; } ;; esac' DEBUG
  transcript_measure "$PJ" "$WB" "$SB"; echo "rc=$? code=$TS_CODE bytes=$TS_BYTES")
[ -L "$TB" ] && ok "control: the swap happened" || bad "control: the swap happened"
chk "a symlink swapped in before the open is not followed" "$OUT" "rc=1 code=link bytes="
rm -f "$TB"; sparse "$TB" 80000000
# 5 POSITIVE CONTROL: a bigger, newer transcript that is not the lane's is never reported as the lane's
touch -d '2 hours ago' "$TA"
OT="$PJ/$(key "$WA")/$SX.jsonl"; sparse "$OT" 900000000
[ "$OT" -nt "$TA" ] && ok "control: the other transcript is the newer one" || bad "control: the other transcript is the newer one"
lanes "lane-a:$SA:$WA"; run
has "control: the lane's own 120 MB is reported" "$OUT" "lane-transcript-size-host-a ok · 1 lanes, largest 120 MB (lane-a)"
hasnt "control: the 900 MB one is not reported" "$OUT" "900 MB"
lanes "lane-a:$SX:$WA"; run
has "control: the instrument sees the big one once the record names it" "$OUT" "lane-transcript-size-host-a fail · 1 of 1 lanes over the 500 MB limit: lane-a 900 MB"
rm -f "$OT"
# 6 resumed in another directory: found by its id under exactly one other project dir; two is not judged
mkdir -p "$PJ/-somewhere-else" "$PJ/-third"; rm -f "$TA"; sparse "$PJ/-somewhere-else/$SA.jsonl" 320000000
lanes "lane-a:$SA:$WA"; run
has "by id in another project dir: measured" "$OUT" "lane-transcript-size-host-a warn · 1 of 1 lanes over the 300 MB warn limit: lane-a 320 MB"
sparse "$PJ/-third/$SA.jsonl" 10; run
has "two transcripts of the id elsewhere: fail" "$OUT" "lane-a (2 transcripts of session aaaaaaaa in different project dirs)"
sparse "$TA" 120000000; run
has "the record's own project dir wins over the others" "$OUT" "lane-transcript-size-host-a ok · 1 lanes, largest 120 MB (lane-a)"
rm -f "$PJ/-somewhere-else/$SA.jsonl" "$PJ/-third/$SA.jsonl"
# 7 the registry: cannot be listed is a fail, refused records a warn, none registered is ok
: > "$T/listing"; echo 1 > "$T/lrc"; run
has "registry not listable: fail" "$OUT" "CHECK lane-transcript-size-host-a fail · the lane registry could not be listed (lane-registry.sh list exit 1); no lane judged"
lanes "lane-a:$SA:$WA"; echo 1 > "$T/lrc"; echo "lane-registry: /x/lanes/lane-z.lane: bad sid: refused" > "$T/lerr"; run
has "refused records are named" "$OUT" "records refused by the registry: lane-z"
has "refused records with the rest small: warn" "$OUT" "CHECK lane-transcript-size-host-a warn · 1 lanes judged, none over the 300 MB warn limit; records refused by the registry"
sparse "$TA" 520000000; run
has "refused records keep their names on a fail" "$OUT" "records refused by the registry: lane-z"
has "refused records ride on a fail" "$OUT" "lane-a 520 MB; rotate each at its first quiet point: docs/LANE-ROTATION.md; records refused by the registry"
sparse "$TA" 120000000
for c in 124 137 2; do
  lanes "lane-a:$SA:$WA"; echo "$c" > "$T/lrc"; run
  has "a listing cut short (exit $c) is a fail" "$OUT" "lane-transcript-size-host-a fail · the lane registry listing did not finish (lane-registry.sh list exit $c)"
done
lanes "lane-a:$SA:$WA"; echo 1 > "$T/lrc"; run
has "exit 1 that names no refused record is a fail" "$OUT" "lane-transcript-size-host-a fail · the lane registry listing did not finish (lane-registry.sh list exit 1)"
lanes; run
has "no lane registered: ok, said plainly" "$OUT" "CHECK lane-transcript-size-host-a ok · 0 lanes registered on this host"
rm -f "$FAKE.gone"; OUT=$(env DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=host-a DREAMTEAM_CLAUDE_PROJECTS="$PJ" \
  DREAMTEAM_LANE_REGISTRY_CMD="$FAKE.gone" DREAMTEAM_CONFIG="$T/none.json" bash "$CHK" 2>&1)
has "a registry script that is not there: fail, never ok" "$OUT" "lane-transcript-size-host-a fail · the lane registry could not be listed"
# 8 the thresholds are settings: env, config, env over config, and a bad one is a fail
lanes "lane-a:$SA:$WA"
run DREAMTEAM_LANE_TRANSCRIPT_WARN_MB=100; has "env: warn 100 MB warns on 120 MB" "$OUT" "lane-transcript-size-host-a warn"
run DREAMTEAM_LANE_TRANSCRIPT_WARN_MB=50 DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB=110; has "env: fail 110 MB fails on 120 MB" "$OUT" "lane-transcript-size-host-a fail"
run DREAMTEAM_LANE_TRANSCRIPT_WARN_MB=010 DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB=500; has "env: 010 is ten, never octal" "$OUT" "over the 10 MB warn limit"
printf '{"laneTranscript":{"warnMB":100,"failMB":400}}\n' > "$T/cfg.json"
run DREAMTEAM_CONFIG="$T/cfg.json"; has "config: warnMB 100 warns on 120 MB" "$OUT" "lane-a 120 MB (fail over 400 MB)"
run DREAMTEAM_CONFIG="$T/cfg.json" DREAMTEAM_LANE_TRANSCRIPT_WARN_MB=200; has "env beats config" "$OUT" "largest 120 MB (lane-a), warn over 200 MB, fail over 400 MB"
printf '{"leadTranscript":{"warnMB":100,"failMB":400}}\n' > "$T/cfg-lead.json"
run DREAMTEAM_CONFIG="$T/cfg-lead.json"; has "the lead's limits are not the lanes'" "$OUT" "warn over 300 MB, fail over 500 MB"
for v in 0 abc -5 1.5 10000001; do
  run DREAMTEAM_LANE_TRANSCRIPT_WARN_MB="$v"; has "env warn '$v' is a fail" "$OUT" "lane-transcript-size-host-a fail"
done
run DREAMTEAM_LANE_TRANSCRIPT_WARN_MB=500 DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB=500; has "warn not below fail says so" "$OUT" "below the fail limit"
printf '{"laneTranscript":{"warnMB":"100"}}\n' > "$T/cfg-bad.json"
run DREAMTEAM_CONFIG="$T/cfg-bad.json"; has "config: a string is a fail" "$OUT" "lane-transcript-size-host-a fail"
# 9 the REAL registry on a private dir: its records are what is read, a parked lane is judged too
if command -v tmux >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  RD="$T/reg"; mkdir -m 700 "$RD"
  : > "$T/parked.txt"
  reg() { env DREAMTEAM_LANE_REGISTRY="$RD" DREAMTEAM_PARKED_LANES="$T/parked.txt" DREAMTEAM_CHECK_HOST=host-a \
          DREAMTEAM_CLAUDE_PROJECTS="$PJ" bash "$HERE/scripts/lane-registry.sh" "$@"; }
  reg record lane-a --cwd "$WA" --sid "$SA" >/dev/null 2>&1; reg record lane-b --cwd "$WB" --sid "$SB" --parked yes >/dev/null 2>&1
  sparse "$TA" 120000000; sparse "$TB" 520000000
  OUT=$(env -u CHECK_LINE_JSON DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=host-a DREAMTEAM_CLAUDE_PROJECTS="$PJ" \
        DREAMTEAM_LANE_REGISTRY="$RD" DREAMTEAM_PARKED_LANES="$T/parked.txt" DREAMTEAM_CONFIG="$T/none.json" bash "$CHK" 2>&1)
  has "real registry: both records read, the parked one judged" "$OUT" "lane-transcript-size-host-a fail · 1 of 2 lanes over the 500 MB limit: lane-b 520 MB"
  sparse "$TB" 80000000
  printf 'junk\n' > "$RD/lane-junk.lane"
  OUT=$(env DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=host-a DREAMTEAM_CLAUDE_PROJECTS="$PJ" \
        DREAMTEAM_LANE_REGISTRY="$RD" DREAMTEAM_PARKED_LANES="$T/parked.txt" DREAMTEAM_CONFIG="$T/none.json" bash "$CHK" 2>/dev/null)
  has "real registry: its refused record is named" "$OUT" "records refused by the registry: lane-junk"
  rm -f "$RD/lane-junk.lane"
else bad "real registry: tmux and python3 are needed"; fi
# 10 the shape of the line, the host suffix, --json, arguments
lanes "lane-a:$SA:$WA" "lane-b:$SB:$WB"; sparse "$TA" 320000000; run
n=$(printf '%s' "$OUT" | awk -F' · ' '{print NF}'); chk "the line has exactly three segments" "$n" 3
OUT=$(env DREAMTEAM_CHECKS_DIR="$CK" DREAMTEAM_CHECK_HOST=otherhost DREAMTEAM_CLAUDE_PROJECTS="$PJ" DREAMTEAM_LANE_REGISTRY_CMD="$FAKE" DREAMTEAM_CONFIG="$T/none.json" bash "$CHK" 2>&1)
has "name carries the host off the default host" "$OUT" "CHECK lane-transcript-size-otherhost warn"
rm -f "$CK/lane-transcript-size-host-a.json"
run CHECK_LINE_JSON=1; [ -e "$CK/lane-transcript-size-host-a.json" ] && bad "an inherited CHECK_LINE_JSON is ignored" || ok "an inherited CHECK_LINE_JSON is ignored"
run -- --json; chk "--json: rc 0" "$RC" 0
J="$CK/lane-transcript-size-host-a.json"
if command -v jq >/dev/null 2>&1 && [ -f "$J" ]; then
  chk "--json: the sidecar's line is the published line" "$(jq -r .line "$J")" "$(cat "$CK/lane-transcript-size-host-a.line")"
  chk "--json: items" "$(jq -c .items "$J")" "[[\"lane-a\",\"$SA\",\"320000000\",\"300\",\"500\",\"warn\"],[\"lane-b\",\"$SB\",\"80000000\",\"300\",\"500\",\"ok\"]]"
else bad "--json: a sidecar was written"; fi
lanes "lane-n:-:$WA"; run -- --json
command -v jq >/dev/null 2>&1 && chk "--json: a lane not judged is an unknown item" "$(jq -c .items "$J")" '[["lane-n","-","-","300","500","unknown"]]'
run -- --nope; chk "a bad argument is 22" "$RC" 22
leftover=$(find "$T" -maxdepth 1 -name 'lane-transcript-items.*' | wc -l); chk "no items temp file left behind" "$leftover" 0
# 11 the fixtures stayed sparse: nothing real was written for them
blocks=$(stat -c %b "$TA"); chk "the fixture holds no data blocks" "$blocks" 0
# 12 the docs
grep -q '^| lane-transcript-size ' "$HERE/docs/CHECKS.md" && ok "docs/CHECKS.md has the row" || bad "docs/CHECKS.md has the row"
R="$HERE/docs/LANE-ROTATION.md"
[ -f "$R" ] && ok "the runbook exists" || bad "the runbook exists"
grep -qi 'the old session ends only after the new one has answered' "$R" 2>/dev/null && ok "the runbook keeps the old session until the new one answers" || bad "the runbook keeps the old session until the new one answers"
grep -qi 'long jobs' "$R" 2>/dev/null && ok "the runbook deals with the lane's long jobs first" || bad "the runbook deals with the lane's long jobs first"
# a rotation into another window has no completion path: the runbook says so and offers no hand record for it
sec=$(awk '/^## A new session in another window/ {s=1} s && /^## Rolling back/ {exit} s' "$R" 2>/dev/null)
case "$sec" in *"Not supported"*) ok "the runbook says another window is not supported" ;; *) bad "the runbook says another window is not supported" ;; esac
case "$sec" in *'lane-registry.sh record'*) bad "the runbook gives no hand record for another window" ;; *) ok "the runbook gives no hand record for another window" ;; esac
echo "lane-transcript-size: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
