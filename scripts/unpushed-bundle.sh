#!/usr/bin/env bash
# dreamteam — weekly git bundles of the repos on the local-only allowlist (issue 372; docs/CHECKS.md unpushed-commits).
#
#   unpushed-bundle.sh        bundle every listed repo, one at a time
#
# `.git` never syncs, so a repo that is local-only by decision has ONE copy of its history. For each repo on
# ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv} (either kind; list rules in
# scripts/lib/unpushed_allowlist.py; a refused line is logged and skipped):
#   git bundle create --all → a hidden temp name in the bundle dir → `git bundle verify` ON THE TEMP FILE → mv to
#   <stem>-<YYYYMMDD>.bundle. Only a verified bundle ever has a final name, and a previous verified bundle of the same
#   day is replaced only by a verified one (a failed or killed run leaves it as it was). A bundle that does not verify,
#   or whose rename fails, is deleted and logged `failed`; the run then exits 1.
#   <stem> = <directory name>-<first 8 hex of sha256 of the repo's canonical path>: two listed repos with one directory
#   name never share a name, and a listed path that changes never takes over another repo's bundles.
#   A bundle larger than ${DREAMTEAM_BUNDLE_MAX_MB:-200} MB is NOT kept: `held (size)`, named in the log and its stem in
#   $STATE/unpushed-bundle.held (rewritten every run; the CHECK reads it and names the repo). Not a failure.
#   The TWO newest bundles per stem are kept: only files named exactly <stem>-<8 digits>.bundle.
#   A repo with no commit is skipped. A killed run's hidden temp file (.<stem>-<date>.tmp.<6 chars>) is swept next run.
# Dir:   ${DREAMTEAM_BUNDLE_DIR:-~/backups/git-bundles}.   Log: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/unpushed-bundle.log
#        (one line per repo: `<UTC time> <repo> ok|held (size)|failed|skipped <bytes or reason>`).
#        The log and the lock are opened without following a symlink and must be plain files of ours, or the run stops (1).
# Roots: $DREAMTEAM_UNPUSHED_ROOTS, as the CHECK. Clock: $DREAMTEAM_NOW (epoch). Idle I/O. flock: a second run exits 75.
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
tmp=""; held=""; ents=""; refusals=""
trap 'rm -f -- "$held" "$tmp" "$ents" "$refusals"' EXIT   # every temp name this run makes
held=$(mktemp "$STATE/.unpushed-bundle.held.XXXXXX") || exit 1
ents=$(mktemp "$STATE/.unpushed-bundle.ents.XXXXXX") || exit 1
refusals=$(mktemp "$STATE/.unpushed-bundle.refused.XXXXXX") || exit 1
export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0

# A run that was killed leaves its hidden temp bundle; under the lock nobody else is writing one.
shopt -s nullglob
for f in "$DEST"/.*.tmp.??????; do [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] && rm -f -- "$f"; done
shopt -u nullglob

fails=0
# NUL-separated records (path, reason, kind, stem): no byte a path can hold is a delimiter. A refused line is on stderr.
python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" entries > "$ents" 2>"$refusals"
erc=$?
while IFS= read -r l; do [ -n "$l" ] && logline "allowlist" "$l"; done < "$refusals"
[ "$erc" = 0 ] || { logline allowlist "failed (could not read the list)"; fails=1; : > "$ents"; }

while IFS= read -r -d '' repo && IFS= read -r -d '' _ && IFS= read -r -d '' _ && IFS= read -r -d '' stem; do
  name=$(basename -- "$repo")
  if [ ! -d "$repo" ]; then logline "$name" "failed $repo is not a directory"; fails=$((fails+1)); continue; fi
  if ! git -C "$repo" rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1 </dev/null; then logline "$name" "skipped no commits"; continue; fi
  tmp=$(mktemp "$DEST/.$stem-$stamp.tmp.XXXXXX") || { tmp=""; logline "$name" "failed no temp file in $DEST"; fails=$((fails+1)); continue; }
  if ! "${pre[@]}" git -C "$repo" bundle create "$tmp" --all >/dev/null 2>&1 9>&- </dev/null; then
    rm -f -- "$tmp"; tmp=""; logline "$name" "failed bundle create"; fails=$((fails+1)); continue
  fi
  size=$(stat -c %s -- "$tmp")
  if [ "$size" -gt $(( MAXMB * 1048576 )) ]; then
    rm -f -- "$tmp"; tmp=""; printf '%s\n' "$stem" >> "$held"; logline "$name" "held (size) $size"; continue
  fi
  # verify the TEMP file; only a verified bundle gets a final name
  if ! "${pre[@]}" git -C "$repo" bundle verify "$tmp" >/dev/null 2>&1 9>&- </dev/null; then
    rm -f -- "$tmp"; tmp=""; logline "$name" "failed verify $size"; fails=$((fails+1)); continue
  fi
  final="$DEST/$stem-$stamp.bundle"
  if ! mv -T -f -- "$tmp" "$final" 2>/dev/null; then
    rm -f -- "$tmp"; tmp=""; logline "$name" "failed rename $size"; fails=$((fails+1)); continue
  fi
  tmp=""
  logline "$name" "ok $size"
  # keep the two newest of this stem: exactly <stem>-<8 digits>.bundle, nothing else
  n=0
  while IFS= read -r f; do
    n=$((n+1)); [ "$n" -gt 2 ] && rm -f -- "$DEST/$f"
  done < <(ls -1 -- "$DEST" | grep -x -E "$(printf '%s' "$stem" | sed 's/[][\.*^$+?(){}|/]/\\&/g')-[0-9]{8}\.bundle" | sort -r)
done < "$ents"

mv -T -f -- "$held" "$STATE/unpushed-bundle.held" 2>/dev/null && held=""
[ "$fails" = 0 ]
