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
       GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 LANEHOST_FETCH_TIMEOUT=30
git config --file "$TMP/gitconfig" user.email t@example.invalid
git config --file "$TMP/gitconfig" user.name test
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" advice.detachedHead false

# --- a fake Syncthing: config.xml + a static file server answering /rest/config/folders/projects ----------------
mkdir -p "$TMP/st/rest/config/folders"
port=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
printf '<configuration><gui enabled="true"><address>127.0.0.1:%s</address><apikey>testkey</apikey></gui></configuration>\n' "$port" > "$TMP/st/config.xml"
python3 -I -m http.server --bind 127.0.0.1 --directory "$TMP/st" "$port" >/dev/null 2>&1 & SRV=$!
export LANEHOST_ST_CONFIG="$TMP/st/config.xml"
folder() { printf '%s\n' "$1" > "$TMP/st/rest/config/folders/projects"; }
for _ in $(seq 50); do curl --noproxy '*' -s -m 1 "http://127.0.0.1:$port/config.xml" >/dev/null && break; sleep 0.1; done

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

# 3. the folder state: syncing is named; anything not a boolean is unknown and never ok; no server is unknown
folder '{"id":"projects","paused":false}'; run "$P"
[[ "$line" == *" ok · projects folder syncing,"* ]] && ok "an unpaused folder reads syncing" || bad "3 syncing: $line"
folder '{"id":"projects"}'; run "$P"
[[ "$line" == *" warn · projects folder unknown,"* ]] && ok "no paused field: unknown, warn" || bad "3 unknown: $line"
folder '{"id":"projects","paused":true}'
LANEHOST_ST_CONFIG="$TMP/nowhere.xml" LANEHOST_PROJECTS="$P" bash "$S" > "$TMP/out" 2>&1; line=$(grep '^CHECK ' "$TMP/out" | tail -1)
[[ "$line" == *" warn · projects folder unknown,"* ]] && ok "no Syncthing config: unknown, warn (never in sync by default)" || bad "3 noconf: $line"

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

echo "lanehost-repo-pull: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
