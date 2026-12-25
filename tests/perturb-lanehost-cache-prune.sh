#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the lane-host prune (the root orchestrator scripts/host/lanehost-prune,
# the user-mode steps scripts/lanehost-cache-prune.sh and scripts/lanehost-prune-fs.py, the units, the installer and the
# acceptance, and the clones lock in scripts/heavy-run.sh), each applied to a COPY of the files the suites read; each
# must turn its suite red. A mutation whose text is not found exactly once prints NOT APPLIED and fails the harness.
#   ONLY='<regex>' runs the mutants whose label matches. The suite per mutant: P (default) test-lanehost-cache-prune.sh,
#   U test-lanehost-prune-orchestrator.sh, I test-lanehost-prune-install.sh, H test-heavy-run.sh (about 7 min a run).
#   PERTURB_SHARD=k/n runs every n-th mutant from the k-th (0-based), for parallel runs; PERTURB_CHECK_ONLY=1 only
#   checks that each mutation applies (no copy, no suite); PERTURB_BASE_H=1 adds the heavy-run baseline.
set -uo pipefail
# source is always what runs: no mutant may load a previous one's .pyc (tests/test-perturb-bytecode.sh, friction row 537)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lcp.XXXXXX") || exit 2
trap 'chmod -R u+rwx -- "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
red=0; notred=0; na=0; to=0; idx=0
S=scripts/lanehost-cache-prune.sh; U=systemd/system/dreamteam-lanehost-cache-prune@ M=scripts/lanehost-mark-disposable.sh
O=scripts/host/lanehost-prune; F=scripts/lanehost-prune-fs.py; HR=scripts/heavy-run.sh
IN=scripts/host/lanehost-prune-install; AC=scripts/host/lanehost-prune-accept
suite() { case "$1" in U) echo tests/test-lanehost-prune-orchestrator.sh ;; I) echo tests/test-lanehost-prune-install.sh ;; H) echo tests/test-heavy-run.sh ;; *) echo tests/test-lanehost-cache-prune.sh ;; esac; }
fresh() {   # a copy of what the suites read, at $T/r (lane-registry.sh and its libs for 9.7; lane-tmp-run.sh for heavy-run)
  rm -rf -- "$T/r"; mkdir -p "$T/r/tests" "$T/r/systemd" "$T/r/docs"
  cp -r "$R/scripts" "$T/r/"
  cp "$R/tests/test-lanehost-cache-prune.sh" "$R/tests/test-lanehost-prune-orchestrator.sh" "$R/tests/test-lanehost-prune-install.sh" \
     "$R/tests/lanehost_prune_unit.py" "$R/tests/test-heavy-run.sh" "$T/r/tests/"
  cp "$R"/$U.* "$T/r/systemd/"; cp "$R/docs/CHECKS.md" "$T/r/docs/"
}
m() {   # m <label> <file> <old> <new> [suite]
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  idx=$((idx+1)); [ -z "${PERTURB_SHARD:-}" ] || [ $(( (idx - 1) % ${PERTURB_SHARD#*/} )) = "${PERTURB_SHARD%/*}" ] || return 0
  if [ -n "${PERTURB_CHECK_ONLY:-}" ]; then   # only: does each mutation's text occur exactly once? (no copy, no suite)
    OLD="$3" python3 -I -c 'import os, sys; sys.exit(0 if open(sys.argv[1], encoding="utf-8").read().count(os.environ["OLD"]) == 1 else 3)' "$R/$2" \
      && echo "$1: applies" || { echo "$1: NOT APPLIED"; na=$((na+1)); }
    return
  fi
  fresh
  OLD="$3" NEW="$4" python3 -I - "$T/r/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  local st; st=$(suite "${5:-P}")
  out=$(timeout -k 10 "$TO" bash "$T/r/$st" 2>&1); rc=$?
  if [ "$rc" = 0 ]; then echo "$1: STILL GREEN"; notred=$((notred+1))
  elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo "$1: TIMEOUT after ${TO}s (not a kill)"; to=$((to+1))
  else echo "$1: red ($(printf '%s\n' "$out" | grep -m1 '^FAIL: ' | cut -c7-80))"; red=$((red+1)); fi
}
# a run that times out is never counted as red: on a loaded host one pass took 13 min (serialhub 12-24 15:35)
TO=${PERTURB_TIMEOUT:-1800}; [[ "$TO" =~ ^[0-9]{1,5}$ ]] || { echo "PERTURB_TIMEOUT is not a number of seconds"; exit 22; }
[ -n "${PERTURB_CHECK_ONLY:-}" ] || for b in P U I ${PERTURB_BASE_H:+H}; do   # the baselines (H only with PERTURB_BASE_H=1: the heavy-run suite is long)
  fresh; out=$(timeout -k 10 "$TO" bash "$T/r/$(suite $b)" 2>&1); rc=$?
  if [ "$rc" = 0 ]; then echo "baseline $b: green"; else echo "baseline $b: RED rc=$rc (stop)"; printf '%s\n' "$out" | grep '^FAIL: ' | head -5; exit 1; fi
done
# --- what the dry run does, the keep list, the lanes, the reasons (the user-mode evaluation) ---------------------------
m "a dry run calls the tools and removes" $O '    if not ctx.commit:
        for kind, path, _, _ in cands:' '    if False:
        for kind, path, _, _ in cands:'
m "the keep file is ignored"          $S 'elif [ -n "${keep[$e]-}" ]; then r=keep' 'elif false; then r=keep'
m "the lead's clones are not named"   $S 'for k in realm-cloud-lead rc-conf claude-config pbx-deploy keep-j5; do' 'for k in keep-j5; do'
m "a lane's cwd is not kept"          $S 'elif lane_holds "$e"; then r=lane' 'elif false; then r=lane'
m "a lane cwd inside does not keep"   $S '|| [[ "$c" == "$1"/* ]] ' ''
m "a lane cwd around does not keep"   $S ' || [[ "$1" == "$c"/* ]]' ''
m "an unread registry is ok"          $S '[ "$lrc" = 0 ] || fail_now' 'true || fail_now'
m "a malformed record is ok"          $S '[ "$bad" = 0 ] || fail_now' 'true || fail_now'
m "a gone lane cwd still holds"       $S 'if r=$(realpath -e -- "$c" 2>/dev/null)' 'if r=$(realpath -m -- "$c" 2>/dev/null)'
# no mutant for "list without --all": test 9.7 records the lane on this host, so both forms list it (equivalent here)
m "a busy clone is a candidate"       $S 'elif [ -n "${held[$n]-}" ] || [ -n "${held[/]-}" ]; then r=busy' 'elif false; then r=busy'
m "a recent clone goes"               $S 'elif recent "$e"; then r=recent' 'elif false; then r=recent'
m "recency reads the fetch's files"   $S '"$g/HEAD" "$g/index" "$g/logs/HEAD" "$g/refs/heads"' '"$g"'
m "an operation in progress goes"     $S 'elif inprogress "$e"; then r="in progress"' 'elif false; then r="in progress"'
m "a dirty clone goes"                $S 'elif dirty "$e"; then r=dirty' 'elif false; then r=dirty'
m "a stash goes"                      $S 'elif stashed "$e"; then r=stash' 'elif false; then r=stash'
m "an unpushed clone goes"            $S 'elif ! push_ok "$e"; then r=$PS' 'elif false; then r=$PS'
m "local branches are not read"       $S 'rev-list -n 1 HEAD --branches --tags --not' 'rev-list -n 1 HEAD --not'
m "an unmarked clone is a candidate"  $S 'marked "$e"; mrc=$?' 'marked "$e" || true; mrc=0'
m "a symlinked marker is a marker"    $S '[ ! -L "$m" ] || return 2' 'true || return 2'
m "a garbled marker is a marker"      $S '[[ "$o" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ && "$s" =~' 'true || [[ "$o" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ && "$s" =~'
m "a moved HEAD goes"                 $S 'elif moved "$e"; then r=moved' 'elif false; then r=moved'
m "a linked worktree goes"            $S 'elif worktrees "$e"; then r=worktrees' 'elif false; then r=worktrees'
m "a failed rev-list is pushed"       $S '2>/dev/null) || return 1   # failed = NOT pushed' '2>/dev/null) || { PS=""; return 0; }   # failed = NOT pushed'
# no mutant for "a failed ls-remote is pushed" alone: its tip list is then empty, and no tip is not pushed (equivalent)
m "a symlinked keep file is read"     $S '[ -f "$KEEP" ] && [ ! -L "$KEEP" ] && [ -r "$KEEP" ] || fail_now' '[ -f "$KEEP" ] && [ -r "$KEEP" ] || fail_now'
m "the marker names another sha"      $M "\"\$owner\" \"\$sha\" \"\$(date +%s)\"" "\"\$owner\" \"\${sha:0:39}x\" \"\$(date +%s)\""
m "the marker dirties the clone"      $M "grep -qxF '/.disposable' \"\$ex\" 2>/dev/null || printf '/.disposable\\n' >> \"\$ex\" || exit 1" 'true'
m "the marker takes any owner"        $M '[[ "$owner" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ ]] || {' 'true || {'
m "a symlink entry is a clone"        $S 'if [ -L "$e" ] || [ ! -d "$e" ]' 'if [ ! -d "$e" ]'
m "a worktree's .git file is a clone" $S '[ ! -d "$e/.git" ] || [ -L "$e/.git" ]' '[ ! -e "$e/.git" ]'
m "the floor is a GiB short"          $S '[ "$fb" -ge $((floor * 1073741824)) ] || warn=1' '[ "$fb" -ge $((floor * 1073741824 - 1073741824)) ] || warn=1'
m "free space unread is ok"           $S 'fb=$(free_bytes) || {' 'fb=$(free_bytes || echo 99999999999) || {'
m "a failed tool is not named"        $S "|| printf 'FAILED\\t%s failed\\n' \"\$cmd\"" '|| true'
m "a removal is not printed"          $O 'print("removed %s (%s KiB, HEAD' 'str("removed %s (%s KiB, HEAD'
m "a pytest removal is not printed"   $O 'print("removed %s (%s KiB, pytest' 'str("removed %s (%s KiB, pytest'
m "held by names origin/HEAD"         $S "awk -F'\\t' '\$2 == \"\" { print \$1; exit }'" "awk -F'\\t' '{ print \$1; exit }'"
m "an age of 0 days is accepted"      $S '[ "$((10#$days))" -ge 1 ]' '[ "$((10#$days))" -ge 0 ]'
m "a run dir of today goes"           $S '-ge 86400 ] || continue' '-ge 0 ] || continue'
m "a live pid's run dir is eligible"  $S '    [ ! -e "/proc/$((10#${BASH_REMATCH[1]}))" ] || continue
' ''
m "a held run dir is eligible"        $S '    held_under "$r" && continue
' ''
m "a symlinked run dir is a run dir"  $S '[ -d "$r" ] && [ ! -L "$r" ] && [ ! -L "${r%/*}" ] || continue' '[ -d "$r" ] || continue'
m "no pytest dir is removed"          $O 'f[1] in ("clone", "pytest")' 'f[1] in ("clone",)'
# no mutant for the name pattern: an entry not named run-<pid>-<epoch> fails the regex too (equivalent here)
# --- the remotes: inventory first, no fetch in a dry run, tips by sha only, refs and tags (r2 findings 3, 6) -------------
m "the dry run fetches"               $S '  if [ "$commit" = 1 ]; then   # only the tip objects' '  if true; then   # only the tip objects'
m "the fetch writes refs (no refmap)" $S 'fetch -q --no-tags --refmap= --no-write-fetch-head' 'fetch -q --no-tags --no-write-fetch-head'
m "the fetch prunes"                  $S '--no-auto-gc --no-prune \' '--no-auto-gc --prune \'
m "a ref moved by the fetch is fine"  $S '    [ "$inv2" = "$INV" ] || return 1' '    :'
m "notes refs are fine"               $S "refs/remotes/.+|)\$'" "refs/remotes/.+|refs/notes/.+|)\$'"
m "odd refs are not read"             $S 'elif oddrefs "$e"; then r=refs' 'elif false; then r=refs'
m "tags are not checked"              $S '    PS=tag; return 1' '    :'
m "a tag is matched by name only"     $S 'grep -qxF "$o"$'"'"'\t'"'"'"$ref"' 'grep -qF "$ref"'
# --- the root orchestrator: privilege separation (r2 finding 5's design, 00:10) --------------------------------------------
m "steps run unwrapped (git as root)" $O '        if is_root() or self.assume_root:' '        if is_root():'
m "a capability set is kept"          $O ', "--bounding-set=-all"]' ']'
m "the bus reaches a step"            $O 'UNSET = ("DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "DBUS_SYSTEM_BUS_ADDRESS")' 'UNSET = ()'
m "as root the env is inherited"      $O '        if is_root():
            h = self.pw.pw_dir' '        if False:
            h = self.pw.pw_dir' U
m "as root a seam is honoured"        $O 'def seams():
    return not is_root()' 'def seams():
    return True' U
m "it runs for root"                  $O '        if pw.pw_uid == 0:' '        if False:' U
m "a user-owned flag is accepted"     $O 'st.st_uid != 0 or st.st_mode & 0o022' 'st.st_mode & 0o022' U
m "root's lock open follows symlinks" $O '            nfd = os.open(c, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd)' '            nfd = os.open(c, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC, dir_fd=fd)' U
m "root's lock may be a fifo"         $O '    if not stat.S_ISREG(st.st_mode) or st.st_uid != ctx.pw.pw_uid:' '    if st.st_uid != ctx.pw.pw_uid:' U
# --- the clones lock (r2 finding 4) ----------------------------------------------------------------------------------------
m "the lock is not taken"             $O '        fcntl.flock(lfd, fcntl.LOCK_EX | fcntl.LOCK_NB)' '        pass'
m "the lock is taken shared"          $O 'fcntl.LOCK_EX | fcntl.LOCK_NB' 'fcntl.LOCK_SH | fcntl.LOCK_NB'
m "the lock file follows a symlink"   $F 'os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK' 'os.O_WRONLY | os.O_CREAT | os.O_NONBLOCK'
m "heavy-run takes no clones lock"    $HR 'if ! flock -s -n "$clk"; then' 'if false; then' H
m "heavy-run takes it exclusive"      $HR 'if ! flock -s -n "$clk"; then' 'if ! flock -x -n "$clk"; then' H
m "the job inherits the clones lock"  $HR 'env --default-signal=HUP,INT -- "${JOB[@]}" 9>&- {clk}>&- <&0 &' 'env --default-signal=HUP,INT -- "${JOB[@]}" 9>&- <&0 &' H
m "heavy-run locks through a symlink" $HR 'if [ -L "$CLK" ] || { [ -e "$CLK" ] && [ ! -f "$CLK" ]; }; then' 'if false; then' H
# --- the scan (r2 finding 5) -----------------------------------------------------------------------------------------------
m "an unreadable process is ok"       $O '    if sc.blind:
        return report' '    if False:
        return report'
m "a zombie is unreadable"            $O 'ZOMBIE = ("Z", "X")' 'ZOMBIE = ()'
m "a name is exempt (ssh-agent)"      $O '        def unread(what, err):
' '        def unread(what, err):
            if name == "ssh-agent":
                return
'
m "a non-dumpable process is skipped" $O '        name = st.get("Name", "?")
' '        name = st.get("Name", "?")
        if os.stat(pd).st_uid != os.getuid():
            continue
' U
m "an empty scan is fine"             $O '    if sc.pids == 0:
        sc.blind.append' '    if False:
        sc.blind.append'
m "an unreadable fd is fine"          $O '                    unread("fd/" + f, e.errno)' '                    pass' U
m "blind at a rescan keeps one only"  $O '            blind = sc.blind[0]
            break
        if holds(sc, path):' '            lines.append("CHANGED\t%s" % kind)
            continue
        if holds(sc, path):'
# no mutant for "no rescan before the stage" alone: the rescan after the stage sees the same process (a second wall)
m "no rescan after the stage"         $O '        if sc.blind or holds(sc, os.path.join(parent, staged)) or holds(sc, path):' '        if sc.blind:'
# --- the removal: bound to the checked dir, every final check again (r2 finding 4) ------------------------------------------
m "no recheck before the removal"     $O '        rc, out, _ = ctx.sh("--recheck", kind, path, ident, pident)
        if rc != 0:' '        rc, out, _ = ctx.sh("--recheck", kind, path, ident, pident)
        if False:'
m "stage takes another dir"           $F '    if not same(os.fstat(cfd), want):
        os.close(cfd)
        raise Refused("%s is no longer the directory that was checked (dev:ino changed)" % where)' '    pass'
# no mutant for the recheck's own dev:ino pin alone: stage pins the same dev:ino (a second wall)
m "the walk follows symlinks"         $F 'O_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC' 'O_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC'
m "the keep list is not reread"       $S '  [ -z "${keep[$RP]-}" ] || fail_now "keep"' '  :'
m "the lanes are not reread"          $S '  ! lane_holds "$RP" || fail_now "lane"' '  :'
# no single mutant for "a re-mark passes": the recheck reads the mark time twice (recent() before the fetch, the explicit
# compare after it), each for its own moment; test 14.15 re-marks before both
m "a mount inside is entered"         $F '        if hits:
            raise Refused' '        if False:
            raise Refused'
m "a refused delete is not put back"  $O '            if rc == 1:  # refused before anything' '            if False:  # refused before anything'
# --- the units ---------------------------------------------------------------------------------------------------------------
m "the service is a dry run"          $U.service 'lanehost-prune %i --commit' 'lanehost-prune %i'
m "the service runs at full I/O"      $U.service 'IOSchedulingClass=idle' 'IOSchedulingClass=best-effort'
m "the timer is daily"                $U.timer 'OnCalendar=Sun *-*-* 04:40' 'OnCalendar=*-*-* 04:40'
m "the service runs as the user"      $U.service 'Type=oneshot
' 'Type=oneshot
User=%i
'
m "the tree is writable"              $U.service 'ProtectSystem=strict' 'ProtectSystem=full'
m "~ is writable"                     $U.service 'ProtectHome=read-only' 'ProtectHome=no'
m "the unit names %h"                 $U.service 'ReadWritePaths=/home/%i/srv/wt' 'ReadWritePaths=%h/srv/wt'
m "root keeps every capability"       $U.service 'CapabilityBoundingSet=CAP_SETUID CAP_SETGID CAP_SYS_PTRACE CAP_DAC_READ_SEARCH CAP_SETPCAP' 'CapabilityBoundingSet='
m "new privileges are allowed"        $U.service 'NoNewPrivileges=yes' 'NoNewPrivileges=no'
m "the user's sockets stay reachable" $U.service 'InaccessiblePaths=/run/user /run/dbus' 'InaccessiblePaths=/run/dbus'
m "the bus address stays set"         $U.service 'UnsetEnvironment=DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR' 'UnsetEnvironment=XDG_RUNTIME_DIR'
m "the unit runs unaccepted"          $U.service 'ConditionPathExists=/var/lib/dreamteam/lanehost-prune.accepted' 'ConditionPathExists=/'
# --- the installer and the acceptance ----------------------------------------------------------------------------------------
m "--enable needs no flag"            $IN 'if flag_ok; then' 'if true; then' I
m "the read-back is skipped"          $IN '[[ "$want" =~ ^[0-9a-f]{64}$ ]] && [ "$got" = "$want" ] ||' 'true ||' I
m "a group-writable flag counts"      $IN '  case "$(stat -c %A "$ACCEPTED" 2>/dev/null)" in ?????w????|????????w?) return 1 ;; esac
' '' I
m "an unknown unit key passes"        $AC '*) reject "the unit has [Service] $k' '*) : "the unit has [Service] $k' I
m "the positive control is skipped"   $AC '|| reject "systemd-run --user does not work' '|| : "systemd-run --user does not work' I
m "a reached probe passes"            $AC '|| reject "a user-mode step of the unit reached' '|| : "a user-mode step of the unit reached' I
m "a wrong throwaway result passes"   $AC '[ -n "$line" ] || reject "the throwaway run printed no CHECK line (rc $rc)"' ':' I
echo "mutants: $red red, $notred still green, $to timed out, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ] && [ "$to" = 0 ]
