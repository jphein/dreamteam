#!/usr/bin/env bash
# dreamteam-align.sh — keep a host's own ~/Projects/dreamteam at origin's head when nothing else updates it (Flow row
# 50d389fc, Sen 2026-12-15 03:18). serialhub's ~/Projects Syncthing folder is paused, so its dreamteam checkout sat 5
# commits behind and lacked scripts/heavy-run.sh until it was aligned by hand at 03:17; gpu0's and gpu1's were 324
# behind (aligned 05:35). It runs on the three lane hosts, serialhub, gpu0 and gpu1 (Sen 05:34), whose ~/Projects
# folders are paused; nothing in it names a host (the check name carries it through check_name).
#
#   dreamteam-align.sh              one tick (the user timer runs it every 15 min)
#   dreamteam-align.sh --stop-post  the unit's ExecStopPost: publishes fail when the unit did not end in success
#
# One tick, and the only change it ever makes:
#   1. Take the host's heavy-job lock (scripts/heavy-run.sh --wait 0). Held (a suite, a mutant run): this tick is
#      skipped, nothing is read or changed, and the consecutive skips are counted in the line. A tree never moves
#      under a running suite. The wrapper missing or failing otherwise: nothing changes, the line is fail.
#   2. Under the lock: the checked-out branch and its own upstream (branch.<b>.remote/.merge; never an assumed origin
#      or main); a detached HEAD or no upstream changes nothing.
#   3. `git fetch` of that upstream ref (no prompt, bounded in time). A failed fetch changes nothing.
#   4. Only if `git status --porcelain` is EMPTY (untracked files count) and the branch is 0 commits ahead of its
#      upstream (a pure fast-forward): ~/.claude/scripts/align-synced-tree.sh --require-clean (claude-config #260).
#      Our check is an early exit only: the lock keeps out heavy jobs, not a lane's ordinary writes, so the check
#      that counts is the align script's own, at its own check point (any local work refuses, exit 4, before any
#      backup or write), and a write that lands while it runs is never overwritten and makes it exit 5 (xreview #415
#      r1.1). An installed align script without --require-clean is never called (fail). Dirty or ahead: nothing.
#   Anything else changes nothing and is said in the one line; nothing is ever forced.
#   Each tick first publishes a provisional fail ("tick started HH:MM, not finished"), which its end overwrites: a
#   tick killed outright (SIGKILL after the unit's stop timeout: no trap runs) never leaves an older ok standing. The
#   unit's ExecStopPost (--stop-post) then names how it ended (xreview #415 r1.2).
#
# Line (docs/CHECKS.md), CHECK dreamteam-align[-<host>], with a JSON sidecar (CHECK_LINE_JSON) whose fields a reader
# can take without parsing the fact (items: state, branch, head, behind, ahead, skips):
#   ok    aligned <old>..<new> (N commits) | current at <sha> | skipped: heavy job running (K in a row)
#   warn  dirty (N entries) | ahead N | detached | no upstream | fetch failed | align refused (4) | align left paths (5)
#         | skipped K in a row (>= DREAMTEAM_ALIGN_SKIP_WARN, default 8: 2 h)
#   fail  align: the branch moved under it (6) | align exit <other> | the align without --require-clean | the
#         heavy-job wrapper missing or failed | not a git checkout | a tick not finished | stopped by a signal | the
#         unit not ended in success | the state items not written (published with none)    (unknown is never ok)
# Environment (tests): DREAMTEAM_ALIGN_REPO (default: this checkout), DREAMTEAM_ALIGN_SCRIPT (default
# ~/.claude/scripts/align-synced-tree.sh), DREAMTEAM_ALIGN_HEAVY (default scripts/heavy-run.sh beside this one),
# DREAMTEAM_ALIGN_SKIP_WARN, DREAMTEAM_ALIGN_FETCH_S (default 120).
# State: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/dreamteam-align/skips (the consecutive-skip count: every outcome
# that is not a skip sets it to 0, a missing wrapper and a signal included), items.tsv (the sidecar's rows; written to
# a temp file and renamed: one that can't be written publishes fail with no items, never older ones).
# Exit (xreview #415 r1.3; systemd sees a failure): 0 ok or warn published (a skip included) · 2 fail published ·
# 1 nothing published · 22 bad arguments · 143 stopped by a signal. Never 75: the wrapper's own "not acquired" is a
# skip, read by the outer run. --stop-post: 0, or 1 when its line could not be published.
#
# The tree this runs from is the tree it may align. Every file is replaced by rename (align-synced-tree.sh), so a
# running bash keeps reading the old file; and the whole script is one function, parsed before anything runs.
set -uo pipefail

main() {
  local ROOT REPO ALIGN HEAVY SKIPW FETCH_S STATE CHECK OWNER rc n
  ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
  # shellcheck disable=SC1091
  . "$ROOT/scripts/lib/check-line.sh"
  REPO="${DREAMTEAM_ALIGN_REPO:-$ROOT}"
  ALIGN="${DREAMTEAM_ALIGN_SCRIPT:-$HOME/.claude/scripts/align-synced-tree.sh}"
  HEAVY="${DREAMTEAM_ALIGN_HEAVY:-$ROOT/scripts/heavy-run.sh}"
  SKIPW="${DREAMTEAM_ALIGN_SKIP_WARN:-8}"; [[ "$SKIPW" =~ ^[0-9]{1,4}$ ]] || SKIPW=8
  FETCH_S="${DREAMTEAM_ALIGN_FETCH_S:-120}"; [[ "$FETCH_S" =~ ^[0-9]{1,4}$ ]] || FETCH_S=120
  STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/dreamteam-align"
  CHECK=$(check_name dreamteam-align)
  OWNER="every 15 min; a dirty or ahead tree is its lane's, owner Sen"
  export CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$STATE/items.tsv"
  if ! mkdir -p -- "$STATE" 2>/dev/null; then
    CHECK_LINE_ITEMS='' check_line "$CHECK" fail "no state dir ${STATE/#$HOME/\~}" "$OWNER" && return 2; return 1
  fi
  # a run that is stopped (the unit's timeout, a shutdown) publishes fail: an earlier ok line must not stand for it
  trap 'noskip; say fail stopped - - - - "stopped before it finished (timeout or signal); check the tree by hand" > /dev/null; exit 143' TERM INT HUP

  case "${1:-}" in
    --locked) [ "$#" -eq 1 ] || { echo "usage: dreamteam-align.sh [--stop-post]" >&2; return 22; }; noskip; locked; return $? ;;
    --stop-post) [ "$#" -eq 1 ] || { echo "usage: dreamteam-align.sh [--stop-post]" >&2; return 22; }; stoppost; return $? ;;
    "") [ "$#" -eq 0 ] || { echo "usage: dreamteam-align.sh [--stop-post]" >&2; return 22; } ;;
    *) echo "usage: dreamteam-align.sh [--stop-post]" >&2; return 22 ;;
  esac

  # provisional: overwritten by this tick's own line; it stands only if the tick never ends (killed outright)
  say fail running - - - - "tick started $(date +%H:%M), not finished (killed before its end?)" > /dev/null
  if [ ! -f "$HEAVY" ]; then
    noskip
    say fail no-wrapper - - - - "nothing changed: the heavy-job wrapper ${HEAVY/#$HOME/\~} is missing, and this never runs unguarded"
    return $?
  fi
  bash "$HEAVY" --wait 0 --who dreamteam-align -- bash "${BASH_SOURCE[0]}" --locked 2> "$STATE/heavy.err"; rc=$?
  if [ "$rc" -eq 75 ]; then
    n=$(cat -- "$STATE/skips" 2>/dev/null); [[ "$n" =~ ^[0-9]{1,6}$ ]] || n=0; n=$((n + 1))
    printf '%s\n' "$n" > "$STATE/skips"
    if [ "$n" -ge "$SKIPW" ] && [ "$SKIPW" -gt 0 ]; then
      say warn skipped - - - - "nothing changed: skipped $n ticks in a row, a heavy job held the lock each time ($(heldby))"
    else
      say ok skipped - - - - "skipped: heavy job running ($n in a row; $(heldby))"
    fi
    return $?
  fi
  noskip
  # 0: the locked run published ok or warn; 2: it published its own fail (that line stands)
  [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] && return "$rc"
  # anything else is a line not published, or the wrapper's own failure (22: a bad lock path): say so, never leave
  # an older ok standing
  say fail wrapper-failed - - - - "nothing changed or unknown: the locked run or the heavy-job wrapper exited $rc ($(head -c 160 -- "$STATE/heavy.err" 2>/dev/null | tr -c '[:print:]' ' '))"
}

heldby() { grep -o 'who=[^ ]*' -- "$STATE/heavy.err" 2>/dev/null | head -n 1 || echo "holder not named"; }
noskip() { printf '0\n' > "$STATE/skips" 2>/dev/null; }

# the unit's ExecStopPost (systemd runs it after every end, a SIGKILL after the stop timeout included): a unit that
# did not end in success gets a fail line naming how it ended, unless its tick published its own fail (exit 2)
stoppost() {
  local res=${SERVICE_RESULT:-} code=${EXIT_CODE:-} status=${EXIT_STATUS:-}
  [ "$res" = success ] && return 0
  [ "$res" = exit-code ] && [ "$code" = exited ] && [ "$status" = 2 ] && return 0
  noskip
  say fail stopped - - - - "the unit ended ${res:-unknown} (${code:-?} ${status:-?}) before its tick published; check the tree by hand" > /dev/null
  [ $? -eq 1 ] && return 1
  return 0
}

# say <status> <state> <branch> <head> <behind> <ahead> <fact>: the sidecar's rows (the skips count read from its
# file), then the one line. Returns 0 ok or warn published, 2 fail published, 1 nothing published. Rows that can't be
# written (xreview #415 r1.5) make the line fail with no items in its sidecar (CHECK_LINE_ITEMS unset gives items [],
# and the sidecar stays current: its `line` is this line), never a new status beside older rows
say() {
  local st=$1 n; shift
  n=$(cat -- "$STATE/skips" 2>/dev/null); [[ "$n" =~ ^[0-9]{1,6}$ ]] || n=0
  if { printf 'state\t%s\nbranch\t%s\nhead\t%s\nbehind\t%s\nahead\t%s\nskips\t%s\n' "$1" "$2" "$3" "$4" "$5" "$n" \
         > "$STATE/items.tmp" && mv -f -T -- "$STATE/items.tmp" "$STATE/items.tsv"; } 2>/dev/null; then
    CHECK_LINE_ITEMS="$STATE/items.tsv" check_line "$CHECK" "$st" "$6" "$OWNER" || return 1
  else
    rm -f -- "$STATE/items.tmp" 2>/dev/null
    st=fail
    CHECK_LINE_ITEMS='' check_line "$CHECK" fail "$6; and its state items could not be written, so the sidecar has none" "$OWNER" \
      || return 1
  fi
  [ "$st" = fail ] && return 2
  return 0
}

locked() {
  local br head_ref remote merge up old behind ahead dirty out arc
  cd -- "$REPO" 2>/dev/null && [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = true ] \
    || { say fail not-a-checkout "-" "-" "-" "-" "nothing changed: ${REPO/#$HOME/\~} is not a git checkout"; return $?; }
  head_ref=$(git symbolic-ref --quiet HEAD) || {
    say warn detached "-" "$(git rev-parse --short HEAD 2>/dev/null)" "-" "-" "nothing changed: HEAD is detached"; return $?; }
  case "$head_ref" in refs/heads/*) br=${head_ref#refs/heads/} ;; *) say warn detached "-" "-" "-" "-" "nothing changed: HEAD is $head_ref"; return $? ;; esac
  remote=$(git config --get "branch.$br.remote") && merge=$(git config --get "branch.$br.merge") && [ "$remote" != . ] \
    || { say warn no-upstream "$br" "$(git rev-parse --short HEAD)" "-" "-" "nothing changed: $br has no upstream"; return $?; }
  up=$(git rev-parse --symbolic-full-name "$br@{u}" 2>/dev/null) \
    || { say warn no-upstream "$br" "$(git rev-parse --short HEAD)" "-" "-" "nothing changed: $br@{u} does not resolve"; return $?; }
  if ! GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false SSH_ASKPASS=/bin/false GIT_SSH_COMMAND='ssh -o BatchMode=yes' \
       timeout -k 5 "$FETCH_S" git fetch --quiet --no-write-fetch-head "$remote" "+$merge:$up" < /dev/null 2> "$STATE/fetch.err"; then
    say warn fetch-failed "$br" "$(git rev-parse --short HEAD)" "-" "-" \
      "nothing changed: fetch of $remote $merge failed ($(head -c 120 -- "$STATE/fetch.err" | tr -c '[:print:]' ' '))"
    return $?
  fi
  old=$(git rev-parse HEAD); git rev-parse --verify -q "$up^{commit}" > /dev/null \
    || { say warn no-upstream "$br" "${old:0:7}" "-" "-" "nothing changed: $up does not resolve after the fetch"; return $?; }
  behind=$(git rev-list --count "HEAD..$up") && ahead=$(git rev-list --count "$up..HEAD") \
    || { say fail error "$br" "${old:0:7}" "-" "-" "nothing changed: could not count against $up"; return $?; }
  # clean means EMPTY porcelain, untracked files included; the align script would back up and proceed: not here
  dirty=$(git status --porcelain=v1 --untracked-files=normal 2>/dev/null; echo "rc=$?")
  if [ "${dirty##*rc=}" != 0 ]; then
    say fail error "$br" "${old:0:7}" "$behind" "$ahead" "nothing changed: git status failed"; return $?
  fi
  dirty=${dirty%rc=*}
  if [ -n "$dirty" ]; then
    say warn dirty "$br" "${old:0:7}" "$behind" "$ahead" \
      "nothing changed: $(printf '%s' "$dirty" | grep -c '') entries in git status, $behind behind, $ahead ahead"
    return $?
  fi
  if [ "$ahead" != 0 ]; then
    say warn ahead "$br" "${old:0:7}" "$behind" "$ahead" "nothing changed: $ahead commits of its own (not a fast-forward), $behind behind"
    return $?
  fi
  if [ "$behind" = 0 ]; then say ok current "$br" "${old:0:7}" 0 0 "current: $br at ${old:0:7}"; return $?; fi
  # the align's own clean check is the one that counts (ours above is an early exit): never call one without it
  grep -q -e '--require-clean' -- "$ALIGN" 2>/dev/null || {
    say fail old-align "$br" "${old:0:7}" "$behind" 0 "nothing changed: ${ALIGN/#$HOME/\~} is missing or has no --require-clean (claude-config #260)"
    return $?; }
  out=$(bash "$ALIGN" --require-clean "$REPO" "$br" 2>&1); arc=$?
  out=$(printf '%s' "$out" | tail -n 1 | head -c 160 | tr -c '[:print:]' ' ')
  case "$arc" in
    0) say ok aligned "$br" "$(git rev-parse --short HEAD)" 0 0 "aligned $br ${old:0:7}..$(git rev-parse --short HEAD) ($behind commits)" ;;
    3) say ok current "$br" "$(git rev-parse --short HEAD)" 0 0 "current: the align found nothing to do ($out)" ;;
    4) say warn refused "$br" "${old:0:7}" "$behind" 0 "nothing changed: align refused ($out)" ;;
    5) say warn partial "$br" "$(git rev-parse --short HEAD)" - - "aligned, but the tree was written during it (kept, nothing overwritten): $out" ;;
    6) say fail moved "$br" "$(git rev-parse --short HEAD)" - - "the branch moved under the align; check by hand: $out" ;;
    *) say fail error "$br" "$(git rev-parse --short HEAD)" - - "align exit $arc: $out" ;;
  esac
}

main "$@"; exit $?
