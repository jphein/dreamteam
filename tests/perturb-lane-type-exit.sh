#!/usr/bin/env bash
# dreamteam - tests/perturb-lane-type-exit.sh: one mutant per rule of lane-type.sh --exit
# (Sen 2026-12-22 06:4x). By hand, not under run.sh. Each mutant is a python string replace on a COPY of the whole working
# tree (every file git lists, tracked or not ignored); a mutant whose pattern is not found exactly once is NOT APPLIED
# and FAILS the runner (it tests nothing); a mutant must turn tests/test-lane-type-exit.sh red. The UNMUTATED copy runs
# first and must be green, else the runner stops.
# Run:  bash tests/perturb-lead-watchdog-dry.sh > log 2>&1; every mutant line must say "red".  ONLY='^E(1|4) ' runs a subset.
set -u
# a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-ltexit.XXXXXX")
trap 'rm -rf "$work"' EXIT
bad=0

copy() {  # a fresh copy of the working tree at $1
    rm -rf "$1"; mkdir -p "$1"
    ( cd "$here" && git ls-files -z -co --exclude-standard | tar --null -T - -cf - ) | tar -xf - -C "$1"
}
copy "$work/base"
if ! base=$(bash "$work/base/tests/test-lane-type-exit.sh" 2>&1); then
    echo "BASELINE NOT GREEN: the unmutated copy fails; no mutant can be judged:"; grep '^FAIL' <<<"$base" | head -5
    exit 1
fi
echo "baseline: $(tail -1 <<<"$base")"

mutant() {  # <name> <file relative to the repo> <old> <new>
    local name=$1 rel=$2 old=$3 new=$4 m="$work/m" out rc
    [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
    copy "$m"
    if ! python3 -I - "$m/$rel" "$old" "$new" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
    then
        echo "NOT APPLIED: $name"; bad=1; return
    fi
    out=$(bash "$m/tests/test-lane-type-exit.sh" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && grep -q '^FAIL' <<<"$out"; then
        echo "$name: red ($(grep -c '^FAIL' <<<"$out") failing: $(grep '^FAIL' <<<"$out" | cut -c6-70 | tr '\n' ';'))"
    else
        echo "$name: SURVIVED (rc=$rc)"; bad=1
    fi
}

X=scripts/lane-type.sh
mutant "E1 the background-work dialog is not answered" $X '      if [ "$answered" = 0 ]; then' '      if false; then'
mutant "E2 a dialog with another option 1 is answered" $X '        || fail "an exit dialog this script does not know' '        || true "an exit dialog this script does not know'
mutant "E3 a process carrying the id is not looked for" $X 'holders=$(lead_id_holders "$sid" | sed' 'holders=$(true "$sid" | sed'
mutant "E4 an open transcript is not looked for" $X '            held.append(n)' '            pass'
mutant "E5 no session id needed before typing" $X '|| fail "the pane'"'"'s Claude (pid $cpid) has no session id' '|| true "the pane'"'"'s Claude (pid $cpid) has no session id'
mutant "E6 procStart not compared" $X '[ "${pst:-}" = "$st0" ]' 'true'
mutant "E7 a Claude that does not end is taken as ended" $X '[ "$gone" = 1 ] || fail "/exit typed' 'true || fail "/exit typed'
mutant "E9 a tmux comm is not named infrastructure" $X 'if [[ "$c" == tmux* ]]; then what=' 'if false; then what='
mutant "E10 a holder's children are not counted" $X 'elif [ "$2" = argv ] && [ "$kids" -gt 1 ]; then' 'elif false; then'
mutant "E11 a Claude holding the transcript is not named a leftover" $X 'then what=": a leftover Claude"' 'then what=""'
mutant "E12 foreground ownership not checked" $X '  fg_owns "$cpid" || fail "the pane'"'"'s Claude (pid $cpid) does not own' '  true || fail "the pane'"'"'s Claude (pid $cpid) does not own'
mutant "E13 no input box needed before keys" $X 'case "$k" in empty|typed|ghost) ;;' 'case "$k" in *) ;;'
mutant "E14 the dialog read as loose matches" $X '      dialog_ok "$CAP" \' '      printf "%s\n" "$CAP" | grep -qE "^[[:space:]]*(❯[[:space:]]*)?1\. Exit and stop tasks[[:space:]]*$" \'
mutant "E15 a deleted transcript is not matched" $X 'ends = ("/" + sid + ".jsonl", "/" + sid + ".jsonl (deleted)")' 'ends = ("/" + sid + ".jsonl",)'
mutant "E16 an unreadable younger process passes (read as older)" $X 'if [ "$ps" -lt "$st0" ]; then older+=' 'if true; then older+='
mutant "E17 the pane's terminal not compared" $X '[ "${5:-}" = "$PANE_TTYNR" ]' 'true'
mutant "E18 the dialog title read as a substring" $X 't == "Background work is running" {' 't ~ /Background work is running/ {'
mutant "E19 options 2 and 3 not checked" $X 'if (st < 3)  { if (s != want[st + 1]) exit 1; st++; continue }' 'if (st < 3)  { st++; continue }'
mutant "E20 a symlinked sessions file is read" $X '[ -f "$f" ] && [ ! -L "$f" ] || return 1' '[ -f "$f" ] || return 1'
# E21 drops the size check AND cuts the read at the cap: session_meta.py refuses more than 64 KiB on its own, so dropping
# the check alone is an equivalent mutant (it survived on the lane host, 2026-12-22); the bug the check prevents is a big
# file read cut short, whose first 64 KiB are valid JSON
mutant "E21 the sessions file size not capped (read cut at the cap)" $X '[ "$size" -le 65536 ]; }; then exec 4<&-; return 1; fi
  row=$(timeout 2 head -c 65537' 'true; }; then exec 4<&-; return 1; fi
  row=$(timeout 2 head -c 65536'
mutant "E22 an unreadable status reads as gone" $X '        ruid = None' '        continue'
mutant "E23 an unreadable descriptor reads as closed" $X '            gap = True' '            gap = False'
# Flow 5adf9561: a younger unreadable process counts unless its cgroup is known and is not the Claude's
CGC='if [ -n "$cg0" ] && [ -n "$pcg" ] && [ "$pcg" != "$cg0" ]; then outside+='
mutant "E24 every younger unreadable process read as outside" $X "$CGC" 'if true; then outside+='
mutant "E25 an unknown cgroup read as outside" $X "$CGC" 'if [ -n "$cg0" ] && [ "$pcg" != "$cg0" ]; then outside+='
mutant "E26 the Claude's unknown cgroup read as a match for nothing" $X "$CGC" 'if [ -n "$pcg" ] && [ "$pcg" != "$cg0" ]; then outside+='
mutant "E27 the old rule: the cgroup never consulted" $X "$CGC" 'if false; then outside+='
mutant "E8 no Claude in the pane: typed anyway" $X '[ -n "$cpid" ] || fail "no Claude in the pane: nothing typed"' '[ -n "$cpid" ] || { echo "lane-type: $sess: no Claude in the pane: nothing typed" >&2; tm send-keys -t "$pane" -l -- /exit; exit 3; }'
[ "$bad" = 0 ] && echo "ALL MUTANTS red" || echo "SOME MUTANTS NOT red"
exit "$bad"
