#!/usr/bin/env bash
# dreamteam — local-gate-status.sh [--ran-on HOST] [--json] [--dry-run] <owner/repo> <sha> <success|failure|error|pending> <suite> <rc> [target-url]
#
# Posts the LOCAL gate's verdict as a GitHub commit status (context "local-gate") on the exact sha the gate ran on, so a
# repository whose Actions are blocked (JP 2026-11-28 10:37, relayed by Sen: "we can do our own CI if we don't have
# GitHub Actions") still shows a green or red mark on the PR without a hosted runner. It only POSTS a status: it runs
# nothing, judges nothing; the merge step calls it with the gate's captured rc (never through a pipe: `rc=$?`).
#
#   bash scripts/local-gate-status.sh jphein/forge-gateway <40-hex sha> success "tests/test-keys-argv.sh" 0
#   bash scripts/local-gate-status.sh jphein/forge-gateway <sha> failure "go test ./..." 1 https://plan.realm.watch/flow/427260a7
#
# The description GitHub shows: "<host>: <suite> rc <rc> (<stamp>)", cut to GitHub's 140-char limit. <host> is this
# machine unless --ran-on names the host the suite really ran on (a heavy-run job on serialhub, posted from familiar):
# then it reads "serialhub (via familiar): …", so the mark never claims the gate ran where it was only posted from
# (friction e46c651, dreamteam#478's status 61840663376 said "familiar"). The options go first, in any order,
# before the positionals.
#
# A PUBLIC repository's status never names an internal host (friction 2026-12-26 06:53, the rule that signs a review by
# role, not lane name): the script reads the repo's visibility first (`gh api repos/<o>/<r> --jq .private`, read-only, a
# dry run too). Private: the real hosts, as above. Public, or a read that fails or answers anything but true or false
# (fail closed): the description reads "lane host: <suite> rc N (<stamp>)", each whole-word mention of the posting or
# --ran-on host in the suite text becomes "lane host", and a target url on an internal host (one label, a private or
# loopback address, an IPv6 literal, a .lan/.local/.internal/.home/.ts.net name, or the posting or --ran-on host) is
# refused (exit 2, nothing posted). The real host stays in this script's own output (stdout, --json host and ran_on). REST only (`gh api repos/…/statuses/<sha>`; the fleet's rule: no GraphQL). Secrets never ride argv: gh carries its own auth.
#
# --json (dreamteam#199): ONE object on stdout in place of the text line: {"ok","dry_run","repo","sha","state","context",
#   "description","target_url","host","ran_on","visibility","id"} (target_url, ran_on and id null when absent;
#   visibility "private", "public" or "unknown", the last two posted alike); a refusal prints
#   {"ok":false,"code":N,"error":"…"} on stdout and the same message on stderr. The object is built before anything is
#   posted: with no working jq nothing is posted (exit 5).
# --dry-run: every check, the description, and what would be posted; gh is called only to read the repo's visibility,
#   nothing is posted (exit 0, or the refusal's code).
# EXIT CODES: 0 posted (or, --dry-run, would post) · 2 usage (bad repo, sha not 40 hex, unknown state, rc not a number,
# an unknown option) · 3 gh refused (auth, network, no such sha) · 5 --json and jq does not work (nothing posted). The state you pass is what GitHub stores: pass "failure" when rc != 0, this script does not
# infer it (a gate that printed nothing and exited 0 is the caller's problem to notice, not this script's to hide).
set -uo pipefail
ran_on= given=0 json=0 dry=0
die() {   # die <code> <message>: the message on stderr; with --json also {"ok":false,…} on stdout (jq, else a fixed text)
  echo "local-gate-status: $2" >&2
  if [ "$json" = 1 ]; then jq -nc --argjson c "$1" --arg e "$2" '{ok: false, code: $c, error: $e}' 2>/dev/null || printf '{"ok":false,"code":%d}\n' "$1"; fi
  exit "$1"
}
usage() { echo "usage: local-gate-status.sh [--ran-on HOST] [--json] [--dry-run] <owner/repo> <sha> <success|failure|error|pending> <suite> <rc> [target-url]" >&2
  [ "$json" = 1 ] && { jq -nc '{ok: false, code: 2, error: "usage"}' 2>/dev/null || printf '{"ok":false,"code":2}\n'; }
  exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --ran-on) [ $# -ge 2 ] || usage; ran_on=$2 given=1; shift 2 ;;
    --ran-on=*) ran_on=${1#--ran-on=} given=1; shift ;;
    --json) json=1; shift ;;
    --dry-run) dry=1; shift ;;
    --*) usage ;;
    *) break ;;
  esac
done
[ $# -ge 5 ] && [ $# -le 6 ] || usage
[ "$given" = 0 ] || [[ "$ran_on" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || die 2 "--ran-on must be a host name, not '$ran_on'"
repo=$1 sha=$2 state=$3 suite=$4 rc=$5 url=${6:-}
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die 2 "repo must be owner/name, not '$repo'"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die 2 "sha must be the full 40-hex commit (a short sha can resolve to another object later), not '$sha'"
case "$state" in success|failure|error|pending) ;; *) die 2 "state must be success, failure, error or pending, not '$state'" ;; esac
[[ "$rc" =~ ^[0-9]+$ ]] || die 2 "rc must be a number, not '$rc'"
[ -z "$url" ] || [[ "$url" =~ ^https?://[^[:space:]]+$ ]] || die 2 "target-url must be an http(s) URL"
posted_from=$(hostname -s 2>/dev/null || echo unknown); host=$posted_from; stamp=$(date +"%Y-%m-%d %H:%M %Z")
scrub_host() {   # scrub_host <text> <name>: each whole-word mention of <name>, in any case, becomes "lane host"
  local s=$1 lc_s=${1,,} lc_n=${2,,} out="" i=0 L=${#2}
  while [ "$i" -lt "${#s}" ]; do
    if [ "${lc_s:i:L}" = "$lc_n" ] && { [ "$i" = 0 ] || [[ ! "${s:i-1:1}" =~ [A-Za-z0-9] ]]; } \
       && [[ ! "${s:i+L:1}" =~ [A-Za-z0-9] ]]; then out+="lane host"; i=$((i+L))
    else out+=${s:i:1}; i=$((i+1)); fi
  done
  printf '%s' "$out"
}
vis=$(gh api "repos/$repo" --jq .private 2>/dev/null)
case "$vis" in true) visibility=private ;; false) visibility=public ;; *) visibility=unknown ;; esac
if [ "$visibility" = private ]; then
  [ -z "$ran_on" ] || [ "$ran_on" = "$host" ] || host="$ran_on (via $host)"
else   # public or unknown: no internal host in anything posted
  host="lane host"
  for h in "$posted_from" "$ran_on"; do
    [ -n "$h" ] && [ "$h" != unknown ] && suite=$(scrub_host "$suite" "$h")
  done
  if [ -n "$url" ]; then
    [[ "$url" =~ ^https?://([^/?#@]*@)?(\[[^]/]*\]|[^/:?#]+) ]] && uh=${BASH_REMATCH[2],,} || uh=""
    internal=0
    case "$uh" in ""|\[*|*.lan|*.local|*.internal|*.home|*.ts.net|localhost) internal=1 ;; *.*) ;; *) internal=1 ;; esac
    if [[ "$uh" =~ ^([0-9]+)\.([0-9]+)\.[0-9]+\.[0-9]+$ ]]; then
      a=${BASH_REMATCH[1]} b=${BASH_REMATCH[2]}
      { [ "$a" = 10 ] || [ "$a" = 127 ] || { [ "$a" = 192 ] && [ "$b" = 168 ]; } || { [ "$a" = 169 ] && [ "$b" = 254 ]; } \
        || { [ "$a" = 172 ] && [ "$b" -ge 16 ] && [ "$b" -le 31 ]; } || { [ "$a" = 100 ] && [ "$b" -ge 64 ] && [ "$b" -le 127 ]; }; } && internal=1
    fi
    for h in "$posted_from" "$ran_on"; do [ -n "$h" ] && [ "${uh%%.*}" = "${h,,}" ] && internal=1; done
    [ "$internal" = 0 ] || die 2 "on a public repo (or one whose visibility could not be read) the target url must not name an internal host ('$uh')"
  fi
fi
desc="$host: $suite rc $rc ($stamp)"; desc=${desc:0:140}
obj=""
if [ "$json" = 1 ]; then   # built BEFORE anything is posted: no working jq, nothing posted
  obj=$(jq -nc --arg repo "$repo" --arg sha "$sha" --arg state "$state" --arg desc "$desc" --arg url "$url" \
          --arg host "$posted_from" --arg ran_on "$ran_on" --arg vis "$visibility" --argjson dry "$([ "$dry" = 1 ] && echo true || echo false)" \
          '{ok: true, dry_run: $dry, repo: $repo, sha: $sha, state: $state, context: "local-gate", description: $desc,
            target_url: (if $url == "" then null else $url end), host: $host, ran_on: (if $ran_on == "" then null else $ran_on end), visibility: $vis, id: null}' 2>/dev/null) \
    && [[ "$obj" == \{*\} ]] || { echo "local-gate-status: --json needs a working jq; nothing posted" >&2; printf '{"ok":false,"code":5}\n'; exit 5; }
fi
args=(-X POST "repos/$repo/statuses/$sha" -f state="$state" -f context=local-gate -f description="$desc")
[ -z "$url" ] || args+=(-f target_url="$url")
if [ "$dry" = 1 ]; then
  if [ "$json" = 1 ]; then printf '%s\n' "$obj"
  else echo "local-gate-status: dry run, nothing posted: would POST repos/$repo/statuses/$sha state=$state context=local-gate · $desc${url:+ · $url}"; fi
  exit 0
fi
out=$(gh api "${args[@]}" --jq '"\(.context) \(.state) id \(.id)"' 2>&1) || die 3 "gh refused the status on $repo@${sha:0:12}: ${out:0:200}"
if [ "$json" = 1 ]; then
  id=null; [[ "$out" =~ \ id\ ([0-9]+)$ ]] && id=${BASH_REMATCH[1]}
  printf '%s\n' "$obj" | jq -c --argjson id "$id" '.id = $id' 2>/dev/null || printf '%s\n' "$obj"
else
  echo "local-gate-status: $repo@${sha:0:12} ← $out · $desc"
fi
