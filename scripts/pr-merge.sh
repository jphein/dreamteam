#!/usr/bin/env bash
# dreamteam — pr-merge.sh [--dry-run] [--delete-branch] [--merged-by FILE] [--gated-sha <sha> --gate-rc 0 --suite <cmd>] [--method squash|merge] <owner/repo> <pr>
#
# Squash-merge (or, with --method merge, merge-commit) a PR via REST, but only after pr-gate.sh says it is green.
# REST, not GraphQL, for the reason in pr-gate.sh's header.
#
# Prints the NEW head sha of the base branch on success — the cascade needs it,
# and so does the next lane's rebase instruction ("go #N <sha>").
#
# ⚠️ WHY --delete-branch IS OPT-IN (measured, 2026-09-11)
#   A squash merge creates a NEW commit on main; the PR's branch sha is never
#   an ancestor of main afterwards. memorypalace's docs/fork-changes.yaml cites
#   that branch sha, and check-docs asserts every cited sha resolves. It does
#   resolve — but only while the branch ref still exists. Deleting the merged
#   branch is what finally breaks `check-docs` on main, at a moment with no
#   visible connection to the change that caused it. Two entries were already in
#   that state when this was found. So deletion is a deliberate act here, not a
#   default, and the cascade will remind you.
#
# --delete-branch and STACKED PRs (friction row 2026-12-26 22:27, esp32c6-watch #137/#139): deleting a ref through the
#   API CLOSES every open PR based on it; GitHub does not retarget them. So before the delete, each open PR whose base is
#   this branch gets the merged PR's base by PATCH, and its answer must name that base. When the list cannot be read or
#   one PATCH fails, the branch is kept, the PR is named, and the exit is 5 (the merge itself stands). Limit: a PR opened
#   on the branch between the list and the delete is not seen.
#
# --gated-sha <sha>: the caller (cascade.sh) already gated this exact head, so
#   skip the duplicate gate — but ONLY if the head is still that sha. A plain
#   "trust me, it's green" flag would merge straight through a force-push landed
#   between the caller's gate and this merge; comparing the sha closes that race
#   AND saves a check-runs round trip, so it is both cheaper and safer than the
#   double gate it replaces. It must be the FULL 40-hex sha (either case): anything shorter or longer is a usage error
#   (exit 2) before any API call (friction row 2026-11-10 22:5x: a 7-char sha reached GitHub's sha guard, which
#   refused it with a 422, and the job that printed the refusal exited 0).
#   It skips the CI gate, never the stamp: the head must also carry Sen's stamp (below), or nothing merges (Flow
#   696adf23, dt#635 12:40: a --gated-sha merge went through with no stamp, "gate skipped: caller already cleared").
#   It always needs the gate's result with it: --gate-rc 0 --suite <cmd>, on every PR, sensitive path or not (Sen
#   2026-12-27 15:52, Flow fb20a266: a PR merged with one suite red, disclosed but tracked nowhere; before that only a
#   sensitive PR needed it, Flow 343a0ea8). Without both: exit 2 before any API call, naming the allowed form.
#   --suite none is for a docs-only PR with no executable file, and still needs --gate-rc 0: every changed path, a
#   rename's old one too, is documentation (DOCS_RE below) on no sensitive path, and what the head's git tree holds
#   there is a plain file (mode 100644). Anything else with --suite none is exit 2, the offending paths named; a tree
#   that cannot be read whole is exit 3. "none.", "none (docs only)" and the like are held to the same; over 300
#   changed files it is always exit 2.
#   On a PR that touches a sensitive path (SENSITIVE_RE below) --gated-sha must also BE the head: a head that moved since
#   the suite is exit 2 with both shas named, never a CI re-gate (Flow 08af72fa).
#
# The merge counts only when the API says so: a non-zero exit of the merge call, or an answer without merged:true,
#   exits 3 and prints what GitHub said (same row). The head sha read from the API is that call's sha guard, so it
#   must be 40 hex too (exit 3).
#
# --method squash|merge (default squash; friction row 2026-12-15 21:56): `merge` keeps a merge commit, for a repo whose
#   history must show its branches (teamclaude's upstream-sync merges). Anything else, rebase included, is a usage
#   error before any API call. The method is named in the DRY RUN and MERGED lines, which callers quote on the PR.
#
# --merged-by FILE (lead 2026-12-25): after a merge, post FILE as a PR comment, only when the PR itself reads
#   .merged true (never merge_commit_sha, which open PRs carry too). --delete-branch asks the same, and also needs
#   the branch still at the gated head (--gated-sha, else the head merged); otherwise the branch is kept.
#
# ONE MERGER PER REPO (practice 11 of docs/MANAGEMENT.md, pending as dreamteam#868; Flow 54bd268f): a repo merges only
#   when the calling lane (AGENT_MAIL_FROM) is the lane scripts/mergers.conf names for it, checked on the argument
#   before any API call and on the PR's .base.repo.full_name; anyone else, or a repo with no line, is exit 7. An
#   unreadable, empty or malformed map is exit 3. A guardrail against an honest mistake, not an authorization (below).
#
# Before the merge call it waits, at most 30 s, while GitHub is still computing whether the PR can merge.
#
# --gate-rc N --suite "<cmd>" [--ran-on HOST] (Sen 2026-12-18 13:2x, Flow c417a47f): the caller's LOCAL gate at
#   --gated-sha passed (N must be 0) by running <cmd>, on HOST if it ran elsewhere (serialhub under heavy-run). After the
#   merge, the commit the merge API returns gets a "local-gate" commit status through local-gate-status.sh, so a repo
#   without Actions carries a gate line on its default branch (CHECK ci-master reads it). Posted ONLY when the gated
#   shortcut was taken (head == --gated-sha): a head that moved re-gates by CI, and the local gate was of another sha.
#   And only when the commit the merge created has the gated head's TREE (xreview #496 r1 #1): if the base moved after
#   the gate, the merged content is not what was gated, and nothing is posted. Both flags, with --gated-sha
#   and only with it; each at most once; --gate-rc must be 0 where it is read. The suite is the caller's attestation of
#   what it ran (pr-merge.sh does not run or check it); it must name a command (not blank). A failed post never
#   undoes the merge: exit 0 and a line "LOCAL-GATE NOT POSTED" on stderr with a shell-quoted command to post it by
#   hand, or the steps when the merge answer named no commit (the missing line shows up in ci-master's count).
#
# EXIT CODES
#   0  merged (or, with --dry-run, would merge)
#   1  not merged — the gate said no
#   2  usage error (also --gated-sha without --gate-rc 0 --suite; --suite none on a PR that is not docs only;
#      on a sensitive PR, once its file list is read, a --gated-sha that is not the head)
#   3  cannot read the PR / merge call rejected by the API / the head moved during the run (a dry run reads it last)
#   4  not merged — no Sen stamp at the head (at the first read, or at the second one just before the merge)
#   5  MERGED, but --delete-branch kept the branch: a PR stacked on it could not be retargeted (or the list not read)
#   7  not merged — the caller is not the repo's merger, or the repo has no merger listed (ONE MERGER PER REPO)
# --check-merger runs only that check (the argument, then the PR's full name) and exits 0 when the caller is the merger,
#   7 when not, 3 when the map or the PR cannot be read; nothing else is read or merged. A workflow whose agents merge
#   with `gh pr merge` themselves runs it first (workflows/merge-cascade.js, workflows/overnight.js).
#   22 not merged — the PR's base is not the repo's default branch and --allow-base does not name it (below)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="${DREAMTEAM_GH:-gh}"
GATE="${DREAMTEAM_PR_GATE:-$HERE/pr-gate.sh}"
LGS="${DREAMTEAM_LOCAL_GATE_STATUS:-$HERE/local-gate-status.sh}"
usage() { echo "usage: pr-merge.sh [--check-merger] [--dry-run] [--delete-branch] [--merged-by FILE] [--gated-sha <sha> --gate-rc 0 --suite <cmd> [--ran-on HOST]] [--method squash|merge] [--allow-base REF] <owner/repo> <pr>" >&2; exit 2; }
CHECK_MERGER=0; DRY=0; DELETE=0; GATED_SHA=""; METHOD=squash; GATE_RC=""; SUITE=""; RAN_ON=""; HAS_RC=0; HAS_SUITE=0; HAS_RAN=0; MERGED_BY=""; ALLOW_BASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check-merger)  CHECK_MERGER=1; shift ;;   # the merger check alone (both names), then exit 0: for a merge made elsewhere
    --dry-run)       DRY=1; shift ;;
    --delete-branch) DELETE=1; shift ;;
    --merged-by)     [ $# -ge 2 ] && [ -z "$MERGED_BY" ] || usage; MERGED_BY="$2"; shift 2
                     [ -f "$MERGED_BY" ] && [ -r "$MERGED_BY" ] && [ -s "$MERGED_BY" ] \
                       || { echo "pr-merge.sh: --merged-by needs a readable, non-empty file (got '$MERGED_BY')" >&2; usage; } ;;
    --gated-sha)     [ $# -ge 2 ] || usage; GATED_SHA="$2"; shift 2
                     # a sha, never the next flag: `--gated-sha --dry-run` must not eat --dry-run (xreview #471 r1)
                     # (any other value that is not the head just re-gates, below)
                     case "$GATED_SHA" in ''|-*) usage ;; esac
                     # the full sha only (friction row 2026-11-10 22:5x); upper case is the same sha
                     [[ "$GATED_SHA" =~ ^[0-9a-fA-F]{40}$ ]] || { echo "pr-merge.sh: --gated-sha needs the full 40-hex head sha (got ${#GATED_SHA} chars: '${GATED_SHA:0:48}')" >&2; usage; }
                     GATED_SHA=${GATED_SHA,,} ;;
    --method)        [ $# -ge 2 ] || usage; METHOD="$2"; shift 2
                     case "$METHOD" in squash|merge) ;; *) usage ;; esac ;;
    --gate-rc)       [ $# -ge 2 ] && [ "$HAS_RC" = 0 ] || usage; GATE_RC="$2"; HAS_RC=1; shift 2   # once (r1 #3)
                     case "$GATE_RC" in ''|*[!0-9]*) usage ;; esac
                     [ "$GATE_RC" = 0 ] || { echo "pr-merge: --gate-rc $GATE_RC is not a pass; a failing local gate does not merge" >&2; exit 2; } ;;
    --suite)         [ $# -ge 2 ] && [ "$HAS_SUITE" = 0 ] || usage; SUITE="$2"; HAS_SUITE=1; shift 2
                     case "$SUITE" in ''|-*) usage ;; esac      # never the next flag, never empty
                     [[ "$SUITE" =~ ^[[:space:]]*$ ]] && usage  # never blank (r1 #4)
                     case "$SUITE" in *$'\n'*|*$'\r'*) usage ;; esac ;;
    --ran-on)        [ $# -ge 2 ] && [ "$HAS_RAN" = 0 ] || usage; RAN_ON="$2"; HAS_RAN=1; shift 2
                     [[ "$RAN_ON" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || usage ;;
    --allow-base)    [ $# -ge 2 ] && [ -z "$ALLOW_BASE" ] || usage; ALLOW_BASE="$2"; shift 2   # once; never the next flag
                     [[ "$ALLOW_BASE" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,254}$ ]] || usage ;;
    -h|--help)       usage ;;
    --) shift; break ;;
    -*) usage ;;
    *)  break ;;
  esac
done
[ $# -eq 2 ] || usage
# the local-gate report: both halves, a gated head to report on, and a PASS (a red gate never merges under a pass mark)
if [ -n "$GATED_SHA" ] && { [ "$HAS_RC" != 1 ] || [ "$HAS_SUITE" != 1 ]; }; then
  echo "NOT MERGED: --gated-sha needs the local gate's result with it, on every PR (Flow fb20a266). Run the suite at the head, then:" >&2
  echo "  $0 --gated-sha $GATED_SHA --gate-rc 0 --suite \"<the full suite command>\" [--ran-on HOST] $1 $2" >&2
  echo "  A docs-only PR with no executable file may say --suite none; it still needs --gate-rc 0." >&2
  exit 2
fi
if [ "$HAS_RC" = 1 ] || [ "$HAS_SUITE" = 1 ] || [ "$HAS_RAN" = 1 ]; then
  [ "$HAS_RC" = 1 ] && [ "$HAS_SUITE" = 1 ] && [ -n "$GATED_SHA" ] || usage
fi
repo="$1"; pr="$2"
LABEL=squash; [ "$METHOD" = merge ] && LABEL="merge commit"
# exactly owner/repo, both parts non-empty (xreview #471 r2: `/`, `o/`, `/r`, `o/r/x` reached the API)
# GitHub's owner rule: letters and digits, single hyphens between them, at most 39 (r4: o_/r; r5: o-/r, o--x/r, 40
# chars); the name: letters, digits, _ . -, at most 100.
[[ "$repo" =~ ^[A-Za-z0-9](-?[A-Za-z0-9])*/[A-Za-z0-9_.-]{1,100}$ ]] || usage
owner=${repo%%/*}; [ "${#owner}" -le 39 ] || usage   # the length counts hyphens too (r6: a-a-…a, 41 chars, passed)
# and neither part is a dot segment (xreview #471 r3: o/.. and ../r would be normalised away in the URL)
case "/$repo/" in */./*|*/../*) usage ;; esac
# a positive decimal PR number, no leading zero (r3: 0 and 000 reached the API)
case "$pr" in ''|*[!0-9]*|0*) usage ;; esac
# One merger per repo (practice 11 of docs/MANAGEMENT.md, pending as dreamteam#868; Flow 54bd268f): five merges on
#   2026-12-30 were made by a lane holding a lead stamp that was not the repo's merger. scripts/mergers.conf names one
#   merger lane per repo, and a merge goes on only when AGENT_MAIL_FROM, the calling lane's name, is that lane:
#   - anyone else, an unset or empty name included, is exit 7, the merger named; a dry run too;
#   - a repo with NO line is exit 7 too ("no merger listed"): the first merge into a new repo files its line;
#   - the check runs twice: on the <owner/repo> argument before any API call, and on the PR's .base.repo.full_name
#     from the first read, so a renamed or transferred repo (GitHub redirects the old name) is checked under the name
#     it merges under. A full name that cannot be read is exit 3;
#   - a map that cannot be read, has no entry, lists a repo twice or has a line without a lane is exit 3 for every
#     repo (fail closed). $DREAMTEAM_MERGERS replaces the map for the tests, and only with DREAMTEAM_MERGERS_TEST=1;
#     set without it, it is exit 3, never silently ignored and never a way past the check.
#   This is a GUARDRAIL against an honest mistake, not an authorization: AGENT_MAIL_FROM is set by the caller, every
#   lane holds the same GitHub credential (a plain `gh pr merge` never runs this script), and the map sits in a
#   working tree any lane can edit. An authorization needs a merge credential that differs per merger.
MAPDIR=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")   # beside the real file, through a symlinked copy too
MERGERS="$MAPDIR/mergers.conf"
if [ -n "${DREAMTEAM_MERGERS+x}" ]; then
  [ "${DREAMTEAM_MERGERS_TEST-}" = 1 ] || {
    echo "NOT MERGED: DREAMTEAM_MERGERS is set, and it replaces the merger map only in a test (DREAMTEAM_MERGERS_TEST=1). Unset it." >&2; exit 3; }
  MERGERS=$DREAMTEAM_MERGERS
fi
if ! map=$(cat -- "$MERGERS" 2>/dev/null); then
  echo "NOT MERGED: the merger map $MERGERS cannot be read (practice 11)" >&2; exit 3
fi
declare -A MERGER_OF=()
while read -r mrepo mlane mrest; do
  case "$mrepo" in ''|'#'*) continue ;; esac
  if [ -z "$mlane" ] || [ -n "$mrest" ]; then
    echo "NOT MERGED: the merger map $MERGERS has a line that is not '<owner/repo> <lane>': '$mrepo $mlane $mrest'" >&2; exit 3
  fi
  [ -z "${MERGER_OF[${mrepo,,}]+x}" ] || { echo "NOT MERGED: the merger map $MERGERS lists $mrepo twice" >&2; exit 3; }
  MERGER_OF[${mrepo,,}]=$mlane
done <<<"$map"
[ "${#MERGER_OF[@]}" -gt 0 ] || { echo "NOT MERGED: the merger map $MERGERS has no entry (truncated or swapped?): nobody merges" >&2; exit 3; }
# merger_check <owner/repo as GitHub names it>: exit 7 unless the caller is that repo's listed merger
merger_check() {
  local name=$1 m=${MERGER_OF[${1,,}]-}
  if [ -z "$m" ]; then
    echo "NOT MERGED: $name has no merger listed in scripts/mergers.conf (practice 11): add a line '$name <the owning lane>' to dreamteam's scripts/mergers.conf, a one-line PR." >&2
    exit 7
  fi
  [ "${AGENT_MAIL_FROM-}" = "$m" ] && return 0
  if [ -z "${AGENT_MAIL_FROM-}" ]; then
    echo "NOT MERGED: $name is merged by $m only (scripts/mergers.conf), and no calling lane is named (AGENT_MAIL_FROM is empty)." >&2
  else
    echo "NOT MERGED: $name is merged by $m only (scripts/mergers.conf), not by $AGENT_MAIL_FROM." >&2
  fi
  echo "  A stamp means 'ready for $m': send $m a ready line (the PR, its stamped sha, the gate and mutant evidence)." >&2
  exit 7
}
merger_check "$repo"

meta=$("$GH" api "repos/$repo/pulls/$pr" --jq '[.title, .number, .head.ref, .base.ref, .head.sha, (.base.repo.default_branch // ""), (.base.repo.full_name // "")] | @tsv' 2>/dev/null) \
  || { echo "NOT MERGED: cannot read repos/$repo/pulls/$pr" >&2; exit 3; }
IFS=$'\t' read -r title number branch base headsha default fullname <<< "$meta"
# the merger check again, under the name GitHub merges the PR under (a redirected old name was checked as itself above)
[[ "$fullname" =~ ^[A-Za-z0-9](-?[A-Za-z0-9])*/[A-Za-z0-9_.-]{1,100}$ ]] \
  || { echo "NOT MERGED: cannot read the full name of $repo#$pr's base repo (got '${fullname:0:48}'): the merger check fails closed" >&2; exit 3; }
[ "${fullname,,}" = "${repo,,}" ] || merger_check "$fullname"
# --check-merger: a merge that does not go through this script (a workflow agent's own `gh pr merge`) asks here first
if [ "$CHECK_MERGER" = 1 ]; then echo "merger check: $AGENT_MAIL_FROM is the merger of $fullname (scripts/mergers.conf)"; exit 0; fi
# the head is the merge call's sha guard: a short or odd one would be refused by GitHub, or worse, read as a prefix
[[ "$headsha" =~ ^[0-9a-f]{40}$ ]] || { echo "NOT MERGED: the head sha of $repo#$pr is not 40 hex ('${headsha:0:48}'): cannot pin the merge to it" >&2; exit 3; }

# BASE BRANCH (friction L851, Flow 83089b1a: stacked PRs were squashed into a side branch and looked merged). A PR merges
# only into the repo's default branch, read from the same PR answer (.base.repo.default_branch). A PR into another base is
# refused with exit 22, before anything else is read, unless --allow-base REF names exactly that base (once; a whole
# branch name, never a prefix). A default branch that cannot be read refuses too (exit 3, fail closed), --allow-base or not.
[[ "$default" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,254}$ ]] || { echo "NOT MERGED: cannot read the default branch of $repo (got '${default:0:48}'): the base check fails closed" >&2; exit 3; }
if [ "$base" != "$default" ] && [ "$base" != "$ALLOW_BASE" ]; then
  echo "NOT MERGED: $repo#$pr targets '$base', not the default branch '$default'; a stacked PR squashed into a side branch is not on $default. If '$base' is meant: --allow-base $base" >&2
  exit 22
fi

# SEN-STAMP GATE (Sen 2026-12-15 16:00, after claude-config#275 (vault code) and dreamteam#450 (a systemd drop-in) were
# merged on a lane's own gate; friction row 0caf645; Flow 696adf23, Sen 2026-12-23 12:4x: EVERY merge, not only a
# sensitive one, and --gated-sha included). A PR merges only when an issue comment IS a stamp, its whole text
#   sen-stamp: <sha>
# whose sha (7+ hex chars) is a prefix of the PR's current head. A new push moves the head and voids the stamp, unless
# the stamp is short and the new head starts with the same prefix (prefixes are the policy; lead-stamp posts all 40). A
# file list or comment list that cannot be read refuses too (fail closed). There is no bypass flag: the stamp is the
# bypass. A PR that touches a sensitive path (infra, security, vault, CI) is named as such in the refusal, its paths
# listed. Only comments by an OWNER or MEMBER count (696adf23: not a COLLABORATOR's). The stamp is a comment of its own
# with nothing else in it, as scripts/lead-stamp --sen-stamp posts it (xreview dt#637 r2): `sen-stamp:`, at most one
# space, the sha, then only whitespace (a trailing newline or CRLF is fine). Any other text, quote, fence, list or markup
# in the comment, before or after the line, and it does not count; no Markdown is parsed, so none can be misread (r1 had
# a line rule and a fence tracker; r2 found a lazy list continuation and multiline inline code past it). A NUL byte is
# kept as a non-hex character, never dropped. The comments answer is validated whole before anything in it is used:
# every page must be an array of objects with a string author_association and a string body, or gh exits non-zero and
# the read refuses (exit 3); a page that fails after a stamped one refuses the same way. Each page the filter checks
# prints a line "page" first and each comment as "c" + base64, and the reader takes only those two shapes: any other
# line, the one empty line of an answer with no JSON value at all included, is unreadable (exit 3; xreview dt#637 r3),
# while a page with no OWNER or MEMBER comment still prints its "page" and reads as no stamp (exit 4). Stated
# limit: a later page with no JSON value is invisible to the filter; it can only hide comments, never add a stamp.
# Renames are checked by their old path too, and the merge is pinned to the head that was checked (sha=). The comments
# are read twice: before the gate, and again just before the merge call (or a dry run's answer), with the same filter
# and failing closed the same way (r1 #3); a dry run then reads the head once more and refuses (exit 3) if it moved, and
# names the head it checked (r1 #2). The REST reads and the merge are not atomic: a stamp deleted or edited after the
# second read, or a push after a dry run's last read, is not seen by this run (a real merge is still pinned by sha=).
# THE STAMP IS SIGNED (Flow 9358f391, Sen 2026-12-29; dt#835 r1 N2): every agent posts as the same GitHub user, so an
# unsigned line proved nothing about who wrote it and any lane could stamp its own PR with plain gh. A stamp counts
# only as the two lines scripts/lead-stamp --sen-stamp posts, and nothing else in the comment:
#   sen-stamp: <the head's full sha40>
#   sen-stamp-sig: v1 <token>
# the token an SSHSIG (ssh-keygen -Y, namespace sen-stamp, principal lead-stamp@realm) over the exact bytes
# "sen-stamp v1 <owner/repo, lower-cased>#<N> <sha40>", verified against $DREAMTEAM_STAMP_SIGNERS (default
# scripts/lead-stamp.allowed_signers beside this script: the PUBLIC half of the lead's key; the private key lives on the
# lead host only). A signature for another key, PR, repo or sha does not count. That file missing, unreadable or with
# no key line fails closed (exit 3). An unsigned "sen-stamp: <sha>" (the old form) never counts; the refusal names it.
# The prefix rule above is the old form's: a signed stamp names the full head.
# Limit, stated: every session runs as the same Unix user, so whoever sets out to forge can read the key on the lead
# host, or point this script at another signers file; the signature stops the accident and leaves evidence (the same
# limit as lead-stamp's). Merges that do not go through this script (a cron's own `gh pr merge` of a data refresh)
# are outside it.
SENSITIVE_RE='(^|/)systemd/|\.(service|timer|socket|mount|path)$|(^|/)(hooks?)/|(^|/)scripts/vault|(^|/)vault[^/]*\.(sh|py)$|(^|/)\.github/(workflows|actions)/|(^|/)\.env($|\.)|(^|/)Caddyfile|(^|/)docker-compose[^/]*\.ya?ml$|\.tf$|(^|/)sudoers|(^|/)settings(\.local)?\.json$|(^|/)scripts/host/|(^|/)(secret|credential)[^/]*$'
SENSITIVE_RE="$SENSITIVE_RE|(^|/)scripts/(pr-merge|pr-gate|cascade)\.sh\$|(^|/)tests/test-pr-merge-stamp\.sh\$|(^|/)scripts/lead-stamp\.allowed_signers\$"   # the enforcement scripts protect themselves (xreview #457 r2)
# Repo-scoped paths (Flow 6ea8e0bf, Sen 2026-12-19 20:2x option B, 20:3x go/ only). In jphein/lexicon.realm.watch every
# change under go/ is a schema/validator path: the validator and the schema, and the catalog loaders the validator
# depends on (a file-name filter would miss those and any renamed file). Every merge through this script needs a stamp
# anyway (Flow 696adf23, above); what this entry adds is that such a PR is named for what it is: its go/ paths are listed
# in the refusal and counted on the stamp line, so the stamp is asked for a schema change, not for a plain one. No
# catalog/ path is one: catalog data stays on its own gate by Sen's ruling (a stack or owner change, which is catalog
# data, is the lane's own ask to Sen). Scoped to that repo only, its name compared case-folded (GitHub names are
# case-insensitive): a bare go/ here would hit every repo.
LEXICON_RE='^go/'
if [ "${repo,,}" = jphein/lexicon.realm.watch ]; then SENSITIVE_RE="$SENSITIVE_RE|$LEXICON_RE"; fi
# the file list: up to 300 changed files it is the diff of THAT head against the base (compare by sha: a push-and-restore between the
# metadata read and this read cannot show another revision; the compare endpoint lists at most 300 files). Above 300 the PR files endpoint
# is the only complete list (3000 cap), and the head is re-read afterwards and must not have moved. Over 3000, or any unreadable answer,
# refuses (xreview #457 r1-r3).
read_nchanged() {
nchanged=$("$GH" api "repos/$repo/pulls/$pr" --jq '.changed_files' 2>/dev/null) \
  || { echo "NOT MERGED: cannot read changed_files of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }
case "$nchanged" in ''|*[!0-9]*) echo "NOT MERGED: changed_files of $repo#$pr is not a number (fails closed)" >&2; exit 3 ;; esac
[ "$nchanged" -le 3000 ] || { echo "NOT MERGED: $repo#$pr changes $nchanged files, over the 3000 the API lists: the stamp gate cannot see them all" >&2; exit 3; }
}
# why gh refused, for the refusal line: its first stderr line, control characters turned to spaces, at most 200 chars (friction
# L844, Flow c55f3ece: a rate limit, a 404 and a bad token all read "cannot read the file list"). Still fail closed.
lerr_f=$(mktemp "${TMPDIR:-/tmp}/pr-merge.XXXXXX") || { echo "NOT MERGED: cannot make a temp file for the file list read (fails closed)" >&2; exit 3; }
# every exit from here to its removal below removes it too: the refresh added exits in this window and each one left a
# pr-merge.XXXXXX behind (cb11, 2026-12-29). The trap ends where the file does.
trap 'rm -f -- "$lerr_f"' EXIT
lerr() { local w; w=$(head -n 1 "$lerr_f" 2>/dev/null | tr -c '[:print:]' ' ' | cut -c1-200 | sed 's/ *$//'); rm -f "$lerr_f"; [ -n "${w// /}" ] && printf ': %s' "$w"; return 0; }
# read_files: sets $files, or returns 1 when the compare (up to 300 files) is not a file array of exactly $nchanged
# named files; the caller decides. Over 300 it refuses by itself, as before.
read_files() {
if [ "$nchanged" -le 300 ]; then
  # ONE request, validated and read by one jq program (xreview #585 r1+r2). The compare endpoint lists the whole
  # diff (at most 300 files) on its first page; --paginate pages the COMMITS, and a later page carries no .files
  # (eyeplus#7, 163 commits, 2026-12-21: '.files[]' errored there and the gate failed closed on a 46-file PR), so it is
  # not paginated. The answer must be a file array of exactly the PR's changed_files, each entry an object with a
  # non-empty string filename (and previous_filename, when present, a non-empty string); any other shape is a jq
  # error and refuses. A probe and a second read would be two answers: the one validated must be the one used.
  files=$("$GH" api "repos/$repo/compare/$base...$headsha" --jq "if (.files|type) == \"array\" and (.files|length) == $nchanged and all(.files[]; type == \"object\" and (.filename|type) == \"string\" and (.filename|length) > 0 and ((has(\"previous_filename\") | not) or ((.previous_filename|type) == \"string\" and (.previous_filename|length) > 0))) then (.files[] | .filename, (.previous_filename // empty)) else error(\"the compare is not a file array of $nchanged named files\") end" 2>"$lerr_f") \
    || return 1
else
  files=$("$GH" api --paginate "repos/$repo/pulls/$pr/files" --jq '.[] | .filename, (.previous_filename // empty)' 2>"$lerr_f") \
    || { echo "NOT MERGED: cannot read the file list of $repo#$pr (the stamp gate fails closed)$(lerr)" >&2; exit 3; }
  head2=$("$GH" api "repos/$repo/pulls/$pr" --jq '.head.sha' 2>/dev/null) || head2=""
  [ "$head2" = "$headsha" ] || { rm -f "$lerr_f"; echo "NOT MERGED: the head of $repo#$pr moved while its file list was read (fails closed)" >&2; exit 3; }
fi
}
# A STALE COUNT (friction line 1288, car-coop#28 2026-12-26): a PR stacked on another keeps the changed_files of its old
# base after that one merges (68 there, while the compare by sha listed 29), so a stamped PR was refused. When the
# validated read fails, the compare's own count is asked for; only a readable count that differs from changed_files
# leads to ONE refresh: a PATCH of the PR's base to the base it already has, which makes GitHub count again (measured on
# #28). Then the head must not have moved, changed_files is read again and the same validated read runs once more; any
# failure there refuses as before. The count probe only decides whether to refresh: the list judged is still the one
# the validating read returned. A dry run writes nothing: it refuses and names the refresh command.
# The PATCH is a write made BEFORE the stamp check below (Oracle N2, dreamteam#810): an unstamped stale PR is refreshed
# and then refused. It is a pull_request "edited" event: it can start workflows on edited, notify, or dismiss approvals
# where a repo dismisses on edit; the stamp gate reads no reviews, so it is not weakened. The base is read again just
# before it and a PR retargeted since the first read is refused, never PATCHed back (Oracle N1).
read_nchanged
if ! read_files; then
  cmp_n=$("$GH" api "repos/$repo/compare/$base...$headsha" --jq '.files | if type == "array" then length else error("no file array") end' 2>/dev/null) || cmp_n=""
  if ! [[ "$cmp_n" =~ ^[0-9]+$ ]] || [ "$cmp_n" = "$nchanged" ]; then
    echo "NOT MERGED: cannot read a complete file list of $repo#$pr at ${headsha:0:8} (expected $nchanged named files; the stamp gate fails closed)$(lerr)" >&2; exit 3
  fi
  refresh="gh api -X PATCH repos/$repo/pulls/$pr -f base=$base"
  if [ "$DRY" -eq 1 ]; then
    echo "NOT MERGED: $repo#$pr says $nchanged changed files, the compare of ${headsha:0:8} lists $cmp_n: GitHub's count looks stale (a stacked PR whose base merged). A real run refreshes it once; by hand: $refresh" >&2; exit 3
  fi
  # Oracle N1 (dreamteam#810): $base was read at the top; a PR retargeted since then must not be PATCHed back to it.
  base2=$("$GH" api "repos/$repo/pulls/$pr" --jq .base.ref 2>/dev/null) || base2=""
  [ "$base2" = "$base" ] || { echo "NOT MERGED: $repo#$pr was retargeted ($base -> ${base2:-unreadable}) since it was read; not refreshing it back (fails closed)" >&2; exit 3; }
  echo "file count: $repo#$pr says $nchanged changed files, the compare of ${headsha:0:8} lists $cmp_n; refreshing the PR (PATCH base=$base, the base it has) and reading again"
  now=$("$GH" api -X PATCH "repos/$repo/pulls/$pr" -f "base=$base" --jq '.base.ref' 2>/dev/null) || now=""
  [ "$now" = "$base" ] || { echo "NOT MERGED: could not refresh $repo#$pr ($refresh); the stamp gate fails closed" >&2; exit 3; }
  head2=$("$GH" api "repos/$repo/pulls/$pr" --jq '.head.sha' 2>/dev/null) || head2=""
  [ "$head2" = "$headsha" ] || { echo "NOT MERGED: the head of $repo#$pr moved across the refresh (fails closed)" >&2; exit 3; }
  read_nchanged
  read_files || { echo "NOT MERGED: still not a complete file list of $repo#$pr at ${headsha:0:8} after a refresh (changed_files now $nchanged; the stamp gate fails closed)$(lerr)" >&2; exit 3; }
fi
rm -f "$lerr_f"; unset -f lerr; trap - EXIT
hits=$(printf '%s\n' "$files" | grep -E "$SENSITIVE_RE" || true)
# --suite none (Flow fb20a266): only a docs-only PR with no executable file has no suite to run. By name: Markdown,
# reStructuredText or AsciiDoc anywhere, plain text and pictures under docs/. Not .txt elsewhere (requirements.txt), not
# .svg (it can hold a script), and not skills/, agents/, commands/ or a CLAUDE.md/AGENTS.md: agents run on those. By
# mode: from the head's tree, since a file list carries no mode; only a deleted file or a rename's old name may be absent
# there. Names are read again for this, JSON-encoded, one per line: a newline in a name can then neither split it nor
# forge another entry (Oracle r1 on dreamteam 815). DOCS_RE takes plain ASCII names only, so neither an escaped name nor one
# with U+FFFD (all bytes that are not UTF-8 arrive as that, so two files can share a name; r2) is a document. Over 300 files the list has no count to hold it to: run the suite.
DOCS_RE='^([A-Za-z0-9._ -]+/)*[A-Za-z0-9._ -]+\.(md|rst|adoc)$|^([A-Za-z0-9._ -]+/)*docs/([A-Za-z0-9._ -]+/)*[A-Za-z0-9._ -]+\.(txt|png|jpe?g|gif|webp)$'
AGENT_RE='(^|/)(skills|agents|commands|output-styles)/|(^|/)(CLAUDE|AGENTS|SKILL)(\.local)?\.md$'
if [[ "${SUITE,,}" =~ ^[^a-z0-9]*none([^a-z0-9]|$) ]]; then   # "none.", "none (docs only)" and the like claim the same
  if [ "$nchanged" -gt 300 ]; then
    echo "NOT MERGED: $repo#$pr changes over 300 files, so --suite none cannot be checked; run the suite at the head and name it" >&2; exit 2
  fi
  named=$("$GH" api "repos/$repo/compare/$base...$headsha" --jq "if (.files | type) == \"array\" and (.files | length) == $nchanged and all(.files[]; (.filename | type) == \"string\") then (.files[] | (if .status == \"removed\" then \"gone\" else \"here\" end) + \" \" + (.filename | @json), (.previous_filename // empty | \"gone \" + @json)) else error(\"not $nchanged named files\") end" 2>/dev/null) && [ -n "$named" ] \
    || { echo "NOT MERGED: cannot read the changed names of $repo#$pr at ${headsha:0:8}, so --suite none cannot be checked; name the suite that ran" >&2; exit 3; }
  tree=$("$GH" api "repos/$repo/git/trees/$headsha?recursive=1" --jq 'if .truncated == false and (.tree | type) == "array" and all(.tree[]; (.path | type) == "string" and (.mode | type) == "string") then "tree", (.tree[] | select(.mode != "040000") | "\(.mode) \(.path | @json)") else error("not a whole tree") end' 2>/dev/null) \
    && [ "${tree%%$'\n'*}" = tree ] \
    || { echo "NOT MERGED: cannot read the whole git tree of $repo#$pr at ${headsha:0:8}, so --suite none cannot be checked; name the suite that ran" >&2; exit 3; }
  notdocs=$(LC_ALL=C; while IFS= read -r f; do   # C: a range such as [a-z] is ASCII whatever the caller's locale
      there=${f%% *}; f=${f#* }; f=${f#\"}; f=${f%\"}
      if ! [[ "$f" =~ $DOCS_RE ]] || [[ "$f" =~ $AGENT_RE ]] || grep -qE "$SENSITIVE_RE" <<< "$f"; then printf '  %s\n' "$f"
      else m=$(P="\"$f\"" awk '{ m = $1; sub(/^[0-9]+ /, "") } $0 == ENVIRON["P"] { print m; exit }' <<< "$tree")
        case "$there $m" in "gone "|*" 100644") ;; "here ") printf "  %s (not in the head's tree)\n" "$f" ;; *) printf '  %s (mode %s)\n' "$f" "$m" ;; esac
      fi
    done <<< "$named")
  if [ -n "$notdocs" ]; then
    echo "NOT MERGED: --suite none is for a docs-only PR with no executable file ('$SUITE' is read as none); $repo#$pr also changes:" >&2
    head -n 8 <<< "$notdocs" >&2
    echo "  Run the suite at the head, then name it: --gate-rc 0 --suite \"<the full suite command>\"" >&2
    exit 2
  fi
  SUITE="none (docs only)"
fi
# And the line counts for the head it ran on only (review of dt#799, round 2): a push after the suite moved the head, and
# the line for the old one satisfied the rule above while CI re-gated the new one.
if [ -n "$GATED_SHA" ] && [ -n "$hits" ] && [ "$GATED_SHA" != "$headsha" ]; then
  echo "NOT MERGED: $repo#$pr touches infra, security, vault or CI paths, and its full-suite line is for another head:" >&2
  printf '%s\n' "$hits" | head -8 | sed 's/^/  /' >&2
  echo "  the suite ran at $GATED_SHA; the head is now $headsha" >&2
  echo "  run the full suite at the head, then: $0 --gated-sha $headsha --gate-rc 0 --suite \"<the full suite command>\" [--ran-on HOST] $repo $pr" >&2
  exit 2
fi
# stamp_at_head: stamped=1 when an OWNER or MEMBER comment's whole body is a stamp at the head; returns 1 when the
# comments cannot be read (gh's exit: a failing page, or a page its --jq refuses), and nothing in them is believed.
# In [[ =~ ]] the ^ and $ anchor the whole body (no REG_NEWLINE), and $( ) has already dropped trailing newlines.
STAMP_RE='^sen-stamp: ?([0-9a-fA-F]{7,40})[[:space:]]*$'   # the OLD, unsigned form: named in the refusal, never counted
SIGNED_RE=$'^sen-stamp: ([0-9a-f]{40})\r?\nsen-stamp-sig: v1 ([A-Za-z0-9+/]{100,2000}={0,2})[[:space:]]*$'
MERGER_LINE_RE=$'^MERGER: [a-z0-9][a-z0-9-]{0,62}( [^\r\n]*)?$'   # one line naming the repo's merger: may follow a stamp
SIGNERS="${DREAMTEAM_STAMP_SIGNERS:-$(dirname "${BASH_SOURCE[0]}")/lead-stamp.allowed_signers}"
# sig_ok <sha40> <token>: 0 when the token is the lead key's signature over THIS repo and PR at that sha
sig_ok() {
  local d rc
  d=$(mktemp -d) || return 1
  { printf -- '-----BEGIN SSH SIGNATURE-----\n'; printf '%s' "$2" | fold -w 70; printf '\n-----END SSH SIGNATURE-----\n'; } > "$d/s.sig"
  printf 'sen-stamp v1 %s#%s %s' "${repo,,}" "$pr" "$1" \
    | timeout 30 ssh-keygen -Y verify -f "$SIGNERS" -I lead-stamp@realm -n sen-stamp -s "$d/s.sig" >/dev/null 2>&1
  rc=$?
  rm -rf -- "$d"
  return "$rc"
}
stamp_at_head() {
  local cm b64 body sha cand_sha="" cand_tok="" after=0
  stamped=0; unsigned=0; badsig=0; voided=0
  cm=$("$GH" api --paginate "repos/$repo/issues/$pr/comments" --jq 'if type == "array" and all(.[]; type == "object" and (.author_association | type) == "string" and (.body | type) == "string") then "page", (.[] | select(.author_association | IN("OWNER","MEMBER")) | "c" + (.body | @base64)) else error("unexpected comments answer") end' 2>/dev/null) \
    || return 1
  # THE NEWEST STAMP WINS, AND ONLY A MERGER LINE MAY FOLLOW IT (Sen 2026-12-30 10:44, dt#874): the comments come
  # oldest first. A signed-stamp comment (any sha) becomes the candidate; after it, a comment that is one MERGER line
  # ("MERGER: <lane> ...", as the lead posts it beside the stamp) keeps it, and any other OWNER or MEMBER comment voids
  # it until a newer stamp. Only the candidate's sha and signature are then checked against the head.
  while IFS= read -r line; do
    # r3 #1: only the filter's two shapes; an empty answer is one empty line here, so it is unreadable, never "no stamp"
    case "$line" in page) continue ;; c*) b64=${line#c} ;; *) return 1 ;; esac
    body=$(printf '%s' "$b64" | base64 -d 2>/dev/null | tr '\0' '?')
    if [[ $body =~ $SIGNED_RE ]]; then
      cand_sha=${BASH_REMATCH[1]}; cand_tok=${BASH_REMATCH[2]}; after=0
    elif [[ $body =~ $MERGER_LINE_RE ]]; then
      :
    else
      [ -n "$cand_sha" ] && after=1
      if [[ $body =~ $STAMP_RE ]]; then
        sha=${BASH_REMATCH[1],,}
        case "${headsha,,}" in "$sha"*) unsigned=1 ;; esac
      fi
    fi
  done <<< "$cm"
  [ -n "$cand_sha" ] && [ "$cand_sha" = "${headsha,,}" ] || return 0
  if [ "$after" = 1 ]; then voided=1; return 0; fi
  if sig_ok "$cand_sha" "$cand_tok"; then stamped=1; else badsig=1; fi
  return 0
}
# the signers file first: none, unreadable or with no key line, and no stamp can be believed (fail closed)
if [ ! -f "$SIGNERS" ] || [ ! -r "$SIGNERS" ] || ! grep -q '^[^#[:space:]]' "$SIGNERS" 2>/dev/null; then
  echo "NOT MERGED: the stamp's allowed_signers file $SIGNERS is missing, unreadable or has no key line: no sen-stamp can be verified (the stamp gate fails closed)" >&2
  exit 3
fi
stamp_at_head \
  || { echo "NOT MERGED: cannot read the comments of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }
if [ "$stamped" != 1 ]; then
  if [ -n "$hits" ]; then
    echo "NOT MERGED: $repo#$pr touches infra, security, vault, CI or schema/validator paths and has no Sen stamp at its head ${headsha:0:8}:" >&2
    printf '%s\n' "$hits" | head -8 | sed 's/^/  /' >&2
  else
    echo "NOT MERGED: $repo#$pr has no Sen stamp at its head ${headsha:0:8}: every merge through this script needs one, --gated-sha included (Flow 696adf23)" >&2
  fi
  [ "$unsigned" = 1 ] && echo "  An unsigned 'sen-stamp:' line at this head does not count (Flow 9358f391): only the lead's signed stamp does." >&2
  [ "$voided" = 1 ] && echo "  The newest sen-stamp at this head is followed by a comment that is not a MERGER line, which voids it: ask for a new stamp after the last comment." >&2
  [ "$badsig" = 1 ] && echo "  A signed sen-stamp at this head did not verify against $SIGNERS (another key, PR or repo, or a changed token)." >&2
  echo "  Sen stamps or rules on the head; then the LEAD runs  scripts/lead-stamp $repo#$pr --sen-stamp --mail <lane@host>  (two lines: the stamp and its signature; a hand-typed line never counts). A push voids it." >&2
  exit 4
fi
if [ -n "$hits" ]; then
  echo "stamp gate: sen-stamp at ${headsha:0:8} found for $(printf '%s\n' "$hits" | wc -l) sensitive path(s)"
else
  echo "stamp gate: sen-stamp at ${headsha:0:8} found"
fi

# Gate unless the caller already cleared THIS head. The sha comparison is the
# whole safety of the shortcut — see --gated-sha in the header.
LOCAL_OK=0   # 1 only when the local gate the caller reports is of THIS head
if [ -n "$GATED_SHA" ] && [ "$GATED_SHA" = "$headsha" ]; then
  echo "gate skipped: caller already cleared ${headsha:0:8}"
  LOCAL_OK=1
else
  [ -n "$GATED_SHA" ] && echo "head moved since it was gated (${GATED_SHA:0:8} → ${headsha:0:8}) — re-gating"
  # The gate's verdict is its EXIT CODE. Do not pipe it; do not read its stdout.
  bash "$GATE" "$repo" "$pr"; grc=$?
  if [ "$grc" -ne 0 ]; then
    echo "NOT MERGED: gate refused $repo#$pr" >&2
    # exit 4 = no check runs (a repo without CI, e.g. Actions out): the way through is a local gate, then --gated-sha at this head
    [ "$grc" -eq 4 ] && echo "No CI on this repo: after a local gate pass (suite, red perturbation, secret scan, review), re-run: $0 --gated-sha $headsha --gate-rc 0 --suite \"<the full suite command>\" $repo $pr" >&2
    exit 1
  fi
fi

# GitHub computes mergeability after main moves; until it has, the merge call is refused (dt#693 right after dt#689,
# 2026-12-25 20:27: refused, merged a minute later). So before the call: wait, a bounded time, while .mergeable is null
# or .mergeable_state is unknown, then refuse with the state named. An answer with no mergeability keys is left to the
# merge call, which is still the verdict.
pr_state() { # one line: "mergeable=<v> mergeable_state=<v>", or "absent" / "unreadable"
  "$GH" api "repos/$repo/pulls/$pr" --jq 'if has("mergeable") then "mergeable=\(.mergeable) mergeable_state=\(.mergeable_state // "unknown")" else "absent" end' 2>/dev/null || echo unreadable
}
if [ "$DRY" -eq 0 ]; then
  polls=${PR_MERGE_POLLS:-11}; poll_s=${PR_MERGE_POLL_S:-3}   # 11 reads 3 s apart: 30 s of waiting
  case "$polls" in ''|*[!0-9]*|0*) polls=11 ;; esac
  case "$poll_s" in ''|*[!0-9]*) poll_s=3 ;; esac
  n=1; state=$(pr_state)
  while case "$state" in unreadable|"mergeable=null "*|*"mergeable_state=unknown") true ;; *) false ;; esac; do
    [ "$n" -lt "$polls" ] || { echo "NOT MERGED: GitHub has still not computed whether $repo#$pr can merge after $n reads ($state): nothing was merged or deleted; run again shortly" >&2; exit 3; }
    [ "$n" -gt 1 ] || echo "pr-merge: GitHub is still computing mergeability of $repo#$pr ($state): waiting" >&2
    sleep "$poll_s"; n=$((n+1)); state=$(pr_state)
  done
  case "$state" in "mergeable=false "*) echo "NOT MERGED: GitHub says $repo#$pr cannot merge ($state)" >&2; exit 3 ;; esac
fi

# r1 #3: the stamp again, just before the merge call (or the dry run's answer): a comment deleted or edited during the
# gate is seen. Same filter, failing closed the same way. Still not atomic with the merge (header).
stamp_at_head || { echo "NOT MERGED: cannot read the comments of $repo#$pr again before the merge (the stamp gate fails closed)" >&2; exit 3; }
[ "$stamped" = 1 ] || { echo "NOT MERGED: the Sen stamp at ${headsha:0:8} is gone from $repo#$pr (read again before the merge)" >&2; exit 4; }

if [ "$DRY" -eq 1 ]; then
  # r1 #2: the head, read last; a dry run has no sha= guard, so a head that moved is refused here (exit 3)
  head3=$("$GH" api "repos/$repo/pulls/$pr" --jq '.head.sha' 2>/dev/null) || head3=""
  [ "$head3" = "$headsha" ] \
    || { echo "NOT MERGED (dry run): the head of $repo#$pr moved from ${headsha:0:8} to ${head3:0:8} during the run (or could not be read again): nothing checked holds for it" >&2; exit 3; }
  echo "DRY RUN: would merge ($LABEL) $repo#$pr \"$title\" at head $headsha into $base (head branch: $branch)"
  [ "$DELETE" -eq 1 ] && echo "DRY RUN: would then retarget the open PRs based on $branch to $base and delete branch $branch"
  if [ "$HAS_RC" = 1 ]; then
    if [ "$LOCAL_OK" = 1 ]; then echo "DRY RUN: would post local-gate success ($SUITE rc $GATE_RC${RAN_ON:+ on $RAN_ON}) on the merge commit"
    else echo "DRY RUN: would post no local-gate (the head moved since the local gate)"; fi
  fi
  exit 0
fi

# The verdict is the call's exit code AND merged:true in its answer: a wrapper that swallows the status must not
# turn a refusal into a MERGED line. On a refusal gh prints the raw body on stdout and "gh: <message> (HTTP <code>)" on
# stderr; both are kept and shown (friction row 2026-11-10 22:5x: the refusal was printed, the exit was 0).
# stderr apart from stdout, so a warning on stderr cannot stand in front of the answer
merr_f=$(mktemp "${TMPDIR:-/tmp}/pr-merge.XXXXXX") || { echo "NOT MERGED: cannot make a temp file for the merge answer" >&2; exit 3; }
mout=$("$GH" api -X PUT "repos/$repo/pulls/$pr/merge" \
  -f "merge_method=$METHOD" -f "sha=$headsha" -f "commit_title=$title (#$number)" --jq '[.merged, (.message // ""), (.sha // "")] | @tsv' 2>"$merr_f")
mrc=$?
merr=$(cat "$merr_f" 2>/dev/null); rm -f "$merr_f"
mline=${mout%%$'\n'*}
if [ "$mrc" -ne 0 ] || [ "${mline%%$'\t'*}" != true ]; then
  echo "NOT MERGED: the merge API did not merge $repo#$pr at ${headsha:0:8} (exit $mrc). GitHub said:" >&2
  # gh names the status only on stderr ("gh: <message> (HTTP <code>)"); a refusal with both streams empty still says so
  code=$(printf '%s\n' "$merr" | sed -n 's/.*(HTTP \([0-9][0-9][0-9]\)).*/\1/p' | head -n 1)
  one() { printf '%s' "$1" | tr '\t\n\r' '   ' | cut -c1-600; }
  body=$(one "$mout"); [ -n "${body// /}" ] || body="(empty)"
  said=$(one "$merr"); [ -n "${said// /}" ] || said="(empty)"
  printf '  HTTP status: %s\n  response body: %s\n  gh stderr: %s\n  the PR now: %s\n' "${code:-none reported}" "$body" "$said" "$(pr_state)" >&2
  exit 3
fi
msha=${mline##*$'\t'}   # the merge commit GitHub created: its own answer (a merged:true reply without one posts nothing)

newsha=$("$GH" api "repos/$repo/commits/$base" --jq '.sha' 2>/dev/null || echo "")
echo "MERGED $repo#$pr into $base by $LABEL — new $base head: ${newsha:0:8}"

# the local gate's line on the commit the merge created (its own answer, never the branch head read afterwards, which a
# concurrent merge may already have moved)
if [ "$HAS_RC" = 1 ]; then
  url="https://github.com/$repo/pull/$pr"
  lg=(); [ "$HAS_RAN" = 1 ] && lg=(--ran-on "$RAN_ON")
  # the by-hand line: every argument shell-quoted, so a suite holding $( ), backticks or quotes runs as text (r1 #5)
  byhand() { printf '%q ' "$LGS" "${lg[@]}" "$repo" "$1" success "$SUITE" "$GATE_RC" "$url"; }
  if [ "$LOCAL_OK" != 1 ]; then
    echo "local-gate: not posted (the head moved since the local gate at ${GATED_SHA:0:8}; it was re-gated by CI instead)"
  elif ! [[ "$msha" =~ ^[0-9a-f]{40}$ ]]; then
    echo "LOCAL-GATE NOT POSTED: the merge answer named no commit. To post it: read the merge commit with" \
         "\`gh api repos/$repo/pulls/$pr --jq .merge_commit_sha\`, check its .commit.tree.sha equals ${headsha:0:8}'s," \
         "then run: $(byhand '<merge-sha>')" >&2
  else
    mtree=$("$GH" api "repos/$repo/commits/$msha" --jq '.commit.tree.sha' 2>/dev/null)
    htree=$("$GH" api "repos/$repo/commits/$headsha" --jq '.commit.tree.sha' 2>/dev/null)
    if ! [[ "$mtree" =~ ^[0-9a-f]{40}$ ]] || [ "$mtree" != "$htree" ]; then
      # r1 #1: the gate was of the head's tree; a base that moved after it merged other content in
      echo "LOCAL-GATE NOT POSTED: the merged tree (${mtree:0:8}) is not the gated head's tree (${htree:0:8}): the base" \
           "moved after the gate. Gate ${msha:0:8} on $base, then run: $(byhand "$msha")" >&2
    else
      bash "$LGS" "${lg[@]}" "$repo" "$msha" success "$SUITE" "$GATE_RC" "$url" >/dev/null 2>&1; lrc=$?
      if [ "$lrc" -eq 0 ]; then echo "local-gate: posted success on ${msha:0:8} ($SUITE rc $GATE_RC${RAN_ON:+ on $RAN_ON})"
      else echo "LOCAL-GATE NOT POSTED on ${msha:0:8} (local-gate-status.sh exit $lrc); post it by hand: $(byhand "$msha")" >&2; fi
    fi
  fi
fi

# Both of these claim the PR is merged, so both ask the PR itself, and only .merged: an open PR carries a
# merge_commit_sha too.
confirmed=""
if [ -n "$MERGED_BY" ] || [ "$DELETE" -eq 1 ]; then
  confirmed=$("$GH" api "repos/$repo/pulls/$pr" --jq '.merged' 2>/dev/null) || confirmed=""
fi
if [ -n "$MERGED_BY" ]; then
  if [ "$confirmed" != true ]; then
    echo "MERGED-BY NOT POSTED: $repo#$pr does not read merged (.merged='${confirmed:-unreadable}'); check the PR" >&2
  elif "$GH" api -X POST "repos/$repo/issues/$pr/comments" -F "body=@$MERGED_BY" >/dev/null 2>&1; then
    echo "posted $MERGED_BY on $repo#$pr"
  else
    echo "MERGED-BY NOT POSTED: the comment on $repo#$pr failed; post $MERGED_BY by hand" >&2
  fi
fi

# retarget_stacked: every open PR based on $branch moves to $base; returns 1 when the branch must stay (header). gh sends
# the -f fields of a GET as an encoded query. The base is compared here too: a list that ignored the filter moves nobody.
retarget_stacked() {
  local list n b now bad=0
  list=$("$GH" api -X GET --paginate "repos/$repo/pulls" -f state=open -f "base=$branch" -f per_page=100 --jq 'if type == "array" and all(.[]; (.number | type) == "number" and (.base.ref | type) == "string") then "page", (.[] | [.number, .base.ref] | @tsv) else error("unexpected pulls answer") end' 2>/dev/null) \
    && [ -n "$list" ] \
    || { echo "BRANCH NOT DELETED: cannot list the open PRs based on $branch in $repo; deleting it would close them" >&2; return 1; }
  while IFS=$'\t' read -r n b; do
    [ "$b" = "$branch" ] || continue
    now=$("$GH" api -X PATCH "repos/$repo/pulls/$n" -f "base=$base" --jq '.base.ref' 2>/dev/null) || now=""
    if [ "$now" = "$base" ]; then echo "retargeted $repo#$n from $branch to $base"
    else echo "BRANCH NOT DELETED: could not retarget $repo#$n from $branch to $base; deleting $branch would close it" >&2; bad=1; fi
  done <<< "$list"
  return "$bad"
}

XRC=0
if [ "$DELETE" -eq 1 ]; then
  # the branch goes only when the PR reads merged and the branch still is the commit that was gated
  ref=$("$GH" api "repos/$repo/git/ref/heads/$branch" --jq '.object.sha' 2>/dev/null) || ref=""
  if [ "$confirmed" != true ] || [ "$ref" != "${GATED_SHA:-$headsha}" ]; then
    echo "kept branch $branch — .merged='${confirmed:-unreadable}', branch at '${ref:0:8}', expected ${GATED_SHA:-$headsha}"
  elif ! retarget_stacked; then
    echo "kept branch $branch — $repo#$pr is merged; retarget the PRs named above, then delete the branch"
    XRC=5
  elif "$GH" api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1; then
    echo "deleted branch $branch"
  else
    echo "could not delete branch $branch (already gone, or protected)"
  fi
else
  echo "kept branch $branch — pass --delete-branch to remove it."
  echo "  (A changelog entry citing the pre-merge sha resolves ONLY while this ref lives; see header.)"
fi
exit "$XRC"
