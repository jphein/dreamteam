#!/usr/bin/env bash
# scripts/friction-row.sh against a STUB gh (no network): the stub keeps ONE remote file in the fixture dir, answers
# the contents API's three calls (the blob sha, the raw content, the PUT) and refuses a PUT whose sha is stale with
# GitHub's 409, exactly as main does when another lane's row landed in between.
# Covers: the row's shape and stamp, pipes escaped, what is refused before any call (a line break, an empty cell, a line
# that is not a table row, a private address, an e-mail address), a row already on main (4), a row file, --dry-run,
# a missing final newline, the base kept byte for byte, the race (a foreign row lands between read and write: retried,
# BOTH rows there), a file that keeps changing (5, nothing of ours), a partial read (3, nothing sent), a foreign row between the sha read and the content read (both read again,
# up to three times, then 3), GitHub down or
# refusing (3), who is named in the commit message, arguments (22), and the scratch directory gone afterwards.
# Section 18: a guard's or hook's row carries the blocked command (--cmd, --cmd-file, --cmd-lost), redacted, on one line,
# scanned by a stub gitleaks (and by the host's real one when it has it). Mutants: tests/perturb-friction-row-cmd.sh.
# Section 19: the private deny-list through a stub scrub-check (a hit refuses unless --lane-names-ok gives a reason).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/friction-row.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-friction-row.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/run" "$T/home" "$T/fx"
REALGIT=$(command -v git); REALJQ=$(command -v jq); REALGL=$(command -v gitleaks || true)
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
    if [ "$n" -gt 0 ]; then
      if [ -f "$FX/race_text" ]; then cat "$FX/race_text" >> "$FX/file"; else echo "| 2026-01-01 | another lane | a foreign row $n | open |" >> "$FX/file"; fi
      echo $((n-1)) > "$FX/race"; fi ;;
  *"/commits/"*)
    [ "${STUB_COMMIT:-}" = fail ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$FX/commit.json" ;;
  *)
    [ "${STUB_META:-}" = fail ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    printf '{"sha":"%s","path":"docs/TOOLING-FRICTION.md"}\n' "$(sha)"
    # $FX/metarace: a FOREIGN row lands right after the blob sha was answered, before the content is read (the two reads
    # then disagree: the friction row of 12-19 09:1x, 4 of 8 marks died 3 while other lanes wrote)
    n=$(cat "$FX/metarace" 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then echo "| 2026-01-02 | another lane | a foreign row between the reads $n | open |" >> "$FX/file"; echo $((n-1)) > "$FX/metarace"; fi ;;
esac
STUB
chmod +x "$T/bin/gh"
# the scrub-check stand-in (Flow 96f3a497): a made-up name "quillhost" is a deny-list hit, "GENERIC-ONLY-HIT" a generic
# rule's; STUB_SCRUB_RC forces an exit (2 = no private deny-list here). It keeps what it saw and how it was called.
cat > "$T/bin/scrub-check" <<'STUB'
#!/usr/bin/env bash
FX=${FX:?}; echo "$*" >> "$FX/scrub.args"
# STUB_SCRUB_RC=2 is the real "no deny-list here" refusal (its wording); STUB_SCRUB_ODD=1 makes any forced exit print
# something else (a traceback), so exit 1 or 2 is then a scanner error, not a finding or a missing list
if [ -n "${STUB_SCRUB_RC:-}" ]; then
  if [ -n "${STUB_SCRUB_ODD:-}" ]; then echo "Traceback (most recent call last):" >&2; echo "UnicodeDecodeError: 'utf-8' codec can't decode byte 0xff" >&2
  elif [ -n "${STUB_SCRUB_MSG:-}" ]; then echo "$STUB_SCRUB_MSG" >&2
  else echo "scrub-check: private deny-list not found (/nowhere/scrub-deny.txt); generic rules only -- refusing (--require-deny)" >&2; fi
  exit "$STUB_SCRUB_RC"
fi
f=""; prev=""; for a in "$@"; do [ "$prev" = --message ] && f=$a; prev=$a; done
cp "$f" "$FX/scrub.saw"; n=0
# a word-boundary rule, as the real list writes its names (\b<name>\b): a letter or digit glued on hides the name
grep -qiE '(^|[^A-Za-z0-9_])quillhost([^A-Za-z0-9_]|$)' "$f" && { echo "<commit message>:1: [deny-list#4]"; n=$((n + 1)); }
grep -q GENERIC-ONLY-HIT "$f" && { echo "<commit message>:1: [home-path]"; n=$((n + 1)); }
[ "$n" = 0 ] && exit 0
echo "scrub-check: $n finding(s) in 1 item(s) -- NOT clean"; exit 1
STUB
chmod +x "$T/bin/scrub-check"
# the personal-data pass stand-in: a made-up contact name is a hit (1), STUB_PD_RC forces an exit (2 = the pass could not run)
cat > "$T/bin/pd-scan" <<'STUB'
#!/usr/bin/env bash
[ -n "${STUB_PD_RC:-}" ] && exit "$STUB_PD_RC"
f=${!#}
if grep -q "Zebulon Quartzfield" "$f"; then echo "PD contact-name $f:1: value#0badc0de"; echo "PD-SCAN fail · 1 hit"; exit 1; fi
echo "PD-SCAN ok · 0 hits"
STUB
chmod +x "$T/bin/pd-scan"
base() { printf '# Tooling friction ledger\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; rm -f "$T/fx/calls" "$T/fx/puts" "$T/fx/message" "$T/fx/race" "$T/fx/race_text" "$T/fx/metarace" "$T/fx/branch" "$T/fx/commit.json"; }
puts() { if [ -e "$T/fx/puts" ]; then grep -c put "$T/fx/puts"; else echo 0; fi; }
run() { env -i HOME="$T/home" PATH="${XPATH:+$XPATH:}$T/bin:$(dirname "$REALGIT"):$(dirname "$REALJQ"):/usr/bin:/bin" XDG_RUNTIME_DIR="$T/run" FX="$T/fx" \
          STUB_GL_RC="${STUB_GL_RC:-}" STUB_PD_RC="${STUB_PD_RC:-}" DREAMTEAM_FRICTION_PD_SCAN="${PDSCAN-$T/bin/pd-scan}" \
          STUB_SCRUB_RC="${STUB_SCRUB_RC:-}" STUB_SCRUB_ODD="${STUB_SCRUB_ODD:-}" STUB_SCRUB_MSG="${STUB_SCRUB_MSG:-}" DREAMTEAM_FRICTION_SCRUB="${SCRUB-$T/bin/scrub-check}" ${NOGLX:+DREAMTEAM_FRICTION_GITLEAKS="$NOGLX"} \
          DREAMTEAM_FRICTION_NOW="${NOWX-2026-12-01 10:00 PST}" DREAMTEAM_FRICTION_WHO="${WHO-example-lane}" ASK_WHO="${ASKWHO-}" \
          STUB_META="${STUB_META:-}" STUB_COMMIT="${STUB_COMMIT:-}" STUB_RAW="${STUB_RAW:-}" STUB_PUT="${STUB_PUT:-}" \
          GH_PACED_STATE="$T/paced" GH_PACED_GAP=0 GH_PACED_PER_WINDOW=100000 GH_PACED_LOCK_WAIT="${LOCKWAIT:-900}" \
          bash "${SX:-$S}" "$@" >"$T/out" 2>"$T/err"; }
paced() { if [ -e "$T/paced/log" ]; then grep -c '' "$T/paced/log"; else echo 0; fi; }
ROW='| 2026-12-01 10:00 PST | the tool | it blocked a read | open |'

# 1. one row from three arguments
base; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = "$ROW" ] && ok "three arguments: one dated row is the file's last line" || bad "row: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
head -n 5 "$T/fx/file" | cmp -s - "$T/fx/base" && [ "$(wc -l < "$T/fx/file")" = 6 ] && ok "main's content is kept byte for byte, one line added" || bad "base changed: $(wc -l < "$T/fx/file") lines"
[ "$(puts)" = 1 ] && [ "$(cat "$T/fx/branch")" = main ] && ok "exactly one PUT, on main" || bad "puts=$(puts) branch=$(cat "$T/fx/branch" 2>/dev/null)"
[ "$(cat "$T/fx/message")" = "docs(friction): one row (the tool)" ] && ok "the commit message names the tool and no lane" || bad "message: [$(cat "$T/fx/message")]"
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
# A mail message id (built at run time, so this file holds none of its own), a mail link, and names (the pass).
MID=$(printf '%016x' 81985529216486895)
base; run "tool" "the reply (Gmail $MID) was misread" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'mail message id' "$T/err" && ok "a mail message id on a mail line: refused (22), nothing sent" || bad "mail id: rc=$rc"
base; run "tool" "see the thread at https://mail.google.com/mail/u/0/#inbox" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'mail message id' "$T/err" && ok "a mail link: refused (22)" || bad "mail link: rc=$rc"
base; run "tool" "build $MID failed twice" "open"; rc=$?; [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "negative control: 16 hex on a line with no mail word is written" || bad "hex without mail: rc=$rc"
base; run "tool" "Zebulon Quartzfield asked for the report" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'personal data' "$T/err" && grep -q '^PD contact-name' "$T/err" && ! grep -q 'Zebulon' "$T/err" && ok "a person's name (the pass's hit): refused (22), the hash shown, never the name" || bad "name: rc=$rc"
base; STUB_PD_RC=2 run "tool" "Zebulon Quartzfield asked for the report" "open"; rc=$?; [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -q 'names not checked' "$T/err" && ok "the pass could not run (no contacts set): a note, the row is written (warn first)" || bad "pass exit 2: rc=$rc"
base; PDSCAN="$T/none" run "tool" "it misfired again" "open"; rc=$?; [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -q 'no personal-data pass on this host' "$T/err" && ok "no pass on this host: a note, the row is written" || bad "no pass: rc=$rc"
base; run --closed "it blocked a read" "the reply (Gmail $MID) said so"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'mail message id' "$T/err" && ok "a --closed reason with a mail message id: 22" || bad "closed mail id: rc=$rc"
base; run "OpenSSH_10.2 on a host" "version 10.2.3 answered, 8.8.8.8 too" "open"; rc=$?; [ "$rc" = 0 ] && ok "a version number and a public address are not private addresses (allowed)" || bad "false refusal: rc=$rc err=[$(cat "$T/err")]"

# 4. a row already on main
base; run "the tool" "it blocked a read" "open"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && [ "$(grep -cxF -- "$ROW" "$T/fx/file")" = 1 ] && ok "the same row again: refused (4), no second PUT, one copy on main" || bad "duplicate: rc=$rc puts=$(puts)"

# 5. a row file
base; printf '%s\n\n%s\n' '| 2026-12-01 | tool one | first | open |' '| 2026-12-01 | tool two | second | fixed |' > "$T/rows.md"
run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 2 "$T/fx/file" | head -1)" = '| 2026-12-01 | tool one | first | open |' ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | tool two | second | fixed |' ] && [ "$(wc -l < "$T/fx/file")" = 7 ] && ok "a row file: its rows in order, blank lines dropped" || bad "row file: rc=$rc $(tail -n 3 "$T/fx/file")"
[ "$(cat "$T/fx/message")" = "docs(friction): 2 rows (from a row file)" ] && ok "…and the message counts them" || bad "message: [$(cat "$T/fx/message")]"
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
metas() { if [ -e "$T/fx/calls" ]; then grep -v -e 'vnd.github.raw' -e ' PUT ' "$T/fx/calls" | grep -c 'contents/'; else echo 0; fi; }
base; echo 1 > "$T/fx/metarace"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 1 ] && [ "$(metas)" = 2 ] && grep -qxF '| 2026-01-02 | another lane | a foreign row between the reads 1 | open |' "$T/fx/file" && [ "$(tail -n 1 "$T/fx/file")" = "$ROW" ] && ok "a foreign row landed between the sha and the content read: both read again, one PUT, BOTH rows on main" || bad "read race: rc=$rc puts=$(puts) metas=$(metas) err=[$(cat "$T/err")]"
base; echo 9 > "$T/fx/metarace"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ "$(metas)" = 3 ] && grep -q 'partial read' "$T/err" && ok "the two reads keep disagreeing: three reads, then 3, nothing sent" || bad "read race always: rc=$rc puts=$(puts) metas=$(metas) err=[$(cat "$T/err")]"
base; STUB_META=fail run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && grep -q '(HTTP 404)' "$T/err" && ! grep -q 'Not Found' "$T/err" && ok "GitHub refusing the read: 3, nothing sent, the HTTP status kept and nothing else of gh's text" || bad "meta fail: rc=$rc err=[$(cat "$T/err")]"
base; STUB_RAW=fail run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && grep -q '(HTTP 502)' "$T/err" && ! grep -q 'secret-looking' "$T/err" && ok "GitHub refusing the content read: 3, nothing sent, the HTTP status kept and nothing else" || bad "raw fail: rc=$rc err=[$(cat "$T/err")]"
# the rows go after the LAST TABLE ROW, not at the end of the file
base; printf '\nNotes below the table.\nA last line of prose.\n' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$ROW" ] && [ "$(tail -n 1 "$T/fx/file")" = "A last line of prose." ] && [ "$(wc -l < "$T/fx/file")" = 9 ] && { sed 6d "$T/fx/file" | cmp -s - "$T/fx/base"; } && ok "a ledger ending in prose: the row lands right after the last table row, the prose stays below, byte for byte" || bad "prose tail: rc=$rc $(cat -A "$T/fx/file" | tail -n 5)"
base; printf 'no table here\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ok "a file with no ledger table: 22, nothing sent" || bad "no table: rc=$rc"
base; printf '|---|---|---|---|\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ok "a file holding only a separator line: no ledger, 22, nothing sent" || bad "separator only: rc=$rc puts=$(puts)"
base; printf '# Ledger\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n\nProse.\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 5p "$T/fx/file")" = "$ROW" ] && [ "$(sed -n 4p "$T/fx/file")" = '|---|---|---|---|' ] && ok "a table with a header and separator but no row yet: the row lands below the separator" || bad "empty table: rc=$rc $(sed -n 3,6p "$T/fx/file")"
# an existing FIVE-cell row must not block a four-cell row whose own key differs (keys are compared equal, not by prefix)
base; printf '%s\n' '| 2026-11-29 | t | w x | fixed |' >> "$T/fx/file"; printf '%s\n' '| 2026-11-29 | t | w | x |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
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
base; WHO="" ASKWHO="ask-lane" run "the tool" "it blocked a read" "open"; [ "$(cat "$T/fx/message")" = "docs(friction): one row (the tool)" ] && ok "with no explicit name (\$ASK_WHO) the commit message still names no lane" || bad "who: [$(cat "$T/fx/message" 2>/dev/null)]"
# the commit message names the filer by the lane's own rule (one helper): no WHO is fleet, never the tmux session or
# the hostname (the git log of this public repository is public too); a WHO that is not a lane name is refused (22).
# Main's earlier rule reduced any name to plain characters ('ev il$(x)|name' -> evilxname); that is gone on purpose.
base; WHO='ev il$(x)|name' run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'not a lane name' "$T/err" && ok "a WHO that is not a lane name is refused for the commit name too (22, nothing sent; no reduction)" || bad "bad who message: rc=$rc msg=[$(cat "$T/fx/message" 2>/dev/null)]"
mkdir -p "$T/hn"; printf '#!/usr/bin/env bash\necho leaky-host.example.lan\n' > "$T/hn/hostname"; chmod +x "$T/hn/hostname"
base; rm -f "$T/fx/message"; WHO="" ASKWHO="" XPATH="$T/hn" run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/fx/message" 2>/dev/null)" = "docs(friction): one row (the tool)" ] && ok "no WHO: the commit message names no lane and never the host's name" || bad "message from host: rc=$rc msg=[$(cat "$T/fx/message" 2>/dev/null)]"
base; rm -f "$T/fx/message"; WHO="" ASKWHO="" XPATH="$T/hn" run --closed "it misfired" "by design"; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/fx/message" 2>/dev/null)" = "docs(friction): closed one row" ] && ok "…and so does a mark's commit (--closed)" || bad "closed message from host: rc=$rc msg=[$(cat "$T/fx/message" 2>/dev/null)]"
base; WHO="Some.Host" run --closed "it misfired" "by design"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && ok "a mark with a WHO that is not a lane name: 22, nothing sent" || bad "closed bad who: rc=$rc"

# 11. arguments
base; run; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "no arguments: 22, no call" || bad "no args: rc=$rc"
run "only" "two"; rc=$?; [ "$rc" = 22 ] && ok "two arguments: 22" || bad "two args: rc=$rc"
run --frobnicate a b c; rc=$?; [ "$rc" = 22 ] && ok "an unknown option: 22" || bad "unknown option: rc=$rc"
run --row-file; rc=$?; [ "$rc" = 22 ] && ok "--row-file with no file: 22" || bad "row-file no arg: rc=$rc"
[ ! -e "$T/fx/calls" ] && ok "none of the refused argument shapes reached GitHub" || bad "calls made: $(cat "$T/fx/calls")"

# 12. --shipped: mark one row's fix cell with "fixed: <sha> <date>" (Sen 12-17 15:4x)
SROW='| 2026-12-02 | the tool | it blocked a read | open |'
SDONE='| 2026-12-02 | the tool | it blocked a read | open; fixed: abc1234 2026-12-01 |'
sbase() { base; printf '%s\n%s\n' "$SROW" '| 2026-12-03 | other tool | it hung | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
commit_json() { jq -n --arg f "${2:-docs/TOOLING-FRICTION.md}" --arg p "$1" '{sha:"685f6b1000000000000000000000000000000000", files:[{filename:$f, patch:$p}]}' > "$T/fx/commit.json"; }
sbase; run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$SDONE" ] && ok "--shipped by key: the row's fix cell gains 'fixed: <sha> <date>'" || bad "shipped key: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
{ sed 6d "$T/fx/file"; } | cmp -s - <(sed 6d "$T/fx/base") && [ "$(wc -l < "$T/fx/file")" = "$(wc -l < "$T/fx/base")" ] && ok "…every other line kept byte for byte" || bad "shipped changed other lines"
[ "$(puts)" = 1 ] && [ "$(cat "$T/fx/message")" = "docs(friction): shipped abc1234 for one row" ] && grep -q 'as 1234567 ' "$T/out" && ok "…one PUT, the message names the fix and no lane" || bad "shipped put/msg: puts=$(puts) msg=[$(cat "$T/fx/message" 2>/dev/null)] out=[$(cat "$T/out")]"
sbase; commit_json $'@@ -6,0 +7 @@\n+| 2026-12-02 | the tool | it blocked a read | open |'; run --shipped 685f6b1 jphein/claude-config@deadbeef1; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; fixed: jphein/claude-config@deadbeef1 2026-12-01 |' ] && grep -q 'commits/685f6b1' "$T/fx/calls" && ok "--shipped by the commit that added the row, a fix in another repo (owner/repo@sha)" || bad "shipped sha: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
sbase; commit_json $'@@ -6,0 +7,2 @@\n+| 2026-12-02 | a | b | open |\n+| 2026-12-02 | c | d | open |'; run --shipped 685f6b1 abc1234; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q '2 rows' "$T/err" && ok "a commit that added two rows: refused (22), give a key" || bad "two-row commit: rc=$rc err=[$(cat "$T/err")]"
sbase; commit_json $'@@ -1 +1 @@\n+| 2026-12-02 | the tool | it blocked a read | open |' README.md; run --shipped 685f6b1 abc1234; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ok "a commit that added no row to the ledger: refused (22)" || bad "other-file commit: rc=$rc"
sbase; commit_json $'@@ -6,0 +7 @@\n+| 2026-12-02 | the tool | it was edited later | open |'; run --shipped 685f6b1 abc1234; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'not on main as it was added' "$T/err" && ok "the commit's row is no longer on main as added: refused (22), give a key" || bad "edited row: rc=$rc err=[$(cat "$T/err")]"
sbase; STUB_COMMIT=fail run --shipped 685f6b1 abc1234; rc=$?
[ "$rc" = 3 ] && [ "$(puts)" = 0 ] && grep -q '(HTTP 404)' "$T/err" && ok "the commit cannot be read: 3, nothing sent" || bad "commit fail: rc=$rc err=[$(cat "$T/err")]"
sbase; run --shipped "open" abc1234; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'matches 2 rows' "$T/err" && ok "a key in two rows: refused (22), nothing sent" || bad "ambiguous: rc=$rc err=[$(cat "$T/err")]"
sbase; run --shipped "no such words" abc1234; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'no dated row' "$T/err" && ok "a key in no row: refused (22)" || bad "no row: rc=$rc"
sbase; run --shipped "What happened" abc1234; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && ok "the header is not a row: a key only it holds is refused" || bad "header: rc=$rc"
sbase; run --shipped "it blocked a read" abc1234; run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && [ "$(grep -c 'fixed: abc1234' "$T/fx/file")" = 1 ] && ok "the same fix marked twice: refused (4), one mark" || bad "double mark: rc=$rc puts=$(puts)"
sbase; run --shipped "it blocked a read" abc1234; run --shipped "it blocked a read" fedcba9; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; fixed: abc1234 2026-12-01; fixed: fedcba9 2026-12-01 |' ] && ok "a second, different fix is appended after the first" || bad "second fix: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dry-run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -qxF -- "$SDONE" "$T/out" && grep -q 'nothing sent' "$T/out" && ok "--dry-run --shipped: the new row is shown, nothing sent" || bad "dry shipped: rc=$rc out=[$(cat "$T/out")]"
sbase; echo 1 > "$T/fx/race"; run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 2 ] && grep -qxF -- "$SDONE" "$T/fx/file" && grep -q 'a foreign row 1' "$T/fx/file" && ok "--shipped racing a foreign row: read again, both on main" || bad "shipped race: rc=$rc puts=$(puts)"
sbase; run --shipped "it blocked a read" 'abc1234; rm'; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "a fix that is not a sha (or owner/repo@sha): 22, no call" || bad "bad fix: rc=$rc"
sbase; run --shipped "" abc1234; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "an empty key: 22, no call" || bad "empty key: rc=$rc"
sbase; run --shipped $'two\nlines' abc1234; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "a key with a line break: 22, no call" || bad "newline key: rc=$rc"
sbase; run --shipped "it blocked a read"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--shipped with one argument: 22" || bad "shipped one arg: rc=$rc"
sbase; run --shipped "it blocked a read" abc1234 extra; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--shipped with a stray argument: 22" || bad "shipped extra: rc=$rc"
sbase; printf '%s\n' '| 2026-12-01 | t | w | open |' > "$T/rows.md"; run --row-file "$T/rows.md" --shipped x abc1234; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--shipped with --row-file: 22" || bad "shipped+rowfile: rc=$rc"

# 13. --count: how many rows carry a shipped mark, for the lead's 08:11 pass
cbase() { base; printf '%s\n' \
  '| 2026-11-10 | t1 | a | open; fixed: abc1234 2026-11-20 |' \
  '| 2026-11-11 | t2 | b | open; fixed: owner/repo@abcdef1 2026-12-01 |' \
  '| 2026-11-12 | t3 | c | Closed (fixed: teamclaude#118 (1573654, 4 rounds) |' \
  '| 2026-11-13 | t4 | d | open; fixed: 1111111 2026-11-01; fixed: 2222222 2026-12-03 |' \
  '| 2026-11-14 | t5 | e | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
cbase; run --count; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "shipped=3 since=all marked=3 rows=6 dated=0 closed=0" ] && [ "$(puts)" = 0 ] && ok "--count: rows with a 'fixed: <sha> <date>' mark; free-text 'fixed' is not one" || bad "count: rc=$rc out=[$(cat "$T/out")] err=[$(cat "$T/err")]"
cbase; run --count --since 2026-11-25; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "shipped=2 since=2026-11-25 marked=3 rows=6 dated=0 closed=0" ] && ok "--count --since: a row counts by its LATEST mark" || bad "count since: rc=$rc out=[$(cat "$T/out")]"
cbase; run --count --since 2026-12-04; [ "$(cat "$T/out")" = "shipped=0 since=2026-12-04 marked=3 rows=6 dated=0 closed=0" ] && ok "--count --since after every mark: 0" || bad "count late: out=[$(cat "$T/out")]"
cbase; run --count --since 2026-12-01; [ "$(cat "$T/out")" = "shipped=2 since=2026-12-01 marked=3 rows=6 dated=0 closed=0" ] && ok "--since is inclusive" || bad "count inclusive: out=[$(cat "$T/out")]"
cbase; sbase; run --shipped "it blocked a read" abc1234; run --count --since 2026-12-01; [ "$(cat "$T/out")" = "shipped=1 since=2026-12-01 marked=1 rows=3 dated=0 closed=0" ] && ok "a row marked by --shipped is counted by --count" || bad "shipped then count: out=[$(cat "$T/out")]"
cbase; run --count --since 12/01/2026; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--since that is not YYYY-MM-DD: 22, no call" || bad "bad since: rc=$rc"
cbase; run --since 2026-12-01 "a" "b" "c"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--since without --count: 22" || bad "since alone: rc=$rc"
cbase; run --count extra; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--count with an argument: 22" || bad "count extra: rc=$rc"
cbase; STUB_RAW=trunc run --count; rc=$?; [ "$rc" = 3 ] && ! grep -q shipped= "$T/out" && ok "--count on a partial read: 3, no number" || bad "count trunc: rc=$rc out=[$(cat "$T/out")]"
cbase; STUB_META=fail run --count; rc=$?; [ "$rc" = 3 ] && ok "--count when GitHub refuses: 3" || bad "count meta fail: rc=$rc"


# 14. --dated: '; due: <date> <owner>' in the row's fix cell (2026-12-18)
DONE6='| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-20 lane-a |'
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$DONE6" ] && ok "--dated by key: the row's fix cell gains 'due: <date> <owner>'" || bad "dated key: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
{ sed 6d "$T/fx/file"; } | cmp -s - <(sed 6d "$T/fx/base") && [ "$(wc -l < "$T/fx/file")" = "$(wc -l < "$T/fx/base")" ] && ok "…every other line kept byte for byte" || bad "dated changed other lines"
[ "$(puts)" = 1 ] && [ "$(cat "$T/fx/message")" = "docs(friction): due 2026-12-20 for one row" ] && grep -q 'the due mark on main' "$T/out" && ok "…one PUT, the message names the date and no lane (neither the owner nor the filer)" || bad "dated put/msg: puts=$(puts) msg=[$(cat "$T/fx/message" 2>/dev/null)] out=[$(cat "$T/out")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --dated "it blocked a read" 2026-12-24 lane-b; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-24 lane-b |' ] && ok "re-dating REPLACES the due mark (one mark, the new date and owner)" || bad "redate: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && [ "$(grep -c 'due: 2026-12-20 lane-a' "$T/fx/file")" = 1 ] && ok "the same date and owner twice: refused (4), one mark" || bad "double date: rc=$rc puts=$(puts)"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --dated "it blocked a read" 2026-12-20 lane-b; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-20 lane-b |' ] && ok "the same date, another owner: replaced" || bad "redate owner: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-20 lane-a; fixed: abc1234 2026-12-01 |' ] && ok "dated, then shipped: both marks kept" || bad "dated then shipped: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --shipped "it blocked a read" abc1234; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; fixed: abc1234 2026-12-01; due: 2026-12-20 lane-a |' ] && ok "shipped, then dated: both marks kept" || bad "shipped then dated: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --shipped "it blocked a read" abc1234; run --dated "it blocked a read" 2026-12-24 lane-b; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-24 lane-b; fixed: abc1234 2026-12-01 |' ] && ok "re-dating a dated and shipped row: the due mark replaced in place, the fixed mark kept" || bad "redate shipped: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; commit_json $'@@ -6,0 +7 @@\n+| 2026-12-02 | the tool | it blocked a read | open |'; run --dated 685f6b1 2026-12-20 lane-a; run --shipped 685f6b1 abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-20 lane-a; fixed: abc1234 2026-12-01 |' ] && ok "by the commit that added the row: still found once the row carries marks" || bad "sha after mark: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
sbase; commit_json $'@@ -6,0 +7 @@\n+| 2026-12-02 | the tool | it blocked a read | op |'; run --dated 685f6b1 2026-12-21 lane-a; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'not on main as it was added' "$T/err" && ok "a marked row is found by its commit only through '; ' (a row that merely starts with the added text is not it)" || bad "prefix of another row: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
sbase; sed -i '6s/ open |$/ open; see the PR |/' "$T/fx/file"; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; see the PR; due: 2026-12-20 lane-a |' ] && ok "a fix text with its own '; ' is kept as it was" || bad "free text kept: row=[$(sed -n 6p "$T/fx/file")]"
sbase; sed -i '6s/ open |$/ open; due Tue 2026-11-17 12:00. |/' "$T/fx/file"; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due Tue 2026-11-17 12:00.; due: 2026-12-20 lane-a |' ] && ok "a hand-written 'due' (not the mark's shape) is kept; the mark is added" || bad "hand due: row=[$(sed -n 6p "$T/fx/file")]"
for d in 2026-02-30 2026-13-01 2027-02-29 20261220 2026-12-20x 2026-1-5 ""; do
  sbase; run --dated "it blocked a read" "$d" lane-a; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'calendar date' "$T/err" || { bad "date [$d]: rc=$rc err=[$(cat "$T/err")]"; continue; }
done; ok "a date that is not a real calendar day (2026-02-30, month 13, 2027-02-29, no dashes, junk, empty): 22, no call"
sbase; run --dated "it blocked a read" 2028-02-29 lane-a; rc=$?; [ "$rc" = 0 ] && ok "2028-02-29 (a leap day) is a date" || bad "leap day: rc=$rc err=[$(cat "$T/err")]"
for o in 'a|b' $'a\nb' '' 'two words' '10.0.6.107' '-lead' 'x@example.org' "$(printf 'a%.0s' $(seq 41))"; do
  sbase; run --dated "it blocked a read" 2026-12-20 "$o"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'owner' "$T/err" || { bad "owner [$o]: rc=$rc err=[$(cat "$T/err")]"; continue; }
done; ok "an owner that is not a lane name ('|', a line break, empty, a space, an address, a leading '-', an e-mail, 41 characters): 22, no call"
sbase; run --dated "it blocked a read" 2026-12-20 Sen.v2_lane-3; rc=$?; [ "$rc" = 0 ] && grep -q 'due: 2026-12-20 Sen.v2_lane-3 |' "$T/fx/file" && ok "an owner of letters, digits, '.', '_' and '-' is a lane name" || bad "owner charset: rc=$rc"
sbase; run --dry-run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -qxF -- "$DONE6" "$T/out" && grep -q 'nothing sent' "$T/out" && ok "--dry-run --dated: the new row shown, nothing sent" || bad "dry dated: rc=$rc out=[$(cat "$T/out")]"
sbase; echo 1 > "$T/fx/race"; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 2 ] && grep -qxF -- "$DONE6" "$T/fx/file" && grep -q 'a foreign row 1' "$T/fx/file" && ok "--dated racing a foreign row: read again, both on main" || bad "dated race: rc=$rc puts=$(puts)"
sbase; echo 1 > "$T/fx/metarace"; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -qxF -- "$DONE6" "$T/fx/file" && grep -q 'a foreign row between the reads 1' "$T/fx/file" && ok "--dated with a foreign row between the sha and the content read: read again, both on main" || bad "dated read race: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
sbase; run --dated "open" 2026-12-20 lane-a; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'matches 2 rows' "$T/err" && ok "--dated with a key in two rows: refused (22)" || bad "dated ambiguous: rc=$rc"
sbase; run --dated "no such words" 2026-12-20 lane-a; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'no dated row' "$T/err" && ok "--dated with a key in no row: refused (22)" || bad "dated none: rc=$rc"
sbase; run --dated "it blocked a read" 2026-12-20; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--dated with two arguments: 22" || bad "dated two args: rc=$rc"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a extra; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--dated with a stray argument: 22" || bad "dated extra: rc=$rc"
sbase; run --dated "" 2026-12-20 lane-a; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--dated with an empty key: 22" || bad "dated empty key: rc=$rc"

# 15. --closed: '; closed: <reason> <today>'
CDONE='| 2026-12-02 | the tool | it blocked a read | open; closed: by design, no change 2026-12-01 |'
sbase; run --closed "it blocked a read" 'by design, no change'; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$CDONE" ] && [ "$(puts)" = 1 ] && ok "--closed: the fix cell gains 'closed: <reason> <today>'" || bad "closed: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
{ sed 6d "$T/fx/file"; } | cmp -s - <(sed 6d "$T/fx/base") && [ "$(cat "$T/fx/message")" = "docs(friction): closed one row" ] && ok "…every other line kept, the message names no lane" || bad "closed msg: [$(cat "$T/fx/message" 2>/dev/null)]"
sbase; run --closed "it blocked a read" '  by design  '; [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; closed: by design 2026-12-01 |' ] && ok "the reason is trimmed" || bad "closed trim: row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --closed "it blocked a read" 'by design'; run --closed "it blocked a read" 'again'; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && [ "$(grep -c 'closed:' "$T/fx/file")" = 1 ] && ok "a row already closed: refused (4), one mark" || bad "double close: rc=$rc puts=$(puts)"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --closed "it blocked a read" 'done'; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-20 lane-a; closed: done 2026-12-01 |' ] && ok "dated, then closed: both marks kept" || bad "dated then closed: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --closed "it blocked a read" 'done'; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 1 ] && grep -q 'closed' "$T/err" && ! grep -q 'due:' "$T/fx/file" && ok "a closed row is not dated: refused (22), nothing sent" || bad "date a closed row: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
for rs in '' '   ' 'a | b' $'two\nlines' $'cr\rhere' 'x; fixed: abc1234 2026-12-01' "$(printf 'r%.0s' $(seq 201))"; do
  sbase; run --closed "it blocked a read" "$rs"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'reason' "$T/err" || { bad "reason [${rs:0:30}]: rc=$rc err=[$(cat "$T/err")]"; continue; }
done; ok "a reason that is empty, blank, holds '|', a line break, a CR, a ';' (it would forge a mark) or is over 200 characters: 22, no call"
sbase; run --closed "it blocked a read" "$(printf 'r%.0s' $(seq 200))"; rc=$?; [ "$rc" = 0 ] && ok "a reason of 200 characters is taken" || bad "reason 200: rc=$rc err=[$(cat "$T/err")]"
sbase; run --closed "it blocked a read" 'it only answered on 10.0.6.107'; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'private network address' "$T/err" && ok "a reason with a private address: 22, no call (public repository)" || bad "reason ip: rc=$rc err=[$(cat "$T/err")]"
sbase; run --closed "it blocked a read" 'asked someone@example.org'; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'e-mail address' "$T/err" && ok "a reason with an e-mail address: 22, no call" || bad "reason email: rc=$rc"
sbase; run --dry-run --closed "it blocked a read" 'by design, no change'; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -qxF -- "$CDONE" "$T/out" && ok "--dry-run --closed: shown, nothing sent" || bad "dry closed: rc=$rc out=[$(cat "$T/out")]"
sbase; run --closed "it blocked a read"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--closed with one argument: 22" || bad "closed one arg: rc=$rc"
sbase; run --closed "it blocked a read" why extra; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--closed with a stray argument: 22" || bad "closed extra: rc=$rc"

# 16. --count: dated=N closed=N after the old fields, in their old order
dbase() { cbase; printf '%s\n' \
  '| 2026-11-15 | t6 | f | open; due: 2026-12-20 lane-a |' \
  '| 2026-11-16 | t7 | g | open; closed: by design 2026-12-02 |' \
  '| 2026-11-17 | t8 | h | open; due Tue 2026-11-17 12:00. — CLOSED 2026-12-15 (x): by design; closed as accepted |' \
  '| 2026-11-18 | t9 | i | open; fixed: abc1234 2026-11-20; due: 2026-12-21 lane-b; closed: shipped and verified 2026-12-01 |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
dbase; run --count; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "shipped=4 since=all marked=4 rows=10 dated=2 closed=2" ] && ok "--count: dated and closed count the marks' shapes only (hand-written 'due'/'closed' text is not a mark)" || bad "count dated: rc=$rc out=[$(cat "$T/out")]"
dbase; run --count --since 2026-12-02; [ "$(cat "$T/out")" = "shipped=1 since=2026-12-02 marked=4 rows=10 dated=2 closed=2" ] && ok "--since narrows shipped only; dated and closed are totals" || bad "count since dated: out=[$(cat "$T/out")]"
dbase; run --count; grep -qE '^shipped=[0-9]+ since=[^ ]+ marked=[0-9]+ rows=[0-9]+ dated=[0-9]+ closed=[0-9]+$' "$T/out" && ok "the old fields keep their order; the new ones come last" || bad "count order: out=[$(cat "$T/out")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --closed "other tool" 'gone'; run --count; [ "$(cat "$T/out")" = "shipped=0 since=all marked=0 rows=3 dated=1 closed=1" ] && ok "rows marked by --dated and --closed are counted by --count" || bad "dated closed then count: out=[$(cat "$T/out")]"

# 16b. --reopen: '; reopened: <reason> <today>' after a closed mark; the row is open again
sbase; run --closed "it blocked a read" 'by design'; run --reopen "it blocked a read" '  ruled back in  '; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; closed: by design 2026-12-01; reopened: ruled back in 2026-12-01 |' ] && ok "--reopen: the fix cell gains 'reopened: <reason> <today>', the closed mark kept" || bad "reopen: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
[ "$(cat "$T/fx/message")" = "docs(friction): reopened one row" ] && ok "…the message names no lane (as main's marks)" || bad "reopen msg: [$(cat "$T/fx/message")]"
run --count; grep -q ' closed=0$' "$T/out" && ok "a reopened row is not counted closed" || bad "reopen count: [$(cat "$T/out")]"
run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?; [ "$rc" = 0 ] && grep -q 'reopened: ruled back in 2026-12-01; due: 2026-12-20 lane-a |' "$T/fx/file" && ok "a reopened row can be dated" || bad "date reopened: rc=$rc err=[$(cat "$T/err")]"
run --closed "it blocked a read" 'done after all'; rc=$?; run --count; [ "$rc" = 0 ] && grep -q ' closed=1$' "$T/out" && ok "a reopened row can be closed again, and counts closed" || bad "reclose: rc=$rc count=[$(cat "$T/out")] err=[$(cat "$T/err")]"
run --dated "it blocked a read" 2026-12-21 lane-a; rc=$?; [ "$rc" = 22 ] && ok "…and is then not dated (22)" || bad "date reclosed: rc=$rc"
sbase; run --reopen "it blocked a read" 'why'; rc=$?; [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ok "--reopen on a row never closed: 22, nothing sent" || bad "reopen open: rc=$rc puts=$(puts)"
sbase; run --closed "it blocked a read" 'done'; run --reopen "it blocked a read" 'why'; run --reopen "it blocked a read" 'again'; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 2 ] && ok "a row already reopened: 4" || bad "double reopen: rc=$rc puts=$(puts)"
for rs in '' 'a;b' 'a|b' 'it only answered on 10.0.6.107'; do
  sbase; run --closed "it blocked a read" 'done'; run --reopen "it blocked a read" "$rs"; rc=$?
  [ "$rc" = 22 ] && [ "$(puts)" = 1 ] && ok "--reopen refuses the reason [$rs]" || bad "reopen reason [$rs]: rc=$rc puts=$(puts)"
done
bbase; printf '%s\n' '| 2026-11-18 | t9 | zed | open; closed: by design 2026-12-01; reopened: not closed after all 2026-12-02; due: 2026-12-21 lane-b |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"
run --count --by-lane; grep -q '"lane-b"' "$T/out" && ok "--by-lane counts a reopened row as open (its reason's words do not close it)" || bad "bylane reopened: [$(head -c 300 "$T/out")] err=[$(cat "$T/err")]"
# reader's rows on #709 (12-29): the state is read from the Fix cell only, and --reopen takes any row the ledger counts
# closed (a shipped row, "fixed", "merged"), as --by-lane reads it
base; printf '%s\n' '| 2026-12-02 | t | it blocked; closed: by design 2026-11-30 | open 2026-12-01 |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"
run --count; c0=$(grep -o ' closed=[0-9]*' "$T/out"); run --closed "it blocked" 'really closed'; rc=$?
[ "$c0" = " closed=0" ] && [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "a 'closed:' text in the What cell does not make the row closed (count 0, --closed takes it)" || bad "what-cell forge: count[$c0] rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
sbase; run --shipped "it blocked a read" abc1234; run --reopen "it blocked a read" 'it came back'; rc=$?
[ "$rc" = 0 ] && grep -q 'fixed: abc1234 2026-12-01; reopened: it came back 2026-12-01 |' "$T/fx/file" && ok "--reopen takes a shipped row (its problem came back)" || bad "reopen shipped: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
run --shipped "it blocked a read" def5678; run --reopen "it blocked a read" 'and again'; rc=$?
[ "$rc" = 0 ] && grep -q 'fixed: def5678 2026-12-01; reopened: and again 2026-12-01 |' "$T/fx/file" && ok "--reopen after a reopen and a new fix: taken again" || bad "reopen re-shipped: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"

# 17. every write goes through the host's write pacer (scripts/gh-paced.sh); reads do not
rm -rf "$T/paced"; base; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(paced)" = 1 ] && grep -q 'api PUT' "$T/paced/log" && ok "a new row's PUT went through the pacer (one line in its log)" || bad "paced row: rc=$rc paced=$(paced) err=[$(cat "$T/err")]"
rm -rf "$T/paced"; sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --closed "other tool" 'gone'; run --shipped "it blocked a read" abc1234
[ "$(paced)" = 3 ] && [ "$(puts)" = 3 ] && ok "--dated, --closed and --shipped each paced: three PUTs, three pacer lines" || bad "paced marks: paced=$(paced) puts=$(puts)"
rm -rf "$T/paced"; cbase; run --count; run --dry-run "the tool" "it blocked a read" "open"; [ "$(paced)" = 0 ] && ok "reads (--count, --dry-run) are not paced writes" || bad "reads paced: $(paced)"
# the holder IS the sleep (exec), so killing its pid frees the lock and leaves no child behind
rm -rf "$T/paced"; mkdir -p "$T/paced"; ( exec 8>>"$T/paced/lock"; flock 8; exec sleep 30 ) & HOLDER=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do flock -n "$T/paced/lock" true || break; sleep 0.2; done
base; LOCKWAIT=0 run "the tool" "it blocked a read" "open"; rc=$?; kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
[ "$rc" = 3 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'pacer' "$T/err" && ok "the pacer not taking its token: 3, nothing sent, said by name" || bad "pacer refused: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
mkdir -p "$T/solo"; cp "$S" "$T/solo/friction-row.sh"; base; SX="$T/solo/friction-row.sh" run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 3 ] && [ ! -e "$T/fx/calls" ] && grep -q 'gh-paced.sh' "$T/err" && ok "no pacer beside the script: 3 before any call" || bad "no pacer: rc=$rc err=[$(cat "$T/err")]"

# 18. a guard's or hook's row carries the exact blocked command (cmd: field), redacted, on one line (2026-12-20)
# Three guard rows of 2026-12-19 were closed "not reproducible" because none kept the command; the two that kept it
# reproduced in minutes. Fake secrets are built at run time so this file itself holds none a scanner would flag.
GL="$T/glstub"; mkdir -p "$GL"
cat > "$GL/gitleaks" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$FX/gl.calls"; for a in "$@"; do last=$a; done; cat -- "$last" > "$FX/gl.saw" 2>/dev/null
exit "${STUB_GL_RC:-0}"
STUB
chmod +x "$GL/gitleaks"
NOGL=1; for d in /usr/bin /bin "$(dirname "$REALGIT")" "$(dirname "$REALJQ")"; do [ -x "$d/gitleaks" ] && NOGL=0; done
cmdpart() { tail -n 1 "$T/fx/file" | sed 's/.*; cmd: //; s/ | [^|]*|$//'; }
rm -f "$T/fx/gl.calls"
base; run "bw-output-guard.sh" "it blocked a heredoc" "open"; rc=$?
[ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'names a guard or hook' "$T/err" && grep -q -- '--cmd-file' "$T/err" && grep -q -- '--cmd-lost' "$T/err" && ok "a guard's row without the blocked command: refused (22) by rule, naming --cmd/--cmd-file/--cmd-lost, no call" || bad "guard no cmd: rc=$rc err=[$(cat "$T/err")]"
base; run "a PreToolUse Hook (unnamed)" "it blocked a read" "open"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "a hook's row (any case) without the command: refused (22)" || bad "hook no cmd: rc=$rc"
base; run "Memory-Secret-GUARD" "it blocked a read" "open"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "the guard word is matched in any case" || bad "guard case: rc=$rc"
base; run --cmd 'git add a b && git commit -F msg' "grep-scope-guard" "it blocked a commit" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | grep-scope-guard | it blocked a commit; cmd: git add a b && git commit -F msg | open |' ] && [ "$(puts)" = 1 ] && ok "--cmd: the row's what-happened cell ends '; cmd: <the command>'" || bad "--cmd: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
grep -q 'gitleaks' "$T/err" && [ "$NOGL" = 1 ] && ok "…and with no gitleaks on PATH it says the redactor alone checked the command" || { [ "$NOGL" = 0 ] && echo "SKIP: a gitleaks sits on the suite's base PATH" || bad "no gitleaks note: err=[$(cat "$T/err")]"; }
printf '%s\n' "cat > f.py <<'EOF'" 'print("a|b")' 'EOF' '' > "$T/heredoc.txt"
base; run --cmd-file "$T/heredoc.txt" "bw-output-guard.sh" "it blocked a heredoc" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(wc -l < "$T/fx/file")" = 6 ] && [ "$(cmdpart)" = "cat > f.py <<'EOF'⏎print(\"a\\|b\")⏎EOF" ] && ok "--cmd-file: a multi-line heredoc lands on ONE line, each line break a visible ⏎, the trailing one dropped" || bad "heredoc: rc=$rc cmd=[$(cmdpart)] err=[$(cat "$T/err")]"
base; printf 'echo one\necho two\n' | run --cmd-file - "bw-output-guard.sh" "it blocked two echoes" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(cmdpart)" = 'echo one⏎echo two' ] && ok "--cmd-file -: the command from stdin" || bad "stdin: rc=$rc cmd=[$(cmdpart)]"
base; run --cmd $'a\r\nb\rc\td' "pipe-gate-guard.sh" "crlf" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(cmdpart)" = 'a⏎b⏎c d' ] && ok "CR LF and a bare CR are line breaks too; a tab is a space" || bad "crlf: rc=$rc cmd=[$(cmdpart)]"
base; run --cmd $'printf \e[31mred' "pipe-gate-guard.sh" "ctl" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(cmdpart)" = 'printf \x1b[31mred' ] && ok "a control character is written as \\xNN (visible, never raw)" || bad "ctl: rc=$rc cmd=[$(cmdpart)]"
base; run --cmd 'ps aux | grep x | open | fixed |' "pipe-gate-guard.sh" "it blocked a pipe" "open"; rc=$?
last=$(tail -n 1 "$T/fx/file"); bare=$(printf '%s' "$last" | sed 's/\\|//g' | tr -cd '|' | wc -c)
[ "$rc" = 0 ] && [ "$bare" = 5 ] && [ "$(cmdpart)" = 'ps aux \| grep x \| open \| fixed \|' ] && ok "a '|' in the command is escaped: it cannot add or forge a column (5 bare pipes, 4 cells)" || bad "pipe: rc=$rc bare=$bare last=[$last]"
base; run --cmd 'grep "a\|b" f' "pipe-gate-guard.sh" "bre alternation" "open"; [ "$(cmdpart)" = 'grep "a\\\|b" f' ] && ok "a '\\|' already in the command: its backslash doubled, then the pipe escaped (an odd run: GitHub keeps the cell; decoding is the reverse)" || bad "bre pipe: cmd=[$(cmdpart)]"
UPW="adm""in:hun""ter2"; TOK="gh""p_aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW3xY5"; AKI="AK""IAZ7QW3RT5YU8IOP2A"; B64="Zm9vYmFyQmF6MTIzNDU2""Nzg5MGFiY2RlZmdoaWo="
HEX32="fedcba9876543210""fedcba9876543210"; SHA40="0123456789abcdef0123456789abcdef01234567"
SECRETCMD="curl -H \"Authorization: Basic dXNlcjpwYXNz\" -H \"X-Auth: Bearer qwertyuiop123\" -u $UPW https://bob:s3cretpw@git.example.com/r -H \"Authorization: Bearer abcDEF123ghiJKL456\" --token toklive123 PASSWORD=pa55w0rd TOKEN=\$TOKEN_VAR api_key: \"zzz111\" $TOK $AKI mail me@example.com ssh 10.1.2.3 hex $HEX32 sha $SHA40 b64 $B64 uuid 123e4567-e89b-12d3-a456-426614174000 bw get password vault-item"
base; run --cmd "$SECRETCMD" "bw-output-guard.sh" "it blocked a curl" "open"; rc=$?; got=$(cmdpart)
[ "$rc" = 0 ] || got="(not written) $SECRETCMD"   # nothing written proves no redaction: every check below must then fail
[ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "a command holding secrets, an e-mail and a private address is written (redacted), not refused" || bad "secrets: rc=$rc err=[$(cat "$T/err")]"
for s in dXNlcjpwYXNz qwertyuiop123 hunter2 s3cretpw abcDEF123ghiJKL456 toklive123 pa55w0rd zzz111 "$TOK" "$AKI" me@example.com 10.1.2.3 "$HEX32" "$B64"; do
  case "$got" in *"$s"*) bad "not redacted: [${s:0:12}…] in [$got]" ;; *) ok "redacted: ${s:0:6}…" ;; esac
done
for k in 'TOKEN=$TOKEN_VAR' "$SHA40" 123e4567-e89b-12d3-a456-426614174000 'bw get password vault-item' 'https://[REDACTED]@git.example.com/r' 'Authorization: Bearer [REDACTED]'; do
  case "$got" in *"$k"*) ok "kept: ${k:0:30}" ;; *) bad "lost: [$k] in [$got]" ;; esac
done
printf '%s\n' "-----BEGIN OPENSSH PRIVATE KEY-----" "b3BlbnNzaC1rZXktdjEAAAAA" "-----END OPENSSH PRIVATE KEY-----" "echo after" > "$T/pem.txt"
base; run --cmd-file "$T/pem.txt" "bw-output-guard.sh" "a key in a heredoc" "open"; [ "$(cmdpart)" = '[REDACTED]⏎echo after' ] && ok "a private key block is redacted whole" || bad "pem: cmd=[$(cmdpart)]"
base; run --cmd 'cat /home/someuser/Projects/x/a.txt /home/other; ls /home/x/' "grep-scope-guard" "home" "open"; [ "$(cmdpart)" = 'cat ~/Projects/x/a.txt ~; ls ~/' ] && ok "/home/<user>/ is written ~/ (and a bare /home/<user> is ~)" || bad "home: cmd=[$(cmdpart)]"
base; run --cmd "echo $(printf 'x%.0s' $(seq 1000))" "grep-scope-guard" "long" "open"; rc=$?; got=$(cmdpart)
[ "$rc" = 0 ] && [ "$(printf '%s' "$got" | tr -cd x | wc -c)" = 595 ] && case "$got" in *'…[cut: 405 more characters]') true ;; *) false ;; esac && ok "the command is capped at 600 characters with a visible cut mark naming what was cut" || bad "cap: rc=$rc tail=[${got: -40}]"
base; run --cmd 'echo a; closed: done 2026-12-01; fixed: abc1234 2026-12-01; due: 2026-12-30 lane-z; b' "grep-scope-guard" "marks in a command" "open"; rc=$?
run --count; [ "$rc" = 0 ] && [ "$(cat "$T/out")" = "shipped=0 since=all marked=0 rows=2 dated=0 closed=0" ] && ok "mark-shaped text in a command cannot forge a fixed, due or closed mark (--count sees none)" || bad "forged marks: rc=$rc out=[$(cat "$T/out")] row=[$(tail -n 1 "$T/fx/file")]"
run --closed "marks in a command" 'by design'; rc=$?; [ "$rc" = 0 ] && ok "…and that row can still be closed (it is not read as closed already)" || bad "close after forged: rc=$rc err=[$(cat "$T/err")]"
base; run --cmd-lost "the session was compacted before the row" "bw-output-guard" "it blocked x" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | bw-output-guard | it blocked x; cmd: lost (the session was compacted before the row) | open |' ] && ok "--cmd-lost: the gap is written on the row, 'cmd: lost (<reason>)'" || bad "cmd-lost: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
for rs in '' '   ' 'a | b' 'a; due: 2026-12-30 x' $'two\nlines' "$(printf 'r%.0s' $(seq 201))"; do
  base; run --cmd-lost "$rs" "bw-output-guard" "it blocked x" "open"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'reason' "$T/err" || { bad "lost reason [${rs:0:20}]: rc=$rc err=[$(cat "$T/err")]"; continue; }
  ok "a --cmd-lost reason that is empty, blank, holds '|', ';' or a line break, or is over 200: 22, no call [${rs:0:12}]"
done
base; run "xreview" "it timed out" "open"; rc=$?; [ "$rc" = 0 ] && ! grep -q 'cmd:' "$T/fx/file" && ok "a row of a tool that is not a guard or hook needs no command (unchanged)" || bad "non-guard: rc=$rc"
base; run --cmd 'xreview --pr o/r#1 q' "xreview" "it timed out" "open"; rc=$?; [ "$rc" = 0 ] && [ "$(cmdpart)" = 'xreview --pr o/r#1 q' ] && ok "…and may carry one" || bad "non-guard with cmd: rc=$rc"
base; run --dry-run --cmd 'ls -la' "bw-output-guard.sh" "it blocked ls" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 0 ] && grep -qxF '| 2026-12-01 10:00 PST | bw-output-guard.sh | it blocked ls; cmd: ls -la | open |' "$T/out" && ok "--dry-run --cmd: the row shown, nothing sent" || bad "dry cmd: rc=$rc out=[$(cat "$T/out")]"
# a row file: a guard's row must carry a cmd: field (written by hand, not redacted: gitleaks is its backstop)
base; printf '%s\n' '| 2026-12-01 | memory-secret-guard.sh | it blocked y | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'line 1' "$T/err" && grep -q 'cmd:' "$T/err" && ok "a row file's guard row without a cmd: field: refused (22) naming the line, no call" || bad "rowfile guard: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | a tool | it blocked y | open |' '| 2026-12-01 | memory-secret-guard.sh | it blocked y; cmd: echo hi | open |' '| 2026-12-01 | no-valuables hook | it blocked z; cmd: lost (gone) | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "a row file whose guard rows carry cmd: (or cmd: lost (…)) is taken" || bad "rowfile guard ok: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | a reviewer | the guard blocked y | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?; [ "$rc" = 0 ] && ok "the rule reads the tool cell only (a guard named in what happened does not trigger it)" || bad "rowfile what cell: rc=$rc"
# gitleaks over the row text whenever a row carries a cmd: field (stub on PATH; then the real one when the host has it)
rm -f "$T/fx/gl.calls" "$T/fx/gl.saw"; base; XPATH="$GL" STUB_GL_RC=42 run --cmd 'echo hi' "bw-output-guard.sh" "it blocked echo" "open"; rc=$?
[ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'gitleaks flags' "$T/err" && ok "gitleaks flags the row text: refused (22), nothing sent, said by name" || bad "gl leak: rc=$rc err=[$(cat "$T/err")]"
grep -q 'cmd: echo hi' "$T/fx/gl.saw" 2>/dev/null && grep -q '^dir ' "$T/fx/gl.calls" && grep -q -- '--exit-code 42' "$T/fx/gl.calls" && ok "…gitleaks scanned the row text itself (gitleaks dir, --exit-code 42)" || bad "gl saw: [$(cat "$T/fx/gl.saw" 2>/dev/null)] calls=[$(cat "$T/fx/gl.calls" 2>/dev/null)]"
base; XPATH="$GL" STUB_GL_RC=1 run --cmd 'echo hi' "bw-output-guard.sh" "it blocked echo" "open"; rc=$?
[ "$rc" = 3 ] && [ ! -e "$T/fx/calls" ] && grep -q 'gitleaks could not scan' "$T/err" && ok "gitleaks failing (not a finding): 3, nothing sent (fails closed)" || bad "gl error: rc=$rc err=[$(cat "$T/err")]"
base; XPATH="$GL" STUB_GL_RC=0 run --cmd 'echo hi' "bw-output-guard.sh" "it blocked echo" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ! grep -q 'gitleaks not on PATH' "$T/err" && ok "gitleaks clean: written" || bad "gl clean: rc=$rc"
rm -f "$T/fx/gl.calls"; base; XPATH="$GL" STUB_GL_RC=42 run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/fx/gl.calls" ] && ok "a row with no cmd: field is not scanned (non-guard rows unchanged)" || bad "gl non-cmd: rc=$rc"
base; printf '%s\n' '| 2026-12-01 | memory-secret-guard.sh | it blocked y; cmd: echo hi | open |' > "$T/rows.md"; XPATH="$GL" STUB_GL_RC=42 run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "a row file's cmd: row is scanned too" || bad "gl rowfile: rc=$rc"
if [ -n "$REALGL" ]; then
  mkdir -p "$T/glreal"; ln -sf "$REALGL" "$T/glreal/gitleaks"
  base; printf '%s\n' "| 2026-12-01 | memory-secret-guard.sh | it blocked y; cmd: curl -H \"Authorization: token $TOK\" x | open |" > "$T/rows.md"; XPATH="$T/glreal" run --row-file "$T/rows.md"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'gitleaks flags' "$T/err" && ok "real gitleaks: an unredacted token in a hand-written row: refused (22), nothing sent" || bad "real gl leak: rc=$rc err=[$(cat "$T/err")]"
  base; XPATH="$T/glreal" run --cmd "curl -H \"Authorization: token $TOK\" x" "bw-output-guard.sh" "it blocked curl" "open"; rc=$?
  [ "$rc" = 0 ] && ! grep -qF "$TOK" "$T/fx/file" && ok "real gitleaks: the same token through --cmd is redacted first, and the row passes" || bad "real gl redacted: rc=$rc err=[$(cat "$T/err")]"
  base; printf '%s\n' "| 2026-12-01 | memory-secret-guard.sh | it blocked y; cmd: curl -H \"Authorization: token $TOK\" x # gitleaks:allow | open |" > "$T/rows.md"; XPATH="$T/glreal" run --row-file "$T/rows.md"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "real gitleaks: a 'gitleaks:allow' comment inside the row does not silence the scan" || bad "real gl allow: rc=$rc err=[$(cat "$T/err")]"
else echo "SKIP: no gitleaks on this host: the real-scanner checks did not run"; fi
# argument shapes: 22 before any call
base; for args in '--cmd' '--cmd-file' '--cmd-lost' "--cmd||bw-guard|w|open" "--cmd|a|--cmd-lost|b|bw-guard|w|open" "--cmd|a|--cmd-file|$T/heredoc.txt|bw-guard|w|open" \
    "--cmd|a|--row-file|$T/rows.md" "--cmd|a|--shipped|k|abc1234" "--cmd-lost|r|--count" "--cmd-file|$T/nope.txt|bw-guard|w|open" "--cmd|   |bw-guard|w|open"; do
  IFS='|' read -r -a av <<< "$args"; run "${av[@]}"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] || { bad "args [$args]: rc=$rc err=[$(cat "$T/err")]"; continue; }
  ok "22, no call: [${args//$T/…}]"
done
ln -sf "$T/heredoc.txt" "$T/heredoc.link"; base; run --cmd-file "$T/heredoc.link" "bw-guard" "w" "open"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--cmd-file through a symlink: 22, no call" || bad "cmd-file link: rc=$rc"
head -c 1100000 /dev/zero | tr '\0' 'a' > "$T/big.txt"; base; run --cmd-file "$T/big.txt" "bw-guard" "w" "open"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'over 1 MiB' "$T/err" && ok "--cmd-file over 1 MiB: 22, no call" || bad "big cmd file: rc=$rc err=[$(cat "$T/err")]"
# 19. the Lane column (Flow 630329cd): a lane per row, before Fix (every reader takes the LAST cell as the fix), and
#     --count --by-lane for the plan's per-lane burn-down. Open = the Fix cell names none of closed, shipped, fixed,
#     merged, done (whole word, any case): the plan's own fleet rule, so the lanes sum to its fleet total.
lbase() { printf '# Ledger\n\n| Date | Tool | What happened | Lane | Fix |\n|---|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | alpha | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; rm -f "$T/fx/calls" "$T/fx/puts" "$T/fx/message" "$T/fx/race" "$T/fx/branch"; }
LROW='| 2026-12-01 10:00 PST | the tool | it blocked a read | example-lane | open |'
lbase; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = "$LROW" ] && head -n 5 "$T/fx/file" | cmp -s - "$T/fx/base" && ok "a ledger with a Lane column: the new row carries the filer's lane before the fix" || bad "lane row: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
# the lane never comes from the host: no WHO is the literal fleet (no tmux, no hostname); a WHO that is not a lane
# name (^[a-z0-9][a-z0-9-]{0,31}$) is refused (22), never reduced to one; the public and personal-data checks see the
# row WITH its lane (this repository is public)
mkdir -p "$T/hn"; printf '#!/usr/bin/env bash\necho leaky-host.example.lan\n' > "$T/hn/hostname"; chmod +x "$T/hn/hostname"
lbase; WHO="" ASKWHO="" XPATH="$T/hn" run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | fleet | open |' ] && ! grep -q leaky "$T/fx/file" && ok "no WHO: the lane is fleet, never the host's name" || bad "lane from host: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"
lbase; WHO="" ASKWHO="ask-lane" run "the tool" "it blocked a read" "open"; [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | ask-lane | open |' ] && ok "ASK_WHO when DREAMTEAM_FRICTION_WHO is empty" || bad "ask lane: [$(tail -n 1 "$T/fx/file")]"
for w in some.host.name Lead@somehost x_y Upper-lane -lead "$(printf 'a%.0s' $(seq 33))" 'ev il'; do
  lbase; WHO="$w" run "the tool" "it blocked a read" "open"; rc=$?
  [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'not a lane name' "$T/err" || { bad "bad WHO [$w]: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"; continue; }
  ok "a WHO that is not a lane name is refused (22), nothing sent: [${w:0:12}]"
done
lbase; WHO="$(printf 'a%.0s' $(seq 32))" run "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 0 ] && ok "a 32-character lane name is taken" || bad "32 chars: rc=$rc err=[$(cat "$T/err")]"
printf '#!/usr/bin/env bash\ncat -- "${!#}" >> "$FX/pd.saw"; echo "PD-SCAN ok · 0 hits"\n' > "$T/pdsaw"; chmod +x "$T/pdsaw"
lbase; rm -f "$T/fx/pd.saw"; PDSCAN="$T/pdsaw" run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && grep -qxF "$LROW" "$T/fx/pd.saw" && ok "the personal-data pass sees the row with its Lane cell" || bad "pd saw: rc=$rc [$(cat "$T/fx/pd.saw" 2>/dev/null)]"
lbase; run "the tool" "it blocked a read" "open"; WHO=other-lane run "the tool" "it blocked a read" "fixed elsewhere"; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && ok "the same incident filed by another lane: still the same row (4); the lane is not part of the incident" || bad "lane dup: rc=$rc puts=$(puts)"
lbase; printf '%s\n' '| 2026-12-01 | tool one | first | open |' '| 2026-12-01 | a \| b | second | fixed |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 2 "$T/fx/file" | head -1)" = '| 2026-12-01 | tool one | first | example-lane | open |' ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | a \| b | second | example-lane | fixed |' ] && ok "a row file's four-cell rows get the filer's lane before the fix (an escaped pipe is not a cell break)" || bad "lane row file: rc=$rc $(tail -n 2 "$T/fx/file")"
base; run "the tool" "it blocked a read" "open"; [ "$(tail -n 1 "$T/fx/file")" = "$ROW" ] && ok "a ledger with no Lane column yet: the row stays four cells" || bad "old shape: [$(tail -n 1 "$T/fx/file")]"
# the Lane column beside the cmd: field (section 18): the lane goes before Fix, never inside an escaped '\|' of the command
lbase; run --cmd 'ps aux | grep x | open | fixed |' "pipe-gate-guard.sh" "it blocked a pipe" "open"; rc=$?
last=$(tail -n 1 "$T/fx/file"); bare=$(printf '%s' "$last" | sed 's/\\|//g' | tr -cd '|' | wc -c)
[ "$rc" = 0 ] && [ "$last" = '| 2026-12-01 10:00 PST | pipe-gate-guard.sh | it blocked a pipe; cmd: ps aux \| grep x \| open \| fixed \| | example-lane | open |' ] && [ "$bare" = 6 ] && ok "a guard row with --cmd holding '|' in a ledger with a Lane column: the lane before Fix, the command whole (6 bare pipes, 5 cells)" || bad "lane+cmd: rc=$rc bare=$bare last=[$last]"
lbase; run --cmd-lost "the session was compacted" "bw-output-guard" "it blocked x" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | bw-output-guard | it blocked x; cmd: lost (the session was compacted) | example-lane | open |' ] && ok "--cmd-lost in a ledger with a Lane column: the gap and the lane both written" || bad "lane+lost: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"
lbase; printf '%s\n' '| 2026-12-01 | memory-secret-guard.sh | it blocked y; cmd: a \| b | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | memory-secret-guard.sh | it blocked y; cmd: a \| b | example-lane | open |' ] && ok "a row file's guard row with its cmd: field gets its lane before Fix" || bad "lane+rowfile cmd: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"

# round 3 on PR 544: ONE ledger parser for every path (row mode, the migration, --by-lane)
# row mode refuses a file it cannot read as one ledger: an adjacent table, a second header, a bad separator
printf '%s\n' lane-one ops-two lead > "$T/lanes.txt"
nowrite() { [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base"; }
base; printf '%s\n' '| Name | Count |' '|---|---|' '| apples | 3 |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && ok "row mode, a second table right under the ledger: 22, nothing written" || bad "adjacent table: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '\n%s\n%s\n%s\n' '| Name | Count |' '|---|---|' '| apples | 3 |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && ok "row mode, a second table after a blank line: 22, nothing written" || bad "table after blank: rc=$rc puts=$(puts)"
base; printf '%s\n' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "row mode, a second ledger header right under the table: 22, said" || bad "adjacent dup header: rc=$rc err=[$(cat "$T/err")]"
base; printf '\nProse.\n\n%s\n%s\n' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "row mode, a second (empty) ledger after prose: 22, said" || bad "dup header after prose: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'separator' "$T/err" && ok "row mode, a separator of 3 cells under a 4-cell header: 22, said" || bad "narrow separator: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '|---|---|---|---|' '| 2026-11-29 | t | w | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 6: a separator line inside the ledger table' "$T/err" && ok "row mode, a separator line inside the table: 22, named as a separator" || bad "sep inside: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n| 2026-11-01 | t | w | fixed |\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 3: a dated row before the ledger header' "$T/err" && ok "row mode, a dated row before the ledger header: 22, named" || bad "dated before header: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '| alpha | beta | gamma | delta |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 6: a table line with no date inside the ledger' "$T/err" && ok "row mode, an undated table line inside the ledger (no separator): ambiguity, 22, never filed past as a misfit" || bad "undated in table: rc=$rc err=[$(cat "$T/err")]"
# the trade: row mode tolerates misfits (warns, files) but not ambiguity (refuses)
base; printf '%s\n' '| 2026-11-29 | t | w | x | fixed |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -q '1 existing row(s) do not fit the ledger; run --migrate-lane --dry-run (first lines: 6)' "$T/err"; } \
  && ok "row mode, one misfit row elsewhere: filed, one warning naming it" || bad "row on misfit ledger: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-11-29 | t | w | x | fixed |' '|2026-11-28|t|compact|open|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -q '2 existing row(s) do not fit the ledger; run --migrate-lane --dry-run (first lines: 6,7)' "$T/err" \
  && [ "$(sed -n 8p "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | open |' ] && [ "$(wc -l < "$T/fx/file")" = 8 ]; } \
  && ok "row mode, two misfit rows and a clean new row: filed after the last table line, one warning (lines 6,7)" || bad "two misfits: rc=$rc err=[$(cat "$T/err")] file=[$(tail -n 3 "$T/fx/file")]"
base; printf '%s\n' '| 2026-11-29 | t | w | x | fixed |' '|2026-11-28|t|compact|open|' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "row mode, the same two misfits plus a duplicate header: 22, nothing written" || bad "misfits+dup: rc=$rc err=[$(cat "$T/err")]"
# the --cmd encoder: k backslashes before a | (k = 0..3) stay inside ONE cell (GitHub parity) and decode back exactly
rtcheck() { python3 -I -c '
import re, sys
row, raw = sys.argv[1], sys.argv[2]
n = 0; b = 0
for c in row:
    if c == "|" and b % 2 == 0: n += 1
    b = b + 1 if c == "\\" else 0
enc = row.split("; cmd: ", 1)[1].rsplit(" | ", 1)[0]
dec = re.sub(r"(\\+)\|", lambda m: "\\" * ((len(m.group(1)) - 1) // 2) + "|", enc)
sys.exit(0 if n == 5 and dec == raw else 1)' "$1" "$2"; }
for k in 0 1 2 3; do
  raw="x$(printf '%*s' "$k" '' | tr ' ' '\\')|y"
  base; run --cmd "$raw" "pipe-gate-guard.sh" "k=$k" "open"; rc=$?
  [ "$rc" = 0 ] && rtcheck "$(tail -n 1 "$T/fx/file")" "$raw" && ok "--cmd round trip, $k backslash(es) before a pipe: one cell, decodes back" || bad "cmd k=$k: rc=$rc row=[$(tail -n 1 "$T/fx/file")]"
done
# row mode checks the rows it writes with the ledger's own rule, from both entry paths
base; printf '%s\n' '| 2026-12-01 | t | w | open|follow-up |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && ok "a row file's row with an unspaced pipe (five cells on GitHub): 22, nothing written" || bad "rowfile open|follow-up: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | t | w | x | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && ok "a row file's five-cell row (it would become six): 22, nothing written" || bad "rowfile 5 cells: rc=$rc puts=$(puts)"
base; printf '%s\n' '| sometime | t | w | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && ok "a row file's undated row: 22, nothing written" || bad "rowfile undated: rc=$rc puts=$(puts)"
base; run "the tool" "it blocked a read" 'a\\|b'; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | a\\\|b |' ] && ok "a pipe after an even run of backslashes is escaped (a\\\\|b -> a\\\\\\|b)" || bad "parity: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"
# the round trip: what row mode writes, the migration takes
base; run 'x | y' 'a\\|b and \| here' 'open|follow-up'; rc=$?
run --migrate-lane --lanes "$T/lanes.txt"; rc2=$?
{ [ "$rc" = 0 ] && [ "$rc2" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | x \| y | a\\\|b and \| here | fleet | open\|follow-up |' ]; } \
  && ok "round trip, three arguments: row mode writes, the migration accepts it (Lane before Fix)" || bad "round trip args: rc=$rc/$rc2 last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-02 | t | w \| v | fixed in a\\\|b |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
run --migrate-lane --lanes "$T/lanes.txt"; rc2=$?
{ [ "$rc" = 0 ] && [ "$rc2" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-02 | t | w \| v | fleet | fixed in a\\\|b |' ]; } \
  && ok "round trip, a row file: row mode writes, the migration accepts it" || bad "round trip rowfile: rc=$rc/$rc2 last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
lbase; run 'x | y' 'it blocked a read' 'open'; rc=$?
run --migrate-lane --lanes "$T/lanes.txt"; rc2=$?
[ "$rc" = 0 ] && [ "$rc2" = 4 ] && ok "round trip into a Lane table: the migration finds nothing to do (4)" || bad "round trip lane: rc=$rc/$rc2 err=[$(cat "$T/err")]"
# the migration: a second ledger anywhere, and every diagnostic kept
base; printf '\nProse.\n\n%s\n%s\n' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'line 9: a second ledger header' "$T/err" && ok "migration: an empty second ledger after prose: 22, no PUT, line 9 named" || bad "migrate dup after prose: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n\n%s\n%s\n' '| 2026-12-06 | t | short |' 'Prose.' '| 2026-12-20 | x | y | z |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q '^line 6: 3 cells' "$T/err" && grep -q '^line 9: a dated row after the ledger table' "$T/err"; } \
  && ok "migration: a bad row AND a later structural problem are both named (one pass)" || bad "both diagnostics: rc=$rc err=[$(cat "$T/err")]"
# --by-lane reads rows with the same trimmed parser
lbase; printf '%s\n' '| 2026-12-01 | t | w | alpha | fixed |   ' '| 2026-12-02 | t | w | beta | open |	' '| 2026-12-03 | t | w | gamma | fixed |	 ' '| 2026-12-04 | t | w | delta | open |  ' >> "$T/fx/file"; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c .lanes "$T/out" 2>/dev/null)" = '{"beta":1,"delta":1}' ] && ok "--by-lane: closed and open five-cell rows with trailing spaces and tabs read right" || bad "by-lane trailing blanks: rc=$rc out=[$(cat "$T/out")]"
lbase; printf '%s\n' '| 2026-12-01 | t | w | alpha | open |' '| 2026-12-02 | t | w | x | y | beta | open |' >> "$T/fx/file"; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c '[.lanes, .unparsed]' "$T/out" 2>/dev/null)" = '[{"alpha":1},1]' ] && ok "--by-lane: a row the parser cannot read is counted as unparsed, in no lane" || bad "by-lane unparsed: rc=$rc out=[$(cat "$T/out")]"
base; printf '%s\n' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; run --count --by-lane; rc=$?
[ "$rc" = 3 ] && grep -q 'second ledger header' "$T/err" && ok "--by-lane on a ledger that does not parse: 3, nothing counted" || bad "by-lane struct: rc=$rc err=[$(cat "$T/err")]"

# --count --by-lane
bbase() { lbase; printf '%s\n' \
  '| 2026-12-01 | t1 | w1 | alpha | open |' \
  '| 2026-12-02 | t2 | w2 | alpha | open; due: 2026-12-21 beta |' \
  '| 2026-12-03 | t3 | w3 | alpha | Fixed in PR 12 |' \
  '| 2026-12-04 | t4 | w4 | gamma | open; closed: a duplicate 2026-12-05 |' \
  '| 2026-12-05 | t5 | w5 | Bad Lane! | open |' \
  '| 2026-12-06 | t6 | w6 | open, an old copy of the script wrote this |' \
  '| 2026-12-07 | t7 | w7 | alpha | prefixed text, still open |' \
  '| 2026-12-08 | t8 | w8 | delta | MERGED |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
bbase; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c .lanes "$T/out" 2>/dev/null)" = '{"alpha":2,"beta":1,"fleet":2}' ] && ok "--by-lane: open rows per lane (a due owner first, else the Lane cell, else fleet); the five words close a row" || bad "by lane: rc=$rc out=[$(cat "$T/out")] err=[$(cat "$T/err")]"
[ "$(jq -r '.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T")' "$T/out" 2>/dev/null)" = true ] && [ "$(jq -r '.main | test("^[0-9a-f]{40}$")' "$T/out" 2>/dev/null)" = true ] && ok "…with the time read and main's blob sha" || bad "by lane fields: [$(cat "$T/out")]"
[ "$(jq '[.lanes[]] | add' "$T/out" 2>/dev/null)" = "$(grep -E '^\| 20' "$T/fx/file" | awk -F' \\| ' '{ f = $NF; sub(/ \|$/, "", f); if (tolower(f) !~ /(^|[^a-z0-9_])(closed|shipped|fixed|merged|done)([^a-z0-9_]|$)/) n++ } END { print n }')" ] && ok "the lanes sum to the fleet count of open rows" || bad "sum: $(jq '[.lanes[]] | add' "$T/out" 2>/dev/null)"
[ "$(puts)" = 0 ] && ok "--by-lane writes nothing to GitHub" || bad "by lane put: $(puts)"
bbase; mkdir -p "$T/state"; run --count --by-lane --out "$T/state/sub/by-lane.json"; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c .lanes "$T/state/sub/by-lane.json" 2>/dev/null)" = '{"alpha":2,"beta":1,"fleet":2}' ] && [ "$(ls -A "$T/state/sub")" = by-lane.json ] && ok "--out: the file written whole (its directory made), no temporary left beside it" || bad "out file: rc=$rc ls=[$(ls -A "$T/state/sub" 2>/dev/null)] err=[$(cat "$T/err")]"
echo '{"lanes":{"old":9}}' > "$T/state/keep.json"; bbase; STUB_RAW=fail run --count --by-lane --out "$T/state/keep.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep.json")" = '{"lanes":{"old":9}}' ] && ok "a failed read: 3, the last good file is left as it was" || bad "out kept: rc=$rc [$(cat "$T/state/keep.json")]"
bbase; run --by-lane; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--by-lane without --count: 22" || bad "by-lane alone: rc=$rc"
bbase; run --count --out "$T/state/x.json"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--out without --by-lane: 22" || bad "out alone: rc=$rc"
bbase; run --count; [ "$(cat "$T/out")" = "shipped=0 since=all marked=0 rows=9 dated=1 closed=1" ] && ok "--count without --by-lane: the old line, unchanged" || bad "plain count: [$(cat "$T/out")]"

# the buckets (Flow 127a0b36): by_lane and fleet, {rows, shipped, closed, dated, unmarked}: ONE bucket per row by the
# marks this script writes in the Fix cell, first match shipped, closed, dated, else unmarked; the lane by the same rule
# as "lanes"; taken_at = at (the plan's /finish reader takes taken_at, by_lane and fleet)
kbase() { lbase; printf '%s\n' \
  '| 2026-12-01 | t1 | w1 | alpha | open |' \
  '| 2026-12-02 | t2 | w2 | alpha | open; due: 2026-12-21 beta |' \
  '| 2026-12-02 | t3 | w3 | alpha | open; due: 2026-12-21 beta (it waits; no |' \
  '| 2026-12-03 | t4 | w4 | alpha | open; fixed: abc1234 2026-12-04 |' \
  '| 2026-12-03 | t5 | w5 | alpha | open; due: 2026-12-21 beta (it waits); fixed: some-org/a.repo@abcdef1 2026-12-04 |' \
  '| 2026-12-04 | t6 | w6 | gamma | open; closed: a duplicate 2026-12-05 |' \
  '| 2026-12-04 | t7 | w7 | alpha | open; due: 2026-12-20 gamma (why); closed: moot 2026-12-06 |' \
  '| 2026-12-05 | t8 | w8 | gamma | open; closed: by hand 2026-12-05; fixed: abc1234 2026-12-06 |' \
  '| 2026-12-06 | t9 | w9 | an old copy of the script wrote this |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
bk() { jq -c "$1 | [.rows, .shipped, .closed, .dated, .unmarked]" "$T/out" 2>/dev/null; }
kbase; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c '.by_lane | keys' "$T/out" 2>/dev/null)" = '["alpha","beta","fleet","gamma"]' ] && [ "$(bk .by_lane.alpha)" = '[4,1,0,0,3]' ] && [ "$(bk .by_lane.fleet)" = '[1,0,0,0,1]' ] \
  && ok "buckets: rows with no mark are unmarked, a fixed mark is shipped, in the Lane cell's lane (fleet without one)" || bad "buckets alpha/fleet: rc=$rc out=[$(jq -c . "$T/out" 2>/dev/null)] err=[$(cat "$T/err")]"
[ "$(bk .by_lane.beta)" = '[2,1,0,1,0]' ] && ok "buckets: a due mark is dated, in its owner's lane; dated and then fixed is shipped, once" || bad "buckets beta: $(bk .by_lane.beta)"
[ "$(bk .by_lane.gamma)" = '[3,1,2,0,0]' ] && ok "buckets: closed before dated, shipped before closed" || bad "buckets gamma: $(bk .by_lane.gamma)"
[ "$(bk .fleet)" = '[10,3,2,1,4]' ] && [ "$(jq '[.by_lane[] | .rows == .shipped + .closed + .dated + .unmarked] | all' "$T/out" 2>/dev/null)" = true ] && ok "buckets: fleet is the lanes' sum, and every row is in exactly one bucket" || bad "buckets fleet: $(bk .fleet)"
[ "$(jq '.taken_at == .at and (.at | type) == "string"' "$T/out" 2>/dev/null)" = true ] && ok "buckets: taken_at is the count's own time" || bad "taken_at: [$(jq -c '[.at, .taken_at]' "$T/out" 2>/dev/null)]"
[ "$(jq -c .lanes "$T/out" 2>/dev/null)" = '{"alpha":2,"beta":1,"fleet":1}' ] && ok "buckets: the open rows per lane are what they were" || bad "buckets lanes: [$(jq -c .lanes "$T/out" 2>/dev/null)]"
# a reopened row (--reopen, #709) is bucketed by what follows its last "reopened:" mark, as is_open reads it: a shipped
# row reopened is unmarked, a closed row reopened and then dated is dated; never open and shipped at once
kbase; printf '%s\n' \
  '| 2026-12-07 | t10 | w10 | zeta | open; fixed: abc1234 2026-12-04; reopened: the fix did not hold 2026-12-05 |' \
  '| 2026-12-07 | t11 | w11 | zeta | open; closed: moot 2026-12-01; reopened: not moot 2026-12-02; due: 2026-12-21 zeta |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"
run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(bk .by_lane.zeta)" = '[2,0,0,1,1]' ] && [ "$(jq -c .lanes.zeta "$T/out" 2>/dev/null)" = 2 ] \
  && ok "buckets: a reopened row counts by the marks after its reopening (shipped then reopened is unmarked), and is open" || bad "buckets reopened: rc=$rc zeta=$(bk .by_lane.zeta) lanes=[$(jq -c .lanes "$T/out" 2>/dev/null)]"
# what looks like a mark and is none: free text, a sha too short, too long or not hex, no date, no owner, a mark not
# after "; ", a mark quoted in What happened, and an undone due
nbase() { lbase; for f in 'Fixed in PR 12' 'open; fixed: abc123 2026-12-04' "open; fixed: $(printf 'a%.0s' $(seq 41)) 2026-12-04" 'open; fixed: abcdefg 2026-12-04' 'open; fixed: abc1234 someday' \
    'open; due: soon beta' 'open; due: 2026-12-21' 'open, due: 2026-12-21 beta' 'open; closed: 2026-12-04' 'open; closed: a duplicate' 'was closed: a duplicate 2026-12-04'; do n=$((${n:-0} + 1)); printf '| 2026-12-01 | n%s | w | nomark | %s |\n' "$n" "$f"; done >> "$T/fx/file"
  printf '%s\n' '| 2026-12-01 | q1 | it wrote; fixed: abc1234 2026-12-04 | nomark | open |' '| 2026-12-01 | q2 | it wrote; closed: moot 2026-12-04; due: 2026-12-05 beta | nomark | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
nbase; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(bk .by_lane.nomark)" = '[13,0,0,0,13]' ] && ok "buckets: what is not a mark in the Fix cell counts as no mark (13 shapes)" || bad "buckets nomark: rc=$rc $(bk .by_lane.nomark) err=[$(cat "$T/err")]"
lbase; printf '%s\n' "| 2026-12-01 | s1 | w | m | open; fixed: $(printf 'a%.0s' $(seq 40)) 2026-12-04 |" '| 2026-12-01 | s2 | w | m | open; fixed: abc12345 (see notes); fixed: def5678 2026-12-04; more text |' '| 2026-12-01 | s3 | w | m | ; closed: moot 2026-12-04; more text |' '| 2026-12-01 | s4 | w | m | ; due: 2026-12-05 m |' >> "$T/fx/file"; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(bk .by_lane.m)" = '[4,2,1,1,0]' ] && ok "buckets: a 40-hex sha, a second fixed mark, text after a mark and an empty Fix before one are read" || bad "buckets marks: rc=$rc $(bk .by_lane.m)"
lbase; printf '%s\n' '| 2026-12-02 | t | w | x | y | beta | open; fixed: abc1234 2026-12-04 |' >> "$T/fx/file"; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c '[.unparsed, .fleet.rows, (.by_lane | keys)]' "$T/out" 2>/dev/null)" = '[1,1,["alpha"]]' ] && ok "buckets: a row the parser cannot read is unparsed, in no bucket" || bad "buckets unparsed: rc=$rc [$(jq -c . "$T/out" 2>/dev/null)]"
printf '# L\n\n| Date | Tool | What happened | Lane | Fix |\n|---|---|---|---|---|\n' > "$T/fx/file"; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(bk .fleet)" = '[0,0,0,0,0]' ] && [ "$(jq -c '[.lanes, .by_lane]' "$T/out" 2>/dev/null)" = '[{},{}]' ] && ok "buckets: an empty ledger is zeros, not nulls" || bad "buckets empty: rc=$rc [$(jq -c . "$T/out" 2>/dev/null)]"
kbase; run --count --by-lane; b=$(jq -r '.fleet | "\(.rows) \(.shipped)"' "$T/out" 2>/dev/null); run --count
[ "$b" = "$(sed -E 's/.*marked=([0-9]+) rows=([0-9]+).*/\2 \1/' "$T/out")" ] && ok "buckets: rows and shipped are --count's rows and marked on the same ledger" || bad "buckets vs count: [$b] [$(cat "$T/out")]"
kbase; run --count --by-lane --out "$T/state/buckets.json"; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c '.fleet.rows' "$T/state/buckets.json" 2>/dev/null)" = 10 ] && ok "buckets: --out writes them too" || bad "buckets out: rc=$rc"

# --migrate-lane: the one-time back-fill (and later, rows an old copy of the script wrote with four cells)
printf '%s\n' lane-one ops-two lead > "$T/lanes.txt"
mbase() { base; printf '%s\n' \
  '| 2026-12-01 | t | w1 | open; due: 2026-12-21 zed-lane |' \
  '| 2026-12-02 | t | w2 | open, ops-two takes it; lead agreed |' \
  '| 2026-12-03 | t | w3 | open, lane-onex said no |' \
  '| 2026-12-04 | a \| b | w4 | open |' >> "$T/fx/file"; printf '\nProse after the table.\n' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
mbase; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
printf '%s\n' '# Tooling friction ledger' '' '| Date | Tool | What happened | Lane | Fix |' '|---|---|---|---|---|' \
  '| 2026-11-30 | a tool | it misfired | fleet | fixed |' \
  '| 2026-12-01 | t | w1 | zed-lane | open; due: 2026-12-21 zed-lane |' \
  '| 2026-12-02 | t | w2 | ops-two | open, ops-two takes it; lead agreed |' \
  '| 2026-12-03 | t | w3 | fleet | open, lane-onex said no |' \
  '| 2026-12-04 | a \| b | w4 | fleet | open |' '' 'Prose after the table.' > "$T/want.md"
[ "$rc" = 0 ] && cmp -s "$T/fx/file" "$T/want.md" && [ "$(puts)" = 1 ] && ok "--migrate-lane: header, separator and every row get the Lane cell before Fix (due owner, else the first lane the fix names, else fleet); prose kept" || bad "migrate: rc=$rc err=[$(cat "$T/err")] diff=[$(diff "$T/want.md" "$T/fx/file" | head -6)]"
grep -q 'Lane column' "$T/fx/message" && ok "…one commit saying so" || bad "migrate message: [$(cat "$T/fx/message" 2>/dev/null)]"
run --migrate-lane --lanes "$T/lanes.txt"; rc=$?; [ "$rc" = 4 ] && [ "$(puts)" = 1 ] && ok "run again: nothing left to do (4), no second write" || bad "migrate twice: rc=$rc puts=$(puts)"
lbase; printf '%s\n' '| 2026-12-09 | t | w9 | open, lead has it |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/mid"
run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-09 | t | w9 | lead | open, lead has it |' ] && { head -n -1 "$T/fx/file" | cmp -s - <(head -n -1 "$T/fx/mid"); } && ok "a four-cell row an old copy wrote after the move: only that row gets its lane" || bad "straggler: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"
base; printf '\n%s\n\n%s\n' '| 2026-12-10 | t | after a blank line | open, lead |' '| 2026-12-11 | t | after another | fixed |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 0 ] && grep -qxF '| 2026-12-10 | t | after a blank line | lead | open, lead |' "$T/fx/file" && grep -qxF '| 2026-12-11 | t | after another | fleet | fixed |' "$T/fx/file" && [ "$(grep -c '^$' "$T/fx/file")" = 3 ] && ok "dated rows after a blank line inside the ledger (the real one has three) get their lane too; the blank lines stay" || bad "blank-split table: rc=$rc $(tail -n 4 "$T/fx/file")"
base; printf '%s\n' '| 2026-12-12 | t | three cells only, a damaged row |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'line 6' "$T/err" && grep -q '3 cells' "$T/err" && ok "a row with fewer than four cells refuses the whole migration (22, no PUT), the row named" || bad "short row: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# round 1 on PR 544: the header is validated and converted BEFORE any row, the rewrite stays in the ledger table, and
# a row whose cells do not match the header refuses the whole migration (22, no PUT), named
mhdr() {  # mhdr <header line> <separator line>: base's rows under another header spelling
  printf '# Tooling friction ledger\n\n%s\n%s\n| 2026-11-30 | a tool | it misfired | fixed |\n| 2026-12-01 | t | w1 | open, lead |\n' "$1" "$2" > "$T/fx/file"
  cp "$T/fx/file" "$T/fx/base"; rm -f "$T/fx/calls" "$T/fx/puts" "$T/fx/message" "$T/fx/race"; }
mwant() { printf '# Tooling friction ledger\n\n| Date | Tool | What happened | Lane | Fix |\n|---|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fleet | fixed |\n| 2026-12-01 | t | w1 | lead | open, lead |\n' > "$T/want2.md"; }
mwant
for hv in 'compact||Date|Tool|What happened|Fix|' 'spaced, trailing blanks|| Date | Tool | What happened | Fix |   ' 'mixed|| Date|Tool |What happened| Fix|'; do
  label=${hv%%|*}; h=${hv#*|}
  mhdr "$h" '|---|---|---|---|'; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?; cp "$T/fx/file" "$T/fx/after1"
  run --migrate-lane --lanes "$T/lanes.txt"; rc2=$?
  { [ "$rc" = 0 ] && cmp -s "$T/fx/after1" "$T/want2.md" && [ "$rc2" = 4 ] && [ "$(puts)" = 1 ] && cmp -s "$T/fx/file" "$T/fx/after1"; } \
    && ok "a $label ledger header: converted with the rows; a second run is byte-identical, 4, no second PUT" || bad "header $label: rc=$rc rc2=$rc2 puts=$(puts) diff=[$(diff "$T/want2.md" "$T/fx/after1" | head -4)]"
done
mhdr '| Date | Tool | What | Fix |' '|---|---|---|---|'; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'line 3: a ledger header this script does not know' "$T/err" && ok "an unsupported ledger header: 22, no PUT, said (as the header, not through the rows under it)" || bad "unsupported header: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
mhdr '| Date | Tool | What happened | Fix |' '|---|---|---|'; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'separator' "$T/err" && ok "a separator whose cells do not match the header: 22, no PUT" || bad "bad separator: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# a second table after the ledger (prose between): left byte for byte; one with a DATED row: ambiguous, 22, no PUT
base; printf '\nOther notes.\n\n| Name | Count |\n|---|---|\n| apples | 3 |\n' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 0 ] && tail -n 3 "$T/fx/file" | cmp -s - <(printf '| Name | Count |\n|---|---|\n| apples | 3 |\n') && grep -qxF '| 2026-11-30 | a tool | it misfired | fleet | fixed |' "$T/fx/file"; } \
  && ok "a second table after the ledger is left byte for byte; the ledger is migrated" || bad "second table: rc=$rc tail=[$(tail -n 3 "$T/fx/file")]"
base; printf '\nOther notes.\n\n| When | What | Who | Note |\n|---|---|---|---|\n| 2026-12-20 | x | y | z |\n' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'line 11' "$T/err" && ok "a dated row in a second table after the ledger: ambiguous, 22, no PUT, the line named" || bad "second table dated: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| sometime | t | an undated row | open |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'line 6' "$T/err" && grep -qi 'no date' "$T/err" && ok "an undated row inside the ledger: 22, no PUT, the row named" || bad "undated row: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | t | w | fixed in PR 12 | follow-up pending |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'line 6' "$T/err" && grep -q '5 cells' "$T/err" && ! grep -q 'fleet | follow-up' "$T/fx/file"; } && ok "an unescaped ' | ' in Fix (five cells under a four-column header): 22, no PUT, the row named; Lane never inside Fix" || bad "ambiguous fix: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-06 | t | two | pipes | here | open |' '| 2026-12-07 | t | fine | open |' '| 2026-12-08 | t | short |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q '2 problem(s) in the ledger' "$T/err" && grep -q '^line 6: ' "$T/err" && grep -q '^line 8: ' "$T/err" && ! grep -q '^line 7: ' "$T/err"; } && ok "every row that does not fit is named in ONE refusal, one line each (6 and 8, not 7), so the repair is one pass" || bad "bad rows listed: rc=$rc err=[$(cat "$T/err")]"
# ...and with no cap: 60 misfit rows, all 60 named
base; for i in $(seq 1 60); do printf '| 2026-12-%02d | t | w%d |\n' $(( (i % 28) + 1 )) "$i"; done >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(grep -c '^line [0-9]*: 3 cells' "$T/err")" = 60 ] && grep -q '^line 65: ' "$T/err" && ok "60 misfit rows: all 60 named, one line each, no cut" || bad "60 misfits: rc=$rc named=$(grep -c '^line [0-9]*: ' "$T/err")"
# round 2 on PR 544: every UNESCAPED pipe is a cell break (GitHub splits a code span too); only \| is literal
base; printf '%s\n' '| 2026-12-01 | t | w | open|follow-up |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q '^line 6: ' "$T/err" && ok "an unspaced pipe inside Fix (open|follow-up: five cells on GitHub): 22, no PUT, the row named" || bad "open|follow-up: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-02 |t| w | open |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q '^line 6: ' "$T/err" && ok "mixed internal spacing (|t|): 22, no PUT, the row named" || bad "mixed spacing: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-04 | t | w | run `a|b` |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q '^line 6: ' "$T/err" && ok "an unescaped pipe inside a code span (a cell break on GitHub): 22, no PUT" || bad "backtick pipe: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-03 | t | w | open\|follow-up |' '| 2026-12-05 | t | w | run `a\|b` |' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 0 ] && grep -qxF '| 2026-12-03 | t | w | fleet | open\|follow-up |' "$T/fx/file" && grep -qxF '| 2026-12-05 | t | w | fleet | run `a\|b` |' "$T/fx/file"; } && ok "an escaped \\| (bare, and inside a code span) is literal: the row is migrated, Lane before Fix" || bad "escaped pipes: rc=$rc err=[$(cat "$T/err")] tail=[$(tail -n 2 "$T/fx/file")]"
# three 409s in a row on the migration: 5, nothing of ours written (three foreign rows landed, the header untouched)
base; echo 3 > "$T/fx/race"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 5 ] && [ "$(puts)" = 3 ] && [ "$(grep -c 'a foreign row' "$T/fx/file")" = 3 ] && grep -qxF '| Date | Tool | What happened | Fix |' "$T/fx/file"; } && ok "three 409s in a row on the migration: 5, nothing of ours written" || bad "migrate 3x409: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# row mode files into the LEDGER table only, never into a table after it: before and after the migration
base; printf '\nOther notes.\n\n| Name | Count |\n|---|---|\n| apples | 3 |\n' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"
run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file" | cut -c1-22)" = "| 2026-12-01 10:00 PST" ] && tail -n 3 "$T/fx/file" | cmp -s - <(printf '| Name | Count |\n|---|---|\n| apples | 3 |\n'); } \
  && ok "row mode, a second table after the ledger: the row goes right under the ledger's last row; the second table untouched" || bad "row into second table: rc=$rc file=[$(cat "$T/fx/file")]"
lbase; printf '\nOther notes.\n\n| Name | Count |\n|---|---|\n| apples | 3 |\n' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"
run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file" | cut -c1-22)" = "| 2026-12-01 10:00 PST" ] && sed -n 6p "$T/fx/file" | grep -q ' | example-lane | open |$' && tail -n 3 "$T/fx/file" | cmp -s - <(printf '| Name | Count |\n|---|---|\n| apples | 3 |\n'); } \
  && ok "row mode after the migration (a Lane table), a second table after it: the five-cell row goes into the ledger; the second table untouched" || bad "lane row into second table: rc=$rc file=[$(cat "$T/fx/file")]"
base; printf '%s\n' '|2026-12-05|t|w|open|' >> "$T/fx/file"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
[ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'compact' "$T/err" && ok "a compact row (|a|b|): refused explicitly, 22, no PUT" || bad "compact row: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# the migration's 409: the stub refuses the first PUT once, after a foreign row landed on the remote; the next PUT holds
# the NEW content, migrated (the foreign row with its lane)
base; echo 1 > "$T/fx/race"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 2 ] && grep -qxF '| 2026-01-01 | another lane | a foreign row 1 | fleet | open |' "$T/fx/file" && grep -qxF '| Date | Tool | What happened | Lane | Fix |' "$T/fx/file" && grep -qxF '| 2026-11-30 | a tool | it misfired | fleet | fixed |' "$T/fx/file"; } \
  && ok "a 409 on the migration: read again; the second PUT holds the concurrent row, migrated with the rest" || bad "migrate 409: rc=$rc puts=$(puts) file=[$(tail -n 3 "$T/fx/file")]"
mbase; run --dry-run --migrate-lane --lanes "$T/lanes.txt"; rc=$?; [ "$rc" = 0 ] && [ "$(puts)" = 0 ] && cmp -s "$T/fx/file" "$T/fx/base" && grep -q 'nothing sent' "$T/out" && ok "--dry-run --migrate-lane: shown, nothing sent" || bad "migrate dry: rc=$rc puts=$(puts)"
mbase; run --migrate-lane; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--migrate-lane without --lanes: 22" || bad "migrate no lanes: rc=$rc"
# a good lane first, so the bad-line refusal is the one that answers (a file with no lane at all is refused anyway)
printf 'plan\nNot A Lane\n' > "$T/badlanes.txt"; mbase; run --migrate-lane --lanes "$T/badlanes.txt"; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'line 2' "$T/err" && ok "a lanes file with a name that is not a lane, beside a good one: 22, the line named" || bad "bad lanes: rc=$rc $(cat "$T/err")"

# round 4 on PR 544 (xreview DO-NOT-MERGE at 149b4ef): each blocker with the reviewer's input and its nearest variant
# 1. ambiguity found leniently (leading blanks, any case, tabs as blanks); the canonical ledger stays strict
base; printf '\nProse.\n\n%s\n%s\n' ' | Date | Tool | What happened | Fix |' ' |---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "r4.1 an indented second ledger header after prose: 22" || bad "r4.1 indented hdr: rc=$rc err=[$(cat "$T/err")]"
base; printf '\nProse.\n\n%s\n%s\n' '| date | tool | what happened | fix |' '|---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "r4.1 a lower-case second header after prose: 22" || bad "r4.1 lower hdr: rc=$rc err=[$(cat "$T/err")]"
base; printf '\nProse.\n\n|\tDate\t| Tool | What happened | Fix |\n' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "r4.1 a tab-spaced second header after prose: 22" || bad "r4.1 tab hdr: rc=$rc err=[$(cat "$T/err")]"
base; printf '\nProse.\n\n%s\n' '  | 2026-11-01 | t | w | fixed |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'dated row after the ledger table' "$T/err" && ok "r4.1 an indented dated row after the table: 22" || bad "r4.1 indented dated: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n | 2026-11-01 | t | w | fixed |\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'dated row before the ledger header' "$T/err" && ok "r4.1 an indented dated row before the header: 22" || bad "r4.1 indented dated before: rc=$rc err=[$(cat "$T/err")]"
# 2. a fenced example is never the ledger, and a header inside a fence is ignored
printf '# L\n\n```markdown\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n```\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'no ledger header' "$T/err" && ok "r4.2 a file whose only ledger is a fenced example: 22, nothing written" || bad "r4.2 fence only: rc=$rc err=[$(cat "$T/err")] file=[$(cat "$T/fx/file")]"
printf '# L\n\n```markdown\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n```\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
nowrite && ok "r4.2 the migration on a fenced example only: 22, nothing written" || bad "r4.2 fence migrate: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n  ~~~~\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-01-02 | ex | an example | open |\n  ~~~~\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(sed -n 12p "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | open |' ] && [ "$(sed -n 3,7p "$T/fx/file")" = "$(sed -n 3,7p "$T/fx/base")" ] && [ "$(wc -l < "$T/fx/file")" = 12 ]; } \
  && ok "r4.2 an indented ~~~ fenced example before the real ledger: ignored, the row goes into the real one" || bad "r4.2 fence before: rc=$rc err=[$(cat "$T/err")] file=[$(cat "$T/fx/file")]"
# 3. the mark modes check the ledger (every read, the one after a 409 too) and the row they write
base; printf '%s\n%s\n' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --closed "it misfired" "by design"; rc=$?
nowrite && grep -q 'second ledger header' "$T/err" && ok "r4.3 --closed with a second ledger header: 22, nothing written" || bad "r4.3 closed dup hdr: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n%s\n' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --dated "it misfired" 2026-12-20 lane-a; rc=$?
nowrite && ok "r4.3 --dated with a second ledger header: 22, nothing written" || bad "r4.3 dated dup hdr: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; echo 1 > "$T/fx/race"; printf '%s\n' '| Date | Tool | What happened | Fix |' > "$T/fx/race_text"; run --closed "it misfired" "by design"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 1 ] && grep -q 'second ledger header' "$T/err" && [ "$(head -n 5 "$T/fx/file")" = "$(head -n 5 "$T/fx/base")" ]; } \
  && ok "r4.3 --closed: a second header arriving with the 409 is seen on the read again: 22, the one PUT was the refused one" || bad "r4.3 closed 409: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; echo 1 > "$T/fx/race"; printf '%s\n' '| Date | Tool | What happened | Fix |' > "$T/fx/race_text"; run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 1 ]; } && ok "r4.3 row mode: the same after a 409" || bad "r4.3 row 409: rc=$rc puts=$(puts)"
base; printf '%s\n' '| 2026-11-29 | t | w | x | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --closed "| 2026-11-29 | t | w | x" "by design"; rc=$?
nowrite && ok "r4.3 --closed on a row that does not fit (5 cells in a 4-cell ledger): 22, never rewritten unchecked" || bad "r4.3 closed misfit: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n```\n| 2026-11-29 | t | fenced example | open |\n```\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --closed "fenced example" "by design"; rc=$?
nowrite && ok "r4.3 --closed whose key matches only a row in a fenced example: 22, the example untouched" || bad "r4.3 closed fenced: rc=$rc err=[$(cat "$T/err")]"
# 4. the same incident is found after normalising (trailing blanks and tabs), with the shared parser's cells
base; printf '%s\n' '| 2026-12-01 | t | w | fixed |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"
printf '%s\n' '| 2026-12-01 | t | w | open |   ' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
{ [ "$rc" = 4 ] && [ "$(puts)" = 0 ]; } && ok "r4.4 a row file's row with trailing blanks, the incident already there: 4" || bad "r4.4 dup trailing: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
lbase; printf '%s\n' '| 2026-12-01 | t | w | beta | fixed |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"
printf '| 2026-12-01 | t |  w  | open |\t\n' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
{ [ "$rc" = 4 ] && [ "$(puts)" = 0 ]; } && ok "r4.4 a Lane ledger, a trailing tab and extra blanks in a cell: still the same incident, 4" || bad "r4.4 dup lane tab: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | t | w | open |   ' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
{ [ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | t | w | open |' ]; } && ok "r4.4 the row is written as normalised (no trailing blanks)" || bad "r4.4 written: rc=$rc last=[$(tail -n 1 "$T/fx/file" | od -c | head -3)]"
# 5. no CR or other control character in anything written
base; printf '%s\n' $'| 2026-12-01 | t | w\r# outside | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && grep -q 'control character' "$T/err" && ok "r4.5 a row file's row with a CR inside: 22" || bad "r4.5 cr rowfile: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' $'| 2026-12-01 | t | w\x01x | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && ok "r4.5 a row file's row with another control character (0x01): 22" || bad "r4.5 c0 rowfile: rc=$rc"
base; NOWX=$'2026-12-01\r10:00' run "the tool" "it blocked a read" "open"; rc=$?
nowrite && ok "r4.5 a stamp holding a CR: 22" || bad "r4.5 cr stamp: rc=$rc err=[$(cat "$T/err")]"
base; run "the tool" $'it\x0bblocked' "open"; rc=$?
nowrite && ok "r4.5 an argument holding a vertical tab: 22" || bad "r4.5 vt arg: rc=$rc"
# 6. every stage of the --by-lane pipeline is checked; a failed count leaves the last --out file as it was
mkdir -p "$T/badsort"; printf '#!/bin/sh\ncat > /dev/null; exit 1\n' > "$T/badsort/sort"; chmod +x "$T/badsort/sort"
echo '{"lanes":{"old":9}}' > "$T/state/keep2.json"; bbase; XPATH="$T/badsort" run --count --by-lane --out "$T/state/keep2.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep2.json")" = '{"lanes":{"old":9}}' ] && ok "r4.6 sort failing in the by-lane pipeline: 3, the last file kept" || bad "r4.6 badsort: rc=$rc [$(cat "$T/state/keep2.json")]"
printf '#!/bin/sh\nhead -n 1; exit 2\n' > "$T/badsort/sort"
bbase; XPATH="$T/badsort" run --count --by-lane --out "$T/state/keep2.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep2.json")" = '{"lanes":{"old":9}}' ] && ok "r4.6 sort giving part of its output and failing: 3, the last file kept" || bad "r4.6 partsort: rc=$rc [$(cat "$T/state/keep2.json")]"
# 7. the migration keeps a last line with no newline as it was
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n\nend' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 0 ] && [ "$(tail -c 3 "$T/fx/file")" = end ] && [ "$(sed -n 3p "$T/fx/file")" = '| Date | Tool | What happened | Lane | Fix |' ]; } && ok "r4.7 the migration keeps a final line without a newline byte for byte" || bad "r4.7 final newline: rc=$rc tail=[$(tail -c 5 "$T/fx/file" | od -c | head -2)]"
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 0 ] && [ "$(tail -c 2 "$T/fx/file")" = ' |' ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-11-30 | a tool | it misfired | fleet | fixed |' ]; } && ok "r4.7 …and a converted last row without a newline" || bad "r4.7 final row: rc=$rc tail=[$(tail -c 5 "$T/fx/file" | od -c | head -2)]"

# r4 follow-ups found while choosing mutants: each branch of the parser named by a test
base; printf '%s\n' ' | 2026-12-02 | t | w | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 6: an indented table line right under the ledger table' "$T/err" && ok "r4.1 an indented table line right under the table: 22, named" || bad "r4.1 indented under: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n```\n~~~\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n```\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 12p "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | open |' ] && ok "r4.2 a ~~~ line inside a backtick fence does not close it" || bad "r4.2 fence char: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n````\n```\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n````\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 12p "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | open |' ] && ok "r4.2 a shorter fence inside a longer one does not close it" || bad "r4.2 fence len: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n| Date | Tool | What happened | Fix |\n```\n|---|---|---|---|\n```\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 4: no separator line under the ledger header' "$T/err" && ok "r4.2 a fence right under the header: no separator, 22, named" || bad "r4.2 hdr fence: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '```' 'code' '```' '| 2026-12-02 | t | w | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'dated row after the ledger table' "$T/err" && ok "r4.2 a fence ends the table: a dated row after it is ambiguity, 22" || bad "r4.2 fence ends: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-01 | t | w | x | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"
printf '%s\n' '| 2026-12-01 | t | w | open |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
{ [ "$rc" = 4 ] && [ "$(puts)" = 0 ]; } && ok "r4.4 the incident already there as a row that does not fit: still the same incident, 4" || bad "r4.4 dup misfit: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"

# round 5 on PR 544 (xreview DO-NOT-MERGE at 2a146f2): each item with the reviewer's input and its nearest variant
# 1. HTML comments: one before or inside the table refuses; a ledger-shaped line in one after the table refuses too
printf '<!--\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-12-01 | t | example | open |\n-->\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'HTML comment' "$T/err" && ok "r5.1 a table only inside an HTML comment: row mode 22, nothing written" || bad "r5.1 comment row: rc=$rc err=[$(cat "$T/err")] file=[$(cat "$T/fx/file")]"
cp "$T/fx/base" "$T/fx/file"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
nowrite && ok "r5.1 …the migration: 22, nothing written" || bad "r5.1 comment migrate: rc=$rc err=[$(cat "$T/err")]"
cp "$T/fx/base" "$T/fx/file"; : > "$T/fx/puts"; run --closed "example" "by design"; rc=$?
nowrite && ok "r5.1 …a mark on its example row: 22, nothing written" || bad "r5.1 comment closed: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n<!-- a note -->\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 3: an HTML comment' "$T/err" && ok "r5.1 a one-line comment before the table: 22 (any comment before or inside the table)" || bad "r5.1 comment before: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '| 2026-12-02 | t | w <!-- hidden | open |' '| 2026-12-03 | t | x --> | open |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 6: an HTML comment' "$T/err" && ok "r5.1 a comment opened inside a table row: 22" || bad "r5.1 comment in row: rc=$rc err=[$(cat "$T/err")]"
base; echo 1 > "$T/fx/race"; printf '%s\n' '<!--' '| Date | Tool | What happened | Fix |' '-->' > "$T/fx/race_text"; run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 1 ] && grep -q 'second ledger header' "$T/err"; } && ok "r5.1 a commented ledger header arriving with a 409: seen on the read again, 22" || bad "r5.1 comment 409: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
#    nothing written may open a comment either (the next run would refuse the whole ledger on it)
base; run "the tool" "it blocked <!-- a read" "open"; rc=$?
nowrite && grep -q 'HTML comment' "$T/err" && ok "r5.1 a new row holding <!--: 22, nothing written" || bad "r5.1 new row comment: rc=$rc err=[$(cat "$T/err")]"
base; run --closed "it misfired" "see <!-- here"; rc=$?
nowrite && ok "r5.1 a mark text holding <!--: 22, nothing written" || bad "r5.1 mark comment: rc=$rc err=[$(cat "$T/err")]"
# 2. an empty Fix cell: Lane goes before it and Fix is read by the parsed cell boundaries
lbase; printf '%s\n' '| 2026-12-01 | t | w | |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | t | w | example-lane | |' ] && ok "r5.2 a row file's row with an empty Fix cell (one blank): Lane before Fix, What happened kept" || bad "r5.2 empty fix row: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
lbase; printf '%s\n' '| 2026-12-01 | t | w |  |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 | t | w | example-lane |  |' ] && ok "r5.2 …two blanks in the Fix cell" || bad "r5.2 empty fix 2: rc=$rc last=[$(tail -n 1 "$T/fx/file")]"
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-29 | t | w | |\n| 2026-11-30 | u | lane-one wrote it | |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 0 ] && [ "$(sed -n 5p "$T/fx/file")" = '| 2026-11-29 | t | w | fleet | |' ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-11-30 | u | lane-one wrote it | fleet | |' ]; } \
  && ok "r5.2 the migration: Lane before an empty Fix; the lane read from the Fix cell only (fleet)" || bad "r5.2 migrate empty fix: rc=$rc [$(sed -n 5,6p "$T/fx/file")] err=[$(cat "$T/err")]"
bbase; printf '%s\n' '| 2026-11-29 | t | w | beta | |' >> "$T/fx/file"; run --count --by-lane > "$T/out"; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c .lanes "$T/out" 2>/dev/null)" = '{"alpha":2,"beta":2,"fleet":2}' ] && ok "r5.2 --by-lane: an empty Fix is open, counted in its Lane cell's lane" || bad "r5.2 by-lane empty fix: rc=$rc out=[$(cat "$T/out")]"
#    the marks too: the Fix cell is found by the parsed cells, so an empty one takes the mark as "; <mark>"
ebase() { base; printf '%s\n' '| 2026-12-02 | the tool | it blocked a read | |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; }
ebase; run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | ; fixed: abc1234 2026-12-01 |' ] && ok "r5.2 --shipped on a row with an empty Fix cell: the mark in the Fix cell" || bad "r5.2 shipped empty: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
ebase; run --dated "it blocked a read" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | ; due: 2026-12-20 lane-a |' ] && ok "r5.2 --dated on a row with an empty Fix cell: '; due: …' (a due mark the readers see)" || bad "r5.2 dated empty: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
ebase; run --closed "it blocked a read" "by design"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | ; closed: by design 2026-12-01 |' ] && ok "r5.2 --closed on a row with an empty Fix cell" || bad "r5.2 closed empty: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
lbase; printf '%s\n' '| 2026-12-02 | t | w x | beta | |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run --dated "w x" 2026-12-20 lane-a; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | t | w x | beta | ; due: 2026-12-20 lane-a |' ] && ok "r5.2 --dated in a Lane ledger, empty Fix: the Lane cell kept" || bad "r5.2 dated lane empty: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
# 3. the migration checks every row it rewrites: a control byte refuses the whole run (a read after a 409 too)
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-29 | t | w\rx | open |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
nowrite && grep -q 'control character' "$T/err" && ok "r5.3 the migration, a row with a CR inside: 22, nothing written" || bad "r5.3 migrate cr: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-29 | t | w\tx | open |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
nowrite && ok "r5.3 …a tab inside a cell: 22" || bad "r5.3 migrate tab: rc=$rc err=[$(cat "$T/err")]"
base; echo 1 > "$T/fx/race"; printf '| 2026-01-01 | other | a foreign\001row | open |\n' > "$T/fx/race_text"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 1 ] && grep -q 'control character' "$T/err"; } && ok "r5.3 …a control byte arriving with a 409: 22 on the read again" || bad "r5.3 migrate 409: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# 4. a batch with the same incident twice is refused before any PUT
base; printf '%s\n' '| 2026-12-01 | t | w | open |' '| 2026-12-01 | t |  w  | fixed elsewhere |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && grep -q 'same incident' "$T/err" && ok "r5.4 a row file holding the same incident twice: 22, nothing written" || bad "r5.4 batch dup: rc=$rc err=[$(cat "$T/err")]"
lbase; printf '%s\n' '| 2026-12-01 | t | w | open |' '| 2026-12-02 | t | w | open |' '| 2026-12-01 | t | w | fixed |' > "$T/rows.md"; run --row-file "$T/rows.md"; rc=$?
nowrite && ok "r5.4 …in a Lane ledger, the repeat not adjacent: 22" || bad "r5.4 batch dup lane: rc=$rc"
# 5. --out: the time read and checked first; a directory (or a link to one) is never the destination
mkdir -p "$T/baddate"; printf '#!/bin/sh\nexit 1\n' > "$T/baddate/date"; chmod +x "$T/baddate/date"
echo '{"lanes":{"old":9}}' > "$T/state/keep3.json"; bbase; XPATH="$T/baddate" run --count --by-lane --out "$T/state/keep3.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep3.json")" = '{"lanes":{"old":9}}' ] && ok "r5.5 date failing: 3, the last file kept" || bad "r5.5 date fail: rc=$rc [$(cat "$T/state/keep3.json")]"
printf '#!/bin/sh\necho soon\n' > "$T/baddate/date"
bbase; XPATH="$T/baddate" run --count --by-lane --out "$T/state/keep3.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep3.json")" = '{"lanes":{"old":9}}' ] && ok "r5.5 date printing no ISO time: 3, the last file kept" || bad "r5.5 date junk: rc=$rc [$(cat "$T/state/keep3.json")]"
printf '#!/bin/sh\necho 2026-12-01T10:00:00-08:00; exit 1\n' > "$T/baddate/date"
bbase; XPATH="$T/baddate" run --count --by-lane --out "$T/state/keep3.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep3.json")" = '{"lanes":{"old":9}}' ] && ok "r5.5 date printing a time but failing: 3, the last file kept" || bad "r5.5 date rc: rc=$rc [$(cat "$T/state/keep3.json")]"
mkdir -p "$T/racemv"; printf '#!/bin/sh\nfor a; do last=$a; done\ncase $last in *race.json) mkdir -p "$last" ;; esac\nexec %s "$@"\n' "$(command -v mv)" > "$T/racemv/mv"; chmod +x "$T/racemv/mv"
bbase; XPATH="$T/racemv" run --count --by-lane --out "$T/state/race.json"; rc=$?
[ "$rc" = 3 ] && [ -d "$T/state/race.json" ] && [ -z "$(ls -A "$T/state/race.json")" ] && ok "r5.5 a directory appearing at the name after the check: mv -T refuses (3), nothing put inside it" || bad "r5.5 out race: rc=$rc [$(ls -A "$T/state/race.json" 2>/dev/null)]"
mkdir -p "$T/state/adir"; bbase; run --count --by-lane --out "$T/state/adir"; rc=$?
[ "$rc" = 22 ] && [ -z "$(ls -A "$T/state/adir")" ] && ok "r5.5 --out naming a directory: 22, nothing put inside it" || bad "r5.5 out dir: rc=$rc [$(ls -A "$T/state/adir")]"
ln -sfn "$T/state/adir" "$T/state/alink"; bbase; run --count --by-lane --out "$T/state/alink"; rc=$?
[ "$rc" = 22 ] && [ -z "$(ls -A "$T/state/adir")" ] && ok "r5.5 --out naming a link to a directory: 22, nothing put inside it" || bad "r5.5 out link: rc=$rc [$(ls -A "$T/state/adir")]"
# 6. the policy for prefixed tables, pinned: a quoted or listed table is never the ledger and never ambiguity;
#    a four-blank-indented one (a code block) is refused
printf '# L\n\n> | Date | Tool | What happened | Fix |\n> |---|---|---|---|\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'no ledger header' "$T/err" && ok "r5.6 a quoted table only: no ledger, 22" || bad "r5.6 quote only: rc=$rc err=[$(cat "$T/err")]"
base; printf '\n%s\n%s\n' '> | Date | Tool | What happened | Fix |' '> |---|---|---|---|' >> "$T/fx/file"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | open |' ] && ok "r5.6 a quoted table after the ledger: ignored, the row filed in the ledger" || bad "r5.6 quote after: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n- | Date | Tool | What happened | Fix |\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$T/fx/file")" = '| 2026-12-01 10:00 PST | the tool | it blocked a read | open |' ] && ok "r5.6 a list item holding a header before the ledger: ignored" || bad "r5.6 list before: rc=$rc err=[$(cat "$T/err")]"
base; printf '\n%s\n' '    | Date | Tool | What happened | Fix |' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && ok "r5.6 a four-blank-indented header (a code block) after the ledger: refused, 22" || bad "r5.6 indented4: rc=$rc"

# round 6 on PR 544 (xreview DO-NOT-MERGE at f8e08da, fixed in the PR): raw HTML, NUL, the full timestamp
# 1. a raw HTML line (< then a letter or /, up to 3 blanks first) before or inside the table refuses: what GitHub
#    renders inside <pre>, <script>, <style>, <textarea> (or any HTML block) is not a table
printf '<pre>\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-12-01 | t | example | open |\n</pre>\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'raw HTML' "$T/err" && ok "r6.1 a table only inside <pre>: row mode 22, nothing written" || bad "r6.1 pre row: rc=$rc err=[$(cat "$T/err")]"
cp "$T/fx/base" "$T/fx/file"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
nowrite && ok "r6.1 …the migration: 22, nothing written" || bad "r6.1 pre migrate: rc=$rc err=[$(cat "$T/err")]"
cp "$T/fx/base" "$T/fx/file"; : > "$T/fx/puts"; run --closed "example" "by design"; rc=$?
nowrite && ok "r6.1 …a mark on its example row: 22, nothing written" || bad "r6.1 pre closed: rc=$rc err=[$(cat "$T/err")]"
cp "$T/fx/base" "$T/fx/file"; run --count --by-lane > "$T/out"; rc=$?
[ "$rc" = 3 ] && grep -q 'raw HTML' "$T/err" && ok "r6.1 …--by-lane: 3 (a structural problem), nothing counted" || bad "r6.1 pre by-lane: rc=$rc err=[$(cat "$T/err")]"
printf '# L\n\n  <STYLE>\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-30 | a tool | it misfired | fixed |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 3: a raw HTML' "$T/err" && ok "r6.1 an indented upper-case <STYLE> before the ledger: 22" || bad "r6.1 style before: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '<script>' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q '^line 6: a raw HTML' "$T/err" && ok "r6.1 <script> right under the last row (inside the table): 22" || bad "r6.1 script in table: rc=$rc err=[$(cat "$T/err")]"
base; printf '\n%s\n' '</div>' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && ok "r6.1 a closing tag after a blank under the table (the table not yet ended by prose): 22" || bad "r6.1 close tag: rc=$rc"
base; echo 1 > "$T/fx/race"; printf '%s\n' '<textarea>' > "$T/fx/race_text"; run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 1 ] && grep -q 'raw HTML' "$T/err"; } && ok "r6.1 <textarea> arriving with a 409: seen on the read again, 22" || bad "r6.1 html 409: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
base; printf '%s\n' 'Prose ends the table.' '<details>' >> "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$ROW" ] && ok "r6.1 HTML after prose has ended the table: the row filed in the ledger (pinned)" || bad "r6.1 html after: rc=$rc err=[$(cat "$T/err")]"
base; printf '%s\n' '< 5 minutes is fine' > "$T/fx/pre"; cat "$T/fx/pre" "$T/fx/file" > "$T/fx/f2"; mv "$T/fx/f2" "$T/fx/file"; rm -f "$T/fx/pre"; cp "$T/fx/file" "$T/fx/base"; run "the tool" "it blocked a read" "open"; rc=$?
[ "$rc" = 0 ] && ok "r6.1 a line starting '< ' (no tag) before the ledger: not HTML, accepted (pinned)" || bad "r6.1 lt prose: rc=$rc err=[$(cat "$T/err")]"
# 2. NUL anywhere in main's file: 22, from the raw bytes, on every read
printf '# L\n\n| Date | Tool | What happened | Fix |\n|---|---|---|---|\n| 2026-11-29 | t | w\000x | open |\n' > "$T/fx/file"; cp "$T/fx/file" "$T/fx/base"; : > "$T/fx/puts"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
nowrite && grep -q 'NUL' "$T/err" && ok "r6.2 a NUL in a row: the migration 22, nothing written" || bad "r6.2 nul migrate: rc=$rc err=[$(cat "$T/err")]"
cp "$T/fx/base" "$T/fx/file"; : > "$T/fx/puts"; run "the tool" "it blocked a read" "open"; rc=$?
nowrite && grep -q 'NUL' "$T/err" && ok "r6.2 …row mode: 22, nothing written" || bad "r6.2 nul row: rc=$rc err=[$(cat "$T/err")]"
cp "$T/fx/base" "$T/fx/file"; run --count --by-lane > "$T/out"; rc=$?
[ "$rc" = 22 ] && grep -q 'NUL' "$T/err" && ok "r6.2 …--by-lane: 22, nothing counted" || bad "r6.2 nul by-lane: rc=$rc err=[$(cat "$T/err")]"
base; echo 1 > "$T/fx/race"; printf '| 2026-01-01 | other | a foreign\000row | open |\n' > "$T/fx/race_text"; run --migrate-lane --lanes "$T/lanes.txt"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 1 ] && grep -q 'NUL' "$T/err"; } && ok "r6.2 …a NUL arriving with a 409: 22 on the read again" || bad "r6.2 nul 409: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
# 3. the stamp time: the whole date -Iseconds shape, and it reads back the same (date -d)
printf '#!/bin/sh\ncase "$1" in -d) exec %s "$@" ;; esac\necho 2026-12-01T10:00garbage\n' "$(command -v date)" > "$T/baddate/date"
bbase; XPATH="$T/baddate" run --count --by-lane --out "$T/state/keep3.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep3.json")" = '{"lanes":{"old":9}}' ] && ok "r6.3 an ISO prefix and junk, status 0: 3, the last file kept" || bad "r6.3 prefix junk: rc=$rc [$(cat "$T/state/keep3.json")]"
printf '#!/bin/sh\ncase "$1" in -d) exec %s "$@" ;; esac\necho 2026-99-99T10:00:00-08:00\n' "$(command -v date)" > "$T/baddate/date"
bbase; XPATH="$T/baddate" run --count --by-lane --out "$T/state/keep3.json"; rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/state/keep3.json")" = '{"lanes":{"old":9}}' ] && ok "r6.3 the full shape with month 99: 3 (it does not read back)" || bad "r6.3 month 99: rc=$rc [$(cat "$T/state/keep3.json")]"
printf '#!/bin/sh\ncase "$1" in -d) exec %s "$@" ;; esac\necho 2026-12-01T10:00:00-08:00x\n' "$(command -v date)" > "$T/baddate/date"
bbase; XPATH="$T/baddate" run --count --by-lane --out "$T/state/keep3.json"; rc=$?
[ "$rc" = 3 ] && ok "r6.3 the full shape and one byte more: 3" || bad "r6.3 suffix: rc=$rc"

# 19. the private deny-list through scrub-check (Flow 96f3a497, 2026-12-27: a row naming a lane went to this public
# ledger because the tool never scrubbed): a deny-list hit refuses (22) unless --lane-names-ok carries a reason, which
# is written on the row; the Lane cell is not scanned (it names the filer by design); a generic-only finding is a note.
base; run "the tool" "the quillhost lane saw it" "open"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/calls" ] && grep -q 'deny-list#4' "$T/err" && grep -q -- '--lane-names-ok' "$T/err" && ! grep -qi quillhost "$T/err"; } \
  && ok "19 a deny-list hit: refused (22) before any call, the rule named, never the value" || bad "19 deny: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
grep -q -- '--message' "$T/fx/scrub.args" 2>/dev/null && grep -q -- '--require-deny' "$T/fx/scrub.args" && ok "19 scrub-check runs on the row text with --require-deny" || bad "19 args: [$(cat "$T/fx/scrub.args" 2>/dev/null)]"
base; rm -f "$T/fx/scrub.args"; run --lane-names-ok "the ledger names lanes by design" "the tool" "the quillhost lane saw it" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && tail -n 1 "$T/fx/file" | grep -qF '; lane names ok: the ledger names lanes by design |' && grep -q 'deny-list#4' "$T/err"; } \
  && ok "19 --lane-names-ok '<reason>': written, the reason on the row, the rule noted" || bad "19 ok: rc=$rc last=[$(tail -n 1 "$T/fx/file")] err=[$(cat "$T/err")]"
for r in "" "  " "a; fixed: abc1234 2026-01-01" "a | b" $'two\nlines'; do
  base; run --lane-names-ok "$r" "the tool" "the quillhost lane saw it" "open"; rc=$?
  { [ "$rc" = 22 ] && [ "$(puts)" = 0 ]; } && ok "19 a --lane-names-ok reason [${r//$'\n'/⏎}] that is empty or could split the row: 22" || bad "19 reason [$r]: rc=$rc"
done
base; run --lane-names-ok "$(printf 'x%.0s' {1..201})" "the tool" "the quillhost lane saw it" "open"; rc=$?; [ "$rc" = 22 ] && ok "19 a reason over 200 characters: 22" || bad "19 long reason: rc=$rc"
base; printf '%s\n' '| 2026-12-01 | the tool | the quillhost lane saw it | open |' > "$T/rf"; run --lane-names-ok "why" --row-file "$T/rf"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ]; } && ok "19 --lane-names-ok with a row file: 22 (it goes with a row from three arguments)" || bad "19 ok+rowfile: rc=$rc"
base; run --row-file "$T/rf"; rc=$?; { [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'deny-list#4' "$T/err"; } && ok "19 a row file with a deny-list hit: refused (22)" || bad "19 rowfile deny: rc=$rc"
base; rm -f "$T/fx/scrub.saw"; WHO=quillhost run "the tool" "it misfired once more" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && [ -s "$T/fx/scrub.saw" ] && ! grep -qi quillhost "$T/fx/scrub.saw"; } && ok "19 the Lane cell (the filer) is not scanned: a clean row from that lane is written" || bad "19 lane cell: rc=$rc err=[$(cat "$T/err")] saw=[$(cat "$T/fx/scrub.saw" 2>/dev/null)]"
base; run "the tool" "it read GENERIC-ONLY-HIT twice" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -q 'home-path' "$T/err"; } && ok "19 a generic-only finding: a note, the row is written" || bad "19 generic: rc=$rc err=[$(cat "$T/err")]"
# a missing or failing scanner refuses (smol's Oracle HOLD on #798, Sen 16:10): gitleaks stands in where the private
# list is absent; neither of them refuses with the hosts that have one; any other scanner failure is 3, nothing sent
base; STUB_SCRUB_RC=2 NOGLX="$T/none" run "the tool" "it misfired again" "open"; rc=$?
{ [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/calls" ] && grep -q 'no gitleaks' "$T/err"; } && ok "19 no deny-list here and no gitleaks: refused (3) before any call" || bad "19 rc2 nogl: rc=$rc err=[$(cat "$T/err")]"
base; SCRUB="$T/none" NOGLX="$T/none" run "the tool" "it misfired again" "open"; rc=$?
{ [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/calls" ] && grep -q 'no scanner on this host' "$T/err"; } && ok "19 no scrub-check and no gitleaks on this host: refused (3) before any call" || bad "19 none: rc=$rc err=[$(cat "$T/err")]"
mkdir -p "$T/home/.config/dreamteam"; printf '%s\n' hosta hostb > "$T/home/.config/dreamteam/scanner-hosts"
base; SCRUB="$T/none" NOGLX="$T/none" run "the tool" "it misfired again" "open"; rc=$?
{ [ "$rc" = 3 ] && grep -q 'hosta hostb' "$T/err"; } && ok "19 …the refusal names the hosts that have a scanner (from a private list, never this public file)" || bad "19 hosts named: rc=$rc err=[$(cat "$T/err")]"
rm -f "$T/home/.config/dreamteam/scanner-hosts"
for g in 0 42 1; do
  for how in rc2 none; do
    rm -f "$T/fx/gl.calls"; base
    if [ "$how" = rc2 ]; then STUB_SCRUB_RC=2 NOGLX="$GL/gitleaks" STUB_GL_RC=$g run "the tool" "it misfired again" "open"; else SCRUB="$T/none" NOGLX="$GL/gitleaks" STUB_GL_RC=$g run "the tool" "it misfired again" "open"; fi; rc=$?
    want=0; [ "$g" = 42 ] && want=22; [ "$g" = 1 ] && want=3
    { [ "$rc" = "$want" ] && grep -q '^dir ' "$T/fx/gl.calls" 2>/dev/null && { [ "$want" = 0 ] && [ "$(puts)" = 1 ] && grep -q 'lane and host names were NOT checked' "$T/err" || [ "$(puts)" = 0 ]; }; } \
      && ok "19 gitleaks stands in ($how, gitleaks exit $g): $want" || bad "19 gl stand-in $how/$g: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
  done
done
for r in 127 137 5; do
  base; STUB_SCRUB_RC=$r run "the tool" "it misfired again" "open"; rc=$?
  { [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/calls" ]; } && ok "19 scrub-check exit $r: refused (3), nothing sent" || bad "19 scrub exit $r: rc=$rc err=[$(cat "$T/err")]"
done
for r in 1 2; do
  base; STUB_SCRUB_RC=$r STUB_SCRUB_ODD=1 NOGLX="$GL/gitleaks" STUB_GL_RC=0 run "the tool" "it misfired again" "open"; rc=$?   # a clean gitleaks here: only the scanner error can refuse
  { [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/calls" ]; } && ok "19 scrub-check exit $r with no finding line (a traceback): refused (3), nothing sent" || bad "19 scrub tb $r: rc=$rc err=[$(cat "$T/err")]"
done
# a list that is there but broken (no entries, a bad regex) refuses; it never falls back to gitleaks (smol r1 measurement, Sen 16:20)
for m in "scrub-check: the private deny-list has no entries (/somewhere/scrub-deny.txt) -- refusing (--require-deny)" "scrub-check: bad regex on deny-list line 3: unterminated character set"; do
  rm -f "$T/fx/gl.calls"; base; STUB_SCRUB_RC=2 STUB_SCRUB_MSG="$m" NOGLX="$GL/gitleaks" STUB_GL_RC=0 run "the tool" "it misfired again" "open"; rc=$?
  { [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/gl.calls" ]; } && ok "19 a broken deny-list (${m:13:30}…): refused (3), no gitleaks fallback" || bad "19 broken list [${m:13:30}]: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
done
base; STUB_SCRUB_RC=2 STUB_SCRUB_ODD=1 run --closed "it misfired" "fixed upstream"; rc=$?; [ "$rc" = 3 ] && [ ! -e "$T/fx/calls" ] && ok "19 a --closed reason with a failing scanner: 3, no call" || bad "19 closed tb: rc=$rc"
base; run --closed "it misfired" "the quillhost lane fixed it"; rc=$?
{ [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'deny-list#4' "$T/err"; } && ok "19 a --closed reason with a deny-list hit: 22 before any call" || bad "19 closed: rc=$rc err=[$(cat "$T/err")]"
base; run --lane-names-ok "why" --closed "it misfired" "the quillhost lane fixed it"; rc=$?; [ "$rc" = 22 ] && ok "19 --lane-names-ok with --closed: 22" || bad "19 ok+closed: rc=$rc"
# --reopen (#709, merged with main 12-29): its reason is free text, scanned as a --closed reason is
base; run --reopen "it misfired" "the quillhost lane saw it again"; rc=$?
{ [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && grep -q 'deny-list#4' "$T/err"; } && ok "19 a --reopen reason with a deny-list hit: 22 before any call" || bad "19 reopen: rc=$rc err=[$(cat "$T/err")]"
base; STUB_SCRUB_RC=2 STUB_SCRUB_ODD=1 run --reopen "it misfired" "seen again"; rc=$?; [ "$rc" = 3 ] && [ ! -e "$T/fx/calls" ] && ok "19 a --reopen reason with a failing scanner: 3, no call" || bad "19 reopen tb: rc=$rc"
# the commit message (Sen 12-27 08:1x): it names no lane in any mode, and it goes through scrub-check too
base; rm -f "$T/fx/scrub.saw"; run "the tool" "it misfired once" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(cat "$T/fx/scrub.saw" 2>/dev/null)" = "docs(friction): one row (the tool)" ]; } && ok "19 the commit message goes through scrub-check (the last text it saw)" || bad "19 msg scrub: rc=$rc saw=[$(cat "$T/fx/scrub.saw" 2>/dev/null)]"
sbase; run --shipped "it blocked a read" "jphein/quillhost@deadbeef1"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'the commit message' "$T/err" && grep -q 'deny-list#4' "$T/err" && ! grep -qi quillhost "$T/err"; } && ok "19 a --shipped fix naming a deny-listed name: the commit message is refused (22), nothing sent" || bad "19 shipped msg: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
sbase; run --dated "it blocked a read" 2026-12-20 quillhost; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ! grep -qi quillhost "$T/fx/message"; } && ok "19 --dated: the owner (a lane) stays on the row, out of the commit message" || bad "19 dated owner: rc=$rc msg=[$(cat "$T/fx/message" 2>/dev/null)] err=[$(cat "$T/err")]"
for m in "one row" "closed"; do
  sbase; rm -f "$T/fx/message"
  if [ "$m" = closed ]; then WHO=quillhost run --closed "it blocked a read" "by design"; else WHO=quillhost run "the tool" "it misfired twice" "open"; fi; rc=$?
  { [ "$rc" = 0 ] && [ -s "$T/fx/message" ] && ! grep -qi quillhost "$T/fx/message"; } && ok "19 a filer's lane name never reaches the commit message ($m)" || bad "19 filer in msg ($m): rc=$rc msg=[$(cat "$T/fx/message" 2>/dev/null)]"
done

# a control character glued to a name in --cmd or --cmd-file (smol, #798 finding 2): the encoder writes it as \xNN, whose
# last letter would hide the name from a \b rule; the scan reads a copy with those escapes as spaces too
for c in $'\x1b' $'\x01'; do
  base; run --cmd "cat ${c}quillhost.log" "the tool" "it blocked a read" "open"; rc=$?
  { [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'deny-list#4' "$T/err" && ! grep -qi quillhost "$T/err"; } && ok "19 --cmd with byte $(printf '%s' "$c" | od -An -tx1 | tr -d ' ') before a name: refused (22)" || bad "19 ctl cmd: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
  printf 'echo one\nrm %squillhost.tmp\n' "$c" > "$T/ctl.txt"
  base; run --cmd-file "$T/ctl.txt" "the tool" "it blocked a read" "open"; rc=$?
  { [ "$rc" = 22 ] && [ "$(puts)" = 0 ]; } && ok "19 --cmd-file with that byte before a name: refused (22)" || bad "19 ctl cmd-file: rc=$rc puts=$(puts)"
done
base; run --cmd 'cat \x1bnotes.log' "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "19 negative control: an escape before a plain word is written" || bad "19 ctl clean: rc=$rc err=[$(cat "$T/err")]"
# a colour code or a typed escape before a name (smol round 2, finding 1): pasted terminal output, printf escapes, a URL
for p in $'\x1b[1m' $'\x1b[01;32m' '\n' '\t' '\033' '\033[1m' '\e[1m' '%20'; do
  printf 'echo one\nprintf "a%squillhost"\n' "$p" > "$T/ctl2.txt"
  base; run --cmd-file "$T/ctl2.txt" "the tool" "it blocked a read" "open"; rc=$?
  { [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ! grep -qi quillhost "$T/err"; } && ok "19 --cmd-file with [$(printf '%s' "$p" | od -An -c | tr -s ' ')] before a name: refused (22)" || bad "19 esc2 [$p]: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
done
printf 'echo one\nprintf "\033[1mnotes\n\tdone %%20 ok"\n' > "$T/ctl3.txt"
base; run --cmd-file "$T/ctl3.txt" "the tool" "it blocked a read" "open"; rc=$?; [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && ok "19 negative control: a clean command full of escapes is written" || bad "19 esc clean: rc=$rc err=[$(cat "$T/err")]"
# a deny-list that is a dangling link or a directory is there but broken (smol round 2, finding 2): 3, no gitleaks fallback
mkdir -p "$T/home/.config/fax-console"
for kind in dangling dir; do
  rm -rf "$T/home/.config/fax-console/scrub-deny.txt"
  if [ "$kind" = dir ]; then mkdir "$T/home/.config/fax-console/scrub-deny.txt"; else ln -s "$T/nowhere" "$T/home/.config/fax-console/scrub-deny.txt"; fi
  rm -f "$T/fx/gl.calls"; base; STUB_SCRUB_RC=2 NOGLX="$GL/gitleaks" STUB_GL_RC=0 run "the tool" "it misfired again" "open"; rc=$?
  { [ "$rc" = 3 ] && [ "$(puts)" = 0 ] && [ ! -e "$T/fx/gl.calls" ]; } && ok "19 a deny-list that is a $kind: refused (3), no gitleaks fallback" || bad "19 list $kind: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
done
rm -rf "$T/home/.config/fax-console"
# the scanner from a lane-host clone (Flow 0a43ba3f, Sen 12-27 16:41): ~/Projects/fax-console first, then ~/srv/wt/fax-console
mkdir -p "$T/home/srv/wt/fax-console/scripts" "$T/home/Projects/fax-console/scripts"
printf '#!/bin/bash\ntouch "%s/fx/wt.called"\nexec bash "%s/bin/scrub-check" "$@"\n' "$T" "$T" > "$T/home/srv/wt/fax-console/scripts/scrub-check.sh"
printf '#!/bin/bash\ntouch "%s/fx/proj.called"\nexec bash "%s/bin/scrub-check" "$@"\n' "$T" "$T" > "$T/home/Projects/fax-console/scripts/scrub-check.sh"
mv "$T/home/Projects/fax-console/scripts/scrub-check.sh" "$T/home/Projects/fax-console/scripts/hold.sh"
rm -f "$T/fx/wt.called" "$T/fx/proj.called"; base; SCRUB="" NOGLX="$T/none" run "the tool" "it blocked a read on quillhost" "open"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && [ -e "$T/fx/wt.called" ]; } && ok "19 only ~/srv/wt/fax-console has the scanner: it scans the row and a name refuses (22)" || bad "19 srv/wt scanner: rc=$rc puts=$(puts) wt=$([ -e "$T/fx/wt.called" ] && echo y) err=[$(cat "$T/err")]"
rm -f "$T/fx/wt.called"; base; SCRUB="" NOGLX="$T/none" run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && [ -e "$T/fx/wt.called" ] && ! grep -q 'NOT checked' "$T/err"; } && ok "19 negative control: a clean row through the ~/srv/wt scanner is written, names checked" || bad "19 srv/wt clean: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
mv "$T/home/Projects/fax-console/scripts/hold.sh" "$T/home/Projects/fax-console/scripts/scrub-check.sh"
rm -f "$T/fx/wt.called" "$T/fx/proj.called"; base; SCRUB="" NOGLX="$T/none" run "the tool" "it blocked a read" "open"; rc=$?
{ [ "$rc" = 0 ] && [ -e "$T/fx/proj.called" ] && [ ! -e "$T/fx/wt.called" ]; } && ok "19 both clones: ~/Projects/fax-console wins" || bad "19 both: rc=$rc proj=$([ -e "$T/fx/proj.called" ] && echo y) wt=$([ -e "$T/fx/wt.called" ] && echo y) err=[$(cat "$T/err")]"
rm -rf "$T/home/srv" "$T/home/Projects/fax-console" "$T/fx/wt.called" "$T/fx/proj.called"
# --lane-names-ok covers the row, never the commit message (smol, finding 3)
base; rm -f "$T/fx/message"; run --lane-names-ok "the ledger names lanes by design" "the quillhost tool" "it misfired" "open"; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && [ -s "$T/fx/message" ] && ! grep -qi quillhost "$T/fx/message"; } && ok "19 --lane-names-ok: the row carries the name, the commit message does not" || bad "19 lnok msg: rc=$rc msg=[$(cat "$T/fx/message" 2>/dev/null)] err=[$(cat "$T/err")]"
# --shipped: the whole fix is scanned, not the message cut at 200 characters (smol, finding 4)
LONGO="$(printf 'a%.0s' {1..190})/quillhost"
sbase; run --shipped "it blocked a read" "$LONGO@deadbeef1"; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && ! grep -qi quillhost "$T/err"; } && ok "19 a --shipped fix naming a deny-listed name past column 200: refused (22)" || bad "19 shipped long: rc=$rc puts=$(puts)"
# 20. --dated --reason: a re-date carries its reason on the row, '; due: <date> <owner> (<reason>)' (friction row 2026-12-25 09:48)
RDONE='| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-31 lane-a (waits on a host that sleeps) |'
sbase; run --dated "it blocked a read" 2026-12-31 lane-a --reason 'waits on a host that sleeps'; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = "$RDONE" ] && [ "$(puts)" = 1 ] && ok "--dated --reason: the due mark carries '(<reason>)'" || bad "dated reason: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
sbase; run --reason 'trimmed reason  ' --dated "it blocked a read" 2026-12-31 lane-a; rc=$?
[ "$rc" = 0 ] && grep -qF 'open; due: 2026-12-31 lane-a (trimmed reason) |' "$T/fx/file" && ok "--reason before --dated works too, and is trimmed" || bad "reason first: rc=$rc row=[$(sed -n 6p "$T/fx/file")] err=[$(cat "$T/err")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a; run --dated "it blocked a read" 2026-12-31 lane-b --reason 'moved: the fix waits on review'; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-31 lane-b (moved: the fix waits on review) |' ] && ok "a re-date with a reason REPLACES the plain mark (one due mark)" || bad "redate reason: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a --reason 'first'; run --dated "it blocked a read" 2027-01-04 lane-a --reason 'second'; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2027-01-04 lane-a (second) |' ] && ok "a reasoned mark re-dated with a new reason: replaced, the old reason gone" || bad "redate reasoned: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a --reason 'why'; run --dated "it blocked a read" 2026-12-20 lane-a --reason 'why'; rc=$?
[ "$rc" = 4 ] && [ "$(puts)" = 1 ] && [ "$(grep -c 'due: 2026-12-20 lane-a (why)' "$T/fx/file")" = 1 ] && ok "the same date, owner and reason twice: refused (4)" || bad "double reason: rc=$rc puts=$(puts)"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a --reason 'why'; run --shipped "it blocked a read" abc1234; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 6p "$T/fx/file")" = '| 2026-12-02 | the tool | it blocked a read | open; due: 2026-12-20 lane-a (why); fixed: abc1234 2026-12-01 |' ] && ok "a reasoned due mark, then shipped: both kept" || bad "reason then ship: rc=$rc row=[$(sed -n 6p "$T/fx/file")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-a --reason 'why'; run --closed "other tool" 'gone'; run --count; [ "$(cat "$T/out")" = "shipped=0 since=all marked=0 rows=3 dated=1 closed=1" ] && ok "--count counts a reasoned due mark as dated" || bad "count reason: out=[$(cat "$T/out")]"
sbase; run --dated "it blocked a read" 2026-12-20 lane-x --reason 'a reason'; run --count --by-lane; rc=$?
[ "$rc" = 0 ] && [ "$(jq -c .lanes "$T/out" 2>/dev/null)" = '{"fleet":1,"lane-x":1}' ] && ok "--by-lane reads the owner of a reasoned due mark" || bad "by-lane reason: rc=$rc out=[$(cat "$T/out")]"
for rs in '' '   ' 'a | b' $'two\nlines' 'x; fixed: abc1234 2026-12-01' 'has (paren' 'has) paren' "$(printf 'r%.0s' $(seq 201))" 'on 10.1.2.3' 'mail a@b.example'; do
  sbase; run --dated "it blocked a read" 2026-12-20 lane-a --reason "$rs"; rc=$?
  [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] || { bad "dated reason [${rs:0:30}]: rc=$rc err=[$(cat "$T/err")]"; continue; }
done; ok "a --reason that is empty, blank, holds '|', a line break, a ';', a '(' or ')', is over 200 characters, or holds a private address or an e-mail: 22, no call"
# the reason is free text in a public ledger: it goes through scrub-check (main's Flow 96f3a497 rule for a --closed reason);
# the owner stays unscanned (a lane name by design), so only the reason is scanned
sbase; run --dated "it blocked a read" 2026-12-20 lane-a --reason 'waits on the quillhost box'; rc=$?
{ [ "$rc" = 22 ] && [ "$(puts)" = 0 ] && grep -q 'deny-list#4' "$T/err" && ! grep -qi quillhost "$T/err"; } \
  && ok "20 a --reason naming a deny-listed name: refused (22), nothing written, the value never echoed" || bad "20 reason deny: rc=$rc puts=$(puts) err=[$(cat "$T/err")]"
sbase; run --dated "it blocked a read" 2026-12-20 quillhost --reason 'waits on review'; rc=$?
{ [ "$rc" = 0 ] && [ "$(puts)" = 1 ] && grep -qF 'due: 2026-12-20 quillhost (waits on review) |' "$T/fx/file"; } \
  && ok "20 control: a lane-named owner with a clean reason is written (only the reason is scanned)" || bad "20 owner+reason: rc=$rc err=[$(cat "$T/err")]"
sbase; STUB_SCRUB_RC=2 STUB_SCRUB_ODD=1 run --dated "it blocked a read" 2026-12-20 lane-a --reason 'waits on review'; rc=$?
{ [ "$rc" = 3 ] && [ "$(puts)" = 0 ]; } && ok "20 a --dated --reason with a failing scanner: 3, nothing written (the commit-message scan also fails here, so the deny row above is what proves the reason itself is scanned)" || bad "20 reason scanner fail: rc=$rc puts=$(puts)"
sbase; run --closed "it blocked a read" 'x' --reason 'y'; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "--reason without --dated: 22, no call" || bad "reason closed: rc=$rc"

echo "friction-row: $pass passed, $fail failed"; [ "$fail" = 0 ]
