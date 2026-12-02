#!/usr/bin/env bash
# dreamteam tests — scripts/lib/check-line.sh, the one CHECK line every dreamteam timer writes (docs/CHECKS.md).
#
# The line is read by the Watch (plan checks.py): its LINE regex takes the fact as everything up to the FIRST " · ",
# and its NAME regex decides whether a file is read at all. So the shape is checked here against the Watch's own
# regexes, read from the plan checkout when there is one (else the pinned copies below), as well as by eye.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/check-line.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks"
# shellcheck disable=SC1090
. "$LIB"

WATCH="$HOME/srv/plan.realm.watch/src/plan_realm_watch/checks.py"
watch_parse() {  # watch_parse <line>  → "name|status|fact|next" by the Watch's LINE regex, or "NOMATCH"
  python3 -I - "$1" "$WATCH" <<'PY'
import re, sys
line, src = sys.argv[1], sys.argv[2]
pat = r"CHECK (\S+) (ok|warn|fail) · (.*?) · (.*)"          # pinned copy of plan checks.py LINE (2026-11-17)
try:
    m = re.search(r'^LINE = re\.compile\(r"(.+)", re\.S\)$', open(src).read(), re.M)
    if m: pat = m.group(1)
except OSError:
    pass
m = re.fullmatch(pat, line.strip(), re.S)
print("|".join(m.groups()) if m else "NOMATCH")
PY
}
watch_name_ok() {  # the Watch's NAME regex
  python3 -I - "$1" "$WATCH" <<'PY'
import re, sys
name, src = sys.argv[1], sys.argv[2]
pat = r"[a-z0-9][a-z0-9-]{0,63}"                             # pinned copy of plan checks.py NAME (2026-11-17)
try:
    m = re.search(r'^NAME = re\.compile\(r"(.+)"\)$', open(src).read(), re.M)
    if m: pat = m.group(1)
except OSError:
    pass
print("yes" if re.fullmatch(pat, name) else "no")
PY
}

bash -n "$LIB" && ok "bash -n check-line.sh" || bad "bash -n"

# 1. shape: three segments the Watch parses back exactly, even when the fact holds " · " and newlines
out=$(check_line demo-check ok $'7 repos · open 3\nsecond line' "next 16:50, owner Sen"); rc=$?
[ "$rc" = 0 ] && [ "$(cat "$TMP/checks/demo-check.line")" = "$out" ] && ok "published, and stdout is the same line" || bad "publish: rc=$rc"
[ "$(watch_parse "$out")" = "demo-check|ok|7 repos, open 3 second line|next 16:50, owner Sen" ] \
  && ok "the Watch parses name|status|fact|next exactly (fact's ' · ' → ', ', newline → space)" || bad "watch parse: $(watch_parse "$out")"
[ "$(wc -l < "$TMP/checks/demo-check.line")" = 1 ] && ok "one line" || bad "line count"

for pair in "a · · b|a, , b" "a ·|a ," "· a|, a" "a·b|a,b"; do
  in=${pair%%|*}; want=${pair#*|}; out=$(check_line demo-check ok "$in" "next")
  [ "$(watch_parse "$out")" = "demo-check|ok|$want|next" ] && ok "fact '$in' → one segment '$want', next intact" || bad "edge '$in': $(watch_parse "$out")"
done

# 2. an unknown status is published as fail, never ok
out=$(check_line demo-check maybe "x" "y")
[[ "$out" == "CHECK demo-check fail · unknown status 'maybe': x · y" ]] && ok "unknown status → fail" || bad "status: $out"

# 3. names: what the Watch would not read is never published; what it reads always is
for nm in demo.dot demo_under Demo-upper -lead ../x 'a b' ''; do
  rm -rf "$TMP/checks"; check_line "$nm" ok f n >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] && [ -z "$(ls -A "$TMP/checks" 2>/dev/null)" ] && [ "$(watch_name_ok "$nm")" = no ] \
    && ok "name '$nm': the Watch would skip it, so nothing is published" || bad "name '$nm': rc=$rc files=$(ls -A "$TMP/checks" 2>/dev/null)"
done
for nm in issues-queue dreamteam-audit-katana nightly-guarded; do
  [ "$(watch_name_ok "$nm")" = yes ] && ok "name '$nm' is one the Watch reads" || bad "name '$nm' not Watch-readable"
done

# 4. check_name: plain on familiar, host-suffixed elsewhere
[ "$(DREAMTEAM_CHECK_HOST=familiar check_name dreamteam-briefing)" = dreamteam-briefing ] && ok "check_name on familiar: no suffix" || bad "check_name familiar"
[ "$(DREAMTEAM_CHECK_HOST=katana check_name dreamteam-briefing)" = dreamteam-briefing-katana ] && ok "check_name on katana: -katana" || bad "check_name katana"
[ "$(DREAMTEAM_CHECK_HOST=KATANA.lan check_name x)" = x-katanalan ] && [ "$(DREAMTEAM_CHECK_HOST=FAMILIAR check_name x)" = x ] \
  && ok "check_name lower-cases the host and keeps [a-z0-9-] only" || bad "check_name case: $(DREAMTEAM_CHECK_HOST=KATANA.lan check_name x)"

# 5. publication: a symlink at the destination is replaced, its target untouched; a directory there is refused
rm -rf "$TMP/checks"; mkdir -p "$TMP/checks"; echo SENTINEL > "$TMP/sentinel"; ln -s "$TMP/sentinel" "$TMP/checks/demo-check.line"
check_line demo-check ok f n >/dev/null
[ "$(cat "$TMP/sentinel")" = SENTINEL ] && [ -f "$TMP/checks/demo-check.line" ] && [ ! -L "$TMP/checks/demo-check.line" ] \
  && ok "symlink at the destination replaced, never followed" || bad "symlink followed"
rm -rf "$TMP/checks"; mkdir -p "$TMP/checks/demo-check.line"
check_line demo-check ok f n >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ -z "$(ls -A "$TMP/checks/demo-check.line")" ] && [ "$(ls -A "$TMP/checks")" = demo-check.line ] \
  && ok "directory at the destination refused (rc=$rc), nothing written into it, no temp left" || bad "dir dest: rc=$rc"
#    planted symlinks at predictable temp names are not followed
rm -rf "$TMP/checks"; mkdir -p "$TMP/checks"; echo SENTINEL > "$TMP/sentinel2"
for t in demo-check.line.tmp .demo-check.line.tmp; do ln -s "$TMP/sentinel2" "$TMP/checks/$t"; done
check_line demo-check ok f n >/dev/null
[ "$(cat "$TMP/sentinel2")" = SENTINEL ] && ok "predictable temp names not used" || bad "predictable temp followed"

# 6. JSON (dreamteam#199): CHECK_LINE_JSON=1 gives ONE object in place of the text line; the .line file is the same text
rm -rf "$TMP/checks"; printf 'ahead\t/p/one\t3\t100\nno-remote\t/p/t w o\t1\t200\n' > "$TMP/items.tsv"
want=$(check_line demo-check warn "2 things" "list: x")
out=$(CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$TMP/items.tsv" check_line demo-check warn "2 things" "list: x"); rc=$?
[ "$rc" = 0 ] && [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && printf '%s' "$out" | jq -e --arg l "$want" \
  '.check == "demo-check" and .status == "warn" and .fact == "2 things" and .next == "list: x" and .line == $l and .published == true
   and .items == [["ahead","/p/one","3","100"],["no-remote","/p/t w o","1","200"]] and (keys | length) == 7' >/dev/null \
  && ok "json: one object with the line's parts, the rows as arrays, published true" || bad "json object: rc=$rc '$out'"
[ "$(cat "$TMP/checks/demo-check.line")" = "$want" ] && ok "json: the published file is the same text line" || bad "json: published file differs"
case "$out" in CHECK*) bad "json: the text line was printed" ;; *) ok "json: the text line is not printed" ;; esac
out=$(CHECK_LINE_JSON=1 check_line demo-check ok f n)
printf '%s' "$out" | jq -e '.items == [] and .published == true' >/dev/null && ok "json: no items file is an empty list" || bad "json no items: '$out'"
ln -s "$TMP/items.tsv" "$TMP/items.link"
for it in "$TMP/absent.tsv" "$TMP/items.link" "$TMP"; do
  out=$(CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$it" check_line demo-check ok f n)
  printf '%s' "$out" | jq -e '.items == []' >/dev/null && ok "json: items from ${it##*/} (absent, symlink or directory) are an empty list" || bad "json items $it: '$out'"
done
out=$(CHECK_LINE_JSON=1 check_line demo-check ok $'say "hi" \\ a·b\nnext' 'n "q"'); printf '%s' "$out" | jq -e '.fact == "say \"hi\" \\ a,b next" and .next == "n \"q\""' >/dev/null \
  && ok "json: quotes and backslashes survive; the fact is the sanitized one" || bad "json escaping: '$out'"
out=$(CHECK_LINE_JSON=1 check_line demo-check maybe x y); printf '%s' "$out" | jq -e '.status == "fail"' >/dev/null && ok "json: an unknown status is fail" || bad "json status: '$out'"
#    not published: the object says so (a refused name; a directory at the destination)
out=$(CHECK_LINE_JSON=1 check_line "Bad Name" ok f n 2>/dev/null); rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | jq -e '.published == false' >/dev/null && ok "json: a refused name: rc 1, published false" || bad "json refused name: rc=$rc '$out'"
rm -rf "$TMP/checks"; mkdir -p "$TMP/checks/demo-check.line"
out=$(CHECK_LINE_JSON=1 check_line demo-check ok f n 2>/dev/null); rc=$?
[ "$rc" = 1 ] && printf '%s' "$out" | jq -e '.published == false' >/dev/null && ok "json: a line that could not be published: rc 1, published false" || bad "json unpublished: rc=$rc '$out'"
#    no jq, or a jq that fails: nothing printed, nothing published, rc 1
rm -rf "$TMP/checks" "$TMP/nojq"; mkdir -p "$TMP/nojq"
out=$(PATH="$TMP/nojq" CHECK_LINE_JSON=1 check_line demo-check ok f n 2>"$TMP/err"); rc=$?
[ "$rc" = 1 ] && [ -z "$out" ] && [ ! -e "$TMP/checks/demo-check.line" ] && grep -q "could not be built" "$TMP/err" \
  && ok "json without jq: rc 1, nothing printed, nothing published, a reason on stderr" || bad "json no jq: rc=$rc out='$out'"
printf '#!/bin/sh\necho "{broken"\nexit 0\n' > "$TMP/nojq/jq"; chmod +x "$TMP/nojq/jq"
out=$(PATH="$TMP/nojq" CHECK_LINE_JSON=1 check_line demo-check ok f n 2>/dev/null); rc=$?
[ "$rc" = 1 ] && [ -z "$out" ] && [ ! -e "$TMP/checks/demo-check.line" ] && ok "json with a jq that prints no object: rc 1, nothing printed, nothing published" || bad "json broken jq: rc=$rc out='$out'"
#    off by default, and "0" is off
out=$(CHECK_LINE_JSON=0 CHECK_LINE_ITEMS="$TMP/items.tsv" check_line demo-check ok f n); [ "$out" = "CHECK demo-check ok · f · n" ] && ok "json off: the text line" || bad "json off: '$out'"

echo "─────────────────────────────────────────"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ]
