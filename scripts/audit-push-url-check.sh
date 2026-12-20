#!/usr/bin/env bash
# dreamteam — CHECK audit-push-url: an audit clone that can push to a public repository (docs/CHECKS.md).
#
#   audit-push-url-check.sh            look at the roots, publish the line
#   audit-push-url-check.sh --list     also print the findings (stdout), after the line
#
# The rule (2026-12-13, Flow da8f83d0): audit and exploit work stays in a local clone whose push URL is disabled
# (`git remote set-url --push <remote> DISABLED-no-public-push`), in a bundle, or in a PRIVATE repository. That day,
# audit branches were pushed to a public fork. This check makes such a clone visible every day.
#
# An AUDIT clone: a repository with any local branch under `audit/` or `security-audit/`, or a file named AUDIT in its
#   git directory (`touch .git/AUDIT` in a clone made for audit work, before its first branch).
# A finding: an audit clone with a remote whose effective PUSH URL (`git remote get-url --push --all`: remote.<r>.pushurl,
#   else remote.<r>.url, after any pushInsteadOf rewrite) does not start with DISABLED and points at
#     - a GitHub repository that is public, or whose visibility cannot be read (unknown is never private), or
#     - any other network host (its visibility is unknown).
#   A local push target (a path, file://) is not a finding: nothing leaves the host.
# Visibility: $DREAMTEAM_AUDIT_VIS_CMD <owner/repo> (default `gh api repos/<owner/repo> --jq .visibility`, 30 s), which
#   prints public, private or internal. private and internal are not public; anything else, or a failure, is unknown.
#   Asked once per repository a run; a failed read is tried once more ($DREAMTEAM_AUDIT_RETRY_S, default 2 s, apart).
# A worktree of an audit clone shares its config and refs: it is the same clone, counted once under the first path.
#
# Line:  CHECK audit-push-url[-<host>] ok   · 0 of N audit clones can push to a public repo · daily, owner Sen
#        CHECK …                       warn · K of N audit clones can push to a public repo: <clone (remote → owner/repo,
#                                             public | visibility unknown)>, … (5 at most, then "and M more") · list: <file>
#        CHECK …                       fail · <root> unreadable or absent | not an absolute path | … · owner Sen
#        A repository git cannot read is counted unreadable and makes the line warn: it was not measured.
# Roots: $DREAMTEAM_AUDIT_ROOTS (colon-separated, absolute), else ~/Projects:~/srv:~/srv/wt. Top-level directories only.
#        A root that does not exist on this host is a fail, not a zero.
# Read-only: git config and ref reads only, GIT_OPTIONAL_LOCKS=0; no fetch, no status.
# State: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/audit-push-url.list (0600; clone, remote, owner/repo or URL, verdict).
# Exit:  0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"

LIST=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # set by the argument only, never inherited
case "${1:-}" in
  "") ;;
  --list) LIST=1 ;;
  *) echo "usage: audit-push-url-check.sh [--list]" >&2; exit 22 ;;
esac
[ "$#" -le 1 ] || { echo "usage: audit-push-url-check.sh [--list]" >&2; exit 22; }

umask 077
export GIT_OPTIONAL_LOCKS=0
NAME="$(check_name audit-push-url)"
OWNER="daily, owner Sen"
case "${XDG_STATE_HOME:-/}" in /*) ;; *) check_line "$NAME" fail "XDG_STATE_HOME is not absolute" "$OWNER"; exit $? ;; esac
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam"
mkdir -p "$STATE" 2>/dev/null && [ -d "$STATE" ] || { check_line "$NAME" fail "no state dir" "$OWNER"; exit $?; }

roots_raw="${DREAMTEAM_AUDIT_ROOTS:-$HOME/Projects:$HOME/srv:$HOME/srv/wt}"
case "$roots_raw" in *$'\n'*|*$'\r'*) check_line "$NAME" fail "DREAMTEAM_AUDIT_ROOTS holds a newline" "$OWNER"; exit $? ;; esac
IFS=: read -r -a ROOTS <<< "$roots_raw"

declare -A VIS_SEEN=()
vis_once() {   # vis_once <owner/repo>: one read; public | private | internal, or nothing
  local v
  if [ -n "${DREAMTEAM_AUDIT_VIS_CMD:-}" ]; then
    local -a c; read -r -a c <<< "$DREAMTEAM_AUDIT_VIS_CMD"
    v=$("${c[@]}" "$1" 2>/dev/null) || v=""
  else
    v=$(timeout 30 gh api "repos/$1" --jq .visibility 2>/dev/null) || v=""
  fi
  case "$v" in public|private|internal) printf '%s' "$v" ;; esac
}
vis() {   # vis <owner/repo>: one answer per repository a run (cached); a failed read is tried once more
  local v
  if [ -z "${VIS_SEEN[$1]+x}" ]; then
    v=$(vis_once "$1"); [ -n "$v" ] || { sleep "${DREAMTEAM_AUDIT_RETRY_S:-2}"; v=$(vis_once "$1"); }
    VIS_SEEN[$1]=$v
  fi
  printf '%s' "${VIS_SEEN[$1]}"
}

gh_repo() {   # gh_repo <url>: owner/repo for a GitHub URL (https, ssh://, scp-like), else nothing
  local u=$1 p
  case "$u" in
    https://github.com/*|http://github.com/*|ssh://git@github.com/*|git://github.com/*) p=${u#*://*/} ;;
    git@github.com:*) p=${u#git@github.com:} ;;
    *) return 1 ;;
  esac
  p=${p%/}; p=${p%.git}
  [[ "$p" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || return 1
  printf '%s' "$p"
}

is_local() {   # is_local <url>: a path or file:// URL (nothing leaves the host)
  case "$1" in /*|./*|../*|file://*) return 0 ;; esac
  case "$1" in *://*|*@*:*) return 1 ;; esac
  [[ "$1" == *:* ]] && return 1    # host:path is scp-like ssh
  return 0                          # a bare relative path
}

unreadable() {   # unreadable <dir>: not measured; counted, and named in the list
  n_unread=$((n_unread + 1)); printf '%s\t-\t-\tunreadable\n' "$1" >> "$tmp"
}

tmp="$(mktemp "$STATE/.audit-push-url.list.XXXXXX" 2>/dev/null)" || { check_line "$NAME" fail "cannot create a temp file in the state dir" "$OWNER"; exit $?; }
trap 'rm -f -- "$tmp"' EXIT

n_audit=0; n_find=0; n_unread=0; names=(); n_roots=0; declare -A CLONE_SEEN=()
for r in "${ROOTS[@]}"; do
  [ -n "$r" ] || continue
  n_roots=$((n_roots + 1))
  case "$r" in /*) ;; *) check_line "$NAME" fail "root '${r//[^[:print:]]/?}' is not an absolute path" "$OWNER"; exit $? ;; esac
  [ -d "$r" ] && [ -r "$r" ] && [ -x "$r" ] || { check_line "$NAME" fail "root ${r/#$HOME/\~} unreadable or absent" "$OWNER"; exit $?; }
  for d in "$r"/*/; do
    d=${d%/}
    [ -e "$d/.git" ] || continue
    gd=$(git -C "$d" rev-parse --absolute-git-dir 2>/dev/null) && cd_=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
      && refs=$(git -C "$d" for-each-ref --format='%(refname)' refs/heads/audit/ refs/heads/security-audit/ 2>/dev/null) \
      || { unreadable "$d"; continue; }
    [ -n "$refs" ] || [ -e "$gd/AUDIT" ] || [ -e "$cd_/AUDIT" ] || continue
    # a worktree shares its repository's config and refs: the same clone, counted and named once (the first path seen)
    [ -z "${CLONE_SEEN[$cd_]+x}" ] || continue
    CLONE_SEEN[$cd_]=1
    n_audit=$((n_audit + 1))
    remotes=$(git -C "$d" remote 2>/dev/null) || { unreadable "$d"; continue; }
    found=""
    while IFS= read -r rem; do
      [ -n "$rem" ] || continue
      urls=$(git -C "$d" remote get-url --push --all "$rem" 2>/dev/null) || {   # no URL read is no proof of no push: counted
        printf '%s\t%s\t%s\t%s\n' "$d" "$rem" "?" "push URL unreadable" >> "$tmp"
        found="${found:-$rem → push URL unreadable}"; continue; }
      while IFS= read -r u; do
        [ -n "$u" ] || continue
        case "$u" in DISABLED*) continue ;; esac
        if repo=$(gh_repo "$u"); then
          v=$(vis "$repo")
          case "$v" in private|internal) continue ;; public) verdict=public ;; *) verdict="visibility unknown" ;; esac
          printf '%s\t%s\t%s\t%s\n' "$d" "$rem" "$repo" "$verdict" >> "$tmp"
          [ -n "$found" ] || found="$rem → $repo, $verdict"
        elif is_local "$u"; then
          continue
        else
          printf '%s\t%s\t%s\t%s\n' "$d" "$rem" "${u//[^[:print:]]/?}" "visibility unknown" >> "$tmp"
          [ -n "$found" ] || found="$rem → a non-GitHub host, visibility unknown"
        fi
      done <<< "$urls"
    done <<< "$remotes"
    if [ -n "$found" ]; then n_find=$((n_find + 1)); names+=("${d##*/} ($found)"); fi
  done
done
[ "$n_roots" -gt 0 ] || { check_line "$NAME" fail "no roots given" "$OWNER"; exit $?; }

listf="$STATE/audit-push-url.list"
mv -T -f -- "$tmp" "$listf" 2>/dev/null || { check_line "$NAME" fail "cannot write the list" "$OWNER"; exit $?; }
trap - EXIT

unread=""; [ "$n_unread" -gt 0 ] && unread=", $n_unread repositories unreadable"
if [ "$n_find" -gt 0 ]; then
  shown=$(IFS=';'; printf '%s' "${names[*]:0:5}" | sed 's/;/, /g')
  [ "$n_find" -gt 5 ] && shown="$shown and $((n_find - 5)) more"
  status=warn; fact="$n_find of $n_audit audit clones can push to a public repo: $shown$unread"; next="list: ${listf/#$HOME/\~}"
elif [ "$n_unread" -gt 0 ]; then
  status=warn; fact="0 of $n_audit audit clones can push to a public repo$unread"; next="list: ${listf/#$HOME/\~}"
else
  status=ok; fact="0 of $n_audit audit clones can push to a public repo"; next="$OWNER"
fi
check_line "$NAME" "$status" "$fact" "$next"; rc=$?
[ "$LIST" = 1 ] && cat -- "$listf"
exit "$rc"
