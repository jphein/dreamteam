#!/usr/bin/env bash
# dreamteam — the local-only allowlist of CHECK unpushed-commits, edited one line at a time (issue 372).
#   unpushed-local-only.sh add [--kind no-remote|ahead|no-bundle] <path> <reason> [who]   (kind default no-remote; `ahead` excuses the ahead finding of a fork with a remote;
#                                                      `no-bundle` excuses the ahead finding too and the repo is never bundled)
#   unpushed-local-only.sh list                        print the list
#   (no remove verb in this part: it comes back as its own change; `remove` exits 22. To drop a line, edit the file.)
# List: ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv}, `path<TAB>reason<TAB>date<TAB>who`.
# One change under a lock (<list>.lock, waits 10 s, then exit 75), made from the LIVE file read inside the lock, as in
# owner-map.sh (nobody writes the list whole from a copy); temp file in the same directory, then rename.
# Refused (exit 4): no reason, a tab or newline in a field, a path not absolute or not under the roots
# (~/Projects, ~/srv, after realpath); the line records the resolved (canonical) path. Exit 3: already listed. 1: the list or lock file is not a plain file of ours. 22: usage
# (any other verb, `remove` included).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
exec python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" "$@"
