#!/usr/bin/env bash
# dreamteam — move THIS host's big, finished, already-mined session transcripts to the archive (Flow row de3e7154).
#
#   transcript-archive.sh            dry run (the default): list every transcript over the floor and what would be done
#   transcript-archive.sh --real     move the ones every guard passes: copy, prove, mark, then remove the source
#
# A candidate is a plain file `<src>/<project>/<session id>.jsonl` (top level of each project dir; subagent files are
# not candidates) of at least TA_MIN_BYTES (200 MB). It is MOVED to `<dest>/<host>/<project>/<session id>.jsonl`
# (`<dest>` is TA_DEST, else `.transcriptArchive.dest` of the config with this host's overlay: `host:/abs/dir` over ssh or
# `/abs/dir`; none configured = nothing done, exit 2) only when ALL of these hold, each read at this run:
#   origin   Syncthing's own record names this host as the LAST writer (scripts/lib/st_origin.py --last-writer; a
#            session once resumed elsewhere keeps that host's version counter for ever, so transcripts-push's strict
#            "every counter mine" would leave it archivable nowhere).
#            ~/.claude syncs between the fleet hosts, so removing a file here removes it on every host: another
#            host's transcript is listed, never moved, and when the origin cannot be read nothing is moved.
#   not live no sessions/<pid>.json of a RUNNING pid names its session id; no lane-registry record (any host, live or
#            parked: a relaunch resumes it) names it; lead.session does not name it. A registry that cannot be read
#            whole moves nothing.
#   quiet    not changed for TA_QUIET_S (24 h).
#   closed   no process of this user holds it open (/proc/<pid>/fd).
#   mined    the palace daemon (GET $PALACE_DAEMON_URL/status/source, key from TA_PALACE_ENV) holds drawers > 0 for this exact path and
#            its newest drawer is within TA_MAX_LAG_S (3600) of the file's mtime. Unreachable, no key, or no answer
#            is NOT mined.
#   room     the archive has the file's size plus TA_MIN_FREE_GB (20) free.
# The move: rsync to the archive; the archive's own sha256sum and size must equal this host's; the source must still
# have the size and mtime it had before the copy, and must still be not live and closed; then a 1-line marker
# `<session id>.jsonl.archived` (when, where, sha256, size, drawers) is written beside it, and only then is the source
# removed: renamed aside in its own directory, checked again (no holder, same size, mtime and sha256), then unlinked; a
# write after the first check puts it back and drops the marker (Flow fa909e8d). A different file of that name already at the archive is never overwritten. Nothing is ever deleted at
# the archive, and no source is removed without its copy proven.
#
# Lines: `keep <path>: <reason>` · `would archive <path> → <dest> (<MB>)` · `archived <path> → <dest> (<MB>, sha256 …)` ·
#        `FAILED <path>: <why>: kept`. The last line counts them.
# Exit: 0 done (dry or real, every move that was tried proven); 1 some move failed or the origin/registry could not
# be read; 2 usage; 75 another run holds the lock.
# Seams (tests): TA_SRC TA_DEST TA_CONFIG TA_HOST TA_MIN_BYTES TA_QUIET_S TA_MAX_LAG_S TA_MIN_FREE_GB TA_PALACE_URL TA_PALACE_ENV
# TA_SESSIONS TA_LEAD_SESSION TA_REGISTRY TA_ORIGIN (syncthing|off) TA_ORIGIN_CMD TA_RSYNC TA_LOCK TA_PROC TA_DEST_TIMEOUT.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${TA_SRC:-$HOME/.claude/projects}"
HOST="${TA_HOST:-$(hostname -s 2>/dev/null)}"
MINB="${TA_MIN_BYTES:-209715200}"
QUIET="${TA_QUIET_S:-86400}"
MAXLAG="${TA_MAX_LAG_S:-3600}"
MINFREE="${TA_MIN_FREE_GB:-20}"
PURL="${TA_PALACE_URL:-${PALACE_DAEMON_URL:-}}"
PENV="${TA_PALACE_ENV:-$HOME/.config/palace-daemon/env}"
SESS="${TA_SESSIONS:-$HOME/.claude/sessions}"
LEADF="${TA_LEAD_SESSION:-$HOME/.local/state/dreamteam/lead.session}"
REG="${TA_REGISTRY:-$ROOT/scripts/lane-registry.sh}"
ORIGIN="${TA_ORIGIN:-syncthing}"
ORIGIN_CMD="${TA_ORIGIN_CMD:-python3 -I $ROOT/scripts/lib/st_origin.py}"   # asked with --last-writer (below)
RSYNC="${TA_RSYNC:-rsync}"
LOCK="${TA_LOCK:-$HOME/.cache/transcript-archive.lock}"
PROC="${TA_PROC:-/proc}"
DTO="${TA_DEST_TIMEOUT:-60}"
REAL=0

usage() { echo "usage: transcript-archive.sh [--real]   (dry run is the default)" >&2; exit 2; }
while [ $# -gt 0 ]; do case "$1" in --real) REAL=1; shift;; --dry-run) REAL=0; shift;; -h|--help) usage;; *) usage;; esac; done
for v in "$MINB" "$QUIET" "$MAXLAG" "$MINFREE" "$DTO"; do [[ "$v" =~ ^[0-9]+$ ]] || { echo "transcript-archive: a numeric setting is not a whole number: $v" >&2; exit 2; }; done
[[ "$HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || { echo "transcript-archive: no usable host name" >&2; exit 2; }
DEST="${TA_DEST:-$(python3 -I "$ROOT/scripts/lib/config_merge.py" "${TA_CONFIG:-$ROOT/config.json}" 2>/dev/null | jq -r '.transcriptArchive.dest // empty' 2>/dev/null)}"
[ -n "$DEST" ] || { echo "transcript-archive: no archive destination (TA_DEST, or .transcriptArchive.dest in this host's overlay): nothing done" >&2; exit 2; }
SAFE='^[A-Za-z0-9._-]+$'

# The destination: host:/abs (over ssh) or /abs (here).
if [[ "$DEST" == *:* ]]; then RHOST=${DEST%%:*}; DPATH=${DEST#*:}; else RHOST=""; DPATH=$DEST; fi
[[ "$DPATH" == /* ]] || { echo "transcript-archive: the destination path must be absolute: $DEST" >&2; exit 2; }
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10)
at_dest() {   # one shell command at the destination, bounded
  if [ -n "$RHOST" ]; then timeout -k 5 "$DTO" "${SSH[@]}" -n "$RHOST" "$1" < /dev/null
  else timeout -k 5 "$DTO" bash -c "$1" < /dev/null; fi
}
q() { printf '%q' "$1"; }

mkdir -p "$(dirname "$LOCK")" 2>/dev/null
exec 9>>"$LOCK" || { echo "transcript-archive: cannot open the lock $LOCK" >&2; exit 1; }
flock -n 9 || { echo "transcript-archive: another run holds $LOCK" >&2; exit 75; }

say() { printf '%s\n' "$*"; }
nkeep=0; nwould=0; ndone=0; nfail=0; rc=0
mb() { echo $(( ($1 + 1048575) / 1048576 )); }

# ── candidates ────────────────────────────────────────────────────────────────
[ -d "$SRC" ] && [ ! -L "$SRC" ] || { say "transcript-archive: no transcript dir $SRC: nothing done"; exit 0; }
cands=$(mktemp "${TMPDIR:-/tmp}/ta-cands.XXXXXX") || exit 1
mine=$(mktemp "${TMPDIR:-/tmp}/ta-mine.XXXXXX") || exit 1
osum=$(mktemp "${TMPDIR:-/tmp}/ta-osum.XXXXXX") || exit 1
trap 'rm -f "$cands" "$mine" "$osum"' EXIT
( cd "$SRC" && find . -mindepth 2 -maxdepth 2 -type f -name '*.jsonl' -size +"$((MINB - 1))"c -printf '%s %P\0' ) > "$cands" 2>/dev/null
# a symlink at a candidate's place is never followed: -type f above already leaves it out

# ── origin: only this host's own files can move ───────────────────────────────
declare -A OWN=()
origin_ok=1
if [ "$ORIGIN" = off ]; then
  while IFS= read -r -d '' rec; do OWN["${rec#* }"]=1; done < "$cands"
else
  # shellcheck disable=SC2086
  if $ORIGIN_CMD --last-writer --src "$SRC" --summary "$osum" < "$cands" > "$mine" 2>/dev/null; then
    mode=$(sed -n 's/^mode=\([a-z]*\).*/\1/p' "$osum")
    case "$mode" in
      syncthing|nosync|nofolder) while IFS= read -r -d '' rec; do OWN["${rec#* }"]=1; done < "$mine" ;;
      *) origin_ok=0 ;;
    esac
  else origin_ok=0; fi
fi
if [ "$origin_ok" = 0 ]; then say "transcript-archive: Syncthing could not say which transcripts are this host's ($(head -c 200 "$osum" 2>/dev/null | tr -d '\n')): nothing moves"; rc=1; fi

# ── who is live ───────────────────────────────────────────────────────────────
live_sids() {   # every session id that must not move, one per line; non-zero when the registry cannot be read
  local f pid sid
  for f in "$SESS"/*.json; do
    [ -f "$f" ] || continue
    pid=$(jq -r '.pid // empty' "$f" 2>/dev/null); sid=$(jq -r '.sessionId // empty' "$f" 2>/dev/null)
    [[ "$pid" =~ ^[0-9]+$ ]] && [ -n "$sid" ] && [ -d "$PROC/$pid" ] && printf 'session\t%s\n' "$sid"
  done
  [ -f "$LEADF" ] && grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$LEADF" 2>/dev/null | sed 's/^/lead\t/'
  local out
  out=$(timeout -k 2 20 "$REG" list --all 2>/dev/null) || return 1
  printf '%s\n' "$out" | awk -F'\t' 'NF >= 4 && $4 != "-" && $4 != "" { print "lane " $1 "\t" $4 }'
}
LIVE=$(live_sids); reg_ok=$?
if [ "$reg_ok" != 0 ]; then say "transcript-archive: the lane registry could not be read whole ($REG list --all): nothing moves"; rc=1; fi
why_live() { printf '%s\n' "$LIVE" | awk -F'\t' -v s="$1" '$2 == s { print $1; exit }'; }

holder() {   # a pid of this user holding $1 open, or nothing
  python3 -I - "$1" "$PROC" <<'PY'
import os, sys
t, P = os.path.realpath(sys.argv[1]), sys.argv[2]
me = os.getuid()
for p in os.listdir(P):
    if not p.isdigit():
        continue
    try:
        if os.stat(f"{P}/{p}").st_uid != me:
            continue
        for fd in os.listdir(f"{P}/{p}/fd"):
            try:
                if os.readlink(f"{P}/{p}/fd/{fd}") == t:
                    print(p); sys.exit(0)
            except OSError:
                pass
    except OSError:
        pass
PY
}

# The key must never reach a child's environment: allexport (set -a, or SHELLOPTS in the environment) would export
# it, and so would an inherited exported KEY or kq, whose export flag survives an assignment. unset drops the flag.
# xtrace (bash -x, or SHELLOPTS) would print the key's assignments and the printf that carries it: off from here on.
set +a +x; unset KEY kq
KEY=""; KEY_NUL=0
if [ -f "$PENV" ]; then
  # ONE read of the line, validated as read (xreview #601 r2): $( ) would drop a NUL silently, so the value never
  # passes through it. read -d '' stops at a NUL (status 0); a line without one runs to its end (status 1).
  if IFS= read -r -d '' KEY < <(sed -n 's/^PALACE_API_KEY=//p' "$PENV" 2>/dev/null | head -n 1); then KEY_NUL=1; fi
  KEY=${KEY%$'\n'}
fi
palace() {   # "drawers lag" for path $1, or a reason on stderr and non-zero
  local js kq
  [ "$KEY_NUL" = 0 ] || { echo "the palace key in $PENV holds a control character" >&2; return 1; }
  [ -n "$KEY" ] || { echo "no palace key in $PENV" >&2; return 1; }
  [ -n "$PURL" ] || { echo "no palace URL (PALACE_DAEMON_URL)" >&2; return 1; }
  [[ "$KEY" != *[[:cntrl:]]* ]] || { echo "the palace key in $PENV holds a control character" >&2; return 1; }
  # The key never goes in curl's argv (ps shows argv to every user): it is a curl config on stdin (`-K -`), written by
  # printf, a builtin, so no process carries it in argv either. In a quoted config value \ and " are escaped.
  # -q first: no default curlrc is read, whose trace-ascii or extra URL would carry the header elsewhere (r2).
  kq=${KEY//\\/\\\\}; kq=${kq//\"/\\\"}
  js=$(printf 'header = "X-API-Key: %s"\n' "$kq" | curl -q -s -f -G --max-time 30 -K - --data-urlencode "path=$1" "$PURL/status/source" 2>/dev/null) \
    || { echo "the palace daemon did not answer" >&2; return 1; }
  jq -r '"\(.drawers // "x") \(.lag_s // "x")"' <<<"$js" 2>/dev/null || { echo "the palace answer is not JSON" >&2; return 1; }
}

free_kb() {   # free KB at the archive (nearest existing dir), or non-zero
  at_dest "p=$(q "$DPATH"); while [ ! -e \"\$p\" ]; do p=\$(dirname \"\$p\"); done; df -Pk -- \"\$p\" | awk 'NR==2 { print \$4 }'" 2>/dev/null
}
dsha() { at_dest "if [ -f $(q "$1") ]; then sha256sum -- $(q "$1") | cut -d' ' -f1; stat -c %s -- $(q "$1"); else echo none; fi" 2>/dev/null; }

keep() { say "keep $1: $2"; nkeep=$((nkeep + 1)); }
now=$(date +%s)

while IFS= read -r -d '' -u 3 rec; do   # the list on fd 3: nothing in the loop (ssh above all) can read it away
  size=${rec%% *}; rel=${rec#* }
  f="$SRC/$rel"; proj=${rel%%/*}; base=${rel#*/}; sid=${base%.jsonl}
  if ! [[ "$proj" =~ $SAFE && "$base" =~ $SAFE ]]; then keep "$f" "a name with characters this script does not pass to the archive"; continue; fi
  [ -n "${OWN[$rel]:-}" ] || { if [ "$origin_ok" = 1 ]; then keep "$f" "another host's transcript (by Syncthing's record): listed, never moved"; else keep "$f" "origin unknown"; fi; continue; }
  [ "$reg_ok" = 0 ] || { keep "$f" "the lane registry could not be read"; continue; }
  w=$(why_live "$sid"); [ -z "$w" ] || { keep "$f" "live ($w): listed, never touched"; continue; }
  [ -f "$f" ] && [ ! -L "$f" ] || { keep "$f" "not a plain file"; continue; }
  read -r s0 m0 < <(stat -c '%s %Y' -- "$f")
  [ $((now - m0)) -ge "$QUIET" ] || { keep "$f" "changed $(( (now - m0) / 60 )) min ago (quiet window $((QUIET / 3600)) h)"; continue; }
  h=$(holder "$f"); [ -z "$h" ] || { keep "$f" "held open by pid $h"; continue; }
  if ! pr=$(palace "$f" 2>&1); then keep "$f" "palace: $pr: not proven mined"; continue; fi
  read -r drw lag <<<"$pr"
  [[ "$drw" =~ ^[0-9]+$ ]] && [ "$drw" -gt 0 ] || { keep "$f" "palace holds 0 drawers for it (or no count: $drw): not mined"; continue; }
  [[ "$lag" =~ ^[0-9]+$ ]] && [ "$lag" -le "$MAXLAG" ] || { keep "$f" "palace mining lag ${lag}s over ${MAXLAG}s: the tail is not mined"; continue; }
  fk=$(free_kb); [[ "$fk" =~ ^[0-9]+$ ]] || { keep "$f" "free space at the archive unknown"; continue; }
  [ "$fk" -ge $(( (s0 + 1023) / 1024 + MINFREE * 1048576 )) ] || { keep "$f" "free space at the archive $((fk / 1048576)) GB, under the file + ${MINFREE} GB"; continue; }
  dfile="$DPATH/$HOST/$proj/$base"
  shown="${RHOST:+$RHOST:}$dfile"
  if [ "$REAL" = 0 ]; then say "would archive $f → $shown ($(mb "$s0") MB, $drw drawers)"; nwould=$((nwould + 1)); continue; fi

  # ── the move ──
  lsha=$(sha256sum < "$f" | cut -d' ' -f1)
  ex=$(dsha "$dfile") || { say "FAILED $f: the archive could not be read: kept"; nfail=$((nfail + 1)); continue; }
  if [ "$ex" != none ] && [ "${ex%%$'\n'*}" != "$lsha" ]; then keep "$f" "a different file is already at $shown: never overwritten"; continue; fi
  if [ "$ex" = none ]; then
    at_dest "mkdir -p -- $(q "$DPATH/$HOST/$proj")" >/dev/null 2>&1 || { say "FAILED $f: cannot make the archive dir: kept"; nfail=$((nfail + 1)); continue; }
    if [ -n "$RHOST" ]; then tgt="$RHOST:$dfile"; else tgt="$dfile"; fi
    "$RSYNC" -a --timeout=120 --rsh="ssh -o BatchMode=yes -o ConnectTimeout=10" -- "$f" "$tgt" < /dev/null >/dev/null 2>&1 \
      || { say "FAILED $f: rsync failed: kept"; nfail=$((nfail + 1)); continue; }
  fi
  got=$(dsha "$dfile")
  if [ "${got%%$'\n'*}" != "$lsha" ] || [ "${got#*$'\n'}" != "$s0" ]; then
    say "FAILED $f: the archive's sha256/size does not match this host's: kept"; nfail=$((nfail + 1)); continue
  fi
  read -r s1 m1 < <(stat -c '%s %Y' -- "$f" 2>/dev/null)
  if [ "$s1" != "$s0" ] || [ "$m1" != "$m0" ] || [ "$(sha256sum < "$f" | cut -d' ' -f1)" != "$lsha" ]; then
    say "FAILED $f: the source changed during the copy: kept"; nfail=$((nfail + 1)); continue
  fi
  LIVE=$(live_sids) || { say "FAILED $f: the lane registry could not be read again: kept"; nfail=$((nfail + 1)); continue; }
  w=$(why_live "$sid"); [ -z "$w" ] || { say "FAILED $f: became live ($w) during the copy: kept"; nfail=$((nfail + 1)); continue; }
  h=$(holder "$f"); [ -z "$h" ] || { say "FAILED $f: held open by pid $h after the copy: kept"; nfail=$((nfail + 1)); continue; }
  mk="$f.archived"; tmk="$SRC/$proj/.$base.archived.tmp"
  printf 'archived %s by %s to %s sha256 %s size %s drawers %s\n' "$(date -Is)" "$HOST" "$shown" "$lsha" "$s0" "$drw" > "$tmk" \
    && mv -f -- "$tmk" "$mk" || { say "FAILED $f: the marker could not be written: kept"; nfail=$((nfail + 1)); continue; }
  # The removal (Flow fa909e8d, xreview #601 r1 point 4): a writer appending after the checks above would lose its bytes to
  # a plain rm. So the source is renamed aside in its own directory (atomic: a new open of the path no longer reaches it),
  # nothing may hold the aside copy open, and it must still be the bytes the archive holds; only then is it unlinked. Any
  # mismatch puts it back (never over a new file at the path), drops the marker, and fails the file.
  aside="$SRC/$proj/.$base.removing.$$"
  mv -n -T -- "$f" "$aside" 2>/dev/null && [ -f "$aside" ] && [ ! -e "$f" ] \
    || { rm -f -- "$mk"; say "FAILED $f: copied, but the source could not be renamed aside for removal: kept, marker dropped"; nfail=$((nfail + 1)); continue; }
  h=$(holder "$aside")
  read -r s2 m2 < <(stat -c '%s %Y' -- "$aside" 2>/dev/null)
  if [ -n "$h" ] || [ "$s2" != "$s0" ] || [ "$m2" != "$m0" ] || [ "$(sha256sum < "$aside" | cut -d' ' -f1)" != "$lsha" ]; then
    rm -f -- "$mk"
    if mv -n -T -- "$aside" "$f" 2>/dev/null && [ ! -e "$aside" ]; then
      say "FAILED $f: the source changed after the check${h:+ (held open by pid $h)}: put back, marker dropped"
    else
      say "FAILED $f: the source changed after the check, and a new file is at its path: the old bytes are kept at $aside"
    fi
    nfail=$((nfail + 1)); continue
  fi
  rm -f -- "$aside" || { say "FAILED $f: copied and marked, but the source could not be removed (it is at $aside)"; nfail=$((nfail + 1)); continue; }
  say "archived $f → $shown ($(mb "$s0") MB, sha256 ${lsha:0:12}…)"; ndone=$((ndone + 1))
done 3< "$cands"

[ "$nfail" -eq 0 ] || rc=1
if [ "$REAL" = 1 ]; then say "transcript-archive: $ndone archived, $nkeep kept, $nfail failed (real run on $HOST)"
else say "transcript-archive: $nwould would be archived, $nkeep kept (dry run on $HOST; --real moves them)"; fi
exit "$rc"
