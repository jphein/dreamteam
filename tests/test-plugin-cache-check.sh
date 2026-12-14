#!/usr/bin/env bash
# dreamteam tests — scripts/plugin-cache-check.sh, CHECK plugin-cache. The narrowed claim (Sen's ruling on PR 400): each
# installed directory-marketplace plugin's cache dir is PRESENT and READABLE. Comparing the cache with its source
# (sha, contents, staleness) is out of scope and not tested because it is not claimed. The safety items ARE pinned:
# no git at all, no symlink/path escapes, escaped one-line output, every entry of every plugin, positive-only skips.
# Hermetic: fixture claude home, installed_plugins.json through DREAMTEAM_PLUGINS_JSON, private checks dir, no network.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${PLUGCACHE_SCRIPT:-$ROOT/scripts/plugin-cache-check.sh}"
TMP="$(mktemp -d)"; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=familiar

# world <name> <installed.json body of "plugins"> [marketplace source json]
#   sets H (claude home), C (cache root), PJ
world() {
  H="$TMP/$1/home"; C="$H/plugins/cache"; PJ="$TMP/$1/installed.json"; mkdir -p "$C"
  printf '{"version":2,"plugins":%s}\n' "$2" > "$PJ"
  printf '{"m":{"source":%s}}\n' "${3:-{\"source\":\"directory\",\"path\":\"/nonexistent\"\}}" > "$H/plugins/known_marketplaces.json"
}
entry() { printf '[{"scope":"user","installPath":"%s","version":"1.0.0"}]' "$1"; }
tree_hash() {   # names, types, modes, link targets, AND size + content hash of every regular file
  { find "$1" -printf '%p %y %m %s %l\n' | sort; find "$1" -type f -print0 | sort -z | xargs -0 -r sha256sum; } | sha256sum
}

# Every invocation is wrapped in a snapshot of the whole fixture dir around PJ (the registry file, the home with its
# marketplaces and settings JSON, and anything created next to them): existence, type, mode, size, link target, content hash.
# A change is logged to $TMP/snapdiffs and asserted empty at the end.
run() {
  local d b a o; d=$(dirname "$PJ"); b=$(tree_hash "$d" 2>/dev/null)
  o=$(DREAMTEAM_CLAUDE_HOME="$H" DREAMTEAM_PLUGINS_JSON="$PJ" bash "$S" 2>&1; echo "rc=$?")
  a=$(tree_hash "$d" 2>/dev/null); [ "$b" = "$a" ] || echo "changed around a run in $d" >> "$TMP/snapdiffs"
  printf '%s\n' "$o"
}

# 1 present and readable -> ok, and the claim is worded as presence
world w1 '{}'; mkdir -p "$C/m/p/1.0.0"; echo x > "$C/m/p/1.0.0/f";
printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$C/m/p/1.0.0")" > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* && "$out" == *"1 present, unused (source loads)"* && "$out" != *"present and readable"* && "$out" == *"rc=0"* ]] && ok "present: ok, worded as present, unused (source loads)" || bad "present" "$out"
[[ "$out" != *match* && "$out" != *intact* && "$out" != *stale* ]] && ok "the line claims no match, no intact, no stale" || bad "claim wording" "$out"

# 2 absent cache of a DIRECTORY marketplace -> ok, counted (it loads from the source dir; the cache is no defect)
world w2 "{\"p@m\":$(entry "$TMP/w2/home/plugins/cache/m/p/1.0.0")}"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok · 1 absent (directory marketplace loads from source) · every 10 min"* && "$out" != *missing* && "$out" == *"rc=0"* ]] && ok "absent cache, directory marketplace: ok, counted as absent" || bad "absent" "$out"
# 2b mixed: one present, one absent -> ok naming both counts
world w2b '{}'; mkdir -p "$C/m/p/1"
printf '{"version":2,"plugins":{"p@m":%s,"q@m":%s}}' "$(entry "$C/m/p/1")" "$(entry "$C/m/q/1")" > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok · 1 present, unused (source loads), 1 absent (directory marketplace loads from source) ·"* ]] && ok "one present, one absent: ok, both counts" || bad "present+absent" "$out"
# 2c mixed: one absent, one broken (a plain file) -> warn naming only the broken one
world w2c '{}'; mkdir -p "$C/m/p"; : > "$C/m/p/afile"
printf '{"version":2,"plugins":{"a@m":%s,"b@m":%s}}' "$(entry "$C/m/p/afile")" "$(entry "$C/m/gone/1")" > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"a@m unknown (installPath is not a directory)"* && "$out" != *"b@m"* && "$out" == *"1 absent (directory marketplace loads from source)"* ]] && ok "one absent, one broken: warn names only the broken one" || bad "absent+broken" "$out"
# 2d an absent cache under a NON-directory marketplace is skipped, not counted absent
world w2d "{\"p@m\":$(entry "$TMP/w2d/home/plugins/cache/m/p/1.0.0")}" '{"source":"git","url":"https://example.invalid/r.git"}'; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* && "$out" == *"1 skipped (not a directory marketplace)"* && "$out" != *absent* ]] && ok "git marketplace, absent cache: skipped, not counted absent" || bad "git absent" "$out"
# 2e a symlinked path component still warns
world w2e '{}'; mkdir -p "$C/m/real/1"; ln -s real "$C/m/lnk"
printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$C/m/lnk/1")" > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@m unknown (installPath contains a symlink)"* ]] && ok "symlink component still warns" || bad "symlink warn" "$out"

# 3 unreadable -> warn (not when root)
world w3 "{\"p@m\":$(entry "$TMP/w3/home/plugins/cache/m/p/1.0.0")}"; mkdir -p "$C/m/p/1.0.0"; chmod 000 "$C/m/p/1.0.0"; out=$(run); chmod 755 "$C/m/p/1.0.0"
if [ "$(id -u)" = 0 ]; then echo "SKIP (root): unreadable-directory case not exercised"; else
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"cache unreadable"* ]] && ok "unreadable: warn" || bad "unreadable" "$out"; fi

# 4 positively non-directory marketplace -> skipped, counted; unresolved marketplace -> unknown, never skipped
world w4 "{\"p@m\":$(entry "$TMP/w4/home/plugins/cache/m/p/1.0.0")}" '{"source":"github","repo":"o/r"}'; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* && "$out" == *"1 skipped"* ]] && ok "github marketplace: skipped and counted" || bad "github skipped" "$out"
world w4b "{\"p@nope\":$(entry "$TMP/w4b/home/plugins/cache/m/p/1.0.0")}"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@nope unknown (marketplace nope not resolved)"* && "$out" != *skipped* ]] && ok "unresolved marketplace: unknown, not skipped" || bad "unresolved" "$out"
world w4c "{\"p@m\":$(entry "$TMP/x")}" '"junk"'; out=$(run)
[[ "$out" == *"p@m unknown (marketplace m not resolved)"* ]] && ok "source that is not an object: unknown" || bad "junk source" "$out"

# 5 malformed json: no crash
world w5 '{}'; echo '{not json' > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *unknown* && "$out" == *"rc=0"* && "$out" != *Traceback* ]] && ok "malformed installed json: unknown, no crash" || bad "malformed installed" "$out"
world w5b "{\"p@m\":$(entry "$TMP/w5b/home/plugins/cache/m/p/1.0.0")}"; echo '[[[' > "$H/plugins/known_marketplaces.json"; out=$(run)
[[ "$out" == *"p@m unknown (marketplace m not resolved)"* && "$out" == *"rc=0"* && "$out" != *Traceback* ]] && ok "malformed marketplaces file: unknown, no crash" || bad "malformed marketplaces" "$out"

# 6 spaces in paths
world w6 '{}'; mkdir -p "$C/m/the plugin/1.0.0"; printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$C/m/the plugin/1.0.0")" > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* ]] && ok "spaces in paths: ok" || bad "spaces" "$out"

# 7 installPath escapes: outside the cache dir, .. traversal, relative, the cache root itself, a plain file
world w7 '{}'; mkdir -p "$C/m/p" "$TMP/w7/outside"; : > "$C/m/p/afile"
for case in "$TMP/w7/outside" "$C/../../outside" "$C/m/../../../outside" "relative/path" "$C" "$C/m/p/afile"; do
  printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$case")" > "$PJ"; out=$(run)
  [[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@m unknown ("* ]] && ok "installPath refused: $(basename "$case")" || bad "installPath escape: $case" "$out"
done

# 8 symlinks: a component, the last component, an escape out of the cache
world w8 '{}'; mkdir -p "$C/m/real/1.0.0" "$TMP/w8/outside"; ln -s real "$C/m/linkdir"; ln -s "$TMP/w8/outside" "$C/m/escape"; ln -s real/1.0.0 "$C/m/lastlink"
for case in "$C/m/linkdir/1.0.0" "$C/m/escape" "$C/m/lastlink"; do
  printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$case")" > "$PJ"; out=$(run)
  [[ "$out" == *"p@m unknown (installPath contains a symlink)"* ]] && ok "symlink refused: $(basename "$case")" || bad "symlink: $case" "$out"
done

# 9 every entry of every scope: the second is missing, the first is fine
world w9 '{}'; mkdir -p "$C/m/p/1"; : > "$C/m/p/2"
printf '{"version":2,"plugins":{"p@m":[{"scope":"user","installPath":"%s","version":"1"},{"scope":"project","installPath":"%s","version":"2"}]}}' "$C/m/p/1" "$C/m/p/2" > "$PJ"; out=$(run)
[[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"p@m#2 unknown (installPath is not a directory)"* && "$out" == *"1 present, unused (source loads)"* ]] && ok "two scopes, second broken: warn names entry 2" || bad "two scopes" "$out"
printf '{"version":2,"plugins":{"p@m":[{"scope":"user","installPath":"%s"},"junk"]}}' "$C/m/p/1" > "$PJ"; out=$(run)
[[ "$out" == *"p@m#2 unknown (entry is not an object)"* ]] && ok "a non-object entry: unknown" || bad "junk entry" "$out"

# 10 settings.json extraKnownMarketplaces is read when known_marketplaces.json lacks the name
world w10 '{}'; mkdir -p "$C/m/p/1"; printf '{"version":2,"plugins":{"p@zz":%s}}' "$(entry "$C/m/p/1")" > "$PJ"
printf '{"extraKnownMarketplaces":{"zz":{"source":{"source":"directory","path":"/x"}}}}' > "$H/settings.json"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok"* && "$out" == *"1 present, unused (source loads)"* ]] && ok "settings.json marketplace read" || bad "settings marketplace" "$out"

# 11 hostile names: control characters in key, version and path stay one escaped line
world w11 '{}'; mkdir -p "$C/m/p"
python3 - "$PJ" "$C" <<'PY'
import json, sys
pj, c = sys.argv[1:]
bad = "p\nCHECK fake ok \x1b[31m\r\t\x7f\u0085@m"
json.dump({"version": 2, "plugins": {
  bad: [{"installPath": "gone\nCHECK plugin-cache ok\x1b[2J", "version": "1\n2\x1b"}],
  "q@m": [{"installPath": "nothere", "version": "v\r\n"}]}}, open(pj, "w"))
PY
out=$(run); line=$(printf '%s\n' "$out" | grep -a '^CHECK' | head -1)
n=$(printf '%s\n' "$out" | grep -ac '^CHECK'); lf=$(wc -l < "$DREAMTEAM_CHECKS_DIR/plugin-cache.line")
[ "$n" = 1 ] && [ "$lf" -le 1 ] && ok "hostile names: one CHECK line" || bad "hostile names one line" "n=$n lf=$lf $out"
printf '%s' "$out" | LC_ALL=C grep -qP '[\x00-\x08\x0b-\x1f\x7f]' && bad "hostile names: raw control byte in output" || ok "hostile names: no raw control byte (only the line's own newline)"
[[ "$line" == *'\x1b'* && "$line" == *'\x0a'* && "$line" == *'\x0d'* ]] && ok "hostile names: ESC, LF, CR escaped as text" || bad "hostile escapes" "$line"
[[ "$line" == *"CHECK plugin-cache"*"warn"* ]] && ok "hostile names: still warn" || bad "hostile status" "$line"
python3 - "$PJ" <<'PY'
import json, sys
json.dump({"version": 2, "plugins": {"a\ud800b@m": [{"installPath": "/x\udfff", "version": 1}]}}, open(sys.argv[1], "w"), ensure_ascii=True)
PY
out=$(run); [[ "$out" == *"rc=0"* && "$out" != *Traceback* && "$out" == *"CHECK plugin-cache warn"* ]] && ok "lone surrogate in json: no crash" || bad "surrogate" "$out"

# 12 read-only: the cache tree (names, types, modes, link targets) is identical after a run
world w12 '{}'; mkdir -p "$C/m/p/1/sub"; echo x > "$C/m/p/1/sub/f"; ln -s sub "$C/m/p/1/l"; chmod 750 "$C/m/p/1/sub"
printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$C/m/p/1")" > "$PJ"; b=$(tree_hash "$H"); out=$(run); a=$(tree_hash "$H")
[ "$b" = "$a" ] && ok "claude home untouched (types, modes, link targets)" || bad "home touched"

# 12b the same snapshot catches a truncated file (positive control for the instrument)
b=$(tree_hash "$H"); : > "$C/m/p/1/sub/f"; a=$(tree_hash "$H"); [ "$b" != "$a" ] && ok "snapshot sees a truncated file (instrument control)" || bad "snapshot blind to truncation"

# 12c a lone surrogate INSIDE the cache prefix: one CHECK line, no traceback, stderr merged
world w12c '{}'; mkdir -p "$C/m"
python3 - "$PJ" "$C" <<'PY'
import json, sys
pj, c = sys.argv[1:]
json.dump({"version": 2, "plugins": {"p@m": [{"installPath": c + "/m/\ud800", "version": "1"}]}}, open(pj, "w"))
PY
out=$(run); n=$(printf '%s\n' "$out" | grep -ac '^CHECK')
[ "$n" = 1 ] && [[ "$out" != *Traceback* && "$out" == *"rc=0"* && "$out" == *"cannot be encoded"* ]] && ok "surrogate inside the cache prefix: unknown, one line, no traceback" || bad "surrogate in cache prefix" "$out"

# 13 no git at all: a git on PATH that records any call, and a source repo with hostile config; neither fires
world w13 '{}'; mkdir -p "$C/m/p/1" "$TMP/w13/bin" "$TMP/w13/repo"; SENT="$TMP/w13/sentinel"
printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$SENT" > "$TMP/w13/bin/git"; chmod +x "$TMP/w13/bin/git"
git init -q "$TMP/w13/repo" 2>/dev/null; printf '[core]\n\tsshCommand = touch %s\n\tfsmonitor = touch %s\n[remote "origin"]\n\turl = ext::touch %s\n\tpromisor = true\n' "$SENT" "$SENT" "$SENT" >> "$TMP/w13/repo/.git/config"
printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$C/m/p/1")" > "$PJ"
printf '{"m":{"source":{"source":"directory","path":"%s"}}}' "$TMP/w13/repo" > "$H/plugins/known_marketplaces.json"
rb=$(tree_hash "$TMP/w13/repo"); out=$(PATH="$TMP/w13/bin:$PATH" run); ra=$(tree_hash "$TMP/w13/repo")
[ "$rb" = "$ra" ] && ok "hostile source repo fixture untouched (contents, sizes, modes)" || bad "source repo touched"
[[ "$out" == *"CHECK plugin-cache ok"* ]] && ok "hostile source repo: still just presence" || bad "hostile repo run" "$out"
[ ! -e "$SENT" ] && ok "hostile git config and a git on PATH: sentinel never created" || bad "sentinel created"
! grep -vE '^\s*#' "$S" | grep -qE 'git |subprocess|os\.system|popen' && ok "the script's code calls no git and spawns nothing" || bad "script calls git or spawns"

# 15 the claude home's own path: plugins/cache, plugins or the home itself a symlink to an outside dir holding m/p/1 -> unknown
for which in cache plugins home; do
  W="$TMP/w15$which"; mkdir -p "$W/outside/m/p/1" "$W/real"
  case $which in
    cache)   H="$W/home"; mkdir -p "$H/plugins"; ln -s "$W/outside" "$H/plugins/cache"; ip="$H/plugins/cache/m/p/1" ;;
    plugins) H="$W/home"; mkdir -p "$H"; mkdir -p "$W/outside/cache/m/p/1"; ln -s "$W/outside" "$H/plugins"; ip="$H/plugins/cache/m/p/1" ;;
    home)    mkdir -p "$W/real/plugins/cache/m/p/1"; ln -s "$W/real" "$W/home"; H="$W/home"; ip="$H/plugins/cache/m/p/1" ;;
  esac
  PJ="$W/installed.json"; printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$ip")" > "$PJ"
  if [ "$which" = home ]; then printf '{"m":{"source":{"source":"directory","path":"/x"}}}' > "$W/real/plugins/known_marketplaces.json"
  else mkdir -p "$W/outside"; printf '{"m":{"source":{"source":"directory","path":"/x"}}}' > "$W/outside/known_marketplaces.json"; [ "$which" = cache ] && printf '{"m":{"source":{"source":"directory","path":"/x"}}}' > "$H/plugins/known_marketplaces.json"; fi
  out=$(run)
  [[ "$out" == *"CHECK plugin-cache warn"* && "$out" == *"is a symlink"* ]] && ok "symlinked $which dir: unknown" || bad "symlinked $which" "$out"
done

# 16 truncation: at most 100 characters including the marker; U+2028/2029/bidi stay on one line
world w16 '{}'; python3 - "$PJ" "$C" <<'PY'
import json, sys
pj, c = sys.argv[1:]
json.dump({"version": 2, "plugins": {"a" * 200 + "@m": [{"installPath": "none", "version": "1"}],
  "u v w‮⁦x‏@m": [{"installPath": "none2", "version": "1"}]}}, open(pj, "w"))
PY
out=$(run)
[[ "$out" == *"$(printf 'a%.0s' $(seq 97))..."* && "$out" != *"$(printf 'a%.0s' $(seq 98))"* ]] && ok "200-char value cut to 97 + marker = 100" || bad "truncation length" "$out"
python3 - "$DREAMTEAM_CHECKS_DIR/plugin-cache.line" <<'PY' && ok "U+2028/2029/bidi: one line, escaped as text" || bad "unicode line breaks"
import sys
raw = open(sys.argv[1], "rb").read()
txt = raw.decode("utf-8")
assert not any(c in txt for c in "\u2028\u2029\u202e\u2066\u200f\u0085"), txt
assert len(txt.rstrip("\n").splitlines()) == 1 and "\\xe2\\x80\\xa8" in txt and "\\xe2\\x80\\xae" in txt, txt
PY

# 17 deeply nested json (RecursionError) in each of the three files: unknown, one CHECK line, no traceback, stderr merged
deep=$(python3 -c 'print("["*100000+"]"*100000)')
world w17a "{\"p@m\":$(entry "$TMP/w17a/home/plugins/cache/m/p/1")}"; printf '%s' "$deep" > "$PJ"; out=$(run)
[[ "$out" == *"installed_plugins.json unknown (RecursionError)"* && "$out" != *Traceback* && "$(printf '%s\n' "$out" | grep -ac '^CHECK')" = 1 ]] && ok "deep registry json: unknown, one line, no traceback" || bad "deep registry" "$out"
world w17b "{\"p@m\":$(entry "$TMP/w17b/home/plugins/cache/m/p/1")}"; printf '%s' "$deep" > "$H/plugins/known_marketplaces.json"; out=$(run)
[[ "$out" == *"p@m unknown (marketplace m not resolved)"* && "$out" != *Traceback* && "$(printf '%s\n' "$out" | grep -ac '^CHECK')" = 1 ]] && ok "deep marketplaces json: unknown, one line, no traceback" || bad "deep marketplaces" "$out"
world w17c "{\"p@zz\":$(entry "$TMP/w17c/home/plugins/cache/m/p/1")}"; printf '%s' "$deep" > "$H/settings.json"; out=$(run)
[[ "$out" == *"p@zz unknown (marketplace zz not resolved)"* && "$out" != *Traceback* && "$(printf '%s\n' "$out" | grep -ac '^CHECK')" = 1 ]] && ok "deep settings json: unknown, one line, no traceback" || bad "deep settings" "$out"

# 18 ancestors missing: valid registry and marketplace config but NO plugins/cache dir, and no plugins dir -> warn, cache missing
W="$TMP/w18a"; H="$W/home"; mkdir -p "$H/plugins"; PJ="$W/installed.json"
printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$H/plugins/cache/m/p/1")" > "$PJ"
printf '{"m":{"source":{"source":"directory","path":"/x"}}}' > "$H/plugins/known_marketplaces.json"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok · 1 absent (directory"* && "$out" != *missing* ]] && ok "no plugins/cache dir: ok, absent" || bad "no cache dir" "$out"
W="$TMP/w18b"; H="$W/home"; mkdir -p "$H"; PJ="$W/installed.json"
printf '{"version":2,"plugins":{"p@m":%s}}' "$(entry "$H/plugins/cache/m/p/1")" > "$PJ"
printf '{"extraKnownMarketplaces":{"m":{"source":{"source":"directory","path":"/x"}}}}' > "$H/settings.json"; out=$(run)
[[ "$out" == *"CHECK plugin-cache ok · 1 absent (directory"* && "$out" != *missing* ]] && ok "no plugins dir: ok, absent" || bad "no plugins dir" "$out"

# 19 docs/CHECKS.md has the row, worded as presence and readability only (no freshness or integrity claim), naming the
# shipped timer and its 10-minute cadence; the unit pair ships and the timer starts that service
row_ok() { # stdin: the row; 0 when it names the timer, "every 10 min", presence and readability, and no stale wording
  local r; r=$(cat)
  [[ "$r" == *"dreamteam-plugin-cache.timer"* && "$r" == *"every 10 min"* && "$r" == *"readable"* ]] || return 1
  [[ "$r" != *"follow-up PR"* && "$r" != *"none yet"* && "$r" == *"absent"* && "$r" == *"unused (source loads)"* ]] || return 1
  return 0
}
row=$(grep '^| plugin-cache | ' "$ROOT/docs/CHECKS.md")
if [ -n "$row" ] && printf '%s' "$row" | row_ok; then ok "docs/CHECKS.md row: presence only, names the timer, every 10 min"; else bad "CHECKS.md row"; fi
if printf '%s' "${row//dreamteam-plugin-cache.timer/}" | row_ok; then bad "control: a row without the timer name must fail"; else ok "control: a row without the timer name fails"; fi
if printf '%s timer: follow-up PR' "$row" | row_ok; then bad "control: the old follow-up wording must fail"; else ok "control: the old follow-up wording fails"; fi
U="$ROOT/systemd/dreamteam-plugin-cache"
if [ -s "$U.timer" ] && [ -s "$U.service" ]; then ok "the unit pair ships"; else bad "the unit pair is missing"; fi
# a timer with no Unit= starts the service of its own name; an explicit Unit= must name this one
if grep -qx 'WantedBy=timers.target' "$U.timer" && { ! grep -q '^Unit=' "$U.timer" || grep -qx 'Unit=dreamteam-plugin-cache.service' "$U.timer"; }; then ok "the timer starts dreamteam-plugin-cache.service"; else bad "timer does not point at the service"; fi

if printf '%s' "${row//absent/}" | row_ok; then bad "control: a row that does not say absent must fail"; else ok "control: a row without the absent wording fails"; fi
if printf '%s' "${row//unused (source loads)/}" | row_ok; then bad "control: a row without unused must fail"; else ok "control: a row without the unused wording fails"; fi

# 14 one line published; usage error
n=$(grep -c . "$DREAMTEAM_CHECKS_DIR/plugin-cache.line" 2>/dev/null); [ "$n" = 1 ] && ok "one line published" || bad "one line published" "$n"
bash "$S" extra >/dev/null 2>&1; [ $? -eq 22 ] && ok "usage error 22" || bad "usage error 22"

[ ! -s "$TMP/snapdiffs" ] && ok "no run changed the registry, the marketplace/settings json or anything beside them" || bad "a run changed its inputs" "$(cat "$TMP/snapdiffs")"

echo "plugin-cache-check: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
