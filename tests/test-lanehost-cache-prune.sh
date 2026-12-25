#!/usr/bin/env bash
# dreamteam tests — the weekly lane-host prune (Flow 20e1c2e9): the root orchestrator scripts/host/lanehost-prune, the
# user-mode steps scripts/lanehost-cache-prune.sh and scripts/lanehost-prune-fs.py. Caches through their own tools
# (stubs here, each call logged); a clone under the work dir is a candidate ONLY when a gate marked it disposable
# (scripts/lanehost-mark-disposable.sh; Sen 12-24 22:59), and is removed only when it is a git clone (a .git directory),
# marked and untouched for the age limit, HEAD still the marked sha, no linked worktree, clean (no untracked file
# either), with no stash, no operation in progress, only heads/tags/remotes refs, every local tag on a remote as the
# same object, every local commit and HEAD on a remote's live tip, no process inside, and not on the keep list. Dry run
# unless --commit. One CHECK line.
# The orchestrator runs here as this user in its assume-root seam (LANEHOST_PRUNE_ASSUME_ROOT=1): each user-mode step
# goes through a fake setpriv that logs its argv and environment, and the scan reads only this suite's own processes
# (LANEHOST_PRUNE_SCAN_UNDER: this shell's descendants and process group). Section 13 holds xreview r1's findings,
# section 14 xreview r2's (Sen 12-25 00:03–00:10).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ORCH="$ROOT/scripts/host/lanehost-prune"
TMP="$(mktemp -d)"; BUSY=""; EXTRA=""
trap '[ -n "$BUSY" ] && kill "$BUSY" 2>/dev/null; [ -n "$EXTRA" ] && kill $EXTRA 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=gpu9 XDG_STATE_HOME="$TMP/state" \
       GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$TMP/home"
unset DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR LCP_IN_RUN LCP_AS_USER LANEHOST_PRUNE_MOUNTINFO LANEHOST_PRUNE_TEST_HOOK_AFTER_STAGE PRUNE_TEST_HOOK_BEFORE_RM
mkdir -p "$TMP/home" "$TMP/bin"
git config --file "$TMP/gitconfig" user.email t@example.invalid
git config --file "$TMP/gitconfig" user.name test
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" advice.detachedHead false
ME_USER=$(id -un); ME_UID=$(id -u); ME_GID=$(id -g)
LOCKF="$TMP/home/.cache/dreamteam/lanehost-clones.lock"

# --- stub tools: each logs its argv to $TMP/calls; $TMP/fail-<tool> makes it exit 1 ------------------------------
for t in go uv pip3 npm; do
  cat > "$TMP/bin/$t" <<EOF
#!/usr/bin/env bash
echo "$t \$*" >> "$TMP/calls"
[ ! -e "$TMP/fail-$t" ]
EOF
  chmod +x "$TMP/bin/$t"
done
# df: free bytes from $TMP/free (default 40 GiB), size 100 GiB; $TMP/df-fail makes it fail
cat > "$TMP/bin/df" <<EOF
#!/usr/bin/env bash
[ ! -e "$TMP/df-fail" ] || exit 1
f=\$(cat "$TMP/free" 2>/dev/null || echo 42949672960)
printf 'Filesystem 1-blocks Used Available Capacity Mounted on\n/dev/x 107374182400 1 %s 50%% /\n' "\$f"
EOF
chmod +x "$TMP/bin/df"
# git: the real one, except `rev-list` / `ls-remote` fail while $TMP/fail-revlist / $TMP/fail-lsremote exist. Inside a
# prune run (LCP_IN_RUN) every call is logged with who ran it: "1" through the fake setpriv (as the user), "ROOT" not.
REALGIT=$(command -v git)
cat > "$TMP/bin/git" <<EOF
#!/usr/bin/env bash
[ -z "\${LCP_IN_RUN-}" ] || printf '%s %s\n' "\${LCP_AS_USER:-ROOT}" "\$*" >> "$TMP/git.log"
for a in "\$@"; do
  [ "\$a" = rev-list ] && [ -e "$TMP/fail-revlist" ] && exit 1
  [ "\$a" = ls-remote ] && [ -e "$TMP/fail-lsremote" ] && exit 128
done
# \$TMP/fetch-moves-ref: a fetch that also writes a ref (what a configured refspec would do), for the inventory compare
if [ -e "$TMP/fetch-moves-ref" ] && [ "\${1-}" = -C ] && [ "\${3-}" = fetch ]; then
  "$REALGIT" "\$@"; r=\$?; "$REALGIT" -C "\$2" update-ref refs/tags/zz-moved HEAD; exit \$r
fi
exec "$REALGIT" "\$@"
EOF
chmod +x "$TMP/bin/git"
# setpriv: logs its argv and whether the bus or runtime dir reached it, then runs what follows -- as the user
cat > "$TMP/bin/setpriv" <<EOF
#!/usr/bin/env bash
{ printf 'ARGV %s\n' "\$*"; printf 'ENV dbus=%s xdg=%s\n' "\${DBUS_SESSION_BUS_ADDRESS+set}" "\${XDG_RUNTIME_DIR+set}"; } >> "$TMP/setpriv.log"
while [ \$# -gt 0 ] && [ "\$1" != -- ]; do shift; done; shift
LCP_AS_USER=1 exec "\$@"
EOF
chmod +x "$TMP/bin/setpriv"
# mkblind <pid>: a process in the fake /proc whose cwd cannot be read (a plain file: readlink says EINVAL)
cat > "$TMP/bin/mkblind" <<EOF
#!/usr/bin/env bash
mkdir -p "$TMP/proc/\$1" && printf 'Name:\t%s\nState:\tS (sleeping)\nPPid:\t1\nUid:\t$ME_UID $ME_UID $ME_UID $ME_UID\n' "\${2:-sleep}" > "$TMP/proc/\$1/status" && : > "$TMP/proc/\$1/cwd"
EOF
chmod +x "$TMP/bin/mkblind"
export PATH="$TMP/bin:$PATH"
MARK="$ROOT/scripts/lanehost-mark-disposable.sh"

old() { find "$1" -exec touch -h -d '30 days ago' {} + ; }
mkorigin() { git init -q --bare "$TMP/origin.git"; git clone -q "$TMP/origin.git" "$TMP/seed" 2>/dev/null
  echo a > "$TMP/seed/f"; git -C "$TMP/seed" add f; git -C "$TMP/seed" commit -qm one; git -C "$TMP/seed" push -q origin main; }
clone() { git clone -q "$TMP/origin.git" "$WT/$1" 2>/dev/null; }
# mark: what a gate does after its checkout; the marked time is then set a month back (as old() does for mtimes)
mark() { bash "$MARK" "$WT/$1" test > /dev/null || echo "mark failed: $1"
  sed -i "s/^when=.*/when=$(( $(date +%s) - 30 * 86400 ))/" "$WT/$1/.disposable"; }
# fakep <pid> <name> <cwd target>: a readable process in the fake /proc
fakep() { mkdir -p "$TMP/proc/$1/fd"; printf 'Name:\t%s\nState:\tS (sleeping)\nPPid:\t1\nUid:\t%s %s %s %s\n' "$2" "$ME_UID" "$ME_UID" "$ME_UID" "$ME_UID" > "$TMP/proc/$1/status"
  ln -sfn "$3" "$TMP/proc/$1/cwd"; ln -sfn / "$TMP/proc/$1/root"; }

setup() {   # a fresh work dir with one entry per case; every entry old unless the case says otherwise
  rm -rf "$TMP/wt" "$TMP/wt.real" "$TMP/origin.git" "$TMP/seed" "$TMP/calls" "$TMP/free" "$TMP"/fail-* "$TMP/df-fail" "$TMP/keep" "$TMP/checks" "$TMP/reg" "$TMP/pyt" "$TMP/outside-wt" "$TMP/proc" "$TMP/git.log" "$TMP/setpriv.log" "$TMP/mountinfo" "$TMP/home/.cache/dreamteam" "$TMP/fetch-moves-ref"
  mkdir -p "$TMP/pyt/realmwatch"   # pytest's per-run basetemp root (realmwatch conftest: run-<pid>-<epoch>)
  : > "$TMP/lanes"   # no lane registered: each case that needs one writes its records (lane-registry.sh list --all)
  WT="$TMP/wt"; mkdir -p "$WT"; mkorigin
  clone eligible
  clone dirty;     echo x > "$WT/dirty/new-untracked"
  clone modified;  echo b > "$WT/modified/f"
  clone unpushed;  echo c > "$WT/unpushed/g"; git -C "$WT/unpushed" add g; git -C "$WT/unpushed" commit -qm local
  clone detached-local; git -C "$WT/detached-local" switch -q --detach; echo d > "$WT/detached-local/h"
    git -C "$WT/detached-local" add h; git -C "$WT/detached-local" commit -qm detached
  clone stashed;   echo s > "$WT/stashed/f"; git -C "$WT/stashed" stash -q
  clone merging;   : > "$WT/merging/.git/MERGE_HEAD"
  clone recent
  clone busy
  clone kept
  clone gone-branch; git -C "$WT/gone-branch" switch -q -c topic; echo t > "$WT/gone-branch/t"
    git -C "$WT/gone-branch" add t; git -C "$WT/gone-branch" commit -qm topic; git -C "$WT/gone-branch" push -q origin topic 2>/dev/null
    git --git-dir="$TMP/origin.git" branch -q -D topic   # the remote branch is deleted; the local tracking ref is stale
  for e in eligible dirty modified unpushed detached-local stashed merging recent busy kept gone-branch; do mark "$e"; done
  clone unmarked   # clean, pushed, old: it would be eligible, but no gate marked it disposable
  clone moved; mark moved; echo m > "$WT/moved/m"; git -C "$WT/moved" add m; git -C "$WT/moved" commit -qm after-gate
    git -C "$WT/moved" push -q origin main:moved-br 2>/dev/null   # pushed, but someone worked in it after the gate marked it
  clone badmark; echo /.disposable >> "$WT/badmark/.git/info/exclude"; printf 'owner=x\nsha=zzz\nwhen=1\n' > "$WT/badmark/.disposable"
  mkdir -p "$WT/plain-dir"; echo log > "$WT/plain-dir/out.log"
  mkdir -p "$WT/wt-file"; echo "gitdir: /elsewhere" > "$WT/wt-file/.git"
  ln -s "$WT/eligible" "$WT/a-link"
  echo log > "$WT/loose.out"
  for e in "$WT"/*; do old "$e"; done
  echo x > "$WT/recent/touched-now"; git -C "$WT/recent" switch -q -c recent-br; git -C "$WT/recent" add touched-now
    git -C "$WT/recent" commit -qm now; git -C "$WT/recent" push -q origin recent-br 2>/dev/null
  # recent's push made a remote tip no other clone has: a --commit run fetches it (by sha), a dry run does not
  printf '%s\n' "$WT/kept" > "$TMP/keep"
}
run() { LCP_IN_RUN=1 LANEHOST_PRUNE_REPO="$ROOT" LANEHOST_PRUNE_SCAN_UNDER=$$ LANEHOST_PRUNE_ASSUME_ROOT=1 LANEHOST_PRUNE_SETPRIV="$TMP/bin/setpriv" \
  PRUNE_PYTEST="$TMP/pyt" PRUNE_LANES="${LANES-$TMP/lanes}" PRUNE_WT="$WT" PRUNE_KEEP="$TMP/keep" PRUNE_DAYS="${DAYS:-14}" PRUNE_WARN_GIB="${FLOOR:-15}" \
  "$ORCH" "$ME_USER" "$@" > "$TMP/out" 2>&1; RC=$?; LINE=$(grep '^CHECK ' "$TMP/out" | tail -n 1); }
has() { [ -e "$WT/$1" ] || [ -L "$WT/$1" ]; }
busy_on() { ( cd "$WT/busy" && exec sleep 300 ) & BUSY=$!; sleep 0.3; }
busy_off() { [ -n "$BUSY" ] && kill "$BUSY" 2>/dev/null; wait "$BUSY" 2>/dev/null; BUSY=""; }
staged_left() { compgen -G "$WT/.prune-*" > /dev/null; }

# --- 1. dry run: nothing removed, no tool that frees anything is called, the line names what would go -------------
setup; busy_on; run
busy_off
all=1; for e in eligible dirty modified unpushed detached-local stashed merging recent busy kept gone-branch unmarked moved badmark plain-dir wt-file a-link loose.out; do has "$e" || all=0; done
[ $all = 1 ] && ok "1.1 dry run removes nothing" || bad "1.1 dry run removed something: $(ls "$WT" | tr '\n' ' ')"
[ ! -e "$TMP/calls" ] && ok "1.2 dry run calls no cache tool" || bad "1.2 dry run called: $(cat "$TMP/calls")"
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 ok · dry run"*"1 of 14 clones eligible (1 unmarked)"* ]] && ok "1.3 dry run line counts 1 eligible of 14 clones, 1 unmarked" || bad "1.3 line: $LINE"
[ "$RC" = 0 ] && ok "1.4 rc 0" || bad "1.4 rc $RC"

# --- 2. --commit: only the eligible clone goes; every refusal reason keeps its clone -----------------------------
setup; busy_on; run --commit
busy_off
has eligible && bad "2.1 the eligible clone is still there" || ok "2.1 the eligible clone is removed"
for e in dirty modified unpushed detached-local stashed merging recent busy kept gone-branch unmarked moved badmark; do
  has "$e" && ok "2.2 kept: $e" || bad "2.2 removed a clone it must keep: $e"
done
for e in plain-dir wt-file a-link loose.out; do has "$e" && ok "2.3 not a clone, untouched: $e" || bad "2.3 removed $e"; done
[ -d "$TMP/origin.git" ] && [ -f "$TMP/seed/f" ] && ok "2.4 the symlink's target and the origin are untouched" || bad "2.4 origin or seed gone"
grep -qx 'go clean -cache' "$TMP/calls" && grep -qx 'uv cache prune' "$TMP/calls" && grep -qx 'pip3 cache purge' "$TMP/calls" \
  && grep -qx 'npm cache verify' "$TMP/calls" && ok "2.5 each cache tool called once, by its own prune verb" || bad "2.5 calls: $(cat "$TMP/calls" 2>/dev/null | tr '\n' ';')"
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 ok · pruned"*"1 clone removed"* ]] && ok "2.6 commit line" || bad "2.6 line: $LINE"
for r in "dirty 2" "unpushed 3" "recent 1" "busy 1" "keep 1" "in progress 1" "stash 1" "moved 1" "bad marker 1" "(1 unmarked)"; do
  [[ "$LINE" == *"$r"* ]] && ok "2.7 the line counts: $r" || bad "2.7 '$r' missing: $LINE"
done
[[ "$LINE" == *"40.0 GiB free"* ]] && ok "2.8 free space named in GiB" || bad "2.8 line: $LINE"
! staged_left && ok "2.9 no staged .prune-* dir is left behind" || bad "2.9 left: $(ls -a "$WT" | grep prune)"

# --- 3. free space under the floor after the prune is a warn; df unreadable is a fail ---------------------------
setup; echo 10737418240 > "$TMP/free"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 warn · "*"10.0 GiB free (warn under 15 GiB)"* ]] && ok "3.1 10 GiB free warns" || bad "3.1 line: $LINE"
setup; echo 16106127359 > "$TMP/free"; run
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 warn · "* ]] && ok "3.2 one byte under 15 GiB warns (no rounding up)" || bad "3.2 line: $LINE"
setup; echo 16106127360 > "$TMP/free"; run
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 ok · "* ]] && ok "3.3 exactly 15 GiB is ok" || bad "3.3 line: $LINE"
setup; : > "$TMP/df-fail"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"free space not read"* ]] && ok "3.4 df failing is a fail" || bad "3.4 line: $LINE"
setup; echo 'lots' > "$TMP/free"; run
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"free space not read"* ]] && ok "3.5 a non-number from df is a fail" || bad "3.5 line: $LINE"

# --- 4. a cache tool that fails is a warn and is named; the clones still go ----------------------------------------
setup; : > "$TMP/fail-uv"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 warn · "*"uv failed"* ]] && ok "4.1 a failing tool warns and is named" || bad "4.1 line: $LINE"
has eligible && bad "4.2 eligible kept after a tool failure" || ok "4.2 the clones are still pruned"

# --- 5. inputs: a bad age or floor is a fail and nothing is removed; a missing work dir is a fail -----------------
setup; DAYS=0x run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "* ]] && has eligible && ok "5.1 a bad PRUNE_DAYS fails, nothing removed" || bad "5.1 line: $LINE"
setup; FLOOR=015 run
[[ "$LINE" == *"(warn under 15 GiB)"* ]] && ok "5.2 a leading zero floor reads as decimal 15" || bad "5.2 line: $LINE"
setup; rm -rf "$WT"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"work dir"* ]] && ok "5.3 a missing work dir fails" || bad "5.3 line: $LINE"
setup; mv "$WT" "$TMP/wt-real"; ln -s "$TMP/wt-real" "$WT"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"work dir"* ]] && [ -e "$TMP/wt-real/eligible" ] && ok "5.4 a symlinked work dir is refused" || bad "5.4 line: $LINE"
rm -f "$WT"; mv "$TMP/wt-real" "$WT"
# an age of 0 days would make every clean clone eligible at once: it is a fail, like 0x (the age-0 mutant stayed green)
setup; DAYS=0 run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"PRUNE_DAYS"* ]] && has eligible && ok "5.5 an age of 0 days fails, nothing removed" || bad "5.5 line: $LINE"

# --- 6. a clone that changes between the check and the removal is kept (the re-check) ---------------------------
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM='echo late > "$1/late-untracked"' run --commit; busy_off
has eligible && ok "6.1 a file written after the check keeps the clone" || bad "6.1 removed a clone changed after its check"

# --- 7. recency reads the work tree and a person's git work, never what the prune's own fetch wrote ---------------
setup; busy_on; run; run; busy_off
[[ "$LINE" == *"1 of 14 clones eligible (1 unmarked)"* ]] && ok "7.1 a second run still finds the clone eligible (its own steps are not use)" || bad "7.1 line: $LINE"
setup; busy_on; git -C "$WT/eligible" commit -q --allow-empty -m empty; git -C "$WT/eligible" push -q origin main 2>/dev/null; run; busy_off
[[ "$LINE" == *"0 of 14 clones eligible (1 unmarked)"* && "$LINE" == *"recent 2"* ]] && ok "7.2 a commit that touches only .git makes the clone recent" || bad "7.2 line: $LINE"

# --- 8. the lead's clones are kept by name (Sen 15:07); every removal prints what it removed ----------------------
setup; busy_on; for k in realm-cloud-lead rc-conf claude-config pbx-deploy; do clone "$k"; mark "$k"; old "$WT/$k"; done; run --commit; busy_off
all=1; for k in realm-cloud-lead rc-conf claude-config pbx-deploy; do has "$k" || all=0; done
[ $all = 1 ] && [[ "$LINE" == *"keep 5"* ]] && ok "8.1 the lead's four clones (clean, pushed, old) are kept by name" || bad "8.1 line: $LINE; left: $(ls "$WT" | tr '\n' ' ')"
grep -qE "^removed $WT/eligible \([0-9]+ KiB, HEAD [0-9a-f]{7,}, held by origin/main\)$" "$TMP/out" && ok "8.2 the removal is printed with its size, HEAD and the ref that holds it" || bad "8.2 out: $(grep -v '^CHECK' "$TMP/out" | head -3)"
[ "$(grep -c '^removed ' "$TMP/out")" = 1 ] && ok "8.3 one line per removal, none for a kept clone" || bad "8.3 removed lines: $(grep -c '^removed ' "$TMP/out")"

# --- 9. every registered lane's cwd is kept (Sen 15:07), any host's; a registry that cannot be read removes nothing --
lane() { printf '%s\tfamiliar\tno\t-\t%s\t-\n' "$1" "$2" >> "$TMP/lanes"; }
setup; lane realmwatch "$WT/eligible"; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"lane 1"* ]] && ok "9.1 a clone that is a lane's cwd is kept and counted as lane" || bad "9.1 line: $LINE"
setup; lane deep "$WT/eligible/sub"; mkdir -p "$WT/eligible/sub"; old "$WT/eligible"; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"lane 1"* ]] && ok "9.2 a lane's cwd inside a clone keeps the clone" || bad "9.2 line: $LINE"
setup; lane wide "$WT"; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"0 clones removed"* ]] && ok "9.3 a lane whose cwd holds the work dir keeps every clone" || bad "9.3 line: $LINE"
setup; lane gone "$WT/eligible/gone-sub"; busy_on; run --commit; busy_off   # inside the clone, but no longer there
! has eligible && ok "9.4 a lane cwd that no longer exists protects nothing" || bad "9.4 line: $LINE"
setup; printf 'broken\tfamiliar\tno\t%s\n' "$WT/eligible" >> "$TMP/lanes"; busy_on; run --commit; busy_off
has eligible && [ "$RC" != 0 ] && [[ "$LINE" == *" fail "* && "$LINE" == *"nothing removed"* ]] && ok "9.5 a record not of the registry's form is a fail; nothing removed" || bad "9.5 rc=$RC line: $LINE"
setup; busy_on; LANES="$TMP/no-such-file" run --commit; busy_off
has eligible && [ "$RC" != 0 ] && [[ "$LINE" == *" fail "* && "$LINE" == *"nothing removed"* ]] && ok "9.6 a registry that cannot be read is a fail; nothing removed" || bad "9.6 rc=$RC line: $LINE"
setup; mkdir -p "$TMP/reg"; DREAMTEAM_LANE_REGISTRY="$TMP/reg" bash "$ROOT/scripts/lane-registry.sh" record ctl --cwd "$WT/eligible" > /dev/null 2>&1
busy_on; DREAMTEAM_LANE_REGISTRY="$TMP/reg" LANES="" run --commit; busy_off
has eligible && [[ "$LINE" == *"lane 1"* ]] && ok "9.7 with no PRUNE_LANES the registry itself is read (lane-registry.sh list --all)" || bad "9.7 line: $LINE; reg: $(ls "$TMP/reg" 2>&1 | head -3)"

# --- 10. the units: weekly, --commit, at low priority; a SYSTEM template run as root with four capabilities ---------
# A user unit's sandbox is skipped on the lane hosts (apparmor_restrict_unprivileged_userns=1, measured 12-24); %h in a
# system unit is /root, so every path names /home/%i (xreview r1 finding 7). xreview r2: the unit runs the ROOT-OWNED
# orchestrator as root (no User=), which runs every user-mode step as %i with no capability.
U="$ROOT/systemd/system/dreamteam-lanehost-cache-prune@"
grep -qxF 'ExecStart=/usr/local/libexec/dreamteam/lanehost-prune %i --commit' "$U.service" && grep -qxF 'Type=oneshot' "$U.service" \
  && grep -qxF 'Nice=10' "$U.service" && grep -qxF 'IOSchedulingClass=idle' "$U.service" && ok "10.1 the service runs the installed orchestrator for %i with --commit, oneshot, nice 10, idle I/O" || bad "10.1 $U.service"
grep -qxF 'ProtectSystem=strict' "$U.service" && grep -qxF 'ProtectHome=read-only' "$U.service" \
  && grep -qxF 'ReadWritePaths=/home/%i/srv/wt' "$U.service" && grep -qxF 'NoNewPrivileges=yes' "$U.service" && grep -qxF 'PrivateTmp=yes' "$U.service" \
  && ! grep -v '^#' "$U.service" | grep -qE '^ReadWritePaths=-?/home/%i/?$|%h' && [ ! -e "$ROOT/systemd/dreamteam-lanehost-cache-prune.service" ] && [ ! -e "$ROOT/systemd/system/dreamteam-lanehost-cache-prune.service" ] && [ ! -e "$ROOT/systemd/dreamteam-lanehost-cache-prune@.service" ] \
  && ok "10.4 the tree read-only, ~ read-only, writable only where it prunes, no %h" || bad "10.4 $U.service"
grep -qxF 'OnCalendar=Sun *-*-* 04:40' "$U.timer" && grep -qxF 'Persistent=true' "$U.timer" && grep -qxF 'WantedBy=timers.target' "$U.timer" \
  && ok "10.2 the timer is weekly (Sunday 04:40), persistent" || bad "10.2 $U.timer"
grep -q '^| lanehost-cache-prune-<host> |' "$ROOT/docs/CHECKS.md" && ok "10.3 docs/CHECKS.md has the row" || bad "10.3 no CHECKS.md row"
! grep -qE '^User=' "$U.service" && grep -qxF 'CapabilityBoundingSet=CAP_SETUID CAP_SETGID CAP_SYS_PTRACE CAP_DAC_READ_SEARCH CAP_SETPCAP' "$U.service" \
  && grep -qxF 'AmbientCapabilities=' "$U.service" && grep -qxF 'ConditionPathExists=/var/lib/dreamteam/lanehost-prune.accepted' "$U.service" \
  && ok "10.5 root with only SETUID, SETGID, SYS_PTRACE, DAC_READ_SEARCH (+SETPCAP for setpriv's bounding drop), nothing ambient; runs only once accepted" || bad "10.5 $U.service"
grep -qxF 'InaccessiblePaths=/run/user /run/dbus' "$U.service" && grep -qxF 'UnsetEnvironment=DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR' "$U.service" \
  && ok "10.6 the user manager's and the buses' sockets are gone from the sandbox, their addresses from the environment (r2 finding 7)" || bad "10.6 $U.service"

# --- 11. pytest run dirs a killed run left behind: a day old, its pid gone, nothing holding it -----------------------
pyt() { mkdir -p "$TMP/pyt/realmwatch/$1"; head -c 4096 /dev/zero > "$TMP/pyt/realmwatch/$1/f"; }
pysetup() { setup; now=$(date +%s); D=$((now - 3 * 86400))
  pyt "run-999999999-$D"                  # pid above pid_max: never alive; three days old -> goes
  pyt "run-999999998-$((now - 3600))"     # started an hour ago: kept (a run may still be going on another clock)
  pyt "run-$$-$D"                         # this test's own pid: alive -> kept
  pyt "run-999999996-$D"                  # held: a process sits inside -> kept
  pyt "not-a-run"; touch -d '30 days ago' "$TMP/pyt/realmwatch/not-a-run"
  mkdir -p "$TMP/elsewhere/keepme"; ln -s "$TMP/elsewhere/keepme" "$TMP/pyt/realmwatch/run-999999995-$D"; }
pyhas() { [ -e "$TMP/pyt/realmwatch/$1" ] || [ -L "$TMP/pyt/realmwatch/$1" ]; }
pyheld_on() { ( cd "$TMP/pyt/realmwatch/run-999999996-$D" && exec sleep 300 ) & PYHELD=$!; sleep 0.3; }
pyheld_off() { kill "$PYHELD" 2>/dev/null; wait "$PYHELD" 2>/dev/null; }
pysetup; pyheld_on; busy_on; run; busy_off; pyheld_off
pyhas "run-999999999-$D" && [[ "$LINE" == *"1 pytest run dir eligible"* ]] && ok "11.1 a dry run counts the dead run dir and removes nothing" || bad "11.1 line: $LINE"
pysetup; pyheld_on; busy_on; run --commit; busy_off; pyheld_off
! pyhas "run-999999999-$D" && [[ "$LINE" == *"1 pytest run dir removed"* ]] && ok "11.2 --commit removes the dead, day-old run dir" || bad "11.2 line: $LINE"
pyhas "run-999999998-$((now - 3600))" && ok "11.3 a run dir started within the day is kept" || bad "11.3 removed a recent run dir"
pyhas "run-$$-$D" && ok "11.4 a run dir whose pid is alive is kept" || bad "11.4 removed a live run's dir"
pyhas "run-999999996-$D" && ok "11.5 a run dir a process holds is kept" || bad "11.5 removed a held run dir"
pyhas "not-a-run" && [ -e "$TMP/elsewhere/keepme" ] && pyhas "run-999999995-$D" && ok "11.6 a dir not named run-<pid>-<epoch>, and a symlink, are never touched" || bad "11.6 touched a non-run entry"
grep -qE "^removed $TMP/pyt/realmwatch/run-999999999-$D \([0-9]+ KiB, pytest run of pid 999999999, gone\)$" "$TMP/out" && ok "11.7 the removal is printed" || bad "11.7 out: $(grep '^removed' "$TMP/out" | head -3)"

# --- 12. a commit on a local branch that is not checked out keeps the clone (HEAD alone is not the whole clone) -----
# every case above has its unpushed commit at HEAD, so the --branches check had no case of its own (mutant stayed green)
setup; clone side-branch; git -C "$WT/side-branch" switch -q -c side; echo s > "$WT/side-branch/s"
  git -C "$WT/side-branch" add s; git -C "$WT/side-branch" commit -qm side; git -C "$WT/side-branch" switch -q -
mark side-branch; old "$WT/side-branch"; run --commit
has side-branch && ok "12.1 a commit on another local branch keeps the clone" || bad "12.1 removed a clone whose side branch was never pushed"
[[ "$LINE" == *"unpushed 4"* ]] && ok "12.2 it counts as unpushed" || bad "12.2 line: $LINE"

# --- 13. xreview r1 findings 2-6 and the opt-in marker (Sen 12-24 22:59) ------------------------------------------
# 2: a linked worktree outside the work dir would be orphaned by the rm
setup; git -C "$WT/eligible" worktree add -q "$TMP/outside-wt" -b wtb 2>/dev/null; old "$WT/eligible"; busy_on; run --commit; busy_off
has eligible && [ -d "$TMP/outside-wt" ] && [[ "$LINE" == *"worktrees 1"* ]] && ok "13.1 a clone with a linked worktree (outside the work dir) is kept" || bad "13.1 line: $LINE"
# 3: a git step that fails is NOT pushed (and a stale tracking ref is never the evidence)
setup; : > "$TMP/fail-revlist"; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"unpushed 4"* ]] && ok "13.2 a failed rev-list reads as not pushed" || bad "13.2 line: $LINE"
setup; : > "$TMP/fail-lsremote"; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"unpushed 4"* ]] && ok "13.3 a failed ls-remote reads as not pushed" || bad "13.3 line: $LINE"
# 5: a process whose links cannot be read: who holds what is unknown, nothing removed, not even the caches
setup; fakep 4241 bash "$TMP"; mkblind 4242 sleep
PRUNE_PROC="$TMP/proc" run --commit
has eligible && [ "$RC" = 0 ] && [[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 warn · 1 link(s) or process(es) could not be read (first: sleep pid 4242"*"nothing removed"* ]] && [ ! -e "$TMP/calls" ] \
  && ok "13.4 an unreadable process link warns, names it, removes nothing, calls no tool" || bad "13.4 rc=$RC line: $LINE"
# 6 (r2): the dry run fetches NOTHING (a git that logs every call); ls-remote is its only look at the remotes
setup; busy_on; run; busy_off
! grep -q ' fetch' "$TMP/git.log" 2>/dev/null && grep -q ' ls-remote ' "$TMP/git.log" && ok "13.5 the dry run runs no git fetch at all (and does read the remotes: ls-remote)" || bad "13.5 git calls: $(grep -c . "$TMP/git.log" 2>/dev/null) fetch: $(grep ' fetch' "$TMP/git.log" 2>/dev/null | head -2)"
# 3 + 6 (r2): --commit fetches only tip objects, by sha: no ref moves (a stale tracking ref included), no FETCH_HEAD
setup; before=$(git -C "$WT/gone-branch" for-each-ref --format='%(objectname) %(refname)'); busy_on; run --commit; busy_off
f=$(grep ' fetch' "$TMP/git.log" 2>/dev/null); fn=$(printf '%s\n' "$f" | grep -c ' fetch')
fok=1; while IFS= read -r l; do [ -n "$l" ] || continue
  [[ "$l" == *" --no-tags "* && "$l" == *" --refmap= "* && "$l" == *" --no-write-fetch-head "* && "$l" == *" --no-auto-gc "* && "$l" == *" --no-prune "* && "$l" != *" --prune "* ]] || fok=0
  [[ "$l" =~ \ origin(\ [0-9a-f]{40})+$ ]] || fok=0; done <<< "$f"
[ "$fn" -ge 1 ] && [ "$fok" = 1 ] && [ "$(git -C "$WT/gone-branch" for-each-ref --format='%(objectname) %(refname)')" = "$before" ] && [ ! -e "$WT/gone-branch/.git/FETCH_HEAD" ] \
  && ok "13.6 --commit fetches tips by sha only ($fn fetches): every ref as before (the stale origin/topic too), no FETCH_HEAD" || bad "13.6 fetches=$fn ok=$fok: $(printf '%s\n' "$f" | head -2)"
# 4: the work dir swapped for a symlink between the checks and the removal: the recheck refuses, the real clone untouched
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM='d=${1%/*}; mv "$d" "$d.real" && ln -s "$d.real" "$d"' run --commit; busy_off
[ -d "$TMP/wt.real/eligible" ] && [[ "$LINE" == *"changed before removal 1"* ]] && ok "13.7 a symlinked ancestor at the removal is refused" || bad "13.7 line: $LINE"
[ -L "$WT" ] && rm -f "$WT" && mv "$TMP/wt.real" "$WT"
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM='mv "$1" "$1.moved" && ln -s "$1.moved" "$1"' run --commit; busy_off
[ -d "$WT/eligible.moved" ] && [[ "$LINE" == *"changed before removal 1"* ]] && ok "13.8 the clone itself swapped for a symlink is refused" || bad "13.8 line: $LINE"
# keep and marker inputs
setup; rm -f "$TMP/keep"; ln -s /etc/hostname "$TMP/keep"; busy_on; run --commit; busy_off
has eligible && [ "$RC" != 0 ] && [[ "$LINE" == *" fail "*"keep file"*"nothing removed"* ]] && ok "13.9 a symlinked keep file fails, nothing removed" || bad "13.9 rc=$RC line: $LINE"
setup; rm -f "$WT/eligible/.disposable"; ln -s "$WT/moved/.disposable" "$WT/eligible/.disposable"; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"bad marker 2"* ]] && ok "13.10 a symlinked marker is not a marker" || bad "13.10 line: $LINE"
setup; clone fresh; out=$(bash "$MARK" "$WT/fresh" realmwatch); m="$WT/fresh/.disposable"
[ "$(stat -c %a "$m")" = 600 ] && grep -qx 'owner=realmwatch' "$m" && grep -qx "sha=$(git -C "$WT/fresh" rev-parse HEAD)" "$m" \
  && grep -qE '^when=[0-9]{10}$' "$m" && [ -z "$(git -C "$WT/fresh" status --porcelain)" ] && [[ "$out" == "marked $WT/fresh disposable"* ]] \
  && ok "13.11 the marker: 0600, owner, HEAD sha, time; the clone stays clean" || bad "13.11 marker: $(tr '\n' ' ' < "$m" 2>&1) status: $(git -C "$WT/fresh" status --porcelain)"
bash "$MARK" "$WT/plain-dir" realmwatch > /dev/null 2>&1; r1=$?; bash "$MARK" "$WT/fresh" 'bad owner;x' > /dev/null 2>&1; r2=$?
bash "$MARK" "$WT/a-link" realmwatch > /dev/null 2>&1; r3=$?
[ "$r1" = 2 ] && [ "$r2" = 2 ] && [ "$r3" = 2 ] && ok "13.12 the marker refuses a plain dir, a bad owner, a symlinked clone" || bad "13.12 rc $r1 $r2 $r3"
# 5, its race: a process exiting while it is read (a zombie) is gone, not unreadable
setup; ( sleep 0.1 & exec sleep 300 ) & ZP=$!; sleep 0.5
zst=$(ps -o stat= --ppid "$ZP" 2>/dev/null | tr -d ' '); busy_on; run --commit; busy_off; kill "$ZP" 2>/dev/null; wait "$ZP" 2>/dev/null
[[ "$zst" == Z* ]] && ! has eligible && [[ "$LINE" != *"could not be read"* ]] && ok "13.13 a zombie (its links read ENOENT) is not unreadable" || bad "13.13 zombie=$zst line: $LINE"

# --- 14. xreview r2 (Sen 12-25 00:03–00:10) ---------------------------------------------------------------------------
# 14a: privilege separation. git never runs outside setpriv; every user-mode step is wrapped with every capability
# dropped; the bus and the runtime dir never reach a user-mode step.
setup; busy_on; DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent XDG_RUNTIME_DIR=/nonexistent run --commit; busy_off
gn=$(grep -c . "$TMP/git.log" 2>/dev/null); groot=$(grep -c '^ROOT ' "$TMP/git.log" 2>/dev/null)
[ "${gn:-0}" -ge 10 ] && [ "${groot:-0}" = 0 ] && ok "14.1 every git call ($gn) ran through setpriv as the user; none as root" || bad "14.1 git calls $gn, outside setpriv $groot: $(grep -m2 '^ROOT ' "$TMP/git.log" 2>/dev/null)"
want="ARGV --reuid=$ME_UID --regid=$ME_GID --init-groups --inh-caps=-all --ambient-caps=-all --bounding-set=-all -- "
an=$(grep -c '^ARGV ' "$TMP/setpriv.log" 2>/dev/null); aw=$(grep '^ARGV ' "$TMP/setpriv.log" 2>/dev/null | grep -cvF "$want")
steps=""; for s in "lanehost-prune-fs.py ensure-lock" "lanehost-cache-prune.sh --evaluate --commit" "lanehost-cache-prune.sh --caches" "lanehost-cache-prune.sh --recheck clone $WT/eligible" "lanehost-prune-fs.py stage $WT/eligible" "lanehost-prune-fs.py delete $WT" "lanehost-cache-prune.sh --report"; do
  grep '^ARGV ' "$TMP/setpriv.log" | grep -qF "$s" || steps+="${steps:+, }$s"; done
[ "${an:-0}" -ge 7 ] && [ "${aw:-1}" = 0 ] && [ -z "$steps" ] && ! has eligible && ok "14.2 each user-mode step ($an) ran under setpriv --reuid/--regid/--init-groups, every capability set emptied, and did the work (the eligible clone is gone)" || bad "14.2 steps $an, other argv $aw, missing: $steps; line: $LINE"
ge=$(grep '^ENV ' "$TMP/setpriv.log" 2>/dev/null | grep -cv '^ENV dbus= xdg=$')
[ "${an:-0}" -ge 7 ] && [ "${ge:-1}" = 0 ] && ok "14.3 DBUS_SESSION_BUS_ADDRESS and XDG_RUNTIME_DIR never reach a user-mode step" || bad "14.3 $ge step(s) got the bus or runtime dir"
# 14b: the clones lock. Held shared (a gate): skip, warn, nothing removed, no tool called. A symlinked lock: a fail.
setup; mkdir -p "${LOCKF%/*}"; : > "$LOCKF"; flock -s "$LOCKF" sleep 300 & EXTRA=$!; sleep 0.3
run --commit; kill "$EXTRA" 2>/dev/null; wait "$EXTRA" 2>/dev/null; EXTRA=""
has eligible && [ ! -e "$TMP/calls" ] && [ "$RC" = 0 ] && [[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 warn · skipped: the clones lock is held"*"nothing removed"* ]] \
  && ok "14.4 a gate holding the clones lock shared: the prune skips, warns, removes nothing" || bad "14.4 rc=$RC line: $LINE"
setup; mkdir -p "${LOCKF%/*}"; ln -s "$TMP/elsewhere-lock" "$LOCKF"; run --commit
has eligible && [ ! -e "$TMP/elsewhere-lock" ] && [ "$RC" != 0 ] && [[ "$LINE" == *" fail · "*"clones lock"*"nothing removed"* ]] && ok "14.5 a symlinked lock path is a fail, its target never made" || bad "14.5 rc=$RC line: $LINE"
# 14c: process blindness (r2 finding 5)
setup; busy_on; run --commit; busy_off; ctl=$(has eligible && echo kept || echo removed); ctl_line=$LINE   # the control: without it, the clone goes
setup; busy_on; ( cd "$WT/eligible" && exec python3 -c 'import ctypes, time; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); time.sleep(300)' ) & EXTRA=$!; sleep 0.5
run --commit; busy_off; kill "$EXTRA" 2>/dev/null; wait "$EXTRA" 2>/dev/null; EXTRA=""
[ "$ctl" = removed ] && has eligible && [[ "$LINE" == *" warn · "*"could not be read"*"nothing removed"* ]] && ok "14.6 a non-dumpable process of this user (its /proc entry root's) inside a clone: not skipped, blind, nothing removed (without it: removed)" || bad "14.6 control: $ctl ($ctl_line); line: $LINE"
setup; fakep 4241 bash "$TMP"; mkblind 4243 ssh-agent; PRUNE_PROC="$TMP/proc" run --commit
has eligible && [[ "$LINE" == *" warn · "*"(first: ssh-agent pid 4243"*"nothing removed"* ]] && ok "14.7 no name is exempt: an unreadable ssh-agent is blindness too" || bad "14.7 line: $LINE"
setup; clone eligible2; mark eligible2; old "$WT/eligible2"; fakep 4241 bash "$TMP"
PRUNE_PROC="$TMP/proc" PRUNE_TEST_HOOK_BEFORE_RM="mkblind 4244" run --commit
has eligible && has eligible2 && [ "$RC" = 0 ] && [[ "$LINE" == *" warn · "*"the run stopped"* ]] && ok "14.8 blindness at a rescan stops the whole run: no candidate removed, a warn" || bad "14.8 line: $LINE; left: $(ls "$WT" | grep -c eligible)"
setup; mkdir -p "$TMP/proc"; PRUNE_PROC="$TMP/proc" run --commit
has eligible && [[ "$LINE" == *" warn · "*"saw no process"*"nothing removed"* ]] && ok "14.9 a scan that sees no process at all is blind" || bad "14.9 line: $LINE"
# 14d: the refs (r2 findings 3 and 6). Inventory first; only heads, tags, remotes; tags by object id; no fetch moves a ref.
setup; git -C "$WT/eligible" notes add -m n HEAD 2>/dev/null; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"refs 1"* ]] && ok "14.10 a ref outside heads/tags/remotes (refs/notes) keeps the clone" || bad "14.10 line: $LINE"
setup; git -C "$WT/eligible" tag -a v1 -m v1; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"tag 1"* ]] && ok "14.11 a local annotated tag on a pushed commit, no such tag on the remote: kept" || bad "14.11 line: $LINE"
setup; git -C "$TMP/seed" tag v2; git -C "$TMP/seed" push -q origin v2 2>/dev/null; git -C "$WT/eligible" tag -a v2 -m v2; busy_on; run --commit; busy_off
has eligible && [[ "$LINE" == *"tag 1"* ]] && ok "14.12 the same tag name as another object (annotated here, lightweight there): kept" || bad "14.12 line: $LINE"
setup; e="$WT/eligible"; git -C "$e" config --add remote.origin.fetch '+refs/tags/*:refs/tags/*'
  git -C "$e" switch -q --detach; echo u > "$e/u"; git -C "$e" add u; git -C "$e" commit -qm only-tagged; git -C "$e" tag lt; git -C "$e" switch -q main
  mark eligible; old "$e"; busy_on; run --commit; busy_off
has eligible && git -C "$e" rev-parse -q --verify refs/tags/lt > /dev/null && [[ "$LINE" == *"tag 1"* ]] && ok "14.13 a tag refspec in the config: the local-only tag (the only ref to a commit) survives, the clone is kept" || bad "14.13 line: $LINE; lt: $(git -C "$e" tag -l lt 2>&1)"
setup; : > "$TMP/fetch-moves-ref"; busy_on; run --commit; busy_off
has eligible && git -C "$WT/eligible" rev-parse -q --verify refs/tags/zz-moved > /dev/null && [[ "$LINE" == *"unpushed 4"* ]] && ok "14.22 a fetch that moved a ref: the inventory read before it is not the one after, kept" || bad "14.22 line: $LINE"
# 14e: the removal is bound to the dir that was checked (r2 finding 4), and every final check runs again
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM='unset LCP_IN_RUN; mv "$1" "$1.orig" && git clone -q "${1%/wt/*}/origin.git" "$1" 2>/dev/null && cp "$1.orig/.disposable" "$1/" && echo /.disposable >> "$1/.git/info/exclude" && find "$1" -exec touch -h -d "30 days ago" {} +' run --commit; busy_off
has eligible && has eligible.orig && [[ "$LINE" == *"changed before removal 1"* ]] && ok "14.14 the clone replaced by another real clone of the same state: the substitute is not removed" || bad "14.14 line: $LINE; $(ls "$WT" | grep eligible | tr '\n' ' ')"
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM="unset LCP_IN_RUN; bash '$MARK' \"\$1\" test > /dev/null" run --commit; busy_off
has eligible && [[ "$LINE" == *"changed before removal 1"* ]] && ok "14.15 marked again just before the removal: the new mark is recent, kept" || bad "14.15 line: $LINE"
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM="printf '%s\n' \"\$1\" >> '$TMP/keep'" run --commit; busy_off
has eligible && [[ "$LINE" == *"changed before removal 1"* ]] && ok "14.16 put on the keep list just before the removal: kept" || bad "14.16 line: $LINE"
setup; busy_on; PRUNE_TEST_HOOK_BEFORE_RM="printf 'late\tfamiliar\tno\t-\t%s\t-\n' \"\$1\" >> '$TMP/lanes'" run --commit; busy_off
has eligible && [[ "$LINE" == *"changed before removal 1"* ]] && ok "14.17 a lane registered in it just before the removal: kept" || bad "14.17 line: $LINE"
setup; busy_on; LANEHOST_PRUNE_TEST_HOOK_AFTER_STAGE="( cd \"\$1\" && exec sleep 300 ) > /dev/null 2>&1 & echo \$! > '$TMP/stagepid'" run --commit; busy_off
sp=$(cat "$TMP/stagepid" 2>/dev/null); [ -n "$sp" ] && kill "$sp" 2>/dev/null
has eligible && ! staged_left && [ -n "$sp" ] && [[ "$LINE" == *"changed before removal 1"* ]] && ok "14.18 a process inside the staged dir (after the rename): put back under its name, kept" || bad "14.18 sp=$sp line: $LINE"
setup; busy_on; LANEHOST_PRUNE_MOUNTINFO="$TMP/mountinfo" LANEHOST_PRUNE_TEST_HOOK_AFTER_STAGE="printf '1 1 0:1 / %s/sub rw - tmpfs t rw\n' \"\$1\" > '$TMP/mountinfo'" run --commit; busy_off
has eligible && ! staged_left && [[ "$LINE" == *" warn · "*"refused"*"mount point"* ]] && ok "14.19 a mount point inside the tree: the removal is refused, the clone put back" || bad "14.19 line: $LINE"
setup; mkdir -p "$TMP/a-dir"; out=$(python3 -I "$ROOT/scripts/lanehost-prune-fs.py" stage "$WT/eligible" "$(stat -c '%d:%i' "$TMP/a-dir")" "$(stat -c '%d:%i' "$WT")" 2>&1); r=$?
[ "$r" = 1 ] && has eligible && ! staged_left && [[ "$out" == *"no longer the directory that was checked"* ]] && ok "14.20 stage refuses a dir whose dev:ino is not the pinned one" || bad "14.20 rc=$r out: $out"
mkdir -p "$TMP/lnk-real"; ln -sfn "$TMP/lnk-real" "$TMP/lnk"; mkdir -p "$TMP/lnk-real/x"
out=$(python3 -I "$ROOT/scripts/lanehost-prune-fs.py" stage "$TMP/lnk/x" "$(stat -c '%d:%i' "$TMP/lnk-real/x")" "$(stat -c '%d:%i' "$TMP/lnk-real")" 2>&1); r=$?
[ "$r" = 1 ] && [ -d "$TMP/lnk-real/x" ] && [[ "$out" == *"not a real directory"* ]] && ok "14.21 stage never follows a symlinked component" || bad "14.21 rc=$r out: $out"

echo "--- $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
