#!/usr/bin/env bash
# dreamteam — the local-only allowlist of CHECK unpushed-commits, edited one line at a time (issue 372).
#   unpushed-local-only.sh add [--kind no-remote|ahead|no-bundle] <path> <reason> [who]   (kind default no-remote; `ahead` excuses the ahead finding of a fork with a remote;
#                                                      `no-bundle` excuses the ahead finding too and the repo is never bundled)
#   unpushed-local-only.sh list                        print the list
#   unpushed-local-only.sh remove <path>               drop it again; the repo is a finding once more
# List: ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv}, `path<TAB>reason<TAB>date<TAB>who`.
# One change under a lock (<list>.lock, waits 10 s, then exit 75), made from the LIVE file read inside the lock, as in
# owner-map.sh (nobody writes the list whole from a copy); temp file in the same directory, then rename.
# Refused (exit 4): no reason, a tab or newline in a field, a path not absolute or not under the roots
# (~/Projects, ~/srv, after realpath); the line records the resolved (canonical) path. Exit 3: already listed. 75: the lock is held. 22: usage.
# add: 1 when the list or lock file is refused or unreadable, the list changed during the edit, or a write or sync failed.
# remove: 1 ONLY when the path is not listed; every refusal or failure above is 22 for remove.
# Every edit fsyncs the temp file, renames it, then fsyncs the directory before it reports success. The new list is a NEW
# file, mode 0600, owned by the invoking user: the old file's mode, group, ACLs and xattrs are not kept.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
exec python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" "$@"
