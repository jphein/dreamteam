#!/usr/bin/env bash
# dreamteam — cascade.sh [opts] <owner/repo> <pr>[:<lane>] [<pr>[:<lane>] …]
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
# EXIT CODES
#   0  every PR in the queue is merged
#   1  stopped: the next PR needs a rebase (a lane must act, or re-run --rebase)
#   2  usage error (also: pr-merge.sh refused the call as a usage error, e.g. a
#      PR without its local-gate line; or the line's --suite-sha
#      is not the PR's head)
#   3  stopped: a PR is not green, its merge was rejected, or it merged but --delete-branch had to keep its branch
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
declare -A LG_RC=() LG_SUITE=() LG_SHA=() LG_RAN=()
# lg_kv <value>: split "<pr>=<rest>" into KV_PR and KV_VAL; the PR a positive number with no leading zero
lg_kv() {
  case "$1" in *=*) ;; *) usage ;; esac
  KV_PR="${1%%=*}"; KV_VAL="${1#*=}"
  [[ "$KV_PR" =~ ^[1-9][0-9]*$ ]] || usage
}
while [ $# -gt 0 ]; do
  case "$1" in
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

  hr
  meta=$("$GH" api "repos/$repo/pulls/$pr" \
          --jq '[.state, (.merged|tostring), .head.ref, .base.ref, .head.sha, .title] | @tsv' 2>/dev/null) \
    || { echo "CASCADE STOPPED: cannot read $repo#$pr"; exit 3; }
  IFS=$'\t' read -r state merged branch base headsha title <<< "$meta"

  if [ "$merged" = "true" ]; then
    echo "SKIP $repo#$pr — already merged ($title)"
    merged_count=$((merged_count + 1))
    continue
  fi
  if [ "$state" != "open" ]; then
    echo "CASCADE STOPPED: $repo#$pr is $state, not open"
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
      echo "CASCADE STOPPED: cannot determine how far $branch is behind $base (got '${behind:-<empty>}')"
      exit 3 ;;
  esac

  if [ "$behind" -gt 0 ]; then
    basesha=$("$GH" api "repos/$repo/commits/$base" --jq '.sha' 2>/dev/null || echo "")
    echo "  BEHIND $base by $behind commit(s) — must rebase before merging."
    if [ "$REBASE" -eq 1 ]; then
      wt=$(git -C "$REPO_PATH" worktree list --porcelain 2>/dev/null \
            | awk -v b="refs/heads/$branch" '/^worktree /{w=$2} /^branch /{if ($2==b) print w}' | head -1)
      [ -n "$wt" ] || { echo "  CASCADE STOPPED: no worktree in $REPO_PATH holds branch $branch"; exit 1; }
      echo "  rebasing in $wt"
      git -C "$wt" fetch origin --quiet || { echo "  CASCADE STOPPED: fetch failed"; exit 1; }
      if ! git -C "$wt" rebase "origin/$base"; then
        git -C "$wt" rebase --abort 2>/dev/null || true
        echo "  CASCADE STOPPED: rebase of $branch onto origin/$base conflicts — hand it to the lane"
        exit 1
      fi
      if [ -n "$POST_REBASE" ]; then
        echo "  post-rebase: $POST_REBASE"
        ( cd "$wt" && eval "$POST_REBASE" ) || { echo "  CASCADE STOPPED: post-rebase command failed"; exit 1; }
      fi
      echo "  rebased. Push it, let CI run, then re-run this cascade:"
      echo "      git -C $wt push --force-with-lease origin $branch"
      exit 1
    fi
    echo ""
    echo "  ACTION — send this to ${lane:-the lane that owns $branch}:"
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
        echo "  CASCADE STOPPED at $repo#$pr — the repo has no check runs at all (no CI configured)."
        echo "  Nothing will ever turn green here. Gate on the local suite + review, then re-run with:"
        echo "      --allow-no-ci \"<who reviewed it, and what they ran>\""
        exit 3
      fi ;;
    *)
      echo "  CASCADE STOPPED at $repo#$pr — not green (or still running). Re-run later; merged PRs are skipped."
      exit 3 ;;
  esac

  if [ "$DRY" -eq 1 ]; then
    echo "  DRY RUN: would merge $repo#$pr"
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
  mrc=0; bash "$MERGE" "${margs[@]}" "$repo" "$pr" || mrc=$?
  if [ "$mrc" -eq 2 ]; then
    # pr-merge.sh refused the call itself: --gated-sha without the suite line
    echo "  CASCADE STOPPED at $repo#$pr: pr-merge.sh refused the call (exit 2)."
    [ -n "${LG_SUITE[$pr]+x}" ] \
      || echo "  Run the full suite at ${headsha:0:8}, then re-run with: --gate-rc $pr=0 --suite \"$pr=<the full suite command>\" --suite-sha $pr=$headsha [--ran-on $pr=HOST]"
    exit 2
  elif [ "$mrc" -eq 5 ]; then   # merged; a PR stacked on its branch could not be retargeted, so the branch was kept
    echo "  CASCADE STOPPED: $repo#$pr merged, but its branch was kept (see above). Fix that, then re-run."
    exit 3
  elif [ "$mrc" -ne 0 ]; then
    echo "  CASCADE STOPPED: merge of $repo#$pr failed"
    exit 3
  fi
  merged_count=$((merged_count + 1))
done

hr
newsha=$("$GH" api "repos/$repo/commits/HEAD" --jq '.sha' 2>/dev/null || echo "")
echo "CASCADE COMPLETE: $merged_count/$total merged. default branch head: ${newsha:0:8}"
exit 0
