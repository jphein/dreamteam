#!/usr/bin/env bash
# dreamteam tests — scripts/lanehost-cache-prune.sh (Flow 20e1c2e9): the weekly prune on a lane host. Caches through
# their own tools (stubs here, each call logged); a clone under the work dir is removed only when it is a git clone
# (a .git directory), untouched for the age limit, clean (no untracked file either), with no stash, no operation in
# progress, every local commit and HEAD on a live remote ref (after a fetch), no process inside, and not on the keep
# list. Dry run unless --commit. One CHECK line: warn under the free-space floor after the prune or when a tool failed.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/scripts/lanehost-cache-prune.sh"
TMP="$(mktemp -d)"; BUSY=""
trap '[ -n "$BUSY" ] && kill "$BUSY" 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=gpu9 XDG_STATE_HOME="$TMP/state" \
       GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$TMP/home"
mkdir -p "$TMP/home" "$TMP/bin"
git config --file "$TMP/gitconfig" user.email t@example.invalid
git config --file "$TMP/gitconfig" user.name test
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" advice.detachedHead false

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
export PATH="$TMP/bin:$PATH"

old() { find "$1" -exec touch -h -d '30 days ago' {} + ; }
mkorigin() { git init -q --bare "$TMP/origin.git"; git clone -q "$TMP/origin.git" "$TMP/seed" 2>/dev/null
  echo a > "$TMP/seed/f"; git -C "$TMP/seed" add f; git -C "$TMP/seed" commit -qm one; git -C "$TMP/seed" push -q origin main; }
clone() { git clone -q "$TMP/origin.git" "$WT/$1" 2>/dev/null; }

setup() {   # a fresh work dir with one entry per case; every entry old unless the case says otherwise
  rm -rf "$TMP/wt" "$TMP/origin.git" "$TMP/seed" "$TMP/calls" "$TMP/free" "$TMP"/fail-* "$TMP/df-fail" "$TMP/keep" "$TMP/checks" "$TMP/reg" "$TMP/pyt"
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
  mkdir -p "$WT/plain-dir"; echo log > "$WT/plain-dir/out.log"
  mkdir -p "$WT/wt-file"; echo "gitdir: /elsewhere" > "$WT/wt-file/.git"
  ln -s "$WT/eligible" "$WT/a-link"
  echo log > "$WT/loose.out"
  for e in "$WT"/*; do old "$e"; done
  echo x > "$WT/recent/touched-now"; git -C "$WT/recent" add touched-now; git -C "$WT/recent" commit -qm now
    git -C "$WT/recent" push -q origin main 2>/dev/null
  # recent's push moved origin/main: everyone else stays old and their HEAD is still on origin/main's history
  printf '%s\n' "$WT/kept" > "$TMP/keep"
}
run() { PRUNE_PYTEST="$TMP/pyt" PRUNE_LANES="${LANES-$TMP/lanes}" PRUNE_WT="$WT" PRUNE_KEEP="$TMP/keep" PRUNE_DAYS=14 PRUNE_WARN_GIB=15 bash "$S" "$@" > "$TMP/out" 2>&1; RC=$?; LINE=$(grep '^CHECK ' "$TMP/out" | tail -n 1); }
has() { [ -e "$WT/$1" ] || [ -L "$WT/$1" ]; }
busy_on() { ( cd "$WT/busy" && exec sleep 300 ) & BUSY=$!; sleep 0.3; }
busy_off() { [ -n "$BUSY" ] && kill "$BUSY" 2>/dev/null; wait "$BUSY" 2>/dev/null; BUSY=""; }

# --- 1. dry run: nothing removed, no tool that frees anything is called, the line names what would go -------------
setup; busy_on; run
busy_off
all=1; for e in eligible dirty modified unpushed detached-local stashed merging recent busy kept gone-branch plain-dir wt-file a-link loose.out; do has "$e" || all=0; done
[ $all = 1 ] && ok "1.1 dry run removes nothing" || bad "1.1 dry run removed something: $(ls "$WT" | tr '\n' ' ')"
[ ! -e "$TMP/calls" ] && ok "1.2 dry run calls no cache tool" || bad "1.2 dry run called: $(cat "$TMP/calls")"
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 ok · dry run"*"1 of 11 clones eligible"* ]] && ok "1.3 dry run line counts 1 eligible of 11 clones" || bad "1.3 line: $LINE"
[ "$RC" = 0 ] && ok "1.4 rc 0" || bad "1.4 rc $RC"

# --- 2. --commit: only the eligible clone goes; every refusal reason keeps its clone -----------------------------
setup; busy_on; run --commit
busy_off
has eligible && bad "2.1 the eligible clone is still there" || ok "2.1 the eligible clone is removed"
for e in dirty modified unpushed detached-local stashed merging recent busy kept gone-branch; do
  has "$e" && ok "2.2 kept: $e" || bad "2.2 removed a clone it must keep: $e"
done
for e in plain-dir wt-file a-link loose.out; do has "$e" && ok "2.3 not a clone, untouched: $e" || bad "2.3 removed $e"; done
[ -d "$TMP/origin.git" ] && [ -f "$TMP/seed/f" ] && ok "2.4 the symlink's target and the origin are untouched" || bad "2.4 origin or seed gone"
grep -qx 'go clean -cache' "$TMP/calls" && grep -qx 'uv cache prune' "$TMP/calls" && grep -qx 'pip3 cache purge' "$TMP/calls" \
  && grep -qx 'npm cache verify' "$TMP/calls" && ok "2.5 each cache tool called once, by its own prune verb" || bad "2.5 calls: $(cat "$TMP/calls" 2>/dev/null | tr '\n' ';')"
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 ok · pruned"*"1 clone removed"* ]] && ok "2.6 commit line" || bad "2.6 line: $LINE"
for r in "dirty 2" "unpushed 3" "recent 1" "busy 1" "keep 1" "in progress 1" "stash 1"; do
  [[ "$LINE" == *"$r"* ]] && ok "2.7 the line counts: $r" || bad "2.7 '$r' missing: $LINE"
done
[[ "$LINE" == *"40.0 GiB free"* ]] && ok "2.8 free space named in GiB" || bad "2.8 line: $LINE"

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
setup; PRUNE_DAYS=0x bash -c 'PRUNE_WT="$1" PRUNE_KEEP="$2" bash "$3" --commit' _ "$WT" "$TMP/keep" "$S" > "$TMP/out" 2>&1
LINE=$(grep '^CHECK ' "$TMP/out" | tail -n 1)
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "* ]] && has eligible && ok "5.1 a bad PRUNE_DAYS fails, nothing removed" || bad "5.1 line: $LINE"
setup; PRUNE_WARN_GIB=015 bash -c 'PRUNE_WT="$1" PRUNE_KEEP="$2" bash "$3"' _ "$WT" "$TMP/keep" "$S" > "$TMP/out" 2>&1
LINE=$(grep '^CHECK ' "$TMP/out" | tail -n 1)
[[ "$LINE" == *"(warn under 15 GiB)"* ]] && ok "5.2 a leading zero floor reads as decimal 15" || bad "5.2 line: $LINE"
setup; rm -rf "$WT"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"work dir"* ]] && ok "5.3 a missing work dir fails" || bad "5.3 line: $LINE"
setup; mv "$WT" "$TMP/wt-real"; ln -s "$TMP/wt-real" "$WT"; run --commit
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"work dir"* ]] && [ -e "$TMP/wt-real/eligible" ] && ok "5.4 a symlinked work dir is refused" || bad "5.4 line: $LINE"
rm -f "$WT"; mv "$TMP/wt-real" "$WT"
# an age of 0 days would make every clean clone eligible at once: it is a fail, like 0x (the age-0 mutant stayed green)
setup; PRUNE_DAYS=0 bash -c 'PRUNE_WT="$1" PRUNE_KEEP="$2" bash "$3" --commit' _ "$WT" "$TMP/keep" "$S" > "$TMP/out" 2>&1
LINE=$(grep '^CHECK ' "$TMP/out" | tail -n 1)
[[ "$LINE" == "CHECK lanehost-cache-prune-gpu9 fail · "*"PRUNE_DAYS"* ]] && has eligible && ok "5.5 an age of 0 days fails, nothing removed" || bad "5.5 line: $LINE"

# --- 6. a clone that changes between the check and the removal is kept (the re-check) ---------------------------
setup; PRUNE_TEST_HOOK_BEFORE_RM='echo late > "$1/late-untracked"' run --commit
has eligible && ok "6.1 a file written after the check keeps the clone" || bad "6.1 removed a clone changed after its check"

# --- 7. recency reads the work tree and a person's git work, never what the prune's own fetch wrote ---------------
setup; busy_on; run; run; busy_off
[[ "$LINE" == *"1 of 11 clones eligible"* ]] && ok "7.1 a second run still finds the clone eligible (its own fetch is not use)" || bad "7.1 line: $LINE"
setup; busy_on; git -C "$WT/eligible" commit -q --allow-empty -m empty; git -C "$WT/eligible" push -q origin main 2>/dev/null; run; busy_off
[[ "$LINE" == *"0 of 11 clones eligible"* && "$LINE" == *"recent 2"* ]] && ok "7.2 a commit that touches only .git makes the clone recent" || bad "7.2 line: $LINE"

# --- 8. the lead's clones are kept by name (Sen 15:07); every removal prints what it removed ----------------------
setup; busy_on; for k in realm-cloud-lead rc-conf claude-config pbx-deploy; do clone "$k"; old "$WT/$k"; done; run --commit; busy_off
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

# --- 10. the units: weekly, --commit, at low priority; the CHECK has its row --------------------------------------
U="$ROOT/systemd/dreamteam-lanehost-cache-prune"
grep -qxF 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/lanehost-cache-prune.sh --commit' "$U.service" && grep -qxF 'Type=oneshot' "$U.service" \
  && grep -qxF 'Nice=10' "$U.service" && grep -qxF 'IOSchedulingClass=idle' "$U.service" && ok "10.1 the service prunes (--commit), oneshot, nice 10, idle I/O" || bad "10.1 $U.service"
grep -qxF 'OnCalendar=Sun *-*-* 04:40' "$U.timer" && grep -qxF 'Persistent=true' "$U.timer" && grep -qxF 'WantedBy=timers.target' "$U.timer" \
  && ok "10.2 the timer is weekly (Sunday 04:40), persistent" || bad "10.2 $U.timer"
grep -q '^| lanehost-cache-prune-<host> |' "$ROOT/docs/CHECKS.md" && ok "10.3 docs/CHECKS.md has the row" || bad "10.3 no CHECKS.md row"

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
old "$WT/side-branch"; run --commit
has side-branch && ok "12.1 a commit on another local branch keeps the clone" || bad "12.1 removed a clone whose side branch was never pushed"
[[ "$LINE" == *"unpushed 4"* ]] && ok "12.2 it counts as unpushed" || bad "12.2 line: $LINE"

echo "--- $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
