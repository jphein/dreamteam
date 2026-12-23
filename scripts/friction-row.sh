#!/usr/bin/env bash
# dreamteam — friction-row.sh: put a tooling-friction row on MAIN, in one step, from any host.
#
#   friction-row.sh "<tool>" "<what happened>" "<fix, or 'open'>"     one row, dated now
#   friction-row.sh --cmd "<exact command>" "<tool>" "<what>" "<fix>"  … with the command it blocked: "; cmd: <command>"
#   friction-row.sh --cmd-file <file|-> "<tool>" "<what>" "<fix>"      … the command from a file or stdin (heredocs)
#   friction-row.sh --cmd-lost '<reason>' "<tool>" "<what>" "<fix>"    … the command was not kept: "; cmd: lost (<reason>)"
#   friction-row.sh --filer <lane> "<tool>" "<what>" "<fix>"           … who files it: the row's last cell, "filer: <lane>"
#                                                                      (default fleet; only a new row from three arguments)
#   friction-row.sh --row-file <file>                                  rows already written (each a whole table row)
#   friction-row.sh --dry-run …                                        print what would be appended; send nothing
#   friction-row.sh --shipped <row> <fix>                              mark one row shipped: "; fixed: <fix> <date>"
#   friction-row.sh --dated <row> <YYYY-MM-DD> <owner>                 give one row a due date: "; due: <date> <owner>"
#   friction-row.sh --closed <row> '<reason>'                          close one row: "; closed: <reason> <today>"
#   friction-row.sh --count [--since YYYY-MM-DD]                       print shipped= since= marked= rows= dated= closed=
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
#      whole table row, and text this PUBLIC repo must not carry: a private network address (an RFC 1918 or loopback
#      IP address, nothing else is meant by "private address" here) or an e-mail address;
#   3. ONE PUT of the old content with the rows placed right after the LAST TABLE ROW (not at the end of the file: a
#      ledger that ends in prose keeps its rows inside the table), carrying that sha: GitHub refuses it when main's file changed in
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
# --filer <lane> (a lane name: a letter, then letters, digits, '.', '_', '-'; 40 at most; default 'fleet'): a NEW row from
#   three arguments ends in a fifth cell, "filer: <lane>", so a row says who filed it. Rows already on main are never
#   rewritten (the table header is not touched either). The marks below still go into the fix cell, before the filer
#   cell, and a repeat of an incident is found with or without that cell (the first three cells decide, as before).
#   --filer with --row-file or any other mode is 22: a row file writes its own cells.
# --shipped (Sen 2026-12-17: "tooling fixes shipped" must be countable): <row> is the commit that added the row (a sha;
#   it must have added exactly one row, still on main as added) or a key, a plain string found in exactly one dated row.
#   <fix> is a sha or owner/repo@sha. The row's last cell gains "; fixed: <fix> <YYYY-MM-DD>"; the same fix twice is 4.
#   Same read, blob-sha check, single PUT and 409 retry as a new row.
# --dated (2026-12-18): same row lookup, read, check, PUT and retry as --shipped. <date> is a real calendar day
#   (YYYY-MM-DD), <owner> a lane name (a letter, then letters, digits, '.', '_', '-'; 40 at most). A row holds ONE due
#   mark: dating it again REPLACES the mark where it stands (the same date and owner again is 4); a fixed mark before or
#   after it is kept. A closed row is not dated (22).
# --closed: the fix cell gains "; closed: <reason> <today>". The reason is trimmed and refused (22) when empty, over 200
#   characters, or holding '|', ';' (it would end the mark and could forge another), a line break, a private address
#   or an e-mail address. A row closed already is 4.
#   A row added by a commit is still found by that commit once it carries marks: the added row, its last " |" cut,
#   then "; " must start the line.
# --count reads main and prints one line: shipped = dated rows whose LATEST "fixed: <sha> <date>" mark is on or after
#   --since (all when absent), marked = rows with any mark, rows = dated rows, then dated = rows with a due mark and
#   closed = rows with a closed mark (both totals, --since does not narrow them). Only the marks' own shapes count:
#   free-text "fixed", "due" or "closed" is not a mark. The old fields keep their order (readers parse the line).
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
#   DREAMTEAM_FRICTION_NOW (the stamp), DREAMTEAM_FRICTION_WHO (else $ASK_WHO, else the tmux session, else the host).
set -uo pipefail
REPO="${DREAMTEAM_FRICTION_REPO:-jphein/dreamteam}"; FPATH="${DREAMTEAM_FRICTION_PATH:-docs/TOOLING-FRICTION.md}"
BRANCH="${DREAMTEAM_FRICTION_BRANCH:-main}"
die() { echo "friction-row: $2" >&2; exit "$1"; }
usage() { sed -n '3,15p' "$0" | sed 's/^# \{0,3\}//' >&2; exit 22; }

FILER=fleet; FILERSET=0; DRY=0; ROWFILE=""; MODE=row; SINCE=""; SROW=""; SFIX=""; DDATE=""; DOWNER=""; CREASON=""; MTEXT=""
CMDN=0; CMDSRC=""; CMDARG=""; CMDLOST=""
while [ "$#" -gt 0 ]; do case "$1" in
  --dry-run) DRY=1; shift ;;
  --cmd) [ "$#" -ge 2 ] || usage; CMDN=$((CMDN + 1)); CMDSRC=text; CMDARG=$2; shift 2 ;;
  --cmd-file) [ "$#" -ge 2 ] || usage; CMDN=$((CMDN + 1)); CMDSRC=file; CMDARG=$2; shift 2 ;;
  --filer) [ "$#" -ge 2 ] || usage; [ "$FILERSET" -eq 0 ] || die 22 "give --filer once"; FILERSET=1; FILER=$2; shift 2 ;;
  --cmd-lost) [ "$#" -ge 2 ] || usage; CMDN=$((CMDN + 1)); CMDSRC=lost; CMDLOST=$2; shift 2 ;;
  --shipped) [ "$#" -ge 3 ] || usage; MODE=shipped; SROW=$2; SFIX=$3; shift 3 ;;
  --dated) [ "$#" -ge 4 ] || usage; MODE=dated; SROW=$2; DDATE=$3; DOWNER=$4; shift 4 ;;
  --closed) [ "$#" -ge 3 ] || usage; MODE=closed; SROW=$2; CREASON=$3; shift 3 ;;
  --count) MODE=count; shift ;;
  --since) [ "$#" -ge 2 ] || usage; SINCE=$2; shift 2 ;;
  --row-file) [ "$#" -ge 2 ] || usage; ROWFILE=$2; shift 2 ;;
  -h|--help) usage ;;
  --) shift; break ;;
  -*) usage ;;
  *) break ;;
esac; done

MARK='fixed: ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40} [0-9]{4}-[0-9]{2}-[0-9]{2}'
DUE='; due: [0-9]{4}-[0-9]{2}-[0-9]{2} [A-Za-z][A-Za-z0-9._-]*(; | \|$)'      # the due mark, as --dated writes it
CLOSED='; closed: [^;|]+ [0-9]{4}-[0-9]{2}-[0-9]{2}(; | \|$)'                    # the closed mark, as --closed writes it
[ -z "$SINCE" ] || [ "$MODE" = count ] || usage
# the command of a blocked call: one of --cmd, --cmd-file, --cmd-lost, and only for a new row from three arguments
# the filer: a lane name, and only for a new row from three arguments (no other mode writes a new row)
if [ "$FILERSET" -eq 1 ]; then
  [[ "$FILER" =~ ^[A-Za-z][A-Za-z0-9._-]{0,39}$ ]] \
    || die 22 "the filer is a lane name: a letter, then letters, digits, '.', '_' or '-', 40 at most"
  { [ "$MODE" = row ] && [ -z "$ROWFILE" ]; } || die 22 "--filer goes with a new row from three arguments (a row file writes its own cells)"
fi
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
case "$MODE" in
  count)
    [ "$#" -eq 0 ] && [ -z "$ROWFILE" ] || usage
    [ -z "$SINCE" ] || [[ "$SINCE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die 22 "--since takes YYYY-MM-DD" ;;
  shipped|dated|closed)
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
    elif [ "$MODE" = closed ]; then
      case "$CREASON" in
        *$'\n'*|*$'\r'*) die 22 "the reason holds a line break: one row is one line" ;;
        *'|'*) die 22 "the reason holds a '|' (it would split the cell)" ;;
        *';'*) die 22 "the reason holds a ';' (it would end the mark and could forge another)" ;;
      esac
      CREASON="${CREASON#"${CREASON%%[![:space:]]*}"}"; CREASON="${CREASON%"${CREASON##*[![:space:]]}"}"
      [ -n "$CREASON" ] || die 22 "an empty reason: say why the row is closed"
      [ "${#CREASON}" -le 200 ] || die 22 "the reason is over 200 characters: say it shorter"
      MTEXT="closed: $CREASON $SDATE"
    fi ;;
esac

command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || die 3 "needs gh, jq and git on PATH"
GHP="$(cd "$(dirname "$0")" && pwd)/gh-paced.sh"
[ -x "$GHP" ] || die 3 "needs gh-paced.sh beside this script (every GitHub write here is paced): nothing sent"
W=$(mktemp -d "${XDG_RUNTIME_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}}/friction-row.XXXXXX") || die 3 "no scratch directory"
trap 'rm -rf -- "${W:?}"' EXIT

http_status() {  # the HTTP status gh reported, and nothing else of its text
  local s; s=$(grep -oE 'HTTP [0-9]{3}' "$W/err" 2>/dev/null | head -n 1)
  printf '%s' "${s:-no HTTP status}"
}
who() {
  local w="${DREAMTEAM_FRICTION_WHO:-${ASK_WHO:-}}"
  [ -n "$w" ] || { [ -n "${TMUX:-}" ] && w=$(tmux display-message -p '#S' 2>/dev/null); }
  [ -n "$w" ] || w=$(hostname 2>/dev/null)
  printf '%s' "${w:-a lane}" | tr -cd 'A-Za-z0-9._@-' | cut -c1-40
}
cell() {  # one table cell: no newline, pipes escaped, trimmed
  local s=$1
  case "$s" in *$'\n'*|*$'\r'*) die 22 "a cell holds a line break: one row is one line" ;; esac
  s=${s//\\|/|}; s=${s//|/\\|}
  s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"
  [ -n "$s" ] || die 22 "an empty cell: give the tool, what happened and the fix (or 'open')"
  printf '%s' "$s"
}

# A row written with --filer ends in a "filer: <lane>" cell; rows from before it have none. Whatever reads a row's fix cell
# or its incident reads the row WITHOUT that cell: nofiler cuts it (stdin to stdout), FSUF holds it to put back.
FILERCELL=' \| filer: [A-Za-z][A-Za-z0-9._-]* \|[[:space:]]*$'
nofiler() { sed -E "s/$FILERCELL/ |/"; }

FCLIB="$(cd "$(dirname "$0")" && pwd)/lib/friction_cmd.py"
CMDFIELD='(^|[[:space:];(])cmd: [^[:space:]]'   # a cmd: field with something after it
guard_tool() {  # $1 a tool cell: does it name a guard or a hook? (any case)
  local t; t=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  [[ "$t" =~ guard|hook ]]
}
has_cmd() { [[ "$1" =~ $CMDFIELD ]]; }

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

if [ "$MODE" = dated ] || [ "$MODE" = closed ]; then printf '%s\n' "$MTEXT" > "$W/mark"; public_check "$W/mark"
elif [ "$MODE" != row ]; then :
elif [ -n "$ROWFILE" ]; then
  [ "$#" -eq 0 ] || usage
  [ -f "$ROWFILE" ] && [ ! -L "$ROWFILE" ] || die 22 "row file $ROWFILE is not a regular file"
  grep -v '^[[:space:]]*$' -- "$ROWFILE" > "$W/rows" || true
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
  printf '| %s | %s | %s | %s | filer: %s |\n' "$NOW" "$c1" "$c2" "$c3" "$FILER" > "$W/rows"
  LABEL=$(printf '%s' "$c1" | tr -d '`' | cut -c1-60)
fi
if [ "$MODE" = row ]; then
N=$(grep -c '' "$W/rows"); [ "$N" -gt 0 ] || die 22 "no row to append"
# every line a whole table row: starts with "| ", ends with " |", at least four cells
BAD=$(grep -vnE '^\| .+ \| .+ \| .+ \| .+ \|$' "$W/rows" | head -1 || true)
[ -z "$BAD" ] || die 22 "not a whole table row (| date | tool | what happened | fix |): line ${BAD%%:*}"
public_check "$W/rows"
# a guard's or hook's row in a row file carries its own cmd: field (the three-argument form checked this above)
if [ -n "$ROWFILE" ]; then
  i=0
  while IFS= read -r r; do
    i=$((i + 1)); t=${r#| }; t=${t#* | }; t=${t%% | *}
    if guard_tool "$t" && ! has_cmd "$r"; then
      die 22 "line $i: the tool '$(printf '%s' "$t" | cut -c1-60)' names a guard or hook: its row must carry the exact command it blocked as 'cmd: <command>' (or 'cmd: lost (<reason>)'); friction-row.sh --cmd writes it redacted"
    fi
  done < "$W/rows"
fi
# any row holding a cmd: field is scanned by gitleaks before anything is sent (this repository is public)
if grep -qE "$CMDFIELD" "$W/rows"; then
  if GL=$(command -v gitleaks 2>/dev/null); then
    mkdir "$W/scan" && cp "$W/rows" "$W/scan/row.txt" || die 3 "scratch copy failed"
    "$GL" dir --no-banner --log-level error --redact --ignore-gitleaks-allow --exit-code 42 -i "$W/scan" "$W/scan/row.txt" >/dev/null 2>&1; glrc=$?
    [ "$glrc" -ne 42 ] || die 22 "gitleaks flags the row text: a secret is still in it after redaction; take it out (or use --cmd-lost '<reason>'): nothing sent"
    [ "$glrc" -eq 0 ] || die 3 "gitleaks could not scan the row (exit $glrc): nothing sent"
  else
    echo "friction-row: gitleaks not on PATH: the cmd: field was checked by the built-in redactor only (lib/friction_cmd.py)" >&2
  fi
fi

WHO=$(who)
if [ "$N" -eq 1 ]; then MSG="docs(friction): one row from $WHO ($LABEL)"; else MSG="docs(friction): $N rows from $WHO ($LABEL)"; fi
DONE="$N row(s)"
fi
[ "$MODE" = shipped ] && { MSG="docs(friction): shipped $SFIX for one row from $(who)"; DONE="the shipped mark"; }
[ "$MODE" = dated ] && { MSG="docs(friction): due $DDATE $DOWNER for one row from $(who)"; DONE="the due mark"; }
[ "$MODE" = closed ] && { MSG="docs(friction): closed one row from $(who)"; DONE="the closed mark"; }
MSG=$(printf '%s' "${MSG:-}" | tr -d '\r\n' | cut -c1-200)

read_main() {  # main's file into $W/cur and its blob sha into $sha; any doubt is 3
  meta=$(gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" 2>"$W/err") || die 3 "could not read $FPATH on $BRANCH of $REPO ($(http_status))"
  sha=$(printf '%s' "$meta" | jq -r 'if type == "object" then (.sha // "") else "" end' 2>/dev/null)
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die 3 "no blob sha for $FPATH on $BRANCH of $REPO"
  gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" -H 'Accept: application/vnd.github.raw' > "$W/cur" 2>"$W/err" || die 3 "could not read the content of $FPATH ($(http_status))"
  [ "$(git hash-object "$W/cur")" = "$sha" ] || die 3 "the content read does not match its blob sha (a partial read): nothing sent"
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

if [ "$MODE" = count ]; then
  read_main
  rows=0; marked=0; shipped=0; dated=0; closed=0
  while IFS= read -r r; do
    rows=$((rows + 1)); r=$(printf '%s\n' "$r" | nofiler)
    printf '%s\n' "$r" | grep -qE "$DUE" && dated=$((dated + 1))
    printf '%s\n' "$r" | grep -qE "$CLOSED" && closed=$((closed + 1))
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
  ADDED=$(nofiler < "$W/added")
fi

try=0
while :; do
  try=$((try+1))
  read_main
  if [ "$MODE" != row ]; then
    if [ -n "$ADDED" ]; then
      # the row as added, or as added with marks after it: its last " |" cut, then "; " must start the line
      A="$ADDED" awk 'BEGIN { a = ENVIRON["A"]; p = substr(a, 1, length(a) - 2) "; " }
           { t = $0; sub(/ \| filer: [A-Za-z][A-Za-z0-9._-]* \|[ \t]*$/, " |", t) }
           t == a || index(t, p) == 1 { print NR ":" $0 }' "$W/cur" > "$W/hits" || true
      [ -s "$W/hits" ] || die 22 "the row commit $SROW added is not on $BRANCH as it was added (edited since?): give a key instead"
    else
      grep -nE '^\| [0-9]{4}-.* \|$' "$W/cur" | grep -F -- "$SROW" > "$W/hits" || true
    fi
    nh=$(grep -c '' "$W/hits")
    [ "$nh" -ge 1 ] || die 22 "no dated row on $BRANCH holds that key"
    [ "$nh" -eq 1 ] || die 22 "the key matches $nh rows: give words found in one row only"
    ln=$(head -n 1 "$W/hits"); ln=${ln%%:*}
    old=$(sed -n "${ln}p" "$W/cur")
    # a filer cell stays the row's last cell: the mark is made on the row without it, and the cell goes back after
    FSUF=""
    if [[ "$old" =~ ^(.*)(\ \|\ filer:\ [A-Za-z][A-Za-z0-9._-]*)\ \|[[:space:]]*$ ]]; then FSUF=${BASH_REMATCH[2]}; old="${BASH_REMATCH[1]} |"; fi
    case "$MODE" in
    shipped)
    printf '%s\n' "$old" | grep -oE "$MARK" | grep -qE "^fixed: ${SFIX//./\\.} " && die 4 "already marked: $SFIX on that row"
    new="${old% |}; fixed: $SFIX $SDATE |" ;;
    dated)
      printf '%s\n' "$old" | grep -qE "$CLOSED" && die 22 "that row is closed: a closed row is not dated"
      printf '%s\n' "$old" | grep -qE "; due: $DDATE ${DOWNER//./\\.}(; | \\|\$)" && die 4 "already due $DDATE $DOWNER on that row"
      # the fix cell's parts ("; "-separated): the first due mark becomes the new one where it stands, any further one
      # goes, every other part stays as it is; no due mark yet: the new one goes last
      pre=${old% |}; fix=${pre##* | }; pre=${pre% | *}
      fix=$(printf '%s\n' "$fix" | M="$MTEXT" awk 'BEGIN { FS = "; " } { n = 0; put = 0
        for (i = 1; i <= NF; i++) { s = $i
          if (i > 1 && s ~ /^due: [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [A-Za-z][A-Za-z0-9._-]*$/) { if (put) continue; s = ENVIRON["M"]; put = 1 }
          a[++n] = s }
        if (!put) a[++n] = ENVIRON["M"]
        o = a[1]; for (i = 2; i <= n; i++) o = o "; " a[i]; print o }') || die 3 "scratch copy failed"
      new="$pre | $fix |" ;;
    closed)
      printf '%s\n' "$old" | grep -qE "$CLOSED" && die 4 "already closed: that row carries a closed mark"
      new="${old% |}; $MTEXT |" ;;
    esac
    [ -z "$FSUF" ] || new="${new% |}$FSUF |"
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
  # the same incident = the same date, tool and what happened (everything before the last cell); the fix may differ
  while IFS= read -r r; do
    r=$(printf '%s\n' "$r" | nofiler)
    key=${r% |}; key=${key% | *}
    # each existing row's own key (all but its last cell) must EQUAL ours: a prefix match would let a longer row block
    if KEY="$key" awk '/^\|.*\|[[:space:]]*$/ { s = $0; sub(/ \| filer: [A-Za-z][A-Za-z0-9._-]* \|[[:space:]]*$/, " |", s); sub(/[[:space:]]*\|[[:space:]]*$/, "", s); p = 0
         while ((i = index(substr(s, p + 1), " | ")) > 0) p += i
         if (p > 0 && substr(s, 1, p - 1) == ENVIRON["KEY"]) { f = 1; exit } } END { exit !f }' "$W/cur"; then die 4 "already on $BRANCH: $(printf '%s' "$r" | cut -c1-100)"; fi
  done < "$W/rows"
  # the rows go right after the LAST table row, wherever the file ends; head and tail keep main's bytes as they are
  # a separator line (|---|---|) holds a place in the table but is not a row: a file with only that has no table
  last=$(awk '/^\|.*\|[[:space:]]*$/ { n = NR; if ($0 !~ /^[-:|[:space:]]+$/) real = 1 } END { print (real ? n : 0) }' "$W/cur")
  [ "$last" -gt 0 ] || die 3 "no table row in $FPATH on $BRANCH: nothing sent"
  head -n "$last" "$W/cur" > "$W/new" || die 3 "scratch copy failed"
  [ -z "$(tail -c1 "$W/new")" ] || echo >> "$W/new"
  cat "$W/rows" >> "$W/new"
  tail -n "+$((last + 1))" "$W/cur" >> "$W/new" || die 3 "scratch copy failed"
  if [ "$DRY" -eq 1 ]; then
    echo "friction-row: dry run, nothing sent. Would append $N row(s) to $FPATH on $BRANCH of $REPO as: $MSG"
    cat "$W/rows"; exit 0
  fi
  put_main && exit 0
done
