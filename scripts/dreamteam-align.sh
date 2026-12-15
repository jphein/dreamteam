#!/usr/bin/env bash
# dreamteam-align.sh — keep a host's own ~/Projects/dreamteam at origin's head when nothing else updates it (Flow row
# 50d389fc, Sen 2026-12-15 03:18). serialhub's ~/Projects Syncthing folder is paused, so its dreamteam checkout sat 5
# commits behind and lacked scripts/heavy-run.sh until it was aligned by hand at 03:17.
#
#   dreamteam-align.sh            one tick (the user timer runs it every 15 min)
#
# One tick, and the only change it ever makes:
#   1. Take the host's heavy-job lock (scripts/heavy-run.sh --wait 0). Held (a suite, a mutant run): this tick is
#      skipped, nothing is read or changed, and the consecutive skips are counted in the line. A tree never moves
#      under a running suite. The wrapper missing or failing otherwise: nothing changes, the line is fail.
#   2. Under the lock: the checked-out branch and its own upstream (branch.<b>.remote/.merge; never an assumed origin
#      or main); a detached HEAD or no upstream changes nothing.
#   3. `git fetch` of that upstream ref (no prompt, bounded in time). A failed fetch changes nothing.
#   4. Only if `git status --porcelain` is EMPTY (untracked files count) and the branch is 0 commits ahead of its
#      upstream (a pure fast-forward): ~/.claude/scripts/align-synced-tree.sh. That script also proceeds on a dirty
#      tree after taking backups, so the clean check is ours and comes first. Dirty or ahead: nothing changes.
#   Anything else changes nothing and is said in the one line; nothing is ever forced.
#
# Line (docs/CHECKS.md), CHECK dreamteam-align[-<host>], with a JSON sidecar (CHECK_LINE_JSON) whose fields a reader
# can take without parsing the fact (items: state, branch, head, behind, ahead, skips):
#   ok    aligned <old>..<new> (N commits) | current at <sha> | skipped: heavy job running (K in a row)
#   warn  dirty (N entries) | ahead N | detached | no upstream | fetch failed | align refused (4) | align left paths (5)
#         | skipped K in a row (>= DREAMTEAM_ALIGN_SKIP_WARN, default 8: 2 h)
#   fail  align: the branch moved under it (6) | align exit <other> | the heavy-job wrapper missing or failed | not a
#         git checkout                                                                         (unknown is never ok)
# Environment (tests): DREAMTEAM_ALIGN_REPO (default: this checkout), DREAMTEAM_ALIGN_SCRIPT (default
# ~/.claude/scripts/align-synced-tree.sh), DREAMTEAM_ALIGN_HEAVY (default scripts/heavy-run.sh beside this one),
# DREAMTEAM_ALIGN_SKIP_WARN, DREAMTEAM_ALIGN_FETCH_S (default 120).
# State: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/dreamteam-align/skips (the consecutive-skip count).
# Exit: 0 line published (any status) · 1 line not published · 22 bad arguments. Never 75: the wrapper's own
# "not acquired" is a skip, read by the outer run.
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
  mkdir -p -- "$STATE" 2>/dev/null || { check_line "$CHECK" fail "no state dir ${STATE/#$HOME/\~}" "$OWNER"; return 1; }
  # a run that is stopped (the unit's timeout, a shutdown) publishes fail: an earlier ok line must not stand for it
  trap 'say fail stopped - - - - "stopped before it finished (timeout or signal); check the tree by hand" > /dev/null; exit 143' TERM INT HUP

  case "${1:-}" in
    --locked) [ "$#" -eq 1 ] || { echo "usage: dreamteam-align.sh" >&2; return 22; }; locked; return $? ;;
    "") [ "$#" -eq 0 ] || { echo "usage: dreamteam-align.sh" >&2; return 22; } ;;
    *) echo "usage: dreamteam-align.sh" >&2; return 22 ;;
  esac

  if [ ! -f "$HEAVY" ]; then
    say fail no-wrapper - - - - "nothing changed: the heavy-job wrapper ${HEAVY/#$HOME/\~} is missing, and this never runs unguarded"
    return $?
  fi
  bash "$HEAVY" --wait 0 --who dreamteam-align -- bash "${BASH_SOURCE[0]}" --locked 2> "$STATE/heavy.err"; rc=$?
  if [ "$rc" -eq 75 ]; then
    n=$(cat -- "$STATE/skips" 2>/dev/null); [[ "$n" =~ ^[0-9]{1,6}$ ]] || n=0; n=$((n + 1))
    printf '%s\n' "$n" > "$STATE/skips"
    if [ "$n" -ge "$SKIPW" ] && [ "$SKIPW" -gt 0 ]; then
      say warn skipped - - - - "nothing changed: skipped $n ticks in a row, a heavy job held the lock each time ($(heldby))" "$n"
    else
      say ok skipped - - - - "skipped: heavy job running ($n in a row; $(heldby))" "$n"
    fi
    return $?
  fi
  printf '0\n' > "$STATE/skips"
  [ "$rc" -eq 0 ] && return 0
  # the locked run publishes its own line; a status other than 0 is a line not published, or the wrapper's own
  # failure (22: a bad lock path): say so, never leave an older ok standing
  say fail wrapper-failed - - - - "nothing changed or unknown: the locked run or the heavy-job wrapper exited $rc ($(head -c 160 -- "$STATE/heavy.err" 2>/dev/null | tr -c '[:print:]' ' '))"
}

heldby() { grep -o 'who=[^ ]*' -- "$STATE/heavy.err" 2>/dev/null | head -n 1 || echo "holder not named"; }

# say <status> <state> <branch> <head> <behind> <ahead> <fact> [skips]: the one line, and its sidecar row
say() {
  local st=$1; shift
  printf 'state\t%s\nbranch\t%s\nhead\t%s\nbehind\t%s\nahead\t%s\nskips\t%s\n' "$1" "$2" "$3" "$4" "$5" "${7:-0}" \
    > "$CHECK_LINE_ITEMS" 2>/dev/null
  check_line "$CHECK" "$st" "$6" "$OWNER"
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
  out=$(bash "$ALIGN" "$REPO" "$br" 2>&1); arc=$?
  out=$(printf '%s' "$out" | tail -n 1 | head -c 160 | tr -c '[:print:]' ' ')
  case "$arc" in
    0) say ok aligned "$br" "$(git rev-parse --short HEAD)" 0 0 "aligned $br ${old:0:7}..$(git rev-parse --short HEAD) ($behind commits)" ;;
    3) say ok current "$br" "$(git rev-parse --short HEAD)" 0 0 "current: the align found nothing to do ($out)" ;;
    4) say warn refused "$br" "${old:0:7}" "$behind" 0 "nothing changed: align refused ($out)" ;;
    5) say warn partial "$br" "$(git rev-parse --short HEAD)" - - "aligned, but paths that changed during it were left: $out" ;;
    6) say fail moved "$br" "$(git rev-parse --short HEAD)" - - "the branch moved under the align; check by hand: $out" ;;
    *) say fail error "$br" "$(git rev-parse --short HEAD)" - - "align exit $arc: $out" ;;
  esac
}

main "$@"; exit $?
