#!/usr/bin/env bash
# tests/probe-quota-resume-socket.sh — by hand, NOT under tests/run.sh (Flow row 4fc22976): quota_resume.py started BY
# THE REAL USER MANAGER (systemd-run --user), reading and typing into a pane of a throwaway tmux server on a private
# socket. Moved verbatim out of tests/test-quota-resume.sh: run.sh's systemd-run shim now fails any --user call from a
# suite. Every call names the private socket, so no other server can be reached. Where there is no user manager it
# prints a SKIP line and exits 0.
#   bash tests/probe-quota-resume-socket.sh
# The harness below (private copy of the script, fixtures, helpers) is the suite's own, copied as it is.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'tmux -S "$T/lanes.sock" kill-server 2>/dev/null; rm -rf -- "$T"' EXIT
# The script runs from a private copy (QR), so "nothing was written beside the script" is measured where ONLY this suite
# could write. The repo's scripts/ holds the LIVE instance's state and log on a host that runs it (state defaults beside
# the script, and those files sync to every host), and the old way of telling them apart, `git diff --quiet -- scripts`,
# read the host's .git: on a host whose .git lags its Syncthing'd tree (audit 2026-11-29: .git still at 36da533
# of 11-18) every script committed since read as modified, and the case went red with nothing written.
mkdir -p "$T/qr/scripts/lib" && cp "$ROOT/scripts/quota_resume.py" "$T/qr/scripts/" && cp "$ROOT/scripts/lib/check-line.sh" "$ROOT/scripts/lib/pane_plain.py" "$T/qr/scripts/lib/" \
  || { echo "FAIL: cannot make the private copy of quota_resume.py"; exit 1; }
QR="$T/qr/scripts/quota_resume.py"
fail=0
t() { local name="$1"; shift; if "$@"; then echo "PASS: $name"; else echo "FAIL: $name"; fail=1; fi; }
WALL='● API Error: Server is temporarily limiting requests (not your usage limit) · No account can serve this request for claude-mythos-5-1: all 7 accounts are at their quota or rate limit.'
mk() {  # mk <name> <reset text> <box line> [extra line before the box]
  printf '%s\n' '● Working on it' '' "$WALL $2" '' ${4:+"$4"} '────────' "$3" '────────' > "$T/$1"
}
seat() {  # name status five week
  printf '{"name":"%s","disabled":false,"status":"%s","buckets":{"fiveHour":%s,"weeklyShared":{"utilization":%s,"remaining":%s}}}' \
    "$1" "$2" "$([ "$3" = null ] && echo null || echo "{\"utilization\":$3,\"remaining\":$(awk -v x="$3" 'BEGIN{print 1-x}')}")" "$4" "$(awk -v x="$4" 'BEGIN{print 1-x}')"
}
quota() { printf '{"aggregate":{"fiveHour":{"remaining":0.67}},%s"accounts":[%s]}' "$1" "$2" > "$T/q.json"; }
# The state the suite holds where this group stood: a quota with live seats (else the script holds and types nothing)
# and an empty process directory (no claude process to read).
quota '"live_seats":2,' "$(seat claude active 0.2 0.4)"
mkdir -p "$T/noclaude"
# THE SOCKET PATH, FOR REAL (where this host has a user manager): a throwaway tmux server on a private socket holds
# a pane showing a wall; quota_resume.py is started BY THE USER MANAGER (systemd-run --user, its environment, not
# this shell's) and must read that pane, then type into it. Every call names the private socket, so no other
# server can be reached; a dry run through the manager must first name that socket, or the real runs do not happen.
if systemd-run --user --wait --pipe --quiet --collect true 2>/dev/null && command -v tmux > /dev/null; then
  RS="$T/rstate"; RC="$T/rchecks"; mkdir -p "$RS" "$RC"; mk wallfx 'Quota resets in 5m.' '❯ '
  env -u TMUX tmux -S "$T/lanes.sock" new-session -d -s fx-sock -x 170 -y 30 "cat '$T/wallfx'; sleep 90" 2>/dev/null; sleep 0.8
  mgr() { systemd-run --user --wait --pipe --quiet --collect -E QUOTA_RESUME_TMUX_SOCKET="$1" -E QUOTA_RESUME_QUOTA_FILE="$T/q.json" -E QUOTA_RESUME_STATE_DIR="$RS" \
            -E DREAMTEAM_CHECKS_DIR="$RC" -E DREAMTEAM_CHECK_HOST=fxhost -E QUOTA_RESUME_PROC="$T/noclaude" /usr/bin/python3 -I "$QR" "${@:2}" 2>&1; }
  out=$(mgr "$T/lanes.sock" --dry-run)
  if grep -qx "dry-run: 1 panes read via $T/lanes.sock" <<<"$out"; then
    echo "PASS: REAL: started by the user manager, the script reads the one pane of the server on the private socket"
    t "REAL: …and sees that pane's wall" grep -q '^match %' <<<"$out"
    out=$(mgr "$T/none.sock" --dry-run)
    t "REAL control: another socket path reaches no server (0 panes), so the socket is what decides" grep -qx "dry-run: 0 panes read via $T/none.sock (no server on that socket)" <<<"$out"
    mgr "$T/lanes.sock" > /dev/null
    t "REAL: first run through the manager: the line names the tmux SESSION on that socket, waiting" grep -q 'warn · 1 panes read, 1 walled: fx-sock (waits' "$RC/quota-resume-fxhost.line"
    python3 -I -c 'import json, sys, time, glob
for f in glob.glob(sys.argv[1] + "/quota_resume_state.*.json"):
    d = json.load(open(f)); [v.__setitem__("first", time.time() - 7200) for v in d.values() if isinstance(v, dict)]; json.dump(d, open(f, "w"))' "$RS"
    mgr "$T/lanes.sock" > /dev/null; sleep 0.5
    t "REAL: reset passed: the run started by the user manager TYPES into that pane (the text is on its screen)" bash -c 'tmux -S "$1" capture-pane -p -t fx-sock | grep -q "continue (jp-ab auto-resume after quota reset) \[[0-9:]*\]" && grep -q "fx-sock (resumed)" "$2"' _ "$T/lanes.sock" "$RC/quota-resume-fxhost.line"
  else
    echo "FAIL: REAL: the user manager's run did not read the private socket's pane: $out"; fail=1
  fi
  tmux -S "$T/lanes.sock" kill-server 2>/dev/null
else
  echo "SKIP: REAL socket-path cases: no user manager reachable here (systemd-run --user failed)"
fi

exit $fail
