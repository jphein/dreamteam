#!/usr/bin/env bash
# dreamteam — weekly git bundles of the repos on the local-only allowlist (issue 372; docs/CHECKS.md unpushed-commits).
#
#   unpushed-bundle.sh        bundle every listed repo, one at a time
#
# `.git` never syncs, so a repo that is local-only by decision has ONE copy of its history. For each repo on
# ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv} (either kind; list rules in
# scripts/lib/unpushed_allowlist.py; a refused line is logged and skipped):
#   git bundle create --all → a temp file in the script's own directory $DEST/.unpushed-bundle-tmp → `git bundle verify`
#   ON THE TEMP FILE → mv to <stem>-<YYYYMMDD>.bundle. Only a verified bundle ever has a final name, and a previous
#   verified bundle of the same day is replaced only by a verified one. A bundle that does not verify, or whose rename
#   fails, is deleted and logged `failed`; the run then exits 1.
#   <stem> = <directory name>-<32 hex = 128 bits of sha256 of the repo's canonical path>. The OWNER of a stem is recorded
#   in $DEST/<stem>.path (the canonical path, made exclusively the first time). A stem whose record names another path,
#   or that has bundles and no record, is a failure `failed owner`: nothing is written, replaced or pruned for it.
#   A bundle larger than ${DREAMTEAM_BUNDLE_MAX_MB:-200} MB is NOT kept: `held (size)`, named in the log and its stem in
#   $STATE/unpushed-bundle.held (rewritten every run, the CHECK reads it); a held list that cannot be published is a failure.
#   The TWO newest bundles per stem are kept: only files named exactly <stem>-<8 digits>.bundle.
#   A repo with no commit is skipped.
# Nothing is trusted from the reader (scripts/lib/unpushed_allowlist.py): every decoded record (path, reason, kind, stem)
# is checked again here before any file is touched: absolute, canonical, under a root, a plain directory name, the stem
# grammar and the stem RECOMPUTED from the path. A record that fails is logged `refused record` and fails the run; a
# stream that stops inside a record is a failure `malformed`.
# Temp files: only in $DEST/.unpushed-bundle-tmp (0700, ours, never a symlink); a killed run's files are swept from there
# at the next run and nowhere else; no other file name in $DEST is ever matched or removed.
# Dir:   ${DREAMTEAM_BUNDLE_DIR:-~/backups/git-bundles}.   Log: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/unpushed-bundle.log
#        (one line per repo: `<UTC time> <repo> ok|held (size)|failed|skipped <bytes or reason>`).
#        The log and the lock must be plain files of ours, or the run stops (1): a symlink is refused BEFORE the open, and
#        after it the descriptor's inode must equal the name's (a swap in between is detected, not prevented).
# Roots: $DREAMTEAM_UNPUSHED_ROOTS, as the CHECK. Clock: $DREAMTEAM_NOW (epoch). Idle I/O. flock: a second run exits 75.
# Test seam: DREAMTEAM_BUNDLE_RECORDS=<file> reads the record stream from that file instead of the reader.
# Writes only the bundle dir and the state dir; nothing in a repository (git bundle reads it).
# Exit: 0 every listed repo done or held · 1 a failure · 22 bad settings · 75 another run holds the lock.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
umask 077
case "${XDG_STATE_HOME:-/}" in /*) ;; *) echo "XDG_STATE_HOME must be absolute" >&2; exit 22 ;; esac
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam"
DEST="${DREAMTEAM_BUNDLE_DIR:-$HOME/backups/git-bundles}"
MAXMB="${DREAMTEAM_BUNDLE_MAX_MB:-200}"
[[ "$MAXMB" =~ ^[0-9]{1,6}$ ]] || { echo "DREAMTEAM_BUNDLE_MAX_MB is not a number" >&2; exit 22; }
MAXMB=$((10#$MAXMB))   # base ten: bash arithmetic reads 010 as octal 8 and 08 as an error
case "$DEST" in /*) ;; *) echo "DREAMTEAM_BUNDLE_DIR must be absolute" >&2; exit 22 ;; esac
now="${DREAMTEAM_NOW:-$(date +%s)}"; [[ "$now" =~ ^[0-9]{1,12}$ ]] || now=$(date +%s)
stamp=$(date -u -d "@$now" +%Y%m%d)
mkdir -p "$STATE" "$DEST" || { echo "cannot create $STATE or $DEST" >&2; exit 1; }
LOG="$STATE/unpushed-bundle.log"

# open_plain <fd> <path>: open for append WITHOUT following a symlink; only a plain file of ours. A name that is a symlink
# (dangling or not) or a directory or another user's file is refused; a new file is made exclusively (noclobber = O_EXCL);
# and after the open the descriptor must be the very file the name now has.
open_plain() {
  local fd=$1 p=$2
  [ ! -L "$p" ] || return 1
  if [ -e "$p" ]; then [ -f "$p" ] && [ -O "$p" ] || return 1
  else ( set -o noclobber; : > "$p" ) 2>/dev/null || return 1
  fi
  eval "exec $fd>>\"\$p\"" 2>/dev/null || return 1
  [ ! -L "$p" ] && [ "$(stat -L -c %d:%i "/proc/self/fd/$fd" 2>/dev/null)" = "$(stat -c %d:%i -- "$p" 2>/dev/null)" ]
}
open_plain 8 "$LOG" || { echo "unpushed-bundle: the log is not a plain file of ours (symlink, directory or other owner): $LOG" >&2; exit 1; }
open_plain 9 "$STATE/unpushed-bundle.lock" || { echo "unpushed-bundle: the lock is not a plain file of ours" >&2; exit 1; }
flock -n 9 || { echo "unpushed-bundle: another run holds the lock" >&2; exit 75; }

pre=()
command -v ionice >/dev/null 2>&1 && pre+=(ionice -c3)
command -v nice >/dev/null 2>&1 && pre+=(nice -n 15)
logline() { printf '%s %s %s\n' "$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >&8; }
shown() { local s=${1//[[:cntrl:]]/?}; printf '%s' "${s:0:120}"; }
tmp=""; held=""; ents=""; refusals=""
cleanup() { local f; for f in "$held" "$tmp" "$ents" "$refusals"; do [ -z "$f" ] || rm -f -- "${f:?}"; done; }
trap cleanup EXIT   # every temp name this run makes
held=$(mktemp "$STATE/.unpushed-bundle.held.XXXXXX") || exit 1
ents=$(mktemp "$STATE/.unpushed-bundle.ents.XXXXXX") || exit 1
refusals=$(mktemp "$STATE/.unpushed-bundle.refused.XXXXXX") || exit 1
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE   # a caller's repository selection must not change what is bundled
export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0

# The script's own temp directory: made by us, mode 0700, never a symlink, never someone else's. Swept here, and only here.
TMPD="$DEST/.unpushed-bundle-tmp"
if [ -L "$TMPD" ] || { [ -e "$TMPD" ] && { [ ! -d "$TMPD" ] || [ ! -O "$TMPD" ]; }; }; then
  echo "unpushed-bundle: $TMPD is a symlink or not a directory of ours" >&2; exit 1
fi
[ -d "$TMPD" ] || mkdir -m 700 -- "$TMPD" 2>/dev/null
{ [ -d "$TMPD" ] && [ ! -L "$TMPD" ] && [ -O "$TMPD" ] && chmod 700 -- "$TMPD"; } 2>/dev/null \
  || { echo "unpushed-bundle: cannot make a private temp dir $TMPD" >&2; exit 1; }
find "${TMPD:?}" -mindepth 1 -maxdepth 1 -type f -delete 2>/dev/null   # a killed run's leftovers; under the lock nobody else writes here

fails=0
IFS=: read -r -a RROOTS <<< "${DREAMTEAM_UNPUSHED_ROOTS:-$HOME/Projects:$HOME/srv}"
# check_record <path> <reason> <kind> <stem>: the decoded record, judged again here. Sets rwhy.
check_record() {
  local p=$1 reason=$2 kind=$3 stem=$4 base rp r rr under=0 h
  rwhy=""
  [[ "$p" == /* ]] || { rwhy="path is not absolute"; return 1; }
  [[ "$p$reason$kind$stem" != *[[:cntrl:]]* ]] || { rwhy="a control character in the record"; return 1; }
  rp=$(realpath -m -- "$p" 2>/dev/null) && [ "$rp" = "$p" ] || { rwhy="path is not canonical"; return 1; }
  for r in "${RROOTS[@]}"; do
    [[ "$r" == /* ]] || continue
    rr=$(realpath -m -- "$r" 2>/dev/null) || continue
    [[ "$p" == "${rr%/}"/* ]] && under=1
  done
  [ "$under" = 1 ] || { rwhy="path is not under a root"; return 1; }
  base=${p##*/}
  [[ "$base" =~ ^[A-Za-z0-9_+][A-Za-z0-9._+-]*$ ]] || { rwhy="directory name is outside [A-Za-z0-9._+-] or starts with a dot or dash"; return 1; }
  [[ "$stem" =~ ^[A-Za-z0-9._+-]+-[0-9a-f]{32}$ ]] && [[ "$stem" != [.-]* ]] || { rwhy="stem grammar"; return 1; }
  h=$(printf '%s' "$p" | sha256sum | cut -c1-32)
  [ "$stem" = "$base-$h" ] || { rwhy="stem is not this path's"; return 1; }
  case "$kind" in no-remote|ahead) ;; *) rwhy="kind"; return 1 ;; esac
  return 0
}
# bundles_of <stem>: BLIST = this stem's bundle files (exactly <stem>-<8 digits>.bundle), ascending by name. A glob over the
# directory: no pipeline, so no exit status to misread. The stem was validated (no glob character in it).
bundles_of() {
  local f; BLIST=()
  shopt -s nullglob
  for f in "$DEST/$1"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].bundle; do BLIST+=("$f"); done
  shopt -u nullglob
}
# ensure_owner <stem> <repo>: the stem's owner record names this repo; written exclusively the first time.
ensure_owner() {
  local stem=$1 repo=$2 own="$DEST/$1.path" t
  [ ! -L "$own" ] || return 1
  if [ ! -e "$own" ]; then
    # bundles of this stem with no record are nobody's we can name: not adopted
    # (a bash glob, no pipeline: `ls | grep -q` under pipefail answered 141 on a big listing and adopted them)
    bundles_of "$stem"; [ "${#BLIST[@]}" = 0 ] || return 1
    t=$(mktemp "$TMPD/owner.XXXXXX") || return 1
    printf '%s\n' "$repo" > "$t" && ln -T -- "$t" "$own" 2>/dev/null
    rm -f -- "${t:?}"
  fi
  [ -f "$own" ] && [ ! -L "$own" ] && [ "$(cat -- "$own" 2>/dev/null)" = "$repo" ]
}

# NUL-separated records (path, reason, kind, stem): no byte of a path is a delimiter. A refused line is on stderr.
if [ -n "${DREAMTEAM_BUNDLE_RECORDS:-}" ]; then
  recs="$DREAMTEAM_BUNDLE_RECORDS"; erc=0
else
  python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" entries > "$ents" 2>"$refusals"; erc=$?; recs="$ents"
fi
while IFS= read -r l; do [ -n "$l" ] && logline "allowlist" "$(shown "$l")"; done < "$refusals"
[ "$erc" = 0 ] || { logline allowlist "failed (could not read the list)"; fails=1; recs=/dev/null; }

# Each record is four NUL-terminated fields. The end of the stream is checked where it happens: a read that fails with
# bytes left over is an unterminated field, and a record cut short is not a record. (Counting NULs proves neither.)
while :; do
  IFS= read -r -d '' repo; rrc=$?
  if [ "$rrc" != 0 ]; then
    [ -z "$repo" ] || { logline allowlist "failed malformed record stream (unterminated field)"; fails=$((fails+1)); }
    break
  fi
  if ! { IFS= read -r -d '' reason && IFS= read -r -d '' kind && IFS= read -r -d '' stem; }; then
    logline allowlist "failed malformed record stream (a record ends early)"; fails=$((fails+1)); break
  fi
  if ! check_record "$repo" "$reason" "$kind" "$stem"; then
    logline "record" "failed refused record ($rwhy): $(shown "$repo")"; fails=$((fails+1)); continue
  fi
  name=${repo##*/}
  if [ ! -d "$repo" ]; then logline "$name" "failed $repo is not a directory"; fails=$((fails+1)); continue; fi
  if ! git -C "$repo" rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1 </dev/null; then logline "$name" "skipped no commits"; continue; fi
  if ! ensure_owner "$stem" "$repo"; then
    logline "$name" "failed owner of $stem is not this path (or has bundles and no record): nothing written"; fails=$((fails+1)); continue
  fi
  tmp=$(mktemp "$TMPD/$stem.XXXXXX") || { tmp=""; logline "$name" "failed no temp file in $TMPD"; fails=$((fails+1)); continue; }
  if ! "${pre[@]}" git -C "$repo" bundle create "$tmp" --all >/dev/null 2>&1 9>&- </dev/null; then
    rm -f -- "${tmp:?}"; tmp=""; logline "$name" "failed bundle create"; fails=$((fails+1)); continue
  fi
  size=$(stat -c %s -- "$tmp")
  if [ "$size" -gt $(( MAXMB * 1048576 )) ]; then
    rm -f -- "${tmp:?}"; tmp=""; printf '%s\n' "$stem" >> "$held"; logline "$name" "held (size) $size"; continue
  fi
  # verify the TEMP file; only a verified bundle gets a final name
  if ! "${pre[@]}" git -C "$repo" bundle verify "$tmp" >/dev/null 2>&1 9>&- </dev/null; then
    rm -f -- "${tmp:?}"; tmp=""; logline "$name" "failed verify $size"; fails=$((fails+1)); continue
  fi
  final="$DEST/$stem-$stamp.bundle"
  if ! mv -T -f -- "${tmp:?}" "${final:?}" 2>/dev/null; then
    rm -f -- "${tmp:?}"; tmp=""; logline "$name" "failed rename $size"; fails=$((fails+1)); continue
  fi
  tmp=""
  logline "$name" "ok $size"
  # keep the two newest of this stem by the date in the name (exactly <stem>-<8 digits>.bundle, nothing else), and ALWAYS the
  # one made in this run, whatever its date (a clock behind a newer-dated older bundle must not delete what was just made)
  cur="$stem-$stamp.bundle"; kept=1; bundles_of "$stem"; i=${#BLIST[@]}
  while [ "$i" -gt 0 ]; do
    i=$((i-1)); f=${BLIST[$i]##*/}
    [ "$f" = "$cur" ] && continue
    if [ "$kept" -lt 2 ]; then kept=$((kept+1)); continue; fi
    rm -f -- "${DEST:?}/${f:?}"
  done
done < "$recs"

if mv -T -f -- "${held:?}" "${STATE:?}/unpushed-bundle.held" 2>/dev/null; then held=""
else logline "held" "list failed (could not publish $STATE/unpushed-bundle.held)"; fails=$((fails+1)); fi
[ "$fails" = 0 ]
