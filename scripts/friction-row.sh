#!/usr/bin/env bash
# dreamteam — friction-row.sh: put a tooling-friction row on MAIN, in one step, from any host.
#
#   friction-row.sh "<tool>" "<what happened>" "<fix, or 'open'>"     one row, dated now
#   friction-row.sh --row-file <file>                                  rows already written (each a whole table row)
#   friction-row.sh --dry-run …                                        print what would be appended; send nothing
#   friction-row.sh --close <line number | text of one row> --evidence <sha>   close an OPEN row: its fix cell becomes
#                                                                      "Closed <date> (<sha>, <lane>). Was: <old>"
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
# Afterwards the hosts' trees are behind main by one docs commit, like after any merge: the align script brings them
# up (`~/.claude/scripts/align-synced-tree.sh`); nothing is dirty.
#
# Exit: 0 appended (or shown, with --dry-run) · 3 GitHub not reachable or refused · 4 a row is already on main ·
#       5 main kept changing (three tries) · 22 bad arguments or a row that is refused.
# Seams (tests): DREAMTEAM_FRICTION_REPO (default jphein/dreamteam), DREAMTEAM_FRICTION_PATH, DREAMTEAM_FRICTION_BRANCH,
#   DREAMTEAM_FRICTION_NOW (the stamp), DREAMTEAM_FRICTION_WHO (else $ASK_WHO, else the tmux session, else the host).
set -uo pipefail
REPO="${DREAMTEAM_FRICTION_REPO:-jphein/dreamteam}"; FPATH="${DREAMTEAM_FRICTION_PATH:-docs/TOOLING-FRICTION.md}"
BRANCH="${DREAMTEAM_FRICTION_BRANCH:-main}"
die() { echo "friction-row: $2" >&2; exit "$1"; }
usage() { sed -n '3,6p' "$0" | sed 's/^# \{0,3\}//' >&2; exit 22; }

DRY=0; ROWFILE=""; CLOSE=""; EVID=""
while [ "$#" -gt 0 ]; do case "$1" in
  --dry-run) DRY=1; shift ;;
  --row-file) [ "$#" -ge 2 ] || usage; ROWFILE=$2; shift 2 ;;
  --close) [ "$#" -ge 2 ] || usage; CLOSE=$2; shift 2 ;;
  --evidence) [ "$#" -ge 2 ] || usage; EVID=$2; shift 2 ;;
  -h|--help) usage ;;
  --) shift; break ;;
  -*) usage ;;
  *) break ;;
esac; done

command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || die 3 "needs gh, jq and git on PATH"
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

# --close: turn ONE open row into a closed one, with the commit that fixed it. Same contents-API discipline as an append:
# the content read must hash to its blob sha, one PUT carries that sha, a stale sha (another lane wrote) is read again.
if [ -n "$CLOSE" ] || [ -n "$EVID" ]; then
  [ -n "$CLOSE" ] && [ -n "$EVID" ] && [ -z "$ROWFILE" ] && [ "$#" -eq 0 ] || usage
  [[ "$EVID" =~ ^[0-9a-f]{7,40}$ ]] || die 22 "--evidence must be a commit sha (7 to 40 hex characters)"
  case "$CLOSE" in *$'\n'*|*$'\r'*) die 22 "the row text holds a line break" ;; esac
  NOWD="${DREAMTEAM_FRICTION_DATE:-$(date +%Y-%m-%d)}"
  WHO=$(who)
  try=0
  while :; do
    try=$((try+1))
    meta=$(gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" 2>"$W/err") || die 3 "could not read $FPATH on $BRANCH of $REPO ($(http_status))"
    sha=$(printf '%s' "$meta" | jq -r 'if type == "object" then (.sha // "") else "" end' 2>/dev/null)
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die 3 "no blob sha for $FPATH on $BRANCH of $REPO"
    gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" -H 'Accept: application/vnd.github.raw' > "$W/cur" 2>"$W/err" || die 3 "could not read the content of $FPATH ($(http_status))"
    [ "$(git hash-object "$W/cur")" = "$sha" ] || die 3 "the content read does not match its blob sha (a partial read): nothing sent"
    # table rows that match: a bare number is a line number, anything else a literal piece of the row
    PAT="$CLOSE" awk 'BEGIN { p = ENVIRON["PAT"]; num = (p ~ /^[0-9]+$/) }
      /^\|.*\|[[:space:]]*$/ && $0 !~ /^[-:|[:space:]]+$/ { if (num ? (NR == p + 0) : (index($0, p) > 0)) print NR }' "$W/cur" > "$W/hits"
    hits=$(grep -c '' "$W/hits")
    [ "$hits" -ge 1 ] || die 22 "no table row matches \"$(printf '%s' "$CLOSE" | cut -c1-60)\": nothing sent"
    [ "$hits" -eq 1 ] || die 22 "$hits rows match: give a longer piece of the row, or its line number"
    ln=$(cat "$W/hits")
    row=$(sed -n "${ln}p" "$W/cur")
    body=${row% |}; oldfix=${body##* | }; prefix=${body% | *}
    case "$oldfix" in [Oo]pen*) ;; *) die 4 "line $ln is not open (its fix cell starts: $(printf '%s' "$oldfix" | cut -c1-40)): nothing sent" ;; esac
    newrow="$prefix | Closed $NOWD ($EVID, $WHO). Was: $oldfix |"
    head -n "$((ln - 1))" "$W/cur" > "$W/new" || die 3 "scratch copy failed"
    printf '%s\n' "$newrow" >> "$W/new"
    tail -n "+$((ln + 1))" "$W/cur" >> "$W/new" || die 3 "scratch copy failed"
    # keep main's final-newline state exactly as it was
    [ -z "$(tail -c1 "$W/cur")" ] || { [ -z "$(tail -c1 "$W/new")" ] && truncate -s -1 "$W/new"; }
    MSG=$(printf 'docs(friction): close line %s (%s) from %s' "$ln" "$EVID" "$WHO" | tr -d '\r\n' | cut -c1-200)
    if [ "$DRY" -eq 1 ]; then
      echo "friction-row: dry run, nothing sent. Would replace line $ln of $FPATH on $BRANCH of $REPO as: $MSG"
      printf '%s\n' "$newrow"; exit 0
    fi
    base64 -w0 "$W/new" > "$W/b64" || die 3 "encoding failed"
    jq -n --arg m "$MSG" --arg s "$sha" --arg b "$BRANCH" --rawfile c "$W/b64" '{message:$m, sha:$s, branch:$b, content:$c}' > "$W/body" || die 3 "request body failed"
    if out=$(gh api -X PUT "repos/$REPO/contents/$FPATH" --input "$W/body" 2>"$W/err"); then
      commit=$(printf '%s' "$out" | jq -r '.commit.sha // ""' 2>/dev/null)
      [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die 3 "the write answered without a commit sha: check $FPATH on $BRANCH before trying again"
      echo "friction-row: closed line $ln on $BRANCH of $REPO as ${commit:0:7} ($MSG)."
      exit 0
    fi
    if grep -qE 'HTTP 409|does not match|is at [0-9a-f]{40} but expected' "$W/err"; then
      [ "$try" -lt 3 ] && continue
      die 5 "$FPATH kept changing on $BRANCH ($try tries): nothing sent, run it again"
    fi
    die 3 "the write was refused ($(http_status))"
  done
fi

if [ -n "$ROWFILE" ]; then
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
  printf '| %s | %s | %s | %s |\n' "$NOW" "$c1" "$c2" "$c3" > "$W/rows"
  LABEL=$(printf '%s' "$c1" | tr -d '`' | cut -c1-60)
fi
N=$(grep -c '' "$W/rows"); [ "$N" -gt 0 ] || die 22 "no row to append"
# every line a whole table row: starts with "| ", ends with " |", at least four cells
BAD=$(grep -vnE '^\| .+ \| .+ \| .+ \| .+ \|$' "$W/rows" | head -1 || true)
[ -z "$BAD" ] || die 22 "not a whole table row (| date | tool | what happened | fix |): line ${BAD%%:*}"
# this repository is public: no private network address, no e-mail address in a row
# "private address" = an RFC 1918 or loopback IPv4 address (10/8, 172.16/12, 192.168/16, 127/8); not a street address
if grep -qE '(^|[^0-9.])(10\.[0-9]{1,3}|127\.[0-9]{1,3}|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}([^0-9]|$)' "$W/rows"; then
  die 22 "a row holds a private network address: this repository is public, name the host instead"
fi
if grep -qE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$W/rows"; then
  die 22 "a row holds an e-mail address: this repository is public, leave it out"
fi

WHO=$(who)
if [ "$N" -eq 1 ]; then MSG="docs(friction): one row from $WHO ($LABEL)"; else MSG="docs(friction): $N rows from $WHO ($LABEL)"; fi
MSG=$(printf '%s' "$MSG" | tr -d '\r\n' | cut -c1-200)

try=0
while :; do
  try=$((try+1))
  meta=$(gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" 2>"$W/err") || die 3 "could not read $FPATH on $BRANCH of $REPO ($(http_status))"
  sha=$(printf '%s' "$meta" | jq -r 'if type == "object" then (.sha // "") else "" end' 2>/dev/null)
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die 3 "no blob sha for $FPATH on $BRANCH of $REPO"
  gh api "repos/$REPO/contents/$FPATH?ref=$BRANCH" -H 'Accept: application/vnd.github.raw' > "$W/cur" 2>"$W/err" || die 3 "could not read the content of $FPATH ($(http_status))"
  [ "$(git hash-object "$W/cur")" = "$sha" ] || die 3 "the content read does not match its blob sha (a partial read): nothing sent"
  # the same incident = the same date, tool and what happened (everything before the last cell); the fix may differ
  while IFS= read -r r; do
    key=${r% |}; key=${key% | *}
    # each existing row's own key (all but its last cell) must EQUAL ours: a prefix match would let a longer row block
    if KEY="$key" awk '/^\|.*\|[[:space:]]*$/ { s = $0; sub(/[[:space:]]*\|[[:space:]]*$/, "", s); p = 0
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
  base64 -w0 "$W/new" > "$W/b64" || die 3 "encoding failed"
  jq -n --arg m "$MSG" --arg s "$sha" --arg b "$BRANCH" --rawfile c "$W/b64" '{message:$m, sha:$s, branch:$b, content:$c}' > "$W/body" || die 3 "request body failed"
  if out=$(gh api -X PUT "repos/$REPO/contents/$FPATH" --input "$W/body" 2>"$W/err"); then
    commit=$(printf '%s' "$out" | jq -r '.commit.sha // ""' 2>/dev/null)
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die 3 "the write answered without a commit sha: check $FPATH on $BRANCH before trying again"
    echo "friction-row: $N row(s) on $BRANCH of $REPO as ${commit:0:7} ($MSG). Bring a synced tree up with the align script; never append to the synced copy."
    exit 0
  fi
  # 409 = the file changed since it was read (another lane's row): read again and append again; anything else is final
  if grep -qE 'HTTP 409|does not match|is at [0-9a-f]{40} but expected' "$W/err" && [ "$try" -lt 3 ]; then continue; fi
  if grep -qE 'HTTP 409|does not match|is at [0-9a-f]{40} but expected' "$W/err"; then die 5 "$FPATH kept changing on $BRANCH ($try tries): nothing sent, run it again"; fi
  die 3 "the write was refused ($(http_status))"
done
