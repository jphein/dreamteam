#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-daylog.sh: one mutant per rule of sen-watch's day log (by hand, not run.sh).
# Each mutant is a python string replace on a COPY of scripts/sen-watch.sh; a mutant whose pattern is not found is
# NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn tests/test-sen-watch-daylog.sh red.
# Run:  bash tests/perturb-sen-watch-daylog.sh > log 2>&1; every mutant line must say RED. ONLY=<regex> runs a subset.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
bad=0
mutant() {   # mutant <name> <old> <new>
  local name=$1 old=$2 new=$3 w="$r/$1"
  [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
  mkdir -p "$w/scripts" "$w/tests"
  cp "$ROOT/scripts/sen-watch.sh" "$w/scripts/"
  cp "$ROOT/tests/test-sen-watch-daylog.sh" "$w/tests/"
  if ! OLD="$old" NEW="$new" python3 -I - "$w/scripts/sen-watch.sh" <<'PY'
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ['OLD']
if s.count(o) != 1: sys.exit(1)
open(p, 'w').write(s.replace(o, os.environ['NEW'], 1))
PY
  then echo "NOT APPLIED: $name"; bad=1; return; fi
  if bash "$w/tests/test-sen-watch-daylog.sh" > "$w/log" 2>&1; then
    echo "SURVIVED: $name (suite stayed green)"; bad=1
  else
    echo "RED: $name ($(grep -c '^FAIL' "$w/log") failing: $(grep '^FAIL' "$w/log" | head -2 | cut -c1-70 | tr '\n' ';'))"
  fi
}
bash "$ROOT/tests/test-sen-watch-daylog.sh" > "$r/base.log" 2>&1 || { echo "FAIL: baseline not green"; tail -3 "$r/base.log"; exit 1; }
echo "baseline: $(tail -1 "$r/base.log")"

mutant "logged before delivery" $'        line = s\n        while s:' $'        line = s\n        keep(line)\n        while s:'
mutant "a failed write swallowed, then logged" $'                select.select([], [1], [])\n        keep(line)\n' $'                select.select([], [1], [])\n            except OSError:\n                break\n        keep(line)\n'
mutant "no time stamp" 'os.write(fd, time.strftime("%H:%M:%S ").encode() + line)' 'os.write(fd, line)'
mutant "truncates instead of appending" 'os.O_WRONLY | os.O_APPEND | os.O_CREAT' 'os.O_WRONLY | os.O_TRUNC | os.O_CREAT'
mutant "a log error costs the delivery" $'    except OSError:\n        pass\n' $'    except OSError:\n        raise\n'
mutant "unset means the current dir" 'ld = os.environ.get("LINEOUT_LOG_DIR", "")' 'ld = os.environ.get("LINEOUT_LOG_DIR", "") or "."'
mutant "the raw line, not the delivered one" $'        s += b"\\n"\n        line = s\n' $'        line = raw if raw.endswith(b"\\n") else raw + b"\\n"\n        s += b"\\n"\n'
mutant "empty override ignored" 'export LINEOUT_LOG_DIR="${SEN_WATCH_LOG_DIR-' 'export LINEOUT_LOG_DIR="${SEN_WATCH_LOG_DIR:-'
mutant "default outside scratch/lead" '/scratch/lead/sen-watch}"' '/sen-watch}"'
mutant "SEN_WATCH_LOG_DIR not read" 'export LINEOUT_LOG_DIR="${SEN_WATCH_LOG_DIR-' 'export LINEOUT_LOG_DIR="${SEN_WATCH_LOG_DIR_X-'
[ "$bad" = 0 ] && echo "perturb-sen-watch-daylog: all red" || echo "perturb-sen-watch-daylog: NOT all red"
exit "$bad"
