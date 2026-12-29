#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/lane-tmp-run.sh, applied to a COPY, must turn
# tests/test-lane-tmp-run.sh red; one per rule of heavy-run.sh's use of it, applied to a copy of the tree, must turn that
# copy's tests/test-heavy-run.sh red. A mutation whose text is not found once prints NOT APPLIED and fails the harness.
# ONLY=<regex> runs the mutations whose names match.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lane-tmp.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
apply() {   # apply <file> <old> <new>: exit 3 unless <old> occurs exactly once
  OLD="$2" NEW="$3" python3 -I - "$1" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
}
m() {   # a mutation of lane-tmp-run.sh, judged by test-lane-tmp-run.sh
  [[ "$1" =~ ${ONLY:-.} ]] || return 0
  cp "$R/scripts/lane-tmp-run.sh" "$T/s.sh"
  apply "$T/s.sh" "$2" "$3" || { echo "$1: NOT APPLIED"; na=$((na+1)); return; }
  if LTR_SCRIPT="$T/s.sh" timeout 300 bash "$R/tests/test-lane-tmp-run.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
h() {   # a mutation of heavy-run.sh in a copy of the tree, judged by that copy's test-heavy-run.sh
  [[ "$1" =~ ${ONLY:-.} ]] || return 0
  rm -rf "$T/tree"; mkdir -p "$T/tree"; cp -r "$R/scripts" "$R/tests" "$T/tree/"
  apply "$T/tree/scripts/heavy-run.sh" "$2" "$3" || { echo "$1: NOT APPLIED"; na=$((na+1)); return; }
  if timeout 900 env -u CLAUDECODE bash "$T/tree/tests/test-heavy-run.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "the directory not removed"          '[ -n "$d" ] && rm -rf -- "$d"' ':'
m "the job not killed with the wrapper" 'if [ -n "$child" ] && kill "$child" 2>/dev/null; then' 'if false; then'
m "a second signal cuts the cleanup short" "  trap '' TERM INT HUP   #" '  #'
m "no KILL for a job that ignores TERM" '    kill -KILL "$child" 2>/dev/null
' ''
m "the cleanup trap never armed" 'trap cleanup EXIT
trap' 'trap - EXIT
trap'
# (deleting the TERM trap is an equivalent mutant: bash's default death by TERM is 143 and still runs the EXIT trap)
m "TERM ignored"                       "trap 'exit 143' TERM" "trap '' TERM"
m "INT and HUP not trapped"            "trap 'exit 130' INT HUP" ':'
m "the job's status dropped"           'exit "$rc"' 'exit 0'
m "a tmpfs base accepted"              '"$fs" = tmpfs ]' '"$fs" = never ]'
m "LANE_TMP_ALLOW_TMPFS ignored"       '[ "${LANE_TMP_ALLOW_TMPFS:-0}" != 1 ] || return 1' ':'
m "the base made before the tmpfs check" 'near=$canon; while' 'mkdir -p -- "$base"; near=$canon; while'
m "the check not made canonical"       'near=$canon; while' 'near=$base; while'
m "no check after the mkdir"           'if ram "$canon"; then' 'if false; then'
m "the canonical path used for TMPDIR" 'mktemp -d "$base/XXXXXX"' 'mktemp -d "$canon/XXXXXX"'
m "an unreadable filesystem taken for a disk" '[ -z "$fs" ] || [ "$fs" = tmpfs ]' '[ "$fs" = tmpfs ]'
m "df's failure ignored"               '2>/dev/null) || return 0' '2>/dev/null) || :'
m "a control character in the base accepted" '*[[:cntrl:]]*) echo' 'never-matches) echo'
m "no check on the run dir"            'if ram "$d"; then' 'if false; then'
m "the shared base removed on a refusal" 'LANE_TMP_ALLOW_TMPFS=1; not run" >&2
  exit 78' 'LANE_TMP_ALLOW_TMPFS=1; not run" >&2
  rmdir -- "$base" 2>/dev/null; exit 78'
m "the job gets SIGINT ignored"        'env --default-signal=INT,QUIT -- "$@" &' '"$@" &'
m "no PYTHONPYCACHEPREFIX"             'PYTHONPYCACHEPREFIX="$d/pyc" ' ''
m "no command accepted"                '[ $# -ge 1 ] ||' 'true ||'
m "the default base outside ~/.cache"  '/.cache/hr}' '/hr}'
m "the old per-lane base"              '/.cache/hr}' '/.cache/${LANE:-lane}/tmp}'
m "a longer base name"                 '/.cache/hr}' '/.cache/heavy-run}'
m "HEAVY_RUN_WHO picks the base"       '/.cache/hr}' '/.cache/${HEAVY_RUN_WHO:-hr}}'
m "a length note on the job's stderr"  'export TMPDIR="$d"' '[ ${#d} -lt 40 ] || echo "lane-tmp-run: TMPDIR $d is long" >&2
export TMPDIR="$d"'
m "the old run. prefix"                'mktemp -d "$base/XXXXXX"' 'mktemp -d "$base/run.XXXXXX"'
m "one shared directory, not a fresh one" 'd=$(mktemp -d "$base/XXXXXX") ||' 'd="$base"; mkdir -p "$d" ||'
m "the base made under the caller's umask" '(umask 077 && mkdir -p -- "$base")' 'mkdir -p -- "$base"'
m "an owned writable base left writable" '&& chmod go-w -- "$base"' '&& :'
m "the base made 0700 by chmod, setgid lost" 'chmod go-w -- "$base"' 'chmod 700 -- "$base"'
h "heavy-run: the job not wrapped"      'if [ -f "$LTR" ]; then JOB=' 'if false; then JOB='
h "heavy-run: a per-lane base again"   'JOB=(bash "$LTR" "$@")' 'JOB=(env LANE_TMP_BASE="$HOME/.cache/$WHO/tmp" bash "$LTR" "$@")'
h "heavy-run: the script looked up in the working dir" 'LTR="$(dirname -- "$(readlink -f -- "$0")")/lane-tmp-run.sh"' 'LTR="./lane-tmp-run.sh"'
echo "perturb-lane-tmp-run: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
