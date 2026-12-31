#!/usr/bin/env bash
# dreamteam — lane-workdir.sh <lane> <task> | --check PATH...: a lane's per-run working state (gate comments, PR
# bodies, ship stages, bundles, payloads) goes in ${XDG_STATE_HOME:-~/.local/state}/lane-work/<lane>/<task>/, never
# in a Syncthing'd tree, where each rewrite is copied to every other host (Flow 6d0bc531). Prints the dir and makes it
# (0700); refuses a result under a synced root. --check: 0 when no PATH is under a synced root, 22 naming the first.
# The rules and limits are in scripts/lib/lane_workdir.py (`lane-workdir.sh --help`).
# Exit 0 ok · 22 a bad argument, name or synced result (nothing made) · 3 the dir could not be made.
set -euo pipefail
# the module needs Python 3.10+ (strict realpath); checked here, before it is loaded, so a python3 too old even to parse
# it gets the same clean refusal
python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null ||
  { echo "lane-workdir: needs Python 3.10+ (python3 is older, or missing)" >&2; exit 22; }
exec python3 -I "$(cd "$(dirname "$0")" && pwd)/lib/lane_workdir.py" "$@"
