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
  head0=$(git -C "$P/op" rev-parse HEAD); c f.txt "op-$f"
  run "$P"
  [[ "$line" == *"op: an operation in progress or a lock left behind ($f)"* ]] && [ -e "$P/op/.git/$f" ] \
    && [ "$(git -C "$P/op" rev-parse HEAD)" = "$head0" ] \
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
[ ! -s "$TMP/curl-argv" ] && [[ "$line" == *" warn · projects folder unknown,"* ]] \
  && ok "a non-loopback GUI address gets no request: unknown, warn" || bad "16 remote: $line"

echo "lanehost-repo-pull: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
