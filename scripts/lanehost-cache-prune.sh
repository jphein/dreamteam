#!/usr/bin/env bash
# dreamteam — weekly cache prune on a lane host (gpu0, gpu1, serialhub), one CHECK line (Sen 2026-12-24 13:42,
# Flow 20e1c2e9: serialhub read 9.8 GB free and heavy-run's 10 GB floor refused every gate).
#
#   lanehost-cache-prune.sh            dry run: measure, decide, remove nothing, call no tool that frees anything
#   lanehost-cache-prune.sh --commit   prune: the caches through their own tools, then each eligible clone
#
# Caches (every one regenerable by its tool): `go clean -cache`, `uv cache prune` (keeps what is still referenced),
# `pip3 cache purge`, `npm cache verify` (drops only garbage). A tool not installed is skipped; one that fails is a
# warn and is named.
#
# pytest run dirs: PRUNE_PYTEST (default ~/.cache/pytest)/<repo>/run-<pid>-<epoch>, a basetemp a killed run left behind,
# removed when started more than a day ago, its pid not alive, nothing holding it (read again just before the removal).
#
# Clones: each direct entry of the work dir (PRUNE_WT, default ~/srv/wt). An entry is removed ONLY when every one of
# these holds, checked in this order (the first that fails is the reason it is kept, and the line counts reasons):
#   a git clone   a real directory (not a symlink) holding a .git DIRECTORY (a worktree's .git file points into
#                 another repo, whose metadata a removal would orphan: never touched)
#   keep          not listed in PRUNE_KEEP (default ~/.config/lanehost-cache-prune/keep: one absolute path a line)
#   lane          not a registered lane's cwd, not holding one, not inside one (`lane-registry.sh list --all`)
#   busy          no process has its cwd, root or an open file inside it (read from /proc)
#   recent        nothing inside, .git included, was modified in the last PRUNE_DAYS days (default 14)
#   in progress   no merge, rebase, cherry-pick, revert or bisect in progress
#   dirty         `git status --porcelain` is empty: no change and no untracked file (ignored files do not count)
#   stash         no stash entry
#   unpushed      after `git fetch --prune` from every remote (bounded), HEAD and every local branch and tag are
#                 contained in a remote-tracking ref that still exists: a commit only a deleted branch held is kept
# So a removed clone is a copy of what its remotes hold. Just before the removal the dirty, stash, in-progress and
# busy checks run again; a change in between keeps the clone. Anything that is not a git clone (logs, *.out, plain
# dirs) is never touched, only counted. Nothing here deletes outside the work dir, and the work dir itself must be a
# real directory (a symlink is refused).
#
# The line: `CHECK lanehost-cache-prune-<host> ok|warn|fail · <what was done> · weekly, owner realmwatch lane`.
# warn: free space on / (PRUNE_ROOT_PATH) under PRUNE_WARN_GIB (default 15) GiB after the prune, or a tool or a removal
# failed. fail: free space could not be read, the work dir is missing or not a real directory, or an input is bad.
# CHECK gate-host-disk (teamclaude) keeps its own warn under 25 G and fail under 10 G; this line is the prune's.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib/check-line.sh"
CHECK="$(check_name lanehost-cache-prune)"
OWNER="weekly, owner realmwatch lane"
commit=0
case "${1-}" in --commit) commit=1 ;; "") ;; *) check_line "$CHECK" fail "usage: lanehost-cache-prune.sh [--commit]" "$OWNER"; exit 22 ;; esac

WT="${PRUNE_WT:-$HOME/srv/wt}" KEEP="${PRUNE_KEEP:-$HOME/.config/lanehost-cache-prune/keep}"
days="${PRUNE_DAYS:-14}" floor="${PRUNE_WARN_GIB:-15}" rootp="${PRUNE_ROOT_PATH:-/}"
PYT="${PRUNE_PYTEST:-$HOME/.cache/pytest}"
[[ "$days" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$days))" -ge 1 ] || { check_line "$CHECK" fail "PRUNE_DAYS is not a number of days (1 to 9999); nothing removed" "$OWNER"; exit 1; }
[[ "$floor" =~ ^[0-9]{1,6}$ ]] || { check_line "$CHECK" fail "PRUNE_WARN_GIB is not a number (1 to 6 digits); nothing removed" "$OWNER"; exit 1; }
days=$((10#$days)) floor=$((10#$floor))
[ -d "$WT" ] && [ ! -L "$WT" ] || { check_line "$CHECK" fail "work dir $WT is missing or not a real directory; nothing removed" "$OWNER"; exit 1; }
WT=$(cd -P -- "$WT" && pwd -P) || { check_line "$CHECK" fail "work dir not readable; nothing removed" "$OWNER"; exit 1; }
export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0   # a status never rewrites the index (and so never touches an mtime)

free_bytes() {   # free bytes on $rootp, or nothing when df fails or says something that is not a number
  local out a
  out=$(df -P -B1 -- "$rootp" 2>/dev/null) || return 1
  a=$(printf '%s\n' "$out" | awk 'NR == 2 { print $4 }')
  [[ "$a" =~ ^[0-9]{1,18}$ ]] || return 1
  printf '%s' "$((10#$a))"
}
gib() { awk -v b="$1" 'BEGIN { printf "%.1f", int(b / 1073741824 * 10) / 10 }'; }   # rounds DOWN: never shows more

# --- which entries does a process hold? (cwd, root or an open fd under the work dir) -------------------------------
declare -A held=()
for p in /proc/[0-9]*; do
  for l in "$p/cwd" "$p/root" "$p"/fd/*; do
    t=$(readlink -- "$l" 2>/dev/null) || continue
    case "$t" in "$WT"/*) r=${t#"$WT"/}; held["${r%%/*}"]=1 ;; esac
  done
done
declare -A keep=()
# the lead's clones are never pruned, whatever their state (Sen 2026-12-24 15:07); PRUNE_KEEP adds the host's own
for k in realm-cloud-lead rc-conf claude-config pbx-deploy keep-j5; do keep["$WT/$k"]=1; done
if [ -f "$KEEP" ] && [ ! -L "$KEEP" ]; then
  while IFS= read -r k || [ -n "$k" ]; do [ -n "$k" ] && keep["${k%/}"]=1; done < "$KEEP"
fi
# every registered lane's cwd, of any host, is kept too (Sen 2026-12-24 15:07): `lane-registry.sh list --all`, whose
# directory ~/.claude syncs to the lane hosts (PRUNE_LANES: a file holding that output, for tests). A clone holding a
# lane's cwd, or inside one, stays. Unknown is never ok (srv_wt_stale.py's rule): a registry that cannot be read, or a
# record that is not six tab-separated fields of the registry's form, is a fail with nothing removed. A cwd that no
# longer exists protects nothing.
if [ -n "${PRUNE_LANES-}" ]; then lanes=$(cat -- "$PRUNE_LANES" 2>/dev/null); lrc=$?
else lanes=$(timeout -k 5 60 bash "$ROOT/scripts/lane-registry.sh" list --all < /dev/null 2>/dev/null); lrc=$?; fi
[ "$lrc" = 0 ] || { check_line "$CHECK" fail "the lane registry could not be read (rc $lrc): a lane's cwd would not be protected; nothing removed" "$OWNER"; exit 1; }
bad=$(printf '%s\n' "$lanes" | awk -F'\t' 'NF && (NF != 6 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ || ($3 != "yes" && $3 != "no") || $5 !~ /^\/[A-Za-z0-9_.\/ +@-]*$/) { n++ } END { print n + 0 }')
[ "$bad" = 0 ] || { check_line "$CHECK" fail "the lane registry has $bad record(s) not of its form: a lane's cwd would not be protected; nothing removed" "$OWNER"; exit 1; }
lane_cwds=()
while IFS= read -r c; do
  [ -n "$c" ] || continue
  c=$(realpath -e -- "$c" 2>/dev/null) || continue
  lane_cwds+=("$c")
done < <(printf '%s\n' "$lanes" | awk -F'\t' 'NF == 6 { print $5 }')
lane_holds() { local c; for c in ${lane_cwds[@]+"${lane_cwds[@]}"}; do
  [ "$c" = / ] || [ "$c" = "$1" ] || [[ "$c" == "$1"/* ]] || [[ "$1" == "$c"/* ]] && return 0; done; return 1; }

# recent: a work-tree file (any, .git excluded) or a file a person's own git work writes (HEAD, index, logs/HEAD,
# refs/heads/…) newer than the cut. Never what a fetch writes (FETCH_HEAD, refs/remotes, packed-refs, objects): this
# script fetches, and its own fetch must not make a clone look used next week. A find that fails counts as recent.
recent() { local d="$1" g="$1/.git" out
  out=$(ionice -c3 nice -n 15 find "$d" -path "$g" -prune -o -newermt "@$cut" -print -quit 2>/dev/null) || return 0
  [ -z "$out" ] || return 0
  out=$(ionice -c3 nice -n 15 find "$g/HEAD" "$g/index" "$g/logs/HEAD" "$g/refs/heads" -newermt "@$cut" -print -quit 2>/dev/null)
  [ -n "$out" ]; }
inprogress() { local g="$1/.git"; [ -e "$g/MERGE_HEAD" ] || [ -e "$g/rebase-merge" ] || [ -e "$g/rebase-apply" ] \
  || [ -e "$g/CHERRY_PICK_HEAD" ] || [ -e "$g/REVERT_HEAD" ] || [ -e "$g/BISECT_LOG" ]; }
dirty() { local s; s=$(git -C "$1" status --porcelain --untracked-files=all 2>/dev/null) || return 0; [ -n "$s" ]; }
stashed() { local s; s=$(git -C "$1" stash list 2>/dev/null) || return 0; [ -n "$s" ]; }
busy_now() { local p l t; for p in /proc/[0-9]*; do for l in "$p/cwd" "$p/root" "$p"/fd/*; do
  t=$(readlink -- "$l" 2>/dev/null) || continue; case "$t" in "$1"|"$1"/*) return 0 ;; esac; done; done; return 1; }
unpushed() {   # 0 (true) when anything local is not held by a remote-tracking ref that still exists
  local d="$1" r c
  [ -n "$(git -C "$d" remote 2>/dev/null)" ] || return 0
  for r in $(git -C "$d" remote 2>/dev/null); do
    timeout -k 5 120 git -C "$d" fetch -q --prune --no-tags "$r" < /dev/null > /dev/null 2>&1 || return 0
  done
  c=$(git -C "$d" rev-parse -q --verify HEAD^{commit} 2>/dev/null) || return 0
  [ -n "$(git -C "$d" for-each-ref --contains "$c" refs/remotes 2>/dev/null)" ] || return 0
  [ -z "$(git -C "$d" log --oneline --branches --tags --not --remotes -n 1 2>/dev/null)" ] || return 0
  return 1
}

declare -A why=()
clones=0 eligible=() notclone=0
cut=$(( $(date +%s) - days * 86400 ))
for e in "$WT"/* "$WT"/.[!.]*; do
  [ -e "$e" ] || [ -L "$e" ] || continue
  n=${e##*/}
  if [ -L "$e" ] || [ ! -d "$e" ] || [ ! -d "$e/.git" ] || [ -L "$e/.git" ]; then notclone=$((notclone+1)); continue; fi
  clones=$((clones+1))
  if [ -n "${keep[$e]-}" ]; then r=keep
  elif lane_holds "$e"; then r=lane
  elif [ -n "${held[$n]-}" ]; then r=busy
  elif recent "$e"; then r=recent
  elif inprogress "$e"; then r="in progress"
  elif dirty "$e"; then r=dirty
  elif stashed "$e"; then r=stash
  elif unpushed "$e"; then r=unpushed
  else eligible+=("$e"); continue; fi
  why[$r]=$(( ${why[$r]-0} + 1 ))
done

# pytest run dirs (Flow 20e1c2e9 names pytest): a suite's per-run basetemp `<PYT>/<repo>/run-<pid>-<epoch>` (realmwatch's
# conftest) is removed at the run's end, so one left behind is from a killed run. It goes when it started more than a day
# ago, its pid is not alive and no process holds anything in it. Anything else under PYT, a symlink at any level, is
# never touched.
py_eligible=()
if [ -d "$PYT" ] && [ ! -L "$PYT" ]; then
  now=$(date +%s)
  for r in "$PYT"/*/run-*; do
    [ -d "$r" ] && [ ! -L "$r" ] && [ ! -L "${r%/*}" ] || continue
    [[ "${r##*/}" =~ ^run-([0-9]{1,9})-([0-9]{9,11})$ ]] || continue
    [ $(( now - 10#${BASH_REMATCH[2]} )) -ge 86400 ] || continue
    [ ! -e "/proc/$((10#${BASH_REMATCH[1]}))" ] || continue
    busy_now "$r" && continue
    py_eligible+=("$r")
  done
fi
kept=""
for r in keep lane busy recent "in progress" dirty stash unpushed; do [ -z "${why[$r]-}" ] || kept+="${kept:+, }$r ${why[$r]}"; done
kept=${kept:-none}
warn=0 done_txt="" failed=""
if [ "$commit" = 1 ]; then
  for t in "go clean -cache" "uv cache prune" "pip3 cache purge" "npm cache verify"; do
    cmd=${t%% *}
    command -v "$cmd" > /dev/null 2>&1 || continue
    # shellcheck disable=SC2086  # the verbs are fixed words above
    timeout -k 10 1800 nice -n 15 ionice -c3 $t < /dev/null > /dev/null 2>&1 || failed+="${failed:+, }$cmd failed"
  done
  removed=0 rm_kb=0
  for e in "${eligible[@]}"; do
    [ -z "${PRUNE_TEST_HOOK_BEFORE_RM-}" ] || bash -c "$PRUNE_TEST_HOOK_BEFORE_RM" _ "$e"
    if inprogress "$e" || dirty "$e" || stashed "$e" || busy_now "$e"; then why[changed]=$(( ${why[changed]-0} + 1 )); continue; fi
    kb=$(du -sk -- "$e" 2>/dev/null | cut -f1)
    head=$(git -C "$e" rev-parse --short HEAD 2>/dev/null) ref=$(git -C "$e" for-each-ref --contains HEAD --format='%(refname:short)%09%(symref)' refs/remotes 2>/dev/null | awk -F'\t' '$2 == "" { print $1; exit }')   # origin/HEAD is a symref, short name "origin": name the branch
    if rm -rf -- "$e" 2>/dev/null && [ ! -e "$e" ]; then removed=$((removed+1)); rm_kb=$((rm_kb + ${kb:-0}))
      printf 'removed %q (%s KiB, HEAD %s, held by %s)\n' "$e" "${kb:-?}" "${head:-?}" "${ref:-?}"
    else failed+="${failed:+, }removing ${e##*/} failed"; fi
  done
  [ -z "${why[changed]-}" ] || kept+=", changed before removal ${why[changed]}"
  py_removed=0 py_kb=0
  for r in ${py_eligible[@]+"${py_eligible[@]}"}; do
    [[ "${r##*/}" =~ ^run-([0-9]{1,9})- ]] || continue
    pid=$((10#${BASH_REMATCH[1]}))
    if [ -e "/proc/$pid" ] || busy_now "$r"; then continue; fi
    kb=$(du -sk -- "$r" 2>/dev/null | cut -f1)
    if rm -rf -- "$r" 2>/dev/null && [ ! -e "$r" ]; then py_removed=$((py_removed+1)); py_kb=$((py_kb + ${kb:-0}))
      printf 'removed %q (%s KiB, pytest run of pid %s, gone)\n' "$r" "${kb:-?}" "$pid"
    else failed+="${failed:+, }removing pytest ${r##*/} failed"; fi
  done
  done_txt="pruned: caches by their tools; $removed clone$([ $removed = 1 ] || echo s) removed ($(gib $((rm_kb * 1024))) GiB) of ${#eligible[@]} eligible of $clones clones; $py_removed pytest run dir$([ $py_removed = 1 ] || echo s) removed ($(gib $((py_kb * 1024))) GiB)"
else
  done_txt="dry run: ${#eligible[@]} of $clones clones eligible, ${#py_eligible[@]} pytest run dir$([ ${#py_eligible[@]} = 1 ] || echo s) eligible, no cache tool called"
fi
[ -z "$failed" ] || warn=1
fb=$(free_bytes) || { check_line "$CHECK" fail "$done_txt; kept: $kept; $notclone entries not clones (untouched); free space not read on $rootp${failed:+; $failed}" "$OWNER"; exit 1; }
[ "$fb" -ge $((floor * 1073741824)) ] || warn=1
where=$([ "$rootp" = / ] && echo "root" || echo "$rootp")
st=ok; [ $warn = 0 ] || st=warn
check_line "$CHECK" "$st" "$done_txt; kept: $kept; $notclone entries not clones (untouched); $where $(gib "$fb") GiB free (warn under $floor GiB)${failed:+; $failed}" "$OWNER"
