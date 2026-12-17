#!/usr/bin/env bash
# dreamteam — local-gate-status.sh [--ran-on HOST] <owner/repo> <sha> <success|failure|error|pending> <suite> <rc> [target-url]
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
# (friction e46c651, dreamteam#478's status 61840663376 said "familiar"). --ran-on goes first,
# before the positionals. REST only (`gh api repos/…/statuses/<sha>`; the fleet's rule: no GraphQL). Secrets never ride argv: gh carries its own auth.
#
# EXIT CODES: 0 posted · 2 usage (bad repo, sha not 40 hex, unknown state, rc not a number) · 3 gh refused (auth,
# network, no such sha). The state you pass is what GitHub stores: pass "failure" when rc != 0, this script does not
# infer it (a gate that printed nothing and exited 0 is the caller's problem to notice, not this script's to hide).
set -uo pipefail
usage() { echo "usage: local-gate-status.sh [--ran-on HOST] <owner/repo> <sha> <success|failure|error|pending> <suite> <rc> [target-url]" >&2; exit 2; }
ran_on= given=0
case "${1:-}" in
  --ran-on) [ $# -ge 2 ] || usage; ran_on=$2 given=1; shift 2 ;;
  --ran-on=*) ran_on=${1#--ran-on=} given=1; shift ;;
esac
[ $# -ge 5 ] && [ $# -le 6 ] || usage
[ "$given" = 0 ] || [[ "$ran_on" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || { echo "local-gate-status: --ran-on must be a host name, not '$ran_on'" >&2; exit 2; }
repo=$1 sha=$2 state=$3 suite=$4 rc=$5 url=${6:-}
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "local-gate-status: repo must be owner/name, not '$repo'" >&2; exit 2; }
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "local-gate-status: sha must be the full 40-hex commit (a short sha can resolve to another object later), not '$sha'" >&2; exit 2; }
case "$state" in success|failure|error|pending) ;; *) echo "local-gate-status: state must be success, failure, error or pending, not '$state'" >&2; exit 2 ;; esac
[[ "$rc" =~ ^[0-9]+$ ]] || { echo "local-gate-status: rc must be a number, not '$rc'" >&2; exit 2; }
[ -z "$url" ] || [[ "$url" =~ ^https?://[^[:space:]]+$ ]] || { echo "local-gate-status: target-url must be an http(s) URL" >&2; exit 2; }
host=$(hostname -s 2>/dev/null || echo unknown); stamp=$(date +"%Y-%m-%d %H:%M %Z")
[ -z "$ran_on" ] || [ "$ran_on" = "$host" ] || host="$ran_on (via $host)"
desc="$host: $suite rc $rc ($stamp)"; desc=${desc:0:140}
args=(-X POST "repos/$repo/statuses/$sha" -f state="$state" -f context=local-gate -f description="$desc")
[ -z "$url" ] || args+=(-f target_url="$url")
out=$(gh api "${args[@]}" --jq '"\(.context) \(.state) id \(.id)"' 2>&1) || { echo "local-gate-status: gh refused the status on $repo@${sha:0:12}: ${out:0:200}" >&2; exit 3; }
echo "local-gate-status: $repo@${sha:0:12} ← $out · $desc"
