#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of CHECK srv-wt-stale (scripts/lib/srv_wt_stale.py and
# scripts/srv-wt-stale-check.sh), each applied to a COPY of the files the suite reads; each must turn
# tests/test-srv-wt-stale.sh red. A mutation whose text is not found once prints NOT APPLIED and fails the harness.
#   ONLY='<regex>' runs the mutants whose label matches.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-sws.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
L=scripts/lib/srv_wt_stale.py; S=scripts/srv-wt-stale-check.sh
fresh() {   # a copy of exactly what the suite reads, at $T/r
  rm -rf -- "$T/r"; mkdir -p "$T/r/scripts/lib" "$T/r/tests" "$T/r/systemd" "$T/r/docs"
  cp "$R/$L" "$R/scripts/lib/check-line.sh" "$T/r/scripts/lib/"; cp "$R/$S" "$T/r/scripts/"
  cp "$R/tests/test-srv-wt-stale.sh" "$T/r/tests/"; cp "$R"/systemd/dreamteam-srv-wt-stale.* "$T/r/systemd/"
  cp "$R/docs/CHECKS.md" "$T/r/docs/"
}
m() {   # m <label> <file> <old> <new>
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  fresh
  OLD="$3" NEW="$4" python3 -I - "$T/r/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if CLAUDE_PLUGIN_ROOT="$T/r" timeout 300 bash "$T/r/tests/test-srv-wt-stale.sh" >/dev/null 2>&1; then
    echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
fresh; if CLAUDE_PLUGIN_ROOT="$T/r" bash "$T/r/tests/test-srv-wt-stale.sh" >/dev/null 2>&1; then echo "baseline: green"; else echo "baseline: RED (stop)"; exit 1; fi
m "dot dirs listed"                 $L '        if name.startswith("."):
            continue' '        if False:
            continue'
# no mutant for "a symlink is listed": dropping the islink rule alone is equivalent, since `du -skx <link>` measures the
# link itself (0 KiB) and the size floor keeps it out; the rule stays as the first, cheaper guard (2026-12-22, still green)
m "a lane cwd inside does not keep" $L 'if any(under(c, path) or under(path, c) for c in lane_cwds):' 'if any(under(path, c) for c in lane_cwds):'
m "a lane cwd around does not keep" $L 'if any(under(c, path) or under(path, c) for c in lane_cwds):' 'if any(under(c, path) for c in lane_cwds):'
m "the whole lane line is the cwd"  $L 'lane_cwds = [f[4] for f in (l.split("\t") for l in lanes) if len(f) >= 5 and f[4].startswith("/")]' 'lane_cwds = [l for l in lanes if l.startswith("/")]'
m "recent dirs listed"              $L '            if now - newest(path) < quiet_h * 3600:' '            if False:'
m "a direct entry is not looked at" $L '    for n in names:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)' '    for n in []:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)'
m "a process cwd does not keep"     $L '            if under(os.readlink(f"{proc}/{pid}/cwd"), real):
                return pid' '            if False:
                return pid'
m "an open file does not keep"      $L '                if under(os.readlink(f"{proc}/{pid}/fd/{fd}"), real):' '                if False:'
m "no size floor"                   $L 'if kb is None or kb < min_mb * 1024:' 'if kb is None:'
m "origin repo not asked"           $L '    repo = origin_repo(path)
    if repo:' '    repo = None
    if repo:'
m "a prefix needs no boundary"      $L 'name.startswith(k) and name[len(k)] in "-_."' 'name.startswith(k)'
m "no lane list is ok"              $L 'return "fail", ("the lane registry could not be read' 'return "ok", ("the lane registry could not be read'
m "no lane list reads as empty"     $L '    if lanes is None:
        return "fail"' '    if lanes is None:
        lanes = []
    if False:
        return "fail"'
m "no proc table is ok"             $L '        os.listdir(proc)
    except OSError as e:
        return "fail"' '        os.listdir(proc)
    except OSError as e:
        return "ok"'
m "a bad setting is accepted"       $L 'if not re.fullmatch(r"[0-9]{1,9}", raw) or not lo <= int(raw) <= hi:' 'if not re.fullmatch(r"-?[0-9.]{1,9}", raw):'
m "no base leaves the old list"     $L '        write_list(out_path, [])
        return "ok", f"no {base} on this host"' '        return "ok", f"no {base} on this host"'
m "owners not counted per owner"    $L '        per[o] = (n + 1, s + mb)' '        per[o] = (1, s + mb)'
m "a fail carries last list"        $S 'if [ "$st" = fail ]; then unset CHECK_LINE_ITEMS; else' 'if false; then unset CHECK_LINE_ITEMS; else'
m "no line from the measurer is ok" $S '*) st=fail; fact="the measurer failed (no status line)" ;;' '*) st=ok; fact="the measurer failed (no status line)" ;;'
m "name not per host"               $S 'NAME=$(check_name srv-wt-stale)' 'NAME=srv-wt-stale'
m "an argument is accepted"         $S '[ "$#" -eq 0 ] || {' 'true || {'
m "the timer is daily"              systemd/dreamteam-srv-wt-stale.timer 'OnCalendar=Mon *-*-* 06:40:00' 'OnCalendar=*-*-* 06:40:00'
m "a registry fail gives no reason" $L '                        + WHY.get("DREAMTEAM_SRVWT_LANES", "unknown reason"))' '                        + "unknown reason")'
m "the reader's stderr is dropped"  $L '            first = " ".join(err[0].split())[:160] if err else "no message"' '            first = "no message"'
m "every stderr line, not the first" $L '            first = " ".join(err[0].split())[:160] if err else "no message"' '            first = " ".join(" ".join(err).split())[:160] if err else "no message"'
m "a failing reader's output is used" $L '        if out.returncode != 0:' '        if False:'
echo "perturb srv-wt-stale: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
