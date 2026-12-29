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
# The one rule: nothing local is ever discarded. A clone is moved only by `git merge --ff-only --no-overwrite-ignore`
# to its origin's default branch, and only when it is on that branch with no change to a tracked file and no
# operation in progress. Anything else is REFUSED: it is left as it is, one line naming it and the reason goes to the
# journal, and the CHECK says how far behind it stays. An untracked file in the way, ignored or not, makes git refuse
# the merge. A whitelist entry that is a symlink is skipped (it points at a clone listed under its own name, or at
# nothing of ours).
#
# Trust boundary (xreview #431 r1). Trusted: this user's own files, the clone's .git/config and hooks included (whoever
# can write them already runs code as this user). Not trusted: the remote's content. So a clone is touched only when
#   - it is a repository of its own: a real .git directory (not a gitfile, not a link) whose top is the entry itself,
#     never a directory inside some parent repository;
#   - its origin URL is a GitHub repo of jphein or techempower-org (LANEHOST_ORIGIN_RE), never printed;
#   - the default branch is read from origin itself (ls-remote), never from a local origin/HEAD that may be stale;
#   - the fetch takes exactly that one branch into exactly refs/remotes/origin/<branch>, with --refmap= so no
#     configured refspec can move any other ref, and no tags or submodules; and that tracking ref must not be a
#     symbolic ref, which the fetch would write THROUGH into whatever it names, a local branch included (r2 #1);
# and every git call runs with core.hooksPath=/dev/null, core.fsmonitor=false, gc.auto=0, maintenance.auto=false and
# submodule.recurse=false: no hook, no fsmonitor, no automatic gc or maintenance, no submodule update.
# Code that still runs, ACCEPTED as this user's own code under the boundary above (xreview #431 r2 #3): a filter
# driver (clean/smudge/process, e.g. git-lfs) that this user's config defines, which a fetched .gitattributes can
# select for a file the fast-forward checks out (the remote can pick a configured driver, never define one); and
# the transport this user's config names (ssh, core.sshCommand, credential helpers). Nothing else is run.
# A run killed in the middle of a merge (the unit's 8 min timeout, a signal) can leave a half-updated work tree and an
# index.lock: git has no rollback for that. The next run refuses such a clone (the lock, or the tracked changes) and
# names it; it never repairs or deletes anything.
#
# Line (docs/CHECKS.md):
#   CHECK lanehost-repos-<host> ok   · projects folder paused, N clones: U updated, C current[, K skipped (name: reason)] · every 10 min, owner Sen
#   CHECK …                     warn · …, R refused (name: reason, behind B), A absent · …
#   CHECK …                     ok   · projects folder syncing (parity): 0 sync-conflict files, root F GiB free (min M GiB) · …
#   CHECK …                     warn · projects folder syncing (parity): N sync-conflict files (first: …) | not counted … · …
#   CHECK …                     fail · projects folder syncing (parity): root F GiB free, under M GiB | unreadable · …
#   ("root" names /; with LANEHOST_ROOT_PATH set elsewhere, an absolute path, the line names that path instead)
#   CHECK …                     fail · projects folder unknown: no clone touched … · …
#   CHECK …                     fail · <no whitelist | every fetch failed | LANEHOST_SKIP malformed | …> · …
#   CHECK …                     warn · …, LANEHOST_SKIP names no whitelisted clone: <names> · …   (a stale skip)
# A clone still more than LANEHOST_BEHIND_WARN commits behind after the pass (default 20) is named in the warn.
# Environment: LANEHOST_PROJECTS (default ~/Projects), LANEHOST_BEHIND_WARN, LANEHOST_FETCH_TIMEOUT (s, default 120),
# LANEHOST_ST_CONFIG (Syncthing config.xml; default ~/.local/state/syncthing/config.xml, else ~/.config/syncthing/),
# LANEHOST_ST_FOLDER (the folder id, default projects), LANEHOST_ROOT_PATH (the filesystem whose free space parity
# reads, absolute, default /), LANEHOST_ROOT_MIN_GB (1-6 digits, default 20), LANEHOST_CONFLICT_TIMEOUT (s, the conflict walk, default 300),
# LANEHOST_SKIP ("name=reason[;name=reason…]", each reason naming its Flow row as "row <8 hex>"; see below).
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
CF=""   # parity's results file while it exists; a signal removes it too
trap '[ -z "$CF" ] || rm -f -- "$CF"; check_line "$CHECK" fail "stopped before it finished (timeout or signal)" "$OWNER" >/dev/null; exit 143' TERM INT HUP

# canon <var> <path>: <path>'s canonical form into <var>, every byte kept. A plain $(realpath …) strips trailing
# newlines, so "Projects<newline>" would read as its twin "Projects" (xreview #661 r2 #3): a sentinel after the
# output survives the substitution, then exactly it and realpath's one line terminator come off. 1 when unresolvable.
canon() {
  local c
  c=$(realpath -e -- "$2" 2>/dev/null && printf x) || return 1
  c=${c%x}; c=${c%$'\n'}
  [ -n "$c" ] || return 1
  printf -v "$1" '%s' "$c"
}

# The folder's own paused flag, from Syncthing's config API: "paused", "syncing", or "unknown" (never "in sync" by
# default). /rest/db/status is NOT used: for a paused folder it answers all zeros.
folder_state() {
  local cfg="${LANEHOST_ST_CONFIG:-}" key addr v
  if [ -z "$cfg" ]; then
    cfg="$HOME/.local/state/syncthing/config.xml"; [ -r "$cfg" ] || cfg="$HOME/.config/syncthing/config.xml"
  fi
  [ -r "$cfg" ] || { echo unknown; return; }
  # exactly one key and one GUI address: a second one is ambiguous, never silently the first (#627 r1 #2)
  key=$(sed -n 's:.*<apikey>\(.*\)</apikey>.*:\1:p' "$cfg")
  addr=$(sed -n '/<gui /,/<\/gui>/s:.*<address>\(.*\)</address>.*:\1:p' "$cfg")
  [ "$(grep -o '<apikey>' "$cfg" | wc -l)" -eq 1 ] && [ "$(sed -n '/<gui /,/<\/gui>/p' "$cfg" | grep -o '<address>' | wc -l)" -eq 1 ] \
    && [ -n "$key" ] && [ -n "$addr" ] || { echo unknown; return; }
  # the key goes only to this host's own Syncthing (r1 #5), and never in argv: curl reads the header from a pipe
  [[ "$addr" =~ ^(127\.0\.0\.1|localhost|\[::1\]):[0-9]{1,5}$ ]] || { echo unknown; return; }
  # -q first: no ~/.curlrc (one that says `location` would follow a redirect, key and all, off this host); no
  # redirect followed in any case, http only; and the answer counts only when curl succeeded with HTTP 200 (r2 #4, #5)
  local resp code body
  resp=$(curl -q --noproxy '*' -s --proto =http --max-redirs 0 -m 10 -H @<(printf 'X-API-Key: %s\n' "$key") \
         -w '\n%{http_code}' "http://$addr/rest/config/folders/$FOLDER" 9>&- 2>/dev/null) || { echo unknown; return; }
  code=${resp##*$'\n'}; body=${resp%$'\n'*}
  [ "$code" = 200 ] || { echo unknown; return; }
  # one JSON object with a "paused" and a "path", and no key given twice anywhere in it (jq alone keeps the last of a
  # duplicated key). A parser that refuses duplicates, not a count of jq's stream events: a duplicate whose first value
  # is an object or array reaches the stream only as its members (#627 r1 #2, r2 #2). Then the folder must hold this
  # tree: its path is $P or a parent of it, never merely some folder with this id
  printf '%s' "$body" | python3 -I -c '
import json, sys
def strict(pairs):
    keys = [k for k, _ in pairs]
    if len(keys) != len(set(keys)):
        raise ValueError("duplicate key")
    return dict(pairs)
d = json.loads(sys.stdin.read(), object_pairs_hook=strict)
sys.exit(0 if isinstance(d, dict) and "paused" in d and "path" in d else 1)' 2>/dev/null || { echo unknown; return; }
  local fp pr
  # -j (no newline added) and a sentinel: a path that ends in a newline keeps it (#661 r2 #3)
  fp=$(printf '%s' "$body" | jq -j 'if (.path|type) == "string" then .path else "" end' 2>/dev/null && printf x) || fp=x
  fp=${fp%x}
  # shellcheck disable=SC2088 # a literal ~ in Syncthing's path, matched on purpose and expanded here by hand
  case "$fp" in "~") fp=$HOME ;; "~/"*) fp="$HOME/${fp#\~/}" ;; esac
  [ -n "$fp" ] && canon fp "$fp" && canon pr "$P" || { echo unknown; return; }
  [ "$pr" = "$fp" ] || [[ "$pr" == "${fp%/}"/* ]] || { echo unknown; return; }   # a folder at / holds every tree (r2 #3)
  v=$(printf '%s' "$body" | jq -r 'if (.paused|type) == "boolean" then (if .paused then "paused" else "syncing" end) else "unknown" end' 2>/dev/null) \
    || { echo unknown; return; }
  case "$v" in paused|syncing) echo "$v" ;; *) echo unknown ;; esac
}

# Two shapes (Sen 2026-12-24 12:10, a7ee39d4). PARITY: the folder syncing, as on gpu0 and gpu1 since Sen's order
# 6b309691 (unpaused 12-23 once each root had 20 G free, under CHECK gate-host-disk). Syncthing then delivers the
# trees, so this script makes NO git call at all (git writing a tree Syncthing writes is the conflict below) and the
# line reads the parity facts instead: no *.sync-conflict-* file under the tree (outside .stversions and .git), and
# the root filesystem at least LANEHOST_ROOT_MIN_GB free. A conflict file warns (named); too little room, or room that
# cannot be read, fails; a walk that fails or times out is "not counted", never 0. PAUSED: the git pull below.
parity() {
  # xreview #661 r1: room compared in bytes (df -B1G rounds up), df's own status checked, the minimum bounded so bash
  # can hold it; the walk starts at the tree's real path (a symlinked ~/Projects is followed) and crosses mounts
  # (no -xdev: the line says "under the tree"); only files and links count, NUL-delimited, so a newline in a name is
  # one file and a directory named like a conflict is none
  # xreview #661 r2: both numbers forced to base ten (a leading 0 is octal to bash: 024 read as 20, 08 an error); the
  # results go to a fresh file of their own (mktemp: never a fixed name that can already exist, unreadable or a link
  # to /dev/null), a read that fails is "not counted", and the file goes after; the tree's real path keeps a trailing
  # newline (canon); the line names what it measured (root only for /), in GiB
  local m="${LANEHOST_ROOT_MIN_GB:-20}" rp="${LANEHOST_ROOT_PATH:-/}" ct="${LANEHOST_CONFLICT_TIMEOUT:-300}"
  local dfo drc avail free rP frc mrc nrec f first="" hits=() at room
  [[ "$m" =~ ^[0-9]{1,6}$ ]] || { check_line "$CHECK" fail "projects folder syncing (parity): LANEHOST_ROOT_MIN_GB is not a number (1 to 6 digits)" "$OWNER"; exit $?; }
  m=$((10#$m))
  # xreview #661 r3 #2: only an absolute path is measured, so the label "root" (for /) and a path ("/…") never meet
  [[ "$rp" == /* ]] || { check_line "$CHECK" fail "projects folder syncing (parity): LANEHOST_ROOT_PATH is not an absolute path" "$OWNER"; exit $?; }
  if [ "$rp" = / ]; then at=root; else at=${rp//[[:cntrl:]]/?}; fi
  dfo=$(df -P -B1 -- "$rp" 2>/dev/null); drc=$?
  avail=$(printf '%s\n' "$dfo" | awk 'NR == 2 && $4 ~ /^[0-9]+$/ && length($4) <= 18 { print $4 }')
  if [ "$drc" -ne 0 ] || [ -z "$avail" ]; then
    check_line "$CHECK" fail "projects folder syncing (parity): $at free space unreadable" "$OWNER"; exit $?
  fi
  avail=$((10#$avail))
  free=$(( avail / 1073741824 ))   # shown rounded down, never up
  if [ "$avail" -lt $(( m * 1073741824 )) ]; then
    check_line "$CHECK" fail "projects folder syncing (parity): $at ${free} GiB free, under ${m} GiB" "$OWNER"; exit $?
  fi
  room="$at ${free} GiB free (min ${m} GiB)"
  canon rP "$P" && [ -d "$rP" ] || {
    check_line "$CHECK" warn "projects folder syncing (parity): sync-conflict files not counted (the tree's real path is unreadable), $room" "$OWNER"; exit $?; }
  CF=$(mktemp -- "$ST/conflicts.XXXXXX" 2>/dev/null) && [ -f "$CF" ] || { CF="";
    check_line "$CHECK" warn "projects folder syncing (parity): sync-conflict files not counted (no results file), $room" "$OWNER"; exit $?; }
  timeout -k 5 "$ct" ionice -c3 nice -n 15 find "$rP" \( -name .stversions -o -name .git \) -prune \
    -o \( -type f -o -type l \) -name '*.sync-conflict-*' -print0 > "$CF" 9>&- 2>/dev/null; frc=$?
  # xreview #661 r3 #1: mapfile's status is not proof of a read (a directory opens, its read fails, mapfile says 0 with
  # no records). The results must still be a plain file, and tr, which does fail on a failed read, must count as many
  # NUL-ended records as mapfile kept; anything else is "not counted"
  mrc=1
  if [ "$frc" -eq 0 ] && [ -f "$CF" ] && [ ! -L "$CF" ]; then
    { mapfile -d '' -t hits < "$CF" && nrec=$(tr -cd '\000' < "$CF" | wc -c) && [ "$nrec" -eq "${#hits[@]}" ] && mrc=0; } 2>/dev/null
  fi
  rm -f -- "$CF" 2>/dev/null || rmdir -- "$CF" 2>/dev/null; CF=""
  if [ "$frc" -ne 0 ]; then
    check_line "$CHECK" warn "projects folder syncing (parity): sync-conflict files not counted (the walk ended rc=$frc), $room" "$OWNER"; exit $?
  fi
  if [ "$mrc" -ne 0 ]; then
    check_line "$CHECK" warn "projects folder syncing (parity): sync-conflict files not counted (the results could not be read), $room" "$OWNER"; exit $?
  fi
  if [ "${#hits[@]}" -gt 0 ]; then
    while IFS= read -r -d '' f; do
      f="${f#"$rP"/}"; first="$first${first:+ }${f//[[:cntrl:]]/?}"
    done < <(printf '%s\0' "${hits[@]}" | LC_ALL=C sort -z | head -z -n 3)
    say "projects folder syncing: ${#hits[@]} sync-conflict files"
    check_line "$CHECK" warn "projects folder syncing (parity): ${#hits[@]} sync-conflict files (first: $first), $room" "$OWNER"; exit $?
  fi
  check_line "$CHECK" ok "projects folder syncing (parity): 0 sync-conflict files, $room" "$OWNER"; exit $?
}

# The precondition, checked, not assumed (Sen 2026-12-23 08:2x, after #431): git moves these trees only while
# Syncthing does not. A folder that is syncing, or whose state cannot be read, makes the run refuse before the
# whitelist is read and before any git call: no clone is fetched, moved or even opened. Two writers of one tree
# (Syncthing delivering files, git checking them out) is the conflict this whole design exists to avoid.
# The state is read again before each clone's first git call and once after the last (#627 r1 #1): a folder SEEN
# unpaused at any read stops the run there, with a fail line. These reads detect; they do not exclude. A folder resumed
# and paused again between two reads is never seen, and git may have written alongside Syncthing meanwhile (#627 r2
# #1). That the folder stays paused is the operator's precondition (the sync-replacement design pauses it on the lane
# hosts, and only a person resumes it); this script checks it as often as it can, and never claims more.
fs=$(folder_state)
[ "$fs" = syncing ] && parity   # no git call; parity exits
if [ "$fs" != paused ]; then
  say "projects folder $fs: refused, no clone touched (the folder must read paused or syncing)"
  check_line "$CHECK" fail "projects folder $fs: no clone touched (its state cannot be read; Syncthing and git could both write the trees)" "$OWNER"
  exit $?
fi

[ -r "$P/.stignore" ] || { check_line "$CHECK" fail "no whitelist (${P/#$HOME/\~}/.stignore unreadable)" "$OWNER"; exit $?; }
mapfile -t names < <(sed -n 's:^!/\([A-Za-z0-9][A-Za-z0-9._-]*\)$:\1:p' "$P/.stignore" | grep -v -x -F .stignore)
[ "${#names[@]}" -gt 0 ] || { check_line "$CHECK" fail "the whitelist names no clone" "$OWNER"; exit $?; }

# A known gap, named (Sen 2026-12-23 08:4x, Flow 7028f622): LANEHOST_SKIP="name=reason[;name=reason…]" leaves a
# whitelisted clone alone (never opened, no git call) and names it on the line, which stays ok. It is set in a
# per-host drop-in of the unit, never by editing .stignore: the whitelist IS the Syncthing ignore file, so editing
# it changes what syncs to the host (topology, JP's). Each reason must name the Flow row that closes the gap
# ("credential gap, row c782e97a"), so a skip is never anonymous, and the drop-in goes when that row closes. A
# malformed value fails before any clone is touched; a skip that names no whitelisted clone warns (stale).
# So with a skip set, ok means every clone NOT skipped is healthy; the skipped one is named, never vouched for
# (#627 r1 #3), and its row says whether the reason still holds.
#   gpu1: ~/.config/systemd/user/dreamteam-lanehost-repo-pull.service.d/50-skip.conf
#         [Service]
#         Environment="LANEHOST_SKIP=dreamspace=credential gap, row c782e97a"
declare -A skip=()
SK_NAME='^[A-Za-z0-9][A-Za-z0-9._-]*$'
SK_WHY='^[A-Za-z0-9][-A-Za-z0-9 ,._:/()]{0,79}$'
SK_ROW='(^|[ ,(])row [0-9a-f]{8}($|[ ,.)])'
sk_bad() { check_line "$CHECK" fail "LANEHOST_SKIP malformed ($1): each entry is name=reason, the reason naming its Flow row (row <8 hex>); no clone touched" "$OWNER"; exit $?; }
if [ -n "${LANEHOST_SKIP:-}" ]; then
  [[ "$LANEHOST_SKIP" != *$'\n'* ]] || sk_bad "a newline"
  IFS=';' read -r -a sk_ents <<<"$LANEHOST_SKIP"
  for e in "${sk_ents[@]}"; do
    e="${e#"${e%%[![:space:]]*}"}"; e="${e%"${e##*[![:space:]]}"}"   # trimmed
    [ -n "$e" ] || continue
    [[ "$e" == *=* ]] || sk_bad "an entry without ="
    sn="${e%%=*}"; sr="${e#*=}"
    [[ "$sn" =~ $SK_NAME ]] || sk_bad "a name that is not plain"
    [[ "$sr" =~ $SK_WHY ]] || sk_bad "a reason that is empty, too long or not plain"
    [[ "$sr" =~ $SK_ROW ]] || sk_bad "a reason that names no Flow row"
    [ -z "${skip[$sn]+x}" ] || sk_bad "a name given twice"
    skip[$sn]=$sr
  done
fi

ORIGIN_RE="${LANEHOST_ORIGIN_RE:-^(https://github\.com/|git@github\.com(-[A-Za-z0-9._-]+)?:)(jphein|techempower-org)/[A-Za-z0-9._-]+$}"
# every git call: bounded, the lock fd closed, no hook or fsmonitor of the clone's config, no automatic gc or
# maintenance, no submodule recursion (r1 #2, r2 #3)
g() { timeout -k 5 "$FT" git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c gc.auto=0 -c maintenance.auto=false \
        -c submodule.recurse=false -C "$1" "${@:2}" 9>&-; }
n=0 upd=0 cur=0 absent=0 tried=0 netfail=0 begun=0 refused=() far=() skipped=()
resumed() {   # resumed <state> <where>: the folder is no longer paused; stop with nothing more touched
  say "projects folder $1 $2: stopped, nothing more touched"
  check_line "$CHECK" fail "projects folder became $1 $2, after $begun clone(s): nothing more touched (this run requires the folder to stay paused)" "$OWNER"
  exit $?
}
refuse() { say "$name refused: $1"; refused+=("$name: $1"); }   # $name: the clone in hand
toofar() { [ "$1" -le "$WARN_AT" ] || far+=("$name"); }
for name in "${names[@]}"; do
  if [ -n "${skip[$name]+x}" ]; then say "$name skipped: ${skip[$name]}"; skipped+=("$name: ${skip[$name]}"); continue; fi
  d="$P/$name"
  [ -L "$d" ] && continue
  [ -e "$d" ] || { absent=$((absent+1)); continue; }
  n=$((n+1))
  # a repository of its own: a real .git directory whose top is this entry, never a parent's repo or a gitfile (r1 #2)
  if [ ! -d "$d/.git" ] || [ -L "$d/.git" ]; then refuse "not a git clone (no .git directory of its own)"; continue; fi
  fs2=$(folder_state); [ "$fs2" = paused ] || resumed "$fs2" "mid-run, at $name"   # before its first git call
  begun=$((begun+1))
  top=$(g "$d" rev-parse --show-toplevel 2>/dev/null) || top=""
  [ -n "$top" ] && [ "$top" = "$(cd -P -- "$d" && pwd)" ] || { refuse "not a git clone at its own top"; continue; }
  url=$(g "$d" remote get-url origin 2>/dev/null) || url=""
  [[ "$url" =~ $ORIGIN_RE ]] || { refuse "origin is not an allowed GitHub repo"; continue; }   # never printed
  gd=$(g "$d" rev-parse --absolute-git-dir 2>/dev/null) || { refuse "cannot read its git dir"; continue; }
  busy=""
  for f in index.lock MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    [ -e "$gd/$f" ] && { busy=$f; break; }
  done
  [ -z "$busy" ] || { refuse "an operation in progress or a lock left behind ($busy)"; continue; }
  # the default branch from origin itself, never a local origin/HEAD that may be stale (r1 #4)
  tried=$((tried+1))   # from here on the clone asks origin; netfail counts the ones origin never answered
  # the whole answer first, its status checked, then parsed: output followed by a failure is no answer (r3 #2)
  lsr=$(g "$d" ls-remote --symref origin HEAD 2>/dev/null) \
    || { netfail=$((netfail+1)); refuse "fetch failed (origin's default branch unreadable)"; continue; }
  def=$(awk '$1 == "ref:" && $3 == "HEAD" && index($2, "refs/heads/") == 1 { print substr($2, 12); exit }' <<<"$lsr")
  [ -n "$def" ] || { netfail=$((netfail+1)); refuse "fetch failed (origin's default branch unreadable)"; continue; }
  if [[ ! "$def" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ || "$def" == *..* ]]; then refuse "origin's default branch name is not plain"; continue; fi
  # the tracking ref must not be symbolic: the fetch would update the ref it names, a local branch included (r2 #1)
  g "$d" symbolic-ref -q "refs/remotes/origin/$def" >/dev/null 2>&1; src=$?
  if [ "$src" -eq 0 ]; then refuse "refs/remotes/origin/$def is a symbolic ref"; continue; fi
  [ "$src" -eq 1 ] || { refuse "cannot read refs/remotes/origin/$def"; continue; }
  # exactly that branch into exactly its tracking ref; --refmap= ignores every configured refspec (r1 #2)
  if ! g "$d" fetch -q --no-tags --no-recurse-submodules --refmap= origin "+refs/heads/$def:refs/remotes/origin/$def" 2>/dev/null; then
    netfail=$((netfail+1)); refuse "fetch failed"; continue
  fi
  br=$(g "$d" symbolic-ref -q --short HEAD 2>/dev/null)
  behind=$(g "$d" rev-list --count "HEAD..refs/remotes/origin/$def" 2>/dev/null) || { refuse "cannot count against origin/$def"; continue; }
  if [ "$br" != "$def" ]; then refuse "on ${br:-a detached HEAD}, not $def, behind $behind"; toofar "$behind"; continue; fi
  # tracked changes refuse a clone whether or not it is behind; a status that fails is never "clean" (r1 #3, #4).
  # --ignore-submodules=none: a submodule.<name>.ignore or diff.ignoreSubmodules setting would hide a submodule whose
  # checked-out commit is not the one the superproject records (r4 #1)
  st=$(g "$d" status --porcelain --untracked-files=no --ignore-submodules=none 2>/dev/null) || { refuse "git status failed, behind $behind"; toofar "$behind"; continue; }
  if [ -n "$st" ]; then refuse "local changes to tracked files, behind $behind"; toofar "$behind"; continue; fi
  # status cannot see a change behind an assume-unchanged or skip-worktree entry: any such entry refuses (r3 #1)
  idx=$(g "$d" ls-files -v 2>/dev/null) || { refuse "cannot read the index, behind $behind"; toofar "$behind"; continue; }
  hid=$(grep -cE '^([a-z]|S) ' <<<"$idx") || true
  if [ "$hid" -gt 0 ]; then
    refuse "$hid index entries hide changes (assume-unchanged or skip-worktree), behind $behind"; toofar "$behind"; continue
  fi
  if [ "$behind" -eq 0 ]; then cur=$((cur+1)); continue; fi
  old=$(g "$d" rev-parse --short HEAD)
  # --no-overwrite-ignore: an ignored untracked file in the way refuses the merge too (git's default overwrites it)
  if out=$(g "$d" merge --ff-only --no-overwrite-ignore -q "refs/remotes/origin/$def" 2>&1); then
    upd=$((upd+1)); say "$name: $old -> $(g "$d" rev-parse --short HEAD) ($behind commits)"
  else
    refuse "merge --ff-only refused ($(printf '%s' "$out" | head -1 | cut -c1-80)), behind $behind"
    toofar "$behind"
  fi
done

fs2=$(folder_state); [ "$fs2" = paused ] || resumed "$fs2" "before the run ended (the last clone's git work may have overlapped)"
fact="projects folder $fs, $n clones: $upd updated, $cur current"
[ "${#skipped[@]}" -eq 0 ] || fact="$fact, ${#skipped[@]} skipped ($(IFS=';'; printf '%s' "${skipped[*]}" | sed 's/;/; /g'))"
stale=()
for sn in "${!skip[@]}"; do
  hit=0; for name in "${names[@]}"; do [ "$name" = "$sn" ] && { hit=1; break; }; done
  [ "$hit" -eq 1 ] || stale+=("$sn")
done
[ "${#stale[@]}" -eq 0 ] || fact="$fact, LANEHOST_SKIP names no whitelisted clone: $(printf '%s\n' "${stale[@]}" | LC_ALL=C sort | paste -sd' ')"
[ "${#refused[@]}" -eq 0 ] || fact="$fact, ${#refused[@]} refused ($(IFS=';'; printf '%s' "${refused[*]}" | sed 's/;/; /g'))"
[ "$absent" -eq 0 ] || fact="$fact, $absent absent"
[ "${#far[@]}" -eq 0 ] || fact="$fact, more than $WARN_AT behind: ${far[*]}"
# "every fetch failed" only when every clone that asked origin got no answer: clones refused before they asked (a
# lock, an operation in progress) or for a local reason after it answered (a symbolic ref) are a warn (r2 #6)
if [ "$tried" -gt 0 ] && [ "$netfail" -eq "$tried" ]; then
  check_line "$CHECK" fail "every fetch failed ($fact)" "$OWNER"
elif [ "${#refused[@]}" -gt 0 ] || [ "$absent" -gt 0 ] || [ "$n" -eq 0 ] || [ "${#stale[@]}" -gt 0 ]; then
  check_line "$CHECK" warn "$fact" "$OWNER"
else
  check_line "$CHECK" ok "$fact" "$OWNER"
fi
