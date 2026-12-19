#!/usr/bin/env bash
# dreamteam — pr-merge.sh [--json] [--dry-run] [--delete-branch] [--gated-sha <sha>] [--method squash|merge] <owner/repo> <pr>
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
# --gated-sha <sha>: the caller (cascade.sh) already gated this exact head, so
#   skip the duplicate gate — but ONLY if the head is still that sha. A plain
#   "trust me, it's green" flag would merge straight through a force-push landed
#   between the caller's gate and this merge; comparing the sha closes that race
#   AND saves a check-runs round trip, so it is both cheaper and safer than the
#   double gate it replaces.
#
# --method squash|merge (default squash; friction row 2026-12-15 21:56): `merge` keeps a merge commit, for a repo whose
#   history must show its branches (teamclaude's upstream-sync merges). Anything else, rebase included, is a usage
#   error before any API call. The method is named in the DRY RUN and MERGED lines, which callers quote on the PR.
#
# --json (dreamteam#199): ONE object on stdout when the script exits, and every human line (the gate's too) goes to stderr:
#   {"tool":"pr-merge","ok","outcome":"merged|would_merge|gate_refused|usage|error|no_stamp","reason","exit_code","repo",
#    "pr","title","sha","base","branch","method","dry_run","stamp":"found|missing|not_needed","gate":"passed|skipped|refused",
#    "gate_exit","new_base_sha","branch_deleted"}   (a value not reached yet is null; reason names the refusal, e.g.
#   pr_unreadable, file_list_unreadable, head_moved, no_stamp, gate_refused, merge_rejected). The exit code is the same
#   as without it. --json needs a working jq: without one the script exits 5 before any API call, so nothing is merged.
#   WITHOUT --json NOTHING CHANGES: every lane's merge runs through this script, and tests/test-pr-json.sh runs main's
#   copy and this one through the same scenarios and compares stdout, stderr, the exit code and every API call.
#
# EXIT CODES
#   0  merged (or, with --dry-run, would merge)
#   1  not merged — the gate said no
#   2  usage error
#   3  cannot read the PR / merge call rejected by the API
#   4  the stamp gate refused (sensitive paths, no sen-stamp at the head)
#   5  --json and no working jq (nothing was read or merged)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="${DREAMTEAM_GH:-gh}"
GATE="${DREAMTEAM_PR_GATE:-$HERE/pr-gate.sh}"

usage() { echo "usage: pr-merge.sh [--dry-run] [--delete-branch] [--gated-sha <sha>] [--method squash|merge] <owner/repo> <pr>" >&2; exit 2; }
DRY=0; DELETE=0; GATED_SHA=""; METHOD=squash
JSON=0; R=""; GSTATE=""; grc=""; DELETED=""; newsha=""
skip=0; for a in "$@"; do   # find --json before the parse, so a usage error is reported in JSON too
  if [ "$skip" = 1 ]; then skip=0; continue; fi
  case "$a" in --) break ;; --gated-sha|--method) skip=1 ;; --json) JSON=1 ;; -*) ;; *) break ;; esac
done
merge_json() {   # the EXIT trap under --json: one object on the saved stdout (fd 3); the exit status stays the script's own
  local rc=$1 o st obj
  case "$rc" in 0) if [ "$DRY" = 1 ]; then o=would_merge; else o=merged; fi ;; 1) o=gate_refused ;; 2) o=usage ;; 3) o=error ;; 4) o=no_stamp ;; *) o=error ;; esac
  [ "$rc" = 2 ] && R=usage
  st=""; if [ -n "${files+x}" ]; then if [ -z "${hits:-}" ]; then st=not_needed; elif [ "${stamped:-0}" = 1 ]; then st=found; else st=missing; fi; fi
  obj=$(jq -nc --argjson rc "$rc" --arg o "$o" --arg r "$R" --arg repo "${repo:-}" --arg pr "${pr:-}" --arg title "${title:-}" \
          --arg sha "${headsha:-}" --arg base "${base:-}" --arg branch "${branch:-}" --arg method "$METHOD" --argjson dry "$DRY" \
          --arg st "$st" --arg g "$GSTATE" --arg grc "$grc" --arg nb "$newsha" --arg del "$DELETED" '
        def s: if . == "" then null else . end; def n: if test("^[0-9]+$") then tonumber else null end;
        {tool: "pr-merge", ok: ($rc == 0), outcome: $o, reason: ($r | s), exit_code: $rc, repo: ($repo | s), pr: ($pr | n),
         title: ($title | s), sha: ($sha | s), base: ($base | s), branch: ($branch | s), method: $method, dry_run: ($dry == 1),
         stamp: ($st | s), gate: ($g | s), gate_exit: ($grc | n), new_base_sha: ($nb | s),
         branch_deleted: (if $del == "" then null else $del == "true" end)}' 2>/dev/null) \
    || obj=$(printf '{"tool":"pr-merge","ok":false,"exit_code":%d,"error":"the JSON could not be built"}' "$rc")
  printf '%s\n' "$obj" >&3
}
if [ "$JSON" = 1 ]; then
  jq -n 1 >/dev/null 2>&1 || { echo "pr-merge: --json needs a working jq; nothing was read or merged" >&2; printf '{"tool":"pr-merge","ok":false,"exit_code":5}\n'; exit 5; }
  exec 3>&1 1>&2; trap 'merge_json $?' EXIT
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --json)          shift ;;
    --dry-run)       DRY=1; shift ;;
    --delete-branch) DELETE=1; shift ;;
    --gated-sha)     [ $# -ge 2 ] || usage; GATED_SHA="$2"; shift 2
                     # a sha, never the next flag: `--gated-sha --dry-run` must not eat --dry-run (xreview #471 r1)
                     # (any other value that is not the head just re-gates, below)
                     case "$GATED_SHA" in ''|-*) usage ;; esac ;;
    --method)        [ $# -ge 2 ] || usage; METHOD="$2"; shift 2
                     case "$METHOD" in squash|merge) ;; *) usage ;; esac ;;
    -h|--help)       usage ;;
    --) shift; break ;;
    -*) usage ;;
    *)  break ;;
  esac
done
[ $# -eq 2 ] || usage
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

meta=$("$GH" api "repos/$repo/pulls/$pr" --jq '[.title, .number, .head.ref, .base.ref, .head.sha] | @tsv' 2>/dev/null) \
  || { R=pr_unreadable; echo "NOT MERGED: cannot read repos/$repo/pulls/$pr" >&2; exit 3; }
IFS=$'\t' read -r title number branch base headsha <<< "$meta"

# SEN-STAMP GATE (Sen 2026-12-15 16:00, after claude-config#275 (vault code) and dreamteam#450 (a systemd drop-in) were
# merged on a lane's own gate; friction row 0caf645). Infra, security, vault and CI changes merge ONLY on a Sen stamp or
# ruling AT THE HEAD. A PR that touches a sensitive path is refused unless an issue comment carries a line
#   sen-stamp: <sha>
# whose sha (7+ hex chars) is a prefix of the PR's current head. A new push moves the head and voids the stamp. A file
# list or comment list that cannot be read refuses too (fail closed). There is no bypass flag: the stamp is the bypass.
# Only comments by an OWNER, MEMBER or COLLABORATOR count, and a line inside a ``` fence does not; renames are checked by
# their old path too, and the merge is pinned to the head that was checked (sha=). Limit, stated: every agent posts as the
# same GitHub user, so the gate proves a stamp LINE exists at the head, not who wrote it; Sen's own raven message (his words) is the evidence the lane cites when it posts the line.
SENSITIVE_RE='(^|/)systemd/|\.(service|timer|socket|mount|path)$|(^|/)(hooks?)/|(^|/)scripts/vault|(^|/)vault[^/]*\.(sh|py)$|(^|/)\.github/(workflows|actions)/|(^|/)\.env($|\.)|(^|/)Caddyfile|(^|/)docker-compose[^/]*\.ya?ml$|\.tf$|(^|/)sudoers|(^|/)settings(\.local)?\.json$|(^|/)scripts/host/|(^|/)(secret|credential)[^/]*$'
SENSITIVE_RE="$SENSITIVE_RE|(^|/)scripts/(pr-merge|pr-gate|cascade)\.sh\$|(^|/)tests/test-pr-merge-stamp\.sh\$"   # the enforcement scripts protect themselves (xreview #457 r2)
# the file list: up to 300 changed files it is the diff of THAT head against the base (compare by sha: a push-and-restore between the
# metadata read and this read cannot show another revision; the compare endpoint lists at most 300 files). Above 300 the PR files endpoint
# is the only complete list (3000 cap), and the head is re-read afterwards and must not have moved. Over 3000, or any unreadable answer,
# refuses (xreview #457 r1-r3).
nchanged=$("$GH" api "repos/$repo/pulls/$pr" --jq '.changed_files' 2>/dev/null) \
  || { R=changed_files_unreadable; echo "NOT MERGED: cannot read changed_files of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }
case "$nchanged" in ''|*[!0-9]*) R=changed_files_unreadable; echo "NOT MERGED: changed_files of $repo#$pr is not a number (fails closed)" >&2; exit 3 ;; esac
[ "$nchanged" -le 3000 ] || { R=too_many_files; echo "NOT MERGED: $repo#$pr changes $nchanged files, over the 3000 the API lists: the stamp gate cannot see them all" >&2; exit 3; }
if [ "$nchanged" -le 300 ]; then
  files=$("$GH" api --paginate "repos/$repo/compare/$base...$headsha" --jq '.files[] | .filename, (.previous_filename // empty)' 2>/dev/null) \
    || { R=file_list_unreadable; echo "NOT MERGED: cannot read the file list of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }
else
  files=$("$GH" api --paginate "repos/$repo/pulls/$pr/files" --jq '.[] | .filename, (.previous_filename // empty)' 2>/dev/null) \
    || { R=file_list_unreadable; echo "NOT MERGED: cannot read the file list of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }
  head2=$("$GH" api "repos/$repo/pulls/$pr" --jq '.head.sha' 2>/dev/null) || head2=""
  [ "$head2" = "$headsha" ] || { R=head_moved; echo "NOT MERGED: the head of $repo#$pr moved while its file list was read (fails closed)" >&2; exit 3; }
fi
hits=$(printf '%s\n' "$files" | grep -E "$SENSITIVE_RE" || true)
if [ -n "$hits" ]; then
  cm=$("$GH" api --paginate "repos/$repo/issues/$pr/comments" --jq '.[] | select(.author_association | IN("OWNER","MEMBER","COLLABORATOR")) | (.body | @base64)' 2>/dev/null) \
    || { R=comments_unreadable; echo "NOT MERGED: cannot read the comments of $repo#$pr (the stamp gate fails closed)" >&2; exit 3; }
  stamped=0
  while IFS= read -r sha; do
    [ "${#sha}" -ge 7 ] && case "$headsha" in "$sha"*) stamped=1; break ;; esac
  done < <(while IFS= read -r b64; do   # each comment on its own: its fence state never leaks into the next (xreview #457 r2)
      printf '%s' "$b64" | base64 -d 2>/dev/null | awk '
        { line = $0 }
        fc == "" && line ~ /^[ \t]*(```|~~~)/ { sub(/^[ \t]*/, "", line); fc = substr(line, 1, 1); fl = 0; while (substr(line, fl + 1, 1) == fc) fl++; next }
        fc != "" { l2 = line; sub(/^[ \t]*/, "", l2); n = 0; while (substr(l2, n + 1, 1) == fc) n++; if (n >= fl && substr(l2, n + 1) ~ /^[ \t]*$/) fc = ""; next }
        { print line }'; printf '\n'
    done <<< "$cm" | sed -n 's/^[[:space:]]*sen-stamp:[[:space:]]*\([0-9a-fA-F]\{7,40\}\)[[:space:]]*$/\1/p' | tr 'A-F' 'a-f')
  if [ "$stamped" != 1 ]; then
    R=no_stamp
    echo "NOT MERGED: $repo#$pr touches infra, security, vault or CI paths and has no Sen stamp at its head ${headsha:0:8}:" >&2
    printf '%s\n' "$hits" | head -8 | sed 's/^/  /' >&2
    echo "  Sen stamps or rules on the head; then post a comment line  sen-stamp: ${headsha:0:8}  citing his message. A push voids it." >&2
    exit 4
  fi
  echo "stamp gate: sen-stamp at ${headsha:0:8} found for $(printf '%s\n' "$hits" | wc -l) sensitive path(s)"
fi

# Gate unless the caller already cleared THIS head. The sha comparison is the
# whole safety of the shortcut — see --gated-sha in the header.
if [ -n "$GATED_SHA" ] && [ "$GATED_SHA" = "$headsha" ]; then
  echo "gate skipped: caller already cleared ${headsha:0:8}"; GSTATE=skipped
else
  [ -n "$GATED_SHA" ] && echo "head moved since it was gated (${GATED_SHA:0:8} → ${headsha:0:8}) — re-gating"
  # The gate's verdict is its EXIT CODE. Do not pipe it; do not read its stdout.
  bash "$GATE" "$repo" "$pr"; grc=$?
  GSTATE=passed
  if [ "$grc" -ne 0 ]; then
    GSTATE=refused; R=gate_refused
    echo "NOT MERGED: gate refused $repo#$pr" >&2
    # exit 4 = no check runs (a repo without CI, e.g. Actions out): the way through is a local gate, then --gated-sha at this head
    [ "$grc" -eq 4 ] && echo "No CI on this repo: after a local gate pass (suite, red perturbation, secret scan, review), re-run: $0 --gated-sha $headsha $repo $pr" >&2
    exit 1
  fi
fi

if [ "$DRY" -eq 1 ]; then
  echo "DRY RUN: would merge ($LABEL) $repo#$pr \"$title\" into $base (head branch: $branch)"
  [ "$DELETE" -eq 1 ] && echo "DRY RUN: would then delete branch $branch"
  exit 0
fi

"$GH" api -X PUT "repos/$repo/pulls/$pr/merge" \
  -f "merge_method=$METHOD" -f "sha=$headsha" -f "commit_title=$title (#$number)" --jq '.sha' >/dev/null 2>&1 \
  || { R=merge_rejected; echo "NOT MERGED: the merge API rejected $repo#$pr (conflict, protection, or already merged)" >&2; exit 3; }

newsha=$("$GH" api "repos/$repo/commits/$base" --jq '.sha' 2>/dev/null || echo "")
echo "MERGED $repo#$pr into $base by $LABEL — new $base head: ${newsha:0:8}"

if [ "$DELETE" -eq 1 ]; then
  if "$GH" api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1; then
    echo "deleted branch $branch"; DELETED=true
  else
    echo "could not delete branch $branch (already gone, or protected)"; DELETED=false
  fi
else
  echo "kept branch $branch — pass --delete-branch to remove it."
  echo "  (A changelog entry citing the pre-merge sha resolves ONLY while this ref lives; see header.)"
fi
exit 0
