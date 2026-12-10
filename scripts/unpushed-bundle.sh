#!/usr/bin/env bash
# dreamteam — weekly git bundles of the repos on the local-only allowlist (issue 372; docs/CHECKS.md unpushed-commits).
#
#   unpushed-bundle.sh        bundle every listed repo, one at a time
#
# `.git` never syncs, so a repo that is local-only by decision has ONE copy of its history. For each repo on
# ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv} (either kind; list rules in
# scripts/lib/unpushed_allowlist.py; a refused line is logged and skipped):
#   git bundle create --all → a temp name in the bundle dir → mv to <repo>-<YYYYMMDD>.bundle → git bundle verify.
#   A bundle that does not verify is deleted and logged `failed`; the run then exits 1.
#   A bundle larger than ${DREAMTEAM_BUNDLE_MAX_MB:-200} MB is NOT kept: `held (size)`, named in the log and in
#   $STATE/unpushed-bundle.held (rewritten every run; the CHECK reads it and names the repo). Not a failure.
#   The TWO newest bundles per repo are kept: only files named exactly <repo>-<8 digits>.bundle for that repo.
#   A repo with no commit is skipped; two listed repos with one directory name are a failure for the second.
# Dir:   ${DREAMTEAM_BUNDLE_DIR:-~/backups/git-bundles}.   Log: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/unpushed-bundle.log
#        (one line per repo: `<UTC time> <repo> ok|held (size)|failed|skipped <bytes or reason>`).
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
exec 9>> "$STATE/unpushed-bundle.lock" || exit 1
flock -n 9 || { echo "unpushed-bundle: another run holds the lock" >&2; exit 75; }

pre=()
command -v ionice >/dev/null 2>&1 && pre+=(ionice -c3)
command -v nice >/dev/null 2>&1 && pre+=(nice -n 15)
logline() { printf '%s %s %s\n' "$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "$LOG"; }
held=$(mktemp "$STATE/.unpushed-bundle.held.XXXXXX") || exit 1
tmp=""
trap 'rm -f -- "$held" "$tmp"' EXIT
export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0

fails=0
declare -A seen=()
refusals=$(mktemp "$STATE/.unpushed-bundle.refused.XXXXXX") || exit 1
entries=$(python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" entries 2>"$refusals")
erc=$?
while IFS= read -r l; do [ -n "$l" ] && logline "allowlist" "$l"; done < "$refusals"; rm -f -- "$refusals"
[ "$erc" = 0 ] || { logline allowlist "failed (could not read the list)"; fails=1; entries=""; }

while IFS=$'\t' read -r repo _; do
  [ -n "$repo" ] || continue
  name=$(basename -- "$repo")
  if [ -n "${seen[$name]:-}" ]; then logline "$name" "failed name collides with ${seen[$name]}"; fails=$((fails+1)); continue; fi
  seen[$name]=$repo
  if [ ! -d "$repo" ]; then logline "$name" "failed $repo is not a directory"; fails=$((fails+1)); continue; fi
  if ! git -C "$repo" rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1 </dev/null; then logline "$name" "skipped no commits"; continue; fi
  tmp=$(mktemp "$DEST/.$name-$stamp.tmp.XXXXXX") || { logline "$name" "failed no temp file in $DEST"; fails=$((fails+1)); continue; }
  if ! "${pre[@]}" git -C "$repo" bundle create "$tmp" --all >/dev/null 2>&1 9>&- </dev/null; then
    rm -f -- "$tmp"; tmp=""; logline "$name" "failed bundle create"; fails=$((fails+1)); continue
  fi
  size=$(stat -c %s -- "$tmp")
  if [ "$size" -gt $(( MAXMB * 1048576 )) ]; then
    rm -f -- "$tmp"; tmp=""; printf '%s\n' "$name" >> "$held"; logline "$name" "held (size) $size"; continue
  fi
  final="$DEST/$name-$stamp.bundle"
  mv -T -f -- "$tmp" "$final"; tmp=""
  if ! "${pre[@]}" git -C "$repo" bundle verify "$final" >/dev/null 2>&1 9>&- </dev/null; then
    rm -f -- "$final"; logline "$name" "failed verify $size"; fails=$((fails+1)); continue
  fi
  logline "$name" "ok $size"
  # keep the two newest: exactly <name>-<8 digits>.bundle, nothing else
  n=0
  while IFS= read -r f; do
    n=$((n+1)); [ "$n" -gt 2 ] && rm -f -- "$DEST/$f"
  done < <(ls -1 -- "$DEST" | grep -x -E "$(printf '%s' "$name" | sed 's/[][\.*^$+?(){}|/]/\\&/g')-[0-9]{8}\.bundle" | sort -r)
done <<< "$entries"

mv -T -f -- "$held" "$STATE/unpushed-bundle.held" 2>/dev/null || true
[ "$fails" = 0 ]
