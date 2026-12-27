#!/usr/bin/env bash
# perturb-test-foreign-uid.sh: by hand, as a heavy-run ticket. Each mutant (mutants-test-foreign-uid.py) is applied to a
# COPY of scripts/test-foreign-uid/test-foreign-uid (FOREIGN_UID_TOOL) or of its lib dir with one script changed
# (FOREIGN_UID_LIB), and tests/test-test-foreign-uid.sh must go red. NOT APPLIED and SURVIVED fail
# the run. Exit 0 only on ALL KILLED. About 5 s a mutant. --check applies each mutant and runs no test.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; M="$R/tests/mutants-test-foreign-uid.py"; SRC="$R/scripts/test-foreign-uid"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/tfu-perturb.XXXXXX") || exit 2
trap 'rm -rf -- "$W"' EXIT
n=$(python3 -I "$M" list | wc -l); bad=0; killed=0
for i in $(seq 0 $((n - 1))); do
  name=$(python3 -I "$M" list | sed -n "$((i + 1))p"); kind=$(python3 -I "$M" file "$i")
  d="$W/m$i"; mkdir -p "$d/lib"; cp "$SRC"/*.cjs "$SRC"/hold.sh "$SRC"/chown-test.py "$d/lib/"; cp "$SRC/test-foreign-uid" "$d/tool"
  if [ "$kind" = tool ]; then python3 -I "$M" apply "$i" "$SRC/test-foreign-uid" "$d/tool" > "$d/apply.log" 2>&1; ar=$?
  else python3 -I "$M" apply "$i" "$SRC/$kind" "$d/lib/$kind" > "$d/apply.log" 2>&1; ar=$?; fi
  [ "$ar" = 0 ] || { echo "NOT APPLIED $name: $(cat "$d/apply.log")"; bad=$((bad + 1)); continue; }
  { bash -n "$d/tool" && python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$d/lib/chown-test.py" \
    && ( for j in "$d"/lib/*.cjs; do node --check "$j" || exit 1; done ); } 2>/dev/null \
    || { echo "BUILD ERROR $name"; bad=$((bad + 1)); continue; }
  [ "${1:-}" = --check ] && { echo "applies $name"; continue; }
  FOREIGN_UID_TOOL="$d/tool" FOREIGN_UID_LIB="$d/lib" timeout -k 5 300 bash "$R/tests/test-test-foreign-uid.sh" > "$d/run.log" 2>&1; rc=$?
  if [ "$rc" != 0 ]; then killed=$((killed + 1)); echo "killed $name ($(grep -c '^FAIL' "$d/run.log") rows red)"; else echo "SURVIVED $name"; bad=$((bad + 1)); fi
done
if [ "${1:-}" = --check ]; then echo "perturb test-foreign-uid --check: $((n - bad))/$n apply"; else echo "perturb test-foreign-uid: $killed/$n killed"; fi
[ "$bad" = 0 ]
