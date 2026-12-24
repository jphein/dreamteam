#!/usr/bin/env bash
# By hand, not under run.sh: the mutants of CHECK srv-wt-stale's mount-table mapping (#642 post-merge r1, finding 1)
# that only a REAL bind mount can see, each applied to a COPY of the scripts and judged by the live probe
# tests/probe-srv-wt-stale-bind.sh (sudo, a private mount namespace per run; its bounds are its own: the hosts in
# SRVWT_PROBE_HOSTS, the host's mount table counted before and after). Each must turn the probe red. A mutation whose
# text is not found once prints NOT APPLIED and fails the harness.
#   SRVWT_PROBE_HOSTS="<host> …" [ONLY='<regex>'] bash tests/perturb-srv-wt-stale-bind.sh
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-swsb.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
chmod 755 "$T"   # the probe runs the copy as this user inside the namespace; root makes the mounts
red=0; notred=0; na=0
L=scripts/lib/srv_wt_stale.py
fresh() {
  rm -rf -- "$T/r"; mkdir -p "$T/r/scripts/lib" "$T/r/tests/lib"; cp "$R/tests/lib/probe_thread_holder.py" "$T/r/tests/lib/"
  cp "$R/$L" "$R/scripts/lib/check-line.sh" "$T/r/scripts/lib/"; cp "$R/scripts/srv-wt-stale-check.sh" "$T/r/scripts/"
  cp "$R/tests/probe-srv-wt-stale-bind.sh" "$T/r/tests/"
}
probe() { timeout -k 5 120 bash "$T/r/tests/probe-srv-wt-stale-bind.sh" >"$T/probe.log" 2>&1; }
m() {   # m <label> <old> <new>
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  fresh
  OLD="$2" NEW="$3" python3 -I - "$T/r/$L" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if probe; then echo "$1: STILL GREEN"; notred=$((notred+1))
  elif grep -q '^refused:' "$T/probe.log"; then echo "$1: REFUSED ($(grep -m1 '^refused:' "$T/probe.log"))"; na=$((na+1))
  else echo "$1: red ($(grep -c '^FAIL:' "$T/probe.log") failed)"; red=$((red+1)); fi
}
fresh; if probe; then echo "baseline: green"; else echo "baseline: RED (stop)"; grep -E '^FAIL|differs|^[<>]' "$T/probe.log"; tail -1 "$T/probe.log"; exit 1; fi
m "the device is not compared"        '    if md[2] == mb[2] and under(' '    if under('
m "the mount root is not joined"      '    rel = "" if path == m[4] else path[len(m[4]):].lstrip("/")' '    return path
    rel = ""'
m "only the mount point is compared"  '    if md[2] == mb[2] and under(on_device(d, md), on_device(BASE[0], mb)):' '    if md[2] == mb[2] and under(d, BASE[0]):'
# #648 r1: the mount TREE, overlays, and a view refused by design
m "the parent is not followed"        '                if r[1] == cur[0] and r[4] == point and r[0] != cur[0]:' '                if r[4] == point and r[0] != cur[0]:'
m "one mount per point (no stacking)" '            seen.add(nxt[0])
            cur = nxt' '            seen.add(nxt[0])
            cur = nxt
            break'
m "an overlay destination is allowed" '    if md[5] == "overlay":' '    if False:'   # repointed #648 r2: no overlay is written through
m "a base on an overlay is allowed"   '    if mb[5] == "overlay":' '    if False:'   # #648 r2 point 4
m "a view refused by design stops the process" '                    continue   # this view only' '                    break   # this view only'
# no mutant for "the earlier sibling wins a tie" (two mounts with one parent at one point need propagation, which the
# probe does not make): named in the testing log as not covered. Since r2 no overlay is followed, so there is no
# nested-overlay mutant
echo "perturb srv-wt-stale-bind: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
