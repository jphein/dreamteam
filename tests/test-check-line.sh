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

# 6. the JSON sidecar (dreamteam#199, schema 1): CHECK_LINE_JSON=1 ALSO writes <name>.json; the line is untouched
J="$TMP/checks/demo-check.json"; L="$TMP/checks/demo-check.line"
rm -rf "$TMP/checks"; printf 'ahead\t/p/one\t3\t100\nno-remote\t/p/t w o\t1\t200\n' > "$TMP/items.tsv"
want=$(check_line demo-check warn "2 things" "list: x"); [ ! -e "$J" ] && ok "json is opt-in: no switch, no sidecar" || bad "a sidecar without the switch"
out=$(CHECK_LINE_JSON=0 CHECK_LINE_ITEMS="$TMP/items.tsv" check_line demo-check warn "2 things" "list: x"); [ "$out" = "$want" ] && [ ! -e "$J" ] && ok "json switch 0 is off" || bad "switch 0 wrote a sidecar"
out=$(CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$TMP/items.tsv" check_line demo-check warn "2 things" "list: x" 2>"$TMP/err"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$want" ] && [ "$(cat "$L")" = "$want" ] && [ ! -s "$TMP/err" ] \
  && ok "json on: stdout, the .line file and the rc are unchanged" || bad "json on changed the line: rc=$rc '$out'"
jq -e --arg l "$want" '.schema == 1 and .name == "demo-check" and .status == "warn" and .fact == "2 things" and .next == "list: x" and .line == $l
   and (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
   and .items == [["ahead","/p/one","3","100"],["no-remote","/p/t w o","1","200"]] and (keys | length) == 8' "$J" >/dev/null \
  && [ "$(wc -l < "$J")" = 1 ] && ok "sidecar: one object, schema 1, the line's own parts, a UTC ts, the rows as arrays" || bad "sidecar: $(cat "$J" 2>&1)"
now=$(date -u +%s); ts=$(date -u -d "$(jq -r .ts "$J")" +%s); [ $((now - ts)) -ge 0 ] && [ $((now - ts)) -le 120 ] && ok "sidecar ts is the current UTC time" || bad "ts off by $((now - ts)) s"
[ "$(ls -A "$TMP/checks" | sort | tr '\n' ' ')" = "demo-check.json demo-check.line " ] && ok "sidecar: no temp file left" || bad "left: $(ls -A "$TMP/checks")"
CHECK_LINE_JSON=1 check_line demo-check ok f n >/dev/null; jq -e '.items == []' "$J" >/dev/null && ok "sidecar: no items file is an empty list" || bad "no items: $(cat "$J")"
ln -s "$TMP/items.tsv" "$TMP/items.link"
for it in "$TMP/absent.tsv" "$TMP/items.link" "$TMP"; do
  CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$it" check_line demo-check ok f n >/dev/null
  jq -e '.items == []' "$J" >/dev/null && ok "sidecar: items from ${it##*/} (absent, symlink or directory) are an empty list" || bad "items $it: $(cat "$J")"
done
#    one source of values: the sidecar's fact and next are the SANITIZED ones the line carries
out=$(CHECK_LINE_JSON=1 check_line demo-check ok $'say "hi" \\ a·b\nnext' 'n "q"')
jq -e --arg l "$out" '.fact == "say \"hi\" \\ a,b next" and .next == "n \"q\"" and .line == $l and ("CHECK " + .name + " " + .status + " · " + .fact + " · " + .next) == .line' "$J" >/dev/null \
  && ok "sidecar: quotes and backslashes survive; its parts rebuild its line, which is the published line" || bad "one source: $(cat "$J")"
CHECK_LINE_JSON=1 check_line demo-check maybe x y >/dev/null; jq -e '.status == "fail" and (.fact | startswith("unknown status"))' "$J" >/dev/null && ok "sidecar: an unknown status is fail, as in the line" || bad "status: $(cat "$J")"
#    bytes that are not UTF-8 (in the fact, the next and a row) never reach the sidecar raw; the line still publishes
printf 'ahead\t/p/caf\xe9\t1\t5\n' > "$TMP/bad.tsv"
out=$(CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$TMP/bad.tsv" check_line demo-check warn $'na\xefve \xff fact' $'own\xe9r'); rc=$?
[ "$rc" = 0 ] && iconv -f UTF-8 -t UTF-8 "$J" >/dev/null 2>&1 && jq -e '.status == "warn" and (.fact | test("^na.ve . fact$")) and (.items | length) == 1 and (.items[0][1] | startswith("/p/caf"))' "$J" >/dev/null \
  && ! LC_ALL=C grep -q $'\xef\x76\\|\xff\\|\xe9\x72\\|\xe9\x09' "$J" && ok "non-UTF-8 bytes: the sidecar is valid UTF-8 JSON, the raw bytes are not in it, rc 0" || bad "non-UTF-8: rc=$rc $(cat "$J" 2>&1 | od -c | head -3)"
[ "$(cat "$L")" = "$out" ] && case "$out" in "CHECK demo-check warn · "*) true ;; *) false ;; esac && ok "non-UTF-8 bytes: the text line is still published" || bad "non-UTF-8 line: '$out'"
#    a sidecar that cannot be written never costs the line: no jq, a jq that fails, a jq that prints no object, a directory in the way
mkdir -p "$TMP/nojq"; REAL_PATH=$PATH
for case in nojq failing broken; do
  rm -f "$TMP/nojq/jq"
  case "$case" in failing) printf '#!/bin/sh\nexit 5\n' > "$TMP/nojq/jq" ;; broken) printf '#!/bin/sh\necho "[1,2"\n' > "$TMP/nojq/jq" ;; esac
  [ -e "$TMP/nojq/jq" ] && chmod +x "$TMP/nojq/jq"
  rm -rf "$TMP/checks"; CHECK_LINE_JSON=1 check_line demo-check ok old n >/dev/null     # an older sidecar is there
  for b in date mktemp mv rm mkdir cat chmod; do ln -sf "$(command -v "$b")" "$TMP/nojq/$b"; done
  out=$(PATH="$TMP/nojq" CHECK_LINE_JSON=1 check_line demo-check ok "7 things" n 2>"$TMP/err"); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "CHECK demo-check ok · 7 things, json sidecar not written · n" ] && [ "$(cat "$L")" = "$out" ] && [ ! -e "$J" ] && grep -q "could not be written" "$TMP/err" \
    && ok "sidecar failure ($case): the line is published with its own status and the fact says so, the old sidecar is gone, rc 0" || bad "sidecar failure ($case): rc=$rc '$out' sidecar=$(ls "$J" 2>&1)"
done
PATH=$REAL_PATH
rm -rf "$TMP/checks"; mkdir -p "$J"
out=$(CHECK_LINE_JSON=1 check_line demo-check warn w n 2>/dev/null); rc=$?
[ "$rc" = 0 ] && [ "$out" = "CHECK demo-check warn · w, json sidecar not written · n" ] && [ -d "$J" ] && [ -z "$(ls -A "$J")" ] && [ "$(ls -A "$TMP/checks" | sort | tr '\n' ' ')" = "demo-check.json demo-check.line " ] \
  && ok "a directory at the sidecar's path: refused, nothing written into it, no temp left, the line published" || bad "dir at sidecar: rc=$rc '$out' $(ls -A "$TMP/checks")"
#    a symlink at the sidecar's path is replaced, never followed
rm -rf "$TMP/checks"; mkdir -p "$TMP/checks"; echo SENTINEL > "$TMP/sentinel3"; ln -s "$TMP/sentinel3" "$J"
CHECK_LINE_JSON=1 check_line demo-check ok f n >/dev/null
[ "$(cat "$TMP/sentinel3")" = SENTINEL ] && [ -f "$J" ] && [ ! -L "$J" ] && ok "a symlink at the sidecar's path is replaced, never followed" || bad "sidecar symlink followed"
#    a refused name writes no sidecar; a line that cannot be published still returns 1
rm -rf "$TMP/checks"; CHECK_LINE_JSON=1 check_line "Bad Name" ok f n >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ -z "$(ls -A "$TMP/checks" 2>/dev/null)" ] && ok "a refused name: rc 1, no sidecar" || bad "refused name wrote: $(ls -A "$TMP/checks" 2>&1)"
rm -rf "$TMP/checks"; mkdir -p "$L"; CHECK_LINE_JSON=1 check_line demo-check ok f n >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "json on and the line cannot be published: rc 1 as without the switch" || bad "unpublishable line rc=$rc"
#    round 3: the mode is 0640 (mktemp's 0600 would be kept by the rename)
rm -rf "$TMP/checks"; CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$TMP/items.tsv" check_line demo-check warn "2 things" "list: x" >/dev/null
[ "$(stat -c %a "$J")" = 640 ] && ok "the sidecar's mode is 0640" || bad "sidecar mode $(stat -c %a "$J")"
jq -e 'has("items_lossy") or has("items_raw_b64") | not' "$J" >/dev/null && ok "rows that are UTF-8: no lossy flag, no raw field" || bad "valid rows flagged: $(cat "$J")"
#    two DIFFERENT rows that differ only in a byte that is not UTF-8 read alike in items; the raw field tells them apart
printf 'dir/a\351b\tx\ndir/a\352b\tx\n' > "$TMP/bad.tsv"
CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$TMP/bad.tsv" check_line demo-check warn "2 things" "list: x" >/dev/null; rc=$?
[ "$rc" = 0 ] && jq -e '.items_lossy == true and (.items | length == 2) and .items[0] == .items[1]' "$J" >/dev/null && jq -r .items_raw_b64 "$J" | base64 -d | cmp -s - "$TMP/bad.tsv" \
  && ok "rows with bytes that are not UTF-8: items_lossy is true and items_raw_b64 decodes to the rows' exact bytes (the two rows differ there)" || bad "lossy rows: rc=$rc $(cat "$J")"
#    no freshness rule (round 3): a later run WITHOUT the switch that prints the same line leaves the older sidecar,
#    and nothing in the line tells them apart: pinned as the documented limit, not offered as a rule
rm -rf "$TMP/checks"; CHECK_LINE_JSON=1 check_line demo-check ok same n >/dev/null; before=$(cat "$J"); check_line demo-check ok same n >/dev/null
[ "$(cat "$J")" = "$before" ] && [ "$(jq -r .line "$J")" = "$(cat "$L")" ] && grep -q "No freshness rule" "$ROOT/docs/CHECKS.md" && ! grep -q "Reader's rule" "$ROOT/docs/CHECKS.md" \
  && ok "known limit: a same-text run without the switch leaves the older sidecar; the docs state no freshness rule" || bad "freshness limit not as documented"
# stdout is the line byte for byte, whatever the shell's echo does: under xpg_echo, echo decodes \x1b and \x0a that a
# caller escaped on purpose (dreamteam#640 r2); both the published and the refused paths print with printf
out=$(shopt -s xpg_echo; check_line demo-check ok 'a\x1bb \x0a c' n); [ "$out" = "$(cat "$L")" ] && [[ "$out" == *'a\x1bb \x0a c'* ]] \
  && ok "under xpg_echo stdout keeps a fact's \\x escapes, equal to the published line" || bad "xpg_echo decoded stdout: $(printf '%q' "$out")"
out=$(shopt -s xpg_echo; check_line BAD ok 'a\x1bb' n 2>/dev/null); [[ "$out" == *'a\x1bb'* ]] && [[ "$out" != *$'\e'* ]] \
  && ok "under xpg_echo a refused name's stdout keeps the escapes too" || bad "xpg_echo decoded the refused line: $(printf '%q' "$out")"

echo "─────────────────────────────────────────"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ]
