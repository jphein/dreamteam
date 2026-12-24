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
sbase=$(realpath -m -- "${DREAMTEAM_SRVWT_BASE:-$HOME/srv/wt}") && sdir=$(realpath -m -- "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}") \
  || { echo "srv-wt-stale: the base or the checks dir could not be resolved; not published" >&2; exit 1; }
if [ "$sbase" = / ] || [ "$sdir" = "$sbase" ] || [[ "$sdir" == "$sbase"/* ]]; then
  printf 'srv-wt-stale: the checks dir %s is under %s: the check never writes there; not published\n' \
    "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}" "$sbase" >&2
  exit 1
fi
out=$(python3 -I "$ROOT/scripts/lib/srv_wt_stale.py" 2>/dev/null)
st=${out%%$'\t'*}; fact=${out#*$'\t'}
case "$st" in
  ok|warn|fail) [ "$fact" != "$out" ] && [ -n "$fact" ] || { st=fail; fact="the measurer printed no line"; } ;;
  *) st=fail; fact="the measurer failed (no status line)" ;;
esac
# the per-directory list rides in the JSON sidecar's items (owner, MiB, name, why), so the Watch can show it; only
# this run's list: a fail writes no list, so its sidecar carries none rather than last week's
export CHECK_LINE_JSON=1
if [ "$st" = fail ]; then unset CHECK_LINE_ITEMS; else export CHECK_LINE_ITEMS="$DREAMTEAM_SRVWT_OUT"; fi
check_line "$NAME" "$st" "$fact" "$OWNER"
exit $?
