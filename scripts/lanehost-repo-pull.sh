#!/usr/bin/env bash
# dreamteam — keep a lane host's whitelisted ~/Projects clones at their origin's default branch, by git only, and say
# so in one CHECK line (Sen 2026-12-15 11:45; Flow a7ee39d4).
#
# Why. On the lane hosts (gpu0, gpu1, serialhub) the Syncthing `projects` folder is PAUSED by design (sync
# replacement, phase 1, docs/superpowers/specs/2026-11-17-sync-replacement-design.md): each host keeps plain clones
# of the few repos its ~/Projects/.stignore whitelists. Nothing moved those clones, so on 12-15 gpu0 and gpu1 sat
# 2-360 commits behind (heavy-run.sh without --probe or the FIFO queue). And a paused folder reads, through
# /rest/db/status, as state "" with every count 0, which looks like "in sync": the line below names the folder's own
# paused flag instead (TOOLING-FRICTION 2026-12-15, dreamteam 5a8126b).
#
#   lanehost-repo-pull.sh            one pass: for every whitelisted clone, fetch, then merge --ff-only; one CHECK line
#
# The one rule: nothing local is ever discarded. A clone is moved only by `git merge --ff-only` to its origin's
# default branch, and only when it is on that branch with no change to a tracked file. Anything else is REFUSED:
# it is left exactly as it is, one line naming it and the reason goes to the journal, and the CHECK says how far
# behind it stays. Untracked files are left to git, which refuses the merge if one would be overwritten. A whitelist
# entry that is a symlink is skipped (it points at a clone listed under its own name, or at nothing of ours).
#
# Line (docs/CHECKS.md):
#   CHECK lanehost-repos-<host> ok   · projects folder <paused|syncing>, N clones: U updated, C current · every 10 min, owner Sen
#   CHECK …                     warn · …, R refused (name: reason, behind B), A absent[, folder state unknown] · …
#   CHECK …                     fail · <no whitelist | every fetch failed | …> · …           (unknown is never ok)
# A clone still more than LANEHOST_BEHIND_WARN commits behind after the pass (default 20) is named in the warn.
# Environment: LANEHOST_PROJECTS (default ~/Projects), LANEHOST_BEHIND_WARN, LANEHOST_FETCH_TIMEOUT (s, default 120),
# LANEHOST_ST_CONFIG (Syncthing config.xml; default ~/.local/state/syncthing/config.xml, else ~/.config/syncthing/),
# LANEHOST_ST_FOLDER (the folder id, default projects).
# Exit: 0 line published (any status) · 1 line not published · 75 another run holds the lock.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
[ "$#" -eq 0 ] || { echo "usage: lanehost-repo-pull.sh" >&2; exit 22; }

P="${LANEHOST_PROJECTS:-$HOME/Projects}"
WARN_AT="${LANEHOST_BEHIND_WARN:-20}"
FT="${LANEHOST_FETCH_TIMEOUT:-120}"
FOLDER="${LANEHOST_ST_FOLDER:-projects}"
CHECK="$(check_name lanehost-repos)"
OWNER="every 10 min, owner Sen"
export GIT_TERMINAL_PROMPT=0
say() { printf 'lanehost-repo-pull: %s\n' "$*"; }   # the journal line (stdout of the unit)

ST="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/lanehost-repo-pull"
mkdir -p -- "$ST" 2>/dev/null && [ -d "$ST" ] && [ ! -L "$ST" ] || { check_line "$CHECK" fail "no state dir" "$OWNER"; exit $?; }
exec 9>> "$ST/lock" || { check_line "$CHECK" fail "cannot open the lock" "$OWNER"; exit $?; }
flock -n 9 || { say "another run holds the lock; nothing done"; exit 75; }
trap 'check_line "$CHECK" fail "stopped before it finished (timeout or signal)" "$OWNER" >/dev/null; exit 143' TERM INT HUP

# The folder's own paused flag, from Syncthing's config API: "paused", "syncing", or "unknown" (never "in sync" by
# default). /rest/db/status is NOT used: for a paused folder it answers all zeros.
folder_state() {
  local cfg="${LANEHOST_ST_CONFIG:-}" key addr v
  if [ -z "$cfg" ]; then
    cfg="$HOME/.local/state/syncthing/config.xml"; [ -r "$cfg" ] || cfg="$HOME/.config/syncthing/config.xml"
  fi
  [ -r "$cfg" ] || { echo unknown; return; }
  key=$(sed -n 's:.*<apikey>\(.*\)</apikey>.*:\1:p' "$cfg" | head -1)
  addr=$(sed -n '/<gui /,/<\/gui>/s:.*<address>\(.*\)</address>.*:\1:p' "$cfg" | head -1)
  [ -n "$key" ] && [ -n "$addr" ] || { echo unknown; return; }
  v=$(curl --noproxy '*' -s -m 10 -H "X-API-Key: $key" "http://$addr/rest/config/folders/$FOLDER" 9>&- 2>/dev/null \
      | jq -r 'if (.paused|type) == "boolean" then (if .paused then "paused" else "syncing" end) else "unknown" end' 2>/dev/null)
  case "$v" in paused|syncing) echo "$v" ;; *) echo unknown ;; esac
}

[ -r "$P/.stignore" ] || { check_line "$CHECK" fail "no whitelist (${P/#$HOME/\~}/.stignore unreadable)" "$OWNER"; exit $?; }
mapfile -t names < <(sed -n 's:^!/\([A-Za-z0-9][A-Za-z0-9._-]*\)$:\1:p' "$P/.stignore" | grep -v -x -F .stignore)
[ "${#names[@]}" -gt 0 ] || { check_line "$CHECK" fail "the whitelist names no clone" "$OWNER"; exit $?; }

g() { timeout -k 5 "$FT" git -C "$1" "${@:2}" 9>&-; }
n=0 upd=0 cur=0 absent=0 fetched=0 refused=() far=()
refuse() { say "$name refused: $1"; refused+=("$name: $1"); }   # $name: the clone in hand
for name in "${names[@]}"; do
  d="$P/$name"
  [ -L "$d" ] && continue
  [ -e "$d" ] || { absent=$((absent+1)); continue; }
  n=$((n+1))
  if ! g "$d" rev-parse --git-dir >/dev/null 2>&1; then refuse "not a git clone"; continue; fi
  if ! g "$d" fetch -q origin 2>/dev/null; then refuse "fetch failed"; continue; fi
  fetched=$((fetched+1))
  def=$(g "$d" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null); def=${def#origin/}
  if [ -z "$def" ]; then
    def=$(g "$d" ls-remote --symref origin HEAD 2>/dev/null | sed -n 's:^ref\: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$:\1:p')
  fi
  br=$(g "$d" symbolic-ref -q --short HEAD 2>/dev/null)
  [ -n "$def" ] || { refuse "origin has no default branch"; continue; }
  behind=$(g "$d" rev-list --count "HEAD..refs/remotes/origin/$def" 2>/dev/null) || { refuse "cannot count against origin/$def"; continue; }
  if [ "$br" != "$def" ]; then refuse "on ${br:-a detached HEAD}, not $def, behind $behind"; [ "$behind" -le "$WARN_AT" ] || far+=("$name"); continue; fi
  if [ "$behind" -eq 0 ]; then cur=$((cur+1)); continue; fi
  if [ -n "$(g "$d" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    refuse "local changes to tracked files, behind $behind"; [ "$behind" -le "$WARN_AT" ] || far+=("$name"); continue
  fi
  old=$(g "$d" rev-parse --short HEAD)
  if out=$(g "$d" merge --ff-only -q "refs/remotes/origin/$def" 2>&1); then
    upd=$((upd+1)); say "$name: $old -> $(g "$d" rev-parse --short HEAD) ($behind commits)"
  else
    refuse "merge --ff-only refused ($(printf '%s' "$out" | head -1 | cut -c1-80)), behind $behind"
    [ "$behind" -le "$WARN_AT" ] || far+=("$name")
  fi
done

fs=$(folder_state)
fact="projects folder $fs, $n clones: $upd updated, $cur current"
[ "${#refused[@]}" -eq 0 ] || fact="$fact, ${#refused[@]} refused ($(IFS=';'; printf '%s' "${refused[*]}" | sed 's/;/; /g'))"
[ "$absent" -eq 0 ] || fact="$fact, $absent absent"
[ "${#far[@]}" -eq 0 ] || fact="$fact, more than $WARN_AT behind: ${far[*]}"
if [ "$n" -gt 0 ] && [ "$fetched" -eq 0 ]; then
  check_line "$CHECK" fail "every fetch failed ($fact)" "$OWNER"
elif [ "${#refused[@]}" -gt 0 ] || [ "$fs" = unknown ] || [ "$n" -eq 0 ]; then
  check_line "$CHECK" warn "$fact" "$OWNER"
else
  check_line "$CHECK" ok "$fact" "$OWNER"
fi
