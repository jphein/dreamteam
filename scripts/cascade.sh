#!/usr/bin/env bash
# dreamteam — cascade.sh [--json] [opts] <owner/repo> <pr>[:<lane>] [<pr>[:<lane>] …]
#
# Merge a queue of PRs in dependency order, one at a time, rebasing JUST IN TIME.
#
# THE PROTOCOL, AND WHY IT IS SHAPED LIKE THIS (measured over one wave,
# 2026-09-11, five merges to main):
#
#   Every merge invalidates every other open PR that touches a generated file.
#   In memorypalace, five files are rendered from one manifest and the changelog
#   table is NUMBERED, so a single new entry renumbers every row — the conflict
#   is total, never local. Rebasing all N PRs after each merge is O(N²) rebases
#   and N-1 of them are thrown away. So: rebase the NEXT PR only, and only once
#   the one before it has landed.
#
#   The second reason to rebase late: a fork-changes entry cites its own code
#   commit's sha, which a rebase changes. Rebase early and the entry cites an
#   orphan that still resolves LOCALLY (it lives in the rebaser's reflog) and
#   fails only in CI, where the clone has no orphan. Late rebase + rebuild is
#   the only order that is right in both places.
#
#   And the cascade does NOT wait for CI. It gates ONCE per PR and stops if the
#   answer is "still running". Polling is what exhausted the account quota that
#   same day (see scripts/no-poll-guard.sh). Re-run the cascade later instead —
#   it is idempotent: already-merged PRs are skipped.
#
# LANES. `<pr>:<lane>` names the teammate that owns the PR, so the cascade can
# print the exact message to send. Without a lane it names the head branch and
# the lead picks the owner. With --rebase the cascade does the rebase ITSELF in
# that lane's worktree instead of asking — use it when the lane has gone idle.
#
# OPTIONS
#   --dry-run              gate and report, never merge
#   --allow-no-ci <note>   merge PRs whose repo has NO check runs at all (exit 4
#                          from the gate — palace-daemon has no .github/). The
#                          note is REQUIRED and is echoed into the run, because
#                          the thing standing in for CI is a human review and
#                          the record should say whose. It does NOT excuse a
#                          failing or still-running check — only their absence.
#   --delete-branch        delete each head branch after its merge (read
#                          pr-merge.sh's header first — this is what breaks
#                          check-docs on main when an entry cites a branch sha)
#   --rebase               perform the rebase locally instead of pinging a lane
#   --repo-path <dir>      main checkout, for --rebase (default: $PWD)
#   --post-rebase <cmd>    run in the worktree after a successful rebase — the
#                          seam for a repo's docs rebuild (entry sha, renderers,
#                          check-docs). Also DREAMTEAM_POST_REBASE.
#   --gate-rc <pr>=0 --suite <pr>=<cmd> --suite-sha <pr>=<40-hex sha> [--ran-on <pr>=<host>]
#                          the local full-suite line for ONE PR of the queue,
#                          handed to pr-merge.sh for that PR alone (its
#                          --gate-rc/--suite/--ran-on). pr-merge.sh refuses
#                          --gated-sha alone on any PR (Flow fb20a266), and the
#                          cascade always merges with --gated-sha, so every PR
#                          needs this line; without it the cascade stops
#                          (exit 2) and names the form. A docs-only PR may
#                          say --suite <pr>=none. Repeat them per PR. The rc must be 0, the
#                          suite a command (not blank), all three or none for a
#                          PR, the PR in the queue: else exit 2 before any API
#                          call. The suite is the caller's attestation of what it
#                          ran; the cascade does not run it. --suite-sha is the
#                          head it ran on: when the PR's head is another commit
#                          (a rebase, a push), the cascade stops with exit 2 and
#                          merges nothing, so a run at an old head never counts
#                          for a new one.
#
# --json (dreamteam#199): ONE object on stdout when the script exits, and every human line (the gate's and the merge's
#   too) goes to stderr:
#   {"tool":"cascade","ok","outcome":"complete|needs_rebase|usage|stopped|unknown","reason","exit_code","repo","dry_run",
#    "merged_count","total","prs":[{"pr","lane","outcome":"already_merged|merged|would_merge|unknown","sha","branch","base","title"}],
#    "stopped_at","behind_by","base_sha","head_sha"}   (a value not reached yet is null; reason names the stop, e.g.
#   pr_unreadable, not_open, behind_unknown, rebase_needed, rebased_push_needed, rebase_conflict, no_ci, not_green,
#   merge_call_refused, branch_kept, merge_failed, merge_result_unknown, interrupted_after_merge). The exit code is the same as without it. --json needs a working jq: without one the script exits 6
#   before any API call. Without --json nothing changes (tests/test-pr-json.sh compares with main's script).
#   Each row is built as a JSON object when it happens, so a lane or a title holding a tab or a newline cannot shift a
#   field or add a row; behind_by, base_sha and the PR's fields are reset before each PR is read.
#   Without jq (exit 6) or when the object cannot be built, a fallback object still carries every key: "outcome":"error",
#   "reason":"no_jq" or "json_build_failed", the exit code, the rest null. Text fields read through @tsv (names,
#   titles, branches) are decoded (\t \n \r \\), so they are the real text; the human lines keep the escaped form.
#   The object is written by an EXIT trap: a kill no shell can catch (SIGKILL, the OOM killer) prints no object, so a
#   caller treats "no object" as "unknown", never as success.
#   TERM, HUP and INT under --json: the script records the signal and exits 128+n (143, 129, 130) instead of dying by
#   it, and the object says so (reason "signal:TERM" and so on; ok false). Without --json no trap is set: nothing changes.
#   Invalid UTF-8 in a name or a title cannot be kept in a JSON string: jq normalises it to U+FFFD.
#   A signal while a PR's merge runs (pr-merge.sh, until its exit code is read): outcome "unknown", reason
#   "interrupted_during_merge", and that PR's row has outcome "unknown" (it may or may not have merged: read it).
#   A merge whose result pr-merge.sh reports as unknown (its merged is null, or it printed no object): that PR's row is
#   "unknown", it is not in merged_count, and outcome is "unknown", ok false, reason "merge_result_unknown" unless the
#   queue stopped later for another reason. The exit code stays the one without --json (0 when pr-merge.sh exited 0).
#   A signal while the object is being built is recorded (the first one wins), never an exit inside the EXIT trap: the
#   object is built again with it, printed, and the script exits 128+n. After a signal during the run itself every
#   later one is ignored. From the last look at that record to the exit,
#   TERM/HUP/INT are ignored (the publication boundary): one arriving then changes nothing. A closed stdout or SIGPIPE: no object can be delivered (no object
#   means unknown, as after SIGKILL).
#
# EXIT CODES
#   0  every PR in the queue is merged
#   1  stopped: the next PR needs a rebase (a lane must act, or re-run --rebase)
#   2  usage error (also: pr-merge.sh refused the call as a usage error, e.g. a
#      PR without its local-gate line; or the line's --suite-sha
#      is not the PR's head)
#   3  stopped: a PR is not green, its merge was rejected, or it merged but --delete-branch had to keep its branch
#   6  --json and no working jq (nothing was read or merged)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="${DREAMTEAM_GH:-gh}"
GATE="${DREAMTEAM_PR_GATE:-$HERE/pr-gate.sh}"
MERGE="${DREAMTEAM_PR_MERGE:-$HERE/pr-merge.sh}"

usage() {
  echo "usage: cascade.sh [--dry-run] [--delete-branch] [--rebase] [--repo-path DIR]" >&2
  echo "                  [--post-rebase CMD] [--gate-rc PR=0 --suite PR=CMD --suite-sha PR=SHA [--ran-on PR=HOST]]…" >&2
  echo "                  <owner/repo> <pr>[:<lane>] …" >&2
  exit 2
}

DRY=0; DELETE=0; REBASE=0; REPO_PATH="${PWD}"; ALLOW_NO_CI=
POST_REBASE="${DREAMTEAM_POST_REBASE:-}"
JSON=0; R=""; ROWJ=""; ROWFAIL=0; CUR=""; behind=""; basesha=""; newsha=""; SIG=""; INFLIGHT=""; UNK=0
JQDEFS='def s: if . == "" then null else . end; def n: if test("^[0-9]+$") then tonumber else null end;
  def untsv: gsub("\\\\(?<c>[tnr\\\\])"; {"t": "\t", "n": "\n", "r": "\r", "\\": "\\"}[.c]);'

skip=0; for a in "$@"; do   # find --json before the parse, so a usage error is reported in JSON too
  if [ "$skip" = 1 ]; then skip=0; continue; fi
  case "$a" in --) break ;; --allow-no-ci|--repo-path|--post-rebase|--gate-rc|--suite|--suite-sha|--ran-on) skip=1 ;; --json) JSON=1 ;; -*) ;; *) break ;; esac
done
# every key of the object, all null but the outcome, the reason and the exit code: when jq is missing (reason no_jq,
# exit 6) or cannot build the object (json_build_failed; ok and exit_code are still the script's own)
cascade_fallback() {
  local ok=false; [ "$1" = 0 ] && ok=true
  printf '{"tool":"cascade","ok":%s,"outcome":"error","reason":"%s","exit_code":%d,"repo":null,"dry_run":null,"merged_count":null,"total":null,"prs":null,"stopped_at":null,"behind_by":null,"base_sha":null,"head_sha":null}\n' "$ok" "$2" "$1"
}
cascade_obj() {   # the object for exit status $1, on stdout
  local rc=$1 o obj prs
  case "$rc" in 0) o=complete ;; 1) o=needs_rebase ;; 2) if [ -n "$R" ]; then o=stopped; else o=usage; R=usage; fi ;; *) o=stopped ;; esac
  # a merge whose result pr-merge.sh could not tell (UNK of them): the queue may have gone on, as without --json (exit 0)
  [ "$rc" = 0 ] && [ "$UNK" -gt 0 ] && R=merge_result_unknown
  [ "$R" = merge_result_unknown ] && o=unknown
  if [ -n "$SIG" ]; then
    if [ "$INFLIGHT" = merge ]; then o=unknown; R=interrupted_during_merge; row unknown; else o=stopped; R="signal:$SIG"; fi
  fi
  prs=$(printf '%s' "$ROWJ" | jq -sc . 2>/dev/null) || ROWFAIL=1
  [ "$ROWFAIL" = 0 ] && obj=$(jq -nc --argjson rc "$rc" --arg o "$o" --arg r "$R" --arg repo "${repo:-}" --argjson dry "$DRY" --argjson prs "$prs" \
          --arg mc "${merged_count:+$((merged_count - UNK))}" --arg total "${total:-}" --arg cur "$CUR" --arg behind "$behind" --arg bs "$basesha" --arg nh "$newsha" "$JQDEFS"'
        {tool: "cascade", ok: ($rc == 0 and $o != "unknown"), outcome: $o, reason: ($r | s), exit_code: $rc, repo: ($repo | s), dry_run: ($dry == 1),
         merged_count: ($mc | n), total: ($total | n), prs: $prs,
         stopped_at: (if $rc == 0 or $o == "usage" then null else ($cur | n) end), behind_by: ($behind | n), base_sha: ($bs | s),
         head_sha: ($nh | s)}' 2>/dev/null) \
    || obj=$(cascade_fallback "$rc" json_build_failed)
  printf '%s\n' "$obj"
}
cascade_json() {   # the EXIT trap under --json: one object on the saved stdout (fd 3)
  local rc=$1 obj
  # TERM/HUP/INT while the object is built are only recorded, the first one wins (xreview r3, r4): an exit here would
  # print nothing. Then the publication boundary: all three are IGNORED from before the last look at the record until
  # the exit (children inherit that, so a signal to the whole group cannot kill the rebuild's jq either). A signal
  # recorded before the boundary (and none before the emitter) rebuilds the object with it and exits 128+n; one after
  # it is ignored by design: the object then printed is the one the run's state gave at the boundary.
  # With a signal recorded before the emitter (json_sig) all three are ignored already and stay so.
  SIG2=""
  if [ -z "$SIG" ]; then trap '[ -n "$SIG2" ] || SIG2=TERM' TERM; trap '[ -n "$SIG2" ] || SIG2=HUP' HUP; trap '[ -n "$SIG2" ] || SIG2=INT' INT; fi
  obj=$(cascade_obj "$rc")
  trap '' TERM HUP INT
  if [ -n "$SIG2" ] && [ -z "$SIG" ]; then SIG=$SIG2; case "$SIG2" in TERM) rc=143 ;; HUP) rc=129 ;; *) rc=130 ;; esac; obj=$(cascade_obj "$rc"); fi
  printf '%s\n' "$obj" >&3
  exit "$rc"
}
# one PR's row, built as a JSON object at once (jq -c: one line), so a lane or a title cannot shift a field or add a
# row; the @tsv-escaped fields (branch, base, title) are decoded; the lane is the caller's own text. Only under --json.
row() {
  [ "$JSON" = 1 ] || return 0
  ROWJ+=$(jq -nc --arg pr "$pr" --arg lane "$lane" --arg o "$1" --arg sha "${headsha:-}" --arg branch "${branch:-}" --arg base "${base:-}" \
            --arg title "${title:-}" "$JQDEFS"'{pr: ($pr | n), lane: ($lane | s), outcome: $o, sha: ($sha | s),
            branch: ($branch | untsv | s), base: ($base | untsv | s), title: ($title | untsv | s)}' 2>/dev/null)$'\n' || ROWFAIL=1
}
json_sig() {   # <name> <128+n>: TERM, HUP or INT under --json, until the emitter records them itself
  # The emitter is called here, not left to the EXIT trap: bash never starts that trap a second time, so an exit from a
  # signal that lands as it begins would print nothing.
  trap '' TERM HUP INT; trap - EXIT
  SIG=$1; cascade_json "$2"
}
mrow() { if [ "$mres" = true ]; then row merged; else UNK=$((UNK + 1)); row unknown; fi; }   # pr-merge.sh said merged (exit 0 or 5)
if [ "$JSON" = 1 ]; then
  jq -n 1 >/dev/null 2>&1 || { echo "cascade: --json needs a working jq; nothing was read or merged" >&2; cascade_fallback 6 no_jq; exit 6; }
  exec 3>&1 1>&2; trap 'cascade_json $?' EXIT
  # TERM, HUP, INT (xreview r2): bash can run the EXIT trap with the LAST command's status, so an interrupted run could
  # report success. json_sig records the signal and calls the one emitter with 128+n.
  for s in TERM:143 HUP:129 INT:130; do trap "json_sig ${s%:*} ${s#*:}" "${s%:*}"; done
fi
declare -A LG_RC=() LG_SUITE=() LG_SHA=() LG_RAN=()
# lg_kv <value>: split "<pr>=<rest>" into KV_PR and KV_VAL; the PR a positive number with no leading zero
lg_kv() {
  case "$1" in *=*) ;; *) usage ;; esac
  KV_PR="${1%%=*}"; KV_VAL="${1#*=}"
  [[ "$KV_PR" =~ ^[1-9][0-9]*$ ]] || usage
}
while [ $# -gt 0 ]; do
  case "$1" in
    --json)          shift ;;
    --gate-rc)       [ $# -ge 2 ] || usage; lg_kv "$2"; shift 2
                     [ -z "${LG_RC[$KV_PR]+x}" ] || usage                       # once per PR
                     [ "$KV_VAL" = 0 ] || { echo "cascade: --gate-rc $KV_PR=$KV_VAL is not a pass; a failing local gate does not merge" >&2; exit 2; }
                     LG_RC[$KV_PR]=0 ;;
    --suite)         [ $# -ge 2 ] || usage; lg_kv "$2"; shift 2
                     [ -z "${LG_SUITE[$KV_PR]+x}" ] || usage
                     case "$KV_VAL" in ''|-*|*$'\n'*|*$'\r'*) usage ;; esac    # a command: never empty, a flag, or two lines
                     [[ "$KV_VAL" =~ ^[[:space:]]*$ ]] && usage                 # never blank
                     LG_SUITE[$KV_PR]="$KV_VAL" ;;
    --suite-sha)     [ $# -ge 2 ] || usage; lg_kv "$2"; shift 2
                     [ -z "${LG_SHA[$KV_PR]+x}" ] || usage
                     [[ "$KV_VAL" =~ ^[0-9a-fA-F]{40}$ ]] || usage              # the full sha, as pr-merge.sh asks
                     LG_SHA[$KV_PR]="${KV_VAL,,}" ;;
    --ran-on)        [ $# -ge 2 ] || usage; lg_kv "$2"; shift 2
                     [ -z "${LG_RAN[$KV_PR]+x}" ] || usage
                     [[ "$KV_VAL" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || usage   # pr-merge.sh's own rule
                     LG_RAN[$KV_PR]="$KV_VAL" ;;
    --dry-run)       DRY=1; shift ;;
    --delete-branch) DELETE=1; shift ;;
    --rebase)        REBASE=1; shift ;;
    --allow-no-ci)   ALLOW_NO_CI="${2:-}"; [ -n "$ALLOW_NO_CI" ] || usage
                     case "$ALLOW_NO_CI" in -*) usage ;; esac; shift 2 ;;
    --repo-path)     REPO_PATH="${2:-}"; shift 2 || usage ;;
    --post-rebase)   POST_REBASE="${2:-}"; shift 2 || usage ;;
    -h|--help)       usage ;;
    --) shift; break ;;
    -*) usage ;;
    *)  break ;;
  esac
done
[ $# -ge 2 ] || usage
repo="$1"; shift
case "$repo" in */*) ;; *) usage ;; esac
# the pass-through, checked before any API call: each named PR is in the queue, and its line is whole
declare -A INQ=()
for spec in "$@"; do INQ[${spec%%:*}]=1; done
for p in "${!LG_RC[@]}" "${!LG_SUITE[@]}" "${!LG_SHA[@]}" "${!LG_RAN[@]}"; do
  [ -n "${INQ[$p]+x}" ] || { echo "cascade: a local-gate line names #$p, which is not in the queue" >&2; usage; }
  [ -n "${LG_RC[$p]+x}" ] && [ -n "${LG_SUITE[$p]+x}" ] && [ -n "${LG_SHA[$p]+x}" ] \
    || { echo "cascade: #$p needs --gate-rc $p=0, --suite $p=<cmd> and --suite-sha $p=<the head it ran on> (a part of them is not a gate line)" >&2; usage; }
done

hr() { echo "────────────────────────────────────────────────────────────"; }

merged_count=0; total=$#
for spec in "$@"; do
  pr="${spec%%:*}"; lane=""
  case "$spec" in *:*) lane="${spec#*:}" ;; esac
  case "$pr" in ''|*[!0-9]*) echo "bad PR spec: $spec" >&2; exit 2 ;; esac
  CUR=$pr; behind=""; basesha=""; state=""; merged=""; branch=""; base=""; headsha=""; title=""   # nothing of the last PR

  hr
  meta=$("$GH" api "repos/$repo/pulls/$pr" \
          --jq '[.state, (.merged|tostring), .head.ref, .base.ref, .head.sha, .title] | @tsv' 2>/dev/null) \
    || { R=pr_unreadable; echo "CASCADE STOPPED: cannot read $repo#$pr"; exit 3; }
  IFS=$'\t' read -r state merged branch base headsha title <<< "$meta"

  if [ "$merged" = "true" ]; then
    echo "SKIP $repo#$pr — already merged ($title)"; row already_merged
    merged_count=$((merged_count + 1))
    continue
  fi
  if [ "$state" != "open" ]; then
    R=not_open; echo "CASCADE STOPPED: $repo#$pr is $state, not open"
    exit 3
  fi
  echo "NEXT: $repo#$pr  $title"
  echo "  head $branch @ ${headsha:0:8} → base $base"

  # ── is it behind base? compare/<base>...<head>: behind_by > 0 means a merge
  #    has landed since this branch was cut, so it must rebase before it can be
  #    trusted green (its CI ran against the old base).
  behind=$("$GH" api "repos/$repo/compare/$base...$branch" --jq '.behind_by' 2>/dev/null || echo "")
  # Validate as a NUMBER, not just as non-empty. jq prints a missing field as the
  # literal string "null", which passes -z, and then `[ "null" -gt 0 ]` is a bash
  # ERROR (exit 2) that the `if` reads as false — so "I could not tell" silently
  # became "up to date" and the cascade merged an unrebased PR. That is the
  # fail-open direction on the one question this script exists to answer.
  case "$behind" in
    ''|*[!0-9]*)
      R=behind_unknown; echo "CASCADE STOPPED: cannot determine how far $branch is behind $base (got '${behind:-<empty>}')"
      exit 3 ;;
  esac

  if [ "$behind" -gt 0 ]; then
    basesha=$("$GH" api "repos/$repo/commits/$base" --jq '.sha' 2>/dev/null || echo "")
    echo "  BEHIND $base by $behind commit(s) — must rebase before merging."
    if [ "$REBASE" -eq 1 ]; then
      wt=$(git -C "$REPO_PATH" worktree list --porcelain 2>/dev/null \
            | awk -v b="refs/heads/$branch" '/^worktree /{w=$2} /^branch /{if ($2==b) print w}' | head -1)
      [ -n "$wt" ] || { R=no_worktree; echo "  CASCADE STOPPED: no worktree in $REPO_PATH holds branch $branch"; exit 1; }
      echo "  rebasing in $wt"
      git -C "$wt" fetch origin --quiet || { R=fetch_failed; echo "  CASCADE STOPPED: fetch failed"; exit 1; }
      if ! git -C "$wt" rebase "origin/$base"; then
        git -C "$wt" rebase --abort 2>/dev/null || true
        R=rebase_conflict; echo "  CASCADE STOPPED: rebase of $branch onto origin/$base conflicts — hand it to the lane"
        exit 1
      fi
      if [ -n "$POST_REBASE" ]; then
        echo "  post-rebase: $POST_REBASE"
        ( cd "$wt" && eval "$POST_REBASE" ) || { R=post_rebase_failed; echo "  CASCADE STOPPED: post-rebase command failed"; exit 1; }
      fi
      R=rebased_push_needed; echo "  rebased. Push it, let CI run, then re-run this cascade:"
      echo "      git -C $wt push --force-with-lease origin $branch"
      exit 1
    fi
    echo ""
    R=rebase_needed; echo "  ACTION — send this to ${lane:-the lane that owns $branch}:"
    echo "      go #$pr ${basesha:0:8}"
    echo "  (rebase onto $base @ ${basesha:0:8}, rebuild the docs commit with the NEW code sha,"
    echo "   push, reply \"pushed\" — then re-run this cascade. Do not wait on CI here.)"
    exit 1
  fi

  # the suite ran at one commit; it says nothing about another
  if [ -n "${LG_SHA[$pr]+x}" ] && [ "${LG_SHA[$pr]}" != "$headsha" ]; then
    echo "  CASCADE STOPPED at $repo#$pr: the suite ran at ${LG_SHA[$pr]}, the head is $headsha."
    echo "  Run it again at the head, then re-run with --suite-sha $pr=$headsha"
    exit 2
  fi

  echo "  up to date with $base — gating (REST, one shot, no polling)"
  grc=0; bash "$GATE" "$repo" "$pr" || grc=$?
  case "$grc" in
    0) ;;
    4)
      # No check runs AT ALL. "Re-run later" is advice that can never come true
      # here — there is nothing to wait for. Say what is actually true, and make
      # the override a deliberate act that records who vouched for it.
      if [ -n "$ALLOW_NO_CI" ]; then
        echo "  no check runs on this repo — proceeding under --allow-no-ci: $ALLOW_NO_CI"
      else
        R=no_ci; echo "  CASCADE STOPPED at $repo#$pr — the repo has no check runs at all (no CI configured)."
        echo "  Nothing will ever turn green here. Gate on the local suite + review, then re-run with:"
        echo "      --allow-no-ci \"<who reviewed it, and what they ran>\""
        exit 3
      fi ;;
    *)
      R=not_green; echo "  CASCADE STOPPED at $repo#$pr — not green (or still running). Re-run later; merged PRs are skipped."
      exit 3 ;;
  esac

  if [ "$DRY" -eq 1 ]; then
    echo "  DRY RUN: would merge $repo#$pr"; row would_merge
    [ -n "${LG_SUITE[$pr]+x}" ] || echo "    (the real run stops here without --gate-rc $pr=0 --suite \"$pr=<cmd>\" --suite-sha $pr=$headsha)"
    merged_count=$((merged_count + 1))
    continue
  fi

  # --gated-sha: this exact head was just cleared above, so pr-merge re-gates
  # only if it moved. Saves a round trip AND closes the force-push race.
  margs=(--gated-sha "$headsha")
  # the local suite line for this PR alone (pr-merge.sh needs it on every PR)
  if [ -n "${LG_SUITE[$pr]+x}" ]; then
    margs+=(--gate-rc 0 --suite "${LG_SUITE[$pr]}")
    [ -n "${LG_RAN[$pr]+x}" ] && margs+=(--ran-on "${LG_RAN[$pr]}")
  fi
  [ "$DELETE" -eq 1 ] && margs+=(--delete-branch)
  INFLIGHT=merge   # until pr-merge's exit code is read, a signal leaves this PR's merge unknown (--json)
  mrc=0; mres=true
  if [ "$JSON" = 1 ]; then
    # pr-merge's own object says whether it merged: true, false, or unknown (null, or no object at all)
    mobj=$(bash "$MERGE" --json "${margs[@]}" "$repo" "$pr") || mrc=$?
    mres=$(printf '%s' "$mobj" | jq -r 'if .tool == "pr-merge" and (.merged | type) == "boolean" then .merged else "unknown" end' 2>/dev/null)
    [ -n "$mres" ] || mres=unknown
  else bash "$MERGE" "${margs[@]}" "$repo" "$pr" || mrc=$?; fi
  INFLIGHT=""
  if [ "$mrc" -eq 2 ]; then
    # pr-merge.sh refused the call itself: --gated-sha without the suite line
    R=merge_call_refused; echo "  CASCADE STOPPED at $repo#$pr: pr-merge.sh refused the call (exit 2)."
    [ -n "${LG_SUITE[$pr]+x}" ] \
      || echo "  Run the full suite at ${headsha:0:8}, then re-run with: --gate-rc $pr=0 --suite \"$pr=<the full suite command>\" --suite-sha $pr=$headsha [--ran-on $pr=HOST]"
    exit 2
  elif [ "$mrc" -eq 5 ]; then   # merged; a PR stacked on its branch could not be retargeted, so the branch was kept
    merged_count=$((merged_count + 1)); mrow; R=branch_kept
    echo "  CASCADE STOPPED: $repo#$pr merged, but its branch was kept (see above). Fix that, then re-run."
    exit 3
  elif [ "$mrc" -ne 0 ]; then
    case "$JSON $mres" in
      "1 unknown") R=merge_result_unknown; row unknown ;;
      "1 true") R=interrupted_after_merge; merged_count=$((merged_count + 1)); row merged ;;   # merged, then ended early
      *) R=merge_failed ;;
    esac
    echo "  CASCADE STOPPED: merge of $repo#$pr failed"
    exit 3
  fi
  merged_count=$((merged_count + 1)); mrow
done

hr
newsha=$("$GH" api "repos/$repo/commits/HEAD" --jq '.sha' 2>/dev/null || echo "")
echo "CASCADE COMPLETE: $merged_count/$total merged. default branch head: ${newsha:0:8}"
exit 0
