#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of CHECK lanehost-cache-prune (scripts/lanehost-cache-prune.sh and
# its units), each applied to a COPY of the files the suite reads; each must turn tests/test-lanehost-cache-prune.sh
# red. A mutation whose text is not found once prints NOT APPLIED and fails the harness.
#   ONLY='<regex>' runs the mutants whose label matches.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lcp.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0; to=0
S=scripts/lanehost-cache-prune.sh; U=systemd/dreamteam-lanehost-cache-prune@ M=scripts/lanehost-mark-disposable.sh
fresh() {   # a copy of what the suite reads, at $T/r (lane-registry.sh and its libs for 9.7)
  rm -rf -- "$T/r"; mkdir -p "$T/r/tests" "$T/r/systemd" "$T/r/docs"
  cp -r "$R/scripts" "$T/r/"; cp "$R/tests/test-lanehost-cache-prune.sh" "$T/r/tests/"
  cp "$R"/$U.* "$T/r/systemd/"; cp "$R/docs/CHECKS.md" "$T/r/docs/"
}
m() {   # m <label> <file> <old> <new>
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  fresh
  OLD="$3" NEW="$4" python3 -I - "$T/r/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  out=$(timeout -k 10 "$TO" bash "$T/r/tests/test-lanehost-cache-prune.sh" 2>&1); rc=$?
  if [ "$rc" = 0 ]; then echo "$1: STILL GREEN"; notred=$((notred+1))
  elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo "$1: TIMEOUT after ${TO}s (not a kill)"; to=$((to+1))
  else echo "$1: red ($(printf '%s\n' "$out" | grep -m1 '^FAIL: ' | cut -c7-80))"; red=$((red+1)); fi
}
# a run that times out is never counted as red: on a loaded host one pass took 13 min (serialhub 12-24 15:35)
TO=${PERTURB_TIMEOUT:-1800}; [[ "$TO" =~ ^[0-9]{1,5}$ ]] || { echo "PERTURB_TIMEOUT is not a number of seconds"; exit 22; }
fresh; out=$(timeout -k 10 "$TO" bash "$T/r/tests/test-lanehost-cache-prune.sh" 2>&1); rc=$?
if [ "$rc" = 0 ]; then echo "baseline: green"; else echo "baseline: RED rc=$rc (stop)"; printf '%s\n' "$out" | grep '^FAIL: ' | head -5; exit 1; fi
m "a dry run calls the tools"         $S 'if [ "$commit" = 1 ]; then' 'if true; then'
m "the keep file is ignored"          $S 'if [ -n "${keep[$e]-}" ]; then r=keep' 'if false; then r=keep'
m "the lead's clones are not named"   $S 'for k in realm-cloud-lead rc-conf claude-config pbx-deploy keep-j5; do' 'for k in keep-j5; do'
m "a lane's cwd is not kept"          $S 'elif lane_holds "$e"; then r=lane' 'elif false; then r=lane'
m "a lane cwd inside does not keep"   $S '|| [[ "$c" == "$1"/* ]] ' ''
m "a lane cwd around does not keep"   $S ' || [[ "$1" == "$c"/* ]]' ''
m "an unread registry is ok"          $S '[ "$lrc" = 0 ] || {' 'true || {'
m "a malformed record is ok"          $S '[ "$bad" = 0 ] || {' 'true || {'
m "a gone lane cwd still holds"       $S 'c=$(realpath -e -- "$c" 2>/dev/null)' 'c=$(realpath -m -- "$c" 2>/dev/null)'
# no mutant for "list without --all": test 9.7 records the lane on this host, so both forms list it (equivalent here)
m "a busy clone goes"                 $S 'elif [ -n "${held[$n]-}" ]; then r=busy' 'elif false; then r=busy'
m "a recent clone goes"               $S 'elif recent "$e"; then r=recent' 'elif false; then r=recent'
m "recency reads the fetch's files"   $S '"$g/HEAD" "$g/index" "$g/logs/HEAD" "$g/refs/heads"' '"$g"'
m "an operation in progress goes"     $S 'elif inprogress "$e"; then r="in progress"' 'elif false; then r="in progress"'
m "a dirty clone goes"                $S 'elif dirty "$e"; then r=dirty' 'elif false; then r=dirty'
m "a stash goes"                      $S 'elif stashed "$e"; then r=stash' 'elif false; then r=stash'
m "an unpushed clone goes"            $S 'elif unpushed "$e"; then r=unpushed' 'elif false; then r=unpushed'
m "local branches are not read"       $S 'rev-list -n 1 HEAD --branches --tags --not' 'rev-list -n 1 HEAD --not'
m "no re-check before the removal"    $S '      why[changed]=$(( ${why[changed]-0} + 1 )); continue; fi' '      :; fi'
# the opt-in marker (Sen 12-24 22:59)
m "an unmarked clone is a candidate"  $S 'marked "$e"; mrc=$?' 'marked "$e" || true; mrc=0'
m "a symlinked marker is a marker"    $S '[ ! -L "$m" ] || return 2' 'true || return 2'
m "a garbled marker is a marker"      $S '[[ "$o" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ && "$s" =~' 'true || [[ "$o" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ && "$s" =~'
m "a moved HEAD goes"                 $S 'elif moved "$e"; then r=moved' 'elif false; then r=moved'
# xreview r1 findings 2-6
m "a linked worktree goes"            $S 'elif worktrees "$e"; then r=worktrees' 'elif false; then r=worktrees'
m "a failed rev-list is pushed"       $S '2>/dev/null) || return 0   # failed = NOT pushed' '2>/dev/null) || return 1   # failed = NOT pushed'
# no mutant for "a failed ls-remote is pushed" alone: its tip list is then empty, and no tip is not pushed (equivalent)
m "the dry run prunes refs"           $S '[ "$commit" = 1 ] && prune=(--prune)' 'prune=(--prune)'
m "an unreadable process is ok"       $S '[ "$unobs" = 0 ] || {' 'true || {'
m "a zombie is unreadable"           $S '  [ "$st" = Z ] || [ "$st" = X ] && return 0' '  false && return 0'
m "no session daemon is excused"      $S 'NONDUMP="systemd (sd-pam) sshd sshd-session ssh-agent gpg-agent"' 'NONDUMP=""'
m "a symlinked ancestor is followed"  $S '    [ -d "$p" ] && [ ! -L "$p" ] || return 1' '    [ -d "$p" ] || return 1'
# no mutant for the work dir's device:inode recheck: a swapped work dir is a symlink, which the walk above refuses (equivalent here)
m "a symlinked keep file is read"     $S '[ -f "$KEEP" ] && [ ! -L "$KEEP" ] && [ -r "$KEEP" ] || fail_now' '[ -f "$KEEP" ] && [ -r "$KEEP" ] || fail_now'
m "the marker names another sha"      $M "\"\$owner\" \"\$sha\" \"\$(date +%s)\"" "\"\$owner\" \"\${sha:0:39}x\" \"\$(date +%s)\""
m "the marker dirties the clone"      $M "grep -qxF '/.disposable' \"\$ex\" 2>/dev/null || printf '/.disposable\\n' >> \"\$ex\" || exit 1" 'true'
m "the marker takes any owner"        $M '[[ "$owner" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ ]] || {' 'true || {'
m "a symlink entry is a clone"        $S 'if [ -L "$e" ] || [ ! -d "$e" ]' 'if [ ! -d "$e" ]'
m "a worktree's .git file is a clone" $S '[ ! -d "$e/.git" ] || [ -L "$e/.git" ]' '[ ! -e "$e/.git" ]'
m "the floor is a GiB short"          $S '[ "$fb" -ge $((floor * 1073741824)) ] || warn=1' '[ "$fb" -ge $((floor * 1073741824 - 1073741824)) ] || warn=1'
m "free space unread is ok"           $S 'fb=$(free_bytes) || {' 'fb=$(free_bytes || echo 99999999999) || {'
m "a failed tool is not named"        $S '|| failed+="${failed:+, }$cmd failed"' '|| true'
m "a removal is not printed"          $S "      printf 'removed %q (%s KiB, HEAD" "      : printf 'removed %q (%s KiB, HEAD"
m "a pytest removal is not printed"   $S "      printf 'removed %q (%s KiB, pytest" "      : printf 'removed %q (%s KiB, pytest"
m "held by names origin/HEAD"         $S "awk -F'\\t' '\$2 == \"\" { print \$1; exit }'" "awk -F'\\t' '{ print \$1; exit }'"
m "an age of 0 days is accepted"      $S '[ "$((10#$days))" -ge 1 ]' '[ "$((10#$days))" -ge 0 ]'
m "a run dir of today goes"          $S '-ge 86400 ] || continue' '-ge 0 ] || continue'
m "a live pid's run dir is eligible"  $S '    [ ! -e "/proc/$((10#${BASH_REMATCH[1]}))" ] || continue
' ''
m "a held run dir is eligible"        $S '    busy_now "$r" && continue
' ''
m "a symlinked run dir is a run dir"  $S '[ -d "$r" ] && [ ! -L "$r" ] && [ ! -L "${r%/*}" ] || continue' '[ -d "$r" ] || continue'
m "no pytest dir is removed"          $S 'for r in ${py_eligible[@]+"${py_eligible[@]}"}; do' 'for r in; do'
m "a pytest removal is not printed"   $S "      printf 'removed %q (%s KiB, pytest" "      : printf 'removed %q (%s KiB, pytest"
# no mutant for the name pattern: an entry not named run-<pid>-<epoch> fails the regex too (equivalent here)
m "the service is a dry run"          $U.service 'lanehost-cache-prune.sh --commit' 'lanehost-cache-prune.sh'
m "the service runs at full I/O"      $U.service 'IOSchedulingClass=idle' 'IOSchedulingClass=best-effort'
m "the timer is daily"                $U.timer 'OnCalendar=Sun *-*-* 04:40' 'OnCalendar=*-*-* 04:40'
m "a user unit (no User=)"            $U.service 'User=%i
' ''
m "the tree is writable"              $U.service 'ProtectSystem=strict' 'ProtectSystem=full'
m "~ is writable"                     $U.service 'ProtectHome=read-only' 'ProtectHome=no'
m "the unit names %h"                 $U.service 'ReadWritePaths=/home/%i/srv/wt' 'ReadWritePaths=%h/srv/wt'
echo "mutants: $red red, $notred still green, $to timed out, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ] && [ "$to" = 0 ]
