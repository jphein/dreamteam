#!/usr/bin/env bash
# dreamteam — tmux session targets are EXACT. Measured on tmux 3.6 (and the 3.4 note in scripts/poke.sh): for
# list-panes, `-t =name` with NO colon is read as a window target, and when no session is called exactly `name` it
# answers for the one session whose name STARTS with it (rc 0). `-t =name:` (the colon form) is exact, as are
# has-session, list-windows and set-environment with `=name`. An existing session of exactly that name wins.
#
# What this pins, against a REAL tmux on a private -L socket (never the user's server):
#   • lead-watchdog.sh panes_of: the lead session gone and a session whose name extends it alive → none of that
#     session's panes are the lead's
#   • lane-slice.sh session_pids: a lane that ended between list-sessions and the pane query → none of another
#     lane's processes are taken for it
#   • overnight-guarded.sh: the runner's session gone and a session whose name extends it alive → the night is
#     FAIL (runner gone), not ok
#   • every list-panes in scripts/ and hooks/ that targets a session by `=name` carries the colon
# The two one-line functions are run AS SHIPPED: their definition line is read out of the script, with tm pointed at
# the private socket (and tree as a plain echo for session_pids).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LW="$ROOT/scripts/lead-watchdog.sh"; LS="$ROOT/scripts/lane-slice.sh"; OG="$ROOT/scripts/overnight-guarded.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
if ! command -v tmux >/dev/null 2>&1; then
  echo "SKIP: no tmux on this host: nothing here ran"; echo "tmux-exact-target: 0 passed, 0 failed"; exit 0
fi
T="$(mktemp -d)"; SOCK="dt-exact-$$"
trap 'tmux -L "$SOCK" kill-server 2>/dev/null; rm -rf "$T"' EXIT
t() { tmux -L "$SOCK" -f /dev/null "$@"; }
tm() { t "$@"; }

t new-session -d -s leader -x 80 -y 20 'sleep 600' && t split-window -d -t =leader: 'sleep 600'
t new-session -d -s alphabet -x 80 -y 20 'sleep 600'
t new-session -d -s nightly-t2 -x 80 -y 20 'sleep 600'

echo "── the hazard, measured on this tmux ($(tmux -V)) ─────────────────"
got=$(t list-panes -s -t =lead -F '#{session_name}' 2>/dev/null | sort -u | tr '\n' ' ')
if [ "$got" = "leader " ]; then
  pass "control: list-panes -s -t =lead (no colon), no session lead → tmux answers for leader (the hazard is real here)"
else
  echo "NOTE: this tmux did not answer for leader ('$got'): the cases below cannot tell the forms apart on this host"
fi
got=$(t list-panes -s -t =lead: -F '#{session_name}' 2>/dev/null | tr '\n' ' ')
[ -z "$got" ] && pass "control: list-panes -s -t =lead: (the colon form) answers nothing for a missing session" || fail "colon form answered '$got'"

# def <file> <name>: the shipped one-line definition of <name>, exactly one line
def() { local d; d=$(grep -E "^$2\(\) *\{.*\}$" "$1"); [ "$(printf '%s\n' "$d" | grep -c .)" = 1 ] && printf '%s\n' "$d"; }

echo "── lead-watchdog.sh panes_of ──────────────────────────────────────"
if D=$(def "$LW" panes_of); then
  # shellcheck source=/dev/null
  source <(printf '%s\n' "$D")
  SESSION=lead; got=$(panes_of | tr '\n' ' ')
  [ -z "$got" ] && pass "panes_of: the lead session gone, leader alive → no pane at all (none of leader's)" || fail "panes_of took another session's panes for the lead: '$got'"
  SESSION=leader; got=$(panes_of | tr '\n' ' ')
  [ "$got" = "leader:0.0 leader:0.1 " ] && pass "panes_of: an existing session → all its panes (control)" || fail "panes_of control: '$got'"
else
  fail "lead-watchdog.sh: no single one-line panes_of() definition to run"
fi

echo "── lane-slice.sh session_pids ─────────────────────────────────────"
if D=$(def "$LS" session_pids); then
  tree() { printf '%s\n' "$@"; }
  # shellcheck source=/dev/null
  source <(printf '%s\n' "$D")
  got=$(session_pids alpha | tr '\n' ' ')
  [ -z "${got// /}" ] && pass "session_pids: lane alpha gone after listing, alphabet alive → no process (none of alphabet's)" || fail "session_pids took another lane's processes: '$got'"
  want=$(t list-panes -s -t =alphabet: -F '#{pane_pid}' | tr '\n' ' ')
  got=$(session_pids alphabet | tr '\n' ' ')
  [ -n "${want// /}" ] && [ "$got" = "$want" ] && pass "session_pids: an existing lane → its pane processes (control)" || fail "session_pids control: got '$got' want '$want'"
else
  fail "lane-slice.sh: no single one-line session_pids() definition to run"
fi

echo "── overnight-guarded.sh: the runner's pane ────────────────────────"
mkdir -p "$T/bin" "$T/state" "$T/checks"
# the script asks `<probe> -L <night socket> list-panes …`: the probe runs the REAL tmux on this test's socket
cat > "$T/bin/tmux-probe" <<S
#!/bin/bash
echo "probe \$*" >> "$T/probe.txt"
shift 2; exec tmux -L "$SOCK" "\$@"
S
chmod +x "$T/bin/tmux-probe"
printf '%s\n' '{"overnight":{"five_hour_min":0.70,"seven_day_min":0.30,"continue_five_hour_min":0.40,"max_repos":3,"max_issues_per_repo":5,"stop_at":"06:30","production_repos":[],"merge_repos":[],"never_sweep":[]}}' > "$T/config.json"
night() {   # night <run id>: a night started 10 min ago, one repo running, its cap 3 h away; prints the check line
  rm -rf "$T/state" "$T/checks"; mkdir -p "$T/state/overnight-runs/$1" "$T/checks"
  jq -n --arg at "$(date -Iseconds -d '-10 minutes')" --arg rid "$1" \
    '{at:$at, decision:"started", reason:"guard passed", issues:1, repos:["a/x"], run_id:$rid, runs:[{repo:"a/x",status:"started"}]}' > "$T/state/overnight-guard.json"
  jq -n --argjson dl "$(( $(date +%s) + 3*3600 ))" '{deadline_epoch:$dl, repos:[{repo:"a/x"}]}' > "$T/state/overnight-runs/$1/plan.json"
  DREAMTEAM_TEST=1 DREAMTEAM_STATE="$T/state" DREAMTEAM_CONFIG="$T/config.json" CLAUDE_PLUGIN_ROOT="$ROOT" \
    DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=testhost DREAMTEAM_TMUX_PROBE="$T/bin/tmux-probe" \
    bash "$OG" --check-line > /dev/null 2>&1
  cat "$T/checks/nightly-guarded-testhost.line" 2>/dev/null
}
line=$(night nightly-t)
[[ "$line" == "CHECK nightly-guarded-testhost fail · "*"runner gone before its "* ]] && pass "runner session nightly-t gone, nightly-t2 alive → FAIL, runner gone (not nightly-t2's live pane)" || fail "runner gone read as '$line'"
line=$(night nightly-t2)
[[ "$line" == "CHECK nightly-guarded-testhost ok · "*"running until "* ]] && pass "runner session alive → ok, running (control)" || fail "alive runner read as '$line'"
grep -qF -- "list-panes -t =nightly-t2: -F #{pane_dead}" "$T/probe.txt" && pass "the probe asks for exactly the run's session (=<rid>:)" || fail "probe argv: $(cat "$T/probe.txt" 2>/dev/null)"

echo "── every session-targeted list-panes is exact ─────────────────────"
# A list-panes whose -t is "=\$VAR" with nothing after the variable. Listed exceptions carry their reason.
#  lane-registry.sh alive(): has-session -t "=\$1" runs first and an existing exact name wins (measured above);
#  left as it is while another change to that function is open.
ALLOW='^scripts/lane-registry\.sh:  pids=\$\(tm list-panes -s -t "=\$1" '
off=$(cd "$ROOT" && grep -nE 'list-panes[^|;]* -t "=\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"' scripts/*.sh scripts/lib/*.sh hooks/*.sh 2>/dev/null \
      | sed -E 's/^([^:]+):[0-9]+:/\1:/' | grep -vE "$ALLOW")
[ -z "$off" ] && pass "no list-panes targets a session as =name without the colon" || fail "list-panes with -t =name and no colon (a prefix match): $(printf '%s\n' "$off" | cut -c1-120 | tr '\n' '|')"

echo ""
echo "tmux-exact-target: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
