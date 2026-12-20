#!/usr/bin/env bash
# dreamteam — testing-log.sh: the per-PR testing-log fragments in docs/testing-log/ (Flow row 61ae382b).
#
#   testing-log.sh name <branch> [YYYY-MM-DD]      print the fragment file name for a branch: <date>-<slug>.md
#   testing-log.sh list [--since YYYY-MM-DD]       every fragment, newest date first: "<date>  <file>  <first line>"
#
# Why: every PR used to append a line to one file, docs/TESTING-LOG.md, and two PRs conflicted on it (2026-12-15,
# 2026-12-18: dt#504-508 each conflicted after a sibling merged). Now each PR writes its OWN file,
# docs/testing-log/<date>-<branch-slug>.md, so two sibling branches never touch the same path and both apply to
# main. The date is the PR's opening day (default today); the slug is the branch name folded to lowercase letters,
# digits and hyphens (feat/Foo_bar -> feat-foo-bar). docs/TESTING-LOG.md is frozen; do not append to it.
#
# `list` reads the date from the file name, not from git or mtime, so a checkout, a rebase or a copy never reorders it.
# README.md and any name outside the rule are not fragments and are left out of the list. A missing directory is an
# error (exit 1), never an empty list. Seam for tests: TESTING_LOG_ROOT (the repo root).
set -uo pipefail
ROOT="${TESTING_LOG_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
D="$ROOT/docs/testing-log"
DATE_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
die() { echo "testing-log.sh: $*" >&2; exit "${2:-2}"; }
valid_date() { [[ "$1" =~ $DATE_RE ]] && date -d "$1" +%F >/dev/null 2>&1 && [ "$(date -d "$1" +%F)" = "$1" ]; }

cmd="${1:-list}"; [ $# -gt 0 ] && shift
case "$cmd" in
  name)
    branch="${1:-}"; day="${2:-$(date +%F)}"
    [ -n "$branch" ] || die "name: a branch name is required"
    valid_date "$day" || die "name: '$day' is not a date (YYYY-MM-DD)"
    slug=$(printf '%s' "$branch" | tr 'A-Z' 'a-z' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    [ -n "$slug" ] || die "name: '$branch' has no letters or digits to make a slug from"
    printf '%s-%s.md\n' "$day" "$slug"
    ;;
  list)
    since=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --since) since="${2:-}"; valid_date "$since" || die "list: --since needs a date (YYYY-MM-DD), got '$since'"; shift 2 ;;
        *) die "list: unknown argument '$1'" ;;
      esac
    done
    [ -d "$D" ] || die "list: $D is not a directory" 1
    for f in "$D"/*.md; do
      [ -f "$f" ] || continue
      b=$(basename "$f")
      [[ "$b" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})-[a-z0-9-]+\.md$ ]] || continue
      day="${BASH_REMATCH[1]}"
      if [ -n "$since" ] && [[ "$day" < "$since" ]]; then continue; fi
      first=$(head -n 1 "$f" | cut -c1-100)
      printf '%s  %s  %s\n' "$day" "$b" "$first"
    done | sort -r
    ;;
  *) die "usage: testing-log.sh name <branch> [date] | list [--since date]" ;;
esac
