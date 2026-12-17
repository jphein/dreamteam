#!/usr/bin/env bash
# scripts/friction-row.sh against a STUB gh (no network): the stub keeps ONE remote file in the fixture dir, answers
# the contents API's three calls (the blob sha, the raw content, the PUT) and refuses a PUT whose sha is stale with
# GitHub's 409, exactly as main does when another lane's row landed in between.
# Covers: the row's shape and stamp, pipes escaped, what is refused before any call (a line break, an empty cell, a line
# that is not a table row, a private address, an e-mail address), a row already on main (4), a row file, --dry-run,
# a missing final newline, the base kept byte for byte, the race (a foreign row lands between read and write: retried,
# BOTH rows there), a file that keeps changing (5, nothing of ours), a partial read (3, nothing sent), GitHub down or
# refusing (3), who is named in the commit message, arguments (22), and the scratch directory gone afterwards.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/friction-row.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-friction-row.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/run" "$T/home" "$T/fx"
REALGIT=$(command -v git); REALJQ=$(command -v jq)
# the stub: $FX/file is main's file. STUB_META=fail, STUB_RAW=trunc, STUB_PUT=500 break one call; $FX/race holds how
# many more times a FOREIGN row lands right after the content was read (so the next PUT is stale).
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
FX=${FX:?}; echo "$*" >> "$FX/calls"
sha() { git hash-object "$FX/file"; }
case " $* " in
  *" -X PUT "*)
    echo put >> "$FX/puts"
    [ "${STUB_PUT:-}" = 500 ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    prev=""; body=""; for a in "$@"; do [ "$prev" = --input ] && body=$a; prev=$a; done
    want=$(jq -r .sha "$body")
    if [ "$want" != "$(sha)" ]; then echo "gh: docs/TOOLING-FRICTION.md does not match $(sha) (HTTP 409)" >&2; exit 1; fi
    jq -r .content "$body" | base64 -d > "$FX/file.new" && mv "$FX/file.new" "$FX/file"
    jq -r .message "$body" > "$FX/message"; jq -r .branch "$body" > "$FX/branch"
    echo '{"commit":{"sha":"1234567890abcdef1234567890abcdef12345678"}}' ;;
  *"application/vnd.github.raw"*)
    [ "${STUB_RAW:-}" = fail ] && { echo "gh: Bad Gateway secret-looking-detail (HTTP 502)" >&2; exit 1; }
    if [ "${STUB_RAW:-}" = trunc ]; then head -c 10 "$FX/file"; else cat "$FX/file"; fi
    n=$(cat "$FX/race" 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then echo "| 2026-01-01 | another lane | a foreign row $n | open |" >> "$FX/file"; echo $((n-1)) > "$FX/race"; fi ;;
  *)
    [ "${STUB_META:-}" = fail ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    printf '{"sha":"%s","path":"docs/TOOLING-FRICTION.md"}\n' "$(sha)" ;;
esac
STUB
chmod +x "$T/bin/gh"
base() { printf '# Tooling friction ledger\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; rm -f "$T/fx/calls" "$T/fx/puts" "$T/fx/message" "$T/fx/race" "$T/fx/branch"; }
puts() { if [ -e "$T/fx/puts" ]; then grep -c put "$T/fx/puts"; else echo 0; fi; }
run() { env -i HOME="$T/home" PATH="$T/bin:$(dirname "$REALGIT"):$(dirname "$REALJQ"):/usr/bin:/bin" XDG_RUNTIME_DIR="$T/run" FX="$T/fx" \
          DREAMTEAM_FRICTION_NOW="2026-12-01 10:00 PST" DREAMTEAM_FRICTION_DATE=2026-12-16 DREAMTEAM_FRICTION_WHO="${WHO-example-lane}" ASK_WHO="${ASKWHO-}" \
          STUB_META="${STUB_META:-}" STUB_RAW="${STUB_RAW:-}" STUB_PUT="${STUB_PUT:-}" bash "$S" "$@" >"$T/out" 2>"$T/err"; }
ROW='| 2026-12-01 10:00 PST | the tool | it blocked a read | open |'

# 1. one row from three arguments
base; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = "$ROW" ] && ok "three arguments: one dated row is the file's last line" || bad "row: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
head -n 5 "$T/fx/file" | cmp -s - "$T/fx/base" && [ "$(wc -l < "$T/fx/file")" = 6 ] && ok "main's content is kept byte for byte, one line added" || bad "base changed: $(wc -l < "$T/fx/file") lines"
[ "$(puts)" = 1 ] && [ "$(cat "$T/fx/branch")" = main ] && ok "exactly one PUT, on main" || bad "puts=$(puts) branch=$(cat "$T/fx/branch" 2>/dev/null)"
[ "$(cat "$T/fx/message")" = "docs(friction): one row from example-lane (the tool)" ] && ok "the commit message names the lane and the tool" || bad "message: [$(cat "$T/fx/message")]"
grep -q 'as 1234567 ' "$T/out" && grep -q 'never append to the synced copy' "$T/out" && ok "the answer names the commit and says where rows never go" || bad "out: [$(cat "$T/out")]"
[ -z "$(ls -A "$T/run")" ] && ok "the scratch directory is gone afterwards" || bad "left in the runtime dir: $(ls -A "$T/run")"

# 2. cells
base; run "a | b" "x" "y"; [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | a \| b | x | y |' ] && ok "a pipe in a cell is escaped (the row stays four cells)" || bad "pipe: [$(tail -n 1 "$T/fx/file")]"
base; run "tool" $'two\nlines' "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'line break' "$T/err" && ok "a line break in a cell: refused (22) by name, nothing sent" || bad "newline: rc=$rc puts=$(puts)"
base; run "tool" "  " "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'empty cell' "$T/err" && ok "an empty cell: refused (22) by name, nothing sent" || bad "empty cell: rc=$rc puts=$(puts)"

# 3. what a public repository must not carry
base; run "tool" "ssh to 10.0.6.107 timed out" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'private network address' "$T/err" && ok "a private network address: refused (22), nothing sent" || bad "private ip: rc=$rc err=[$(cat "$T/err")]"
base; run "tool" "host 192.168.1.5 and 172.20.0.1" "open"; rc=$?; [ "$rc" = 22 ] && ok "192.168/16 and 172.16/12 are refused too" || bad "other private ranges: rc=$rc"
base; run "tool" "mail to someone@example.org bounced" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'e-mail address' "$T/err" && ok "an e-mail address: refused (22), nothing sent" || bad "email: rc=$rc"
base; run "tool" "mail to someone@a.b.example.org bounced" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'e-mail address' "$T/err" && ok "an e-mail address with a multi-label domain is refused too" || bad "multi-label email: rc=$rc"
base; run "OpenSSH_10.2 on a host" "version 10.2.3 answered, 8.8.8.8 too" "open"; rc=$?; [ "$rc" = 0 ] && ok "a version number and a public address are not private addresses (allowed)" || bad "false refusal: rc=$rc err=[$(cat "$T/err")]"

# 4. a row already on main
base; run "the tool" "it blocked a read" "open"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && [ "$(grep -cxF -- "$ROW" "$T/fx/file")" = 1 ] && ok "the same row again: refused (4), no second PUT, one copy on main" || bad "duplicate: rc=$rc puts=$(puts)"

# 5. a row file
base; printf '%s\n\n%s\n' '| 2026-12-01 | tool one | first | open |' '| 2026-12-01 | tool two | second | fixed |' > "$T/rows.md"
run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 2 "$T/fx/file" | head -1)" = '| 2026-12-01 | tool one | first | open |' ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | tool two | second | fixed |' ] && [ "$(wc -l < "$T/fx/file")" = 7 ] && ok "a row file: its rows in order, blank lines dropped" || bad "row file: rc=$rc $(tail -n 3 "$T/fx/file")"
[ "$(cat "$T/fx/message")" = "docs(friction): 2 rows from example-lane (from a row file)" ] && ok "…and the message counts them" || bad "message: [$(cat "$T/fx/message")]"
base; printf '%s\nnot a row\n' '| 2026-12-01 | tool | what | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'line 2' "$T/err" && ok "a line that is not a whole table row: refused (22) naming the line, nothing sent" || bad "bad row file: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | tool | only three cells |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?; [ "$rc" = 22 ] && ok "a row with fewer than four cells is refused" || bad "three cells: rc=$rc"
# the link's target is a VALID row file: only the symlink rule can refuse it
base; printf '%s\n' '| 2026-12-01 | tool | what | open |' > "$T/rows.md"; ln -s "$T/rows.md" "$T/link.md"; run --row-file "$T/link.md"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'not a regular file' "$T/err" && ok "a symlink to a valid row file: refused before any call" || bad "symlink row file: rc=$rc"

# 6. --dry-run
base; run --dry-run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -qxF -- "$ROW" "$T/out" && grep -q 'nothing sent' "$T/out" && ok "--dry-run: the row is shown, nothing is sent" || bad "dry run: rc=$rc puts=$(puts) out=[$(cat "$T/out")]"

# 7. a file with no final newline
base; printf '%s' "$(cat "$T/fx/base")" > "$T/fx/file"; run "the tool" "it blocked a read" "open"
[ "$(wc -l < "$T/fx/file")" = 6 ] && [ "$(tail -n 1 "$T/fx/file")" = "$ROW" ] && [ "$(sed -n 5p "$T/fx/file")" = '| 2026-11-30 | a tool | it misfired | fixed |' ] && ok "no final newline on main: the row still starts its own line" || bad "no trailing newline: $(tail -n 2 "$T/fx/file")"

# 8. the race: another lane's row lands between the read and the write
base; echo 1 > "$T/fx/race"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 2 ] && grep -qxF '| 2026-01-01 | another lane | a foreign row 1 | open |' "$T/fx/file" && [ "$(tail -n 1 "$T/fx/file")" = "$ROW" ] && ok "a foreign row landed in between: the stale write is refused, read again, BOTH rows on main" || bad "race: rc=$rc puts=$(puts) $(tail -n 2 "$T/fx/file")"
base; echo 9 > "$T/fx/race"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 5 ] && [ "$(puts)" = 3 ] && ! grep -qxF -- "$ROW" "$T/fx/file" && [ "$(grep -c 'a foreign row' "$T/fx/file")" = 3 ] && ok "main keeps changing: three tries, then 5; none of ours written, none of theirs lost" || bad "always racing: rc=$rc puts=$(puts)"

# 9. reads and writes that fail
base; STUB_RAW=trunc run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 3 ] && [ "$(puts)" = 0 ] && grep -q 'partial read' "$T/err" && ok "a content that does not hash to its blob sha (a partial read): 3, nothing sent" || bad "partial read: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; STUB_META=fail run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && grep -q '(HTTP 404)' "$T/err" && ! grep -q 'Not Found' "$T/err" && ok "GitHub refusing the read: 3, nothing sent, the HTTP status kept and nothing else of gh's text" || bad "meta fail: rc=$rc err=[$(cat "$T/err")]"
base; STUB_RAW=fail run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && grep -q '(HTTP 502)' "$T/err" && ! grep -q 'secret-looking' "$T/err" && ok "GitHub refusing the content read: 3, nothing sent, the HTTP status kept and nothing else" || bad "raw fail: rc=$rc err=[$(cat "$T/err")]"
# the rows go after the LAST TABLE ROW, not at the end of the file
base; printf '\nNotes below the table.\nA last line of prose.\n' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$ROW" ] && [ "$(tail -n 1 "$T/fx/file")" = "A last line of prose." ] && [ "$(wc -l < "$T/fx/file")" = 9 ] && { sed 6d "$T/fx/file" | cmp -s - "$T/fx/base"; } && ok "a ledger ending in prose: the row lands right after the last table row, the prose stays below, byte for byte" || bad "prose tail: rc=$rc $(cat -A "$T/fx/file" | tail -n 5)"
base; printf 'no table here\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && ok "a file with no table row: 3, nothing sent" || bad "no table: rc=$rc"
base; printf '|---|---|---|---|\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && ok "a file holding only a separator line: no table, 3, nothing sent" || bad "separator only: rc=$rc puts=$(puts)"
base; printf '# Ledger\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n\nProse.\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 5p "$T/fx/file")" = "$ROW" ] && [ "$(sed -n 4p "$T/fx/file")" = '|---|---|---|---|' ] && ok "a table with a header and separator but no row yet: the row lands below the separator" || bad "empty table: rc=$rc $(sed -n 3,6p "$T/fx/file")"
# an existing FIVE-cell row must not block a four-cell row whose own key differs (keys are compared equal, not by prefix)
base; printf '%s\n' '| 2026-11-29 | t | w | x | fixed |' >> "$T/fx/file"; printf '%s\n' '| 2026-11-29 | t | w | x |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "a longer existing row that merely starts with our key is not a duplicate" || bad "prefix dup: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# the same incident with ANOTHER fix text is still a duplicate; another incident of the same tool is not
base; run "the tool" "it blocked a read" "open"; run "the tool" "it blocked a read" "fixed in PR 1"; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && ! grep -q 'fixed in PR 1' "$T/fx/file" && ok "the same date, tool and incident with a different fix: refused (4), no second PUT" || bad "dup other fix: rc=$rc puts=$(puts)"
base; run "the tool" "it blocked a read" "open"; run "the tool" "it blocked a read twice" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 2 ] && ok "another incident of the same tool at the same time is not a duplicate" || bad "near dup: rc=$rc puts=$(puts)"
base; run "tool" "it reached 127.0.0.1 only" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ok "a loopback address is refused too" || bad "loopback: rc=$rc"
base; STUB_PUT=500 run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 3 ] && [ "$(puts)" = 1 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q '(HTTP 500)' "$T/err" && ! grep -q 'Server Error' "$T/err" && ok "a write refused for another reason: 3 at once (no retry), the HTTP status kept and nothing else of gh's text" || bad "put 500: rc=$rc puts=$(puts)"

# 10. who
base; WHO="" ASKWHO="ask-lane" run "the tool" "it blocked a read" "open"; [ "$(cat "$T/fx/message")" = "docs(friction): one row from ask-lane (the tool)" ] && ok "with no explicit name the lane is \$ASK_WHO" || bad "who: [$(cat "$T/fx/message" 2>/dev/null)]"
base; WHO='ev il$(x)|name' run "the tool" "it blocked a read" "open"; case "$(cat "$T/fx/message")" in "docs(friction): one row from evilxname (the tool)") ok "the name is reduced to plain characters" ;; *) bad "who sanitised: [$(cat "$T/fx/message")]" ;; esac

# 11. arguments
base; run; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "no arguments: 22, no call" || bad "no args: rc=$rc"
run "only" "two"; rc=$?; [ "$rc" = 22 ] && ok "two arguments: 22" || bad "two args: rc=$rc"
run --frobnicate a b c; rc=$?; [ "$rc" = 22 ] && ok "an unknown option: 22" || bad "unknown option: rc=$rc"
run --row-file; rc=$?; [ "$rc" = 22 ] && ok "--row-file with no file: 22" || bad "row-file no arg: rc=$rc"
[ ! -e "$T/fx/calls" ] && ok "none of the refused argument shapes reached GitHub" || bad "calls made: $(cat "$T/fx/calls")"

# 12. --close: an open row becomes a closed one, with the commit that fixed it
OPEN='| 2026-11-15 | Sen | steward misread a result | fix: match by number | open |'
cbase() { base; printf '%s\n' '| 2026-11-16 | money | another incident | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/cbase"; rm -f "$T/fx/puts" "$T/fx/calls"; }
cbase; run --close "another incident" --evidence a291eab; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-11-16 | money | another incident | Closed 2026-12-16 (a291eab, example-lane). Was: open |' ] && ok "close by text: the fix cell names date, sha, lane and keeps the old text" || bad "close text: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=$(cat "$T/err")"
[ "$(puts)" = 1 ] && head -n 5 "$T/fx/file" | cmp -s - <(head -n 5 "$T/fx/cbase") && [ "$(wc -l < "$T/fx/file")" = "$(wc -l < "$T/fx/cbase")" ] && ok "one PUT, every other line kept, same line count" || bad "close shape: puts=$(puts)"
[ "$(cat "$T/fx/message")" = "docs(friction): close line 6 (a291eab) from example-lane" ] && ok "the commit message names the line, sha and lane" || bad "close message: [$(cat "$T/fx/message")]"
cbase; run --close 6 --evidence a291eab1234; rc=$?
[ "$rc" = 0 ] && grep -q 'Closed 2026-12-16 (a291eab1234' "$T/fx/file" && ok "close by line number" || bad "close number: rc=$rc"
cbase; run --close "No such incident" --evidence a291eab; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'no table row matches' "$T/err" && ok "no match: 22, nothing sent" || bad "no match: rc=$rc"
cbase; run --close "| 2026-1" --evidence a291eab; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'rows match' "$T/err" && cmp -s "$T/fx/file" "$T/fx/cbase" && ok "two rows match: 22, nothing sent, never the first of them" || bad "ambiguous: rc=$rc"
cbase; run --close "it misfired" --evidence a291eab; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 0 ] && grep -q 'not open' "$T/err" && ok "a row already fixed is not closed again (4)" || bad "not open: rc=$rc"
cbase; run --close 4 --evidence a291eab; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ok "the separator line is not a row (22)" || bad "separator: rc=$rc"
cbase; run --close "another incident" --evidence "fixed it"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'commit sha' "$T/err" && ok "evidence that is not a sha: 22" || bad "bad evidence: rc=$rc"
cbase; run --close "another incident"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--close without --evidence: 22, no call" || bad "no evidence: rc=$rc"
cbase; run --evidence a291eab; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--evidence without --close: 22, no call" || bad "evidence only: rc=$rc"
cbase; run --dry-run --close "another incident" --evidence a291eab; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/cbase" && grep -q 'dry run' "$T/out" && ok "--dry-run: shows the new row, sends nothing" || bad "close dry-run: rc=$rc"
cbase; printf '%s' "$(cat "$T/fx/file")" > "$T/fx/file"; cp "$T/fx/file" "$T/fx/cbase"; run --close "another incident" --evidence a291eab; rc=$?
[ "$rc" = 0 ] && [ -n "$(tail -c1 "$T/fx/file")" ] && ok "a file with no final newline stays that way" || bad "final newline: rc=$rc"
cbase; echo 1 > "$T/fx/race"; run --close "another incident" --evidence a291eab; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 2 ] && grep -q 'a foreign row' "$T/fx/file" && grep -q 'Closed 2026-12-16' "$T/fx/file" && ok "a foreign write in between: read again, BOTH changes there" || bad "close race: rc=$rc puts=$(puts)"
cbase; STUB_PUT=500 run --close "another incident" --evidence a291eab; rc=$?
[ "$rc" = 3 ] && cmp -s "$T/fx/file" "$T/fx/cbase" && ok "GitHub refusing the write: 3, file untouched" || bad "close put 500: rc=$rc"

echo "friction-row: $pass passed, $fail failed"; [ "$fail" = 0 ]
