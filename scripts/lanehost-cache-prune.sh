#!/usr/bin/env bash
# dreamteam — weekly cache prune on a lane host (gpu0, gpu1, serialhub), one CHECK line (Sen 2026-12-24 13:42,
# Flow 20e1c2e9: serialhub read 9.8 GB free and heavy-run's 10 GB floor refused every gate).
#
#   lanehost-cache-prune.sh            dry run: measure, decide, remove nothing; fetches WITHOUT --prune, calls no
#                                      cache tool
#   lanehost-cache-prune.sh --commit   prune: the caches through their own tools, then each eligible clone
#
# Caches (every one regenerable by its tool): `go clean -cache`, `uv cache prune` (keeps what is still referenced),
# `pip3 cache purge`, `npm cache verify` (drops only garbage). A tool not installed is skipped; one that fails is a
# warn and is named.
#
# pytest run dirs: PRUNE_PYTEST (default ~/.cache/pytest)/<repo>/run-<pid>-<epoch>, a basetemp a killed run left behind,
# removed when started more than a day ago, its pid not alive, nothing holding it (read again just before the removal).
#
# Clones are OPT-IN (Sen 2026-12-24 22:59, after xreview r1 on #667): only a direct entry of the work dir (PRUNE_WT,
# default ~/srv/wt) that a gate marked disposable (scripts/lanehost-mark-disposable.sh writes <clone>/.disposable:
# owner=, sha=, when=) is ever a candidate. An unmarked dir is counted and never touched. A marked clone is removed
# ONLY when every one of these holds, checked in this order (the first that fails is the reason it is kept):
#   marker        .disposable is a regular file (not a symlink) of this user, under 1 KiB, with a name, a 40-hex sha
#                 and an epoch time
#   keep          not listed in PRUNE_KEEP (default ~/.config/lanehost-cache-prune/keep) nor a lead's clone: a keep
#                 always wins over a marker
#   lane          not a registered lane's cwd, not holding one, not inside one (`lane-registry.sh list --all`)
#   busy          no process has its cwd, root or an open file inside it (read from PRUNE_PROC, default /proc)
#   recent        marked more than PRUNE_DAYS days ago (default 14) and nothing inside modified since the cut
#   moved         HEAD is still the sha the gate marked (a commit after the gate means someone worked in it)
#   worktrees     `git worktree list` names this clone only (a linked worktree anywhere would be orphaned)
#   in progress   no merge, rebase, cherry-pick, revert or bisect in progress
#   dirty         `git status --porcelain` is empty: no change and no untracked file (ignored files do not count)
#   stash         no stash entry
#   unpushed      after a bounded fetch from every remote, HEAD and every local branch and tag are contained in a
#                 remote-tracking ref; every git step must succeed (a failed one = NOT pushed)
# Just before each removal the marker, moved, worktrees, in-progress, dirty, stash, busy and unpushed checks run
# again, and every component of the path from / down must be a real directory (no symlinked ancestor) on the same
# work dir (device and inode as read at the start); a change keeps the clone. `rm --one-file-system`.
#
# Fail closed (xreview r1 finding 5): a process of this user whose links cannot be read, a work dir that cannot be
# listed, a keep file that is a symlink or unreadable, a lane cwd whose existence cannot be read: nothing is removed
# and the line says why. Git runs with hooks, fsmonitor and auto-maintenance off (finding 6).
#
# The line: `CHECK lanehost-cache-prune-<host> ok|warn|fail · <what was done> · weekly, owner realmwatch lane`.
# warn: free space on / (PRUNE_ROOT_PATH) under PRUNE_WARN_GIB (default 15) GiB after the prune, a tool or a removal
# failed, or a process could not be read. fail: free space could not be read, the work dir is missing, not a real
# directory or not readable, or an input is bad.
# CHECK gate-host-disk (teamclaude) keeps its own warn under 25 G and fail under 10 G; this line is the prune's.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib/check-line.sh"
CHECK="$(check_name lanehost-cache-prune)"
OWNER="weekly, owner realmwatch lane"
commit=0
case "${1-}" in --commit) commit=1 ;; "") ;; *) check_line "$CHECK" fail "usage: lanehost-cache-prune.sh [--commit]" "$OWNER"; exit 22 ;; esac
fail_now() { check_line "$CHECK" fail "$1; nothing removed" "$OWNER"; exit 1; }

WT="${PRUNE_WT:-$HOME/srv/wt}" KEEP="${PRUNE_KEEP:-$HOME/.config/lanehost-cache-prune/keep}"
days="${PRUNE_DAYS:-14}" floor="${PRUNE_WARN_GIB:-15}" rootp="${PRUNE_ROOT_PATH:-/}"
PYT="${PRUNE_PYTEST:-$HOME/.cache/pytest}" PROC="${PRUNE_PROC:-/proc}"
[[ "$days" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$days))" -ge 1 ] || fail_now "PRUNE_DAYS is not a number of days (1 to 9999)"
[[ "$floor" =~ ^[0-9]{1,6}$ ]] || fail_now "PRUNE_WARN_GIB is not a number (1 to 6 digits)"
days=$((10#$days)) floor=$((10#$floor))
[ -d "$WT" ] && [ ! -L "$WT" ] || fail_now "work dir $WT is missing or not a real directory"
[ -r "$WT" ] && [ -x "$WT" ] || fail_now "work dir $WT is not readable"
WT=$(cd -P -- "$WT" && pwd -P) || fail_now "work dir not readable"
WT_ID=$(stat -c '%d:%i' -- "$WT") || fail_now "work dir not readable"
export LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0   # a status never rewrites the index (nor an mtime)
# no hook, fsmonitor or automatic gc/maintenance runs from any git call here (xreview r1 finding 6)
export GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null \
  GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false GIT_CONFIG_KEY_2=gc.auto GIT_CONFIG_VALUE_2=0 \
  GIT_CONFIG_KEY_3=maintenance.auto GIT_CONFIG_VALUE_3=false
ME=$(id -u)

free_bytes() {   # free bytes on $rootp, or nothing when df fails or says something that is not a number
  local out a
  out=$(df -P -B1 -- "$rootp" 2>/dev/null) || return 1
  a=$(printf '%s\n' "$out" | awk 'NR == 2 { print $4 }')
  [[ "$a" =~ ^[0-9]{1,18}$ ]] || return 1
  printf '%s' "$((10#$a))"
}
gib() { awk -v b="$1" 'BEGIN { printf "%.1f", int(b / 1073741824 * 10) / 10 }'; }   # rounds DOWN: never shows more

# --- which entries does a process hold? (cwd, root or an open fd under the work dir) -------------------------------
# A process of this user whose link cannot be read while it is still alive is unobservable: nothing is removed
# (finding 5). Other users' processes cannot be read by design and are not counted as holding anything.
# Except, by name: the session daemons the kernel marks non-dumpable, whose links no process of the user can ever read
# (measured on serialhub 2026-12-24: systemd --user 156 links, (sd-pam), sshd, sshd-session, ssh-agent, gpg-agent; 166
# in all, so without this list nothing would ever be pruned). Their cwd is / or ~, never a gate clone. A link that
# vanished between the listing and the read (an fd closed, a process gone) is not unreadable.
NONDUMP="systemd (sd-pam) sshd sshd-session ssh-agent gpg-agent"
declare -A held=()
unobs=0 unobs_who=""
unread() {   # unread <pid dir> <path>: count a link of this process that could not be read, unless it holds nothing
  local p="$1" c="" st=""
  [ -d "$p" ] || return 0                                        # the process is gone
  read -r st < "$p/stat" 2>/dev/null || true; st=${st##*) }; st=${st%% *}
  [ "$st" = Z ] || [ "$st" = X ] && return 0                     # a zombie holds nothing (its fd dir reads EACCES)
  [[ "$(LC_ALL=C stat -L -- "$2" 2>&1 > /dev/null)" == *"No such file or directory"* ]] && return 0   # exiting, an fd closed
  read -r c < "$p/comm" 2>/dev/null || true
  case " $NONDUMP " in *" $c "*) [ -n "$c" ] && return 0 ;; esac
  unobs=$((unobs+1)); [ -n "$unobs_who" ] || unobs_who="${c:-?} pid ${p##*/}"
}
scan_proc() {   # scan_proc <prefix> [record] → unobs; 0 when something holds prefix; with "record", fills held[]
  # One find for every process of this user (a fork per link was ~6000 forks a scan on serialhub). find prints each
  # link with its target; an empty target is a link it could not read, and an fd directory it could not list comes on
  # stderr, read apart (merged, find's errors land inside its lines). unread() decides which of those count.
  local p t x line out errf hit=1 args=()
  for p in "$PROC"/[0-9]*; do [ -O "$p" ] && args+=("$p/cwd" "$p/root" "$p/fd"); done
  [ ${#args[@]} -gt 0 ] || return 1
  errf=$(mktemp) || { unobs=$((unobs+1)); unobs_who="no temp file for the scan"; return 1; }
  out=$(LC_ALL=C find "${args[@]}" -maxdepth 1 -printf '%p\t%l\n' 2> "$errf")
  while IFS= read -r line; do
    x=${line%%$'\t'*}; t=${line#*$'\t'}
    [[ -z "$line" || "$x" == "$line" || "$x" == */fd ]] && continue
    if [ -n "$t" ]; then
      case "$t" in "$1"|"$1"/*) hit=0; if [ "${2-}" = record ]; then t=${t#"$1"/}; held["${t%%/*}"]=1; fi ;; esac
      continue
    fi
    p=${x%/*}; [[ "$p" == */fd ]] && p=${p%/fd}
    unread "$p" "$x"
  done <<< "$out"
  while IFS= read -r line; do                 # find: '<path>': <error>
    [[ "$line" == "find: '"*"/fd': "* ]] || continue   # a cwd or root it could not read printed its line: counted above
    [[ "$line" == *"No such file or directory"* ]] && continue
    x=${line#"find: '"}; x=${x%%"': "*}
    unread "${x%/fd}" "$x"
  done < "$errf"
  rm -f -- "$errf"
  return $hit
}
scan_proc "$WT" record || true
[ "$unobs" = 0 ] || { check_line "$CHECK" warn "$unobs link(s) of this user's processes could not be read (first: $unobs_who): who holds a clone is unknown; nothing removed" "$OWNER"; exit 0; }

declare -A keep=()
# the lead's clones are never pruned, whatever their state (Sen 2026-12-24 15:07); PRUNE_KEEP adds the host's own
for k in realm-cloud-lead rc-conf claude-config pbx-deploy keep-j5; do keep["$WT/$k"]=1; done
if [ -e "$KEEP" ] || [ -L "$KEEP" ]; then
  [ -f "$KEEP" ] && [ ! -L "$KEEP" ] && [ -r "$KEEP" ] || fail_now "keep file $KEEP is a symlink, not a file or not readable"
  while IFS= read -r k || [ -n "$k" ]; do [ -n "$k" ] && keep["${k%/}"]=1; done < "$KEEP"
fi
# every registered lane's cwd, of any host, is kept too (Sen 2026-12-24 15:07): `lane-registry.sh list --all`, whose
# directory ~/.claude syncs to the lane hosts (PRUNE_LANES: a file holding that output, for tests). A clone holding a
# lane's cwd, or inside one, stays. Unknown is never ok (srv_wt_stale.py's rule): a registry that cannot be read, or a
# record that is not six tab-separated fields of the registry's form, is a fail with nothing removed. A cwd that does
# not exist protects nothing; one whose existence cannot be read (permission) is a fail (finding 5).
if [ -n "${PRUNE_LANES-}" ]; then lanes=$(cat -- "$PRUNE_LANES" 2>/dev/null); lrc=$?
else lanes=$(timeout -k 5 60 bash "$ROOT/scripts/lane-registry.sh" list --all < /dev/null 2>/dev/null); lrc=$?; fi
[ "$lrc" = 0 ] || fail_now "the lane registry could not be read (rc $lrc): a lane's cwd would not be protected"
bad=$(printf '%s\n' "$lanes" | awk -F'\t' 'NF && (NF != 6 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ || ($3 != "yes" && $3 != "no") || $5 !~ /^\/[A-Za-z0-9_.\/ +@-]*$/) { n++ } END { print n + 0 }')
[ "$bad" = 0 ] || fail_now "the lane registry has $bad record(s) not of its form: a lane's cwd would not be protected"
lane_cwds=()
while IFS= read -r c; do
  [ -n "$c" ] || continue
  if r=$(realpath -e -- "$c" 2>/dev/null); then lane_cwds+=("$r"); continue; fi
  err=$(stat -- "$c" 2>&1 >/dev/null)
  case "$err" in *"No such file or directory"*|*"Not a directory"*) continue ;; esac
  fail_now "a lane cwd's existence cannot be read ($c)"
done < <(printf '%s\n' "$lanes" | awk -F'\t' 'NF == 6 { print $5 }')
lane_holds() { local c; for c in ${lane_cwds[@]+"${lane_cwds[@]}"}; do
  [ "$c" = / ] || [ "$c" = "$1" ] || [[ "$c" == "$1"/* ]] || [[ "$1" == "$c"/* ]] && return 0; done; return 1; }

# marker: <clone>/.disposable, a regular file of this user under 1 KiB: owner=<name> sha=<40 hex> when=<epoch>
MARK_SHA="" MARK_WHEN=""
marked() { local m="$1/.disposable" o="" s="" w="" k v
  [ ! -L "$m" ] || return 2   # a symlink is never a marker: kept, counted as a bad marker
  [ -f "$m" ] || return 1
  [ "$(stat -c %u -- "$m" 2>/dev/null)" = "$ME" ] && [ "$(stat -c %s -- "$m" 2>/dev/null)" -lt 1024 ] 2>/dev/null || return 2
  while IFS='=' read -r k v; do case "$k" in owner) o=$v ;; sha) s=$v ;; when) w=$v ;; esac; done < "$m" || return 2
  [[ "$o" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ && "$s" =~ ^[0-9a-f]{40}$ && "$w" =~ ^[0-9]{9,11}$ ]] || return 2
  MARK_SHA=$s MARK_WHEN=$((10#$w)); return 0; }
# recent: marked after the cut, or a work-tree file (any, .git excluded) or a file a person's own git work writes (HEAD,
# index, logs/HEAD, refs/heads/…) newer than the cut. Never what a fetch writes. A find that fails counts as recent.
recent() { local d="$1" g="$1/.git" out
  [ "$MARK_WHEN" -le "$cut" ] || return 0
  out=$(ionice -c3 nice -n 15 find "$d" -path "$g" -prune -o -newermt "@$cut" -print -quit 2>/dev/null) || return 0
  [ -z "$out" ] || return 0
  out=$(ionice -c3 nice -n 15 find "$g/HEAD" "$g/index" "$g/logs/HEAD" "$g/refs/heads" -newermt "@$cut" -print -quit 2>/dev/null) || return 0
  [ -n "$out" ]; }
moved() { local h; h=$(git -C "$1" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) || return 0; [ "$h" != "$MARK_SHA" ]; }
worktrees() { local out n; out=$(git -C "$1" worktree list --porcelain 2>/dev/null) || return 0
  n=$(printf '%s\n' "$out" | grep -c '^worktree ') ; [ "$n" != 1 ]; }
inprogress() { local g="$1/.git"; [ -e "$g/MERGE_HEAD" ] || [ -e "$g/rebase-merge" ] || [ -e "$g/rebase-apply" ] \
  || [ -e "$g/CHERRY_PICK_HEAD" ] || [ -e "$g/REVERT_HEAD" ] || [ -e "$g/BISECT_LOG" ]; }
dirty() { local s; s=$(git -C "$1" status --porcelain --untracked-files=all 2>/dev/null) || return 0; [ -n "$s" ]; }
stashed() { local s; s=$(git -C "$1" stash list 2>/dev/null) || return 0; [ -n "$s" ]; }
busy_now() { unobs=0; scan_proc "$1" && return 0; [ "$unobs" != 0 ]; }   # unreadable = busy (fail closed)
unpushed() {   # 0 (true) when a commit of HEAD, a local branch or tag is on no remote's CURRENT tip, or a git step failed
  # The remotes' tips are read live (`ls-remote`), never from refs/remotes: a stale tracking ref, which a dry run's
  # fetch without --prune keeps (finding 6) or a refspec change leaves (finding 3), is never evidence.
  local d="$1" r rs ls tips=() s prune=() out
  [ "$commit" = 1 ] && prune=(--prune)   # the dry run never prunes a ref (finding 6)
  rs=$(git -C "$d" remote 2>/dev/null) || return 0
  [ -n "$rs" ] || return 0
  for r in $rs; do
    timeout -k 5 120 git -C "$d" fetch -q ${prune[@]+"${prune[@]}"} --no-tags "$r" < /dev/null > /dev/null 2>&1 || return 0
    ls=$(timeout -k 5 60 git -C "$d" ls-remote --heads --tags "$r" < /dev/null 2>/dev/null) || return 0
    while read -r s _; do
      [[ "$s" =~ ^[0-9a-f]{40}$ ]] && git -C "$d" cat-file -e "$s^{commit}" 2>/dev/null && tips+=("$s")
    done <<< "$ls"
  done
  [ ${#tips[@]} -gt 0 ] || return 0
  out=$(git -C "$d" rev-list -n 1 HEAD --branches --tags --not "${tips[@]}" 2>/dev/null) || return 0   # failed = NOT pushed
  [ -z "$out" ] || return 0
  return 1
}
real_path() {   # every component of $1, from / down, is a real directory (no symlinked ancestor), on the start's work dir
  local p="" c rest="${1#/}"
  [ "$(stat -c '%d:%i' -- "$WT" 2>/dev/null)" = "$WT_ID" ] && [ ! -L "$WT" ] || return 1
  while [ -n "$rest" ]; do
    c=${rest%%/*}; [ "$c" = "$rest" ] && rest="" || rest=${rest#*/}
    p="$p/$c"
    [ -d "$p" ] && [ ! -L "$p" ] || return 1
  done
}

declare -A why=()
clones=0 eligible=() notclone=0 unmarked=0
cut=$(( $(date +%s) - days * 86400 ))
for e in "$WT"/* "$WT"/.[!.]*; do
  [ -e "$e" ] || [ -L "$e" ] || continue
  n=${e##*/}
  if [ -L "$e" ] || [ ! -d "$e" ] || [ ! -d "$e/.git" ] || [ -L "$e/.git" ]; then notclone=$((notclone+1)); continue; fi
  clones=$((clones+1))
  marked "$e"; mrc=$?
  if [ "$mrc" = 1 ]; then unmarked=$((unmarked+1)); continue; fi
  if [ "$mrc" != 0 ]; then r="bad marker"
  elif [ -n "${keep[$e]-}" ]; then r=keep
  elif lane_holds "$e"; then r=lane
  elif [ -n "${held[$n]-}" ]; then r=busy
  elif recent "$e"; then r=recent
  elif moved "$e"; then r=moved
  elif worktrees "$e"; then r=worktrees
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
for r in "bad marker" keep lane busy recent moved worktrees "in progress" dirty stash unpushed; do
  [ -z "${why[$r]-}" ] || kept+="${kept:+, }$r ${why[$r]}"; done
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
  for e in ${eligible[@]+"${eligible[@]}"}; do
    [ -z "${PRUNE_TEST_HOOK_BEFORE_RM-}" ] || bash -c "$PRUNE_TEST_HOOK_BEFORE_RM" _ "$e"
    if ! real_path "$e"; then failed+="${failed:+, }${e##*/} refused: a path component is no longer a real directory"; continue; fi
    if ! marked "$e" || moved "$e" || worktrees "$e" || inprogress "$e" || dirty "$e" || stashed "$e" || busy_now "$e" \
       || unpushed "$e" || ! real_path "$e"; then
      why[changed]=$(( ${why[changed]-0} + 1 )); continue; fi
    kb=$(du -sk -- "$e" 2>/dev/null | cut -f1)
    head=$(git -C "$e" rev-parse --short HEAD 2>/dev/null) ref=$(git -C "$e" for-each-ref --contains HEAD --format='%(refname:short)%09%(symref)' refs/remotes 2>/dev/null | awk -F'\t' '$2 == "" { print $1; exit }')   # origin/HEAD is a symref, short name "origin": name the branch
    if rm -rf --one-file-system -- "$e" 2>/dev/null && [ ! -e "$e" ]; then removed=$((removed+1)); rm_kb=$((rm_kb + ${kb:-0}))
      printf 'removed %q (%s KiB, HEAD %s, held by %s)\n' "$e" "${kb:-?}" "${head:-?}" "${ref:-?}"
    else failed+="${failed:+, }removing ${e##*/} failed"; fi
  done
  [ -z "${why[changed]-}" ] || kept+=", changed before removal ${why[changed]}"
  py_removed=0 py_kb=0
  for r in ${py_eligible[@]+"${py_eligible[@]}"}; do
    [[ "${r##*/}" =~ ^run-([0-9]{1,9})- ]] || continue
    pid=$((10#${BASH_REMATCH[1]}))
    if [ -e "/proc/$pid" ] || busy_now "$r" || ! real_path "$r"; then continue; fi
    kb=$(du -sk -- "$r" 2>/dev/null | cut -f1)
    if rm -rf --one-file-system -- "$r" 2>/dev/null && [ ! -e "$r" ]; then py_removed=$((py_removed+1)); py_kb=$((py_kb + ${kb:-0}))
      printf 'removed %q (%s KiB, pytest run of pid %s, gone)\n' "$r" "${kb:-?}" "$pid"
    else failed+="${failed:+, }removing pytest ${r##*/} failed"; fi
  done
  done_txt="pruned: caches by their tools; $removed clone$([ $removed = 1 ] || echo s) removed ($(gib $((rm_kb * 1024))) GiB) of ${#eligible[@]} eligible of $clones clones ($unmarked unmarked); $py_removed pytest run dir$([ $py_removed = 1 ] || echo s) removed ($(gib $((py_kb * 1024))) GiB)"
else
  done_txt="dry run: ${#eligible[@]} of $clones clones eligible ($unmarked unmarked), ${#py_eligible[@]} pytest run dir$([ ${#py_eligible[@]} = 1 ] || echo s) eligible, no cache tool called"
fi
[ -z "$failed" ] || warn=1
fb=$(free_bytes) || { check_line "$CHECK" fail "$done_txt; kept: $kept; $notclone entries not clones (untouched); free space not read on $rootp${failed:+; $failed}" "$OWNER"; exit 1; }
[ "$fb" -ge $((floor * 1073741824)) ] || warn=1
where=$([ "$rootp" = / ] && echo "root" || echo "$rootp")
st=ok; [ $warn = 0 ] || st=warn
check_line "$CHECK" "$st" "$done_txt; kept: $kept; $notclone entries not clones (untouched); $where $(gib "$fb") GiB free (warn under $floor GiB)${failed:+; $failed}" "$OWNER"
