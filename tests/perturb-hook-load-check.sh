#!/usr/bin/env bash
# By hand (not under run.sh): one mutation per rule of scripts/hook-load-check.sh. Each mutant is a COPY of the repo's
# scripts dir with one literal replacement (python, first occurrence); a replacement whose text is not found is NOT
# APPLIED and fails the run, as does one that does not parse; tests/test-hook-load-check.sh must then go RED by a
# failing assertion. An unchanged copy runs first as the control and must stay GREEN.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf -- "$W"' EXIT
n=0; dead=0; bad=0
mkcopy() { rm -rf -- "$W/r"; mkdir -p "$W/r"; cp -r "$ROOT/scripts" "$ROOT/tests" "$ROOT/systemd" "$W/r/"; }
mkcopy
if bash "$W/r/tests/test-hook-load-check.sh" >/dev/null 2>&1; then echo "CONTROL GREEN: the unchanged copy passes"
else echo "CONTROL RED: the unchanged copy fails; no mutant result means anything"; exit 1; fi
mut() {   # mut <name> <file under scripts/> <old text> <new text>
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0   # ONLY=<regex>: rerun some mutants by name
  local name="$1" f="$W/r/scripts/$2" out rc; n=$((n+1)); mkcopy
  if ! python3 -I - "$f" "$3" "$4" <<'PY'
import sys
p, o, nw = sys.argv[1:4]
s = open(p).read()
if o not in s: sys.exit(1)
open(p, 'w').write(s.replace(o, nw, 1))
PY
  then echo "NOT APPLIED: $name"; bad=$((bad+1)); return; fi
  case "$f" in *.py) python3 -I -m py_compile "$f" 2>/dev/null ;; *) bash -n "$f" ;; esac || { echo "BUILD ERROR: $name"; bad=$((bad+1)); return; }
  out=$(bash "$W/r/tests/test-hook-load-check.sh" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^FAIL:' <<< "$out"; then dead=$((dead+1)); echo "RED  $name  <- $(grep -m1 '^FAIL:' <<< "$out" | cut -c7-110)"
  else echo "GREEN (SURVIVED) $name"; fi
}
PY=lib/hook_load.py; SH=hook-load-check.sh
mut "H1 a session loaded before the change passes" $PY '        stale.append("%s (%s)" % (who, when(r if r is not None and r > started else started)))' '        pass'
mut "H2 a reload need not be a system event" $PY 'o.get("type") == "system" and ' ''
mut "H3 the whole transcript is read (no scan window)" $PY 'start = max(0, size - scan_bytes)' 'start = 0'
mut "H4 comm not checked" $PY 'if not (comm == "claude" or re.fullmatch(r"\d+\.\d+\.\d+", comm)):' 'if False:'
mut "H5 kind not checked" $PY '        if kind != "interactive":' '        if False:'
mut "H6 a reused pid counts as the session" $PY '        if int(ps) != tick:' '        if False:'
mut "H7 a stale session with no transcript is passed" $PY '        if why:
            stale.append' '        if why:
            continue; stale.append'
mut "H8 a symlinked hooks.json is read" $PY '        hst = os.lstat(hooks)' '        hst = os.stat(hooks)'
mut "H9 the scan setting not checked" $SH 'if ! { [[ "$SCAN" =~ ^[1-9][0-9]{0,4}$ ]]; }; then' 'if false; then'
mut "H10 mtime instead of ctime" $PY '    changed = hst.st_ctime' '    changed = hst.st_mtime'
mut "H11 a reload before the change counts" $PY '        if r is not None and r > changed:' '        if r is not None:'
mut "H12 the sessions dir not checked" $PY '        names = sorted(os.listdir(sessdir))' '        names = sorted(os.listdir(sessdir)) if os.path.isdir(sessdir) else []'
mut "H13 an unreadable record is skipped" $PY '            unknown.append("record %s unreadable" % name); continue' '            continue'
mut "H14 a missing procStart passes" $PY '            unknown.append("record %s has no procStart" % name); continue' '            ps = tick'
mut "H15 a missing kind passes" $PY '            unknown.append("record %s has no kind" % name); continue' '            kind = "interactive"'
mut "H16 unknowns do not stop ok" $PY '    if not stale and not unknown:' '    if not stale:'
mut "H17 no margin on the start" $PY '        if started > changed + margin:' '        if started > changed:'
mut "H18 a future reload is evidence" $PY '    if t is None or t > now + SKEW:' '    if t is None:'
mut "H19 the reload text need not be the stdout report" $PY '        if not (isinstance(c, str) and c.startswith(RELOAD)):' '        if False:'
mut "H20 an unreadable transcript passes" $PY '    except OSError:
        return None, "transcript unreadable"
    if len(data)' '    except OSError:
        return None, None
    if len(data)'
mut "H21 the reader's failure is published as its line" $SH 'if [ "$rc" -ne 0 ] || [ "$out" = "$st" ]' 'if [ "$out" = "$st" ]'
mut "H22 two reader lines are accepted" $SH ' || [[ "$out" == *$'"'"'\n'"'"'* ]]' ''
mut "H23 a fact-less reader line is accepted" $SH ' || [ -z "$fact" ]; then' '; then'
mut "H24 the margin setting not checked" $SH 'if ! [[ "$MARGIN" =~ ^(0|[1-9][0-9]{0,4})$ ]]; then' 'if false; then'
mut "H25 a short read is read as whole" $PY '    if len(data) != size - start:' '    if False:'
mut "H26 the greatest reload stamp decides, not the last event" $PY '        last = o
' '        last = o if last is None or (ts_epoch(o.get("timestamp")) or 0) > (ts_epoch(last.get("timestamp")) or 0) else last
'
mut "H27 ENOENT from /proc is trusted as gone" $PY '            if pid_gone(pid):' '            if True:'
mut "H28 an untrusted last stamp is passed over" $PY '        return None, "last reload stamp unreadable or in the future"' '        return None, None'
mut "H29 an unparseable reload candidate is skipped" $PY '            last = BARRIER         # a later' '            pass                   # a later'
mut "H30 a barrier last is read as no reload" $PY '        return None, "last reload record unreadable"' '        return None, None'
mut "H31 a parsed record is tested by its raw bytes (a JSON-escaped reload is skipped)" $PY '        if not (isinstance(o, dict) and o.get("type") == "system"' '        if b"Reloaded: " not in raw:
            continue
        if not (isinstance(o, dict) and o.get("type") == "system"'
mut "H32 an unparseable record cut before the marker is skipped" $PY '            last = BARRIER         # a later' '            last = BARRIER if b"Reloaded: " in raw else last  # a later'
mut "H33 a stamp with no offset is read as local time" $PY '    if d.utcoffset() is None:' '    if False:'
echo "----"; echo "mutants: $n, red: $dead, not applied or not built: $bad"
[ "$dead" -eq "$n" ] && [ "$bad" -eq 0 ]
