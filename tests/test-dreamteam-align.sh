#!/usr/bin/env bash
# scripts/dreamteam-align.sh: fast-forward this host's own dreamteam checkout when clean and 0 ahead, never under a
# heavy job (Flow row 50d389fc). Fake repos are built at run time; the heavy-job lock is the real heavy-run.sh on a
# private lock path; the align is a recording stand-in (and the real align-synced-tree.sh once, when present).
# Covers: current (nothing called); behind and clean (aligned, align run once, under the lock); dirty, untracked,
# ahead, ahead and behind (nothing changed, align never run); the lock held (skipped, nothing fetched, the skips
# counted, a warn past the threshold, the count reset by the next run); fetch failing; detached; no upstream; the
# align's exits 3/4/5/6/other; the wrapper missing (fail, nothing run); a stopped run (fail); the JSON sidecar's
# items; usage (22). Round 2 (xreview #415 r1): the align called with --require-clean, and refused when the installed one
# lacks it; a provisional fail at the start of each tick, so a tick killed outright never leaves an older ok; the
# unit's ExecStopPost; exit 2 when fail is published, 1 when nothing is; every non-skip outcome resets the skips; a
# state items file that can't be written publishes fail with no items.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/dreamteam-align.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-dreamteam-align.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BG=""
cleanup() { [ -n "$BG" ] && kill -- "-$BG" "$BG" 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export DREAMTEAM_CHECKS_DIR="$T/checks" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECK_HOST=serialhub
export HEAVY_RUN_LOCK="$T/heavy.lock" HEAVY_RUN_POLL=1
LINE="$T/checks/dreamteam-align-serialhub.line"; JSON="$T/checks/dreamteam-align-serialhub.json"
SKIPS="$T/state/dreamteam/dreamteam-align/skips"

# the recording stand-in for align-synced-tree.sh: notes each call and whether the heavy lock was held then; exit
# ALIGN_RC (default 0: a fast-forward, as the real one does)
cat > "$T/align-stub.sh" <<EOF
#!/usr/bin/env bash
# (takes --require-clean first, as the real one does since claude-config #260)
held=free; flock -n "$T/heavy.lock" true || held=held
echo "called \$* lock=\$held" >> "$T/align.log"
[ "\$1" = --require-clean ] && shift
rc=\${ALIGN_RC:-0}
[ "\$rc" = 0 ] && git -C "\$1" merge -q --ff-only "@{u}"
echo "stub says rc \$rc"
exit "\$rc"
EOF
export DREAMTEAM_ALIGN_SCRIPT="$T/align-stub.sh"

# fresh fixtures for each case: an upstream with one commit, the checkout tracking its main
fresh() {
  rm -rf -- "$T/up.git" "$T/seed" "$T/co" "$T/state" "$T/checks" "$T/align.log"
  git init -q --bare -b main "$T/up.git"
  git clone -q "$T/up.git" "$T/seed" 2>/dev/null
  echo one > "$T/seed/f"; git -C "$T/seed" add f; git -C "$T/seed" commit -qm one; git -C "$T/seed" push -q origin HEAD:main
  git clone -q "$T/up.git" "$T/co"
  export DREAMTEAM_ALIGN_REPO="$T/co"
}
push_up() {   # push_up N: N more commits upstream
  local i; for i in $(seq 1 "$1"); do echo "up$i$RANDOM" >> "$T/seed/f"; git -C "$T/seed" commit -qam "up$i"; done
  git -C "$T/seed" push -q origin HEAD:main
}
run() { bash "$S" "$@" > "$T/out" 2> "$T/err"; echo $?; }
st()   { sed -E 's/^CHECK [^ ]+ ([a-z]+) .*/\1/' "$LINE" 2>/dev/null; }
item() { jq -r --arg k "$1" '.items[] | select(.[0] == $k) | .[1]' "$JSON" 2>/dev/null; }
calls() { grep -c '^called' "$T/align.log" 2>/dev/null || echo 0; }
head_() { git -C "$T/co" rev-parse HEAD; }
upref() { git -C "$T/co" rev-parse refs/remotes/origin/main; }
uptip() { git -C "$T/up.git" rev-parse main; }

# 1. current: ok, nothing called
fresh; rc=$(run)
[ "$rc" = 0 ] && [ "$(st)" = ok ] && grep -q 'current: main at ' "$LINE" && ok "current: ok" || bad "current: rc $rc, $(cat "$LINE")"
[ "$(calls)" = 0 ] && ok "current: align not run" || bad "current: align run"
[ "$(item state)" = current ] && [ "$(item behind)" = 0 ] && ok "current: sidecar state/behind" || bad "current: sidecar $(cat "$JSON" 2>/dev/null)"

# 2. behind and clean: aligned, align run once, with the heavy lock held during it
fresh; push_up 2; rc=$(run)
[ "$rc" = 0 ] && [ "$(st)" = ok ] && grep -q 'aligned main .* (2 commits)' "$LINE" && ok "behind+clean: aligned" || bad "behind+clean: $(cat "$LINE")"
[ "$(head_)" = "$(uptip)" ] && ok "behind+clean: HEAD at upstream" || bad "behind+clean: HEAD not moved"
[ "$(calls)" = 1 ] && grep -qx "called --require-clean $T/co main lock=held" "$T/align.log" && ok "behind+clean: one align, --require-clean, under the lock" \
  || bad "behind+clean: $(cat "$T/align.log" 2>/dev/null)"
[ "$(item state)" = aligned ] && ok "behind+clean: sidecar state" || bad "behind+clean: sidecar"

# 3. dirty (a tracked file changed) and behind: nothing changed, the edit kept
fresh; push_up 1; h0=$(head_); echo local >> "$T/co/f"; rc=$(run)
[ "$(st)" = warn ] && grep -q 'nothing changed: 1 entries in git status, 1 behind, 0 ahead' "$LINE" && ok "dirty: warn" || bad "dirty: $(cat "$LINE")"
[ "$(head_)" = "$h0" ] && [ "$(tail -n 1 "$T/co/f")" = local ] && [ "$(calls)" = 0 ] && ok "dirty: nothing changed, align not run" || bad "dirty: changed"

# 4. an untracked file counts as dirty
fresh; push_up 1; h0=$(head_); echo x > "$T/co/new"; rc=$(run)
[ "$(st)" = warn ] && [ "$(item state)" = dirty ] && [ "$(head_)" = "$h0" ] && [ "$(calls)" = 0 ] && ok "untracked: dirty, nothing changed" \
  || bad "untracked: $(cat "$LINE")"

# 5. ahead and behind: not a fast-forward, nothing changed
fresh; push_up 1; echo mine > "$T/co/g"; git -C "$T/co" add g; git -C "$T/co" commit -qm mine; h0=$(head_); rc=$(run)
[ "$(st)" = warn ] && grep -q 'nothing changed: 1 commits of its own (not a fast-forward), 1 behind' "$LINE" && [ "$(head_)" = "$h0" ] \
  && [ "$(calls)" = 0 ] && ok "ahead+behind: warn, nothing changed" || bad "ahead+behind: $(cat "$LINE")"

# 6. ahead only
fresh; echo mine > "$T/co/g"; git -C "$T/co" add g; git -C "$T/co" commit -qm mine; rc=$(run)
[ "$(st)" = warn ] && [ "$(item state)" = ahead ] && [ "$(item ahead)" = 1 ] && [ "$(calls)" = 0 ] && ok "ahead only: warn" || bad "ahead only: $(cat "$LINE")"

# 7. the heavy lock held: skipped, nothing fetched or run, the skips counted; past the threshold a warn; reset after
fresh; push_up 1; h0=$(head_); r0=$(upref)
# its own process group: the holder is flock AND the sleep it runs (which inherits the lock), both killed after
setsid flock "$T/heavy.lock" sleep 30 & BG=$!
for i in $(seq 1 50); do flock -n "$T/heavy.lock" true || break; sleep 0.05; done
rc=$(run)
[ "$rc" = 0 ] && [ "$(st)" = ok ] && grep -q 'skipped: heavy job running (1 in a row' "$LINE" && ok "lock held: ok, skipped 1" || bad "lock held: rc $rc $(cat "$LINE")"
[ "$(head_)" = "$h0" ] && [ "$(upref)" = "$r0" ] && [ "$(calls)" = 0 ] && ok "lock held: nothing fetched or run" || bad "lock held: something moved"
rc=$(run); grep -q '(2 in a row' "$LINE" && [ "$(item skips)" = 2 ] && ok "lock held: 2 in a row" || bad "lock held twice: $(cat "$LINE")"
DREAMTEAM_ALIGN_SKIP_WARN=3 bash "$S" > /dev/null 2>&1
[ "$(st)" = warn ] && grep -q 'skipped 3 ticks in a row' "$LINE" && ok "lock held: warn at the threshold" || bad "threshold: $(cat "$LINE")"
kill -- "-$BG" 2>/dev/null; wait "$BG" 2>/dev/null; BG=""
rc=$(run)
[ "$(st)" = ok ] && [ "$(cat "$SKIPS")" = 0 ] && [ "$(item skips)" = 0 ] && [ "$(head_)" = "$(uptip)" ] && ok "lock free again: aligned, skips reset" || bad "after lock: $(cat "$LINE") skips $(cat "$SKIPS")"

# 8. fetch failing: nothing changed
fresh; push_up 1; h0=$(head_); git -C "$T/co" remote set-url origin "$T/nowhere.git"; rc=$(run)
[ "$(st)" = warn ] && [ "$(item state)" = fetch-failed ] && [ "$(head_)" = "$h0" ] && [ "$(calls)" = 0 ] && ok "fetch failed: warn, nothing changed" \
  || bad "fetch failed: $(cat "$LINE")"

# 9. detached HEAD
fresh; push_up 1; git -C "$T/co" checkout -q --detach; h0=$(head_); rc=$(run)
[ "$(st)" = warn ] && [ "$(item state)" = detached ] && [ "$(head_)" = "$h0" ] && [ "$(calls)" = 0 ] && ok "detached: warn" || bad "detached: $(cat "$LINE")"

# 10. no upstream
fresh; git -C "$T/co" switch -q -c lone; rc=$(run)
[ "$(st)" = warn ] && [ "$(item state)" = no-upstream ] && [ "$(calls)" = 0 ] && ok "no upstream: warn" || bad "no upstream: $(cat "$LINE")"

# 11. the align's own exits
for c in "3 ok current 0" "4 warn refused 0" "5 warn partial 0" "6 fail moved 2" "9 fail error 2"; do
  set -- $c
  fresh; push_up 1; ALIGN_RC=$1 bash "$S" > /dev/null 2>&1; rc=$?
  [ "$(st)" = "$2" ] && [ "$(item state)" = "$3" ] && [ "$(calls)" = 1 ] && [ "$rc" = "$4" ] && ok "align exit $1: $2 $3, exits $4" \
    || bad "align exit $1: rc $rc $(cat "$LINE")"
done
# an installed align without --require-clean (before claude-config #260): never called, fail
fresh; push_up 1; h0=$(head_); grep -v -e '--require-clean' "$T/align-stub.sh" > "$T/align-old.sh"
DREAMTEAM_ALIGN_SCRIPT="$T/align-old.sh" bash "$S" > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ "$(st)" = fail ] && [ "$(item state)" = old-align ] && [ "$(head_)" = "$h0" ] && [ "$(calls)" = 0 ] \
  && ok "an align without --require-clean: never called, fail, exits 2" || bad "old align: rc $rc $(cat "$LINE")"

# 12. the heavy-job wrapper missing: fail, nothing run, never unguarded
fresh; push_up 1; h0=$(head_); DREAMTEAM_ALIGN_HEAVY="$T/no-such-heavy-run.sh" bash "$S" > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ "$(st)" = fail ] && [ "$(item state)" = no-wrapper ] && [ "$(head_)" = "$h0" ] && [ "$(calls)" = 0 ] && ok "no wrapper: fail, nothing run, exits 2" \
  || bad "no wrapper: $(cat "$LINE")"
# and a wrapper that fails on its own (22: a bad lock path) is fail, never an older ok left standing
fresh; push_up 1; bash "$S" > /dev/null 2>&1; [ "$(st)" = ok ] || bad "wrapper fails: the positive control is not ok"
push_up 1; printf '#!/usr/bin/env bash\necho "heavy-run: lock path is a symlink" >&2; exit 22\n' > "$T/heavy-bad.sh"
DREAMTEAM_ALIGN_HEAVY="$T/heavy-bad.sh" bash "$S" > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ "$(st)" = fail ] && [ "$(item state)" = wrapper-failed ] && grep -q 'exited 22 (heavy-run: lock path is a symlink' "$LINE" \
  && ok "wrapper fails (22): fail" || bad "wrapper fails: $(cat "$LINE")"

# 13. a run stopped by a signal publishes fail (an earlier ok must not stand)
fresh; push_up 1
cat > "$T/align-slow.sh" <<'EOF'
#!/usr/bin/env bash
# --require-clean (a stand-in that takes it)
sleep 20
EOF
# its own process group, signalled as a whole, as systemd stops a unit (a bash waiting on a child defers its trap)
DREAMTEAM_ALIGN_SCRIPT="$T/align-slow.sh" setsid bash "$S" > /dev/null 2>&1 & BG=$!
for i in $(seq 1 100); do pgrep -f "$T/align-slow.sh" > /dev/null && break; sleep 0.05; done
kill -TERM -- "-$BG"; wait "$BG" 2>/dev/null; rc=$?; BG=""
[ "$(st)" = fail ] && grep -q 'stopped before it finished' "$LINE" && ok "stopped: fail" || bad "stopped: rc $rc $(cat "$LINE" 2>/dev/null)"

# 13b. a tick killed outright (the align ignores TERM; the group then gets KILL, as systemd does after its stop
# timeout): no trap runs, and the line is the tick's provisional fail, never the older ok. Then the unit's
# ExecStopPost names how it ended; after a tick that ended well (or published its own fail) it changes nothing
fresh; push_up 1; bash "$S" > /dev/null 2>&1; [ "$(st)" = ok ] || bad "killed: the positive control is not ok"
push_up 1
cat > "$T/align-deaf.sh" <<'EOF'
#!/usr/bin/env bash
# --require-clean (a stand-in that takes it)
trap '' TERM; sleep 20
EOF
DREAMTEAM_ALIGN_SCRIPT="$T/align-deaf.sh" setsid bash "$S" > /dev/null 2>&1 & BG=$!
for i in $(seq 1 100); do pgrep -f "$T/align-deaf.sh" > /dev/null && break; sleep 0.05; done
[ "$(st)" = fail ] && grep -q 'tick started [0-9][0-9]:[0-9][0-9], not finished' "$LINE" && ok "a tick in flight reads its provisional fail" \
  || bad "in flight: $(cat "$LINE")"
kill -TERM -- "-$BG" 2>/dev/null; sleep 0.5
pgrep -f "$T/align-deaf.sh" > /dev/null && ok "the align ignores TERM (positive control)" || bad "the deaf align ended on TERM"
kill -KILL -- "-$BG" 2>/dev/null; wait "$BG" 2>/dev/null; BG=""
[ "$(st)" = fail ] && grep -qE 'not finished|stopped before it finished' "$LINE" && ok "killed outright: the older ok is gone, fail stands" \
  || bad "killed: $(cat "$LINE")"
SERVICE_RESULT=timeout EXIT_CODE=killed EXIT_STATUS=KILL bash "$S" --stop-post > /dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(st)" = fail ] && grep -q 'the unit ended timeout (killed KILL)' "$LINE" && ok "ExecStopPost after a timeout: fail, said" \
  || bad "stop-post timeout: rc $rc $(cat "$LINE")"
fresh; push_up 1; bash "$S" > /dev/null 2>&1; before=$(cat "$LINE")
SERVICE_RESULT=success EXIT_CODE=exited EXIT_STATUS=0 bash "$S" --stop-post > /dev/null 2>&1
[ "$(cat "$LINE")" = "$before" ] && ok "ExecStopPost after success: the tick's line stands" || bad "stop-post success changed the line"
push_up 1; ALIGN_RC=6 bash "$S" > /dev/null 2>&1; before=$(cat "$LINE")
SERVICE_RESULT=exit-code EXIT_CODE=exited EXIT_STATUS=2 bash "$S" --stop-post > /dev/null 2>&1
[ "$(cat "$LINE")" = "$before" ] && grep -q 'branch moved' "$LINE" && ok "ExecStopPost after a published fail (2): that fail stands" \
  || bad "stop-post 2: $(cat "$LINE")"
SERVICE_RESULT=exit-code EXIT_CODE=exited EXIT_STATUS=1 bash "$S" --stop-post > /dev/null 2>&1
grep -q 'the unit ended exit-code (exited 1)' "$LINE" && ok "ExecStopPost after exit 1 (nothing published): fail" || bad "stop-post 1: $(cat "$LINE")"

# 13c. exit 1 when no line could be published at all (the checks dir is a file)
fresh; : > "$T/notadir"; rc=$(DREAMTEAM_CHECKS_DIR="$T/notadir" bash "$S" > /dev/null 2>&1; echo $?)
[ "$rc" = 1 ] && ok "nothing published: exits 1" || bad "nothing published: rc $rc"

# 13d. every outcome that is no skip resets the count: 7 skips, a missing wrapper, a skip reads 1; and 2 skips, a tick
# stopped by a signal, a skip reads 1
fresh; push_up 1
setsid flock "$T/heavy.lock" sleep 60 & BG=$!
for i in $(seq 1 50); do flock -n "$T/heavy.lock" true || break; sleep 0.05; done
for i in 1 2 3 4 5 6 7; do bash "$S" > /dev/null 2>&1; done
grep -q '(7 in a row' "$LINE" || bad "reset: 7 skips not counted: $(cat "$LINE")"
DREAMTEAM_ALIGN_HEAVY="$T/no-such-heavy-run.sh" bash "$S" > /dev/null 2>&1
bash "$S" > /dev/null 2>&1
grep -q 'skipped: heavy job running (1 in a row' "$LINE" && [ "$(item skips)" = 1 ] && ok "a missing wrapper resets the skips" \
  || bad "reset after no wrapper: $(cat "$LINE")"
kill -- "-$BG" 2>/dev/null; wait "$BG" 2>/dev/null; BG=""
bash "$S" > /dev/null 2>&1; [ "$(st)" = ok ] || bad "reset: the free tick did not align: $(cat "$LINE")"
printf '5\n' > "$SKIPS"; push_up 1
DREAMTEAM_ALIGN_SCRIPT="$T/align-slow.sh" setsid bash "$S" > /dev/null 2>&1 & BG=$!
for i in $(seq 1 100); do pgrep -f "$T/align-slow.sh" > /dev/null && break; sleep 0.05; done
kill -TERM -- "-$BG"; wait "$BG" 2>/dev/null; BG=""
[ "$(cat "$SKIPS")" = 0 ] && ok "a stopped tick resets the skips" || bad "reset after a stop: skips $(cat "$SKIPS")"
printf '4\n' > "$SKIPS"; SERVICE_RESULT=timeout EXIT_CODE=killed EXIT_STATUS=KILL bash "$S" --stop-post > /dev/null 2>&1
[ "$(cat "$SKIPS")" = 0 ] && [ "$(item skips)" = 0 ] && ok "a unit that ended badly resets the skips" || bad "reset after stop-post: skips $(cat "$SKIPS")"

# 13e. the state items can't be written (items.tmp is a directory): fail, published with no items, never the older ones
fresh; push_up 1; bash "$S" > /dev/null 2>&1; [ "$(item state)" = aligned ] || bad "items: the positive control"
mkdir -p "$T/state/dreamteam/dreamteam-align/items.tmp"
rc=$(run)
[ "$rc" = 2 ] && [ "$(st)" = fail ] && grep -q 'state items could not be written' "$LINE" \
  && [ "$(jq -c .items "$JSON")" = "[]" ] && [ "$(jq -r .line "$JSON")" = "$(cat "$LINE")" ] \
  && ok "items not written: fail, the sidecar current with no items, exits 2" || bad "items: rc $rc $(cat "$LINE") $(jq -c .items "$JSON" 2>/dev/null)"

# 14. the real align-synced-tree.sh, where present: behind and clean is aligned by it
real="${DREAMTEAM_REAL_HOME:-$HOME}/.claude/scripts/align-synced-tree.sh"
if [ -f "$real" ] && grep -q -e '--require-clean' "$real"; then
  fresh; push_up 2; DREAMTEAM_ALIGN_SCRIPT="$real" bash "$S" > /dev/null 2>&1
  [ "$(st)" = ok ] && [ "$(item state)" = aligned ] && [ "$(head_)" = "$(uptip)" ] && [ -z "$(git -C "$T/co" status --porcelain)" ] \
    && ok "real align: aligned, tree clean" || bad "real align: $(cat "$LINE")"
else
  echo "SKIP: real align-synced-tree.sh with --require-clean not present at $real (claude-config #260)"
fi

# 15. usage
rc=$(run extra); [ "$rc" = 22 ] && ok "usage: 22" || bad "usage: rc $rc"

# 16. the unit pair (static; nothing installed): a oneshot running the host's own checkout's script at idle priority,
# every 15 min, persistent, no scratch or tmp path
U="$R/systemd/dreamteam-align.service"; W="$R/systemd/dreamteam-align.timer"
grep -qx 'Type=oneshot' "$U" && grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/dreamteam-align.sh' "$U" \
  && grep -qx 'IOSchedulingClass=idle' "$U" && grep -qE '^TimeoutStartSec=' "$U" && ! grep -qE '/tmp|scratch' "$U" \
  && grep -qx 'ExecStopPost=/usr/bin/bash %h/Projects/dreamteam/scripts/dreamteam-align.sh --stop-post' "$U" \
  && ok "service: oneshot, the repo's script, idle, bounded, ExecStopPost" || bad "service shape"
grep -qx 'OnCalendar=\*:0/15' "$W" && grep -qx 'Persistent=true' "$W" && grep -qx 'WantedBy=timers.target' "$W" \
  && ok "timer: every 15 min, persistent" || bad "timer shape"

echo "dreamteam-align: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
