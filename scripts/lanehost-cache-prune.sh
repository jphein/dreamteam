#!/usr/bin/env bash
# dreamteam — weekly cache prune on a lane host (gpu0, gpu1, serialhub), one CHECK line (Sen 2026-12-24 13:42,
# Flow 20e1c2e9: serialhub read 9.8 GB free and heavy-run's 10 GB floor refused every gate).
#
# The USER-MODE half. It is never run by hand or by a unit directly: the root orchestrator scripts/host/lanehost-prune
# (installed to /usr/local/libexec/dreamteam/lanehost-prune; xreview r2 of #667) runs each step below AS THE USER with
# no capability (setpriv), hands it what root read from /proc, and does the removing through
# scripts/lanehost-prune-fs.py. This script removes nothing itself.
#
#   --evaluate [--commit]    stdin: every path a process holds under the work dir or the pytest dir (root's scan).
#                            stdout: `CAND <kind> <path> <dev:ino> <parent dev:ino>` per candidate, `COUNT`/`KEPT`
#                            lines for the report. A bad input is a fail line written here, exit 1.
#   --recheck clone|pytest <path> <dev:ino> <parent dev:ino>
#                            every check again, just before the removal; exit 0 still eligible (with KB, HEAD, REF or
#                            PID lines), 1 not. The fetch (the only slow step) runs first, every fast check after it.
#   --caches                 `go clean -cache`, `uv cache prune` (keeps what is still referenced), `pip3 cache purge`,
#                            `npm cache verify` (drops only garbage); a tool not installed is skipped; one that fails is
#                            a `FAILED <tool> failed` line.
#   --report                 stdin: what the orchestrator saw and did; writes the one CHECK line.
#
# pytest run dirs: PRUNE_PYTEST (default ~/.cache/pytest)/<repo>/run-<pid>-<epoch>, a basetemp a killed run left behind,
# a candidate when started more than a day ago, its pid not alive, nothing holding it.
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
#   busy          no process of any user has its cwd, root, exe, an open file or a mapped file inside it (root's scan)
#   recent        marked more than PRUNE_DAYS days ago (default 14) and nothing inside modified since the cut
#   moved         HEAD is still the sha the gate marked (a commit after the gate means someone worked in it)
#   worktrees     `git worktree list` names this clone only (a linked worktree anywhere would be orphaned)
#   in progress   no merge, rebase, cherry-pick, revert or bisect in progress
#   dirty         `git status --porcelain` is empty: no change and no untracked file (ignored files do not count)
#   stash         no stash entry
#   refs          every ref is under refs/heads, refs/tags or refs/remotes (notes, replace, bisect, … keep the clone),
#                 and the clone has no submodule repositories (.git/modules)
#   tag           each local tag is on some remote, by the same name, as the SAME object id (an annotated tag object is
#                 not its commit)
#   unpushed      HEAD and every local branch are contained in a tip some remote answers `ls-remote` with NOW, whose
#                 object is here; every git step must succeed (a failed one = NOT pushed)
# THE REMOTES (xreview r2 findings 3 and 6). The refs are inventoried (for-each-ref) before anything else. The dry run
# fetches NOTHING: a remote tip whose object is not here is simply not evidence. --commit fetches only the missing tip
# objects, by sha: `git fetch --no-tags --refmap= --no-write-fetch-head --no-auto-gc --no-prune
# --no-recurse-submodules <remote> <sha>…`, which writes no ref and no FETCH_HEAD; the inventory read again after it
# must be the same, or the clone is kept. Remote-tracking refs are never evidence and never required.
# Git runs with hooks, fsmonitor, automatic gc/maintenance, commit-graph writing and the ext:: transport off.
#
# The line: `CHECK lanehost-cache-prune-<host> ok|warn|fail · <what was done> · weekly, owner realmwatch lane`.
# warn: free space on / (PRUNE_ROOT_PATH) under PRUNE_WARN_GIB (default 15) GiB after the prune, a tool or a removal
# failed, the scan was blind, or the clones lock was held (skipped). fail: free space could not be read, the work dir is
# missing, not a real directory or not readable, or an input is bad.
# CHECK gate-host-disk (teamclaude) keeps its own warn under 25 G and fail under 10 G; this line is the prune's.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib/check-line.sh"
CHECK="$(check_name lanehost-cache-prune)"
OWNER="weekly, owner realmwatch lane"
commit=0 mode=${1-}
usage() { echo "usage: lanehost-cache-prune.sh --evaluate [--commit] | --recheck clone|pytest <path> <dev:ino> <parent dev:ino> | --caches | --report (steps of the root orchestrator lanehost-prune, never run alone; nothing done, no line written)" >&2; exit 22; }
case "$mode" in
  --evaluate) shift; [ "${1-}" = --commit ] && { commit=1; shift; }; [ $# = 0 ] || usage ;;
  --recheck) shift; [ $# = 4 ] || usage; commit=1; RK=$1 RP=$2 RID=$3 RPID=$4
             [ "$RK" = clone ] || [ "$RK" = pytest ] || usage ;;
  --caches|--report) shift; [ $# = 0 ] || usage ;;
  *) usage ;;
esac
fail_now() {   # a recheck says why on stderr and exits 1 (the orchestrator keeps the clone); the others write a fail line
  if [ "$mode" = --recheck ]; then echo "recheck: $1" >&2; exit 1; fi
  check_line "$CHECK" fail "$1; nothing removed" "$OWNER"; exit 1; }

WT="${PRUNE_WT:-$HOME/srv/wt}" KEEP="${PRUNE_KEEP:-$HOME/.config/lanehost-cache-prune/keep}"
days="${PRUNE_DAYS:-14}" floor="${PRUNE_WARN_GIB:-15}" rootp="${PRUNE_ROOT_PATH:-/}"
PYT="${PRUNE_PYTEST:-$HOME/.cache/pytest}"
[[ "$days" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$days))" -ge 1 ] || fail_now "PRUNE_DAYS is not a number of days (1 to 9999)"
[[ "$floor" =~ ^[0-9]{1,6}$ ]] || fail_now "PRUNE_WARN_GIB is not a number (1 to 6 digits)"
days=$((10#$days)) floor=$((10#$floor))
export LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0   # a status never rewrites the index (nor an mtime)
# no hook, fsmonitor, automatic gc/maintenance, commit-graph write or ext:: transport runs from any git call here
export GIT_CONFIG_COUNT=7 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null \
  GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false GIT_CONFIG_KEY_2=gc.auto GIT_CONFIG_VALUE_2=0 \
  GIT_CONFIG_KEY_3=maintenance.auto GIT_CONFIG_VALUE_3=false GIT_CONFIG_KEY_4=fetch.writeCommitGraph GIT_CONFIG_VALUE_4=false \
  GIT_CONFIG_KEY_5=protocol.ext.allow GIT_CONFIG_VALUE_5=never GIT_CONFIG_KEY_6=fetch.recurseSubmodules GIT_CONFIG_VALUE_6=false
ME=$(id -u)
gib() { awk -v b="$1" 'BEGIN { printf "%.1f", int(b / 1073741824 * 10) / 10 }'; }   # rounds DOWN: never shows more
free_bytes() {   # free bytes on $rootp, or nothing when df fails or says something that is not a number
  local out a
  out=$(df -P -B1 -- "$rootp" 2>/dev/null) || return 1
  a=$(printf '%s\n' "$out" | awk 'NR == 2 { print $4 }')
  [[ "$a" =~ ^[0-9]{1,18}$ ]] || return 1
  printf '%s' "$((10#$a))"
}

# === --caches ==========================================================================================================
if [ "$mode" = --caches ]; then
  for t in "go clean -cache" "uv cache prune" "pip3 cache purge" "npm cache verify"; do
    cmd=${t%% *}
    command -v "$cmd" > /dev/null 2>&1 || continue
    # shellcheck disable=SC2086  # the verbs are fixed words above
    timeout -k 10 1800 nice -n 15 ionice -c3 $t < /dev/null > /dev/null 2>&1 || printf 'FAILED\t%s failed\n' "$cmd"
  done
  exit 0
fi

# === --report ==========================================================================================================
if [ "$mode" = --report ]; then
  rmode=dry stop_st="" stop_txt="" clones=0 unmarked=0 notclone=0 el=0 pyel=0 removed=0 rm_kb=0 py_removed=0 py_kb=0 changed=0 failed="" kept=""
  while IFS=$'\t' read -r k a b || [ -n "$k" ]; do
    case "$k" in
      MODE) rmode=$a ;;
      STOP) [ -n "$stop_st" ] || { stop_st=$a stop_txt=$b; } ;;
      COUNT) [[ "$b" =~ ^[0-9]{1,9}$ ]] && case "$a" in clones) clones=$b ;; unmarked) unmarked=$b ;; notclone) notclone=$b ;; esac ;;
      KEPT) [[ "$b" =~ ^[0-9]{1,9}$ ]] && kept+="${kept:+, }$a $b" ;;
      ELIGIBLE) if [ "$a" = clone ]; then el=$((el+1)); else pyel=$((pyel+1)); fi ;;
      REMOVED) [[ "$b" =~ ^[0-9]{1,15}$ ]] || b=0
               if [ "$a" = clone ]; then removed=$((removed+1)) rm_kb=$((rm_kb+b)); else py_removed=$((py_removed+1)) py_kb=$((py_kb+b)); fi ;;
      CHANGED) changed=$((changed+1)) ;;
      FAILED) failed+="${failed:+, }$a" ;;
    esac
  done
  if [ -n "$stop_st" ] && [ "$clones" = 0 ] && [ "$notclone" = 0 ] && [ -z "$kept" ]; then   # stopped before the evaluation
    check_line "$CHECK" "$stop_st" "$stop_txt; nothing removed" "$OWNER"; [ "$stop_st" != fail ]; exit $?
  fi
  [ "$changed" = 0 ] || kept+="${kept:+, }changed before removal $changed"
  kept=${kept:-none}
  if [ "$rmode" = commit ]; then
    done_txt="pruned: caches by their tools; $removed clone$([ $removed = 1 ] || echo s) removed ($(gib $((rm_kb * 1024))) GiB) of $el eligible of $clones clones ($unmarked unmarked); $py_removed pytest run dir$([ $py_removed = 1 ] || echo s) removed ($(gib $((py_kb * 1024))) GiB)"
  else
    done_txt="dry run: $el of $clones clones eligible ($unmarked unmarked), $pyel pytest run dir$([ $pyel = 1 ] || echo s) eligible, no cache tool called, nothing fetched"
  fi
  warn=0; [ -z "$failed" ] || warn=1; [ -z "$stop_st" ] || { warn=1; failed+="${failed:+, }$stop_txt"; }
  fb=$(free_bytes) || { check_line "$CHECK" fail "$done_txt; kept: $kept; $notclone entries not clones (untouched); free space not read on $rootp${failed:+; $failed}" "$OWNER"; exit 1; }
  [ "$fb" -ge $((floor * 1073741824)) ] || warn=1
  where=$([ "$rootp" = / ] && echo "root" || echo "$rootp")
  st=ok; [ $warn = 0 ] || st=warn
  check_line "$CHECK" "$st" "$done_txt; kept: $kept; $notclone entries not clones (untouched); $where $(gib "$fb") GiB free (warn under $floor GiB)${failed:+; $failed}" "$OWNER"
  exit 0
fi

# === --evaluate and --recheck: the work dir, the keep list, the lanes ================================================
[ -d "$WT" ] && [ ! -L "$WT" ] || fail_now "work dir $WT is missing or not a real directory"
[ -r "$WT" ] && [ -x "$WT" ] || fail_now "work dir $WT is not readable"
WT=$(cd -P -- "$WT" && pwd -P) || fail_now "work dir not readable"
WT_ID=$(stat -c '%d:%i' -- "$WT") || fail_now "work dir not readable"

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
# not exist protects nothing; one whose existence cannot be read (permission) is a fail.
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

# --- the checks -------------------------------------------------------------------------------------------------------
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
# index, logs/HEAD, refs/heads/…) newer than the cut. A find that fails counts as recent.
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
inventory() { git -C "$1" for-each-ref --format='%(objectname) %(refname)' 2>/dev/null; }   # every ref, sorted by name
oddrefs() {   # 0 (true) when a ref lies outside refs/heads, refs/tags, refs/remotes, a submodule repo exists, or unread
  local inv; [ ! -e "$1/.git/modules" ] || return 0
  inv=$(git -C "$1" for-each-ref --format='%(refname)' 2>/dev/null) || return 0
  printf '%s\n' "$inv" | grep -qvE '^(refs/heads/.+|refs/tags/.+|refs/remotes/.+|)$'; }
# push_ok <dir>: 0 when every local tag is on a remote as the same object and HEAD plus every local branch is in a
# remote's live tip; else PS names why (tag, unpushed). Any git step that fails = unpushed. INV is the inventory read
# first, before any network step.
PS="" INV=""
push_ok() {
  local d="$1" r rs ls s ref o miss tips=() heads=() inv2 out
  declare -A rt=()
  PS=unpushed
  INV=$(inventory "$d") || return 1
  rs=$(git -C "$d" remote 2>/dev/null) || return 1
  [ -n "$rs" ] || return 1
  for r in $rs; do
    ls=$(timeout -k 5 60 git -C "$d" ls-remote --heads --tags "$r" < /dev/null 2>/dev/null) || return 1
    rt[$r]=$ls
  done
  if [ "$commit" = 1 ]; then   # only the tip objects that are not here, by sha: no ref, no FETCH_HEAD is written
    for r in $rs; do
      miss=()
      while read -r s _; do
        [[ "$s" =~ ^[0-9a-f]{40}$ ]] || continue
        git -C "$d" cat-file -e "$s" 2>/dev/null || miss+=("$s")
      done <<< "${rt[$r]}"
      [ ${#miss[@]} = 0 ] && continue
      timeout -k 5 120 git -C "$d" fetch -q --no-tags --refmap= --no-write-fetch-head --no-auto-gc --no-prune \
        --no-recurse-submodules "$r" "${miss[@]}" < /dev/null > /dev/null 2>&1 || return 1
    done
    inv2=$(inventory "$d") || return 1
    [ "$inv2" = "$INV" ] || return 1   # a fetch that moved a ref is not a fetch this check trusts
  fi
  while read -r o ref; do   # tags: the same name AND the same object id on some remote
    [[ "$ref" == refs/tags/* ]] || continue
    for r in $rs; do printf '%s\n' "${rt[$r]}" | grep -qxF "$o"$'\t'"$ref" && continue 2; done
    PS=tag; return 1
  done <<< "$INV"
  for r in $rs; do
    while read -r s _; do
      [[ "$s" =~ ^[0-9a-f]{40}$ ]] && git -C "$d" cat-file -e "$s^{commit}" 2>/dev/null && tips+=("$s")
    done <<< "${rt[$r]}"
  done
  [ ${#tips[@]} -gt 0 ] || return 1
  out=$(git -C "$d" rev-list -n 1 HEAD --branches --tags --not "${tips[@]}" 2>/dev/null) || return 1   # failed = NOT pushed
  [ -z "$out" ] || return 1
  PS=""; return 0
}
cut=$(( $(date +%s) - days * 86400 ))

# === --recheck: everything again, the slow steps first ================================================================
if [ "$mode" = --recheck ]; then
  [ -d "$RP" ] && [ ! -L "$RP" ] && [ "$(stat -c '%d:%i' -- "$RP" 2>/dev/null)" = "$RID" ] || fail_now "$RP is no longer the dir that was evaluated"
  [ "$(stat -c '%d:%i' -- "${RP%/*}" 2>/dev/null)" = "$RPID" ] || fail_now "${RP%/*} is no longer the dir that was evaluated"
  if [ "$RK" = pytest ]; then
    [ "${RP%/*/*}" = "$(cd -P -- "$PYT" 2>/dev/null && pwd -P)" ] && [ ! -L "${RP%/*}" ] || fail_now "$RP is not a run dir under $PYT"
    [[ "${RP##*/}" =~ ^run-([0-9]{1,9})-([0-9]{9,11})$ ]] || fail_now "$RP is not named run-<pid>-<epoch>"
    pid=$((10#${BASH_REMATCH[1]}))
    [ $(( $(date +%s) - 10#${BASH_REMATCH[2]} )) -ge 86400 ] || fail_now "$RP started within the day"
    [ ! -e "/proc/$pid" ] || fail_now "pid $pid is alive"
    printf 'KB\t%s\nPID\t%s\n' "$(du -sk -- "$RP" 2>/dev/null | cut -f1)" "$pid"
    exit 0
  fi
  [ "${RP%/*}" = "$WT" ] && [ "$RPID" = "$WT_ID" ] || fail_now "$RP is not an entry of the work dir"
  [ -d "$RP/.git" ] && [ ! -L "$RP/.git" ] || fail_now "$RP is not a clone"
  marked "$RP"; [ $? = 0 ] || fail_now "marker"
  push_ok "$RP" || fail_now "$PS"
  ! recent "$RP" || fail_now "recent"
  kb=$(du -sk -- "$RP" 2>/dev/null | cut -f1)
  # the fast checks, after every slow one: nothing slow runs between these and the removal but root's rescan
  marked "$RP"; [ $? = 0 ] || fail_now "marker"
  [ "$MARK_WHEN" -le "$cut" ] || fail_now "marked again since the cut"
  [ -z "${keep[$RP]-}" ] || fail_now "keep"
  ! lane_holds "$RP" || fail_now "lane"
  ! moved "$RP" || fail_now "moved"
  ! worktrees "$RP" || fail_now "worktrees"
  ! inprogress "$RP" || fail_now "in progress"
  ! dirty "$RP" || fail_now "dirty"
  ! stashed "$RP" || fail_now "stash"
  ! oddrefs "$RP" || fail_now "refs"
  [ "$(inventory "$RP")" = "$INV" ] || fail_now "a ref changed since the push check"
  head=$(git -C "$RP" rev-parse --short HEAD 2>/dev/null)
  ref=$(git -C "$RP" for-each-ref --contains HEAD --format='%(refname:short)%09%(symref)' refs/remotes 2>/dev/null | awk -F'\t' '$2 == "" { print $1; exit }')   # origin/HEAD is a symref, short name "origin": name the branch
  printf 'KB\t%s\nHEAD\t%s\nREF\t%s\n' "${kb:-?}" "${head:-?}" "${ref:-?}"
  exit 0
fi

# === --evaluate ========================================================================================================
declare -A held=()
pyheld=()
while IFS= read -r t; do   # root's scan: every path a process holds under the work dir or the pytest dir
  [ -n "$t" ] || continue
  pyheld+=("$t")
  case "$t" in "$WT") held[/]=1 ;; "$WT"/*) x=${t#"$WT"/}; held["${x%%/*}"]=1 ;; esac
done
held_under() { local t; for t in ${pyheld[@]+"${pyheld[@]}"}; do [ "$t" = "$1" ] || [[ "$t" == "$1"/* ]] && return 0; done; return 1; }

declare -A why=()
clones=0 notclone=0 unmarked=0 cands=()
for e in "$WT"/* "$WT"/.[!.]*; do
  [ -e "$e" ] || [ -L "$e" ] || continue
  n=${e##*/}
  [[ "$n" == .prune-* ]] && { notclone=$((notclone+1)); continue; }   # a staged dir an earlier run could not finish
  if [ -L "$e" ] || [ ! -d "$e" ] || [ ! -d "$e/.git" ] || [ -L "$e/.git" ]; then notclone=$((notclone+1)); continue; fi
  clones=$((clones+1))
  marked "$e"; mrc=$?
  if [ "$mrc" = 1 ]; then unmarked=$((unmarked+1)); continue; fi
  if [ "$mrc" != 0 ]; then r="bad marker"
  elif [ -n "${keep[$e]-}" ]; then r=keep
  elif lane_holds "$e"; then r=lane
  elif [ -n "${held[$n]-}" ] || [ -n "${held[/]-}" ]; then r=busy
  elif recent "$e"; then r=recent
  elif moved "$e"; then r=moved
  elif worktrees "$e"; then r=worktrees
  elif inprogress "$e"; then r="in progress"
  elif dirty "$e"; then r=dirty
  elif stashed "$e"; then r=stash
  elif oddrefs "$e"; then r=refs
  elif ! push_ok "$e"; then r=$PS
  else id=$(stat -c '%d:%i' -- "$e") && cands+=("$(printf 'CAND\tclone\t%s\t%s\t%s' "$e" "$id" "$WT_ID")"); continue; fi
  why[$r]=$(( ${why[$r]-0} + 1 ))
done

# pytest run dirs (Flow 20e1c2e9 names pytest): a suite's per-run basetemp `<PYT>/<repo>/run-<pid>-<epoch>` (realmwatch's
# conftest) is removed at the run's end, so one left behind is from a killed run. A candidate when it started more than
# a day ago, its pid is not alive and no process holds anything in it. Anything else under PYT, a symlink at any level,
# is never touched.
if [ -d "$PYT" ] && [ ! -L "$PYT" ]; then
  PYT=$(cd -P -- "$PYT" && pwd -P)
  now=$(date +%s)
  for r in "$PYT"/*/run-*; do
    [ -d "$r" ] && [ ! -L "$r" ] && [ ! -L "${r%/*}" ] || continue
    [[ "${r##*/}" =~ ^run-([0-9]{1,9})-([0-9]{9,11})$ ]] || continue
    [ $(( now - 10#${BASH_REMATCH[2]} )) -ge 86400 ] || continue
    [ ! -e "/proc/$((10#${BASH_REMATCH[1]}))" ] || continue
    held_under "$r" && continue
    id=$(stat -c '%d:%i' -- "$r") && pid_=$(stat -c '%d:%i' -- "${r%/*}") || continue
    cands+=("$(printf 'CAND\tpytest\t%s\t%s\t%s' "$r" "$id" "$pid_")")
  done
fi
for c in ${cands[@]+"${cands[@]}"}; do printf '%s\n' "$c"; done
printf 'COUNT\tclones\t%s\nCOUNT\tunmarked\t%s\nCOUNT\tnotclone\t%s\n' "$clones" "$unmarked" "$notclone"
for r in "bad marker" keep lane busy recent moved worktrees "in progress" dirty stash refs tag unpushed; do
  [ -z "${why[$r]-}" ] || printf 'KEPT\t%s\t%s\n' "$r" "${why[$r]}"; done
exit 0
