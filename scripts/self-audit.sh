#!/usr/bin/env bash
# dreamteam — weekly self-audit (issue #15).
#
# WHAT / WHY
#   A plugin this load-bearing rots silently: the test suite drifts, the
#   statusline payload shape changes under it (it already did — the .effort object
#   + nested context_window, 2026-07-01), the palace daemon goes unreachable, and
#   the append-only logs grow without bound. This is the weekly cron's health
#   sweep — it EXERCISES the guardrails and reports, so a regression surfaces as a
#   filed issue instead of a 3am surprise.
#
#   Checks (all report-only except the log prune):
#     1. tests/run.sh — the full regression suite; its exit code drives the summary.
#     2. statusline payload drift — the last captured payload still parses AND
#        carries the keys statusline.sh reads (model, context_window). We do NOT
#        `touch state/statusline-debug` — that arms a capture on JP's NEXT render
#        (interactive-only); we just inspect whatever is already there, if any.
#     3. palace reachability — probe the daemon health endpoint (report-only).
#     4. log hygiene — prune events.log + dreamteam.log to the last 2000 lines
#        in place (atomic same-dir temp+mv). The ONLY mutation this script makes.
#     5. the fleet host's overlay (config.familiar.json): its accepted floors and
#        maxPerSession 1 to 4, read only; a bad one fails the line (Sen 2026-12-27).
#
#   Summary line → stdout (the SUITE's exit code is embedded in it) + a palace
#   index card. Always exits 0: a health check that fails the session is worse
#   than the rot it watches for; failures live in the summary, not the exit code.
#
# CONTRACTS CONSUMED (owned by siblings; silent no-op until they land):
#   • scripts/palace-file.sh --topic <t> "<entry>"   (morpheus)
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
STATE="${DREAMTEAM_STATE:-$ROOT/state}"
mkdir -p "$STATE"

palace_card() {  # morpheus: scripts/palace-file.sh --topic <t> "<entry>"
  [ -f "$ROOT/scripts/palace-file.sh" ] && bash "$ROOT/scripts/palace-file.sh" --topic "$1" "$2" >/dev/null 2>&1 || true
}

# ── 0. is the tree at its upstream? (measured BEFORE the suites; read-only, no fetch) ─────────────────────────
# A Syncthing'd tree gets its working files from another host while its own refs stay behind, so tests and scripts
# can come from different commits and suites "fail" that pass at any one commit (katana 2026-11-29: three suites red,
# all three among eight files out of step; aligned, they passed). The audit names that state instead of leaving it
# to be read as test failures. Counted: tracked files whose content in the working tree is not the UPSTREAM ref's
# (`git diff --name-only @{u}`: uncommitted changes and commits the upstream does not have alike). With no upstream,
# or a detached HEAD, the comparison is with HEAD and the fact says so. Only when ROOT is itself the top of a git
# work tree; anything else (an installed copy, git missing, a tree git cannot read) counts 0.
TREE_N=0; TREE="n/a"
G() { GIT_OPTIONAL_LOCKS=0 git -C "$ROOT" "$@"; }
if top=$(G rev-parse --show-toplevel 2>/dev/null) && [ "$(realpath -- "$top" 2>/dev/null)" = "$(realpath -- "$ROOT" 2>/dev/null)" ]; then
  tree_head=$(G rev-parse --short HEAD 2>/dev/null) || tree_head="?"
  if ! G symbolic-ref -q HEAD >/dev/null 2>&1; then tree_base=HEAD; tree_vs="detached HEAD, compared with HEAD"
  elif tree_up=$(G rev-parse --short '@{u}' 2>/dev/null); then tree_base='@{u}'; tree_vs="upstream $tree_up"
  else tree_base=HEAD; tree_vs="no upstream, compared with HEAD"; fi
  if tree_names=$(G diff --name-only "$tree_base" -- 2>/dev/null); then
    TREE_N=$(printf '%s' "$tree_names" | grep -c . || true); TREE="at its upstream"
    [ "$TREE_N" -gt 0 ] && TREE="tree not at its upstream ($TREE_N files out of step, HEAD $tree_head, $tree_vs)"
  else TREE="unreadable"; fi
fi
. "$ROOT/scripts/lib/check-line.sh"
CHECK_NAME="${DREAMTEAM_CHECK_NAME-$(check_name dreamteam-audit)}"
[ -n "$CHECK_NAME" ] || CHECK_NAME=$(check_name dreamteam-audit)
# published NOW, before the suites: a suite that hangs or is killed still leaves the tree's state on the line
if [ "$TREE_N" -gt 0 ]; then
  check_line "$CHECK_NAME" warn "$TREE, suites not finished (started $(date '+%m-%d %H:%M'))" "align the tree, owner Sen" >/dev/null \
    || echo "self-audit: the early CHECK line was not published" >&2
fi

# ── 1. regression suite ──────────────────────────────────────────────────────
TEST_OUT=""; TEST_RC=0
if [ -f "$ROOT/tests/run.sh" ]; then
  # the audit is the full gate, never a shard of it: a caller's RUN_SHARD stays out (Oracle r1 on dreamteam#802)
  TEST_OUT=$(env -u RUN_SHARD bash "$ROOT/tests/run.sh" 2>&1); TEST_RC=$?
else
  TEST_OUT="(tests/run.sh not found)"; TEST_RC=127
fi
[ "$TEST_RC" -eq 0 ] && TESTS="PASS" || TESTS="FAIL(rc=$TEST_RC)"

# ── 2. statusline payload drift (inspect only if a capture exists) ────────────
PAYLOAD="$STATE/statusline-payload.json"
if [ -f "$PAYLOAD" ]; then
  if jq -e 'has("model") and has("context_window")' "$PAYLOAD" >/dev/null 2>&1; then
    STATUSLINE="ok"
  elif jq -e '.' "$PAYLOAD" >/dev/null 2>&1; then
    STATUSLINE="DRIFT(parses, missing model/context_window)"
  else
    STATUSLINE="DRIFT(unparseable payload)"
  fi
else
  STATUSLINE="n/a(no capture)"
fi

# ── 3. palace reachability (report-only; 000 = no connection, any HTTP = up) ──
PALACE="unknown"
ENVF="$HOME/.config/palace-daemon/env"
if [ -f "$ENVF" ]; then
  # shellcheck disable=SC1090
  . "$ENVF" 2>/dev/null || true
  if [ -n "${PALACE_DAEMON_URL:-}" ]; then
    CODE=$(curl -m 5 -s -o /dev/null -w '%{http_code}' "$PALACE_DAEMON_URL/health" 2>/dev/null || echo 000)
    [ "$CODE" = "000" ] && PALACE="UNREACHABLE" || PALACE="reachable(HTTP $CODE)"
  else
    PALACE="no-url-in-env"
  fi
else
  PALACE="no-env-file"
fi

# ── 4. log hygiene — prune to last N lines in place (atomic same-dir temp+mv) ──
PRUNED=""
prune() {
  local f="$1" keep="${2:-2000}" n tmp
  [ -f "$f" ] || return 0
  n=$(wc -l < "$f" 2>/dev/null | tr -d ' '); n=${n:-0}
  if [ "$n" -gt "$keep" ]; then
    tmp=$(mktemp "$f.XXXXXX" 2>/dev/null) || return 0
    if tail -n "$keep" "$f" > "$tmp" 2>/dev/null; then
      mv -f "$tmp" "$f" && PRUNED="${PRUNED}$(basename "$f")($n→$keep) "
    else
      rm -f "$tmp"
    fi
  fi
}
prune "$STATE/events.log" 2000
prune "$STATE/dreamteam.log" 2000
[ -n "$PRUNED" ] || PRUNED="none-needed"

# ── 5. the fleet host's overlay (read-only; Sen 12-27 04:2x) ────────────────────────────────────────────────────
# config.familiar.json beside the root holds the fleet host's accepted floors. A suite must not read the host it runs
# on (it was a test-gates.sh case until 12-27), so the audit reports it as a host fact: the floors exactly (memory
# 3000/2048/800/2048 and no other .memory key but maxPerSession; lane 6800/4096; overnight 5500/4096, other .overnight
# keys allowed), and .memory.maxPerSession absent or a whole number 1 to 4 (the lead raised it 1 → 2 → 4 on 12-24).
# Absent: said, nothing else. Anything else: the audit fails and the fact names the first problem and counts the rest.
OVL_FILE="$ROOT/config.familiar.json"; OVL_BAD=""
# shellcheck disable=SC2016  # a jq program
OVL_JQ='def fl($p; $v; $n): if $p == $v then empty else "\($n) is \($p | tojson | .[:40]), want \($v | tojson)" end;
if length != 1 or (.[0] | type) != "object" then "not one JSON object" else .[0] |
  (if (.memory | type) != "object" then "memory is \(.memory | tojson | .[:40]), want an object" else
     fl(.memory.minAvailableMB; 3000; "memory.minAvailableMB"), fl(.memory.minSwapFreeMB; 2048; "memory.minSwapFreeMB"),
     fl(.memory.perAgentMB; 800; "memory.perAgentMB"), fl(.memory.hostReserveMB; 2048; "memory.hostReserveMB"),
     (.memory | keys_unsorted[] | select(IN("minAvailableMB", "minSwapFreeMB", "perAgentMB", "hostReserveMB", "maxPerSession") | not)
        | "memory.\(tojson | .[:40]) is not an accepted key"),
     (if .memory | has("maxPerSession") then .memory.maxPerSession as $c
        | if ($c | type) == "number" and $c == ($c | floor) and $c >= 1 and $c <= 4 then empty
          else "memory.maxPerSession is \($c | tojson | .[:40]), want 1 to 4" end else empty end) end),
  (if (.lane | type) != "object" then "lane is \(.lane | tojson | .[:40]), want an object" else
     fl(.lane.minAvailableMB; 6800; "lane.minAvailableMB"), fl(.lane.minSwapFreeMB; 4096; "lane.minSwapFreeMB"),
     (.lane | keys_unsorted[] | select(IN("minAvailableMB", "minSwapFreeMB") | not) | "lane.\(tojson | .[:40]) is not an accepted key") end),
  (if (.overnight | type) != "object" then "overnight is \(.overnight | tojson | .[:40]), want an object" else
     fl(.overnight.min_available_mb; 5500; "overnight.min_available_mb"), fl(.overnight.min_swap_free_mb; 4096; "overnight.min_swap_free_mb") end)
end'
if [ ! -e "$OVL_FILE" ] && [ ! -L "$OVL_FILE" ]; then OVERLAY="familiar overlay absent"
elif [ ! -f "$OVL_FILE" ] || [ ! -r "$OVL_FILE" ]; then
  # a directory, a named pipe (jq would block on it), a dangling link or no read permission (Oracle row on #788)
  OVL_BAD="unreadable (not a readable regular file)"
elif ! OVL_OUT=$(jq -rs "$OVL_JQ" "$OVL_FILE" 2>/dev/null); then
  # jq refuses what is not JSON at all; that is the same finding as two values or a non-object
  jq -s . "$OVL_FILE" >/dev/null 2>&1 && OVL_BAD="unreadable (jq could not judge it)" || OVL_BAD="not one JSON object"
elif [ -n "$OVL_OUT" ]; then
  OVL_N=$(printf '%s\n' "$OVL_OUT" | wc -l); OVL_BAD=$(printf '%s\n' "$OVL_OUT" | head -n 1)
  [ "$OVL_N" -gt 1 ] && OVL_BAD="$OVL_BAD, and $(( OVL_N - 1 )) more"
else
  OVERLAY="familiar overlay ok (maxPerSession $(jq -r 'if .memory | has("maxPerSession") then .memory.maxPerSession else "absent" end' "$OVL_FILE" 2>/dev/null))"
fi
OVL_BAD=${OVL_BAD//·/.}; OVL_BAD=$(printf '%s' "$OVL_BAD" | tr -d '\000-\037\177')   # never a segment separator or a control character in the line
[ -n "$OVL_BAD" ] && OVERLAY="familiar overlay off ($OVL_BAD)"

# ── summary → stdout + palace card ───────────────────────────────────────────
SUMMARY="self-audit $(date +%F): tests=${TESTS} · statusline=${STATUSLINE} · palace=${PALACE} · pruned=${PRUNED}"
echo "$SUMMARY"

# ── the CHECK line (docs/CHECKS.md row dreamteam-audit; fleet shape, FOR-AGENTS rule 24) ─────────────────────
# Suites: ONLY run.sh's last non-empty line counts, anchored, with consistent counts ("ALL SUITES PASS (n/n)", n>0, or
# "FAILED: k/n suites — names", 0<k<=n); anything else, or no run.sh, is "suites unreadable" → fail. An audit that
# could not tell must never print ok (xreview r1, 2026-11-17). A shard's own line ("SHARD R PASS (n/n of T suites)" or its
# FAILED form) is fail, named as a shard only: it is never the suite result (Oracle r1 on dreamteam#802). Health: ok needs the statusline ok or not captured
# (n/a is by design: the audit never arms a capture) AND the palace answering; otherwise warn, naming what.
LAST=$(printf '%s\n' "$TEST_OUT" | awk 'NF {l=$0} END {print l}')
FAILING=""; STATUS=fail; SUITES="suites unreadable (run.sh rc=${TEST_RC})"
if [[ "$LAST" =~ ^ALL\ SUITES\ PASS\ \(([0-9]+)/([0-9]+)\)$ ]] && [ "$TEST_RC" -eq 0 ] \
   && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] && [ "${BASH_REMATCH[2]}" -gt 0 ]; then
  STATUS=ok; SUITES="suites ${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
elif [[ "$LAST" =~ ^SHARD\ ([a-z](-[a-z])?)\ (PASS\ \(|FAILED:\ )([0-9]+/[0-9]+)\ of\ ([0-9]+)\ suites ]]; then
  sw=""; [ "${BASH_REMATCH[3]}" = "PASS (" ] || sw="FAILED "
  SUITES="suites: shard ${BASH_REMATCH[1]} only (${sw}${BASH_REMATCH[4]} of ${BASH_REMATCH[5]}), not the full gate"
elif [[ "$LAST" =~ ^FAILED:\ ([0-9]+)/([0-9]+)\ suites\ —\ ?(.*)$ ]] && [ "$TEST_RC" -ne 0 ] \
   && [ "${BASH_REMATCH[1]}" -gt 0 ] && [ "${BASH_REMATCH[1]}" -le "${BASH_REMATCH[2]}" ]; then
  k=$((10#${BASH_REMATCH[1]})); n=$((10#${BASH_REMATCH[2]}))   # base 10: "09" is nine, not a bad octal
  names=${BASH_REMATCH[3]}
  # trusted only when it names exactly k suites, each a plain test-*.sh basename (run.sh's own listing)
  if [[ "$names" =~ ^(\ *test-[A-Za-z0-9._-]+\.sh)+\ *$ ]] && [ "$(wc -w <<< "$names")" -eq "$k" ]; then
    FAILING=$(xargs <<< "$names" | tr ' ' ',')
    SUITES="suites $(( n - k ))/${n}, failing ${FAILING}"
  fi
fi
HEALTH=""
case "$STATUSLINE" in ok|"n/a(no capture)") ;; *) HEALTH="${HEALTH}statusline " ;; esac
case "$PALACE" in "reachable(HTTP 2"*) ;; *) HEALTH="${HEALTH}palace " ;; esac
MIXED=""; [ "$TREE_N" -gt 0 ] && { MIXED="$TREE, "; HEALTH="${HEALTH}tree "; }
[ "$STATUS" = ok ] && [ -n "$HEALTH" ] && STATUS=warn
# named suites failing on a tree that is not at its upstream: the tree is the cause until it is aligned, so warn
MIXED_RED=0; [ "$STATUS" = fail ] && [ -n "$FAILING" ] && [ "$TREE_N" -gt 0 ] && { STATUS=warn; MIXED_RED=1; }
SUITE_STATUS=$STATUS
[ -n "$OVL_BAD" ] && STATUS=fail   # a bad overlay is not the tree's doing: never lowered to warn
FIXOVL="config.familiar.json ($OVL_BAD)"
case "$STATUS" in
  ok)   NEXT="next Sun 03:07, owner Sen" ;;
  warn) NEXT="check $(echo $HEALTH | tr ' ' '+'), owner Sen"
        [ "$MIXED_RED" = 1 ] && NEXT="align the tree first, then run again (failing now: ${FAILING}), owner Sen" ;;
  *)    if [ -n "$OVL_BAD" ] && [ "$SUITE_STATUS" != fail ]; then NEXT="fix $FIXOVL"
          [ "$MIXED_RED" = 1 ] && NEXT="$NEXT, then align the tree and run again (failing now: ${FAILING})"
          NEXT="$NEXT, owner Sen"
        elif [ -n "$OVL_BAD" ]; then NEXT="fix ${FAILING:-the suite run} and $FIXOVL, owner Sen"
        else NEXT="fix ${FAILING:-the suite run}, owner Sen"; fi
        [ "$TREE_N" -gt 0 ] && [ "$SUITE_STATUS" = fail ] && NEXT="align the tree first, then ${NEXT}" ;;
esac
check_line "$CHECK_NAME" "$STATUS" "${MIXED}${SUITES}, statusline ${STATUSLINE}, palace ${PALACE}, ${OVERLAY} (run $(date '+%m-%d %H:%M'))" "$NEXT" \
  || echo "self-audit: the CHECK line was not published (the line above is the record)" >&2

# On failure, surface the suite output so the weekly cron can file a useful issue: each failing suite's own
# section first (the 2026-11-15 run kept only the last 40 lines, which cut the failing suite's FAIL lines off),
# then the tail.
if [ "$TEST_RC" -ne 0 ]; then
  echo "--- tests/run.sh output (rc=$TEST_RC) ---"
  for s in ${FAILING//,/ }; do
    echo "--- failing suite: $s ---"
    printf '%s\n' "$TEST_OUT" | awk -v s="$s" 'index($0, "━ " s) {on=1} on {print} on && index($0, "→ " s ":") {exit}' | head -n 200
  done
  echo "--- last 40 lines ---"
  printf '%s\n' "$TEST_OUT" | tail -n 40
  # the digest (row 4159452b): the local lane's ≤3 sentences on the failing suites, printed as a draft after the
  # record. It never touches the CHECK line (that is measured); the lane unavailable prints nothing.
  JOBS="${DREAMTEAM_LOCAL_JOBS:-$ROOT/scripts/local-jobs.sh}"
  if [ -f "$JOBS" ]; then
    JERR=$(mktemp "$STATE/.local-jobs.XXXXXX" 2>/dev/null) || JERR=/dev/null
    if DIGEST=$(printf '%s\n' "$TEST_OUT" | bash "$JOBS" digest-audit 2>"$JERR") && [ -n "$DIGEST" ]; then
      echo "--- digest (local lane, draft) ---"; printf '%s\n' "$DIGEST"
    elif WHY=$(grep -m1 -E '^(local|check)-failed:[a-z0-9]' "$JERR"); then   # it answered and the answer failed its check: a finding, not an outage
      echo "--- local lane: digest withheld: $WHY ---"
    fi
    [ "$JERR" = /dev/null ] || rm -f "$JERR"
  fi
fi
palace_card "self-audit" "$SUMMARY"
exit 0
