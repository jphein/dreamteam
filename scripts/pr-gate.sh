#!/usr/bin/env bash
# dreamteam — pr-gate.sh [--json] <owner/repo> <pr>
#
# "Is this PR actually green?" — the one question a merge must not get wrong.
# REST ONLY (`gh api repos/…`): GraphQL is secondary-rate-limited and took the
# whole fleet down on 2026-09-11, and `gh api rate_limit` cannot even see that
# limit — it read 5000 remaining while every `gh pr …` call failed.
#
# THE RULE THIS ENCODES: a BLANK conclusion is a RUNNING check, not a passing
# one. GitHub reports an in-flight check as {status:"in_progress", conclusion:
# null}; anything that treats "not failed" as "passed" merges mid-run. Only
# success / skipped / neutral count as green.
#
# ⚠️ THE VERDICT IS THE EXIT CODE, AND A PIPE THROWS IT AWAY.
#     pr-gate.sh o/r 12 | tail -5     # ← exit status is tail's 0. ALWAYS "green".
#   That is not hypothetical; it is why this script prints its verdict to stderr
#   as well as stdout, so a piped invocation still shows the truth on screen.
#   If you must pipe, `set -o pipefail` first, or test $? before the pipe.
#
# EXIT CODES
#   0  GATE OK — every counted check run concluded success/skipped/neutral
#   1  NOT GREEN — at least one check failed, or is still running
#   2  usage error
#   3  cannot read the PR or its check runs (auth, network, rate limit, no such PR)
#   4  no check runs at all on the head sha (expected for a repo with no CI —
#      e.g. palace-daemon has no .github/; gate on the local suite + review instead)
#   6  --json and no working jq (nothing was read)
#
# --json (dreamteam#199): ONE object on stdout when the script exits, and every human line goes to stderr (once):
#   {"tool":"pr-gate","ok","verdict":"green|not_green|usage|unreadable|no_checks|error|unknown","reason","exit_code","repo","pr","sha",
#    "draft","state","counted","bad","ignored","ignored_names":[…],"failing":[{"name","conclusion","status"}],"message"}
#   (a value not reached yet is null). The exit code is the same as without it. --json needs a working jq: without
#   one the script exits 6 before reading anything. Without --json nothing changes (tests/test-pr-json.sh compares
#   the output, the exit code and the API calls with main's script). "reason" is null but in the fallback below and after a signal.
#   Without jq (exit 6) or when the object cannot be built, a fallback object still carries every key: "verdict":"error",
#   "reason":"no_jq" or "json_build_failed", the exit code, the rest null. Text fields read through @tsv (names,
#   titles, branches) are decoded (\t \n \r \\), so they are the real text; the human lines keep the escaped form.
#   The object is written by an EXIT trap: a kill no shell can catch (SIGKILL, the OOM killer) prints no object, so a
#   caller treats "no object" as "unknown", never as success.
#   An ignored check's name reaches jq after --args --, so a name like --help stays a name.
#   TERM, HUP and INT under --json: the script records the signal and exits 128+n (143, 129, 130) instead of dying by
#   it, and the object says so (reason "signal:TERM" and so on; ok false). Without --json no trap is set: nothing changes.
#   Invalid UTF-8 in a name or a title cannot be kept in a JSON string: jq normalises it to U+FFFD.
#   A signal: verdict "unknown" (the checks were not all judged).
#   A signal while the object is being built is recorded (the first one wins), never an exit inside the EXIT trap: the
#   object is built again with it, printed, and the script exits 128+n. After a signal during the run itself every
#   later one is ignored. From the last look at that record to the exit,
#   TERM/HUP/INT are ignored (the publication boundary): one arriving then changes nothing. A closed stdout or SIGPIPE: no object can be delivered (no object
#   means unknown, as after SIGKILL).
#
# IGNORED CHECKS: external review apps that may never reach a conclusion are not
# counted, but they ARE listed — a silent ignore is how a required check hides
# behind a glob. Override with DREAMTEAM_GATE_IGNORE (a `|`-separated glob list).
#
# ⚠️ The ignore list is matched pattern-by-pattern, NOT as one `case` alternation.
#   `case "$name" in $IGNORE)` looks right and matches NOTHING: bash parses the
#   `|` alternation in a case pattern BEFORE expanding variables, so an expanded
#   variable is a single pattern containing literal '|' characters. Caught by
#   tests/test-pr-tools.sh, which is the only reason this file is correct.
set -uo pipefail

usage() { echo "usage: pr-gate.sh <owner/repo> <pr>   (exit: 0 green, 1 not green, 2 usage, 3 unreadable, 4 no checks)" >&2; exit 2; }
JSON=0; MSG=""; IGN=(); FAILING=""; args=(); SIG=""
for a in "$@"; do if [ "$a" = --json ]; then JSON=1; else args+=("$a"); fi; done
set -- ${args[@]+"${args[@]}"}
# every key of the object, all null but the verdict, the reason and the exit code: when jq is missing (reason no_jq,
# exit 6) or cannot build the object (json_build_failed; ok and exit_code are still the script's own)
gate_fallback() {
  local ok=false; [ "$1" = 0 ] && ok=true
  printf '{"tool":"pr-gate","ok":%s,"verdict":"error","reason":"%s","exit_code":%d,"repo":null,"pr":null,"sha":null,"draft":null,"state":null,"counted":null,"bad":null,"ignored":null,"ignored_names":null,"failing":null,"message":null}\n' "$ok" "$2" "$1"
}
gate_obj() {   # the object for exit status $1, on stdout
  local rc=$1 v obj
  local r=""
  case "$rc" in 0) v=green ;; 1) v=not_green ;; 2) v=usage ;; 3) v=unreadable ;; 4) v=no_checks ;; *) v=error ;; esac
  [ -n "$SIG" ] && { v=unknown; r="signal:$SIG"; }
  obj=$(printf '%s' "$FAILING" | jq -Rsc --argjson rc "$rc" --arg v "$v" --arg r "$r" --arg repo "${repo:-}" --arg pr "${pr:-}" \
          --arg sha "${sha:-}" --arg draft "${draft:-}" --arg state "${state:-}" --arg counted "${counted:-}" --arg bad "${bad:-}" --arg msg "$MSG" '
        def s: if . == "" then null else . end; def n: if test("^[0-9]+$") then tonumber else null end;
        def untsv: gsub("\\\\(?<c>[tnr\\\\])"; {"t": "\t", "n": "\n", "r": "\r", "\\": "\\"}[.c]);
        {tool: "pr-gate", ok: ($rc == 0), verdict: $v, reason: ($r | s), exit_code: $rc, repo: ($repo | s), pr: ($pr | n), sha: ($sha | s),
         draft: (if $draft == "" then null else $draft == "true" end), state: ($state | untsv | s),
         counted: ($counted | n), bad: ($bad | n), ignored: ($ARGS.positional | length), ignored_names: ($ARGS.positional | map(untsv)),
         failing: (split("\n") | map(select(length > 0) | split("\t") | map(untsv) | {name: .[0], conclusion: (.[1] // ""), status: (.[2] // "")})),
         message: ($msg | s)}' --args -- ${IGN[@]+"${IGN[@]}"} 2>/dev/null) \
    || obj=$(gate_fallback "$rc" json_build_failed)
  printf '%s\n' "$obj"
}
gate_json() {   # the EXIT trap under --json: one object on the saved stdout (fd 3)
  local rc=$1 obj
  # TERM/HUP/INT while the object is built are only recorded, the first one wins (xreview r3, r4): an exit here would
  # print nothing. Then the publication boundary: all three are IGNORED from before the last look at the record until
  # the exit (children inherit that, so a signal to the whole group cannot kill the rebuild's jq either). A signal
  # recorded before the boundary (and none before the emitter) rebuilds the object with it and exits 128+n; one after
  # it is ignored by design: the object then printed is the one the run's state gave at the boundary.
  # With a signal recorded before the emitter (json_sig) all three are ignored already and stay so.
  SIG2=""
  if [ -z "$SIG" ]; then trap '[ -n "$SIG2" ] || SIG2=TERM' TERM; trap '[ -n "$SIG2" ] || SIG2=HUP' HUP; trap '[ -n "$SIG2" ] || SIG2=INT' INT; fi
  obj=$(gate_obj "$rc")
  trap '' TERM HUP INT
  if [ -n "$SIG2" ] && [ -z "$SIG" ]; then SIG=$SIG2; case "$SIG2" in TERM) rc=143 ;; HUP) rc=129 ;; *) rc=130 ;; esac; obj=$(gate_obj "$rc"); fi
  printf '%s\n' "$obj" >&3
  exit "$rc"
}
json_sig() {   # <name> <128+n>: TERM, HUP or INT under --json, until the emitter records them itself
  # The emitter is called here, not left to the EXIT trap: bash never starts that trap a second time, so an exit from a
  # signal that lands as it begins would print nothing.
  trap '' TERM HUP INT; trap - EXIT
  SIG=$1; gate_json "$2"
}
if [ "$JSON" = 1 ]; then
  jq -n 1 >/dev/null 2>&1 || { echo "pr-gate: --json needs a working jq; nothing was read" >&2; gate_fallback 6 no_jq; exit 6; }
  exec 3>&1 1>&2; trap 'gate_json $?' EXIT
  # TERM, HUP, INT (xreview r2): bash can run the EXIT trap with the LAST command's status, so an interrupted run could
  # report success. json_sig records the signal and calls the one emitter with 128+n.
  for s in TERM:143 HUP:129 INT:130; do trap "json_sig ${s%:*} ${s#*:}" "${s%:*}"; done
fi
[ $# -eq 2 ] || usage
repo="$1"; pr="$2"
case "$repo" in */*) ;; *) usage ;; esac
case "$pr" in ''|*[!0-9]*) usage ;; esac

# `-` not `:-`. The EMPTY string is the strictest setting a caller can ask for
# ("ignore nothing, count everything"), and `:-` substitutes on empty as well as
# unset — silently turning the strictest request into the most permissive one.
IGNORE="${DREAMTEAM_GATE_IGNORE-DeepSource*|CodeRabbit*|Copilot*|*copilot*}"
GH="${DREAMTEAM_GH:-gh}"

say() { MSG="$*"; echo "$*"; [ "$JSON" = 1 ] || echo "$*" >&2; }   # verdict survives a pipe (see warning above); once under --json

meta=$("$GH" api "repos/$repo/pulls/$pr" --jq '[.head.sha, (.draft|tostring), .state] | @tsv' 2>/dev/null) \
  || { say "GATE UNREADABLE: cannot read repos/$repo/pulls/$pr"; exit 3; }
IFS=$'\t' read -r sha draft state <<< "$meta"
[ -n "$sha" ] || { say "GATE UNREADABLE: no head sha for $repo#$pr"; exit 3; }

if [ "$draft" = "true" ]; then say "NOT GREEN: $repo#$pr is a DRAFT"; exit 1; fi
if [ "$state" != "open" ]; then say "NOT GREEN: $repo#$pr is $state, not open"; exit 1; fi

# --paginate: a busy matrix can exceed one page, and a missing page reads as
# "fewer checks", which is the silent direction of failure.
# @tsv, not "a|b|c": a check-run name may legitimately contain the delimiter,
# and jq escapes a literal tab, so TSV is the only separator that cannot be
# forged by the data. (Same idiom as worktree-guard.sh.)
json=$("$GH" api --paginate "repos/$repo/commits/$sha/check-runs?per_page=100" \
        --jq '.check_runs[] | [.name, (.conclusion // ""), .status] | @tsv' 2>/dev/null) \
  || { say "GATE UNREADABLE: cannot read check runs for ${sha:0:8}"; exit 3; }

# ci_at_head: "yes" when the head's tree holds .github/workflows, "no" when it holds none, "unknown" when that cannot be
# read. From the git trees, not from a 404 on the contents path: a 404 is also what a missing right or a bad ref answers.
ci_at_head() {
  local d w
  d=$("$GH" api "repos/$repo/git/trees/$sha" --jq 'if .truncated == false and (.tree | type) == "array" then ([.tree[] | select(.path == ".github" and .type == "tree") | .sha][0] // "none") else error("unexpected tree answer") end' 2>/dev/null) || d=""
  case "$d" in none) echo no; return ;; ''|*[!0-9a-f]*) echo unknown; return ;; esac
  w=$("$GH" api "repos/$repo/git/trees/$d" --jq 'if .truncated == false and (.tree | type) == "array" then ([.tree[] | select(.path == "workflows" and .type == "tree")] | length) else error("unexpected tree answer") end' 2>/dev/null) || w=""
  case "$w" in 0) echo no ;; 1) echo yes ;; *) echo unknown ;; esac
}

# NOTE: herestring, NOT a pipe — a piped `while` runs in a subshell and its
# counters die with it, so every PR would gate as green.
IFS='|' read -r -a IGNORE_PATS <<< "$IGNORE"
is_ignored() {
  local n="$1" p
  for p in "${IGNORE_PATS[@]}"; do
    [ -n "$p" ] || continue
    # one pattern per iteration: a lone expanded glob DOES match correctly;
    # only the '|' alternation is what bash refuses to build from a variable.
    # shellcheck disable=SC2254
    case "$n" in $p) return 0 ;; esac
  done
  return 1
}

bad=0; counted=0; ignored=0; ignored_names=""
while IFS= read -r line; do
  [ -z "$line" ] && continue
  # Split by hand, NOT `IFS=$'\t' read -r name concl status`. Tab is IFS
  # *whitespace*, so read COLLAPSES runs of it — and the field that is empty
  # here is `conclusion`, which is empty for exactly the in-flight check this
  # gate exists to catch. The collapse shifts `status` into `concl` and the
  # verdict line then reports "conclusion='in_progress'", which is nonsense.
  # (It still refused to merge — but a gate that is right by luck is one edit
  # away from being wrong. Caught by tests/test-pr-tools.sh.)
  name="${line%%$'\t'*}"; rest="${line#*$'\t'}"
  concl="${rest%%$'\t'*}"; status="${rest#*$'\t'}"
  [ -z "$name" ] && continue
  if is_ignored "$name"; then
    ignored=$((ignored + 1)); ignored_names="$ignored_names $name"; IGN+=("$name"); continue
  fi
  counted=$((counted + 1))
  case "$concl" in
    success|skipped|neutral) ;;
    "") bad=$((bad + 1)); echo "NOT GREEN: $name is still RUNNING (status='$status', no conclusion yet)" ;;
    *)  bad=$((bad + 1)); echo "NOT GREEN: $name conclusion='$concl' status='$status'" ;;
  esac
  case "$concl" in success|skipped|neutral) ;; *) FAILING+="$name"$'\t'"$concl"$'\t'"$status"$'\n' ;; esac
done <<< "$json"

[ "$ignored" -gt 0 ] && echo "ignored $ignored external check(s):$ignored_names"

if [ "$counted" -eq 0 ]; then
  # Name the way through (friction row 2026-12-15 16:49): the sibling script, with the full sha that was just read. Only
  # when that head holds no .github/workflows: where there is CI, its checks may still be on their way.
  case "$(ci_at_head)" in
    no)  merge="$(dirname "$0")/pr-merge.sh"; home=${HOME:-}; home=${home%/}
         # quoted, because the line is there to be pasted; ~ for the home directory, because it may land in a public PR
         if [ -n "$home" ] && [[ "$merge" == "$home"/* ]]; then printf -v merge '~/%q' "${merge#"$home"/}"
         else printf -v merge '%q' "$merge"; fi
         say "NO CHECKS on ${sha:0:8} — no .github/workflows at this head, so no Actions CI; after a local gate (suite, red perturbation, secret scan, review) at this head: $merge --gated-sha $sha --gate-rc 0 --suite \"<the full suite command>\" $repo $pr (--gate-rc and --suite are always required)" ;;
    yes) say "NO CHECKS on ${sha:0:8} — but this head has .github/workflows: its checks may not have started, or Actions did not run them; look at the repo's Actions runs, then gate again" ;;
    *)   say "NO CHECKS on ${sha:0:8} — and whether this head has .github/workflows could not be read; gate again" ;;
  esac
  exit 4
fi
if [ "$bad" -eq 0 ]; then
  say "GATE OK: $counted check runs concluded green on ${sha:0:8}"
  exit 0
fi
say "GATE FAILED: $bad of $counted check runs not green on ${sha:0:8}"
exit 1
