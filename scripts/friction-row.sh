#!/usr/bin/env bash
# dreamteam — friction-row.sh: put a tooling-friction row on MAIN, in one step, from any host.
#
#   friction-row.sh "<tool>" "<what happened>" "<fix, or 'open'>"     one row, dated now
#   friction-row.sh --cmd "<exact command>" "<tool>" "<what>" "<fix>"  … with the command it blocked: "; cmd: <command>"
#   friction-row.sh --cmd-file <file|-> "<tool>" "<what>" "<fix>"      … the command from a file or stdin (heredocs)
#   friction-row.sh --cmd-lost '<reason>' "<tool>" "<what>" "<fix>"    … the command was not kept: "; cmd: lost (<reason>)"
#   friction-row.sh --lane-names-ok '<reason>' "<tool>" "<what>" "<fix>"  … a deny-list hit written anyway: "; lane names ok: <reason>"
#   friction-row.sh --row-file <file>                                  rows already written (each a whole table row)
#   friction-row.sh --dry-run …                                        print what would be appended; send nothing
#   friction-row.sh --shipped <row> <fix>                              mark one row shipped: "; fixed: <fix> <date>"
#   friction-row.sh --dated <row> <YYYY-MM-DD> <owner> [--reason '<why>'] give one row a due date: "; due: <date> <owner>"
#                                                                      (with --reason: "; due: <date> <owner> (<why>)")
#   friction-row.sh --closed <row> '<reason>'                          close one row: "; closed: <reason> <today>"
#   friction-row.sh --reopen <row> '<reason>'                          reopen a closed row: "; reopened: <reason> <today>"
#   friction-row.sh --count [--since YYYY-MM-DD]                       print shipped= since= marked= rows= dated= closed=
#   friction-row.sh --count --by-lane [--out <file>]                   rows per lane as JSON: open, and by bucket (the plan)
#   friction-row.sh --migrate-lane --lanes <file>                      give every row its Lane cell (once; then stragglers)
#
# Why this exists (lead's order 2026-12-01, Flow row "Friction rows need a mechanism"): docs/TOOLING-FRICTION.md lives
# in a Syncthing'd tree. A lane that appends its row to that working copy and stops there leaves an uncommitted edit on
# every host; the align script then refuses on each of them until someone merges by hand, and rows were lost that way
# before. Three lanes did it in one morning. A row goes to main with this command, never only into the synced copy.
#
# How: GitHub's contents API, REST only (`gh api`), no checkout, no pull, no push from a tree:
#   1. read main's file and its blob sha; the content must hash to that sha (a half-read file is never the base);
#   2. refuse a row whose incident is already there (same date, tool and what happened: the first three cells; the
#      fix cell may differ, an "open" row filed again as "fixed" is still the same incident), a line that is not a
#      ledger row by the parser's own rule (below: dated, spaced, four cells as GitHub counts them, no mixed spacing;
#      and five once the Lane cell is in), and text this PUBLIC repo must not carry: a private network address (an RFC 1918 or loopback
#      IP address, nothing else is meant by "private address" here) or an e-mail address;
#   3. ONE PUT of the old content with the rows placed right after the last line of the LEDGER as the one parser
#      reads it (THE LEDGER, below; not at the end of the file, never in another table). A structural problem
#      (ambiguity) is refused, 22, every problem listed; existing misfit rows are tolerated, with one line on stderr
#      ("N existing row(s) do not fit the ledger; run --migrate-lane --dry-run"). Carrying that sha: GitHub refuses it when main's file changed in
#      between (two lanes at once), and then the command reads again and appends again, three tries in all. It never
#      overwrites a row somebody else added.
# A guard's or hook's row carries the exact command it blocked (2026-12-20: three guard rows of 2026-12-19 were closed
#   "not reproducible" because none kept the command; the two that kept it reproduced in minutes). A NEW row whose TOOL
#   cell matches /guard|hook/ (any case) is refused (22) unless it carries a "cmd:" field: --cmd, --cmd-file, or
#   --cmd-lost '<reason>' when the command truly is gone (the gap is then written on the row, never silent). In a
#   --row-file each such row must hold "cmd: <…>" itself. Trade-off, measured on the ledger's 792 rows on 2026-12-20: 278
#   tool cells match; a guard filed under another name (mem-gate.sh, vault-gate, no-valuables-in-tmp.sh, a lead's
#   name) is not caught, and a hook that blocks nothing (SessionStart, hooks.json loading, time-anchor) is: that row
#   uses --cmd-lost with its reason. The command goes through scripts/lib/friction_cmd.py (redaction, /home/<user> to
#   ~, '|' escaped, line breaks as '⏎', mark words escaped, 600 characters; its header says what it cannot catch) and
#   is appended to the what-happened cell. Any new row holding a "cmd:" field is then scanned by gitleaks when gitleaks
#   is on PATH (`gitleaks dir`, the row text in the scratch dir): a finding refuses the row (22), a scanner failure is
#   3, nothing sent either way; without gitleaks a note says the redactor alone checked it.
# The private deny-list (Flow 96f3a497, 2026-12-27: a row naming a lane reached this public ledger, the tool never
#   scrubbed): a new row's text (the Lane cell left out: it names the filer by design) and a --closed reason go through
#   scrub-check --message --require-deny (fax-console's: ~/Projects, else ~/srv/wt; DREAMTEAM_FRICTION_SCRUB overrides) before any call. A
#   deny-list hit (a lane, host or account name) refuses (22), the rule named, never the value, unless
#   --lane-names-ok '<reason>' is given with a row from three arguments: the row is written with "; lane names ok:
#   <reason>" in its what-happened cell (the row only: the commit message is refused all the same). A finding of the
#   generic rules alone is a note. Where the private deny-list is not (no scrub-check, or none with its list), gitleaks
#   scans the text instead and says lane and host names were NOT checked; with neither it is 3, the hosts that have
#   one named from a private file (~/.config/dreamteam/scanner-hosts); a broken list or a scanner that fails is 3. A --dated mark is not scanned: its owner
#   is a lane name by design. The commit message names no lane in any mode (the filer is in the Lane cell, a --dated
#   owner on its mark) and goes through the same scrub-check before any write (Sen 2026-12-27 08:1x).
# --shipped (Sen 2026-12-17: "tooling fixes shipped" must be countable): <row> is the commit that added the row (a sha;
#   it must have added exactly one row, still on main as added) or a key, a plain string found in exactly one dated row.
#   <fix> is a sha or owner/repo@sha. The row's last cell gains "; fixed: <fix> <YYYY-MM-DD>"; the same fix twice is 4.
#   Same read, blob-sha check, single PUT and 409 retry as a new row. Every read takes the sha, then the content; when
#   they disagree (a write landed between) both are read again, three reads at most, then 3 (2026-12-25).
# --dated (2026-12-18): same row lookup, read, check, PUT and retry as --shipped. <date> is a real calendar day
#   (YYYY-MM-DD), <owner> a lane name (a letter, then letters, digits, '.', '_', '-'; 40 at most). A row holds ONE due
#   mark: dating it again REPLACES the mark where it stands (the same date and owner again is 4); a fixed mark before or
#   after it is kept. A closed row is not dated (22). --reason '<why>' (2026-12-25, only with --dated) writes the mark as
#   "due: <date> <owner> (<why>)", so a re-date carries its reason on the row: the --closed reason checks, and '(' or ')'
#   refused too (the parentheses end the reason); the same date, owner and reason again is 4, anything else replaces.
# --closed: the fix cell gains "; closed: <reason> <today>". The reason is trimmed and refused (22) when empty, over 200
#   characters, or holding '|', ';' (it would end the mark and could forge another), a line break, a private address
#   or an e-mail address. A row closed already is 4.
# --reopen: the same reason rules; the closed mark stays and "; reopened: <reason> <today>" goes after it. A row is
#   closed when its LAST closed/reopened mark is closed; a row never closed is 22, one reopened already is 4. --count
#   and --by-lane follow that rule.
#   A row added by a commit is still found by that commit once it carries marks: the added row, its last " |" cut,
#   then "; " must start the line.
# --count reads main and prints one line: shipped = dated rows whose LATEST "fixed: <sha> <date>" mark is on or after
#   --since (all when absent), marked = rows with any mark, rows = dated rows, then dated = rows with a due mark and
#   closed = rows with a closed mark (both totals, --since does not narrow them). Only the marks' own shapes count:
#   free-text "fixed", "due" or "closed" is not a mark. The old fields keep their order (readers parse the line).
# THE LEDGER (xreview r3 on PR 544): ONE parser in the shared awk library (lp) reads it for row mode, --migrate-lane
#   and --count --by-lane, over the WHOLE file: exactly one header line (Date, Tool, What happened, [Lane,] Fix; spaced
#   or compact delimiters, trailing blanks and tabs allowed), a separator with as many cells, then its rows and blank
#   lines up to the first line that is neither. A second ledger header anywhere (even with no rows, even after prose),
#   a dated row outside the table, or a separator, header or undated line inside it is a structural problem
#   (ambiguity); a dated row inside it that is not a ledger row (compact, mixed spacing, the wrong number of cells)
#   is a row problem (a misfit). Nothing is swallowed. Row mode refuses ambiguity and tolerates misfits (it warns);
#   the migration refuses both; --by-lane counts misfits as unparsed and refuses ambiguity.
#   (xreview r4) Ambiguity is found leniently: a header or a dated row with leading blanks, in any case, with tabs for
#   blanks, anywhere outside the table, and an indented table line right under it, all refuse; only the canonical
#   ledger is accepted. A fenced code block (``` or ~~~, up to 3 blanks first) is skipped whole: an example ledger in it
#   is never the ledger, and a file whose only ledger is fenced has none (22). The marks (--shipped, --dated, --closed)
#   go through the same check on every read, the read after a 409 too; they mark only a row of the ledger table that
#   fits, and the marked row must still be a ledger row. Nothing written may hold a control character (a CR, a tab
#   inside a cell, any other C0 byte, DEL): 22. A row file's rows are trimmed of trailing blanks and tabs first, and
#   the same incident is found on the parser's cells, trimmed.
#   (xreview r5) An HTML comment (<!--) before or inside the table refuses (what it hides cannot be read); after the
#   table a ledger-shaped line inside one refuses like any other. A quoted (> ) or listed (- , * , 1. ) table is never
#   the ledger and never ambiguity (GitHub renders it inside the quote or the item); a four-blank-indented one (a code
#   block) refuses. Lane is placed, and Fix read, by the parsed cell boundaries (an empty Fix cell too). The migration
#   checks every row it rewrites (control bytes and the five-cell row) and refuses the whole run. A batch holding the
#   same incident twice is refused (22) before any write. An escaped pipe stays part of a cell, so keys that differ by
#   one compare as different. --out: the time is read and checked first, a directory (or a link to one) is refused,
#   and the file is replaced with mv -T.
#   (xreview r6) A raw HTML line (< then a letter or /, up to 3 blanks first) before or inside the table refuses (22;
#   --by-lane 3), as a comment does: GitHub may render what follows inside an HTML block. A NUL byte anywhere in the
#   file is 22, found on the raw bytes on every read. --out's time is the whole date -Iseconds shape and must read back
#   the same through date -d.
#   Each line is trimmed of trailing blanks and tabs before its cells are read. Cells are counted as GitHub
#   splits them: every | after an EVEN run of backslashes (none included) is a break, inside a code span too.
#   Escaping (cell(), and the --cmd encoder): a | after an even run gets one more backslash, so a\|b becomes a\\\|b
#   and the row keeps its cells.
# The Lane column (Flow 630329cd, 2026-12-19): | Date | Tool | What happened | Lane | Fix |. It sits BEFORE Fix so the
#   fix stays the last cell, the one every reader takes (the plan's burn-down, open_work.py, the marks here). When main's
#   header has a Lane cell, a new row (and each row of a row file, written as the four old cells) gets the filer's lane:
#   the filer (below). The lane is in the row before the public-data, personal-data and gitleaks checks run, so they
#   see it. Without that header a row is written in the old four cells.
# The filer (the commit message's "from <filer>" and the Lane cell, one helper): DREAMTEAM_FRICTION_WHO, else ASK_WHO,
#   used as it is and refused (22, before any call, in every mode that writes) unless it is a lane name
#   (^[a-z0-9][a-z0-9-]{0,31}$); neither set: "fleet". Never the tmux session or the hostname: the ledger and the git
#   log of this repository are public. (Until 2026-12-24 the commit name fell back to them and any name was reduced to
#   plain characters; that is gone on purpose.) The same incident is still the same date, tool and what happened:
#   the lane is not part of it.
# --count --by-lane prints {"lanes": {lane: n}, "unparsed": u, "at": <ISO time>, "main": <blob sha>, "taken_at": <at>,
#   "by_lane": {lane: {rows, shipped, closed, dated, unmarked}}, "fleet": {the same five, summed}} (Flow 127a0b36). Each
#   row is in ONE bucket, by the marks --shipped, --closed and --dated write in its Fix cell, first match in that order,
#   else unmarked; a mark quoted in What happened is not one. unmarked is not n: "fixed in PR 12" as free text has no
#   mark, yet is not open. Both take the lane by the one rule below. The plan's /finish reader takes taken_at, by_lane
#   and fleet; its burn-down reader takes lanes. Rows are read
#   with the one parser: u = dated rows inside the ledger the parser refuses (in no lane; repair them); a structural
#   problem counts nothing (3, the last --out file kept). n = that lane's OPEN rows, a row
#   being open when its Fix cell names none of closed, shipped, fixed, merged, done (whole word, any case: the plan's
#   own fleet rule, so the lanes sum to its fleet total). A row's lane is its due mark's owner when it has one (who owes
#   the fix), else its Lane cell, else "fleet" (a four-cell row, or a cell that is not a lane name). --out <file>
#   writes the JSON there instead (its directory made, a temporary beside it renamed over it: never half a file; a
#   failed read leaves the last file as it was). The plan reads the file the unit names
#   (systemd/dreamteam-friction-by-lane.timer, hourly at :17, Persistent). A failed read, auth included, keeps the
#   last file, so the file can be stale: a reader takes it as valid for at most 3 hours after its "at" (three missed
#   runs) and treats a missing, unparsable or older file as UNKNOWN (no per-lane figure shown), never as zero open
#   rows. That is the reader's rule, and no reader enforces it yet (plan row dcf6ed8b adds one); this script cannot, and the unit's TimeoutStartSec bounds only the
#   timer's run, not a --count started by hand.
# --migrate-lane --lanes <file> (one lane name per line, the Flow lanes): main's ledger without a Lane column gets one,
#   header, separator and every row; each row's lane is its due owner, else the first lane of <file> its Fix cell names
#   as a whole word, else "fleet". With the column already there, only rows with four cells (an old copy of this
#   script wrote them) get theirs; none such: 4. Same read, check, single PUT and retry as the rest (a 409 reads
#   main again and migrates what is there NOW).
#   Scope: THE LEDGER as the one parser reads it (above). The header and separator are converted, each row without
#   its Lane cell gets one, every other line is kept byte for byte. ANY problem the parser names, row or structural,
#   refuses the WHOLE migration (22, no PUT), and EVERY problem is printed, one per line, no cap, so a repair is one
#   pass and Lane is never put inside a Fix. Repair those rows (escape the pipe as \|) and run it again.
# Every write (the PUT) goes through scripts/gh-paced.sh beside this script, the host-wide GitHub write pacer (one
#   bucket for every lane; TOOLING-FRICTION 2026-12-18 18:23: about 400 writes in 15 min from lanes' issue and ledger
#   passes tripped the account's secondary rate limit). Reads go to gh directly. No pacer beside the script: 3, no call.
#   The pacer not taking its token (its exit 75): 3, nothing sent.
# Afterwards the hosts' trees are behind main by one docs commit, like after any merge: the align script brings them
# up (`~/.claude/scripts/align-synced-tree.sh`); nothing is dirty.
#
# Exit: 0 appended, marked or counted (or shown, with --dry-run) · 3 GitHub not reachable or refused · 4 a row (or that
#       fix mark) is already on main ·
#       5 main kept changing (three tries) · 22 bad arguments or a row that is refused.
# Seams (tests): DREAMTEAM_FRICTION_REPO (default jphein/dreamteam), DREAMTEAM_FRICTION_PATH, DREAMTEAM_FRICTION_BRANCH,
#   DREAMTEAM_FRICTION_NOW (the stamp), DREAMTEAM_FRICTION_WHO (else $ASK_WHO, else fleet: the filer, above).
set -uo pipefail
REPO="${DREAMTEAM_FRICTION_REPO:-jphein/dreamteam}"; FPATH="${DREAMTEAM_FRICTION_PATH:-docs/TOOLING-FRICTION.md}"
BRANCH="${DREAMTEAM_FRICTION_BRANCH:-main}"
die() { echo "friction-row: $2" >&2; exit "$1"; }
usage() { sed -n '3,16p' "$0" | sed 's/^# \{0,3\}//' >&2; exit 22; }

DRY=0; ROWFILE=""; MODE=row; SINCE=""; SROW=""; SFIX=""; DDATE=""; DOWNER=""; CREASON=""; MTEXT=""; BYLANE=0; OUT=""
LANESF=""; LANE_RE='^[a-z0-9][a-z0-9-]{0,39}$'
CMDN=0; CMDSRC=""; CMDARG=""; CMDLOST=""; LNOK_SET=0; LNOK=""; DREASON=""; DRSET=0
while [ "$#" -gt 0 ]; do case "$1" in
  --dry-run) DRY=1; shift ;;
  --cmd) [ "$#" -ge 2 ] || usage; CMDN=$((CMDN + 1)); CMDSRC=text; CMDARG=$2; shift 2 ;;
  --cmd-file) [ "$#" -ge 2 ] || usage; CMDN=$((CMDN + 1)); CMDSRC=file; CMDARG=$2; shift 2 ;;
  --cmd-lost) [ "$#" -ge 2 ] || usage; CMDN=$((CMDN + 1)); CMDSRC=lost; CMDLOST=$2; shift 2 ;;
  --lane-names-ok) [ "$#" -ge 2 ] || usage; LNOK_SET=1; LNOK=$2; shift 2 ;;
  --shipped) [ "$#" -ge 3 ] || usage; MODE=shipped; SROW=$2; SFIX=$3; shift 3 ;;
  --dated) [ "$#" -ge 4 ] || usage; MODE=dated; SROW=$2; DDATE=$3; DOWNER=$4; shift 4 ;;
  --closed) [ "$#" -ge 3 ] || usage; MODE=closed; SROW=$2; CREASON=$3; shift 3 ;;
  --reopen) [ "$#" -ge 3 ] || usage; MODE=reopen; SROW=$2; CREASON=$3; shift 3 ;;
  --reason) [ "$#" -ge 2 ] || usage; DREASON=$2; DRSET=1; shift 2 ;;
  --count) MODE=count; shift ;;
  --by-lane) BYLANE=1; shift ;;
  --out) [ "$#" -ge 2 ] || usage; OUT=$2; shift 2 ;;
  --migrate-lane) MODE=migrate; shift ;;
  --lanes) [ "$#" -ge 2 ] || usage; LANESF=$2; shift 2 ;;
  --since) [ "$#" -ge 2 ] || usage; SINCE=$2; shift 2 ;;
  --row-file) [ "$#" -ge 2 ] || usage; ROWFILE=$2; shift 2 ;;
  -h|--help) usage ;;
  --) shift; break ;;
  -*) usage ;;
  *) break ;;
esac; done

MARK='fixed: ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40} [0-9]{4}-[0-9]{2}-[0-9]{2}'
DUE='; due: [0-9]{4}-[0-9]{2}-[0-9]{2} [A-Za-z][A-Za-z0-9._-]*( \([^;|()]+\))?(; | \|$)'      # the due mark, as --dated writes it
# a row's last closed or reopened mark in its FIX cell, "closed" or "reopened" (empty: neither). The Fix cell only: a
# "; closed: …" in the What cell is the filer's text, never a mark (reader's row on #709)
last_state() { printf '%s\n' "$1" | awk "$AWK_LIB"'{ print fix_raw($0) }' | awk -F'; ' '{ for (i = 2; i <= NF; i++)
  if ($i ~ /^(closed|reopened): .+ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) s = substr($i, 1, index($i, ":") - 1) } END { print s }'; }
# what --reopen may do with a row, read as --by-lane reads it (is_open on the Fix cell): "closed" when what follows its
# last reopened mark closes it (a closed mark, a shipped "fixed:", "merged", "done"), else "reopened" when it carries a
# reopened mark, else "never" (reader's row on #709: a shipped row whose problem came back is reopened too)
reopen_state() { printf '%s\n' "$1" | awk "$AWK_LIB"'{ f = fix_raw($0)
  if (!is_open(f)) print "closed"; else if (f ~ /(^|; )reopened: .+ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9](; |$)/) print "reopened"; else print "never" }'; }
[ -z "$SINCE" ] || [ "$MODE" = count ] || usage
[ "$DRSET" -eq 0 ] || [ "$MODE" = dated ] || { echo "friction-row: --reason goes only with --dated" >&2; usage; }
[ "$BYLANE" = 0 ] || [ "$MODE" = count ] || usage
[ -z "$OUT" ] || [ "$BYLANE" = 1 ] || usage
[ "$BYLANE" = 0 ] || [ -z "$SINCE" ] || usage
[ -z "$LANESF" ] || [ "$MODE" = migrate ] || usage
# the command of a blocked call: one of --cmd, --cmd-file, --cmd-lost, and only for a new row from three arguments
[ "$CMDN" -le 1 ] || die 22 "give ONE of --cmd, --cmd-file and --cmd-lost"
[ "$CMDN" -eq 0 ] || { [ "$MODE" = row ] && [ -z "$ROWFILE" ]; } \
  || die 22 "--cmd, --cmd-file and --cmd-lost go with a new row from three arguments (a row file writes its own cmd: field)"
if [ "$CMDSRC" = lost ]; then
  case "$CMDLOST" in
    *$'\n'*|*$'\r'*) die 22 "the --cmd-lost reason holds a line break: one row is one line" ;;
    *'|'*) die 22 "the --cmd-lost reason holds a '|' (it would split the cell)" ;;
    *';'*) die 22 "the --cmd-lost reason holds a ';' (it could forge a mark)" ;;
  esac
  CMDLOST="${CMDLOST#"${CMDLOST%%[![:space:]]*}"}"; CMDLOST="${CMDLOST%"${CMDLOST##*[![:space:]]}"}"
  [ -n "$CMDLOST" ] || die 22 "an empty --cmd-lost reason: say why the command was not kept"
  [ "${#CMDLOST}" -le 200 ] || die 22 "the --cmd-lost reason is over 200 characters: say it shorter"
fi
# --lane-names-ok (Flow 96f3a497): only with a new row from three arguments; its reason is one short plain phrase
if [ "$LNOK_SET" = 1 ]; then
  { [ "$MODE" = row ] && [ -z "$ROWFILE" ]; } || die 22 "--lane-names-ok goes with a new row from three arguments (its reason is written on that row)"
  case "$LNOK" in
    *$'\n'*|*$'\r'*) die 22 "the --lane-names-ok reason holds a line break: one row is one line" ;;
    *'|'*) die 22 "the --lane-names-ok reason holds a '|' (it would split the cell)" ;;
    *';'*) die 22 "the --lane-names-ok reason holds a ';' (it could forge a mark)" ;;
  esac
  LNOK="${LNOK#"${LNOK%%[![:space:]]*}"}"; LNOK="${LNOK%"${LNOK##*[![:space:]]}"}"
  [ -n "$LNOK" ] || die 22 "an empty --lane-names-ok reason: say why this row may name a lane, host or account"
  [ "${#LNOK}" -le 200 ] || die 22 "the --lane-names-ok reason is over 200 characters: say it shorter"
fi
case "$MODE" in
  migrate)
    [ "$#" -eq 0 ] && [ -z "$ROWFILE" ] && [ -n "$LANESF" ] || usage
    [ -f "$LANESF" ] && [ ! -L "$LANESF" ] || die 22 "lanes file $LANESF is not a regular file"
    BADL=$(grep -v '^[[:space:]]*$' -- "$LANESF" | grep -vnE "$LANE_RE" | sed -n 1p || true)
    [ -z "$BADL" ] || die 22 "lanes file line ${BADL%%:*} is not a lane name (lower case, digits, '-'; 40 at most)"
    grep -qE "$LANE_RE" -- "$LANESF" || die 22 "lanes file $LANESF names no lane" ;;
  count)
    [ "$#" -eq 0 ] && [ -z "$ROWFILE" ] || usage
    [ -z "$SINCE" ] || [[ "$SINCE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die 22 "--since takes YYYY-MM-DD" ;;
  shipped|dated|closed|reopen)
    [ "$#" -eq 0 ] && [ -z "$ROWFILE" ] || usage
    [ "$MODE" != shipped ] || [[ "$SFIX" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40}$ ]] || die 22 "the fix is a commit sha (7-40 hex) or owner/repo@sha"
    [ -n "$SROW" ] || die 22 "an empty row key: give the commit that added the row, or words found in that one row"
    case "$SROW" in *$'\n'*|*$'\r'*) die 22 "a row key holds a line break" ;; esac
    SDATE="${DREAMTEAM_FRICTION_NOW:-$(date +'%Y-%m-%d')}"; SDATE=${SDATE:0:10}
    [[ "$SDATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die 22 "the date is not YYYY-MM-DD"
    if [ "$MODE" = dated ]; then
      # a real calendar day: GNU date must give the same day back (2026-02-30 and month 13 do not); UTC, so no zone's
      # skipped midnight can refuse a real day
      [[ "$DDATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [ "$(TZ=UTC date -d "$DDATE" +%Y-%m-%d 2>/dev/null)" = "$DDATE" ] \
        || die 22 "the due date is not a real calendar date (YYYY-MM-DD)"
      [[ "$DOWNER" =~ ^[A-Za-z][A-Za-z0-9._-]{0,39}$ ]] \
        || die 22 "the owner is a lane name: a letter, then letters, digits, '.', '_' or '-', 40 at most"
      MTEXT="due: $DDATE $DOWNER"
      if [ "$DRSET" -eq 1 ]; then
        case "$DREASON" in
          *$'\n'*|*$'\r'*) die 22 "the --reason holds a line break: one row is one line" ;;
          *'|'*) die 22 "the --reason holds a '|' (it would split the cell)" ;;
          *';'*) die 22 "the --reason holds a ';' (it would end the mark and could forge another)" ;;
          *'('*|*')'*) die 22 "the --reason holds a '(' or ')' (the parentheses end the reason)" ;;
        esac
        DREASON="${DREASON#"${DREASON%%[![:space:]]*}"}"; DREASON="${DREASON%"${DREASON##*[![:space:]]}"}"
        [ -n "$DREASON" ] || die 22 "an empty reason: say why the row is re-dated"
        [ "${#DREASON}" -le 200 ] || die 22 "the --reason is over 200 characters: say it shorter"
        MTEXT="$MTEXT ($DREASON)"
      fi
    elif [ "$MODE" = closed ] || [ "$MODE" = reopen ]; then
      case "$CREASON" in
        *$'\n'*|*$'\r'*) die 22 "the reason holds a line break: one row is one line" ;;
        *'|'*) die 22 "the reason holds a '|' (it would split the cell)" ;;
        *';'*) die 22 "the reason holds a ';' (it would end the mark and could forge another)" ;;
      esac
      CREASON="${CREASON#"${CREASON%%[![:space:]]*}"}"; CREASON="${CREASON%"${CREASON##*[![:space:]]}"}"
      [ -n "$CREASON" ] || die 22 "an empty reason: say why the row is closed (or reopened)"
      [ "${#CREASON}" -le 200 ] || die 22 "the reason is over 200 characters: say it shorter"
      MTEXT="closed: $CREASON $SDATE"; [ "$MODE" = closed ] || MTEXT="reopened: $CREASON $SDATE"
    fi ;;
esac

command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || die 3 "needs gh, jq and git on PATH"
GHP="$(cd "$(dirname "$0")" && pwd)/gh-paced.sh"
[ -x "$GHP" ] || die 3 "needs gh-paced.sh beside this script (every GitHub write here is paced): nothing sent"
W=$(mktemp -d "${XDG_RUNTIME_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}}/friction-row.XXXXXX") || die 3 "no scratch directory"
trap 'rm -rf -- "${W:?}"' EXIT

http_status() {  # the HTTP status gh reported, and nothing else of its text
  local s; s=$(grep -m1 -oE 'HTTP [0-9]{3}' "$W/err" 2>/dev/null); s=${s%%$'\n'*}   # -m1: no head to break the pipe
  printf '%s' "${s:-no HTTP status}"
}
WHO_RE='^[a-z0-9][a-z0-9-]{0,31}$'
filer() {  # the filer, for the commit message AND the Lane cell (one rule, so they cannot drift apart):
  # DREAMTEAM_FRICTION_WHO, else ASK_WHO, as it is; neither set: fleet. 1 when the name set is not a lane name. Never
  # the tmux session or the hostname: this repository, its ledger and its git log are public
  local w="${DREAMTEAM_FRICTION_WHO:-${ASK_WHO:-}}"
  [ -n "$w" ] || { printf 'fleet'; return 0; }
  [[ "$w" =~ $WHO_RE ]] || return 1
  printf '%s' "$w"
}
FILER=fleet
if [ "$MODE" != count ]; then   # every mode that writes names its filer; a bad name stops it before any call
  FILER=$(filer) || die 22 "the filer's name (DREAMTEAM_FRICTION_WHO, else ASK_WHO) is not a lane name (^[a-z0-9][a-z0-9-]{0,31}\$): set it to the lane, or unset both for fleet; nothing sent"
fi
# awk pieces shared by the lane modes (POSIX awk: no {n} intervals, no gensub)
AWK_LIB='
BEGIN { CTL = "["; for (_ci = 1; _ci < 32; _ci++) CTL = CTL sprintf("%c", _ci); CTL = CTL sprintf("%c", 127) "]" }
function has_ctl(t) { return t ~ CTL }   # a C0 byte (a CR, a tab) or DEL
# L as a cell before the last one, placed at the parsed cell boundary (UPOS, as GitHub splits): never by " | " text, so
# an empty Fix cell ("| d | t | w | |") keeps What happened where it is (xreview r5 on PR 544)
function put_lane(r, L,   n) { n = ucells(r); if (n < 2 || substr(r, length(r) - 1) != " |") return ""
  return substr(r, 1, UPOS[n]) " " L " |" substr(r, UPOS[n] + 1) }
# the marks split a row at its last cell by the same boundaries: fix_pre is the row up to and with the | before Fix,
# fix_raw the Fix cell (its one leading blank and its trailing blanks off; "" for an empty cell)
function fix_pre(r,   n) { n = ucells(r); return substr(r, 1, UPOS[n]) }
function fix_raw(r,   n, x) { n = ucells(r); x = substr(r, UPOS[n] + 1, UPOS[n + 1] - UPOS[n] - 1); sub(/^ /, "", x); sub(/[ \t]+$/, "", x); return x }
function lname(x) { x = tolower(x); gsub(/[._]/, "-", x)
  return (x ~ /^[a-z0-9][a-z0-9-]*$/ && length(x) <= 40) ? x : "" }
function due_owner(fix,   rest, o, i, w) { o = ""; rest = fix                 # the last "; due: <date> <owner>" mark
  while ((i = index(rest, "; due: ")) > 0) { rest = substr(rest, i + 7)
    if (rest ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [A-Za-z][A-Za-z0-9._-]*( \([^;|()]+\))?(;|$)/) {
      w = substr(rest, 12); sub(/[ ;].*/, "", w); if (lname(w) != "") o = lname(w) } }
  return o }
# the ONE bucket of a row, by the marks this script writes in its Fix cell (MARK, CLOSED and DUE below, without the {n}
# intervals), first match: shipped, closed, dated, else unmarked. Free text ("fixed in PR 12") is no mark
function has_fixed(fix,   rest, i, w) { rest = fix
  while ((i = index(rest, "fixed: ")) > 0) { rest = substr(rest, i + 7); w = rest
    sub(/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+@/, "", w)
    if (w ~ /^[0-9a-f]+ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) { i = index(w, " ") - 1; if (i >= 7 && i <= 40) return 1 } }
  return 0 }
function bucket(fix) { fix = live(fix)
  if (has_fixed(fix)) return "shipped"
  if (fix ~ /; closed: [^;|]+ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9](; |$)/) return "closed"
  if (fix ~ /; due: [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [A-Za-z][A-Za-z0-9._-]*( \([^;|()]+\))?(; |$)/) return "dated"
  return "unmarked" }
# a "reopened:" mark sets aside all before it (and its own reason): only what follows can close, date or ship the row
# again; is_open and bucket both read the row through this, so a reopened row is never open and shipped at once
function live(fix,   p, n, i, from, rest) { n = split(fix, p, "; "); from = 1
  for (i = 2; i <= n; i++) if (p[i] ~ /^reopened: .+ [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) from = i + 1
  if (from == 1) return fix
  rest = "open"; for (i = from; i <= n; i++) rest = rest "; " p[i]
  return rest }
function is_open(fix) { return tolower(live(fix)) !~ /(^|[^a-z0-9_])(closed|shipped|fixed|merged|done)([^a-z0-9_]|$)/ }
function ledger_hdr(t) { return t ~ /^\| *Date *\| *Tool *\| *What happened *\|( *Lane *\|)? *Fix *\|$/ }
function ledger_sep(t) { return t ~ /^\|( *:?-+:? *\|)+$/ }
# lenient shapes, used ONLY to refuse (xreview r4 on PR 544): leading blanks gone, tabs as blanks, any case; the
# canonical ledger (ledger_hdr, ledger_sep, lp_rowcheck) stays strict
function lstrip(t) { gsub(/\t/, " ", t); sub(/^ +/, "", t); return t }
function hdr_like(t) { return tolower(lstrip(t)) ~ /^\| *date *\|/ }
function dated(t) { return t ~ /^\| *[0-9][0-9][0-9][0-9]-/ }
function dated_like(t) { return lstrip(t) ~ /^\| *[0-9][0-9][0-9][0-9]-/ }
# a code fence line (up to 3 blanks, then 3 or more backticks or tildes): its length, else 0; FCH its char, FREST the rest
function fence_run(t,   i, c, n) { i = 1; while (i <= 3 && substr(t, i, 1) == " ") i++
  c = substr(t, i, 1); if (c != "`" && c != "~") return 0
  n = 0; while (substr(t, i + n, 1) == c) n++
  if (n < 3) return 0
  FCH = c; FREST = substr(t, i + n); if (c == "`" && index(FREST, "`")) return 0
  return n }
function rtrim(x) { sub(/[ \t]+$/, "", x); return x }
function short(x) { return (length(x) > 80) ? substr(x, 1, 80) "..." : x }
# cells as GitHub splits them: EVERY unescaped | is a break, inside a code span too; only \| is literal. Sets UMIX when
# a break has no space on its inner side(s); returns breaks - 1 (a row not ending in " |" is refused as compact first)
function ucells(t,   i, n, c, L) { n = 0; UMIX = 0; L = length(t)
  for (i = 1; i <= L; i++) { c = substr(t, i, 1)
    if (c == "\\") { i++; continue }
    if (c != "|") continue
    n++; UPOS[n] = i
    if (i > 1 && substr(t, i - 1, 1) != " ") UMIX = 1
    if (i < L && substr(t, i + 1, 1) != " ") UMIX = 1 }
  return n - 1 }
function ucell(t, k,   x) { x = substr(t, UPOS[k] + 1, UPOS[k + 1] - UPOS[k] - 1); gsub(/^[ \t]+|[ \t]+$/, "", x); return x }  # after ucells(t)
# "" when t (trimmed) is a ledger row for a table without (has 0: four cells) or with a Lane cell (has 1: five, or four
# from an old copy of this script), else why it is not: no control byte, dated, spaced (| a | b |), the cell count GitHub
# sees, no mixed spacing
function lp_rowcheck(t, has,   c) {
  if (has_ctl(t)) return "a control character in the row (a CR, a tab inside a cell, another C0 byte or DEL): one row is one plain line"
  if (index(t, "<!--")) return "an HTML comment opener (<!--) in the row: every later run would refuse the ledger on it (write &lt;!-- for the text)"
  if (!dated(t)) return "a table row with no date inside the ledger (an undated row, or an adjacent second table)"
  if (t !~ /^\| / || substr(t, length(t) - 1) != " |") return "compact delimiters (|cell|): write the row with \" | \" between cells"
  c = ucells(t)
  if (c != 4 && !(has && c == 5)) return c " cells where the ledger has " (has ? "4 or 5" : 4) " (an unescaped | inside a cell: GitHub splits there, inside a code span too; write \\| for a literal pipe; or a damaged row)"
  if (UMIX) return "a | without a space on each side (mixed delimiters): write \" | \" between cells and \\| inside one"
  return "" }
# THE LEDGER PARSER (xreview r3 on PR 544): ONE reading of the ledger for row mode, the migration and --by-lane. Call
# lp(rtrim($0)) on every line of the WHOLE file, then lp_end(). The ledger is exactly one header line (Date, Tool, What
# happened, [Lane,] Fix), a separator with as many cells as the header, then its rows and blank lines up to the first line
# that is neither. Anywhere else: a second ledger header (even empty, even after prose) or a dated row is a structural
# problem, and so is a separator, a header or an undated line inside the table (an adjacent table): AMBIGUITY. A dated
# row inside the table that is not a ledger row (lp_rowcheck: compact, mixed spacing, the wrong cell count) is a ROW
# problem, a MISFIT. Nothing is swallowed. Ambiguity is found leniently (an indented, lower-case or tab-spaced header or
# dated row anywhere outside the table; an indented table line under it); a fenced code block is skipped whole, so an
# example there is never the ledger. lp() returns the class of the line: pre (before the header), hdr, sep, row, bad,
# blank, post, fence. Every
# problem is collected: LP_NE problems (LP_NS of them structural, the first in LP_S1), one "line N: why" per line in
# LP_E; LP_HAS 1 for a Lane table; LP_LAST the last table line, misfits included (the separator when there is none).
function lp_bad(m) { LP_NE++; LP_E = LP_E "line " FNR ": " m "\n" }
function lp_struct(m) { LP_NS++; if (LP_S1 == "") LP_S1 = "line " FNR ": " m; lp_bad(m) }
function lp(t,   k, why) {
  # a fenced code block: nothing inside counts (an example ledger is not the ledger; a header there is ignored); it
  # closes on a fence of the same char, at least as long, with nothing after it
  if (LP_FN) { k = fence_run(t); if (k >= LP_FN && FCH == LP_FC && FREST == "") LP_FN = 0; return "fence" }
  k = fence_run(t)
  if (k) { LP_FN = k; LP_FC = FCH
    if (LP_ST == 1) { LP_ST = 2; LP_LAST = FNR; lp_struct("no separator line under the ledger header") }
    else if (LP_ST == 2) LP_ST = 3
    return "fence" }
  # an HTML comment before or inside the table: what it hides cannot be read safely, so it refuses (xreview r5); after
  # the table its lines are read like any other (a ledger-shaped one there refuses as a second header)
  # a raw HTML line (< then a letter or /, up to 3 blanks first) before or inside the table: GitHub may render what
  # follows inside <pre>, <script>, <style>, <textarea> or another HTML block, not as a table; refused, never modelled
  # (xreview r6)
  if (LP_ST < 3 && t ~ /^ ? ? ?<[A-Za-z\/]/) {
    lp_struct("a raw HTML line before or inside the ledger table: GitHub may not render what follows as a table")
    if (LP_ST == 0) return "pre"
    if (LP_ST == 1) { LP_ST = 2; LP_LAST = FNR }
    return "bad" }
  if (LP_ST < 3 && index(t, "<!--")) {
    lp_struct("an HTML comment before or inside the ledger table: what it hides cannot be read safely")
    if (LP_ST == 0) return "pre"
    if (LP_ST == 1) { LP_ST = 2; LP_LAST = FNR }
    return "bad" }
  if (LP_ST == 0) {
    if (ledger_hdr(t)) { LP_ST = 1; LP_HAS = (t ~ /\| *Lane *\|/) ? 1 : 0; return "hdr" }
    if (hdr_like(t)) lp_struct("a ledger header this script does not know (" short(t) "): it must be Date, Tool, What happened, [Lane,] Fix")
    else if (dated_like(t)) lp_struct("a dated row before the ledger header: which table it belongs to is ambiguous")
    return "pre" }
  if (LP_ST == 1) { LP_ST = 2; LP_LAST = FNR
    if (!ledger_sep(t)) { lp_struct("no separator line under the ledger header"); return "bad" }
    k = gsub(/\|/, "|", t) - 1
    if (k != (LP_HAS ? 5 : 4)) { lp_struct("the separator under the ledger header has " k " cells, the header " (LP_HAS ? 5 : 4)); return "bad" }
    return "sep" }
  if (LP_ST == 2) {
    if (t == "") return "blank"
    if (lstrip(t) !~ /^\|/) LP_ST = 3
    else if (t !~ /^\|/) { lp_struct("an indented table line right under the ledger table (part of it, or a second table?)"); return "bad" }
    else {
      if (hdr_like(t)) { lp_struct("a second ledger header"); return "bad" }
      if (ledger_sep(t)) { lp_struct("a separator line inside the ledger table (an adjacent second table?)"); return "bad" }
      if (!dated(t)) { lp_struct("a table line with no date inside the ledger (an adjacent second table, or an undated row)"); return "bad" }
      why = lp_rowcheck(t, LP_HAS); if (why != "") { lp_bad(why); LP_LAST = FNR; return "bad" }
      LP_LAST = FNR; return "row" } }
  if (hdr_like(t)) lp_struct("a second ledger header (after the ledger table ended)")
  else if (dated_like(t)) lp_struct("a dated row after the ledger table ended: which table it belongs to is ambiguous")
  return "post" }
function lp_end() { if (LP_ST < 2) { LP_NS++; LP_NE++; LP_S1 = LP_S1 "no ledger header (| Date | Tool | What happened | Fix |) and separator found"
  LP_E = LP_E "no ledger header (| Date | Tool | What happened | Fix |) and separator found\n" } }
'
# the parser over main's file ($W/cur): LP_HAS, LP_LAST, LP_NE, LP_NS set here; every problem, one per line, in
# $W/lp.err; each table line's number and class (row: a ledger row; bad: a line that does not fit) in $W/lp.cls
ledger_parse() {
  local out
  out=$(awk -v CLS="$W/lp.cls" "$AWK_LIB"'BEGIN { printf "" > CLS } { k = lp(rtrim($0)); if (k == "row" || k == "bad") print FNR "\t" k > CLS } END { lp_end(); printf "%s", LP_E > "/dev/stderr"; print (LP_HAS + 0) " " (LP_LAST + 0) " " (LP_NE + 0) " " (LP_NS + 0) }' "$W/cur" 2> "$W/lp.err") \
    || die 3 "the ledger parser failed"
  read -r LP_HAS LP_LAST LP_NE LP_NS <<< "$out"
}
cell() {  # one table cell: no newline, pipes escaped, trimmed
  local s=$1
  case "$s" in *$'\n'*|*$'\r'*) die 22 "a cell holds a line break: one row is one line" ;; esac
  # every | that is not already escaped (an ODD run of backslashes before it) gets one more: a\|b stays, a|b and
  # a\\|b (an even run: the pipe is a cell break on GitHub) become a\|b and a\\\|b
  s=$(printf '%s' "$s" | awk '{ o = ""; b = 0; n = length($0)
      for (i = 1; i <= n; i++) { c = substr($0, i, 1); if (c == "|" && b % 2 == 0) o = o "\\"; o = o c; if (c == "\\") b++; else b = 0 }
      printf "%s", o }')
  s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"
  [ -n "$s" ] || die 22 "an empty cell: give the tool, what happened and the fix (or 'open')"
  printf '%s' "$s"
}

FCLIB="$(cd "$(dirname "$0")" && pwd)/lib/friction_cmd.py"
CMDFIELD='(^|[[:space:];(])cmd: [^[:space:]]'   # a cmd: field with something after it
guard_tool() {  # $1 a tool cell: does it name a guard or a hook? (any case)
  local t; t=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  [[ "$t" =~ guard|hook ]]
}
has_cmd() { [[ "$1" =~ $CMDFIELD ]]; }

no_ctl() {  # $1 a file of what is written: no CR, no tab inside a cell, no other C0 byte or DEL (one row, one plain line)
  if LC_ALL=C grep -q '[[:cntrl:]]' "$1"; then die 22 "a row holds a control character (a CR, a tab inside a cell, or another C0 byte): one row is one plain line"; fi
}
public_check() {  # $1 a file of what is written: this repository is public, no private network address, no e-mail address
  # "private address" = an RFC 1918 or loopback IPv4 address (10/8, 172.16/12, 192.168/16, 127/8); not a street address
  if grep -qE '(^|[^0-9.])(10\.[0-9]{1,3}|127\.[0-9]{1,3}|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}([^0-9]|$)' "$1"; then
    die 22 "a row holds a private network address: this repository is public, name the host instead"
  fi
  if grep -qE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$1"; then
    die 22 "a row holds an e-mail address: this repository is public, leave it out"
  fi
  # A mail message id: a mail.google.com link, or 16 hex digits on a line that talks about mail (2026-12-20: a row named
  # one, with the outside person who wrote it).
  if grep -qiE 'mail\.google\.com' "$1" \
     || grep -iE 'mail|thread|message|inbox' "$1" | grep -qE '(^|[^0-9A-Fa-f])[0-9a-f]{16}([^0-9A-Fa-f]|$)'; then
    die 22 "a row holds a mail message id: this repository is public, say 'in the mail record' instead"
  fi
  # Names of people (and the other personal-data shapes) through the personal-data pass, in block mode against this
  # host's contacts set. A hit refuses the row; its output names the class and a hash, never the value. A host where the
  # pass or its contacts set is missing gets a note and the row goes on (warn first, block where the pass is set up).
  local pd="${DREAMTEAM_FRICTION_PD_SCAN:-$HOME/.claude/scripts/pd-scan}" r
  if [ -x "$pd" ]; then
    "$pd" --mode block "$1" > "$W/pd.out" 2>&1; r=$?
    case "$r" in
      0) ;;
      1) sed -n '/^PD /p' "$W/pd.out" | sed "s#$W/##" >&2
         die 22 "a row holds personal data (a person's name, phone, street or mail id): this repository is public, leave it out" ;;
      *) echo "friction-row: note: the personal-data pass could not run here (exit $r); names not checked" >&2 ;;
    esac
  else
    echo "friction-row: note: no personal-data pass on this host; names not checked" >&2
  fi
}

scanner_hosts() {  # the hosts that have a scanner, from a PRIVATE file (this repository is public: it names no host)
  local f="${DREAMTEAM_SCANNER_HOSTS_FILE:-$HOME/.config/dreamteam/scanner-hosts}" h
  [ -f "$f" ] && [ -r "$f" ] || return 0
  h=$(grep -E '^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$' -- "$f" | head -n 12 | tr '\n' ' ')
  [ -z "$h" ] || printf ' (hosts that have one: %s)' "${h% }"
}
gl_scan() {  # $1 a file, $2 what it is: gitleaks over it when the private deny-list is not here. 1 = no gitleaks
  local g="${DREAMTEAM_FRICTION_GITLEAKS-$(command -v gitleaks 2>/dev/null)}" grc
  [ -n "$g" ] && [ -x "$g" ] || return 1
  rm -rf -- "$W/gscan"; mkdir "$W/gscan" && cp -- "$1" "$W/gscan/text.txt" || die 3 "scratch copy failed"
  "$g" dir --no-banner --log-level error --redact --ignore-gitleaks-allow --exit-code 42 -i "$W/gscan" "$W/gscan/text.txt" >/dev/null 2>&1; grc=$?
  [ "$grc" -ne 42 ] || die 22 "gitleaks flags ${2:-the row}: a secret is in it; take it out: nothing sent"
  [ "$grc" -eq 0 ] || die 3 "gitleaks could not scan ${2:-the row} (exit $grc): nothing sent"
  return 0
}
scrub_check() {  # $1 a file of what is written, $2 what it is (for the refusal), $3 "strict": a deny-list hit refuses even
  # with --lane-names-ok (the commit message). The Lane cell is left out (it names the filer by design). The PRIVATE
  # deny-list (lane, host and account names) through scrub-check --require-deny (Flow 96f3a497); its output names the
  # rule and never the value. A scanner that is missing or fails REFUSES (smol's review of #798, Sen 12-27 16:10):
  #   exit 0 clean · exit 1 with a finding line (": [rule]") a finding · exit 2 saying the private deny-list is NOT FOUND:
  #   gitleaks scans it instead (secrets only: the note says names were NOT checked), and without gitleaks it is 3 · no
  #   scrub-check on the host: the same · a list that is there but broken (no entries, a bad regex), any other exit, or
  #   exit 1 with no finding line (a traceback): 3, never a gitleaks fallback (Sen 12-27 16:20). Nothing is sent then.
  # The scan reads the text as written plus, when it holds any, a copy with its \xNN escapes as spaces: the command
  # encoder writes a control byte as \xNN, and its last letter glued to a name would hide it from a \b<name>\b rule.
  # the scanner: ~/Projects/fax-console (where it is edited), else a lane-host clone at ~/srv/wt/fax-console (Flow 0a43ba3f)
  local sc="${DREAMTEAM_FRICTION_SCRUB:-}" r rules dl
  if [ -z "$sc" ]; then
    sc=$HOME/Projects/fax-console/scripts/scrub-check.sh
    [ -f "$sc" ] || [ ! -f "$HOME/srv/wt/fax-console/scripts/scrub-check.sh" ] || sc=$HOME/srv/wt/fax-console/scripts/scrub-check.sh
  fi
  # \xNN, a typed escape (\n, \t, \e, \033) and a colour sequence after it ([1m, [01;32m), and a URL's %NN all become a
  # space (the reviewer's round 2 on #798): the last letter or digit of any of them glued to a name hides it from \b
  sed -E 's/\\(x[0-9A-Fa-f]{2}|0?[0-7]{1,3}|[a-zA-Z])(\[[0-9;?]*[A-Za-z])?/ /g; s/%[0-9A-Fa-f]{2}/ /g' -- "$1" > "$W/scan.dex" || die 3 "scratch copy failed"
  if cmp -s -- "$1" "$W/scan.dex"; then cp -- "$1" "$W/scan.in"; else cat -- "$1" "$W/scan.dex" > "$W/scan.in"; fi || die 3 "scratch copy failed"
  if [ ! -f "$sc" ]; then
    gl_scan "$W/scan.in" "${2:-}" || die 3 "no scanner on this host for ${2:-the row}: neither the private scrub-check nor gitleaks; file it from a host that has one$(scanner_hosts): nothing sent"
    echo "friction-row: note: no scrub-check on this host: gitleaks alone scanned ${2:-the row} (secrets only): lane and host names were NOT checked" >&2
    return 0
  fi
  bash "$sc" --message "$W/scan.in" --require-deny > "$W/scrub.out" 2>&1; r=$?
  case "$r" in
    0) ;;
    1) grep -qE ': \[[A-Za-z0-9#_.-]+\]$' "$W/scrub.out" || die 3 "scrub-check failed on ${2:-the row} (exit 1 with no finding line: a scanner error): nothing sent"
       rules=$(grep -oE '\[[A-Za-z0-9#_-]+\]' "$W/scrub.out" | sort -u | tr '\n' ' ')
       if ! grep -q '\[deny-list#' "$W/scrub.out"; then
         echo "friction-row: note: scrub-check: ${rules}(generic rules only, not refused)" >&2
       elif [ "$LNOK_SET" = 1 ] && [ "${3:-}" != strict ]; then
         echo "friction-row: note: scrub-check: ${rules}written as --lane-names-ok says" >&2
       else
         die 22 "scrub-check flags ${2:-the row}: ${rules}(the private deny-list: a lane, host or account name). This repository is public: name the role instead${3:+ (--lane-names-ok covers the row, never this)}, or give --lane-names-ok '<reason>' (the reason is written on the row): nothing sent"
       fi ;;
    2) grep -qE 'private deny-list not found' "$W/scrub.out" \
         || die 3 "scrub-check refused on ${2:-the row} (exit 2: a deny-list that is there but broken, or a scanner error; never a gitleaks fallback): nothing sent"
       # "not found" from a scanner that tests isfile: a dangling link or a directory there is a broken list, not an absent one
       dl="${FAX_CONSOLE_SCRUB_DENY:-$HOME/.config/fax-console/scrub-deny.txt}"
       if [ -e "$dl" ] || [ -L "$dl" ]; then die 3 "the private deny-list is there but is not a readable file (a dangling link or a directory): nothing sent"; fi
       gl_scan "$W/scan.in" "${2:-}" || die 3 "no private deny-list here and no gitleaks on PATH to scan ${2:-the row}; file it from a host that has one$(scanner_hosts): nothing sent"
       echo "friction-row: note: no private deny-list here: gitleaks alone scanned ${2:-the row} (secrets only): lane and host names were NOT checked" >&2 ;;
    *) die 3 "scrub-check could not run on ${2:-the row} (exit $r): nothing sent" ;;
  esac
}

if [ "$MODE" = dated ] || [ "$MODE" = closed ] || [ "$MODE" = reopen ]; then printf '%s\n' "$MTEXT" > "$W/mark"; public_check "$W/mark"
  [ "$MODE" = dated ] || scrub_check "$W/mark"   # a --dated mark holds its owner, a lane name by design: not scanned; a closed or reopened reason is scanned
  # its --reason is free text, though: scanned alone (the owner left out), as a --closed reason is (#701)
  if [ "$MODE" = dated ] && [ -n "$DREASON" ]; then printf '%s\n' "$DREASON" > "$W/reason"; scrub_check "$W/reason" "the --reason"; fi
elif [ "$MODE" != row ]; then :
elif [ -n "$ROWFILE" ]; then
  [ "$#" -eq 0 ] || usage
  [ -f "$ROWFILE" ] && [ ! -L "$ROWFILE" ] || die 22 "row file $ROWFILE is not a regular file"
  # each row normalised once (trailing blanks and tabs gone), so the checks, the incident key and what is written agree
  { grep -v '^[[:space:]]*$' -- "$ROWFILE" || true; } | awk '{ sub(/[ \t]+$/, ""); print }' > "$W/rows"
  LABEL="from a row file"
else
  [ "$#" -eq 3 ] || usage
  NOW="${DREAMTEAM_FRICTION_NOW:-$(date +'%Y-%m-%d %H:%M %Z')}"
  # each cell on its own line: a refusal inside $( ) ends only that subshell, so its status is checked here
  c1=$(cell "$1") || exit 22; c2=$(cell "$2") || exit 22; c3=$(cell "$3") || exit 22
  case "$NOW" in *$'\n'*|*'|'*|'') die 22 "the stamp is not one plain line" ;; esac
  if [ "$CMDSRC" = text ] || [ "$CMDSRC" = file ]; then
    command -v python3 >/dev/null 2>&1 && [ -f "$FCLIB" ] || die 3 "--cmd needs python3 and lib/friction_cmd.py beside this script: nothing sent"
    enc=$(python3 -I -B "$FCLIB" "$CMDSRC" "$CMDARG"); erc=$?
    [ "$erc" -ne 22 ] || exit 22
    [ "$erc" -eq 0 ] && [ -n "$enc" ] || die 3 "the command encoder failed (exit $erc): nothing sent"
    case "$enc" in *$'\n'*|*$'\r'*) die 3 "the command encoder gave more than one line: nothing sent" ;; esac
    c2="$c2; cmd: $enc"
  elif [ "$CMDSRC" = lost ]; then
    c2="$c2; cmd: lost ($CMDLOST)"
  elif guard_tool "$c1"; then
    die 22 "the tool '$c1' names a guard or hook: its row must carry the exact command it blocked (rule: a guard's row keeps its command, or it cannot be reproduced). Give --cmd '<command>', or --cmd-file <file|-> for several lines or a heredoc, or --cmd-lost '<reason>' when the command truly was not kept (the gap is written on the row)"
  fi
  [ "$LNOK_SET" = 0 ] || c2="$c2; lane names ok: $LNOK"
  printf '| %s | %s | %s | %s |\n' "$NOW" "$c1" "$c2" "$c3" > "$W/rows"
  LABEL=$(printf '%s' "$c1" | tr -d '`' | cut -c1-60)
  [ "$LNOK_SET" = 0 ] || LABEL="names allowed on the row"   # the reason covers the row, never the commit message
fi
if [ "$MODE" = row ]; then
N=$(grep -c '' "$W/rows"); [ "$N" -gt 0 ] || die 22 "no row to append"
no_ctl "$W/rows"
# every line a ledger row by the parser's own rule (lp_rowcheck: dated, spaced, four cells as GitHub counts them, no
# mixed spacing), so the migration accepts what row mode writes; and, after the Lane cell, five
BAD=$(awk "$AWK_LIB"'{ why = lp_rowcheck(rtrim($0), 0)
    if (why != "") { print "line " NR ": " why; exit } }' "$W/rows")
[ -z "$BAD" ] || die 22 "not a ledger row (| date | tool | what happened | fix |): $BAD"
# the rows as they go into a Lane table, built BEFORE the checks so they see the whole row
awk -v L="$FILER" "$AWK_LIB"'{ x = put_lane(rtrim($0), L); if (x == "" || lp_rowcheck(x, 1) != "" || ucells(x) != 5) exit 1; print x }' "$W/rows" > "$W/rows5" \
  || die 22 "a row the Lane cell cannot be put in: not a whole table row"
public_check "$W/rows5"
scrub_check "$W/rows"   # the rows as given, before the Lane cell went in
# a guard's or hook's row in a row file carries its own cmd: field (the three-argument form checked this above)
if [ -n "$ROWFILE" ]; then
  i=0
  while IFS= read -r r; do
    i=$((i + 1)); t=$(printf '%s\n' "$r" | awk "$AWK_LIB"'{ ucells($0); print ucell($0, 2) }')
    if guard_tool "$t" && ! has_cmd "$r"; then
      die 22 "line $i: the tool '$(printf '%s' "$t" | cut -c1-60)' names a guard or hook: its row must carry the exact command it blocked as 'cmd: <command>' (or 'cmd: lost (<reason>)'); friction-row.sh --cmd writes it redacted"
    fi
  done < "$W/rows"
fi
# any row holding a cmd: field is scanned by gitleaks before anything is sent (this repository is public)
if grep -qE "$CMDFIELD" "$W/rows"; then
  if GL=$(command -v gitleaks 2>/dev/null); then
    mkdir "$W/scan" && cp "$W/rows5" "$W/scan/row.txt" || die 3 "scratch copy failed"
    "$GL" dir --no-banner --log-level error --redact --ignore-gitleaks-allow --exit-code 42 -i "$W/scan" "$W/scan/row.txt" >/dev/null 2>&1; glrc=$?
    [ "$glrc" -ne 42 ] || die 22 "gitleaks flags the row text: a secret is still in it after redaction; take it out (or use --cmd-lost '<reason>'): nothing sent"
    [ "$glrc" -eq 0 ] || die 3 "gitleaks could not scan the row (exit $glrc): nothing sent"
  else
    echo "friction-row: gitleaks not on PATH: the cmd: field was checked by the built-in redactor only (lib/friction_cmd.py)" >&2
  fi
fi

WHO=$FILER
# the commit message names no lane (Flow 96f3a497, Sen 12-27 08:1x): the git log of this public repository is public
# too; the Lane cell keeps the filer. The message goes through scrub-check as well (below).
if [ "$N" -eq 1 ]; then MSG="docs(friction): one row ($LABEL)"; else MSG="docs(friction): $N rows ($LABEL)"; fi
DONE="$N row(s)"
fi
[ "$MODE" = shipped ] && { MSG="docs(friction): shipped $SFIX for one row"; DONE="the shipped mark"; }
[ "$MODE" = dated ] && { MSG="docs(friction): due $DDATE for one row"; DONE="the due mark"; }
[ "$MODE" = closed ] && { MSG="docs(friction): closed one row"; DONE="the closed mark"; }
[ "$MODE" = reopen ] && { MSG="docs(friction): reopened one row"; DONE="the reopened mark"; }
[ "$MODE" = migrate ] && { MSG="docs(friction): Lane column, a lane cell before Fix on each row"; DONE="the Lane column"; }
MSG=$(printf '%s' "${MSG:-}" | tr -d '\r\n')
# scanned whole before the cut (a long --shipped fix held a name past column 200), and strictly
if [ -n "$MSG" ]; then printf '%s\n' "$MSG" > "$W/msg"; scrub_check "$W/msg" "the commit message" strict; fi
MSG=$(printf '%s' "$MSG" | cut -c1-200)

read_main() {  # main's file into $W/cur and its blob sha into $sha; any doubt is 3
  # The sha and the content are two reads: another lane's write can land between them (12-19 09:1x, 4 of 8 marks died
  # here). A mismatch reads BOTH again, three reads in all; still no match is 3 (a partial read, or main kept changing).
  local reads=0
  while :; do
    reads=$((reads + 1))
    meta=$(gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" 2>"$W/err") || die 3 "could not read $FPATH on $BRANCH of $REPO ($(http_status))"
    sha=$(printf '%s' "$meta" | jq -r 'if type == "object" then (.sha // "") else "" end' 2>/dev/null)
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die 3 "no blob sha for $FPATH on $BRANCH of $REPO"
    gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" -H 'Accept: application/vnd.github.raw' > "$W/cur" 2>"$W/err" || die 3 "could not read the content of $FPATH ($(http_status))"
    [ "$(git hash-object "$W/cur")" = "$sha" ] && break
    [ "$reads" -lt 3 ] || die 3 "the content read does not match its blob sha after $reads reads (a partial read, or main kept changing): nothing sent"
  done
  # a NUL byte anywhere: awk cannot hold one portably, so the raw bytes are counted before any parse (xreview r6)
  [ "$(tr -d '\000' < "$W/cur" | wc -c)" -eq "$(wc -c < "$W/cur")" ] || die 22 "a NUL byte in $FPATH on $BRANCH: the ledger cannot be read safely: nothing sent"
}
put_main() {  # one PUT of $W/new over blob $sha; 0 written, 1 stale (read again); anything else ends the run
  base64 -w0 "$W/new" > "$W/b64" || die 3 "encoding failed"
  jq -n --arg m "$MSG" --arg s "$sha" --arg b "$BRANCH" --rawfile c "$W/b64" '{message:$m, sha:$s, branch:$b, content:$c}' > "$W/body" || die 3 "request body failed"
  out=$("$GHP" api -X PUT "repos/$REPO/contents/$FPATH" --input "$W/body" 2>"$W/err"); prc=$?
  [ "$prc" -ne 75 ] || die 3 "the write pacer (gh-paced.sh) did not take its token: nothing sent, run it again"
  if [ "$prc" -eq 0 ]; then
    commit=$(printf '%s' "$out" | jq -r '.commit.sha // ""' 2>/dev/null)
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die 3 "the write answered without a commit sha: check $FPATH on $BRANCH before trying again"
    echo "friction-row: $DONE on $BRANCH of $REPO as ${commit:0:7} ($MSG). Bring a synced tree up with the align script; never append to the synced copy."
    return 0
  fi
  # 409 = the file changed since it was read (another lane's row): read again and write again; anything else is final
  if grep -qE 'HTTP 409|does not match|is at [0-9a-f]{40} but expected' "$W/err" && [ "$try" -lt 3 ]; then return 1; fi
  if grep -qE 'HTTP 409|does not match|is at [0-9a-f]{40} but expected' "$W/err"; then die 5 "$FPATH kept changing on $BRANCH ($try tries): nothing sent, run it again"; fi
  die 3 "the write was refused ($(http_status))"
}

if [ "$MODE" = count ] && [ "$BYLANE" = 1 ]; then
  read_main
  # the rows as the one parser reads them (trimmed of trailing blanks and tabs first); a structural problem counts
  # nothing (3, the last --out file left as it was); a dated row the parser refuses is counted as unparsed, in no lane
  awk "$AWK_LIB"'
    { t = rtrim($0); k = lp(t)
      if (k == "bad" && dated(t)) { un++; next }
      if (k != "row") next
      n = ucells(t); fix = ucell(t, n)
      L = due_owner(fix)
      if (L == "" && n == 5) L = lname(ucell(t, 4))
      if (L == "") L = "fleet"
      all[L]++; bk[L, bucket(fix)]++; if (is_open(fix)) cnt[L]++ }
    END { lp_end(); if (LP_NS) { print LP_S1 > "/dev/stderr"; exit 3 }
          for (k in all) print k "\t" (cnt[k] + 0) "\t" all[k] "\t" (bk[k, "shipped"] + 0) "\t" (bk[k, "closed"] + 0) "\t" (bk[k, "dated"] + 0) "\t" (bk[k, "unmarked"] + 0)
          print (un + 0) > UNF }' UNF="$W/unparsed" "$W/cur" 2> "$W/blerr" | sort > "$W/lanes"
  ps=("${PIPESTATUS[@]}")   # every stage, read at once: a failed sort must not leave a partial count (xreview r4)
  [ "${ps[0]}" -ne 3 ] || die 3 "$FPATH on $BRANCH does not parse as one ledger ($(head -c 300 "$W/blerr")): nothing counted"
  [ "${ps[0]}" -eq 0 ] && [ "${ps[1]}" -eq 0 ] || die 3 "counting by lane failed (awk ${ps[0]}, sort ${ps[1]}): nothing counted, the last file left as it was"
  [ -s "$W/unparsed" ] || die 3 "counting by lane failed"
  # the whole date -Iseconds shape, anchored, and it must read back the same (date -d): a month 99 does not (xreview r6)
  at=$(date -Iseconds) && [[ "$at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$ ]] \
    && [ "$(date -d "$at" -Iseconds 2>/dev/null)" = "$at" ] || die 3 "no valid time to stamp the count with: nothing counted, the last file left as it was"
  jq -Rn --arg at "$at" --arg main "$sha" --argjson un "$(cat "$W/unparsed")" \
    '["rows", "shipped", "closed", "dated", "unmarked"] as $b
     | [inputs | split("\t") | {lane: .[0], open: (.[1] | tonumber), n: (.[2:] | map(tonumber))}] as $l
     | {lanes: ([$l[] | select(.open > 0) | {(.lane): .open}] | add // {}), unparsed: $un, at: $at, main: $main, taken_at: $at,
        by_lane: ([$l[] | . as $x | {(.lane): ([range(5) | {($b[.]): $x.n[.]}] | add)}] | add // {}),
        fleet: ([range(5) | . as $i | {($b[$i]): ([$l[].n[$i]] | add // 0)}] | add)}' < "$W/lanes" > "$W/json" \
    || die 3 "the by-lane JSON failed"
  if [ -z "$OUT" ]; then cat "$W/json"; exit 0; fi
  [ ! -d "$OUT" ] || die 22 "--out $OUT is a directory (or a link to one): name the file itself"
  od=$(dirname -- "$OUT"); mkdir -p -- "$od" || die 3 "cannot make $od"
  tmpo=$(mktemp "$od/.by-lane.XXXXXX") || die 3 "cannot write in $od"
  # -T: the name itself is replaced, never a directory it names (a directory appearing there since is refused by mv)
  if cp "$W/json" "$tmpo" && chmod 644 "$tmpo" && mv -T -f -- "$tmpo" "$OUT"; then
    echo "friction-row: open rows by lane in $OUT ($(jq -r '[.lanes[]] | add // 0' "$W/json") open, $(jq -r '.lanes | length' "$W/json") lanes)"; exit 0
  fi
  rm -f -- "$tmpo"; die 3 "could not write $OUT (the last file is left as it was)"
fi
if [ "$MODE" = migrate ]; then
  try=0
  while :; do
    try=$((try+1))
    read_main
    awk "$AWK_LIB"'
      FNR == NR { if ($0 ~ /^[a-z0-9]/) known[++nk] = $0; next }
      function infer(r,   n, fix, L, lf, i, k, j, q, b, a, best, bp) {
        n = ucells(r); fix = ucell(r, n); L = due_owner(fix); if (L != "") return L
        lf = tolower(fix); best = ""; bp = 0
        for (k = 1; k <= nk; k++) { q = 0
          while ((j = index(substr(lf, q + 1), known[k])) > 0) { q += j
            b = (q == 1) ? "" : substr(lf, q - 1, 1); a = substr(lf, q + length(known[k]), 1)
            if (b !~ /[a-z0-9_-]/ && a !~ /[a-z0-9_-]/) { if (bp == 0 || q < bp) { bp = q; best = known[k] }; break } } }
        return (best != "") ? best : "fleet" }
      # THE SCOPE: the one ledger parser (lp, in the shared lib). The header and separator are converted, each row
      # without its Lane cell gets one, every other line is kept byte for byte. ANY problem the parser names, a row
      # or a structural one, refuses the WHOLE migration (exit 2 here, 22 to the caller, no PUT), and every problem is
      # printed, one per line, so a repair is one pass.
      {
        t = rtrim($0); k = lp(t)
        if (k == "hdr") { if (!LP_HAS) { print "| Date | Tool | What happened | Lane | Fix |"; ch++ } else print; next }
        if (k == "sep") { if (!LP_HAS) { print "|---|---|---|---|---|"; ch++ } else print; next }
        if (k == "row" && ucells(t) == 4) { x = put_lane(t, infer(t))   # every row it rewrites is checked as written
          if (x == "" || lp_rowcheck(x, 1) != "" || ucells(x) != 5) lp_bad("the row with its Lane cell would not be a ledger row")
          print x; ch++; next }
        print
      }
      END { lp_end()
            if (LP_NE) { print "REFUSE " LP_NE " problem(s) in the ledger, the whole migration refused; each is named below" > "/dev/stderr"; printf "%s", LP_E > "/dev/stderr"; exit 2 }
            print ch + 0 > "/dev/stderr" }' "$LANESF" "$W/cur" > "$W/new" 2> "$W/nch"; arc=$?
    if [ "$arc" -eq 2 ]; then   # the reason, then every offending line on its own line: no cap, no cut
      { echo "friction-row: $(grep -m1 '^REFUSE ' "$W/nch" | cut -c8-): nothing sent"; grep -v '^REFUSE ' "$W/nch"; } >&2
      exit 22
    fi
    [ "$arc" -eq 0 ] || die 3 "the lane back-fill failed"
    # awk ends every line it prints with a newline: a last line that had none gets none (byte for byte)
    if [ -s "$W/cur" ] && [ -n "$(tail -c 1 "$W/cur")" ] && [ -s "$W/new" ] && [ -z "$(tail -c 1 "$W/new")" ]; then
      truncate -s -1 "$W/new" || die 3 "scratch copy failed"
    fi
    nch=$(tail -n 1 "$W/nch")
    [ "${nch:-0}" -gt 0 ] || die 4 "every row on $BRANCH already has its Lane cell: nothing to do"
    if [ "$DRY" -eq 1 ]; then
      echo "friction-row: dry run, nothing sent. Would give $nch line(s) of $FPATH on $BRANCH of $REPO a Lane cell as: $MSG"
      diff "$W/cur" "$W/new" | grep '^>' | head -n 20; exit 0
    fi
    put_main && exit 0
  done
fi
if [ "$MODE" = count ]; then
  read_main
  rows=0; marked=0; shipped=0; dated=0; closed=0
  while IFS= read -r r; do
    rows=$((rows + 1))
    printf '%s\n' "$r" | grep -qE "$DUE" && dated=$((dated + 1))
    [ "$(last_state "$r")" != closed ] || closed=$((closed + 1))
    latest=$(printf '%s\n' "$r" | grep -oE "$MARK" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort | tail -n 1)
    [ -n "$latest" ] || continue
    marked=$((marked + 1))
    { [ -z "$SINCE" ] || [[ ! "$latest" < "$SINCE" ]]; } && shipped=$((shipped + 1))
  done < <(grep -E '^\| [0-9]{4}-' "$W/cur")
  echo "shipped=$shipped since=${SINCE:-all} marked=$marked rows=$rows dated=$dated closed=$closed"
  exit 0
fi

ADDED=""
if [ "$MODE" != row ] && [[ "$SROW" =~ ^[0-9a-f]{7,40}$ ]]; then
  # the row the commit added: exactly one added table line in this file
  gh api "repos/$REPO/commits/$SROW" > "$W/commit" 2>"$W/err" || die 3 "could not read commit $SROW of $REPO ($(http_status))"
  jq -r --arg p "$FPATH" '[.files[]? | select(.filename == $p) | .patch // ""] | join("\n")' "$W/commit" > "$W/patch" 2>/dev/null || die 3 "commit $SROW: no readable file list"
  grep -E '^\+\| [0-9]{4}-.* \|$' "$W/patch" | cut -c2- > "$W/added" || true
  na=$(grep -c '' "$W/added")
  [ "$na" -eq 1 ] || die 22 "commit $SROW added $na rows to $FPATH: give a key (words found in that one row) instead"
  ADDED=$(cat "$W/added")
fi

try=0
while :; do
  try=$((try+1))
  read_main
  # the ledger read by the one parser, on EVERY read (the one after a 409 too), for every mode that writes (row mode
  # and the marks). THE TRADE (r3 on PR 544): it tolerates MISFITS but not AMBIGUITY. A structural problem anywhere (no
  # header or a second one, a separator of the wrong width, an adjacent or indented table, a dated row outside the
  # table, a fenced example as the only ledger) refuses (22, every problem listed): no place to write. Existing rows
  # that do not fit (the migration refuses them) do not move the insertion point: one line on stderr says so. This
  # script is the fleet's only way to file a row; refusing every filing over old rows would send lanes to the synced copy.
  ledger_parse
  if [ "$LP_NS" -gt 0 ]; then
    { echo "friction-row: $FPATH on $BRANCH is not one unambiguous ledger ($LP_NS structural problem(s); every problem below): nothing sent"; cat "$W/lp.err"; } >&2
    exit 22
  fi
  if [ "$LP_NE" -gt 0 ]; then
    echo "friction-row: $LP_NE existing row(s) do not fit the ledger; run --migrate-lane --dry-run (first lines: $(grep -o '^line [0-9]*' "$W/lp.err" | head -n 3 | cut -c6- | paste -sd, -))" >&2
  fi
  if [ "$MODE" != row ]; then
    if [ -n "$ADDED" ]; then
      # the row as added, or as added with marks after it: its last " |" cut, then "; " must start the line
      A="$ADDED" awk 'BEGIN { a = ENVIRON["A"]; p = substr(a, 1, length(a) - 2) "; " }
           $0 == a || index($0, p) == 1 { print NR ":" $0 }' "$W/cur" > "$W/hits.all" || true
      [ -s "$W/hits.all" ] || die 22 "the row commit $SROW added is not on $BRANCH as it was added (edited since?): give a key instead"
    else
      grep -nE '^\| [0-9]{4}-.* \|$' "$W/cur" | grep -F -- "$SROW" > "$W/hits.all" || true
    fi
    # only lines of the ledger table count (never a fenced example or a line outside it)
    awk -F'\t' 'FNR == NR { C[$1] = $2; next } { n = $0; sub(/:.*/, "", n); if (n in C) print }' "$W/lp.cls" "$W/hits.all" > "$W/hits"
    nh=$(grep -c '' "$W/hits")
    [ "$nh" -ge 1 ] || die 22 "no dated row on $BRANCH holds that key"
    [ "$nh" -eq 1 ] || die 22 "the key matches $nh rows: give words found in one row only"
    ln=$(head -n 1 "$W/hits"); ln=${ln%%:*}
    old=$(sed -n "${ln}p" "$W/cur")
    # the Fix cell by the parsed cell boundaries (xreview r5): an empty one takes the mark as "; <mark>"
    pre=$(printf '%s\n' "$old" | awk "$AWK_LIB"'{ print fix_pre($0) }') && fixc=$(printf '%s\n' "$old" | awk "$AWK_LIB"'{ print fix_raw($0) }') || die 3 "scratch copy failed"
    case "$MODE" in
    shipped)
    printf '%s\n' "$old" | grep -oE "$MARK" | grep -qE "^fixed: ${SFIX//./\\.} " && die 4 "already marked: $SFIX on that row"
    new="$pre $fixc; fixed: $SFIX $SDATE |" ;;
    dated)
      [ "$(last_state "$old")" != closed ] || die 22 "that row is closed: a closed row is not dated (--reopen it first)"
      case "$old" in *"; $MTEXT; "*|*"; $MTEXT |"*) die 4 "already $MTEXT on that row" ;; esac
      # the fix cell's parts ("; "-separated): the first due mark becomes the new one where it stands, any further one
      # goes, every other part stays as it is; no due mark yet: the new one goes last
      fix=$(printf '%s\n' "$fixc" | M="$MTEXT" awk 'BEGIN { FS = "; " } { n = 0; put = 0; if (NF == 0) a[++n] = ""
        for (i = 1; i <= NF; i++) { s = $i
          if (i > 1 && s ~ /^due: [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [A-Za-z][A-Za-z0-9._-]*( \([^;|()]+\))?$/) { if (put) continue; s = ENVIRON["M"]; put = 1 }
          a[++n] = s }
        if (!put) a[++n] = ENVIRON["M"]
        o = a[1]; for (i = 2; i <= n; i++) o = o "; " a[i]; print o }') || die 3 "scratch copy failed"
      new="$pre $fix |" ;;
    closed)
      [ "$(last_state "$old")" != closed ] || die 4 "already closed: that row carries a closed mark"
      new="$pre $fixc; $MTEXT |" ;;
    reopen)
      case "$(reopen_state "$old")" in
        closed) ;;
        reopened) die 4 "already reopened: that row carries a reopened mark" ;;
        *) die 22 "that row was never closed: nothing to reopen" ;;
      esac
      new="$pre $fixc; $MTEXT |" ;;
    esac
    # the marked row, checked as a ledger row of this table before it is written
    printf '%s\n' "$new" > "$W/newrow"; no_ctl "$W/newrow"
    why=$(awk -v h="$LP_HAS" "$AWK_LIB"'{ print lp_rowcheck($0, h) }' "$W/newrow")
    [ -z "$why" ] || die 22 "the marked row would not be a ledger row ($why): nothing sent"
    head -n "$((ln - 1))" "$W/cur" > "$W/new" || die 3 "scratch copy failed"
    printf '%s\n' "$new" >> "$W/new"
    tail -n "+$((ln + 1))" "$W/cur" >> "$W/new" || die 3 "scratch copy failed"
    if [ "$DRY" -eq 1 ]; then
      echo "friction-row: dry run, nothing sent. Would mark line $ln of $FPATH on $BRANCH of $REPO as: $MSG"
      printf '%s\n' "$new"; exit 0
    fi
    put_main && exit 0
    continue
  fi
  LT=$LP_HAS; cp "$W/rows" "$W/put"
  if [ "$LT" = 1 ]; then
    cp "$W/rows5" "$W/put"
  fi
  # the same incident = the same date, tool and what happened: the first three cells as the shared parser splits
  # them, each trimmed, of every line of the ledger table (a misfit too); the fix and the lane may differ
  dup=$(awk "$AWK_LIB"'function key(t) { ucells(t); return ucell(t, 1) SUBSEP ucell(t, 2) SUBSEP ucell(t, 3) }
      FNR == NR { kk = key($0); if (kk in K) { print "BATCH\t" $0; exit } K[kk] = $0; next }
      { t = rtrim($0); k = lp(t); if ((k == "row" || k == "bad") && ucells(t) >= 3 && (key(t) in K)) { print K[key(t)]; exit } }' "$W/rows" "$W/cur") \
    || die 3 "the incident check failed"
  case "$dup" in BATCH$'\t'*) die 22 "two rows of the batch are the same incident (date, tool, what happened): file it once: $(printf '%s' "${dup#*$'\t'}" | cut -c1-100)" ;; esac
  [ -z "$dup" ] || die 4 "already on $BRANCH: $(printf '%s' "$dup" | cut -c1-100)"
  # the rows go right after the parsed ledger's last table line (its separator when it has none); head and tail
  # keep main's bytes as they are
  last=$LP_LAST
  head -n "$last" "$W/cur" > "$W/new" || die 3 "scratch copy failed"
  [ -z "$(tail -c1 "$W/new")" ] || echo >> "$W/new"
  cat "$W/put" >> "$W/new"
  tail -n "+$((last + 1))" "$W/cur" >> "$W/new" || die 3 "scratch copy failed"
  if [ "$DRY" -eq 1 ]; then
    echo "friction-row: dry run, nothing sent. Would append $N row(s) to $FPATH on $BRANCH of $REPO as: $MSG"
    cat "$W/put"; exit 0
  fi
  put_main && exit 0
done
