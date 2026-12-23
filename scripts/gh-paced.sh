#!/usr/bin/env bash
# gh-paced.sh: `gh` with GitHub writes paced across every lane on this host.
#
#   gh-paced.sh <the same arguments as gh>
#
# Reads go straight to gh (exec, untouched). A WRITE first takes a token from ONE shared bucket in
# $GH_PACED_STATE (default ~/.local/state/gh-paced): at most one write per GH_PACED_GAP seconds (3) and at most
# GH_PACED_PER_WINDOW writes (20) per GH_PACED_WINDOW seconds (60), for every lane on the host together (one flock).
# A write that GitHub answers with its secondary rate limit (HTTP 403 with "secondary rate limit" or "content
# creation") sets a host-wide hold: every write on the host waits until it ends. The hold is the response's
# Retry-After when the output shows one (the caller passed -i), else GH_PACED_HOLD seconds (600). Then the write is
# retried ONCE; its exit code and output are the caller's.
#
# Friction: 2026-12-18 18:12, ~400 writes in 15 min from 4 lanes' issue and ledger passes tripped the secondary rate
# limit for the whole account (403 "content creation"), and every lane's PR opens failed until it cleared.
#
# What counts as a write:
#   gh api: an explicit -X/--method other than GET (or HEAD); with no method, any -f/-F/--field/--raw-field/--input
#           (gh then sends a POST); the graphql endpoint only when the query is a mutation.
#   other verbs: issue/pr/label/release/repo/gist/secret/variable/workflow verbs that change something
#           (create, close, comment, merge, edit, delete, …).
# Anything else is a read.
#
# Env (tests and tuning): GH_PACED_GH (the gh to run), GH_PACED_STATE, GH_PACED_GAP, GH_PACED_WINDOW,
# GH_PACED_PER_WINDOW, GH_PACED_HOLD, GH_PACED_LOCK_WAIT (seconds to wait for the bucket lock, default 900),
# GH_PACED_WHO (the lane, for the log; else ASK_WHO, else the user).
# Log: $GH_PACED_STATE/log, one line per write: time, who, kind, endpoint or verb, rc, seconds waited, retried.
# Exit codes: gh's own; 75 when the bucket could not be taken (the write was NOT sent); 64 when the first word is
# not a gh command (none, git, gh, a path, an env assignment; nothing sent).
set -u

GH="${GH_PACED_GH:-gh}"
STATE="${GH_PACED_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/gh-paced}"
GAP="${GH_PACED_GAP:-3}"
WINDOW="${GH_PACED_WINDOW:-60}"
PER_WINDOW="${GH_PACED_PER_WINDOW:-20}"
HOLD="${GH_PACED_HOLD:-600}"
LOCK_WAIT="${GH_PACED_LOCK_WAIT:-900}"
WHO="${GH_PACED_WHO:-${ASK_WHO:-${USER:-?}}}"

num_ok() { [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; }
for v in "$GAP" "$WINDOW" "$PER_WINDOW" "$HOLD" "$LOCK_WAIT"; do
  num_ok "$v" || { echo "gh-paced: a pacing setting is not a number ($v); nothing sent" >&2; exit 2; }
done
[[ "$PER_WINDOW" =~ ^[1-9][0-9]*$ ]] || { echo "gh-paced: GH_PACED_PER_WINDOW must be a whole number of at least 1 ($PER_WINDOW); nothing sent" >&2; exit 2; }

# ── a first word gh would not take as one of its commands: refused, nothing sent ──────────────────────────────
# A lane passed `git push` and believed it had pushed: gh printed its help, and nothing checked the exit code.
# Refused: no arguments; `git` and `gh` (the wrapper already is gh); a path; an env assignment. Any other plain
# word goes to gh, which answers an unknown one itself (extensions are commands too).
case "${1:-}" in
  "") echo "gh-paced: no gh command given; usage: gh-paced.sh <the same arguments as gh> (nothing sent)" >&2; exit 64 ;;
  git) echo "gh-paced: 'git' is not a gh command (nothing sent): run git directly; pushes are not paced, the" \
            "secondary limit is on the API, not the git transport" >&2; exit 64 ;;
  gh) echo "gh-paced: 'gh' is not a gh command (nothing sent): gh-paced.sh already is gh, drop the first 'gh'" >&2; exit 64 ;;
  */*|*=*) printf 'gh-paced: %q is not a gh command (nothing sent); usage: gh-paced.sh <the same arguments as gh>\n' "$1" >&2; exit 64 ;;
esac

# ── is this call a write? ─────────────────────────────────────────────────────────────────────────────────
KIND="" TARGET=""
is_write() {
  local sub="${1:-}" verb="${2:-}"
  case "$sub" in
    api) api_is_write "${@:2}"; return ;;
    issue|pr|label|release|repo|gist|secret|variable|workflow|ruleset|cache|run)
      case "$verb" in
        create|close|reopen|comment|edit|delete|lock|unlock|transfer|pin|unpin|merge|ready|review|clone|fork|\
        upload|delete-asset|set|remove|enable|disable|rename|archive|unarchive|sync|cancel|rerun)
          KIND="$sub $verb"; TARGET="$sub $verb"; return 0 ;;
      esac ;;
  esac
  return 1
}
api_is_write() {
  local method="" endpoint="" has_fields=0 graphql_mutation=0 a v
  while [ $# -gt 0 ]; do
    a="$1"; shift
    case "$a" in
      -X|--method) method="${1:-}"; shift ;;
      --method=*) method="${a#--method=}" ;;
      -X?*) method="${a#-X}" ;;
      -f|-F|--field|--raw-field)
        has_fields=1; v="${1:-}"; shift
        case "$v" in
          query=@*) [ -r "${v#query=@}" ] && grep -qE '(^|[^A-Za-z_])mutation([^A-Za-z_]|$)' -- "${v#query=@}" && graphql_mutation=1 ;;
          query=*) [[ "${v#query=}" =~ (^|[^A-Za-z_])mutation([^A-Za-z_]|$) ]] && graphql_mutation=1 ;;
        esac ;;
      --field=*|--raw-field=*) has_fields=1
        v="${a#*=}"; case "$v" in query=*) [[ "${v#query=}" =~ (^|[^A-Za-z_])mutation([^A-Za-z_]|$) ]] && graphql_mutation=1 ;; esac ;;
      --input) has_fields=1; shift ;;
      --input=*) has_fields=1 ;;
      -H|--header|-q|--jq|-t|--template|--hostname|--cache|-p|--preview) shift ;;
      -*) ;;
      *) [ -z "$endpoint" ] && endpoint="$a" ;;
    esac
  done
  method=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
  TARGET="${endpoint:-?}"
  if [ "$endpoint" = graphql ]; then
    [ "$graphql_mutation" = 1 ] && { KIND="graphql mutation"; return 0; }
    return 1
  fi
  if [ -n "$method" ]; then
    case "$method" in GET|HEAD) return 1 ;; *) KIND="api $method"; return 0 ;; esac
  fi
  [ "$has_fields" = 1 ] && { KIND="api POST"; return 0; }
  return 1
}

if ! is_write "$@"; then
  exec "$GH" "$@"
fi

# ── the shared bucket ─────────────────────────────────────────────────────────────────────────────────────
umask 077
mkdir -p "$STATE" 2>/dev/null && [ -d "$STATE" ] && [ -w "$STATE" ] || {
  echo "gh-paced: state dir $STATE cannot be made or written; write NOT sent" >&2; exit 75; }
LEDGER="$STATE/ledger" HOLDF="$STATE/hold-until" LOG="$STATE/log"
now() { date +%s.%N; }
fsub() { awk -v a="$1" -v b="$2" 'BEGIN{d=a-b; printf "%.3f", d}'; }
fgt() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a>b)}'; }
WAITED=0
nap() { # seconds (fractional); counted in WAITED
  fgt "$1" 0 || return 0
  sleep "$1"; WAITED=$(awk -v w="$WAITED" -v s="$1" 'BEGIN{printf "%.1f", w+s}')
}

# take_token: under the lock, wait out a host-wide hold, the per-window cap and the gap, then record this write
take_token() {
  exec 9>>"$STATE/lock" || return 1
  flock -w "$LOCK_WAIT" 9 || { exec 9>&-; return 1; }
  local t h oldest n last
  h=$(cat "$HOLDF" 2>/dev/null); num_ok "${h:-x}" || h=0
  t=$(now); fgt "$h" "$t" && nap "$(fsub "$h" "$t")"
  # keep only this window's entries (a number per line; anything else is dropped)
  t=$(now)
  awk -v c="$(fsub "$t" "$WINDOW")" '$1 ~ /^[0-9]+(\.[0-9]+)?$/ && $1 > c' "$LEDGER" 2>/dev/null > "$LEDGER.new"; mv -f "$LEDGER.new" "$LEDGER"
  n=$(wc -l < "$LEDGER")
  if [ "$n" -ge "$PER_WINDOW" ]; then
    # the oldest entry that must leave the window before one more fits
    oldest=$(sort -n "$LEDGER" | sed -n "$((n - $PER_WINDOW + 1))p")
    nap "$(fsub "$(awk -v o="$oldest" -v w="$WINDOW" 'BEGIN{printf "%.6f", o+w}')" "$(now)")"
  fi
  last=$(sort -n "$LEDGER" | tail -1)
  if [ -n "$last" ]; then
    nap "$(fsub "$(awk -v l="$last" -v g="$GAP" 'BEGIN{printf "%.6f", l+g}')" "$(now)")"
  fi
  now >> "$LEDGER"
  flock -u 9; exec 9>&-
  return 0
}

OUT="" ERR=""
cleanup() { [ -n "$OUT" ] && rm -f -- "$OUT"; [ -n "$ERR" ] && rm -f -- "$ERR"; }
trap cleanup EXIT
OUT=$(mktemp "$STATE/.out.XXXXXX") && ERR=$(mktemp "$STATE/.err.XXXXXX") || {
  echo "gh-paced: cannot make its capture files in $STATE; write NOT sent" >&2; exit 75; }

send() { # runs the write once; rc in RC
  take_token || { echo "gh-paced: the shared write bucket ($STATE/lock) was not taken within ${LOCK_WAIT}s; write NOT sent" >&2; return 75; }
  "$GH" "$@" > "$OUT" 2> "$ERR"
}
secondary_limited() {
  grep -qiE 'secondary rate limit|content creation' "$OUT" "$ERR" 2>/dev/null && grep -qE '403' "$OUT" "$ERR" 2>/dev/null
}
retry_after() { # seconds from a Retry-After header in the output, if the caller asked for headers
  local ra; ra=$(grep -ihE '^retry-after:[[:space:]]*[0-9]+' "$OUT" 2>/dev/null | head -1 | tr -cd '0-9')
  if [ -n "$ra" ] && [ "$ra" -gt 0 ] && [ "$ra" -le 3600 ]; then echo "$ra"; else echo "$HOLD"; fi
}

RETRIED=no
send "$@"; RC=$?
if [ "$RC" = 75 ] && [ ! -s "$OUT" ] && [ ! -s "$ERR" ]; then
  printf '%s\t%s\t%s\t%s\t75\t%s\tno\n' "$(date -Iseconds)" "$WHO" "$KIND" "$TARGET" "$WAITED" >> "$LOG"; exit 75
fi
set_hold() { # seconds: a host-wide hold; every lane's next write waits it out too (never shortened by a shorter one)
  (
    flock -w "$LOCK_WAIT" 9 || exit 0
    until_t=$(awk -v n="$(now)" -v w="$1" 'BEGIN{printf "%.3f", n+w}')
    cur=$(cat "$HOLDF" 2>/dev/null); num_ok "${cur:-x}" || cur=0
    fgt "$until_t" "$cur" && printf '%s\n' "$until_t" > "$HOLDF"
  ) 9>>"$STATE/lock"
}
if [ "$RC" != 0 ] && secondary_limited; then
  wait_s=$(retry_after); set_hold "$wait_s"
  echo "gh-paced: GitHub's secondary rate limit (403); holding every write on this host ${wait_s}s, then one retry" >&2
  RETRIED=yes
  send "$@"; RC=$?
  # still limited after the retry: the hold is renewed, so no lane on the host writes straight into the limit again
  if [ "$RC" != 0 ] && secondary_limited; then
    wait_s=$(retry_after); set_hold "$wait_s"
    echo "gh-paced: still limited after the retry; the host hold is renewed for ${wait_s}s and this write is NOT sent again" >&2
  fi
fi
cat "$OUT"; cat "$ERR" >&2
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -Iseconds)" "$WHO" "$KIND" "$TARGET" "$RC" "$WAITED" "$RETRIED" >> "$LOG"
exit "$RC"
