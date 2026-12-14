#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/plugin-cache-check.sh, applied to a COPY of the script
# in a scratch dir; each must turn tests/test-plugin-cache-check.sh red. A mutation whose text is not found exactly
# once prints NOT APPLIED and fails the harness (a mutant that is not applied tests nothing).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-plugcache.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
red=0; notred=0; na=0
m() {   # m <label> <old> <new>      (ONLY=<regex> runs just the labels that match)
  [ -z "${ONLY:-}" ] || [[ "$1" =~ $ONLY ]] || return 0
  rm -rf -- "${T:?}/root"; mkdir -p "$T/root/scripts/lib" || exit 2
  cp "$R/scripts/plugin-cache-check.sh" "$T/root/scripts/" && cp "$R/scripts/lib/check-line.sh" "$T/root/scripts/lib/" || exit 2
  OLD="$2" NEW="$3" python3 -I - "$T/root/scripts/plugin-cache-check.sh" <<'PY'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
PY
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if bash -n "$T/root/scripts/plugin-cache-check.sh" 2>/dev/null \
     && ! CLAUDE_PLUGIN_ROOT="$T/root" PLUGCACHE_SCRIPT="$T/root/scripts/plugin-cache-check.sh" timeout 300 bash "$R/tests/test-plugin-cache-check.sh" >/dev/null 2>&1; then
    echo "$1: red"; red=$((red+1))
  else echo "$1: STILL GREEN (or not built)"; notred=$((notred+1)); fi
}
m "commit count counted the wrong way round"   '"%s..%s" % (sha, ref)' '"%s..%s" % (ref, sha)'
m "tree differences never recorded"            'if ch_h != h:' 'if False:'
m "a missing cache dir is judged as a tree"    'if not os.path.isdir(cache):' 'if False:'
m "a github marketplace is judged"             'if s.get("source") != "directory":' 'if False:'
m "bad json is not caught"                     'except (OSError, ValueError) as e:' 'except OSError as e:'
m "stale is published ok"                      'print("warn\t" + "; ".join(bad)' 'print("ok\t" + "; ".join(bad)'
m "usage argument accepted"                    '[ "$#" -eq 0 ] ||' 'true ||'
m "cache file read from the wrong path"        'blob_hash(os.path.join(cache, rel))' 'blob_hash(os.path.join(cache, "a.txt"))'
m "count by content off by one"                'n = i; break' 'n = i + 1; break'
m "an unknown recorded sha is stale"           'bad.append("%s unknown (recorded sha %s is not in the repo)" % (key, sha[:8])); continue' 'n = 0'
m "no origin/main is ignored"                  'bad.append("%s unknown (repo has no origin/main)" % key); continue' 'ref = "HEAD"'
m "settings.json marketplaces not read"        'for src in (mk if not mk_bad else None, extra):' 'for src in (mk if not mk_bad else None,):'
echo "----"; echo "perturb-plugin-cache-check: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
