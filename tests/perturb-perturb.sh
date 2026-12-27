#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/perturb.sh, each applied to its own COPY; each must turn
# tests/test-perturb.sh red. Four run at a time (JOBS=n changes it): every run has its own copy and its own temp dir.
# A mutation whose text is not found exactly once prints NOT APPLIED, one that does not parse NOT VALID; both fail.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-perturb.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
n=0
m() {   # $1 = name, $2 = old text, $3 = new text
  n=$((n+1)); local d="$T/$n" out; mkdir "$d"; cp "$R/scripts/perturb.sh" "$d/s.sh"
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-4}" ]; do wait -n; done
  {
    if ! OLD="$2" NEW="$3" python3 -I - "$d/s.sh" <<'E'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
E
    then echo "NOT APPLIED: $1"
    elif ! bash -n "$d/s.sh" 2>/dev/null; then echo "NOT VALID: $1"
    else
      out=$(PERTURB_SCRIPT="$d/s.sh" timeout 300 bash "$R/tests/test-perturb.sh" 2>&1)
      if [ $? = 0 ]; then echo "STILL GREEN: $1"; else echo "red: $1 [$(grep -c '^FAIL' <<<"$out")] $(grep -m1 '^FAIL' <<<"$out" | cut -c1-110)"; fi
    fi > "$d/verdict"
  } &
}
m 'dirty tree not refused'          'd=$(dirt); [ -z "$d" ] || refuse "the tree is dirty' 'd=""; [ -z "$d" ] || refuse "the tree is dirty'
m 'only the file is looked at'      'status --porcelain --untracked-files=no)' 'status --porcelain --untracked-files=no -- "$F")'
m 'hidden edit not seen'            '|| echo "$F differs from ${BASE:0:12}"' '|| :'
m 'untracked files refuse'          '--untracked-files=no' '--untracked-files=normal'
m 'no baseline verdict'             '[ "$rc" = 0 ] || { tail' 'true || { tail'
m 'baseline dirt ignored'           'd=$(dirt); [ -z "$d" ] || refuse "the test itself' 'd=""; [ -z "$d" ] || refuse "the test itself'
m 'no-op sed accepted'              '! cmp -s -- "$F" "$T/new" ||' 'true ||'
m 'sed may write files'             'sed --sandbox -e' 'sed -e'
m 'never restored'                  '[ "$mutated" = 1 ] || return 0' 'return 0'
m 'restored from HEAD, not the start' 'checkout -q "$BASE" --' 'checkout -q HEAD --'
m 'checkout hooks run'              '-c core.hooksPath=/dev/null ' ''
m 'no exit trap'                    'trap finish EXIT' ':'
m 'child left running'              'kill -TERM -- "-$child"' ':'
m 'only the leader is stopped'      'kill -TERM -- "-$child"' 'kill -TERM -- "$child"'
m 'moved HEAD not seen'             '[ "$(git rev-parse HEAD)" = "$BASE" ] ||' 'true ||'
m 'timeout is a red'                '124 | 126 | 127) ;;' '126 | 127) ;;'
m 'not executable is a red'         '124 | 126 | 127) ;;' '124 | 127) ;;'
m 'not found is a red'              '124 | 126 | 127) ;;' '124 | 126) ;;'
m 'killed is a red'                 '[ "$rc" -gt 128 ] ||' 'false ||'
m 'green reported as red'           'catches this mutation"; exit 1' 'catches this mutation"; exit 0'
m 'output not shown'                'restore || exit 5
tail -n 15 "$T/out"' 'restore || exit 5'
m 'symlink accepted'                '[ -f "$F" ] && [ ! -L "$F" ]' '[ -f "$F" ]'
m 'untracked file accepted'         '= "$F" ] || refuse "$F is not a tracked' '= "$F" ] || true "$F is not a tracked'
m 'any directory accepted'          '= "$W" ] || refuse "$W is not the top' '= "$W" ] || true "$W is not the top'
m 'caller GIT_DIR used'             'unset $(git rev-parse --local-env-vars)' ':'
m 'bytecode cache on'               'export PYTHONDONTWRITEBYTECODE=1' 'export PYTHONDONTWRITEBYTECODE=0'
m 'separator not needed'            '[ "$4" = -- ] ||' 'true ||'
wait
cat "$T"/*/verdict | sort
red=$(cat "$T"/*/verdict | grep -c '^red: ')
echo "perturb perturb: $red red of $n"; [ "$red" = "$n" ]
