#!/usr/bin/env bash
# dreamteam tests — scripts/plugin-cache-check.sh, CHECK plugin-cache (TOOLING-FRICTION 2026-11-11 "dreamteam plugin
# install"): does each directory-marketplace plugin's cache copy match its source repo's local origin/main?
# Hermetic: fixture repos, fixture installed_plugins.json and claude home through DREAMTEAM_PLUGINS_JSON and
# DREAMTEAM_CLAUDE_HOME; no network, no real ~/.claude path, the checks dir is private.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${PLUGCACHE_SCRIPT:-$ROOT/scripts/plugin-cache-check.sh}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=familiar
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

mkrepo() {  # mkrepo <dir>: two files, one commit, origin/main = HEAD
  mkdir -p "$1" && git -C "$1" init -q -b main && echo one > "$1/a.txt" && echo x > "$1/b.txt" \
    && git -C "$1" add a.txt b.txt && git -C "$1" commit -qm c1 && git -C "$1" update-ref refs/remotes/origin/main HEAD
}
commit() {  # commit <dir> <file> <text>: a new commit, origin/main moves with it
  echo "$3" > "$1/$2" && git -C "$1" add "$2" && git -C "$1" commit -qm "edit $2 $3" && git -C "$1" update-ref refs/remotes/origin/main HEAD
}
snap() { rm -rf "$2"; mkdir -p "$2"; git -C "$1" archive HEAD | tar -x -C "$2"; }   # cache copy of HEAD

# fixture world: <home>/plugins/known_marketplaces.json, installed_plugins.json
world() {  # world <name> <repo> <cache> [sha]  -> sets HOME_D, PJ
  HOME_D="$TMP/$1/home"; PJ="$TMP/$1/installed.json"; mkdir -p "$HOME_D/plugins"
  local sha=""; [ -n "${4:-}" ] && sha=", \"gitCommitSha\": \"$4\""
  cat > "$PJ" <<EOF
{"version":2,"plugins":{"p@m":[{"scope":"user","installPath":"$3","version":"1.0.0"$sha}]}}
EOF
  cat > "$HOME_D/plugins/known_marketplaces.json" <<EOF
{"m":{"source":{"source":"directory","path":"$2"}}}
EOF
}
run() { DREAMTEAM_CLAUDE_HOME="$HOME_D" DREAMTEAM_PLUGINS_JSON="$PJ" bash "$S" 2>&1; echo "rc=$?"; }

# 1 matching tree, no recorded sha -> ok
R="$TMP/r1"; mkrepo "$R"; snap "$R" "$TMP/c1"; world w1 "$R" "$TMP/c1"
out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* && "$out" == *"rc=0"* ]] && ok "matching tree: ok" || bad "matching tree: ok" "$out"

# 2 matching recorded sha -> ok
R="$TMP/r2"; mkrepo "$R"; snap "$R" "$TMP/c2"; world w2 "$R" "$TMP/c2" "$(git -C "$R" rev-parse HEAD)"
out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* ]] && ok "matching sha: ok" || bad "matching sha: ok" "$out"

# 3 recorded sha behind by 2 -> warn with the count
R="$TMP/r3"; mkrepo "$R"; old=$(git -C "$R" rev-parse HEAD); snap "$R" "$TMP/c3"; commit "$R" a.txt two; commit "$R" b.txt three
world w3 "$R" "$TMP/c3" "$old"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@m stale (2 commits behind"* && "$out" == *"a.txt"* ]] && ok "sha behind: warn, 2 commits, files named" || bad "sha behind" "$out"

# 4 no sha, tree differs, count found by content -> warn with the count
R="$TMP/r4"; mkrepo "$R"; snap "$R" "$TMP/c4"; commit "$R" a.txt two; commit "$R" b.txt three; commit "$R" c.txt new
world w4 "$R" "$TMP/c4"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@m stale (3 commits behind"* && "$out" == *"3 files differ"* ]] && ok "tree differs: warn, 3 commits, 3 files" || bad "tree differs" "$out"

# 5 cache dir missing -> warn
R="$TMP/r5"; mkrepo "$R"; world w5 "$R" "$TMP/nope5"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@m cache missing"* ]] && ok "cache dir missing: warn" || bad "cache dir missing" "$out"

# 6 non-directory marketplace -> skipped, not stale
R="$TMP/r6"; mkrepo "$R"; snap "$R" "$TMP/c6"; world w6 "$R" "$TMP/c6"
echo '{"m":{"source":{"source":"github","repo":"o/r"}}}' > "$HOME_D/plugins/known_marketplaces.json"
out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* && "$out" == *"1 skipped"* && "$out" != *stale* ]] && ok "github marketplace: skipped" || bad "github marketplace" "$out"

# 7 malformed installed_plugins.json -> unknown, no crash
R="$TMP/r7"; mkrepo "$R"; world w7 "$R" "$TMP/c1"; echo '{not json' > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"unknown"* && "$out" == *"rc=0"* && "$out" != *Traceback* ]] && ok "malformed json: unknown, no crash" || bad "malformed json" "$out"

# 8 malformed marketplaces file -> unknown for the plugin, no crash
R="$TMP/r8"; mkrepo "$R"; snap "$R" "$TMP/c8"; world w8 "$R" "$TMP/c8"; echo '[[[' > "$HOME_D/plugins/known_marketplaces.json"; out=$(run)
[[ "$out" == *"p@m unknown"* && "$out" == *"rc=0"* && "$out" != *Traceback* ]] && ok "malformed marketplaces: unknown" || bad "malformed marketplaces" "$out"

# 9 paths with spaces
R="$TMP/r 9/the repo"; mkrepo "$R"; snap "$R" "$TMP/c 9/cache dir"; world w9 "$R" "$TMP/c 9/cache dir"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* ]] && ok "spaces in paths: ok" || bad "spaces in paths" "$out"
commit "$R" a.txt two; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"1 commits behind"* ]] && ok "spaces in paths: stale seen" || bad "spaces in paths stale" "$out"

# 10 repo without origin/main -> unknown, says why
R="$TMP/r10"; mkdir -p "$R"; git -C "$R" init -q -b dev; echo one > "$R/a.txt"; echo x > "$R/b.txt"; git -C "$R" add a.txt b.txt; git -C "$R" commit -qm c1; snap "$TMP/r1" "$TMP/c10"; world w10 "$R" "$TMP/c10"; out=$(run)
[[ "$out" == *"p@m unknown"* && "$out" == *"origin/main"* ]] && ok "no origin/main: unknown with reason" || bad "no origin/main" "$out"

# 11 a recorded sha the repo does not know -> unknown
R="$TMP/r11"; mkrepo "$R"; snap "$R" "$TMP/c11"; world w11 "$R" "$TMP/c11" "0123456789abcdef0123456789abcdef01234567"; out=$(run)
[[ "$out" == *"p@m unknown"* && "$out" == *"sha"* ]] && ok "unknown recorded sha: unknown" || bad "unknown recorded sha" "$out"

# 12 read-only: the cache and repo are untouched; a settings.json extraKnownMarketplaces directory is honoured
R="$TMP/r12"; mkrepo "$R"; snap "$R" "$TMP/c12"; world w12 "$R" "$TMP/c12"; rm "$HOME_D/plugins/known_marketplaces.json"
cat > "$HOME_D/settings.json" <<EOF
{"extraKnownMarketplaces":{"m":{"source":{"source":"directory","path":"$R"}}}}
EOF
commit "$R" a.txt two; before=$(find "$TMP/c12" -type f | sort | xargs sha256sum | sha256sum); out=$(run)
after=$(find "$TMP/c12" -type f | sort | xargs sha256sum | sha256sum)
[[ "$out" == *"p@m stale"* ]] && ok "settings.json marketplace read" || bad "settings.json marketplace" "$out"
[ "$before" = "$after" ] && ok "cache untouched" || bad "cache untouched"

# 13 the line has three segments, written to the checks dir
n=$(grep -c . "$DREAMTEAM_CHECKS_DIR/plugin-cache.line" 2>/dev/null); [ "$n" = 1 ] && ok "one line published" || bad "one line published" "$n"

# 14 usage error
bash "$S" extra >/dev/null 2>&1; [ $? -eq 22 ] && ok "usage error 22" || bad "usage error 22"

echo "plugin-cache-check: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
