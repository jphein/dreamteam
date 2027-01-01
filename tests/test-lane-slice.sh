#!/usr/bin/env bash
# dreamteam — tests for the lane slices (Flow row 7e039111; PR A of the #282 split, lead ruling 7128796049):
#   • scripts/lane-slice.sh       lanes.slice from config, lane sessions' processes moved into per-lane scopes with
#                                 their budgets, the lead and excluded sessions moved OUT, reconcile, rollback
#   • scripts/host-io-check.sh    CHECK <host>-io: a victim probe beside the pressure number
#   • the four USER unit files
# Nothing in this change runs as root: there is no root helper here, and the suite checks that none is shipped.
#
# Hermetic: /proc and the cgroup tree are fixture dirs through the scripts' seams; systemctl, systemd-run,
# busctl, tmux and ps are PATH stubs that LOG what they were asked to do, so the tests assert what the tools
# DID. Nothing here touches a real unit, cgroup or session. The one real thing is the probe: it reads and
# writes a 1 MiB file in the test's temp dir.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LS="$ROOT/scripts/lane-slice.sh"; HC="$ROOT/scripts/host-io-check.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
ok() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
B="$T/bin"; LOG="$T/calls.log"; mkdir -p "$B" "$T/sys/nvme0n1" "$T/sys/sda"; : > "$LOG"
echo "259:0" > "$T/sys/nvme0n1/dev"; echo "8:0" > "$T/sys/sda/dev"
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$B/$1"; chmod +x "$B/$1"; }
ID=7d65ba827db467c06a6c9432b76d9bef1b9aa4255035aee5a0e7d593d1d399a4
stub docker 'echo "docker $*" >> "'"$LOG"'"; [ "$1" = inspect ] && [ "${4:-}" = mempalace-db ] && { echo '"$ID"'; exit 0; }; exit 1'
stub systemctl 'echo "systemctl $*" >> "'"$LOG"'"
case "$*" in
  *"show dreamteam-lane-slice.timer -p FragmentPath"*) cat "'"$T"'/timer-fp" 2>/dev/null ;;
  *"--user set-property --runtime"*) [ ! -e "'"$T"'/setfail/$4" ] ;;
  *"-p Description -p InvocationID"*) printf "Description=%s\nInvocationID=%s\n" "$(cat "'"$T"'/desc" 2>/dev/null)" "$(cat "'"$T"'/inv/$3" 2>/dev/null || echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
    # swap: the unit is REPLACED right after this answer (another start of that name: another InvocationID)
    if [ -e "'"$T"'/swap" ]; then mkdir -p "'"$T"'/inv"; echo dddddddddddddddddddddddddddddddd > "'"$T"'/inv/$3"; fi ;;
  *"-p InvocationID"*) n=$(( $(cat "'"$T"'/invn.$3" 2>/dev/null || echo 0) + 1 )); echo "$n" > "'"$T"'/invn.$3"
    # inv-swap-at N: from the Nth read of this unit on, it is ANOTHER start of that name
    if [ -e "'"$T"'/inv-swap-at" ] && [ "$n" -ge "$(cat "'"$T"'/inv-swap-at")" ]; then echo eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
    else cat "'"$T"'/inv/$3" 2>/dev/null || echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; fi ;;
  *"-p Description"*) cat "'"$T"'/desc" 2>/dev/null ;;
  *"-p ControlGroup"*) cat "'"$T"'/cgof/$3" 2>/dev/null || cat "'"$T"'/controlgroup" 2>/dev/null ;;
  *"show nosuch.service -p LoadState"*) echo not-found ;;
  *"-p LoadState"*) echo loaded ;;
  *"set-property --runtime broken.service"*) exit 1 ;;
  *"-p IOWeight"*) echo 20 ;;
  *"--user is-active --quiet"*) [ -e "'"$T"'/up/$4" ] || { [ -e "'"$T"'/scope-up" ] && [ ! -e "'"$T"'/strict" ]; } ;;
  *"--user list-units lane-"*) cat "'"$T"'/lane-units" 2>/dev/null ;;
  *"--user list-units dreamteam-"*) cat "'"$T"'/fleet-units" 2>/dev/null ;;
  *"-p TasksCurrent"*) cat "'"$T"'/tasks" 2>/dev/null || echo 1 ;;
  *"--user daemon-reload"*) [ ! -e "'"$T"'/reload-fails" ] ;;
esac'

echo "── lane-slice.sh ────────────────────────────────────────────────"
ok "passes bash -n" 'bash -n "$LS"'
X="$T/xdg"; P="$T/proc"; mkdir -p "$X" "$P"
U="$X/systemd/user"
cfg() { printf '%s\n' "$1" > "$T/config.json"; }
run_ls() { LANE_SLICE_STATE="$T/state" LANE_SLICE_LOCK="$T/lane.lock" LANE_SLICE_UID=1000 DREAMTEAM_CONFIG="$T/config.json" DREAMTEAM_HOST=test-nooverlay XDG_CONFIG_HOME="$X" DREAMTEAM_PROC="$P" DREAMTEAM_CGROUP_ROOT="$T/cg" PATH="$B:$PATH" bash "$LS" "$@" > "$T/out" 2> "$T/err"; }
# sessions: lead (excluded), alpha (panes 100 → 101 → 102, and 110), beta (200, already in the slice), gamma (300 in a dreamteam scope)
# every discovery call (tmux, ps) notes whether the run's lock was HELD at that moment (xreview #288 r2 item 3)
LSTATE='if flock -n "'"$T"'/lane.lock" true 2>/dev/null; then echo free; else echo held; fi >> "'"$T"'/lockstate"'
stub tmux "$LSTATE"'
case "$*" in
  *list-sessions*) cat "'"$T"'/sessions" 2>/dev/null || printf "lead\nalpha\nbeta\ngamma\n" ;;
  *"list-panes -s -t =a.b"*) echo 400 ;;
  *"list-panes -s -t =a_b"*) echo 410 ;;
  *"list-panes -s -t =alpha"*) printf "100\n110\n" ;;
  *"list-panes -s -t =beta"*) echo 200 ;;
  *"list-panes -s -t =gamma"*) echo 300 ;;
  *"list-panes -s -t =lead"*) echo 900 ;;
  *"list-panes -s -t =ex"*) echo 100 ;;
  *"list-panes -s -t =ldr"*) printf "900\n110\n" ;;
esac'
stub ps "$LSTATE"'
printf "100 1\n101 100\n102 101\n110 1\n200 1\n300 1\n301 300\n900 1\n901 900\n555 1\n"'
stub busctl 'echo "busctl $*" >> "'"$LOG"'"; [ ! -e "'"$T"'/busctl-fails" ] || exit 1
if [ "${6:-}" = AttachProcessesToUnit ]; then shift 10; for q in "$@"; do find "'"$T"'/cg" -name cgroup.procs -type f -exec sed -i "/^$q\$/d" {} + 2>/dev/null; done
  [ -e "'"$T"'/fork-after" ] && cat "'"$T"'/fork-after" >> "$(cat "'"$T"'/fork-into")"; fi; exit 0'
# The script starts this stub in the BACKGROUND and waits for the unit to be up (dreamteam 549): the stub marks it up
# LAST, after the cgroup and the description are written, as systemd answers for a started unit. slow-start holds
# seconds to wait first (a loaded host); srun-fails makes it exit at once without starting anything.
stub systemd-run 'echo "systemd-run $*" >> "'"$LOG"'"; [ -e "'"$T"'/srun-fails" ] && exit 1
[ -e "'"$T"'/slow-start" ] && sleep "$(cat "'"$T"'/slow-start")"
[ -e "'"$T"'/migrate-110" ] && echo "0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-other.scope" > "'"$T"'/proc/110/cgroup"
[ -e "'"$T"'/migrate2-110" ] && echo "0::/user.slice/user-1000.slice/user@1000.service/app.slice/tmux-spawn-0000aaaa-bbbb.scope" > "'"$T"'/proc/110/cgroup"
[ -e "'"$T"'/reuse-110" ] && printf "110 (bash) S 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 99\n" > "'"$T"'/proc/110/stat"
# the cgroup the manager gives the scope it starts: <manager>/<slice, app.slice by default>/<unit>
u=""; sl=app.slice; for a in "$@"; do case "$a" in --unit=*) u="${a#--unit=}.scope" ;; --slice=*) sl="${a#--slice=}" ;; esac; done
[ -n "$u" ] && mkdir -p "'"$T"'/cgof" && echo "/user.slice/user-1000.slice/user@1000.service/$sl/$u" > "'"$T"'/cgof/$u"
for a in "$@"; do case "$a" in --description=*) if [ -e "'"$T"'/desc-foreign" ]; then echo "someone else" > "'"$T"'/desc"; else printf "%s\n" "${a#--description=}" > "'"$T"'/desc"; fi ;; esac; done
touch "'"$T"'/scope-up"; for a in "$@"; do case "$a" in --unit=*) mkdir -p "'"$T"'/up"; touch "'"$T"'/up/${a#--unit=}.scope" ;; esac; done
if [ -e "'"$T"'/slow-start" ]; then touch "'"$T"'/slow-done"; fi'
# the unit names (scripts/lib/lane-unit.sh, Flow cfcc5233): <prefix>-<name>.scope for a plain name; a folded name
# keeps <prefix>-<safe name>-<8 hex of sha256 of the raw name>.scope (its own cases further down)
h8() { printf '%s' "$1" | sha256sum | cut -c1-8; }
UA="lane-alpha.scope"; UB="lane-beta.scope"; UG="lane-gamma.scope"; UL="lane-lead.scope"
UO="lane-oldsession.scope"; OL="out-lead.scope"; OA="out-alpha.scope"
ST="$T/state"; INV0=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; UM="user.slice/user-1000.slice/user@1000.service"
own() { mkdir -p -m 700 "$ST"; local u; for u in "$@"; do echo "$INV0" > "$ST/scope.$u"; done; }      # as if this tool had created these scopes
disown_() { local u; for u in "$@"; do rm -f "$ST/scope.$u"; done; }
# (the anchor-record fixture went with the anchor records, Sen 2026-12-11 23:51)
# pst <pid>: a /proc/<pid>/stat whose start time (field 22) is 1000 (lane-slice reads it to tell a reused pid)
pst() { printf '%s (x) S 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1000\n' "$1" > "$P/$1/stat"; }
pcg() { mkdir -p "$P/$1"; echo "0::/user.slice/user-1000.slice/user@1000.service/$2" > "$P/$1/cgroup"; pst "$1"; }
for p in 100 101 102 110 900 901 555; do pcg $p "app.slice/tmux-spawn-x.scope"; done
pcg 200 "lanes.slice/$UB"; pcg 300 "lanes.slice/$UG"; pcg 301 "app.slice/dreamteam-proj.scope"

cfg '{"lanes":{"enabled":false,"exclude":["lead"]}}'; : > "$LOG"; run_ls attach; rc=$?
ok "not enabled: attach does nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$LOG" ]'
cfg '{}'; : > "$LOG"; run_ls install; rc=$?
ok "no .lanes at all: install writes nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -e "$U/lanes.slice" ]'
cfg '{"lanes":{"enabled":true,"lead":["boss"]}}'; : > "$LOG"; run_ls attach; rc=$?
ok "enabled without .lanes.exclude: REFUSED (exit 2), nothing moved" '[ "$rc" -eq 2 ] && [ ! -s "$LOG" ]'
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":"lead"}}'; run_ls attach
ok "exclude that is not a list is refused" '[ "$?" -eq 2 ]'
# enabling needs the lead NAMED: with no .lanes.lead the lead's session is attached as a lane (its processes moved
# into lanes.slice under the lanes' budget). The lead's name in .lanes.exclude alone is not enough: exclude is for
# sessions that are not lanes, lead is the one this tool must also move OUT if found inside.
# "Nothing written" = no unit dir, no drop-in, no state record, and no command run (the lock file is not counted:
# it is taken before the config is read, xreview #583 r1).
fresh() { : > "$LOG"; rm -rf "$U" "$T/state"; }
untouched() { [ ! -s "$LOG" ] && [ ! -e "$U" ] && [ ! -e "$T/state" ]; }
cfg '{"lanes":{"enabled":true,"exclude":["lead"]}}'; fresh; run_ls attach; rc=$?
ok "enabled with no .lanes.lead: attach REFUSED (exit 2), nothing moved or written, and the message names .lanes.lead" '[ "$rc" -eq 2 ] && untouched && grep -qF ".lanes.lead" "$T/err"'
cfg '{"lanes":{"enabled":true,"exclude":["lead"],"lead":[]}}'; fresh; run_ls install; rc=$?
ok "enabled with an empty .lanes.lead: install REFUSED (exit 2), nothing written" '[ "$rc" -eq 2 ] && untouched'
cfg '{"lanes":{"enabled":true,"exclude":["lead"],"lead":[""]}}'; fresh; run_ls attach; rc=$?
ok "enabled with only an empty name in .lanes.lead: REFUSED (exit 2), nothing moved or written" '[ "$rc" -eq 2 ] && untouched'
cfg '{"lanes":{"enabled":true,"exclude":["lead"],"lead":["   ","\t"]}}'; fresh; run_ls attach; rc=$?
ok "enabled with only whitespace names in .lanes.lead: REFUSED (exit 2), nothing moved or written" '[ "$rc" -eq 2 ] && untouched'
cfg '{"lanes":{"enabled":true,"exclude":["lead"],"lead":[1,null,{}]}}'; fresh; run_ls install; rc=$?
ok "enabled with only non-string entries in .lanes.lead: install REFUSED (exit 2), nothing written" '[ "$rc" -eq 2 ] && untouched'
cfg '{"lanes":{"enabled":false,"exclude":["lead"]}}'; : > "$LOG"; run_ls attach; rc=$?
ok "not enabled and no .lanes.lead: still exit 0, nothing done (the rule is for enabling)" '[ "$rc" -eq 0 ] && [ ! -s "$LOG" ]'
for bad in '"cpuWeight":0' '"ioWeight":20000' '"memoryHigh":"lots"' '"memorySwapMax":"8G; rm"' '"units":["../x.service"]' '"units":["gate"]'; do
  cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":[],'"$bad"'}}'; rm -rf "$U"; run_ls install; rc=$?
  if [ "$rc" -eq 2 ] && [ ! -e "$U/lanes.slice" ]; then pass "bad value refused, nothing written: $bad"; else fail "bad value '$bad': rc $rc"; fi
done

cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"],"cpuWeight":40,"ioWeight":20,"memoryHigh":"12G","memorySwapMax":"4G","units":["plan-gate.service"]}}'
rm -rf "$U"; : > "$LOG"; run_ls install; rc=$?
ok "install: exit 0 and the user manager is reloaded" '[ "$rc" -eq 0 ] && grep -qxF "systemctl --user daemon-reload" "$LOG"'
ok "install: the slice carries the four settings" 'grep -qx "CPUWeight=40" "$U/lanes.slice" && grep -qx "IOWeight=20" "$U/lanes.slice" && grep -qx "MemoryHigh=12G" "$U/lanes.slice" && grep -qx "MemorySwapMax=4G" "$U/lanes.slice" && grep -qx "\[Slice\]" "$U/lanes.slice"'
ok "install: the gate unit's drop-in puts it in the slice, under [Service]" 'grep -qx "\[Service\]" "$U/plan-gate.service.d/20-lanes-slice.conf" && grep -qx "Slice=lanes.slice" "$U/plan-gate.service.d/20-lanes-slice.conf"'
if command -v systemd-analyze > /dev/null 2>&1; then
  mkdir -p "$T/verify"; cp "$U/lanes.slice" "$T/verify/"
  if systemd-analyze --user verify "$T/verify/lanes.slice" > "$T/verify.out" 2>&1; then pass "systemd-analyze accepts the generated slice"; else fail "generated slice rejected: $(head -2 "$T/verify.out")"; fi
  printf '[Slice]\nCPUWeight=banana\n' > "$T/verify/broken.slice"
  if systemd-analyze --user verify "$T/verify/broken.slice" 2>&1 | grep -qi 'cpuweight\|invalid\|failed'; then pass "…and rejects a broken one (the verify is not vacuous)"; else fail "systemd-analyze accepted a broken slice"; fi
fi
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"]}}'; rm -rf "$U"; run_ls install
ok "install: empty memory settings are left out; weights default to 50 and 25" '! grep -q "Memory" "$U/lanes.slice" && grep -qx "CPUWeight=50" "$U/lanes.slice" && grep -qx "IOWeight=25" "$U/lanes.slice"'
echo "someone else's unit" > "$U/lanes.slice"; run_ls install; rc=$?
ok "install refuses to replace a slice file that is not ours" '[ "$rc" -eq 1 ] && grep -qx "someone else.s unit" "$U/lanes.slice"'
run_ls uninstall; rc=$?
ok "uninstall leaves a file that is not ours" '[ "$rc" -eq 1 ] && [ -e "$U/lanes.slice" ]'
rm -f "$U/lanes.slice"
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"],"units":["plan-gate.service"]}}'; run_ls install; run_ls uninstall; rc=$?
ok "uninstall removes the slice and the drop-in it wrote" '[ "$rc" -eq 0 ] && [ ! -e "$U/lanes.slice" ] && [ ! -e "$U/plan-gate.service.d/20-lanes-slice.conf" ]'

cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"]}}'; : > "$LOG"; rm -f "$T/scope-up"; run_ls attach; rc=$?
ok "attach: exit 0" '[ "$rc" -eq 0 ]'
ok "attach: alpha's panes AND their descendants go in one call (4 pids: 100 101 102 110)" 'grep -q "AttachProcessesToUnit ssau $UA / 4 100 101 102 110$" "$LOG"'
ok "attach: the scope is created inside lanes.slice, delegated" 'grep -q "systemd-run --user --quiet --scope --collect --unit=${UA%.scope} --slice=lanes.slice -p Delegate=yes" "$LOG"'
ok "attach: the excluded session (the lead) is never moved" '! grep -q "lane-lead\|[ /]900\b\|[ /]901\b" "$LOG"'
ok "attach: a process already in the slice is not moved again" '! grep -q "lane-beta" "$LOG"'
ok "attach: a process in a dreamteam-*.scope stays there" '! grep "AttachProcessesToUnit" "$LOG" | grep -q " 301"'
ok "attach: an unrelated process of the user is never moved" '! grep "AttachProcessesToUnit" "$LOG" | grep -q " 555"'
touch "$T/busctl-fails"; run_ls attach; rc=$?; rm -f "$T/busctl-fails"
ok "attach: a move the manager refuses is exit 1 and says which session" '[ "$rc" -eq 1 ] && grep -q "could not move session alpha" "$T/err"'
printf '%s loaded active running x\n' "$UA" "$UO" > "$T/lane-units"; echo 1 > "$T/tasks"; own "$UO"; : > "$LOG"; run_ls attach
ok "attach: a lane scope of ours whose session is gone is NOT stopped (nothing here stops a scope; --collect ends it when empty)" '! grep -q "stop $UO" "$LOG" && ! grep -q "stop $UA" "$LOG"'
echo 3 > "$T/tasks"; : > "$LOG"; own "$UO"; run_ls attach      # (the run above left $UO as it was: nothing here stops a scope)
ok "attach: …but not while it still holds processes" '! grep -q "systemctl --user stop" "$LOG"'
rm -f "$T/lane-units"
mkdir -p "$T/cg/user.slice/user-$(id -u).slice/user@$(id -u).service"; M="$T/cg/user.slice/user-$(id -u).slice/user@$(id -u).service"
echo "cpu memory pids" > "$M/cgroup.controllers"; echo "cpu memory pids" > "$M/cgroup.subtree_control"; : > "$T/cg/io.cost.qos"; : > "$LOG"; run_ls status
ok "status: says the io controller is not delegated and io.cost is off; moves nothing" 'grep -q "NOT delegated" "$T/out" && grep -q "io.cost: off" "$T/out" && ! grep -q "Attach\|systemd-run" "$LOG"'
echo "cpu io memory pids" > "$M/cgroup.controllers"; run_ls status
ok "status: delegated but not yet used by the running manager is said so" 'grep -q "delegated, NOT yet used" "$T/out"'
echo "cpu io memory pids" > "$M/cgroup.subtree_control"; echo "259:0 enable=1 ctrl=user" > "$T/cg/io.cost.qos"; run_ls status
ok "status: both in place" 'grep -q "in use by the user manager" "$T/out" && grep -q "io.cost: on (1 device" "$T/out"'
ok "status: counts each session's processes in the slice, and names the excluded one" 'grep -qx "session alpha: 0 of 4 processes in lanes.slice" "$T/out" && grep -qx "session beta: 1 of 1 processes in lanes.slice" "$T/out" && grep -qx "session lead: not a lane, outside the slice (2 processes)" "$T/out"'
run_ls bogus; ok "an unknown verb is exit 22" '[ "$?" -eq 22 ]'

echo "── never a lane · budgets · fleet scopes · the hook · reconcile · rollback (xreview #282 r1) ─"
UM="user.slice/user-$(id -u).slice/user@$(id -u).service"
# a session that is NOT a lane but has processes inside the slice (it was attached once) is moved OUT
pcg 900 "lanes.slice/$UL"; pcg 901 "lanes.slice/$UL"
cfg '{"lanes":{"enabled":true,"exclude":[],"lead":["lead"]}}'; : > "$LOG"; rm -f "$T/scope-up"; run_ls status
ok "status: a lead session found inside the slice is said so" 'grep -qx "session lead: NOT a lane, but 2 of 2 processes are in lanes.slice (the next attach moves them out)" "$T/out"'
run_ls attach; rc=$?
ok "attach: a .lanes.lead session's processes inside the slice are moved OUT, into a scope outside it" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau $OL / 2 900 901$" "$LOG" && grep -q "systemd-run --user --quiet --scope --collect --unit=${OL%.scope} -p Delegate=yes" "$LOG" && ! grep -q -- "--unit=${OL%.scope} --slice" "$LOG"'
ok "…and it is never placed in a lane scope" '! grep -q "$UL / " "$LOG"'
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"]}}'; : > "$LOG"; run_ls attach
ok "the same for a session named only in .lanes.exclude" 'grep -q "AttachProcessesToUnit ssau $OL / 2 900 901$" "$LOG"'
touch "$T/busctl-fails"; run_ls attach; rc=$?; rm -f "$T/busctl-fails"
ok "a move OUT that fails is exit 1 and names the session" '[ "$rc" -eq 1 ] && grep -q "session lead is not a lane but its processes could not be moved out" "$T/err"'
pcg 900 "app.slice/tmux-spawn-lead.scope"; pcg 901 "app.slice/tmux-spawn-lead.scope"; : > "$LOG"; run_ls attach; run_ls status
ok "a lead that is outside the slice is left exactly where it is" '! grep -q "out-lead\| 900\| 901" "$LOG" && grep -qx "session lead: not a lane, outside the slice (2 processes)" "$T/out"'
ok "lane-slice marks and protects nothing (that is the watchdog's scope and the root helper)" '! grep -q "oomd_avoid\|setxattr\|oom_score" "$LS"'

# each lane's OWN budget, on its own scope, also for a lane that is already placed
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"],"perLane":{"memoryHigh":"5G","memorySwapMax":"1G"}}}'; : > "$LOG"; touch "$T/scope-up"; own "$UB" "$UG"; run_ls attach
ok "per-lane budget: set on the lane's own scope" 'grep -qxF "systemctl --user set-property --runtime $UA MemoryHigh=5G MemorySwapMax=1G" "$LOG"'
ok "…and on a lane that was placed earlier (a changed config reaches a running lane)" 'grep -qxF "systemctl --user set-property --runtime $UB MemoryHigh=5G MemorySwapMax=1G" "$LOG"'
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"]}}'; : > "$LOG"; run_ls attach
ok "no perLane: no budget is set" '! grep -q "set-property --runtime lane-" "$LOG"'
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"],"perLane":{"memoryHigh":"5G; rm"}}}'; run_ls attach
ok "a bad per-lane value is refused" '[ "$?" -eq 2 ]'
rm -f "$T/scope-up"

# a fleet scope holding a lane's processes is not moved; it gets the lanes' weights
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"],"cpuWeight":40,"ioWeight":20}}'; : > "$LOG"; run_ls attach
ok "a dreamteam-*.scope with a lane's processes gets the slice's CPUWeight and IOWeight" 'grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight=40 IOWeight=20" "$LOG"'
# ── xreview #288 r1 / Sen 09:46: what is NEVER moved or weighted, and the name that reaches systemctl ──────────
raw() { mkdir -p "$P/$1"; echo "0::$2" > "$P/$1/cgroup"; pst "$1"; }      # a cgroup path given whole
restore() { for p in 100 101 102 110 900 901 555; do pcg $p "app.slice/tmux-spawn-x.scope"; done; pcg 200 "lanes.slice/$UB"; pcg 300 "lanes.slice/$UG"; pcg 301 "app.slice/dreamteam-proj.scope"; }
raw 301 "/system.slice/dreamteam-proj.scope"; : > "$LOG"; run_ls attach
ok "a lane's process under /system.slice, in a unit NAMED like a fleet scope: never weighted (no set-property for it), never moved, and said" '! grep -q "set-property --runtime dreamteam-proj.scope" "$LOG" && ! grep "AttachProcessesToUnit" "$LOG" | grep -q " 301" && grep -q "pid 301 of session gamma is under system.slice" "$T/out"'
raw 110 "/system.slice/some.service"; : > "$LOG"; run_ls attach
ok "a lane's pane process that sits in a system service: NOT moved into the slice" '! grep "AttachProcessesToUnit" "$LOG" | grep -qw 110 && grep -q "pid 110 of session alpha is under system.slice" "$T/out" && grep "AttachProcessesToUnit" "$LOG" | grep -qw 100'
restore; pcg 102 "app.slice/lead-spire.scope"; : > "$LOG"; run_ls attach
ok "a lane's process found in the lead's scope (lead-spire.scope): never moved out of it" '! grep "AttachProcessesToUnit" "$LOG" | grep -qw 102 && grep -q "pid 102 of session alpha is in a lead scope" "$T/out"'
restore; raw 301 "/user.slice/user-1001.slice/user@1001.service/app.slice/dreamteam-proj.scope"; : > "$LOG"; run_ls attach
ok "a dreamteam-*.scope in ANOTHER user's manager: its name never reaches systemctl" '! grep -q "set-property --runtime dreamteam-proj.scope" "$LOG" && grep -q "not a fleet scope of this user" "$T/out"'
for badname in 'dreamteam-a b.scope' 'dreamteam-x;id.scope' 'dreamteam-$(id).scope' 'dreamteam-.scope' "dreamteam-$(printf 'x%.0s' $(seq 1 90)).scope"; do
  restore; raw 301 "/user.slice/user-1000.slice/user@1000.service/app.slice/$badname"; : > "$LOG"; run_ls attach
  if ! grep "set-property" "$LOG" | grep -q "dreamteam-"; then pass "a cgroup path whose unit name is not a plain fleet-scope name (${badname:0:24}…): nothing is handed to set-property"; else fail "unvalidated unit name reached systemctl: $(grep set-property "$LOG")"; fi
done
restore; pcg 901 "app.slice/dreamteam-proj.scope"; : > "$LOG"; run_ls attach
ok "a fleet scope that ALSO holds the lead's processes (the lead is excluded): NOT given the lanes' weights, and said" '! grep -q "set-property --runtime dreamteam-proj.scope CPUWeight=40" "$LOG" && grep -q "fleet scope dreamteam-proj.scope also holds the lead" "$T/out"'
restore; : > "$LOG"; run_ls attach
ok "(control: with the fixture restored the fleet scope gets its weights again)" 'grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight=40 IOWeight=20" "$LOG"'
# ONE lock over discovery and mutation
( exec 7>"$T/lane.lock"; flock 7; sleep 9 ) & lh=$!; sleep 0.4; : > "$LOG"      # held through all five calls below (each waits 1 s at most)
LANE_SLICE_LOCK_WAIT=1 run_ls attach; rc=$?
ok "attach while another run holds the lock past its wait: exit 75 and NOTHING was looked at or changed" '[ "$rc" -eq 75 ] && [ ! -s "$LOG" ] && grep -q "another lane-slice run holds" "$T/err"'
LANE_SLICE_LOCK_WAIT=1 run_ls install; rc=$?; ok "install while the lock is held: exit 75, nothing done" '[ "$rc" -eq 75 ] && [ ! -s "$LOG" ]'
LANE_SLICE_LOCK_WAIT=1 run_ls uninstall; rc=$?; ok "uninstall while the lock is held: exit 75, nothing done" '[ "$rc" -eq 75 ] && [ ! -s "$LOG" ]'
LANE_SLICE_LOCK_WAIT=1 run_ls status; rc=$?; ok "status takes no lock: it answers while the lock is held" '[ "$rc" -eq 0 ] && grep -q "^slice lanes.slice" "$T/out"'
: > "$LOG"; LANE_SLICE_LOCK_WAIT=1 run_ls attach --hook; rc=$?; ok "the hook form while the lock is held: still 0, still silent, nothing done" '[ "$rc" -eq 0 ] && [ ! -s "$T/out" ] && [ ! -s "$LOG" ]'
wait "$lh" 2>/dev/null; : > "$LOG"; run_ls attach; rc=$?
ok "once the lock is free attach works again" '[ "$rc" -eq 0 ] && grep -q "set-property --runtime dreamteam-proj.scope" "$LOG"'
ok "the lock is taken with flock -o, so nothing the script starts inherits it, and it covers install, attach and uninstall" 'grep -q "LANE_SLICE_LOCKED=1 flock -o -E 75 -w" "$LS" && grep -q "if \[ \"\$MODE\" != status \] && \[ -z \"\${LANE_SLICE_LOCKED:-}\" \]; then" "$LS"'
run_ls status
ok "status counts a lane's processes that sit in a fleet scope" 'grep -q "^session gamma: 1 of 2 processes in lanes.slice, 1 in a fleet scope (weights only)$" "$T/out"'

# the SessionStart form: silent, exit 0 whatever happens
touch "$T/busctl-fails"; : > "$LOG"; out=$(LANE_SLICE_STATE="$T/state" LANE_SLICE_LOCK="$T/lane.lock" DREAMTEAM_CONFIG="$T/config.json" DREAMTEAM_HOST=test-nooverlay XDG_CONFIG_HOME="$X" DREAMTEAM_PROC="$P" DREAMTEAM_CGROUP_ROOT="$T/cg" PATH="$B:$PATH" bash "$LS" attach --hook 2>&1); rc=$?; rm -f "$T/busctl-fails"
ok "attach --hook: silent and exit 0 even when a move fails, and it did try (through its own time-box)" '[ "$rc" -eq 0 ] && [ -z "$out" ] && grep -q "AttachProcessesToUnit ssau $UA" "$LOG"'
# a tmux that never answers cannot hold a session start: the hook form is killed at its bound and still exits 0
mkdir -p "$T/slow"; printf '#!/bin/sh\nsleep 30\n' > "$T/slow/tmux"; chmod +x "$T/slow/tmux"
t0=$(date +%s); LANE_SLICE_STATE="$T/state" LANE_SLICE_LOCK="$T/lane.lock" DREAMTEAM_CONFIG="$T/config.json" DREAMTEAM_HOST=test-nooverlay XDG_CONFIG_HOME="$X" DREAMTEAM_PROC="$P" DREAMTEAM_CGROUP_ROOT="$T/cg" LANE_SLICE_HOOK_SECS=2 PATH="$T/slow:$B:$PATH" bash "$LS" attach --hook; rc=$?; t1=$(date +%s)
ok "attach --hook with a tmux that hangs: exit 0 within its bound ($((t1 - t0)) s)" '[ "$rc" -eq 0 ] && [ "$((t1 - t0))" -le 5 ]'
run_ls attach --bogus; ok "attach with another word is exit 22" '[ "$?" -eq 22 ]'
hooked() { jq -e --arg c 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/lane-slice.sh" attach --hook' '.hooks.SessionStart[].hooks[] | select(.command == $c and .timeout <= 10)' "$ROOT/hooks/hooks.json" > /dev/null; }
ok "hooks.json runs it at SessionStart in the plain bash form, under a timeout in seconds" 'hooked'

# install reconciles: a unit dropped from the list loses the drop-in this tool wrote
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":[],"units":["a-gate.service","b-gate.service"]}}'; rm -rf "$U"; run_ls install
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":[],"units":["a-gate.service"]}}'; mkdir -p "$U/c-gate.service.d"; echo "[Service]" > "$U/c-gate.service.d/20-lanes-slice.conf"; run_ls install; rc=$?
ok "install again with a shorter list: the dropped unit's drop-in is removed, the kept one stays" '[ ! -e "$U/b-gate.service.d/20-lanes-slice.conf" ] && [ -e "$U/a-gate.service.d/20-lanes-slice.conf" ]'
ok "…a drop-in of that name that is not ours is left, and said (exit 1)" '[ "$rc" -eq 1 ] && [ -e "$U/c-gate.service.d/20-lanes-slice.conf" ]'
rm -rf "$U/c-gate.service.d"

# uninstall is the rollback, and works with a config that cannot be read
run_ls install
LC="$T/cg/$UM/lanes.slice/$UA"; mkdir -p "$LC"; printf '100\n101\n777\n' > "$LC/cgroup.procs"; echo "/$UM/lanes.slice/$UA" > "$T/controlgroup"
echo 1 > "$T/tasks"; for p in 100 101; do echo claude > "$P/$p/comm"; printf 'claude\0' > "$P/$p/cmdline"; done
printf '%s loaded active running x\n' "$UA" > "$T/lane-units"; printf 'dreamteam-proj.scope loaded active running x\ndreamteam-leadonly.scope loaded active running x\ndreamteam-other.scope loaded active running x\n' > "$T/fleet-units"
mkdir -p "$T/cgof"; echo "/user.slice/user-1000.slice/user@1000.service/app.slice/dreamteam-proj.scope" > "$T/cgof/dreamteam-proj.scope"
echo '{ this is not json' > "$T/config.json"; : > "$LOG"; rm -f "$T/scope-up"; echo "$ROOT/systemd/dreamteam-lane-slice.timer" > "$T/timer-fp"; run_ls uninstall; rc=$?; rm -f "$T/timer-fp"
ok "uninstall with an unreadable config still runs (exit 0)" '[ "$rc" -eq 0 ]'
ok "uninstall: the attach timer is NOT disabled or stopped, even when it is this repo's own file; it is named for the operator" '! grep -qE "(disable|stop).*dreamteam-lane-slice.timer" "$LOG" && grep -q "dreamteam-lane-slice.timer is loaded (from $ROOT/systemd/dreamteam-lane-slice.timer)" "$T/out"'
ok "uninstall: no process is moved, no scope is started (every process stays where it is)" '! grep -q "AttachProcessesToUnit" "$LOG" && ! grep -q "systemd-run" "$LOG"'
ok "uninstall: the lane scope is NOT stopped; our record of it is dropped, and said" '! grep -q "stop $UA" "$LOG" && grep -q "$UA: left as it is" "$T/out" && [ ! -e "$ST/scope.$UA" ]'
ok "uninstall: the weights THIS TOOL set on a fleet scope are reset (it holds the record of that start of it)" 'grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight= IOWeight=" "$LOG" && [ ! -e "$ST/weight.dreamteam-proj.scope" ]'
ok "uninstall: a lead-only fleet scope and an unrelated one, both running, are NOT touched: nothing is listed from the manager, nothing set on them" '! grep -q "dreamteam-leadonly\|dreamteam-other" "$LOG" && ! grep -q "list-units dreamteam-" "$LOG"'
ok "uninstall: the slice file and drop-ins are gone" '[ ! -e "$U/lanes.slice" ] && [ ! -e "$U/a-gate.service.d/20-lanes-slice.conf" ]'
# xreview #389 r6 (Sen 00:48): a FOREIGN timer of that name (another file) is left alone; none installed is a note
printf '[Timer]\nOnCalendar=daily\n' > "$T/foreign.timer"; echo "$T/foreign.timer" > "$T/timer-fp"; echo '{ broken' > "$T/config.json"; : > "$LOG"; run_ls uninstall; rc=$?; rm -f "$T/timer-fp"
ok "uninstall: a dreamteam-lane-slice.timer loaded from ANOTHER file is not disabled or stopped either, and uninstall goes on (exit 0)" '[ "$rc" -eq 0 ] && ! grep -qE "(disable|stop).*dreamteam-lane-slice.timer" "$LOG" && grep -q "dreamteam-lane-slice.timer is loaded (from $T/foreign.timer)" "$T/out"'
: > "$LOG"; run_ls uninstall
ok "uninstall: no unit is disabled or stopped anywhere in it" '! grep -qE "systemctl --user (disable|stop|kill|reset-failed)" "$LOG"'
# Sen 2026-12-11 23:51 (PR 389 r4): uninstall never moves and never stops, whatever the scope holds (a child
# cgroup, a sleep infinity, anything): exit 0, every process where it was
own "$UA"; printf '%s loaded active running x\n' "$UA" > "$T/lane-units"; rm -rf "$LC"; mkdir -p "$LC/sub"; printf '100\n782\n' > "$LC/cgroup.procs"; echo 781 > "$LC/sub/cgroup.procs"
echo '{ broken' > "$T/config.json"; : > "$LOG"; run_ls uninstall; rc=$?
ok "uninstall with a child cgroup and a sleep infinity inside: exit 0, nothing moved, nothing stopped" '[ "$rc" -eq 0 ] && ! grep -qE "AttachProcessesToUnit|systemd-run|stop $UA" "$LOG" && [ "$(cat "$LC/cgroup.procs" "$LC/sub/cgroup.procs" | tr "\n" " ")" = "100 782 781 " ]'
rm -f "$T/lane-units" "$T/fleet-units" "$T/controlgroup"; rm -rf "$T/cg/$UM/lanes.slice"

echo "── ownership is a record, never a name (xreview #288 r2; lead 17:02 Tue) ─────────────────"
# strict: a unit is active only when it was started (by the systemd-run stub) or marked up by name, never "all of them"
fresh() { rm -rf "$ST" "$T/inv" "$T/cgof" "$T/desc" "$T/desc-foreign" "$T/sessions" "$T/lane-units" "$T/fleet-units" "$T/controlgroup" "$T/up" "$T/setfail" "$T/swap"; rm -f "$T/scope-up"; restore; mkdir -p "$T/inv" "$T/cgof" "$T/up"; touch "$T/strict"; : > "$LOG"; }
up() { local u; for u in "$@"; do touch "$T/up/$u"; done; }
FC="/user.slice/user-1000.slice/user@1000.service/app.slice"
cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"],"cpuWeight":40,"ioWeight":20,"perLane":{"memoryHigh":"5G"}}}'
# (1) the rollback and the fleet scopes
fresh; run_ls attach
ok "attach records the fleet scope it weights: the InvocationID of that start, written before the weights" '[ "$(cat "$ST/weight.dreamteam-proj.scope")" = "$INV0" ] && grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight=40 IOWeight=20" "$LOG"'
ok "attach records each scope it creates" '[ "$(cat "$ST/scope.$UA")" = "$INV0" ]'
# dreamteam 549: a scope that comes up late (a loaded host) is waited for, up to LANE_SLICE_UP_SECS; a fixed 2 s poll
# refused it and every later step of that attach went with it. settle: the slow stub has finished writing.
settle() { local i; for i in $(seq 100); do [ -e "$T/slow-done" ] && break; sleep 0.1; done; rm -f "$T/slow-done"; }
fresh; : > "$LOG"; echo 2.5 > "$T/slow-start"; run_ls attach; rc=$?; settle
ok "a scope that comes up 2.5 s after systemd-run (a loaded host) is waited for: exit 0, the scope recorded, alpha moved into it" '[ "$rc" -eq 0 ] && [ "$(cat "$ST/scope.$UA" 2>/dev/null)" = "$INV0" ] && grep "AttachProcessesToUnit" "$LOG" | grep -q "ssau $UA "'
fresh; : > "$LOG"; echo 2.5 > "$T/slow-start"; LANE_SLICE_UP_SECS=1 run_ls attach; rc=$?; settle
ok "LANE_SLICE_UP_SECS bounds that wait: at 1 s a 2.5 s start is refused (exit 1, said) and nothing is moved into it" '[ "$rc" -eq 1 ] && grep -q "$UA did not come up" "$T/err" && [ ! -e "$ST/scope.$UA" ] && ! grep "AttachProcessesToUnit" "$LOG" | grep -q "ssau $UA "'
fresh; : > "$LOG"; echo 2.5 > "$T/slow-start"; LANE_SLICE_UP_SECS=08 run_ls attach; rc=$?; settle
ok "a LANE_SLICE_UP_SECS that is not 1 to 60 whole seconds (08) is the default, which waits out the 2.5 s start" '[ "$rc" -eq 0 ] && [ "$(cat "$ST/scope.$UA" 2>/dev/null)" = "$INV0" ]'
rm -f "$T/slow-start"; fresh; touch "$T/srun-fails"; s=$SECONDS; LANE_SLICE_UP_SECS=30 run_ls attach; rc=$?; rm -f "$T/srun-fails"
ok "a systemd-run that exits without starting the scope ends the wait at once, not after LANE_SLICE_UP_SECS (30)" '[ "$rc" -eq 1 ] && [ $((SECONDS - s)) -lt 15 ] && grep -q "$UA did not come up" "$T/err"'
echo "$FC/dreamteam-proj.scope" > "$T/cgof/dreamteam-proj.scope"; echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb > "$T/inv/dreamteam-proj.scope"; : > "$LOG"; run_ls uninstall
ok "rollback: a fleet scope that was STARTED AGAIN since we weighted it (another InvocationID) is not reset; the stale record goes" '! grep -q "set-property --runtime dreamteam-proj.scope" "$LOG" && [ ! -e "$ST/weight.dreamteam-proj.scope" ] && grep -q "not the scope this tool weighted any more" "$T/out"'
fresh; run_ls attach; echo "/system.slice/dreamteam-proj.scope" > "$T/cgof/dreamteam-proj.scope"; : > "$LOG"; run_ls uninstall
ok "rollback: a recorded fleet scope whose cgroup is under /system.slice is not set" '! grep -q "set-property --runtime dreamteam-proj.scope" "$LOG" && grep -q "not inside this user.s manager" "$T/out"'
fresh; run_ls attach; echo "/user.slice/user-1001.slice/user@1001.service/app.slice/dreamteam-proj.scope" > "$T/cgof/dreamteam-proj.scope"; : > "$LOG"; run_ls uninstall
ok "rollback: …nor one in another user's manager" '! grep -q "set-property --runtime dreamteam-proj.scope" "$LOG"'
fresh; mkdir -p -m 700 "$ST"; for bad in 'dreamteam-x;id.scope' 'dreamteam-a b.scope' 'lead-spire.scope' 'octoprint.service'; do echo "$INV0" > "$ST/weight.$bad"; done; echo "$FC/any.scope" > "$T/controlgroup"; : > "$LOG"; run_ls uninstall
ok "rollback: a weight record whose NAME is not a plain fleet-scope name (also lead-spire.scope, a service) hands nothing to set-property" '! grep -q "set-property" "$LOG"'
fresh; mkdir -p -m 700 "$ST"; echo "$FC/dreamteam-lead.scope" > "$T/cgof/dreamteam-lead.scope"; echo "$INV0" > "$T/planted"; ln -s "$T/planted" "$ST/weight.dreamteam-lead.scope"; : > "$LOG"; run_ls uninstall
ok "rollback: a weight record that is a symlink is not believed" '! grep -q "set-property" "$LOG"'
fresh; mkdir -p "$T/elsewhere"; echo "$INV0" > "$T/elsewhere/weight.dreamteam-lead.scope"; echo "$FC/dreamteam-lead.scope" > "$T/cgof/dreamteam-lead.scope"; ln -s "$T/elsewhere" "$ST"; : > "$LOG"; run_ls uninstall; rm -f "$ST"
ok "rollback: a state directory that is a symlink is not believed" '! grep -q "set-property" "$LOG"'
# the lead comes to live in a fleet scope we had weighted: our weights are taken back, and only ours
fresh; run_ls attach; echo "$FC/dreamteam-proj.scope" > "$T/cgof/dreamteam-proj.scope"; pcg 901 "app.slice/dreamteam-proj.scope"; : > "$LOG"; run_ls attach
ok "a fleet scope WE weighted that now also holds the lead: the weights are taken back and the record dropped" 'grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight= IOWeight=" "$LOG" && [ ! -e "$ST/weight.dreamteam-proj.scope" ]'
: > "$LOG"; run_ls attach
ok "…and a lead-shared fleet scope we hold NO record for is not written at all (not weighted, not reset)" '! grep -q "set-property --runtime dreamteam-proj.scope" "$LOG"'
# the lead's ruling on #288 (7150707190), item 1: a failed set-property never costs a record
fresh; pcg 110 "app.slice/dreamteam-two.scope"; mkdir -p "$T/setfail"; touch "$T/setfail/dreamteam-two.scope"; for f in proj two; do echo "$FC/dreamteam-$f.scope" > "$T/cgof/dreamteam-$f.scope"; done
run_ls attach; rc=$?
ok "two fleet scopes, the second's set-property FAILS: exit 1, the first is recorded as weighted, the second is not" '[ "$rc" -eq 1 ] && [ "$(cat "$ST/weight.dreamteam-proj.scope")" = "$INV0" ] && [ ! -e "$ST/weight.dreamteam-two.scope" ] && grep -q "could not set weights on dreamteam-two.scope; it is not recorded" "$T/err"'
rm -rf "$T/setfail"; : > "$LOG"; run_ls uninstall
ok "…and the rollback resets the FIRST and sets nothing on the second" 'grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight= IOWeight=" "$LOG" && ! grep -q "set-property --runtime dreamteam-two.scope" "$LOG"'
fresh; echo "$FC/dreamteam-proj.scope" > "$T/cgof/dreamteam-proj.scope"; run_ls attach; mkdir -p "$T/setfail"; touch "$T/setfail/dreamteam-proj.scope"; run_ls attach; rc=$?
ok "a scope weighted in an earlier run whose re-weighting FAILS keeps its record (exit 1, said)" '[ "$rc" -eq 1 ] && [ "$(cat "$ST/weight.dreamteam-proj.scope")" = "$INV0" ] && grep -q "the record of the earlier weighting is kept" "$T/err"'
rm -rf "$T/setfail"; : > "$LOG"; run_ls uninstall
ok "…so the rollback can still take the earlier weights back" 'grep -qxF "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight= IOWeight=" "$LOG"'
fresh; : > "$ST"; run_ls attach; rc=$?; rm -f "$ST"
ok "a weighting that succeeds but CANNOT be recorded (no usable state directory) is taken back at once: no weight is left that the rollback could not find" '[ "$rc" -eq 1 ] && [ "$(grep -c "set-property --runtime dreamteam-proj.scope" "$LOG")" -eq 2 ] && [ "$(grep "set-property --runtime dreamteam-proj.scope" "$LOG" | tail -n 1)" = "systemctl --user set-property --runtime dreamteam-proj.scope CPUWeight= IOWeight=" ]'
# item 2: the token and the recorded id are read in ONE call; a unit replaced right after it is not ours
fresh; touch "$T/swap"; run_ls attach; rc=$?
ok "the scope is REPLACED between the reads (the stub swaps it after the first answer): the replacement is never recorded as ours, nothing is moved into it, exit 1" '[ "$rc" -eq 1 ] && [ "$(cat "$ST/scope.$UA" 2>/dev/null)" != dddddddddddddddddddddddddddddddd ] && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && grep -q "$UA was replaced after this run started it" "$T/err"'
ok "Description and InvocationID are asked for in one call, and nowhere apart for a new scope" 'grep -q "systemctl --user show $UA -p Description -p InvocationID" "$LOG" && ! grep -q "show $UA -p Description --value" "$LOG"'
# (2) a lane scope is ours only by record
fresh; up "$UA"; run_ls attach; rc=$?
ok "a RUNNING $UA that this tool did not create: REFUSED (exit 1, said), no process moved into it, none started, no budget set on it" '[ "$rc" -eq 1 ] && grep -q "$UA is running and was NOT created by this tool" "$T/err" && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && ! grep -q "systemd-run" "$LOG" && ! grep -q "set-property --runtime $UA" "$LOG"'
fresh; up "$UA"; own "$UA"; echo cccccccccccccccccccccccccccccccc > "$T/inv/$UA"; run_ls attach; rc=$?
ok "…the same when our record is of an EARLIER start of that name (another InvocationID)" '[ "$rc" -eq 1 ] && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && ! grep -q "set-property --runtime $UA" "$LOG"'
fresh; up "$UA"; own "$UA"; mkdir -p "$T/cgof"; echo "/user.slice/user-1000.slice/user@1000.service/lanes.slice/$UA" > "$T/cgof/$UA"; run_ls attach; rc=$?
ok "(control: with a record of this start it is used: moved into, budget set)" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau $UA / 4 100 101 102 110$" "$LOG" && grep -qxF "systemctl --user set-property --runtime $UA MemoryHigh=5G" "$LOG"'
# xreview #389 r5 item 4: attach addresses a NAME; a scope of that name started again after ensure_scope's check
fresh; up "$UA"; own "$UA"; mkdir -p "$T/cgof"; echo "/user.slice/user-1000.slice/user@1000.service/lanes.slice/$UA" > "$T/cgof/$UA"; rm -f "$T"/invn.*; echo 2 > "$T/inv-swap-at"; run_ls attach; rc=$?; rm -f "$T/inv-swap-at" "$T"/invn.*
ok "…but a scope of that name STARTED AGAIN after its check and before the move (another InvocationID at the read right before the call): nothing moved into it, exit 1, said" '[ "$rc" -eq 1 ] && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && grep -q "$UA was replaced before the move" "$T/err"'
# a running, unowned unit of the lane's name whose processes are ALREADY in it (nothing to move): still no budget on it
fresh; up "$UA"; for q in 100 101 102 110; do pcg $q "lanes.slice/$UA"; done; run_ls attach
ok "a running $UA we did not create, holding the lane's processes already: no budget is set on it" '! grep -q "set-property --runtime $UA" "$LOG"'
fresh; touch "$T/desc-foreign"; run_ls attach; rc=$?
ok "a unit of that name that came up WITHOUT this run's token (started by someone else in the same moment): refused, not recorded, nothing moved in" '[ "$rc" -eq 1 ] && [ ! -e "$ST/scope.$UA" ] && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && grep -q "did not come up as the scope this run started" "$T/err"'
fresh; run_ls attach
ok "the scope this tool starts carries a random token in its Description" 'grep -Eq "systemd-run --user --quiet --scope --collect --unit=${UA%.scope} --slice=lanes.slice -p Delegate=yes --description=dreamteam lane-slice [0-9a-f]{16} sleep 30" "$LOG"'
# a foreign lane-*.scope and the rollback, and the orphan sweep
fresh; up "$UA" lane-foreign-12345678.scope "$UO"; own "$UA"; printf '%s loaded active running x\n' "$UA" "lane-foreign-12345678.scope" "$UO" > "$T/lane-units"; echo 1 > "$T/tasks"
LCF="$T/cg/$UM/lanes.slice/x"; mkdir -p "$LCF"; printf '100\n101\n' > "$LCF/cgroup.procs"; echo "/$UM/lanes.slice/x" > "$T/controlgroup"; for q in 100 101; do echo claude > "$P/$q/comm"; printf 'claude\0' > "$P/$q/cmdline"; done
: > "$LOG"; run_ls attach
ok "attach's orphan sweep: a lane-*.scope this tool did not create is never stopped, though its session is gone and it holds one task" '! grep -q "stop lane-foreign-12345678.scope" "$LOG" && ! grep -q "stop $UO" "$LOG"'
: > "$LOG"; run_ls uninstall
ok "rollback: a FOREIGN lane-*.scope is left alone: nothing moved out of it, not stopped, and said" '! grep -q "lane-foreign-12345678\|out-foreign" "$LOG" && ! grep -q "stop $UO" "$LOG" && grep -q "lane-foreign-12345678.scope was not created by this tool" "$T/out"'
ok "…while the lane scope that IS ours is left as it is in the same run (nothing moved out, not stopped, its record dropped)" '! grep -q "AttachProcessesToUnit ssau $OA" "$LOG" && ! grep -qxF "systemctl --user stop $UA" "$LOG" && grep -q "$UA: left as it is" "$T/out" && [ ! -e "$ST/scope.$UA" ]'
rm -rf "$T/cg/$UM/lanes.slice"
# two session names that safe() folds to the same text get two units
fresh; printf 'a.b\na_b\n' > "$T/sessions"; pcg 400 "app.slice/tmux-spawn-x.scope"; pcg 410 "app.slice/tmux-spawn-x.scope"; run_ls attach
ok "sessions a.b and a_b: two different units (the hash is of the RAW name), one process each" '[ "$(grep -o "AttachProcessesToUnit ssau lane-a_b-[0-9a-f]\{8\}.scope / 1 4[01]0" "$LOG" | sort -u | wc -l)" -eq 2 ] && [ "$(grep -o "ssau lane-a_b-[0-9a-f]\{8\}.scope" "$LOG" | sort -u | wc -l)" -eq 2 ]'
rm -rf "$P/400" "$P/410"
# (3) discovery happens INSIDE the lock: the tmux and ps stubs noted the lock's state each time they were called
fresh; : > "$T/lockstate"; run_ls attach
ok "attach: every tmux and ps call found the lock HELD ($(wc -l < "$T/lockstate") calls)" '[ "$(wc -l < "$T/lockstate")" -ge 3 ] && ! grep -qv "^held$" "$T/lockstate"'
: > "$T/lockstate"; run_ls status
ok "(control: status takes no lock, and the same stubs say so)" '[ -s "$T/lockstate" ] && ! grep -qv "^free$" "$T/lockstate"'
fresh; rm -f "$T/strict"

echo "── host-io-check.sh ─────────────────────────────────────────────"
ok "passes bash -n" 'bash -n "$HC"'
C="$T/checks"; printf 'some avg10=1.00 avg60=2.00 avg300=1.00 total=1\nfull avg10=0.50 avg60=3.40 avg300=1.00 total=1\n' > "$T/psi"
run_hc() { DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=Familiar DREAMTEAM_IO_PROBE_DIR="$T/probe" DREAMTEAM_IO_PROBE_SECS=1 DREAMTEAM_PSI_IO="$T/psi" "$@" bash "$HC" > "$T/out" 2> "$T/err"; }
# the fsync threshold is lifted for this case: the probe is REAL, and on a busy test host its p99 is whatever the
# host is doing (the full suite failed here once for that reason); the thresholds have their own cases below
run_hc env DREAMTEAM_IO_FSYNC_WARN_MS=600000; rc=$?
ok "a calm disk: ok, exit 0, the line is published under the host's own name" '[ "$rc" -eq 0 ] && grep -q "^CHECK familiar-io ok · fsync p99 [0-9]* ms (max [0-9]*), read p99 [0-9]* ms, io pressure full avg60 3%, on " "$C/familiar-io.line"'
ok "the line is exactly three segments" '[ "$(grep -o " · " "$C/familiar-io.line" | wc -l)" -eq 2 ]'
run_hc env DREAMTEAM_IO_FSYNC_WARN_MS=0
ok "fsync p99 over its threshold: warn" 'grep -q "^CHECK familiar-io warn · " "$C/familiar-io.line"'
printf 'full avg10=0.50 avg60=49.00 avg300=1.00 total=1\n' > "$T/psi"; run_hc env
ok "pressure over 20 %: warn, and the number is in the line" 'grep -q "^CHECK familiar-io warn · .*full avg60 49%" "$C/familiar-io.line"'
printf 'garbage\n' > "$T/psi"; run_hc env
ok "unreadable pressure: fail, never ok" 'grep -q "^CHECK familiar-io fail · pressure unreadable" "$C/familiar-io.line"'
printf 'full avg10=0.50 avg60=1.00 avg300=1.00 total=1\n' > "$T/psi"
echo "a file, not a dir" > "$T/notdir"; DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=familiar DREAMTEAM_IO_PROBE_DIR="$T/notdir/x" DREAMTEAM_IO_PROBE_SECS=1 DREAMTEAM_PSI_IO="$T/psi" bash "$HC" > /dev/null 2>&1
ok "a probe that cannot run: fail with the reason" 'grep -q "^CHECK familiar-io fail · the probe could not run: io_probe: " "$C/familiar-io.line"'
run_hc env DREAMTEAM_IO_FSYNC_WARN_MS=abc
ok "a threshold that is not a number: fail" 'grep -q "^CHECK familiar-io fail · a warn threshold" "$C/familiar-io.line"'
bash "$HC" extra > /dev/null 2>&1; ok "an argument is exit 22" '[ "$?" -eq 22 ]'
out=$(python3 -I "$ROOT/scripts/lib/io_probe.py" "$T/probe" 1 1 2>&1)
ok "io_probe prints its numbers as one JSON object" 'printf "%s" "$out" | jq -e ".fsync_p99 > 0 and .read_p99 > 0 and .reads > 10 and .fsyncs > 2" > /dev/null'
python3 -I "$ROOT/scripts/lib/io_probe.py" "$T/probe" 0 > /dev/null 2>&1; ok "io_probe: zero seconds is exit 22" '[ "$?" -eq 22 ]'

echo "── units ────────────────────────────────────────────────────────"
ok "the probe's unit is at normal priority and outside the lanes slice" '! grep -qE "^(Nice|IOSchedulingClass|Slice)=" "$ROOT/systemd/dreamteam-host-io.service"'
ok "each timer has its service and a CHECKS.md row" 'for u in dreamteam-host-io dreamteam-lane-slice; do [ -f "$ROOT/systemd/$u.service" ] && [ -f "$ROOT/systemd/$u.timer" ] || exit 1; done; grep -q "dreamteam-host-io.timer" "$ROOT/docs/CHECKS.md" && grep -q "dreamteam-lane-slice.timer" "$ROOT/docs/CHECKS.md"'
# (PR A, #288, pinned here that no root helper shipped with it. PR B, #291, ships one. The boundary is kept as an
# ALLOWLIST (xreview #291 r2 finding 6): the host-side files are exactly these, so another helper, system unit or
# user-manager drop-in cannot arrive without this check turning red. A positive control proves the check sees one.)
# (30-projects-mount.conf, #450 (user manager after home-jp-Projects.mount), merged 2026-12-15 16:00 without a stamp and accepted by Sen
# after the fact: the allowlist matches what he accepted, so the twelfth entry is his ruling, not a loophole.)
HOSTFILES="scripts/host/io-shield scripts/host/io-shield-accept scripts/host/io-shield-install scripts/host/reap-fambuild-agents systemd/system/README.md systemd/system/dreamteam-io-shield.service systemd/system/dreamteam-io-shield.timer systemd/system/reap-fambuild-agents.service systemd/system/reap-fambuild-agents.timer systemd/system/sudoers.d/dreamteam-io-shield.in systemd/system/user@.service.d/20-delegate-io.conf systemd/system/user@.service.d/30-projects-mount.conf"
# The user units in systemd/ (linked into ~/.config/systemd/user), by name: a new one is added here in the change that ships it,
# so a unit of either kind cannot arrive unseen (Flow 20b10ab7). TIMED ones have a .service and a .timer.
TIMED="audit briefing claude-md-size config-pull friction-by-lane handoff-size host-io interface-issues lane-liveness lane-model lane-slice lanehost-repo-pull lead-watchdog mail-from model-default nightly nightly-guarded nightly-watch open-work plugin-cache scratch-ignore srv-wt-stale sync-conflicts tmp-usage transcripts-push unpushed-bundle unpushed-commits"
USERUNITS="$(for u in $TIMED; do echo "dreamteam-$u.service dreamteam-$u.timer"; done) dreamteam-dashboard.service dreamteam-gpu-callwatch.service dreamteam-lane-relaunch.service hearth-feed.service issues-queue.service issues-queue.timer quota-resume.service quota-resume.timer"
# settings only a SYSTEM unit has a use for: a listed user unit that gains one is no longer a user unit
SYSTEMONLY='^[[:space:]]*((User|Group|DynamicUser)[[:space:]]*=|(WantedBy|RequiredBy)[[:space:]]*=.*(multi-user|graphical|sysinit)[.]target)'
# every entry is a REGULAR FILE: the listing carries the type (f) beside the name, so a symlink, a FIFO or a socket at an
# allowed name is a different entry and the check is red (xreview #291 r3 finding 6)
boundary() {
  [ "$(cd "$1" && find scripts/host systemd -mindepth 1 ! -type d -printf '%y %p\n' 2>/dev/null | LC_ALL=C sort)" = \
    "$({ printf 'f %s\n' $HOSTFILES; printf 'f systemd/%s\n' $USERUNITS; } | LC_ALL=C sort)" ] || return 1
  # grep: 1 = read, none found; 0 = a system unit's setting; 2 = unread, which is red too
  local g=0; grep -qsE "$SYSTEMONLY" "$1"/systemd/*.service "$1"/systemd/*.timer || g=$?
  [ "$g" -eq 1 ]
}
ok "the host-side files (scripts/host, systemd/system) and the user units (systemd/) are exactly the ones listed here, each a regular file, nothing more, and no user unit has a system unit's setting" 'boundary "$ROOT"'
BR="$T/boundary"; mkdir -p "$BR"; cp -r "$ROOT/scripts" "$ROOT/systemd" "$BR/"
ok "…and the check is not vacuous: a planted user-manager drop-in in a copy turns it red" 'boundary "$BR" && { touch "$BR/systemd/system/user@.service.d/99-planted.conf"; ! boundary "$BR"; }'
rm -f "$BR/systemd/system/user@.service.d/99-planted.conf"
ok "…as does a planted root helper, and a planted system unit" 'boundary "$BR" && touch "$BR/scripts/host/other" && ! boundary "$BR" && rm "$BR/scripts/host/other" && touch "$BR/systemd/system/planted.service" && ! boundary "$BR" && rm "$BR/systemd/system/planted.service" && boundary "$BR"'
# Flow 20b10ab7 (dt#667 review): the walk began at systemd/system, so a system unit placed one level up stayed green
ok "…and a system unit planted in systemd/ itself, among the user units, turns it red" 'boundary "$BR" && printf "[Service]\nUser=root\nExecStart=/bin/true\n[Install]\nWantedBy=multi-user.target\n" > "$BR/systemd/planted.service" && ! boundary "$BR" && rm "$BR/systemd/planted.service" && boundary "$BR"'
ok "…as does a drop-in directory there" 'boundary "$BR" && mkdir "$BR/systemd/quota-resume.service.d" && touch "$BR/systemd/quota-resume.service.d/x.conf" && ! boundary "$BR" && rm -r "$BR/systemd/quota-resume.service.d" && boundary "$BR"'
for ln in "User=root" "Group=root" "  User = root" "DynamicUser=yes" "WantedBy=multi-user.target" "RequiredBy=default.target sysinit.target"; do
  ok "…and a listed user unit that becomes a system unit is red: $ln" 'boundary "$BR" && cp "$BR/systemd/quota-resume.service" "$BR/keep" && printf "%s\n" "$ln" >> "$BR/systemd/quota-resume.service" && ! boundary "$BR" && cp "$BR/keep" "$BR/systemd/quota-resume.service" && boundary "$BR"'
done
ok "…a comment that names User= is not a setting" 'boundary "$BR" && cp "$BR/systemd/quota-resume.service" "$BR/keep" && printf "# User=root would make it a system unit\n" >> "$BR/systemd/quota-resume.service" && boundary "$BR" && cp "$BR/keep" "$BR/systemd/quota-resume.service"'
ok "…and a SYMLINK in place of an allowed file is red at once (the type is checked, not only the name), green again with the file back" 'boundary "$BR" && mv "$BR/scripts/host/io-shield" "$BR/x" && ln -s "$BR/x" "$BR/scripts/host/io-shield" && ! boundary "$BR" && rm "$BR/scripts/host/io-shield" && ! boundary "$BR" && mv "$BR/x" "$BR/scripts/host/io-shield" && boundary "$BR"'
ok "…and a FIFO at an allowed name is red too" 'boundary "$BR" && rm "$BR/systemd/system/dreamteam-io-shield.timer" && mkfifo "$BR/systemd/system/dreamteam-io-shield.timer" && ! boundary "$BR"'
ok "the slice tool itself stays unprivileged: it never names the root helper or sudo" '! grep -qE "io-shield|sudo" "$ROOT/scripts/lane-slice.sh"'
ok "…and neither script calls sudo, writes under /etc or /sys, or sets a SYSTEM unit's property" '! grep -nE "(^|[^[:alnum:]_])sudo |> */etc/|> */sys/|systemctl set-property|systemctl +(start|enable|daemon-reload)" "$LS" "$HC" | grep -v "^[^:]*:[0-9]*:[[:space:]]*#"'
if command -v systemd-analyze > /dev/null 2>&1; then
  V="$T/v"; mkdir -p "$V"
  for f in "$ROOT"/systemd/dreamteam-host-io.* "$ROOT"/systemd/dreamteam-lane-slice.*; do sed -E 's|^ExecStart=.*|ExecStart=/bin/true|; s|^WorkingDirectory=.*||' "$f" > "$V/$(basename "$f")"; done
  if systemd-analyze --user verify "$V"/dreamteam-host-io.timer "$V"/dreamteam-lane-slice.timer > "$T/v.out" 2>&1; then pass "systemd-analyze accepts the four user unit files"
  else fail "unit files rejected: $(grep -v '^$' "$T/v.out" | head -3)"; fi
fi

echo "── the lane scope name, shared (scripts/lib/lane-unit.sh; Flow cfcc5233, Sen 2026-12-11 20:40) ─────"
UF() { ( . "$ROOT/scripts/lib/lane-unit.sh" && unit_for "$@" ); }
L80=$(printf 'a%.0s' $(seq 1 80)); L81="${L80}a"
ok "a plain name is the unit's name: lane-money.scope, lane-plan-62.scope, out-ubox0.scope" '[ "$(UF lane money)" = lane-money.scope ] && [ "$(UF lane plan-62)" = lane-plan-62.scope ] && [ "$(UF out ubox0)" = out-ubox0.scope ]'
ok "a folded name keeps the hash of its RAW name: a.b and a_b stay apart" '[ "$(UF lane a.b)" = "lane-a_b-$(h8 a.b).scope" ] && [ "$(UF lane a_b)" = "lane-a_b-$(h8 a_b).scope" ] && [ "$(UF lane a.b)" != "$(UF lane a_b)" ]'
ok "a capital, a leading dash or 81 characters is not plain: hashed; 80 plain characters still are" '[ "$(UF lane Money)" = "lane-Money-$(h8 Money).scope" ] && [ "$(UF lane -x)" = "lane--x-$(h8 -x).scope" ] && [ "$(UF lane "$L81")" = "lane-${L80}-$(h8 "$L81").scope" ] && [ "$(UF lane "$L80")" = "lane-$L80.scope" ]'
IOS='^lane-([a-z0-9-]+)\.scope$'     # plan.realm.watch iostall (e529ed7): the lane is group 1
ok "plan's iostall pattern reads the lane off a plain unit, and never off a folded one" '[[ "$(UF lane money)" =~ $IOS ]] && [ "${BASH_REMATCH[1]}" = money ] && ! [[ "$(UF lane a.b)" =~ $IOS ]] && ! [[ "$(UF lane a_b)" =~ $IOS ]] && ! [[ "$(UF lane Money)" =~ $IOS ]]'
ok "ONE definition and ONE creator: lane-slice.sh sources lib/lane-unit.sh; launch() names no unit and starts no lane scope, it calls lane-slice.sh name with the tmux session of the lane (session=, Flow deeae0d0)" '! grep -qE "^ *(unit_for|safe)\(\)" "$LS" "$ROOT/scripts/lib/lane-launch-lib.sh" && grep -q "lib/lane-unit.sh" "$LS" && ! grep -qE "unit_for|--unit=lane-\\\$|--unit=\\\$\{u" "$ROOT/scripts/lib/lane-launch-lib.sh" && grep -q "\"\$LANE_SLICE_SH\" name \"\$ts\"" "$ROOT/scripts/lib/lane-launch-lib.sh"'
ok "launch() finds lane-slice.sh beside its lib dir, and that file is there" '[ -f "$ROOT/scripts/lib/../lane-slice.sh" ] && grep -qF "\${BASH_SOURCE[0]%/*}/../lane-slice.sh" "$ROOT/scripts/lib/lane-launch-lib.sh"'
ok "NOTHING stops a scope or signals a process it did not start: no stop, disable, kill, signal or reset-failed in lane-slice.sh; its only timeout is the SessionStart time box (Sen 2026-12-11 23:51)" '! grep -vE "^[[:space:]]*#" "$LS" | grep -v "timeout --kill-after" | grep -qE "(uc|systemctl[^|]*) +(stop|disable)|[^-]\bkill\b|pkill|--signal|kill-mode|reset-failed"'
ok "…a scope is made with --collect and a bounded anchor (sleep 30), never sleep infinity" 'grep -q -- "--scope --collect --unit=" "$LS" && grep -q "Delegate=yes --description=\"\$tok\" sleep 30 " "$LS" && ! grep -vE "^[[:space:]]*#" "$LS" | grep -q "sleep infinity"'

echo "── lane-slice.sh name: the scope's NAME only, where lanes are not enabled (Flow cfcc5233) ─────"
TS="app.slice/tmux-spawn-4e870de0-7a17-4cbe-a7f1-d1e6bf15d86b.scope"
name_fixture() {
  fresh
  printf 'lead\nalpha\nbeta\ngamma\n' > "$T/sessions"
  for p in 100 101 110 900 300; do pcg $p "$TS"; done
  pcg 102 "app.slice/app-something.scope"                    # a lane's child somebody put in a unit of its own
  pcg 901 "app.slice/lead-spire.scope"                       # the lead's Claude, in its own lead scope
  pcg 301 "app.slice/dreamteam-proj.scope"
  mkdir -p "$P/200"; echo "0::/user.slice/user-1001.slice/user@1001.service/$TS" > "$P/200/cgroup"   # another user's tree
}
name_fixture; cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["lead"]}}'; run_ls name; rc=$?
ok "name where lanes ARE enabled: does nothing (attach does it), exit 0" '[ "$rc" -eq 0 ] && ! grep -qE "AttachProcessesToUnit|systemd-run|set-property" "$LOG" && grep -q "attach places and names them" "$T/out"'
name_fixture; cfg '{"lanes":{"enabled":false}}'; run_ls name; rc=$?
ok "name: exit 0" '[ "$rc" -eq 0 ]'
ok "name: alpha's processes in tmux's anonymous scope go to lane-alpha.scope in ONE call (100 101 110)" 'grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 3 100 101 110$" "$LOG"'
ok "name: the scope is made in app.slice (NO --slice), delegated" 'grep -q "systemd-run --user --quiet --scope --collect --unit=lane-alpha -p Delegate=yes" "$LOG" && ! grep -q -- "--slice" "$LOG"'
ok "name: a process in a unit of its own (102) is never moved" '! grep "AttachProcessesToUnit" "$LOG" | grep -q " 102\b"'
ok "name: a session holding a lead-*.scope is the lead's and is not named at all" '! grep -q "lane-lead" "$LOG" && grep -q "session lead: holds a lead scope" "$T/out"'
ok "name: a process in ANOTHER user's tmux scope is never moved (beta: nothing named)" '! grep -q "lane-beta" "$LOG"'
ok "name: gamma's pane process is named, its dreamteam-*.scope child stays" 'grep -q "AttachProcessesToUnit ssau lane-gamma.scope / 1 300$" "$LOG"'
ok "name: no property is set anywhere (no weights, no budget), no slice file written" '! grep -q "set-property" "$LOG" && [ ! -e "$U/lanes.slice" ]'
ok "name: each scope it makes is recorded as its own" '[ "$(cat "$ST/scope.lane-alpha.scope")" = "$INV0" ] && [ "$(cat "$ST/scope.lane-gamma.scope")" = "$INV0" ]'
name_fixture; cfg '{"lanes":{"enabled":false,"exclude":["alpha"]}}'; run_ls name
ok "name: a session in .lanes.exclude is not named" '! grep -q "lane-alpha" "$LOG" && grep -q "AttachProcessesToUnit ssau lane-gamma.scope" "$LOG"'
name_fixture; cfg '{"lanes":{"exclude":"alpha"}}'; run_ls name; rc=$?
ok "name: an exclude that is not a list is refused (exit 2), nothing moved" '[ "$rc" -eq 2 ] && ! grep -q "AttachProcessesToUnit" "$LOG"'
name_fixture; cfg '{}'; run_ls name; rc=$?
ok "name with no .lanes at all: names the lanes (it needs no config), exit 0" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau lane-alpha.scope" "$LOG"'
name_fixture; cfg '{}'; up lane-alpha.scope; run_ls name; rc=$?
ok "name: a lane-alpha.scope already up and NOT ours (someone else made it) is refused, never reused: exit 1, says so" '[ "$rc" -eq 1 ] && ! grep -q "AttachProcessesToUnit ssau lane-alpha.scope" "$LOG" && grep -q "could not name session alpha" "$T/err" && grep -q "AttachProcessesToUnit ssau lane-gamma.scope" "$LOG"'
name_fixture; cfg '{}'; printf '%s loaded active running x\n' "$UO" > "$T/lane-units"; echo 1 > "$T/tasks"; up "$UO"; own "$UO"; run_ls name
ok "name: a lane scope of ours whose session is gone, holding one task, is NOT stopped (nothing here stops a scope)" '! grep -q "stop $UO" "$LOG"'
rm -rf "$T/cg/$UM/app.slice/$UO"
rm -f "$T/tasks" "$T/lane-units"
name_fixture; cfg '{}'; up "$UA"; own "$UA"; mkdir -p "$T/cgof"; echo "/user.slice/user-1000.slice/user@1000.service/lanes.slice/$UA" > "$T/cgof/$UA"; run_ls name; rc=$?
ok "name: a lane scope of OURS that sits in lanes.slice (an earlier attach) is not reused in app.slice: refused, exit 1" '[ "$rc" -eq 1 ] && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && grep -q "$UA is ours but sits at" "$T/err"'
name_fixture; printf 'alpha\n' > "$T/sessions"; cfg '{}'; touch "$T/migrate2-110"; run_ls name; rc=$?; rm -f "$T/migrate2-110"
ok "name: a candidate moved to ANOTHER anonymous tmux scope while the scope starts is dropped (the cgroup is compared exactly)" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 2 100 101$" "$LOG" && grep -q "1 process(es) changed before the move" "$T/out"'
name_fixture; printf 'alpha\n' > "$T/sessions"; cfg '{}'; rm -f "$P/110/stat"; run_ls name; rc=$?
ok "name: a process whose start time cannot be read is not a candidate (two failed reads never compare equal)" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 2 100 101$" "$LOG"'
name_fixture; cfg '{}'; run_ls name alpha; rc=$?
ok "name <session>: names that one session only (alpha), exit 0" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 3 100 101 110$" "$LOG" && ! grep -q "lane-gamma" "$LOG"'
name_fixture; cfg '{}'; run_ls name nosuch; rc=$?
ok "name <session> with no such session: says so, exit 0, nothing moved" '[ "$rc" -eq 0 ] && grep -q "session nosuch: no such tmux session" "$T/out" && ! grep -qE "AttachProcessesToUnit|systemd-run" "$LOG"'
for order in "ex alpha gamma" "alpha ex gamma"; do
  name_fixture; printf '%s\n' $order > "$T/sessions"; cfg '{"lanes":{"exclude":["ex"]}}'; run_ls name
  ok "name, linked window ($order): a pane an EXCLUDED session also lists (100 and its tree) is never moved; alpha's own 110 is" 'grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 1 110$" "$LOG" && ! grep "AttachProcessesToUnit" "$LOG" | grep -qE " (100|101)( |$)" && grep -q "session alpha: 3 process(es) also listed under an excluded or lead session" "$T/out"'
done
for order in "ldr alpha" "alpha ldr"; do
  name_fixture; printf '%s\n' $order > "$T/sessions"; cfg '{}'; run_ls name
  ok "name, linked window ($order): a pane the LEAD's session also lists (110) is never moved" 'grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 2 100 101$" "$LOG" && ! grep -q "lane-ldr" "$LOG"'
done
name_fixture; printf 'alpha\n' > "$T/sessions"; cfg '{}'; touch "$T/migrate-110"; run_ls name; rc=$?; rm -f "$T/migrate-110"
ok "name: a candidate placed elsewhere while the scope starts (110) is dropped at the move; the rest go" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 2 100 101$" "$LOG" && grep -q "session alpha: 1 process(es) changed before the move" "$T/out"'
name_fixture; printf 'alpha\n' > "$T/sessions"; cfg '{}'; printf '110 (ba) sh) S 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 42\n' > "$P/110/stat"; touch "$T/reuse-110"; run_ls name; rc=$?; rm -f "$T/reuse-110" "$P/110/stat"
ok "name: a candidate whose pid was REUSED while the scope starts (start time 42 → 99) is dropped at the move" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 2 100 101$" "$LOG" && grep -q "1 process(es) changed before the move" "$T/out"'
name_fixture; printf 'alpha\n' > "$T/sessions"; cfg '{}'; printf '110 (ba) sh) S 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 42\n' > "$P/110/stat"; run_ls name; rm -f "$P/110/stat"
ok "name: an unchanged start time (a comm holding a close paren) keeps the candidate" 'grep -q "AttachProcessesToUnit ssau lane-alpha.scope / 3 100 101 110$" "$LOG"'
fresh; rm -f "$T/strict"; restore

echo "── attach: a scope in the wrong slice, linked windows, the recheck at the move (xreview #389 r2) ─────"
fresh; touch "$T/strict"; printf 'alpha\n' > "$T/sessions"; cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":[]}}'
up "$UA"; own "$UA"; mkdir -p "$T/cgof"; echo "/user.slice/user-1000.slice/user@1000.service/app.slice/$UA" > "$T/cgof/$UA"; run_ls attach; rc=$?
ok "attach: a lane scope of OURS that \`name\` made in app.slice is NOT reused as if in lanes.slice: refused, exit 1, nothing moved, said" '[ "$rc" -eq 1 ] && ! grep -q "AttachProcessesToUnit ssau $UA" "$LOG" && grep -q "$UA is ours but sits at .*app.slice/$UA., not in lanes.slice" "$T/err"'
for order in "ex alpha" "alpha ex"; do
  fresh; touch "$T/strict"; printf '%s\n' $order > "$T/sessions"; cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["ex"]}}'; run_ls attach
  ok "attach, linked window ($order): a pane an EXCLUDED session also lists (100 and its tree) is never moved INTO the lane; 110 is" 'grep -q "AttachProcessesToUnit ssau $UA / 1 110$" "$LOG" && ! grep "AttachProcessesToUnit ssau $UA" "$LOG" | grep -qE " (100|101|102)( |$)" && grep -q "session alpha: 3 process(es) also listed under an excluded session" "$T/out"'
  fresh; touch "$T/strict"; printf '%s\n' $order > "$T/sessions"; pcg 100 "lanes.slice/$UA"; pcg 101 "lanes.slice/$UA"; cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":["ex"]}}'; run_ls attach
  ok "attach, linked window ($order): those already INSIDE the slice are moved OUT by the excluded session's turn" 'grep -q "AttachProcessesToUnit ssau out-ex.scope / 2 100 101$" "$LOG" && ! grep "AttachProcessesToUnit ssau $UA" "$LOG" | grep -qE " (100|101)( |$)"'
done
fresh; touch "$T/strict"; printf 'alpha\n' > "$T/sessions"; cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":[]}}'; touch "$T/migrate-110"; run_ls attach; rc=$?; rm -f "$T/migrate-110"
ok "attach: a candidate placed elsewhere while the scope starts (110) is dropped at the move; the rest go" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau $UA / 3 100 101 102$" "$LOG" && grep -q "session alpha: 1 process(es) changed before the move" "$T/out"'
fresh; touch "$T/strict"; printf 'alpha\n' > "$T/sessions"; cfg '{"lanes":{"enabled":true,"lead":["boss"],"exclude":[]}}'; touch "$T/reuse-110"; run_ls attach; rc=$?; rm -f "$T/reuse-110"
ok "attach: a candidate whose pid was REUSED while the scope starts (110) is dropped at the move" '[ "$rc" -eq 0 ] && grep -q "AttachProcessesToUnit ssau $UA / 3 100 101 102$" "$LOG"'
fresh; rm -f "$T/strict"; restore

echo ""
echo "lane-slice: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
