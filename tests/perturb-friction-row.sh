#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/friction-row.sh, applied to a COPY, each of which must
# turn tests/test-friction-row.sh red. A mutation whose text is not found prints NOT APPLIED and counts as a failure of
# this harness (a mutant that was never applied tests nothing). Each run is bounded (120 s): a mutant that loops is red.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-friction-row.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
copy() {
  rm -rf "$T/t"; mkdir -p "$T/t/scripts/lib" "$T/t/tests"; cp "$R/scripts/friction-row.sh" "$R/scripts/gh-paced.sh" "$T/t/scripts/"; cp "$R/tests/test-friction-row.sh" "$T/t/tests/"
  cp "$R/scripts/lib/friction_cmd.py" "$T/t/scripts/lib/"   # the --cmd encoder: without it section 18 is red for every mutant
}
# the UNMUTATED copy must be green first: a copy that is red for another reason makes every "red" below say nothing
copy; timeout 120 bash "$T/t/tests/test-friction-row.sh" >/dev/null 2>&1 || { echo "perturb-friction-row: the unmutated copy is not green: no mutant can be judged"; exit 2; }
m() {  # m <name> <old literal> <new literal> [<old> <new>]...: more pairs for a rule that several checks hold (all go at once)
  copy
  python3 -I - "$T/t/scripts/friction-row.sh" "${@:2}" <<'EOF'
import sys
p, pairs = sys.argv[1], sys.argv[2:]; t = open(p, encoding="utf-8").read()
if not pairs or len(pairs) % 2: sys.exit(3)
for old, new in zip(pairs[::2], pairs[1::2]):
    if t.count(old) != 1: sys.exit(3)
    t = t.replace(old, new)
open(p, "w", encoding="utf-8").write(t)
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 120 bash "$T/t/tests/test-friction-row.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "no blob-sha check"            '[ "$(git hash-object "$W/cur")" = "$sha" ] && break' 'break'
m "duplicate not refused"        '[ -z "$dup" ] || die 4 "already on' 'true || die 4 "already on'
m "duplicate by prefix"          'function key(t) { ucells(t); return ucell(t, 1) SUBSEP ucell(t, 2) SUBSEP ucell(t, 3) }' 'function key(t) { ucells(t); return ucell(t, 1) SUBSEP ucell(t, 2) SUBSEP substr(ucell(t, 3), 1, 3) }'
m "duplicate needs all four cells" 'return ucell(t, 1) SUBSEP ucell(t, 2) SUBSEP ucell(t, 3) }' 'return ucell(t, 1) SUBSEP ucell(t, 2) SUBSEP ucell(t, 3) SUBSEP ucell(t, 4) }'
m "the row goes to the end of file" 'head -n "$last" "$W/cur" > "$W/new"' 'cat "$W/cur" > "$W/new"; last=999999'
m "no table is accepted"         'function lp_end() { if (LP_ST < 2) {' 'function lp_end() { if (0) {'
m "status dropped on the read"   'on $BRANCH of $REPO ($(http_status))"' 'on $BRANCH of $REPO"'
m "status dropped on the content read" 'the content of $FPATH ($(http_status))"' 'the content of $FPATH"'
m "the whole gh text shown"      "s=\$(grep -m1 -oE 'HTTP [0-9]{3}' \"\$W/err\" 2>/dev/null); s=\${s%%\$'\\n'*}" 's=$(cat "$W/err")'   # the from-text must equal scripts/friction-row.sh
m "loopback allowed"             '|127\.[0-9]{1,3}|' '|'
m "no retry on a stale write"    '&& [ "$try" -lt 3 ]; then return 1; fi' '&& [ "$try" -lt 1 ]; then return 1; fi'
m "retries without end"          '&& [ "$try" -lt 3 ]; then return 1; fi' '&& [ "$try" -lt 99 ]; then return 1; fi'
m "the write carries no sha"     "'{message:\$m, sha:\$s, branch:\$b, content:\$c}'" "'{message:\$m, sha:\"\", branch:\$b, content:\$c}'"
m "another branch"               '--arg b "$BRANCH"' '--arg b "other"'
m "private address allowed"      'die 22 "a row holds a private network address' 'true "a row holds a private network address'
m "e-mail address allowed"       'die 22 "a row holds an e-mail address' 'true "a row holds an e-mail address'
m "e-mail: one domain label only" "@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}'" "@[A-Za-z0-9-]+\\.[A-Za-z]{2,}'"
m "pipes not escaped"            'if (c == "|" && b % 2 == 0) o = o' 'if (0) o = o'
m "a pipe after an even backslash run kept" 'if (c == "|" && b % 2 == 0) o = o' 'if (c == "|" && b == 0) o = o'
m "the row check skipped"        '[ -z "$BAD" ] || die 22 "not a ledger row' 'true || die 22 "not a ledger row'
m "a line break allowed"         'die 22 "a cell holds a line break' 'true "a cell holds a line break'
m "an empty cell allowed"        '[ -n "$s" ] || die 22 "an empty cell' '[ -n "$s" ] || true "an empty cell'
m "dry run sends"                'if [ "$DRY" -eq 1 ]; then
    echo "friction-row: dry run, nothing sent. Would append' 'if [ "$DRY" -eq 7 ]; then
    echo "friction-row: dry run, nothing sent. Would append'
m "no newline before the row"    '[ -z "$(tail -c1 "$W/new")" ] || echo >> "$W/new"' ':'
m "symlinked row file read"      '[ -f "$ROWFILE" ] && [ ! -L "$ROWFILE" ] || die 22' '[ -f "$ROWFILE" ] || die 22'
m "name not checked"             '[[ "$w" =~ $WHO_RE ]] || return 1' 'true || return 1'   # was "name not reduced" (the reduction is gone: a bad name is refused)
m "scratch left behind"          "trap 'rm -rf -- \"\${W:?}\"' EXIT" "trap ':' EXIT"
m "a refused write reads as 5"   'die 3 "the write was refused' 'die 5 "the write was refused'
m "the write error shows gh's text" 'die 3 "the write was refused ($(http_status))"' 'die 3 "the write was refused ($(http_status)): $(head -c 200 "$W/err")"'
# --shipped and --count (Sen 2026-12-17)
m "shipped: any key count is fine"  '[ "$nh" -eq 1 ] || die 22 "the key matches' '[ "$nh" -ge 1 ] || die 22 "the key matches'
m "shipped: no row is fine"         '[ "$nh" -ge 1 ] || die 22 "no dated row' 'true || die 22 "no dated row'
# three checks keep a mark off the header: this search takes dated lines only, the header is never in the parser's table
# lines, and the marked row must be a ledger row. Each alone is enough, so all three go
m "shipped: the header is a row"    "grep -nE '^\\| [0-9]{4}-.* \\|\$' \"\$W/cur\" | grep -F" "grep -nE '^\\| .* \\|\$' \"\$W/cur\" | grep -F" \
  'if (n in C) print }' 'print }' '[ -z "$why" ] || die 22 "the marked row' 'true || die 22 "the marked row'
m "shipped: a commit of N rows"     '[ "$na" -eq 1 ] || die 22 "commit' '[ "$na" -ge 1 ] || die 22 "commit'
m "shipped: a row edited since"     '[ -s "$W/hits.all" ] || die 22 "the row commit' 'true || die 22 "the row commit'
m "shipped: commit read fails open" '|| die 3 "could not read commit' '|| true "could not read commit'
m "shipped: the same fix twice"     '&& die 4 "already marked' '&& true "already marked'
m "shipped: any fix text"           '[[ "$SFIX" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40}$ ]] || die 22' 'true || die 22'
m "shipped: an empty key"           '[ -n "$SROW" ] || die 22' 'true || die 22'
m "shipped: no date in the mark"    'new="$pre $fixc; fixed: $SFIX $SDATE |"' 'new="$pre $fixc; fixed: $SFIX |"'
m "shipped: the mark replaces the cell" 'new="$pre $fixc; fixed:' 'new="$pre fixed:'
m "shipped: dry run sends"          'printf '"'"'%s\n'"'"' "$new"; exit 0' 'printf '"'"'%s\n'"'"' "$new"'
m "shipped: a stray argument"       '    [ "$#" -eq 0 ] && [ -z "$ROWFILE" ] || usage
    [ "$MODE" != shipped ]' '    [ "$MODE" != shipped ]'
m "count: earliest mark counts"     "| sort | tail -n 1)" "| sort | head -n 1)"
m "count: since is exclusive"       '[[ ! "$latest" < "$SINCE" ]]' '[[ "$latest" > "$SINCE" ]]'
m "count: free-text fixed counts"   "MARK='fixed: ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40} [0-9]{4}-[0-9]{2}-[0-9]{2}'" "MARK='fixed: [^ ]+'"
m "count: any since text"           '|| die 22 "--since takes YYYY-MM-DD"' '|| true'
m "count: since without count"      '[ -z "$SINCE" ] || [ "$MODE" = count ] || usage' ':'
# --dated, --closed and the count's new fields (2026-12-18)
m "dated: a second due mark, not replaced" 'if (i > 1 && s ~ /^due:' 'if (0 && s ~ /^due:'
m "dated: any date shape"           '&& [ "$(TZ=UTC date -d "$DDATE" +%Y-%m-%d 2>/dev/null)" = "$DDATE" ]' '&& true'
m "dated: any owner"                '[[ "$DOWNER" =~ ^[A-Za-z][A-Za-z0-9._-]{0,39}$ ]]' 'true'
m "dated: the same mark twice"      'case "$old" in *"; $MTEXT; "*|*"; $MTEXT |"*) die 4' 'case "$old" in *"; NEVER; "*|*"; NEVER |"*) die 4'
m "dated: a closed row dated"       '[ "$(last_state "$old")" != closed ] || die 22 "that row is closed' 'true || die 22 "that row is closed'
m "closed: closed twice"            '[ "$(last_state "$old")" != closed ] || die 4 "already closed' 'true || die 4 "already closed'
m "closed: a ; in the reason"       "*';'*) die 22 \"the reason holds a ';'" "*';'*) : \"the reason holds a ';'"   # not the --cmd-lost one
m "closed: no length cap"           '[ "${#CREASON}" -le 200 ]' '[ "${#CREASON}" -le 2000 ]'
m "closed: the mark skips the public check" 'then printf '"'"'%s\n'"'"' "$MTEXT" > "$W/mark"; public_check "$W/mark"' 'then :'
m "closed: an empty reason"         '[ -n "$CREASON" ] || die 22' 'true || die 22'
m "closed: no date in the mark"     'MTEXT="closed: $CREASON $SDATE"' 'MTEXT="closed: $CREASON"'
m "count: dated not counted"        'grep -qE "$DUE" && dated=' 'false && dated='
m "count: any 'due' text is a mark" "DUE='; due: [0-9]{4}-[0-9]{2}-[0-9]{2} [A-Za-z][A-Za-z0-9._-]*( \\([^;|()]+\\))?(; | \\|\$)'" "DUE='due'"
# --dated --reason (2026-12-25)
m "reason: not written"             'MTEXT="$MTEXT ($DREASON)"' ':'
m "reason: not trimmed"             'DREASON="${DREASON#"${DREASON%%[![:space:]]*}"}"; DREASON="${DREASON%"${DREASON##*[![:space:]]}"}"' ':'
m "reason: a paren taken"           "*'('*|*')'*) die 22 \"the --reason holds" "*'@@'*) die 22 \"the --reason holds"
m "reason: a ; taken"               "*';'*) die 22 \"the --reason holds a ';'" "*';'*) : \"the --reason holds a ';'"
m "reason: no length cap"           '[ "${#DREASON}" -le 200 ]' '[ "${#DREASON}" -le 2000 ]'
m "reason: without --dated"         '[ "$DRSET" -eq 0 ] || [ "$MODE" = dated ] ||' 'true ||'
m "reason: count misses the mark"   "[A-Za-z][A-Za-z0-9._-]*( \\([^;|()]+\\))?(; | \\|\$)'" "[A-Za-z][A-Za-z0-9._-]*(; | \\|\$)'"
m "reason: the owner unread"        '[A-Za-z][A-Za-z0-9._-]*( \([^;|()]+\))?(;|$)/) {' '[A-Za-z][A-Za-z0-9._-]*(;|$)/) {'
m "reason: a reasoned mark kept on a re-date" '[A-Za-z][A-Za-z0-9._-]*( \([^;|()]+\))?$/) { if (put) continue' '[A-Za-z][A-Za-z0-9._-]*$/) { if (put) continue'
m "reason: not scanned"             'scrub_check "$W/reason" "the --reason"' ':'
m "count: closed not counted"       '[ "$(last_state "$r")" != closed ] || closed=' 'true || closed='
m "count: the new fields first"     'echo "shipped=$shipped since=${SINCE:-all} marked=$marked rows=$rows dated=$dated closed=$closed"' 'echo "dated=$dated closed=$closed shipped=$shipped since=${SINCE:-all} marked=$marked rows=$rows"'
m "by commit: a marked row is lost" '$0 == a || index($0, p) == 1' '$0 == a'
m "by commit: a bare prefix"        'p = substr(a, 1, length(a) - 2) "; "' 'p = substr(a, 1, length(a) - 2)'
# the write pacer (2026-12-18)
m "pacer: the PUT bypasses it"      '$("$GHP" api -X PUT' '$(gh api -X PUT'
m "pacer: its refusal not named"    '[ "$prc" -ne 75 ] || die 3' 'true || die 3'
m "pacer: none beside the script"   '[ -x "$GHP" ] || die 3' 'true || die 3'
# personal data (2026-12-20): mail message ids and names
m "pd: mail id not refused"        'die 22 "a row holds a mail message id' 'true || die 22 "a row holds a mail message id'
m "pd: mail link not seen"         "grep -qiE 'mail\.google\.com' \"\$1\"" 'false'
m "pd: mail id needs no mail word" "grep -iE 'mail|thread|message|inbox' \"\$1\"" 'cat "$1"'
m "pd: a name hit is not refused"  '         die 22 "a row holds personal data' '         true || die 22 "a row holds personal data'
m "pd: pass failure refuses"       '*) echo "friction-row: note: the personal-data pass could not run' '*) die 22 "x"; echo "friction-row: note: the personal-data pass could not run'
m "pd: seam ignored"               '"${DREAMTEAM_FRICTION_PD_SCAN:-$HOME/.claude/scripts/pd-scan}"' '"$HOME/.claude/scripts/pd-scan"'
m "pd: missing pass refuses"       '    echo "friction-row: note: no personal-data pass on this host' '    die 22 "x"; echo "friction-row: note: no personal-data pass on this host'
# the Lane column, --count --by-lane, --migrate-lane (Flow 630329cd, 2026-12-19)
m "lane: no WHO falls back to the host" "[ -n \"\$w\" ] || { printf 'fleet'; return 0; }" "[ -n \"\$w\" ] || { printf '%s' \"\$(hostname)\"; return 0; }"
m "lane: a bad WHO taken"           'FILER=$(filer) || die 22' 'FILER=$(filer) || FILER=${DREAMTEAM_FRICTION_WHO:-x} || die 22'
m "filer: the commit names the host" 'MSG="docs(friction): one row ($LABEL)"' 'MSG="docs(friction): one row ($LABEL) from $(hostname)"'
m "filer: the commit names the lane" 'MSG="docs(friction): one row ($LABEL)"' 'MSG="docs(friction): one row ($LABEL) from $FILER"'
m "lane: the checks see four cells" 'public_check "$W/rows5"' 'public_check "$W/rows"'
m "lane: the Lane header not seen"  'LP_HAS = (t ~ /\| *Lane *\|/) ? 1 : 0' 'LP_HAS = 0'
m "lane: the row written without it" 'cat "$W/put" >> "$W/new"' 'cat "$W/rows" >> "$W/new"'
m "lane: put before the first cell" 'return substr(r, 1, UPOS[n]) " " L " |" substr(r, UPOS[n] + 1) }' 'return substr(r, 1, UPOS[1]) " " L " |" substr(r, UPOS[1] + 1) }'
m "by-lane: a word inside a word closes" '!~ /(^|[^a-z0-9_])(closed|shipped|fixed|merged|done)([^a-z0-9_]|$)/' '!~ /(closed|shipped|fixed|merged|done)/'
m "by-lane: the due owner ignored"  'L = due_owner(fix)
      if (L == "" && n == 5)' 'L = ""
      if (L == "" && n == 5)'
m "by-lane: the Lane cell not checked" 'L = lname(ucell(t, 4))' 'L = ucell(t, 4)'
m "by-lane: unparsed rows not counted" 'if (k == "bad" && dated(t)) { un++; next }' 'if (0) { un++; next }'
m "by-lane: a structural problem counted" 'if (LP_NS) { print LP_S1 > "/dev/stderr"; exit 3 }' 'if (0) { exit 3 }'
m "by-lane: --out directory not made" 'mkdir -p -- "$od" || die 3' 'true || die 3'
m "by-lane: --out without --by-lane" '[ -z "$OUT" ] || [ "$BYLANE" = 1 ] || usage' 'true || usage'
# the buckets (Flow 127a0b36)
m "buckets: shipped not read"          'if (has_fixed(fix)) return "shipped"' 'if (0) return "shipped"'
m "buckets: closed not read"           'if (fix ~ /; closed: [^;|]+ ' 'if (0 && fix ~ /; closed: [^;|]+ '
m "buckets: dated not read"            'if (fix ~ /; due: [0-9][0-9][0-9][0-9]' 'if (0 && fix ~ /; due: [0-9][0-9][0-9][0-9]'
m "buckets: dated before closed"       'if (has_fixed(fix)) return "shipped"' 'if (has_fixed(fix)) return "shipped"; if (due_owner(fix) != "") return "dated"'
m "buckets: closed before shipped"     'if (has_fixed(fix)) return "shipped"' 'if (fix !~ /; closed: / && has_fixed(fix)) return "shipped"'
m "buckets: a short sha is a mark"     'if (i >= 7 && i <= 40) return 1' 'if (i <= 40) return 1'
m "buckets: a long sha is a mark"      'if (i >= 7 && i <= 40) return 1' 'if (i >= 7) return 1'
m "buckets: a 40-hex sha is none"      'if (i >= 7 && i <= 40) return 1' 'if (i >= 7 && i < 40) return 1'
m "buckets: owner/repo@ not taken"     'sub(/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+@/, "", w)' 'w = w'
m "buckets: only the first fixed read" 'while ((i = index(rest, "fixed: ")) > 0) { rest = substr(rest, i + 7); w = rest' 'if ((i = index(rest, "fixed: ")) > 0) { rest = substr(rest, i + 7); w = rest'
m "buckets: any word is a sha"         'if (w ~ /^[0-9a-f]+ [0-9]' 'if (w ~ /^[0-9a-z]+ [0-9]'
m "buckets: closed with no reason"     '/; closed: [^;|]+ [0-9]' '/; closed: [^;|]*[0-9]'
m "buckets: closed only at the end"    '[0-9][0-9](; |$)/) return "closed"' '[0-9][0-9]$/) return "closed"'
m "buckets: closed not after a ;"      'if (fix ~ /; closed: ' 'if (fix ~ /closed: '
m "buckets: the whole row read"        'bk[L, bucket(fix)]++' 'bk[L, bucket(t)]++'
m "buckets: only open rows counted"    'all[L]++; bk[L, bucket(fix)]++; if (is_open(fix)) cnt[L]++' 'if (is_open(fix)) { cnt[L]++; all[L]++; bk[L, bucket(fix)]++ }'
m "buckets: lanes counts every row"    'if (is_open(fix)) cnt[L]++' 'cnt[L]++'
m "buckets: a lane with none open shown" '$l[] | select(.open > 0) | {(.lane): .open}' '$l[] | {(.lane): .open}'
m "buckets: closed and dated swapped"  '(bk[k, "closed"] + 0) "\t" (bk[k, "dated"] + 0)' '(bk[k, "dated"] + 0) "\t" (bk[k, "closed"] + 0)'
m "buckets: fleet null on an empty ledger" '[$l[].n[$i]] | add // 0' '[$l[].n[$i]] | add'
m "buckets: no taken_at"               'main: $main, taken_at: $at,' 'main: $main,'
m "migrate: the separator not widened" 'if (!LP_HAS) { print "|---|---|---|---|---|"; ch++ } else print' 'if (0) { print "|---|---|---|---|---|"; ch++ } else print'
m "migrate: stops at a blank line"  'if (t == "") return "blank"' 'if (t == "") { LP_ST = 3; return "post" }'
m "migrate: a short row given a lane" 'if (c != 4 && !(has && c == 5)) return' 'if (c > 4 && !(has && c == 5)) return'
m "migrate: an old copy row skipped" 'if (k == "row" && ucells(t) == 4)' 'if (k == "row" && ucells(t) == 99)'
m "migrate: the due owner ignored"  'L = due_owner(fix); if (L != "") return L' 'L = ""'
m "migrate: a lane inside a word"   'if (b !~ /[a-z0-9_-]/ && a !~ /[a-z0-9_-]/)' 'if (1)'
m "migrate: the last lane named wins" 'if (bp == 0 || q < bp)' 'if (bp == 0 || q > bp)'
m "migrate: nothing to do is a write" '[ "${nch:-0}" -gt 0 ] || die 4' 'true || die 4'
m "migrate: a bad lanes file taken" '[ -z "$BADL" ] || die 22' 'true || die 22'
# round 1 on PR 544: the header first, the table's scope, rows that do not fit
m "migrate: the header not converted" 'if (!LP_HAS) { print "| Date | Tool | What happened | Lane | Fix |"; ch++ } else print' 'print'
m "migrate: only a spaced header known" 'function ledger_hdr(t) { return t ~ /^\| *Date *\| *Tool *\| *What happened *\|( *Lane *\|)? *Fix *\|$/ }' 'function ledger_hdr(t) { return t ~ /^\| Date \| Tool \| What happened \|( Lane \|)? Fix \|$/ }'
m "migrate: trailing blanks kept"   'function rtrim(x) { sub(/[ \t]+$/, "", x); return x }' 'function rtrim(x) { return x }'
m "migrate: an unknown header passes" 'if (hdr_like(t)) lp_struct("a ledger header this script' 'if (0) lp_struct("a ledger header this script'
m "migrate: separator cells unchecked" 'if (k != (LP_HAS ? 5 : 4))' 'if (0)'
m "migrate: a dated row after the table taken" 'else if (dated_like(t)) lp_struct("a dated row after' 'else if (0) lp_struct("a dated row after'
m "parser: a dated row before the header taken" 'else if (dated_like(t)) lp_struct("a dated row before' 'else if (0) lp_struct("a dated row before'
m "parser: a second header in the table swallowed" 'if (hdr_like(t)) { lp_struct("a second ledger header"); return "bad" }' 'if (0) { return "bad" }'
m "parser: a separator in the table swallowed" 'if (ledger_sep(t)) { lp_struct("a separator line inside' 'if (0) { lp_struct("a separator line inside'
m "parser: a second header after the table missed" 'if (hdr_like(t)) lp_struct("a second ledger header (after' 'if (0) lp_struct("a second ledger header (after'
m "migrate: an undated row passed over" 'if (!dated(t)) return "a table row with no date' 'if (0) return "a table row with no date'
m "migrate: a compact row passed over" 'if (t !~ /^\| / || substr(t, length(t) - 1) != " |") return' 'if (0) return'
m "migrate: Lane put before the last cell of a misfit row" 'if (c != 4 && !(has && c == 5)) return' 'if (0) return'
m "migrate: only the first misfit named" 'function lp_bad(m) { LP_NE++; LP_E = LP_E' 'function lp_bad(m) { LP_NE++; if (LP_NE == 1) LP_E = LP_E'
m "migrate: a structural problem drops the row list" 'printf "%s", LP_E > "/dev/stderr"; exit 2 }' 'printf "%s\n", LP_S1 > "/dev/stderr"; exit 2 }'
m "migrate: the refusal read as a failure" 'if [ "$arc" -eq 2 ]; then' 'if [ "$arc" -eq 99 ]; then'
m "migrate: only spaced pipes count as breaks" 'if (c != "|") continue' 'if (c != "|" || substr(t, i - 1, 1) != " " && i > 1) continue'
m "migrate: an escaped pipe counted as a break" 'if (c == "\\") { i++; continue }' 'if (0) { i++; continue }'
m "migrate: mixed spacing passed over" 'if (UMIX) return' 'if (0) return'
m "migrate: the offending lines not printed" '"$W/nch"; } >&2' '/dev/null; } >&2'
m "row: the insertion point not the parsed last row" 'last=$LP_LAST' 'last=$(grep -c "" "$W/cur")'
m "row: misfits refused (LP_NS back to LP_NE)" 'if [ "$LP_NS" -gt 0 ]; then' 'if [ "$LP_NE" -gt 0 ]; then'
m "row: ambiguity taken" 'if [ "$LP_NS" -gt 0 ]; then' 'if [ 0 -gt 0 ]; then'
m "row: misfits filed silently" 'if [ "$LP_NE" -gt 0 ]; then
    echo' 'if [ 0 -gt 0 ]; then
    echo'
m "row: inserted before trailing misfits" 'lp_bad(why); LP_LAST = FNR; return "bad"' 'lp_bad(why); return "bad"'
m "parser: an undated line in the table read as a misfit" 'if (!dated(t)) { lp_struct("a table line with no date' 'if (!dated(t)) { lp_bad("a table line with no date'
m "r4: header ambiguity strict again"   'function hdr_like(t) { return tolower(lstrip(t)) ~ /^\| *date *\|/ }' 'function hdr_like(t) { return t ~ /^\| *Date *\|/ }'
m "r4: tabs not read as blanks"          'function lstrip(t) { gsub(/\t/, " ", t); sub(/^ +/, "", t); return t }' 'function lstrip(t) { sub(/^ +/, "", t); return t }'
m "r4: an indented dated row after the table missed" 'else if (dated_like(t)) lp_struct("a dated row after' 'else if (dated(t)) lp_struct("a dated row after'
m "r4: an indented dated row before the header missed" 'else if (dated_like(t)) lp_struct("a dated row before' 'else if (dated(t)) lp_struct("a dated row before'
m "r4: an indented line under the table missed" 'else if (t !~ /^\|/) { lp_struct("an indented table line' 'else if (0) { lp_struct("an indented table line'
m "r4: fences not tracked"               'if (k) { LP_FN = k; LP_FC = FCH' 'if (0) { LP_FN = k; LP_FC = FCH'
m "r4: a fence never closes"             'if (k >= LP_FN && FCH == LP_FC && FREST == "") LP_FN = 0' 'if (0) LP_FN = 0'
m "r4: a fence closed by the other char" 'if (k >= LP_FN && FCH == LP_FC && FREST == "") LP_FN = 0' 'if (k >= LP_FN && FREST == "") LP_FN = 0'
m "r4: a fence closed by a shorter one"  'if (k >= LP_FN && FCH == LP_FC && FREST == "") LP_FN = 0' 'if (FCH == LP_FC && FREST == "") LP_FN = 0'
m "r4: a fence under the header passed"  'if (LP_ST == 1) { LP_ST = 2; LP_LAST = FNR; lp_struct("no separator line under the ledger header") }' 'if (0) { LP_ST = 2 }'
m "r4: a fence does not end the table"   '    else if (LP_ST == 2) LP_ST = 3
    return "fence" }' '    return "fence" }'
m "r4: a mark finds a line outside the ledger" 'if (n in C) print }' 'print }'
m "r4: the marked row not checked"       '[ -z "$why" ] || die 22 "the marked row' 'true || die 22 "the marked row'
# no_ctl and the row check (lp_rowcheck, "r5: control bytes pass the row check") read the same lines: both go
m "r4: control characters written"       'if LC_ALL=C grep -q '"'"'[[:cntrl:]]'"'"' "$1"; then die' 'if false; then die' \
  'if (has_ctl(t)) return "a control character in the row' 'if (0) return "a control character in the row'
m "r4: row file rows not normalised"     'awk '"'"'{ sub(/[ \t]+$/, ""); print }'"'"' > "$W/rows"' 'awk '"'"'{ print }'"'"' > "$W/rows"'
m "r4: the incident key not on cells"    'FNR == NR { kk = key($0);' 'FNR == NR { kk = $0;'
m "r4: a misfit row not an incident"     'if ((k == "row" || k == "bad") && ucells(t) >= 3' 'if (k == "row" && ucells(t) >= 3'
m "r4: sort status ignored"              '[ "${ps[0]}" -eq 0 ] && [ "${ps[1]}" -eq 0 ] ||' '[ "${ps[0]}" -eq 0 ] ||'
m "r4: a final newline added"            'truncate -s -1 "$W/new" || die 3' 'true || die 3'
# round 5 (xreview DO-NOT-MERGE at 2a146f2) and the self-review of round 6
m "r5: comments not refused"             'if (LP_ST < 3 && index(t, "<!--")) {' 'if (0) {'
m "r5: a comment inside the table passes" 'if (LP_ST < 3 && index(t, "<!--")) {' 'if (LP_ST < 2 && index(t, "<!--")) {'
m "r5: a written row may open a comment" 'if (index(t, "<!--")) return "an HTML comment opener' 'if (0) return "an HTML comment opener'
m "r5: Lane placed a cell early"         'return substr(r, 1, UPOS[n]) " " L " |" substr(r, UPOS[n] + 1) }' 'return substr(r, 1, UPOS[n - 1]) " " L " |" substr(r, UPOS[n - 1] + 1) }'
m "r5: infer reads the cell before Fix"  'n = ucells(r); fix = ucell(r, n);' 'n = ucells(r); fix = ucell(r, n - 1);'
m "r5: control bytes pass the row check" 'if (has_ctl(t)) return "a control character in the row' 'if (0) return "a control character in the row'
m "r5: a batch repeat not refused"       'if (kk in K) { print "BATCH\t" $0; exit }' 'if (0) { print "BATCH\t" $0; exit }'
m "r5: a batch repeat as already on main" 'die 22 "two rows of the batch' 'die 4 "two rows of the batch'
m "r5: date status ignored"              'at=$(date -Iseconds) && [[' 'at=$(date -Iseconds); [[ -n "$at" ]] && [['
m "r5: the time not validated"           '[[ "$at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$ ]] \
    && [ "$(date -d "$at" -Iseconds 2>/dev/null)" = "$at" ] || die 3' '[[ -n "$at" ]] || die 3'
m "r5: a directory destination accepted" '[ ! -d "$OUT" ] || die 22 "--out' 'true || die 22 "--out'
m "r5: mv without -T"                    'mv -T -f -- "$tmpo" "$OUT"' 'mv -f -- "$tmpo" "$OUT"'
m "r5: marks lose the | before Fix"      'function fix_pre(r,   n) { n = ucells(r); return substr(r, 1, UPOS[n]) }' 'function fix_pre(r,   n) { n = ucells(r); return substr(r, 1, UPOS[n] - 1) }'
m "r5: an empty Fix takes due: bare"     'put = 0; if (NF == 0) a[++n] = ""' 'put = 0'
m "r5: marks keep the Fix cell blank"    'sub(/^ /, "", x); sub(/[ \t]+$/, "", x); return x }' 'return x }'
# round 6 (xreview DO-NOT-MERGE at f8e08da, fixed in the PR)
m "r6: raw HTML not refused"             'if (LP_ST < 3 && t ~ /^ ? ? ?<[A-Za-z\/]/) {' 'if (0) {'
m "r6: HTML inside the table passes"     'if (LP_ST < 3 && t ~ /^ ? ? ?<[A-Za-z\/]/) {' 'if (LP_ST < 2 && t ~ /^ ? ? ?<[A-Za-z\/]/) {'
m "r6: indented HTML passes"             't ~ /^ ? ? ?<[A-Za-z\/]/) {' 't ~ /^<[A-Za-z\/]/) {'
m "r6: closing tags pass"                't ~ /^ ? ? ?<[A-Za-z\/]/) {' 't ~ /^ ? ? ?<[A-Za-z]/) {'
m "r6: any < is HTML"                    't ~ /^ ? ? ?<[A-Za-z\/]/) {' 't ~ /^ ? ? ?</) {'
m "r6: NUL not counted"                  '[ "$(tr -d '"'"'\000'"'"' < "$W/cur" | wc -c)" -eq "$(wc -c < "$W/cur")" ] || die 22' 'true || die 22'
m "r6: the time not read back"           '    && [ "$(date -d "$at" -Iseconds 2>/dev/null)" = "$at" ] || die 3' '    || die 3'
# (the shape check alone, unanchored or gone, is equivalent while the read-back stands: a value that reads back equal to
# date -d ... -Iseconds has that shape; the read-back alone is "the time not read back" above)
# Flow 96130328 (Sen 2027-01-02 02:14): a names scan that did not run is a 3, never a note and a write
m "96130328: no scrub-check writes"      '[ -f "$sc" ] || die 3 "no scrub-check on this host' '[ -f "$sc" ] || return 0; : die 3 "no scrub-check on this host'
m "96130328: no deny-list writes"        '       die 3 "no private deny-list on this host' '       return 0; die 3 "no private deny-list on this host'
m "96130328: the share clone not looked" '[ -f "$sc" ] || sc="$HOME/.local/share/fax-console/scripts/scrub-check.sh"' ':'
echo "perturb-friction-row: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
