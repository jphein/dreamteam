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
m 'untracked files refuse'          'status --porcelain --untracked-files=no)' 'status --porcelain --untracked-files=normal)'
m 'no baseline verdict'             '[ "$rc" = 0 ] || { tail' 'true || { tail'
m 'baseline dirt ignored'           'd=$(dirt)$(wtdirt); [ -z "$d" ] || refuse "the test itself' 'd=$(wtdirt); [ -z "$d" ] || refuse "the test itself'
m 'no-op sed accepted'              '! cmp -s -- "$WT/$F" "$T/new" ||' 'true ||'
m 'sed may write files'             'sed --sandbox -e' 'sed -e'
m 'mutation written to the real file' 'cat -- "$T/new" > "$WT/$F"' 'cat -- "$T/new" > "$F"'
m 'test runs in the real tree'      '( cd -- "$WT" && exec "$@" )' '( exec "$@" )'
m 'worktree hooks run'              'git -c core.hooksPath=/dev/null worktree add' 'git worktree add'
m 'ignored inputs not linked'       'mkdir -p -- "$WT/$(dirname -- "$g")" && ln -s -- "$W/$g" "$WT/$g"' ':'
m 'errexit inherited'               'set +e -uo pipefail' 'set -uo pipefail'
m 'test dirt in the worktree ignored' 'd=$(dirt)$(wtdirt); [ -z' 'd=$(dirt); [ -z'
m 'worktree HEAD move not seen'     'w=$(wtdirt 1); d=' 'w=""; d='
m 'no exit trap'                    'trap finish EXIT' ':'
m 'child left running'              'kill -TERM -- "-$child"' ':'
m 'only the leader is stopped'      'kill -TERM -- "-$child"' 'kill -TERM -- "$child"'
m 'moved HEAD not seen'             '[ "$(git rev-parse HEAD)" = "$BASE" ] ||' 'true ||'
m 'timeout is a red'                '124 | 126 | 127) ;;' '126 | 127) ;;'
m 'not executable is a red'         '124 | 126 | 127) ;;' '124 | 127) ;;'
m 'not found is a red'              '124 | 126 | 127) ;;' '124 | 126) ;;'
m 'killed is a red'                 '[ "$rc" -gt 128 ] ||' 'false ||'
m 'green reported as red'           'the editable-install NOTE)}"; exit 1' 'the editable-install NOTE)}"; exit 0'
m 'output not shown'                'run "$@"; rc=$?
tail -n 15 "$T/out"' 'run "$@"; rc=$?'
m 'symlink accepted'                '[ -f "$F" ] && [ ! -L "$F" ]' '[ -f "$F" ]'
m 'untracked file accepted'         '= "$F" ] || refuse "$F is not a tracked' '= "$F" ] || true "$F is not a tracked'
m 'any directory accepted'          '= "$W" ] || refuse "$W is not the top' '= "$W" ] || true "$W is not the top'
m 'caller GIT_DIR used'             'unset $(git rev-parse --local-env-vars)' ':'
m 'bytecode cache on'               'export PYTHONDONTWRITEBYTECODE=1' 'export PYTHONDONTWRITEBYTECODE=0'
m 'separator not needed'            '[ "$4" = -- ] ||' 'true ||'
# Oracle #771 r2: an absolute path into the real tree, a KILLed run's leftover, the NOTE for linked ignored writes
m 'absolute path not refused'       'names_tree "$a" "$sp" && refuse' 'names_tree "$a" "$sp" && true'
m 'only the resolved spelling'      'for sp in "$W" "$R2"; do' 'for sp in "$W"; do'
m 'path end only at the end'        '[[ -z $c || ! $c =~ [A-Za-z0-9._-] ]] && return 0' '[[ -z $c ]] && return 0'
m 'sibling prefix refused'          '[[ -z $c || ! $c =~ [A-Za-z0-9._-] ]] && return 0' 'return 0'
m 'killed leftover kept'            'git worktree remove --force -- "$d/wt" >/dev/null 2>&1 && rm -rf -- "$d"' ':'
m 'live run scratch taken'          'alive "$o" && continue' ':'
m 'owner pid not written'           'echo "$$" > "$T/pid" ||' 'true ||'
m 'linked writes not named'         '-newer "$T/mark" -print' '-newer "$T/mark" -false'
m 'mark after the mutated run'      ': > "$T/mark"
run "$@"; rc=$?' 'run "$@"; rc=$?
: > "$T/mark"'
# Oracle #771 r3: a relative worktree spelling, writes through a symlinked ignored path, the count of the rest, an
# editable install naming the real tree, EPERM and a non-number in the pid file, an orphaned test
m 'relative spelling refused'       '[[ $R2 == /* ]] || R2=${RAWL:-$W}' ':'
m 'EPERM counts as gone'            'kill -0 "$1" 2>/dev/null || [ -d "/proc/$1" ]' 'kill -0 "$1" 2>/dev/null'
m 'non-number pid counts as gone'   '[[ $1 =~ ^[0-9]+$ ]] || return 0' '[[ $1 =~ ^[0-9]+$ ]] || return 1'
m 'orphaned test not looked at'     'alive "$k" && continue; fi' ':; fi'
m 'test pid not written'            'echo "$child" > "$T/child"' ':'
m 'symlinked ignored path missed'   'find -H "$W/$g" -newer' 'find "$W/$g" -newer'
m 'the rest not counted'            '[ "$nw" -le 6 ] ||' 'true ||'
m 'editable install not named'      '[ -z "$editable" ] || echo' 'true || echo'
m 'editable green not flagged'      '${editable:+ (this green may be false: see the editable-install NOTE)}' ''
m 'any .pth counts as editable'     'if [[ $r == "$W" || $r == "$W"/* ]]; then' 'if true; then'
# Oracle #771 r4: the logical spelling of a relative worktree, finder files, the venv depth, symlink and sibling spellings
m 'relative spelling made physical' 'R2=${RAWL:-$W}' 'R2=$W'
m 'finder files not looked at'      " -o -name '__editable__*'" ''
m 'venv .pth too deep to see'       '-maxdepth 6' '-maxdepth 3'
m 'symlink spelling not resolved'   'r=$(realpath -m -- "$q" 2>/dev/null) || continue' 'r=$q'
m 'prefix sibling counts as tree'   '[[ $r == "$W" || $r == "$W"/* ]]' '[[ $r == "$W"* ]]'
wait
cat "$T"/*/verdict | sort
red=$(cat "$T"/*/verdict | grep -c '^red: ')
echo "perturb perturb: $red red of $n"; [ "$red" = "$n" ]
