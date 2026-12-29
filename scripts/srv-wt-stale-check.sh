#!/usr/bin/env bash
# dreamteam — CHECK srv-wt-stale: which big, quiet gate clones and bundle extracts under ~/srv/wt should their owners
# review for removal? (docs/CHECKS.md; Flow row f68b1730, Sen 2026-12-22 13:3x)
#
#   srv-wt-stale-check.sh
#
# On 2026-12-22 a lane host's root was at 96 %: ~/srv/wt held 76 GB of gate clones and bundle extracts, most with no
# remote or no .git, which prune-nights may never touch (its rule wants a clean clone whose tip is on the forge). They
# belong to the lanes that made them. This CHECK lists them PER OWNER, weekly, as review candidates: nothing here
# proves a dir holds no uncommitted, unpushed or untracked work, so each owner checks before removing one. It never
# deletes, moves or writes anything under the base (its list, its stderr file and the checks dir included: one of
# them under the base is a fail, and a checks dir there means nothing is published, exit 1). The rule and every
# limit are in scripts/lib/srv_wt_stale.py's header.
#
# Line:  CHECK srv-wt-stale[-<host>] ok   · no dir under <base> is over 1024 MiB and quiet > 72 h · weekly, owner Sen
#        CHECK …                     warn · <n> dirs under <base> over 1024 MiB, quiet > 72 h, no process, no lane cwd:
#                                           <G> G: <owner> <G> G (<n>), …; list <tsv>; review candidates: the owner
#                                           checks each for uncommitted, unpushed or untracked work before removing it · …
#        CHECK …                     fail · <what could not be read or measured> · weekly, owner Sen  (unknown is never ok)
# Exit:   0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
[ "$#" -eq 0 ] || { echo "usage: srv-wt-stale-check.sh" >&2; exit 22; }

NAME=$(check_name srv-wt-stale)
OWNER="weekly, owner Sen"
export DREAMTEAM_SRVWT_OUT="${DREAMTEAM_SRVWT_OUT:-$HOME/.local/state/dreamteam/srv-wt-stale.tsv}"
# The publisher's checks dir under the base (or an alias of it): any line published there, a fail too, is a write
# under the base, so nothing runs and nothing is published: exit 1 with the reason on stderr. Checked here, before the
# measurer, so no setting, destination or early return of the measurer can skip it (xreview #640 r3, r4). Both are
# resolved like the measurer resolves them (realpath, missing parts kept), and the defaults are the same.
# Every byte of a name is kept: $( ) strips ALL trailing newlines, one of which may be the name's own, so realpath's
# output carries a sentinel and exactly its own newline is removed (xreview #640 r5: a base named "wt<LF>").
canon() {   # canon VAR PATH
  local r; r=$(realpath -m -- "$2" && printf x) || return 1
  r=${r%x}; printf -v "$1" '%s' "${r%$'\n'}"
}
# The base dir's identity (device:inode), held from the first call when it exists: a base renamed while the measurer
# ran no longer matches by its spelling, so the checks dir and each of its ancestors are compared with it, and the
# base's own dir is never published in wherever it went (xreview #641 r1). A part that cannot be stat'ed (absent, or
# under a dir that cannot be searched) is passed over: nothing can be published through it either.
BID=; BID_SET=
guard() {   # 0: the checks dir is not at or under the base, nor in the base's own dir; else 1, the reason on stderr
  local sbase sdir p id
  CDIR=
  canon sbase "${DREAMTEAM_SRVWT_BASE:-$HOME/srv/wt}" && canon sdir "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}" \
    || { echo "srv-wt-stale: the base or the checks dir could not be resolved; not published" >&2; return 1; }
  if [ "$sbase" = / ] || [ "$sdir" = "$sbase" ] || [[ "$sdir" == "$sbase"/* ]]; then
    printf 'srv-wt-stale: the checks dir %s is under %s: the check never writes there; not published\n' \
      "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}" "$sbase" >&2
    return 1
  fi
  # the base reached through another mount of it (a bind of <base>/sub onto the checks dir or above it): realpath and
  # the identity walk below both miss that, so the mount table is asked, as the measurer's writers ask it. A table that
  # cannot be read, or a helper that fails, is refused (fail closed; #642 post-merge r1)
  local why rc
  why=$(python3 -I "$ROOT/scripts/lib/srv_wt_stale.py" --mount-check "$sbase" "$sdir" 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ] || [ -n "$why" ]; then
    printf 'srv-wt-stale: the checks dir %s: %s; not published\n' "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}" \
      "${why:-its dir could not be checked against the base (the mount check failed)}" >&2
    return 1
  fi
  CDIR=$sdir
  [ -n "$BID_SET" ] || { BID_SET=1; BID=$(stat -c '%d:%i' -- "$sbase" 2>/dev/null) || BID=; }
  [ -n "$BID" ] || return 0
  p=$sdir
  while :; do
    if id=$(stat -c '%d:%i' -- "$p" 2>/dev/null) && [ "$id" = "$BID" ]; then
      printf 'srv-wt-stale: the checks dir %s is in the base'"'"'s own dir, moved during the run: the check never writes there; not published\n' \
        "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}" >&2
      return 1
    fi
    [ "$p" = / ] && break
    p=${p%/*}; p=${p:-/}
  done
}
guard || exit 1
# A destination of the run that is one of this check's own published files, or both destinations one file, would be
# overwritten and then named wrongly: a fail is published and the measurer is not run (xreview #641 r5). Compared as
# the writers write them: the dir resolved, the name kept (an alias of the checks dir counts).
pdest() {   # pdest VAR PATH
  local p=$2 d dd
  case "$p" in */*) ;; *) p=./$p ;; esac
  dd=${p%/*}; [ -n "$dd" ] || dd=/
  canon d "$dd" || return 1
  printf -v "$1" '%s' "${d%/}/${p##*/}"
}
clash_check() {   # sets clash to the reason, or empty; CDIR is the checks dir as the last guard resolved it
  local po pe x cd=${CDIR%/}   # a checks dir of / holds /<name>.line, never //<name>.line (xreview #641 r6)
  clash=
  if pdest po "$DREAMTEAM_SRVWT_OUT" && pdest pe "${DREAMTEAM_SRVWT_ERR:-$HOME/.local/state/dreamteam/srv-wt-stale.err}"; then
    for x in line json; do
      [ "$po" = "$cd/$NAME.$x" ] && clash="the list file is this check's own .$x file in the checks dir: it would be overwritten"
      [ "$pe" = "$cd/$NAME.$x" ] && clash="the stderr file is this check's own .$x file in the checks dir: it would be overwritten"
    done
    [ "$po" = "$pe" ] && clash="the list file and the stderr file are one file: one would overwrite the other"
  else
    clash="the list file or the stderr file could not be resolved"
  fi
}
clash_check
if [ -n "$clash" ]; then
  st=fail; fact=$clash
else
  out=$(python3 -I "$ROOT/scripts/lib/srv_wt_stale.py" 2>/dev/null)
  st=${out%%$'\t'*}; fact=${out#*$'\t'}
  case "$st" in
    ok|warn|fail) [ "$fact" != "$out" ] && [ -n "$fact" ] || { st=fail; fact="the measurer printed no line"; } ;;
    *) st=fail; fact="the measurer failed (no status line)" ;;
  esac
fi
# the per-directory list rides in the JSON sidecar's items (owner, MiB, name, why), so the Watch can show it; only
# this run's list: a fail writes no list, so its sidecar carries none rather than last week's
export CHECK_LINE_JSON=1
# the list as the measurer wrote it: its dir resolved, its name kept (xreview #641 r3)
if [ "$st" = fail ]; then unset CHECK_LINE_ITEMS
else
  # through pdest, as the clash check resolves it: a list file directly in / has an empty dir part, which is / (#642
  # post-merge r1: realpath of "" failed, so the sidecar carried no items)
  if pdest od "$DREAMTEAM_SRVWT_OUT"; then export CHECK_LINE_ITEMS=$od; else unset CHECK_LINE_ITEMS; fi
fi
# again just before publishing: a base or checks dir that changed while the measurer ran (a link put in place of a
# missing part) is refused too (xreview #640 r5); what changes after this check is the stated residual race
guard || exit 1
# and the destinations again, against the checks dir as just resolved: a link repointed while the measurer ran may have
# put the list or the stderr file on a published file (xreview #641 r5); the line is then that fail, naming no list
clash_check
if [ -n "$clash" ]; then st=fail; fact=$clash; unset CHECK_LINE_ITEMS; fi
# published through the checks dir as resolved by that check, never its spelling: mkdir -p of "<base>/new/../../x"
# would make <base>/new on the way (xreview #641 r3)
export DREAMTEAM_CHECKS_DIR="$CDIR"
check_line "$NAME" "$st" "$fact" "$OWNER"
exit $?
