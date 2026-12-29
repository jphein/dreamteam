#!/usr/bin/env bash
# dreamteam tests — scripts/lanehost-repo-pull.sh (Flow a7ee39d4): fast-forward only, never discard, refuse with a
# line; the folder's paused flag read from Syncthing's config API (a fake one here), never assumed.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/scripts/lanehost-repo-pull.sh"
TMP="$(mktemp -d)"; SRV=""
trap '[ -n "$SRV" ] && kill "$SRV" 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=gpu9 XDG_STATE_HOME="$TMP/state" \
       GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 LANEHOST_FETCH_TIMEOUT=30 LANEHOST_ORIGIN_RE='^/' 
git config --file "$TMP/gitconfig" user.email t@example.invalid
git config --file "$TMP/gitconfig" user.name test
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" advice.detachedHead false

# --- a fake Syncthing: config.xml + a server answering /rest/config/folders/projects ----------------------------
# The answer is the file rest/config/folders/projects, with the HTTP status in ./status (default 200) and, when
# ./location exists, a Location header (xreview #431 r2 #4, #5). Every request is logged to ./hits.
mkdir -p "$TMP/st/rest/config/folders" "$TMP/st2/rest/config/folders"
cat > "$TMP/fakest.py" <<'PY'
import http.server, os, sys
root, port = sys.argv[1], int(sys.argv[2])
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        with open(os.path.join(root, "hits"), "a") as f: f.write(self.path + "\n")
        body = b""; status = 200
        fp = os.path.join(root, self.path.lstrip("/"))
        # ./flip N with <answer>.after: requests past the Nth to this path get the .after answer (#627 r1 #1, a resume)
        if os.path.isfile(os.path.join(root, "flip")) and os.path.isfile(fp + ".after"):
            seen = sum(1 for l in open(os.path.join(root, "hits")) if l.strip() == self.path)
            if seen > int(open(os.path.join(root, "flip")).read()): fp = fp + ".after"
        if self.path.startswith("/rest/") and os.path.isfile(fp):
            body = open(fp, "rb").read()
            if os.path.isfile(os.path.join(root, "status")): status = int(open(os.path.join(root, "status")).read())
        self.send_response(status)
        if os.path.isfile(os.path.join(root, "location")): self.send_header("Location", open(os.path.join(root, "location")).read().strip())
        short = 10 if os.path.isfile(os.path.join(root, "short")) else 0   # ./short: promise more bytes than sent
        self.send_header("Content-Length", str(len(body) + short)); self.end_headers(); self.wfile.write(body)
http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
PY
freeport() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }
port=$(freeport); port2=$(freeport)
printf '<configuration><gui enabled="true"><address>127.0.0.1:%s</address><apikey>testkey</apikey></gui></configuration>\n' "$port" > "$TMP/st/config.xml"
python3 -I "$TMP/fakest.py" "$TMP/st" "$port" >/dev/null 2>&1 & SRV=$!
python3 -I "$TMP/fakest.py" "$TMP/st2" "$port2" >/dev/null 2>&1 & SRV2=$!
trap '[ -n "$SRV" ] && kill "$SRV" "$SRV2" 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
export LANEHOST_ST_CONFIG="$TMP/st/config.xml"
folder() {   # the folder's answer; an object without "path" gets $TMP, which holds every test tree (#627 r1 #2)
  local j; j=$(printf '%s' "$1" | jq -c --arg p "$TMP" 'if type == "object" and (has("path") | not) then .path = $p else . end' 2>/dev/null) || j=$1
  printf '%s\n' "$j" > "$TMP/st/rest/config/folders/projects"; }
for pp in "$port" "$port2"; do for _ in $(seq 50); do timeout -k 2 3 curl -q --noproxy '*' -s -m 1 "http://127.0.0.1:$pp/" >/dev/null && break; sleep 0.1; done; done

# --- an origin with history, and clones in a lane-host-shaped Projects dir --------------------------------------
O="$TMP/origin.git"; W="$TMP/work"
git init -q --bare "$O"; git clone -q "$O" "$W" 2>/dev/null
c() { printf '%s\n' "$2" > "$W/$1"; git -C "$W" add "$1"; git -C "$W" commit -q -m "$1 $2"; git -C "$W" push -q origin HEAD:main; }
c f.txt one
mkproj() {   # mkproj <dir> <names…>: a .stignore whitelist of the names
  mkdir -p "$1"; { echo "// lane-host whitelist"; for x in "${@:2}"; do echo "!/$x"; done; echo '!/.stignore'; echo '*'; } > "$1/.stignore"
}
clone() { git clone -q "$O" "$1" 2>/dev/null; }
run() { LANEHOST_PROJECTS="$1" bash "$S" > "$TMP/out" 2>&1; rc=$?; line=$(grep '^CHECK ' "$TMP/out" | tail -1); }

# 1. the main case: one clean clone behind, one dirty, one current, a symlink, an absent name, a non-git dir
P="$TMP/p1"; mkproj "$P" a b cur lnk gone x
clone "$P/a"; clone "$P/b"; c f.txt two; c g.txt three; clone "$P/cur"
ln -s "$P/a" "$P/lnk"; mkdir "$P/x"
printf 'mine\n' > "$P/b/f.txt"   # a local edit to a tracked file
folder '{"id":"projects","paused":true}'
run "$P"
[ "$rc" -eq 0 ] && [[ "$line" == "CHECK lanehost-repos-gpu9 warn · "* ]] && ok "dirty + non-git clones give warn" || bad "1 status: $line"
[ "$(git -C "$P/a" rev-parse HEAD)" = "$(git -C "$O" rev-parse main)" ] && ok "a clean clone behind is fast-forwarded" || bad "a not at origin main"
[ "$(cat "$P/b/f.txt")" = mine ] && [ "$(git -C "$P/b" rev-parse HEAD)" != "$(git -C "$O" rev-parse main)" ] \
  && ok "a clone with a tracked edit is left exactly as it is" || bad "b was touched"
[[ "$line" == *"projects folder paused"* ]] && ok "the folder's paused flag is named" || bad "paused not named: $line"
[[ "$line" == *"4 clones: 1 updated, 1 current, 2 refused"* ]] && ok "counts: 4 clones (the symlink and the absent name are not clones), 1 updated, 1 current, 2 refused" || bad "counts: $line"
[[ "$line" == *"b: local changes to tracked files, behind 2"* ]] && ok "the refusal names the clone, the reason and how far behind" || bad "b reason: $line"
[[ "$line" == *"x: not a git clone"* ]] && [[ "$line" == *"1 absent"* ]] && ok "non-git and absent entries are named" || bad "x/absent: $line"
grep -q '^lanehost-repo-pull: b refused: local changes' "$TMP/out" && ok "one journal line per refusal" || bad "no journal line for b"
grep -q -F testkey "$TMP/out" "$DREAMTEAM_CHECKS_DIR"/* && bad "the API key leaked" || ok "the API key is never printed"

# 2. positive control for ok: clean clones only, folder paused -> ok; then a new commit -> updated, still ok
P="$TMP/p2"; mkproj "$P" a cur; clone "$P/a"; clone "$P/cur"
run "$P"
[[ "$line" == *" ok · projects folder paused, 2 clones: 0 updated, 2 current · "* ]] && ok "all current and paused: ok" || bad "2 ok: $line"
c f.txt four
run "$P"
[[ "$line" == *" ok · projects folder paused, 2 clones: 2 updated, 0 current · "* ]] && ok "one origin commit: both updated, ok" || bad "2 upd: $line"

# 3. the folder state (Sen 2026-12-24 12:10, a7ee39d4). Syncing is PARITY (gpu0/gpu1 since order 6b309691): no git
#    call at all, so a clone behind origin is neither fetched nor moved; the line reads the parity facts instead:
#    sync-conflict files under the tree (never inside .stversions or .git) and the root's free room. Anything not a
#    boolean is unknown and refuses; no server is unknown
folder '{"id":"projects","paused":false}'; c f.txt syncing-only
t0=$(git -C "$P/a" rev-parse refs/remotes/origin/main); h0=$(git -C "$P/a" rev-parse HEAD)
mkdir -p "$P/.stversions"; : > "$P/.stversions/old.sync-conflict-20261201-000000-AAAAAAA.txt"
: > "$P/a/.git/odd.sync-conflict-20261201-000000-AAAAAAA"   # neither may count
LANEHOST_ROOT_MIN_GB=0 run "$P"
[[ "$line" == *" ok · projects folder syncing (parity): 0 sync-conflict files, root "*" GiB free (min 0 GiB) · "* ]] && [ "$rc" -eq 0 ] \
  && ok "syncing with no conflict and room: parity ok" || bad "3 parity ok: rc=$rc $line"
[ "$(git -C "$P/a" rev-parse HEAD)" = "$h0" ] && [ "$(git -C "$P/a" rev-parse refs/remotes/origin/main)" = "$t0" ] \
  && [ "$h0" != "$(git -C "$O" rev-parse main)" ] \
  && ok "syncing: the clone behind is not moved and not even fetched" || bad "3 syncing moved a: $(git -C "$P/a" rev-parse --short HEAD)"
: > "$P/a/f.sync-conflict-20261224-120000-ABCDEFG.txt"; : > "$P/cur/g.sync-conflict-20261224-120001-ABCDEFG.txt"
LANEHOST_ROOT_MIN_GB=0 run "$P"
[[ "$line" == *" warn · projects folder syncing (parity): 2 sync-conflict files (first: a/f.sync-conflict-20261224-120000-ABCDEFG.txt cur/g.sync-conflict-20261224-120001-ABCDEFG.txt), root "* ]] \
  && ok "a conflict file warns, each named from the tree's top" || bad "3 conflict: $line"
grep -q '^lanehost-repo-pull: projects folder syncing: 2 sync-conflict files' "$TMP/out" && ok "conflicts: one journal line" || bad "3 conflict journal"
rm -f "$P/a/f.sync-conflict-20261224-120000-ABCDEFG.txt" "$P/cur/g.sync-conflict-20261224-120001-ABCDEFG.txt"
LANEHOST_ROOT_MIN_GB=999999 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): root "*" GiB free, under 999999 GiB · "* ]] && ok "too little room on the root: fail" || bad "3 room: $line"
LANEHOST_ROOT_PATH="$TMP/nowhere" LANEHOST_ROOT_MIN_GB=0 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): $TMP/nowhere free space unreadable"* ]] && ok "room that cannot be read: fail, never ok, naming the path" || bad "3 noroom: $line"
LANEHOST_ROOT_MIN_GB=lots run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): LANEHOST_ROOT_MIN_GB is not a number"* ]] && ok "a malformed minimum: fail" || bad "3 badmin: $line"
mkdir -p "$P/locked/in"; : > "$P/locked/in/h.sync-conflict-20261224-120002-ABCDEFG.txt"; chmod 000 "$P/locked"
LANEHOST_ROOT_MIN_GB=0 run "$P"; chmod 755 "$P/locked"
if [ -r "$P/locked/in" ] && [ "$(id -u)" -eq 0 ]; then ok "unreadable-walk case skipped (root reads anything)"
else [[ "$line" == *" warn · projects folder syncing (parity): sync-conflict files not counted (the walk ended rc="* ]] \
  && ok "a walk that cannot see everything is not counted, never 0" || bad "3 walk: $line"; fi
rm -rf "$P/locked" "$P/.stversions" "$P/a/.git/odd.sync-conflict-20261201-000000-AAAAAAA"
# xreview #661 r1. A df stub decides the room: (1) 19.5 GiB is under a 20 GiB minimum, never rounded up to it;
# (5) a df that fails is unreadable even when it printed numbers; (4) a minimum bash cannot hold is refused, not
# compared; (2) a tree reached through a symlink is walked; (6) a name holding a newline is one file, and a
# directory named like a conflict is no file
mkdir -p "$TMP/dfstub"
cat > "$TMP/dfstub/df" <<'DF'
#!/usr/bin/env bash
printf 'Filesystem 1-blocks Used Available Capacity Mounted on\nroot 100000000000 50000000000 %s 50%% /\n' "${STUB_AVAIL:-60000000000}"
exit "${STUB_RC:-0}"
DF
chmod +x "$TMP/dfstub/df"
STUB_AVAIL=20937965568 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_MIN_GB=20 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): root 19 GiB free, under 20 GiB · "* ]] && ok "r1#1: 19.5 GiB is under 20 GiB (bytes compared, shown rounded down)" || bad "r1#1 rounding: $line"
STUB_RC=1 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_MIN_GB=20 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): root free space unreadable"* ]] && ok "r1#5: a df that fails is unreadable though it printed numbers" || bad "r1#5 dfrc: $line"
LANEHOST_ROOT_MIN_GB=9223372036854775808 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): LANEHOST_ROOT_MIN_GB is not a number"* ]] && ok "r1#4: a minimum bash cannot hold is refused" || bad "r1#4 bigmin: $line"
ln -s "$P" "$TMP/p2link"; : > "$P/a/s.sync-conflict-20261224-120003-ABCDEFG.txt"
LANEHOST_ROOT_MIN_GB=0 run "$TMP/p2link"
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: a/s.sync-conflict-20261224-120003-ABCDEFG.txt)"* ]] \
  && ok "r1#2: a tree reached through a symlink is walked (and named from its real top)" || bad "r1#2 symlink: $line"
rm -f "$P/a/s.sync-conflict-20261224-120003-ABCDEFG.txt" "$TMP/p2link"
: > "$P/a/n.sync-conflict-20261224-120004-ABCDEFG"$'\n'"x.txt"; mkdir "$P/a/d.sync-conflict-20261224-120005-ABCDEFG"
LANEHOST_ROOT_MIN_GB=0 run "$P"
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: a/n.sync-conflict-20261224-120004-ABCDEFG?x.txt)"* ]] \
  && ok "r1#6: a newline in a name is one file (shown as ?), a directory is no file" || bad "r1#6 count: $line"
rm -rf "$P/a/n.sync-conflict-20261224-120004-ABCDEFG"$'\n'"x.txt" "$P/a/d.sync-conflict-20261224-120005-ABCDEFG"
# xreview #661 r2. (1) a minimum or a df figure with leading zeros is base ten, never octal; (2) the walk's results go
# to a fresh file of its own, never a fixed name that can already exist (unreadable, or a link to /dev/null), and a
# read that fails is "not counted", never 0; the file is removed after; (3) a tree whose name ends in a newline is
# walked as itself, not as its newline-less twin, and the folder must hold that exact tree; (4) the line names the
# filesystem it measured (root only for /), in GiB
STUB_AVAIL=23622320128 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_MIN_GB=024 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): root 22 GiB free, under 24 GiB · "* ]] \
  && ok "r2#1: a minimum of 024 is 24, not octal 20 (22 GiB fails)" || bad "r2#1 min024: rc=$rc $line"
PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_MIN_GB=08 run "$P"
[[ "$line" == *" ok · projects folder syncing (parity): 0 sync-conflict files, root 55 GiB free (min 8 GiB) · "* ]] && [ "$rc" -eq 0 ] \
  && ok "r2#1: a minimum of 08 is 8, a CHECK line, no arithmetic error" || bad "r2#1 min08: rc=$rc $line"
STUB_AVAIL=080000000000 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_MIN_GB=20 run "$P"
[[ "$line" == *" ok · projects folder syncing (parity): 0 sync-conflict files, root 74 GiB free (min 20 GiB) · "* ]] && [ "$rc" -eq 0 ] \
  && ok "r2#1: a df figure with a leading zero is base ten" || bad "r2#1 avail08: rc=$rc $line"
STD="$TMP/state/dreamteam/lanehost-repo-pull"; : > "$P/a/r.sync-conflict-20261224-120006-ABCDEFG.txt"
rm -f "$STD/conflicts"; : > "$STD/conflicts"; chmod 0200 "$STD/conflicts"
LANEHOST_ROOT_MIN_GB=0 run "$P"; chmod 0600 "$STD/conflicts"; rm -f "$STD/conflicts"
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: a/r.sync-conflict-20261224-120006-ABCDEFG.txt)"* ]] \
  && ok "r2#2: an unreadable file at the old results name changes nothing (1 counted)" || bad "r2#2 0200: $line"
ln -s /dev/null "$STD/conflicts"; LANEHOST_ROOT_MIN_GB=0 run "$P"; rm -f "$STD/conflicts"
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: a/r.sync-conflict-20261224-120006-ABCDEFG.txt)"* ]] \
  && ok "r2#2: a link to /dev/null at the old results name changes nothing (1 counted)" || bad "r2#2 devnull: $line"
mkdir -p "$TMP/mkstub"; : > "$TMP/mkstub.log"   # only the results file (check_line makes its own)
cat > "$TMP/mkstub/mktemp" <<MK
#!/usr/bin/env bash
f=\$(PATH="$PATH" mktemp "\$@") || exit
case "\$*" in */lanehost-repo-pull/conflicts.*) chmod 0200 "\$f"; printf '%s\n' "\$f" >> "$TMP/mkstub.log" ;; esac
printf '%s\n' "\$f"
MK
chmod +x "$TMP/mkstub/mktemp"
PATH="$TMP/mkstub:$PATH" LANEHOST_ROOT_MIN_GB=0 run "$P"
if [ "$(id -u)" -eq 0 ]; then ok "r2#2 unreadable-results case skipped (root reads anything)"
else [ -s "$TMP/mkstub.log" ] && [[ "$line" == *" warn · projects folder syncing (parity): sync-conflict files not counted (the results could not be read), root "* ]] \
  && ok "r2#2: results written but unreadable: not counted, never 0" || bad "r2#2 unreadable: $(wc -l < "$TMP/mkstub.log") mktemp calls; $line"; fi
left=$(find "$STD" -mindepth 1 -name 'conflicts*' | wc -l)
[ "$left" -eq 0 ] && ok "r2#2: no results file is left behind" || bad "r2#2 left: $left files"
rm -f "$P/a/r.sync-conflict-20261224-120006-ABCDEFG.txt"
PN="$TMP/pn"; mkdir -p "$PN" "$PN"$'\n'; : > "$PN"$'\n'"/q.sync-conflict-20261224-120007-ABCDEFG.txt"
LANEHOST_ROOT_MIN_GB=0 run "$PN"$'\n'
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: q.sync-conflict-20261224-120007-ABCDEFG.txt)"* ]] \
  && ok "r2#3: a tree whose name ends in a newline is walked, not its newline-less twin" || bad "r2#3 parity: $line"
jq -cn --arg p "$PN"$'\n' '{id:"projects",paused:false,path:$p}' > "$TMP/st/rest/config/folders/projects"
LANEHOST_ROOT_MIN_GB=0 run "$PN"$'\n'
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: q.sync-conflict-20261224-120007-ABCDEFG.txt)"* ]] \
  && ok "r2#3: Syncthing's path ending in a newline holds that tree (folder_state keeps the newline)" || bad "r2#3 folder exact: $line"
jq -cn --arg p "$PN" '{id:"projects",paused:false,path:$p}' > "$TMP/st/rest/config/folders/projects"
LANEHOST_ROOT_MIN_GB=0 run "$PN"$'\n'
[[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] \
  && ok "r2#3: a folder at the newline-less twin does not hold the newline tree: unknown" || bad "r2#3 folder twin: $line"
folder '{"id":"projects","paused":false}'; rm -rf "$PN" "$PN"$'\n'
STUB_AVAIL=107374182400 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_PATH=/mnt/data LANEHOST_ROOT_MIN_GB=20 run "$P"
[[ "$line" == *" ok · projects folder syncing (parity): 0 sync-conflict files, /mnt/data 100 GiB free (min 20 GiB) · "* ]] \
  && ok "r2#4: the line names the filesystem it measured, not root" || bad "r2#4 path: $line"
STUB_AVAIL=10737418240 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_PATH=/mnt/data LANEHOST_ROOT_MIN_GB=20 run "$P"
[[ "$line" == *" fail · projects folder syncing (parity): /mnt/data 10 GiB free, under 20 GiB · "* ]] \
  && ok "r2#4: too little room names the path measured" || bad "r2#4 path fail: $line"
# xreview #661 r3. (1) mapfile's status does not prove the results were read (a directory opens, its read fails, and
# mapfile still says 0 with no records): a find that walks for real and then leaves a directory at its results path
# is "not counted", never 0, and nothing is left behind; (2) a relative LANEHOST_ROOT_PATH is refused, so a path
# named "root" in the working directory can never be printed as the root filesystem
mkdir -p "$TMP/fdstub"; : > "$P/a/t.sync-conflict-20261224-120008-ABCDEFG.txt"
cat > "$TMP/fdstub/find" <<FD
#!/usr/bin/env bash
PATH="$PATH" find "\$@"; rc=\$?
out=\$(readlink /proc/\$\$/fd/1)
case "\$out" in */lanehost-repo-pull/conflicts.*) rm -f -- "\$out" && mkdir -- "\$out" ;; esac
exit \$rc
FD
chmod +x "$TMP/fdstub/find"
PATH="$TMP/fdstub:$PATH" LANEHOST_ROOT_MIN_GB=0 run "$P"
[[ "$line" == *" warn · projects folder syncing (parity): sync-conflict files not counted (the results could not be read), root "* ]] \
  && ok "r3#1: results that are a directory by read time: not counted, never 0" || bad "r3#1 dir results: $line"
left=$(find "$STD" -mindepth 1 -name 'conflicts*' | wc -l)
[ "$left" -eq 0 ] && ok "r3#1: no results file or directory is left behind" || bad "r3#1 left: $left"
rm -rf "$STD"/conflicts.*
LANEHOST_ROOT_MIN_GB=0 run "$P"
[[ "$line" == *" warn · projects folder syncing (parity): 1 sync-conflict files (first: a/t.sync-conflict-20261224-120008-ABCDEFG.txt)"* ]] \
  && ok "r3#1: the same tree with a readable results file counts 1 (positive control)" || bad "r3#1 control: $line"
rm -f "$P/a/t.sync-conflict-20261224-120008-ABCDEFG.txt"
mkdir -p "$TMP/cwd/root"
(cd "$TMP/cwd" && STUB_AVAIL=107374182400 PATH="$TMP/dfstub:$PATH" LANEHOST_ROOT_PATH=root LANEHOST_ROOT_MIN_GB=20 run "$P"; printf '%s\n' "$line" > "$TMP/r3line")
line=$(cat "$TMP/r3line")
[[ "$line" == *" fail · projects folder syncing (parity): LANEHOST_ROOT_PATH is not an absolute path"* ]] \
  && ok "r3#2: a relative LANEHOST_ROOT_PATH (root) is refused, never printed as the root filesystem" || bad "r3#2 relative: $line"
folder '{"id":"projects","paused":true}'; run "$P"
[[ "$line" == *" ok · projects folder paused, 2 clones: 2 updated"* ]] && ok "paused again: the same clones move (positive control)" || bad "3 paused again: $line"
folder '{"id":"projects"}'; run "$P"
[[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] && ok "no paused field: unknown, fail, nothing touched" || bad "3 unknown: $line"
folder '{"id":"projects","paused":true}'
LANEHOST_ST_CONFIG="$TMP/nowhere.xml" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] && ok "no Syncthing config: unknown, fail (never in sync by default)" || bad "3 noconf: $line"

# 4. a local commit (diverged) and an untracked file in the way: refused, nothing lost
P="$TMP/p4"; mkproj "$P" div ut; clone "$P/div"; clone "$P/ut"
printf 'local\n' > "$P/div/h.txt"; git -C "$P/div" add h.txt; git -C "$P/div" commit -q -m local
printf 'untracked mine\n' > "$P/ut/new.txt"
c new.txt upstream
run "$P"
[[ "$line" == *"div: merge --ff-only refused"* ]] && git -C "$P/div" cat-file -e HEAD:h.txt && ok "a diverged clone is refused, its commit kept" || bad "4 div: $line"
[[ "$line" == *"ut: merge --ff-only refused"* ]] && [ "$(cat "$P/ut/new.txt")" = "untracked mine" ] && ok "an untracked file in the way is refused and kept" || bad "4 ut: $line"

# 5. the behind threshold, and a clone on another branch
P="$TMP/p5"; mkproj "$P" b2 side; clone "$P/b2"; clone "$P/side"; git -C "$P/side" switch -q -c topic
printf 'mine\n' > "$P/b2/f.txt"; c f.txt five
LANEHOST_BEHIND_WARN=0 LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[[ "$line" == *"more than 0 behind: b2"* ]] && ok "a refused clone over the threshold is named" || bad "5 far: $line"
[[ "$line" == *"side: on topic, not main, behind 1"* ]] && [ "$(git -C "$P/side" symbolic-ref --short HEAD)" = topic ] \
  && ok "a clone on another branch is refused and stays there" || bad "5 side: $line"

# 6. every fetch failed -> fail; no whitelist -> fail
P="$TMP/p6"; mkproj "$P" a; clone "$P/a"; git -C "$P/a" remote set-url origin "$TMP/no-such-origin.git"
run "$P"
[[ "$line" == *" fail · every fetch failed"* ]] && ok "every fetch failed: fail" || bad "6 fetch: $line"
P="$TMP/p7"; mkdir -p "$P"; run "$P"
[[ "$line" == *" fail · no whitelist"* ]] && ok "no .stignore: fail" || bad "6 nowl: $line"

# 7. the lock: a second run while one holds it does nothing and says so
P="$TMP/p2"; mkdir -p "$XDG_STATE_HOME/dreamteam/lanehost-repo-pull"
( exec 8>> "$XDG_STATE_HOME/dreamteam/lanehost-repo-pull/lock"; flock 8; LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; echo "rc=$?" >> "$TMP/out" )
grep -q 'rc=75' "$TMP/out" && ! grep -q '^CHECK ' "$TMP/out" && ok "lock held: exit 75, no line" || bad "7 lock: $(tr '\n' ' ' < "$TMP/out")"

# ── xreview #431 r1: the counterexamples ────────────────────────────────────────────────────────────────────────
# 8. an IGNORED untracked file in the way: git's default would overwrite it; refused, the local bytes kept (r1 #1)
P="$TMP/p8"; mkproj "$P" ig; clone "$P/ig"
echo scratch.dat >> "$P/ig/.git/info/exclude"; printf 'local only\n' > "$P/ig/scratch.dat"
c scratch.dat upstream
run "$P"
[[ "$line" == *"ig: merge --ff-only refused"* ]] && [ "$(cat "$P/ig/scratch.dat")" = "local only" ] \
  && ok "an ignored untracked file in the way is refused and kept (--no-overwrite-ignore)" || bad "8 ignored: $line / $(cat "$P/ig/scratch.dat")"

# 9. a tracked change on a CURRENT clone is refused too, never counted current (r1 #3)
P="$TMP/p9"; mkproj "$P" dc; clone "$P/dc"; printf 'mine\n' >> "$P/dc/f.txt"
run "$P"
[[ "$line" == *" warn · "*"dc: local changes to tracked files, behind 0"* ]] && [[ "$line" != *"1 current"* ]] \
  && ok "a dirty clone that is not behind is refused, warn" || bad "9 dirty-current: $line"

# 10. an operation in progress or a lock left behind: refused before any fetch, the files untouched (r1 #3, #6)
for f in MERGE_HEAD index.lock rebase-merge; do
  P="$TMP/p10-$f"; mkproj "$P" op; clone "$P/op"
  if [ "$f" = rebase-merge ]; then mkdir "$P/op/.git/$f"; else : > "$P/op/.git/$f"; fi
  head0=$(git -C "$P/op" rev-parse HEAD); trk0=$(git -C "$P/op" rev-parse refs/remotes/origin/main); c f.txt "op-$f"
  run "$P"
  # r2 #6: refused BEFORE the fetch — the tracking ref has not moved although origin has
  [[ "$line" == *"op: an operation in progress or a lock left behind ($f)"* ]] && [ -e "$P/op/.git/$f" ] \
    && [ "$(git -C "$P/op" rev-parse HEAD)" = "$head0" ] && [ "$(git -C "$P/op" rev-parse refs/remotes/origin/main)" = "$trk0" ] \
    && ok "$f in the git dir: refused, left as it is" || bad "10 $f: $line"
done

# 11. not a repository of its own: a plain directory inside a parent repo, and a .git gitfile (r1 #2)
P="$TMP/p11"; mkproj "$P" sub gf; git init -q "$P"; mkdir "$P/sub"; printf 'x\n' > "$P/sub/a"
clone "$TMP/gf-real"; mkdir "$P/gf"; printf 'gitdir: %s\n' "$TMP/gf-real/.git" > "$P/gf/.git"
run "$P"
[[ "$line" == *"sub: not a git clone (no .git directory of its own)"* ]] && [[ "$line" == *"gf: not a git clone (no .git directory of its own)"* ]] \
  && ok "a directory inside a parent repo and a gitfile are refused" || bad "11 own repo: $line"

# 12. a hostile configured refspec cannot move another local branch: the fetch takes one ref, --refmap= (r1 #2)
P="$TMP/p12"; mkproj "$P" rs; clone "$P/rs"
git -C "$P/rs" switch -q -c keep; printf 'kept\n' > "$P/rs/k.txt"; git -C "$P/rs" add k.txt; git -C "$P/rs" commit -q -m kept
keep0=$(git -C "$P/rs" rev-parse keep); git -C "$P/rs" switch -q main
git -C "$P/rs" config --add remote.origin.fetch '+refs/heads/*:refs/heads/*'
git -C "$W" switch -q -c keep; printf 'upstream-keep\n' > "$W/other.txt"; git -C "$W" add other.txt
git -C "$W" commit -q -m upstream-keep; git -C "$W" push -q -f origin keep; git -C "$W" switch -q main; git -C "$W" branch -q -D keep
c f.txt rs-new
run "$P"
[ "$(git -C "$P/rs" rev-parse keep)" = "$keep0" ] && [ "$(git -C "$P/rs" rev-parse HEAD)" = "$(git -C "$O" rev-parse main)" ] \
  && ok "a forced configured refspec never rewrites a local branch; main still fast-forwards" || bad "12 refspec: keep $(git -C "$P/rs" rev-parse --short keep) vs ${keep0:0:7}; $line"

# 13. hooks never run: post-merge and reference-transaction (r1 #2)
P="$TMP/p13"; mkproj "$P" hk; clone "$P/hk"
for h in post-merge reference-transaction; do printf '#!/bin/sh\ntouch "%s/hook-ran-%s"\n' "$TMP" "$h" > "$P/hk/.git/hooks/$h"; chmod +x "$P/hk/.git/hooks/$h"; done
c f.txt hk-new
run "$P"
[ "$(git -C "$P/hk" rev-parse HEAD)" = "$(git -C "$O" rev-parse main)" ] && ! ls "$TMP"/hook-ran-* >/dev/null 2>&1 \
  && ok "the clone's hooks never run (core.hooksPath=/dev/null), and it still fast-forwards" || bad "13 hooks: $(ls "$TMP"/hook-ran-* 2>&1 | tr '\n' ' '); $line"

# 14. origin moved its default branch: read from origin, not the stale local origin/HEAD (r1 #4)
O2="$TMP/origin2.git"; git clone -q --bare "$O" "$O2"
P="$TMP/p14"; mkproj "$P" mv; git clone -q "$O2" "$P/mv" 2>/dev/null
git -C "$O2" branch trunk main; git -C "$O2" symbolic-ref HEAD refs/heads/trunk
run "$P"
[[ "$line" == *"mv: on main, not trunk"* ]] && ok "a changed default branch on origin is seen (ls-remote), the clone on the old one refused" || bad "14 default: $line"

# 15. the default allowlist: a clone whose origin is not a GitHub repo of ours is refused, the URL never printed (r1 #2)
P="$TMP/p15"; mkproj "$P" ou; clone "$P/ou"
env -u LANEHOST_ORIGIN_RE LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[[ "$line" == *"ou: origin is not an allowed GitHub repo"* ]] && ! grep -q -F "$O" "$TMP/out" \
  && ok "an origin outside the allowlist is refused and not printed" || bad "15 origin: $line"
for u in https://github.com/jphein/dreamteam.git git@github.com-raven:jphein/raven.git https://github.com/techempower-org/mempalace.git; do
  git -C "$P/ou" remote set-url origin "$u"
  env -u LANEHOST_ORIGIN_RE LANEHOST_PROJECTS="$P" LANEHOST_FETCH_TIMEOUT=1 bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
  [[ "$line" != *"not an allowed GitHub repo"* ]] && ok "allowed origin form: ${u%%:*}…" || bad "15 allowed $u: $line"
done
for u in https://github.com/someone/dreamteam.git https://github.com.evil.example/jphein/x.git "file://$O"; do
  git -C "$P/ou" remote set-url origin "$u"
  env -u LANEHOST_ORIGIN_RE LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
  [[ "$line" == *"ou: origin is not an allowed GitHub repo"* ]] && ok "refused origin form: ${u:0:30}…" || bad "15 refused $u: $line"
done

# 16. the API key is never in curl's argv; it goes only to a loopback address (r1 #5)
mkdir -p "$TMP/spy"; real=$(command -v curl)
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >> "%s/curl-argv"\nexec "%s" "$@"\n' "$TMP" "$real" > "$TMP/spy/curl"; chmod +x "$TMP/spy/curl"
P="$TMP/p2"; folder '{"id":"projects","paused":true}'
PATH="$TMP/spy:$PATH" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[ -s "$TMP/curl-argv" ] && ! grep -q -F testkey "$TMP/curl-argv" && [[ "$line" == *"projects folder paused"* ]] \
  && ok "the API key is not in curl's argv, and the paused read still works" || bad "16 argv: $(grep -c testkey "$TMP/curl-argv" 2>/dev/null) hits; $line"
sed "s#<address>127.0.0.1:#<address>10.9.9.9:#" "$TMP/st/config.xml" > "$TMP/st/remote.xml"; : > "$TMP/curl-argv"
PATH="$TMP/spy:$PATH" LANEHOST_ST_CONFIG="$TMP/st/remote.xml" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[ ! -s "$TMP/curl-argv" ] && [[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] \
  && ok "a non-loopback GUI address gets no request: unknown, fail, nothing touched" || bad "16 remote: $line"

# ── xreview #431 r2 ─────────────────────────────────────────────────────────────────────────────────────────────
# a git spy: logs every call's argv (one line, fields split by \x1f); FAKE_STATUS_FAIL fails `status`;
# FAKE_MERGE_KILL leaves an index.lock in the clone's git dir, TERMs the script (its topmost ancestor), exits 1
realgit=$(command -v git); mkdir -p "$TMP/gspy"
cat > "$TMP/gspy/git" <<SPY
#!/usr/bin/env bash
printf '%s\x1f' "\$@" >> "$TMP/git-argv"; printf '\n' >> "$TMP/git-argv"
dir=""; prev=""; for a in "\$@"; do [ "\$prev" = -C ] && dir=\$a; prev=\$a; done
case " \$* " in
  *" status "*) [ -n "\${FAKE_STATUS_FAIL-}" ] && exit 128 ;;
  *" ls-remote "*) if [ -n "\${FAKE_LSREMOTE_LATE_FAIL-}" ]; then "$realgit" "\$@"; exit 128; fi ;;
  *" merge "*) if [ -n "\${FAKE_MERGE_KILL-}" ]; then
                 : > "\$("$realgit" -C "\$dir" rev-parse --absolute-git-dir)/index.lock"
                 p=\$PPID; top=""
                 # up from here while the cmdline is the script's own (timeout, the \$( ) subshell, the script); stop at the
                 # first ancestor that is not, so nothing above the script is ever signalled
                 while [ "\$p" -gt 1 ]; do
                   if tr '\0' ' ' < /proc/\$p/cmdline | grep -q -F "$S"; then top=\$p
                   elif [ -n "\$top" ]; then break; fi
                   p=\$(awk '{print \$4}' /proc/\$p/stat)
                 done
                 [ -n "\$top" ] && kill -TERM "\$top"; exit 1
               fi ;;
esac
exec "$realgit" "\$@"
SPY
chmod +x "$TMP/gspy/git"

# 17. a symbolic tracking ref: the fetch would write THROUGH it into a local branch; refused before any fetch (r2 #1)
P="$TMP/p17"; mkproj "$P" sy; clone "$P/sy"
git -C "$P/sy" switch -q -c keep; printf 'kept\n' > "$P/sy/k.txt"; git -C "$P/sy" add k.txt; git -C "$P/sy" commit -q -m kept
keep0=$(git -C "$P/sy" rev-parse keep); git -C "$P/sy" switch -q main
git -C "$P/sy" symbolic-ref refs/remotes/origin/main refs/heads/keep
c f.txt sy-new
run "$P"
[ "$(git -C "$P/sy" rev-parse keep)" = "$keep0" ] && [[ "$line" == *" warn · "*"sy: refs/remotes/origin/main is a symbolic ref"* ]] \
  && ok "a symbolic tracking ref is refused, the branch it points at untouched" || bad "17 symref: keep $(git -C "$P/sy" rev-parse --short keep) vs ${keep0:0:7}; $line"

# 18. an absent whitelist entry warns on its own: one clean clone + one absent name, folder known (r2 #2)
P="$TMP/p18"; mkproj "$P" a gone; clone "$P/a"; folder '{"id":"projects","paused":true}'
run "$P"
[[ "$line" == *" warn · projects folder paused, 1 clones: 0 updated, 1 current, 1 absent"* ]] \
  && ok "an absent clone alone gives warn, never ok" || bad "18 absent: $line"

# 19. every git call carries the switches: hooks, fsmonitor, auto gc/maintenance and submodule recursion off (r2 #3)
P="$TMP/p19"; mkproj "$P" a; clone "$P/a"; c f.txt p19; : > "$TMP/git-argv"
PATH="$TMP/gspy:$PATH" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
calls=$(wc -l < "$TMP/git-argv"); miss=0
while IFS= read -r l; do
  for w in core.hooksPath=/dev/null core.fsmonitor=false gc.auto=0 maintenance.auto=false submodule.recurse=false; do
    [[ "$l" == *$'\x1f'"$w"$'\x1f'* ]] || { miss=$((miss+1)); break; }
  done
done < "$TMP/git-argv"
[ "$calls" -ge 6 ] && [ "$miss" = 0 ] && [[ "$line" == *" ok · "*"1 updated"* ]] \
  && ok "all $calls git calls run with hooks, fsmonitor, auto gc/maintenance and submodule recursion off" || bad "19 switches: $miss of $calls missing; $line"

# 20. a failed status read is never a state: an HTTP 500 whose body says paused:true reads unknown (r2 #4)
P="$TMP/p2"; folder '{"id":"projects","paused":true}'; echo 500 > "$TMP/st/status"
run "$P"; rm -f "$TMP/st/status"
[[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] && ok "an HTTP error carrying {paused:true} is unknown, fail" || bad "20 http500: $line"

# 20b. a 200 whose body is cut short: the JSON says paused:true, curl fails (partial transfer); unknown (r2 #4)
echo 1 > "$TMP/st/short"; run "$P"; rm -f "$TMP/st/short"
[[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] && ok "a 200 cut short (curl failed) is unknown, though its body says paused: fail" || bad "20b short: $line"

# 21. no redirect is followed, even with a ~/.curlrc that asks for it; curl reads no config (-q first) (r2 #5)
mkdir -p "$TMP/curlhome"; printf 'location\n' > "$TMP/curlhome/.curlrc"
cp "$TMP/st/rest/config/folders/projects" "$TMP/st2/rest/config/folders/projects"; : > "$TMP/st2/hits"
echo 302 > "$TMP/st/status"; echo "http://127.0.0.1:$port2/rest/config/folders/projects" > "$TMP/st/location"
: > "$TMP/curl-argv"
CURL_HOME="$TMP/curlhome" PATH="$TMP/spy:$PATH" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
rm -f "$TMP/st/status" "$TMP/st/location"
[ ! -s "$TMP/st2/hits" ] && [[ "$line" == *" fail · projects folder unknown: no clone touched"* ]] && [ "$(head -1 "$TMP/curl-argv")" = -q ] \
  && ok "a redirect is not followed (the key never leaves), the read is unknown (fail), and -q is curl's first argument" \
  || bad "21 redirect: $(wc -l < "$TMP/st2/hits") hits on the target; first arg $(head -1 "$TMP/curl-argv"); $line"

# 22. git status fails: refused, never counted clean, nothing moved (r2 #6)
P="$TMP/p22"; mkproj "$P" sf; clone "$P/sf"; h0=$(git -C "$P/sf" rev-parse HEAD); c f.txt p22
FAKE_STATUS_FAIL=1 PATH="$TMP/gspy:$PATH" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[[ "$line" == *"sf: git status failed, behind 1"* ]] && [ "$(git -C "$P/sf" rev-parse HEAD)" = "$h0" ] \
  && ok "a failing git status refuses the clone and moves nothing" || bad "22 status: $line"

# 23. a run killed in the middle of its merge: fail line; the next run refuses the clone on the lock it left (r2 #6)
P="$TMP/p23"; mkproj "$P" km; clone "$P/km"; h0=$(git -C "$P/km" rev-parse HEAD); c f.txt p23
FAKE_MERGE_KILL=1 PATH="$TMP/gspy:$PATH" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; krc=$?
kline=$(cat "$DREAMTEAM_CHECKS_DIR"/lanehost-repos-gpu9.line 2>/dev/null)
run "$P"
[ "$krc" = 143 ] && [[ "$kline" == *" fail · stopped before it finished"* ]] \
  && [[ "$line" == *" warn · "*"km: an operation in progress or a lock left behind (index.lock)"* ]] \
  && [ -e "$P/km/.git/index.lock" ] && [ "$(git -C "$P/km" rev-parse HEAD)" = "$h0" ] \
  && ok "killed mid-merge: exit 143 + fail line; the next run refuses on the lock and repairs nothing" \
  || bad "23 killed: rc $krc; first [$kline]; next [$line]"

# 24. a hidden tracked change on a CURRENT clone: assume-unchanged, then skip-worktree; refused, never current (r3 #1)
P="$TMP/p24"; mkproj "$P" au sw; clone "$P/au"; clone "$P/sw"
git -C "$P/au" update-index --assume-unchanged f.txt; printf 'hidden\n' >> "$P/au/f.txt"
git -C "$P/sw" update-index --skip-worktree f.txt; printf 'hidden\n' >> "$P/sw/f.txt"
run "$P"
[[ "$line" == *" warn · "*"au: 1 index entries hide changes (assume-unchanged or skip-worktree), behind 0"* ]] \
  && [[ "$line" == *"sw: 1 index entries hide changes"* ]] && [[ "$line" == *", 0 current"* ]] \
  && [ "$(tail -1 "$P/au/f.txt")" = hidden ] \
  && ok "a change hidden from status (assume-unchanged, skip-worktree) refuses the clone; the bytes stay" \
  || bad "24 hidden: $line"

# 25. ls-remote prints the real answer and then exits 128: no answer, counted as a network failure (r3 #2)
P="$TMP/p25"; mkproj "$P" lr; clone "$P/lr"; h0=$(git -C "$P/lr" rev-parse HEAD); c f.txt p25
: > "$TMP/git-argv"
FAKE_LSREMOTE_LATE_FAIL=1 PATH="$TMP/gspy:$PATH" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[[ "$line" == *" fail · every fetch failed"*"lr: fetch failed (origin's default branch unreadable)"* ]] \
  && ! grep -q "fetch" <(grep -v ls-remote "$TMP/git-argv") && [ "$(git -C "$P/lr" rev-parse HEAD)" = "$h0" ] \
  && ok "an ls-remote that prints and then fails is no answer: no fetch, nothing moved, fail" \
  || bad "25 ls-remote late fail: $line"

# 26. a submodule moved off its recorded commit, with submodule.<name>.ignore=all set: refused, never current (r4 #1)
CH="$TMP/child"; git init -q -b main "$CH"; printf 'a\n' > "$CH/a"; git -C "$CH" add a; git -C "$CH" commit -q -m a
k1=$(git -C "$CH" rev-parse HEAD); printf 'b\n' >> "$CH/a"; git -C "$CH" commit -q -am b
git -C "$W" -c protocol.file.allow=always submodule add -q "$CH" child 2>/dev/null \
  && git -C "$W" commit -q -m "child" && git -C "$W" push -q origin HEAD:main
P="$TMP/p26"; mkproj "$P" sm ok26; clone "$P/sm"; clone "$P/ok26"
git -C "$P/sm" -c protocol.file.allow=always submodule update -q --init 2>/dev/null
git -C "$P/sm" config submodule.child.ignore all; git -C "$P/sm/child" -c advice.detachedHead=false checkout -q "$k1"
st_hidden=$(git -C "$P/sm" status --porcelain --untracked-files=no)
run "$P"
[ -z "$st_hidden" ] && [[ "$line" == *" warn · "*"sm: local changes to tracked files, behind 0"* ]] \
  && [[ "$line" == *", 1 current"* ]] && [ "$(git -C "$P/sm/child" rev-parse HEAD)" = "$k1" ] \
  && ok "a submodule off its recorded commit refuses the clone even with ignore=all set; the submodule stays where it was" \
  || bad "26 submodule ignore: hidden=[$st_hidden] $line"

# 27. LANEHOST_SKIP (Sen 12-23 08:4x, Flow 7028f622): a known gap named in a unit drop-in, never an .stignore edit.
#     A skipped clone is never opened (not fetched, not moved) and the line stays ok, naming it and its row; the
#     positive control is the same tree without the skip (warn, fetch failed). Malformed values fail with nothing
#     touched; a skip naming no whitelisted clone warns.
runs() { LANEHOST_SKIP="$1" LANEHOST_PROJECTS="$2" bash "$S" > "$TMP/out" 2>&1; rc=$?; line=$(grep '^CHECK ' "$TMP/out" | tail -1); }
P="$TMP/p27"; mkproj "$P" a priv b; clone "$P/a"; clone "$P/priv"; clone "$P/b"; folder '{"id":"projects","paused":true}'
git -C "$P/priv" remote set-url origin "$TMP/no-such-origin.git"   # a private repo with no credential: origin unreadable
run "$P"
[[ "$line" == *" warn · projects folder paused, 3 clones: 0 updated, 2 current, 1 refused (priv: fetch failed"* ]] \
  && ok "positive control: the unreadable clone without a skip warns" || bad "27 control: $line"
c f.txt skip27; h0=$(git -C "$P/priv" rev-parse HEAD); t0=$(git -C "$P/priv" rev-parse refs/remotes/origin/main)
runs "priv=credential gap, row c782e97a" "$P"
[ "$rc" -eq 0 ] && [[ "$line" == *" ok · projects folder paused, 2 clones: 2 updated, 0 current, 1 skipped (priv: credential gap, row c782e97a) · "* ]] \
  && ok "a skipped clone: ok, named with its reason and row, not counted a clone" || bad "27 skip: rc=$rc $line"
[ "$(git -C "$P/priv" rev-parse HEAD)" = "$h0" ] && [ "$(git -C "$P/priv" rev-parse refs/remotes/origin/main)" = "$t0" ] \
  && ok "the skipped clone is neither moved nor fetched" || bad "27 priv touched"
grep -q '^lanehost-repo-pull: priv skipped: credential gap, row c782e97a$' "$TMP/out" && ok "one journal line for the skip" || bad "27 no skip journal line"
c f.txt skip27b
runs " b=parked, row 0123abcd ; priv=credential gap, row c782e97a ; " "$P"
[[ "$line" == *" ok · projects folder paused, 1 clones: 1 updated, 0 current, 2 skipped (priv: credential gap, row c782e97a; b: parked, row 0123abcd) · "* ]] \
  && ok "two skips, spaces trimmed, listed in whitelist order" || bad "27 two: $line"
c f.txt skip27c; ha=$(git -C "$P/a" rev-parse HEAD); ta=$(git -C "$P/a" rev-parse refs/remotes/origin/main)
nl=$'priv=credential gap, row c782e97a\nb=x, row 0123abcd'
for v in "priv" "priv=credential gap" "priv=credential gap, arrow c782e97a" "priv=credential gap, row c782e97" \
         "priv=credential gap, row C782E97A" "p riv=credential gap, row c782e97a" "=credential gap, row c782e97a" \
         "priv=gap \$(id), row c782e97a" "priv=a, row c782e97a;priv=b, row c782e97a" "priv=, row c782e97a" "$nl" \
         "priv=$(printf 'x%.0s' $(seq 80)), row c782e97a"; do
  runs "$v" "$P"
  if [ "$rc" -eq 0 ] && [[ "$line" == *" fail · LANEHOST_SKIP malformed ("*"no clone touched"* ]] \
     && [ "$(git -C "$P/a" rev-parse HEAD)" = "$ha" ] && [ "$(git -C "$P/a" rev-parse refs/remotes/origin/main)" = "$ta" ]; then
    ok "malformed LANEHOST_SKIP fails, nothing fetched: [${v//$'\n'/\\n}]"
  else bad "27 malformed [${v//$'\n'/\\n}]: $line"; fi
done
runs "priv" "$P"; [[ "$line" == *"LANEHOST_SKIP malformed (an entry without =)"* ]] && ok "the refusal says which rule the value broke" || bad "27 eq reason: $line"
runs "priv=credential gap" "$P"; [[ "$line" == *"LANEHOST_SKIP malformed (a reason that names no Flow row)"* ]] && ok "a reason with no row is named as such" || bad "27 row reason: $line"
runs "gone27=old gap, row 12345678;priv=credential gap, row c782e97a" "$P"
[[ "$line" == *" warn · projects folder paused, 2 clones: 2 updated, 0 current, 1 skipped (priv: credential gap, row c782e97a), LANEHOST_SKIP names no whitelisted clone: gone27 · "* ]] \
  && ok "a skip naming no whitelisted clone warns (stale), the rest still runs" || bad "27 stale: $line"
runs "" "$P"
[[ "$line" == *" warn · "*"1 refused (priv: fetch failed"* ]] && ok "an empty LANEHOST_SKIP skips nothing" || bad "27 empty: $line"

# 28. xreview #627 r1. Every refusal is proven by what did NOT happen: no git call at all (the spy's log stays empty)
#     and exactly one journal line. The folder must hold this tree, and anything ambiguous is unknown. A resume mid-run
#     stops at the next clone; a resume after the last is a fail too. A skipped clone gets no git call, even with a
#     reachable origin that is ahead.
rg() { : > "$TMP/git-argv"; LANEHOST_PROJECTS="$1" PATH="$TMP/gspy:$PATH" bash "$S" > "$TMP/out" 2>&1; rc=$?; line=$(grep '^CHECK ' "$TMP/out" | tail -1); }
P="$TMP/p28"; mkproj "$P" a priv; clone "$P/a"; clone "$P/priv"; c f.txt r28
F="$TMP/st/rest/config/folders/projects"
refuses() {   # refuses <label> <state>: the last rg refused with no git call and one journal line
  if [[ "$line" == *" fail · projects folder $2: no clone touched"* ]] && [ ! -s "$TMP/git-argv" ] \
     && [ "$(grep -c '^lanehost-repo-pull: ' "$TMP/out")" -eq 1 ]; then ok "$1: refused, no git call, one journal line"
  else bad "28 $1: $(wc -l < "$TMP/git-argv") git calls, $(grep -c '^lanehost-repo-pull: ' "$TMP/out") journal lines; $line"; fi
}
folder '{"id":"projects","paused":true}'; rg "$P"
[[ "$line" == *" ok · projects folder paused, 2 clones: 2 updated"* ]] && [ -s "$TMP/git-argv" ] \
  && ok "positive control: paused, the spy sees git calls and both clones move" || bad "28 control: $line"
c f.txt r28b
folder '{"id":"projects","paused":false}'; LANEHOST_ROOT_MIN_GB=0 rg "$P"
[[ "$line" == *" ok · projects folder syncing (parity): 0 sync-conflict files"* ]] && [ ! -s "$TMP/git-argv" ] \
  && ok "syncing: parity line and no git call at all (the spy's log stays empty)" || bad "28 syncing: $(wc -l < "$TMP/git-argv") git calls; $line"
folder '{"id":"projects"}'; rg "$P"; refuses "no paused field" unknown
folder '{"id":"projects","paused":"true"}'; rg "$P"; refuses 'paused as the string "true"' unknown
printf '{"id":"projects","paused":false,"paused":true,"path":"%s"}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated paused key" unknown
printf '{"id":"projects","paused":true,"path":"/","path":"%s"}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated path key" unknown
# xreview #627 r2 #2: a duplicate whose FIRST value is an object or array (its members, not the key, reach --stream's
# length-2 events), and one inside a nested object
printf '{"id":"projects","paused":{"x":false},"paused":true,"path":"%s"}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated paused key, the first an object" unknown
printf '{"id":"projects","paused":true,"path":{"x":"elsewhere"},"path":"%s"}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated path key, the first an object" unknown
printf '{"id":"projects","paused":[false],"paused":true,"path":"%s"}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated paused key, the first an array" unknown
printf '{"id":"projects","paused":{},"paused":true,"path":"%s"}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated paused key, the first an empty object" unknown
printf '{"id":"projects","paused":true,"path":"%s","devices":[{"a":1,"a":2}]}\n' "$TMP" > "$F"; rg "$P"; refuses "a duplicated key anywhere in the answer" unknown
printf '[{"paused":true,"path":"%s"}]\n' "$TMP" > "$F"; rg "$P"; refuses "an answer that is not one object" unknown
mkdir -p "$TMP/elsewhere"; folder "{\"id\":\"projects\",\"paused\":true,\"path\":\"$TMP/elsewhere\"}"; rg "$P"; refuses "a paused folder that does not hold this tree" unknown
folder '{"id":"projects","paused":true,"path":"/no/such/dir"}'; rg "$P"; refuses "a folder path that does not exist" unknown
folder "{\"id\":\"projects\",\"paused\":true,\"path\":\"$TMP/p2\"}"; rg "$P"; refuses "a sibling whose name is a prefix of this tree's ($TMP/p2 for $TMP/p28)" unknown
folder '{"id":"projects","paused":true}'
echo 500 > "$TMP/st/status"; rg "$P"; rm -f "$TMP/st/status"; refuses "an HTTP 500 saying paused" unknown
echo 1 > "$TMP/st/short"; rg "$P"; rm -f "$TMP/st/short"; refuses "a 200 cut short" unknown
echo 302 > "$TMP/st/status"; echo "http://127.0.0.1:$port2/rest/config/folders/projects" > "$TMP/st/location"
rg "$P"; rm -f "$TMP/st/status" "$TMP/st/location"; refuses "a redirect" unknown
LANEHOST_ST_CONFIG="$TMP/nowhere.xml" rg "$P"; refuses "no Syncthing config" unknown
printf '<configuration><gui enabled="true"><address>127.0.0.1:%s</address><address>127.0.0.1:%s</address><apikey>testkey</apikey></gui></configuration>\n' "$port" "$port2" > "$TMP/st/two-addr.xml"
LANEHOST_ST_CONFIG="$TMP/st/two-addr.xml" rg "$P"; refuses "two GUI addresses" unknown
printf '<configuration><gui enabled="true"><address>127.0.0.1:%s</address><apikey>testkey</apikey><apikey>other</apikey></gui></configuration>\n' "$port" > "$TMP/st/two-key.xml"
LANEHOST_ST_CONFIG="$TMP/st/two-key.xml" rg "$P"; refuses "two API keys" unknown
# xreview #627 r2 #3: a folder rooted at / holds every tree: accepted (was refused: "/"/* is "//…")
c f.txt r28r; folder '{"id":"projects","paused":true,"path":"/"}'; rg "$P"
[[ "$line" == *" ok · projects folder paused, 2 clones: 2 updated"* ]] && ok "a paused folder rooted at / holds this tree: ok" || bad "28 root: $line"
c f.txt r28s
folder '{"id":"projects","paused":true}'; rg "$P"
[[ "$line" == *" ok · projects folder paused, 2 clones: 2 updated"* ]] && ok "paused again: the same tree moves (the refusals were not the tree's fault)" || bad "28 again: $line"
# a skipped clone whose origin is reachable and ahead: no git call names it, and it is neither fetched nor moved
c f.txt r28c; h0=$(git -C "$P/priv" rev-parse HEAD); t0=$(git -C "$P/priv" rev-parse refs/remotes/origin/main)
LANEHOST_SKIP="priv=credential gap, row c782e97a" rg "$P"
[[ "$line" == *" ok · projects folder paused, 1 clones: 1 updated, 0 current, 1 skipped (priv: credential gap, row c782e97a)"* ]] \
  && ! grep -q -F "$P/priv" "$TMP/git-argv" && grep -q -F "$P/a" "$TMP/git-argv" \
  && [ "$(git -C "$P/priv" rev-parse HEAD)" = "$h0" ] && [ "$(git -C "$P/priv" rev-parse refs/remotes/origin/main)" = "$t0" ] \
  && [ "$(grep -c '^lanehost-repo-pull: priv skipped: ' "$TMP/out")" -eq 1 ] \
  && ok "a skipped clone with a reachable origin ahead: no git call names it, not fetched, not moved, one journal line" \
  || bad "28 skip: $(grep -c -F "$P/priv" "$TMP/git-argv") calls on priv; $line"
rg "$P"
[ "$(git -C "$P/priv" rev-parse HEAD)" != "$h0" ] && ok "its control: without the skip the same clone moves" || bad "28 skip control: $line"
# a resume mid-run: the 3rd read (the precondition, before x1, before x2) says syncing; x1 moved, x2 and x3 untouched
P="$TMP/p28r"; mkproj "$P" x1 x2 x3; clone "$P/x1"; clone "$P/x2"; clone "$P/x3"; c f.txt r28d
folder '{"id":"projects","paused":true}'; jq -c '.paused = false' "$F" > "$F.after"; : > "$TMP/st/hits"; echo 2 > "$TMP/st/flip"
h2=$(git -C "$P/x2" rev-parse HEAD); t2=$(git -C "$P/x2" rev-parse refs/remotes/origin/main); rg "$P"
[[ "$line" == *" fail · projects folder became syncing mid-run, at x2, after 1 clone(s): nothing more touched"* ]] \
  && [ "$(git -C "$P/x1" rev-parse HEAD)" = "$(git -C "$O" rev-parse main)" ] \
  && [ "$(git -C "$P/x2" rev-parse HEAD)" = "$h2" ] && [ "$(git -C "$P/x2" rev-parse refs/remotes/origin/main)" = "$t2" ] \
  && ! grep -q -F "$P/x2" "$TMP/git-argv" && ! grep -q -F "$P/x3" "$TMP/git-argv" \
  && [ "$(grep -c '^lanehost-repo-pull: projects folder syncing mid-run, at x2: stopped' "$TMP/out")" -eq 1 ] \
  && ok "resumed mid-run: stops at the next clone (x1 moved; no git call on x2 or x3), fail, one journal line" \
  || bad "28 mid-run: $line"
# resumed after the last clone: every clone handled, and the run still fails, saying the last one may have overlapped
c f.txt r28e; : > "$TMP/st/hits"; echo 4 > "$TMP/st/flip"; rg "$P"
[[ "$line" == *" fail · projects folder became syncing before the run ended (the last clone's git work may have overlapped), after 3 clone(s)"* ]] \
  && [ "$(git -C "$P/x3" rev-parse HEAD)" = "$(git -C "$O" rev-parse main)" ] \
  && ok "resumed after the last clone: fail, naming the possible overlap" || bad "28 end: $line"
rm -f "$TMP/st/flip" "$F.after"; c f.txt r28f; rg "$P"
[[ "$line" == *" ok · projects folder paused, 3 clones: 3 updated"* ]] && ok "no resume: the same tree runs to ok (control)" || bad "28 no flip: $line"

echo "lanehost-repo-pull: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
