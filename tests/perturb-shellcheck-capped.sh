#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/shellcheck-capped.sh, applied to a COPY, each of which
# must turn tests/test-shellcheck-capped.sh or tests/probe-shellcheck-capped-scope.sh red (the scope rules are caught
# only by the probe, which needs a user manager: run this where one answers). A mutation whose text is not found prints NOT APPLIED and counts as a
# failure of this harness. Each run is bounded (120 s). The uncapped mutants really allocate 400-600 MB for a moment:
# run this on a lane host, or on familiar under ionice -c3 nice -n 15 with free -m checked first.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-shellcheck-capped.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {  # m <name> <old literal> <new literal>
  rm -rf "$T/t"; mkdir -p "$T/t/scripts" "$T/t/tests"; cp "$R/scripts/shellcheck-capped.sh" "$T/t/scripts/"; cp "$R/tests/test-shellcheck-capped.sh" "$R/tests/probe-shellcheck-capped-scope.sh" "$T/t/tests/"
  OLD="$2" NEW="$3" python3 -I - "$T/t/scripts/shellcheck-capped.sh" <<'EOF'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); old = os.environ["OLD"]
if t.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(old, os.environ["NEW"]))
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 120 bash "$T/t/tests/test-shellcheck-capped.sh" >/dev/null 2>&1 \
     && timeout 120 bash "$T/t/tests/probe-shellcheck-capped-scope.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "scope without MemoryMax"        '-p "MemoryMax=$CAP" -p MemorySwapMax=0' '-p MemorySwapMax=0'
m "fallback without ulimit"        'ulimit -v "$KB" || exit 125; exec' 'exec'
m "a cap stop passes its own rc"   '${args:0:200}" >&2
exit 137' '${args:0:200}" >&2
exit "$rc"'
m "a cap stop is silent"           'echo "$me: shellcheck stopped by' ': "$me: shellcheck stopped by'
m "auto never picks the scope"     'then MODE=scope; fi' 'then MODE=ulimit; fi'
m "findings read as a cap stop"    'if [ "$rc" -le 4 ]; then exit "$rc"; fi' 'if [ "$rc" -le 0 ]; then exit "$rc"; fi'
m "default cap not 1G"             'CAP="${SHELLCHECK_CAP:-1G}"' 'CAP="${SHELLCHECK_CAP:-8G}"'
m "a malformed cap runs anyway"    "is not <n>K|M|G\" >&2; exit 2; }" "is not <n>K|M|G\" >&2; KB=1048576; }"
m "no shellcheck reads as clean"   'no runnable shellcheck (set SHELLCHECK_BIN)" >&2; exit 127; }' 'no runnable shellcheck (set SHELLCHECK_BIN)" >&2; exit 0; }'
echo "perturb-shellcheck-capped: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
