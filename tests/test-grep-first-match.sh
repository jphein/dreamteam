#!/bin/bash
# The first-match shape `grep … | head -1` is not used in tests/ or scripts/ (Flow 1bc19222, Flow 76d7fdfa).
#
# Why: head exits after its first line. When grep still has output to write, the write fails. Where SIGPIPE is ignored
# (a systemd unit, as heavy-run starts full runs) grep exits 2 with "grep: write error: Broken pipe"; where it is
# default grep dies of the signal (141). Under pipefail either one fails the pipeline, so a check built on it goes red
# at random (test-transcripts-push-mux, 2026-12-23: 33/24 in a full run, 57/0 alone). The fix is `| sed -n 1p`, which
# prints the first line and reads to the end, or `${x%%$'\n'*}` on a captured value.
#
# The lint is an ALLOWLIST, with no reading of grep's options: a command line where a grep word is followed anywhere
# later by a pipe into `head -1` / `head -n 1` / `head -n1` (`|&` too) is a hit, unless a comment on it carries
# `# grep-head-ok: <reason>` (a marker in quoted text does not count). A command line is a physical line joined with the
# next when its code ends in an odd backslash or in |, |&, || or && (comment and blank lines between join as nothing);
# a comment runs to its line's end, so a comment ending in a backslash carries nothing on. A comment starts at a # that
# begins a word outside quotes (`$#` and a quoted # do not). A grep bounded by -m1 is a hit as well: earlier forms
# excused a bounded grep, and review rounds found, round after round, one more way the bound could be defeated or
# misread (-o, context, -z, files, globs, quoting, redirections, a pattern holding the word grep). pgrep, zgrep and other *grep names do not count. Lexical: grep and head in two different pipelines on one line are a
# hit too (rewrite it, or mark it); a grep and a head on lines joined only by a heredoc or a variable are not seen.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$TMP"' EXIT

cat > "$TMP/lint.py" <<'PY'
import re, sys
SHAPE = re.compile(r"(?<![\w-])grep\b.*\|&?\s*head\s+-(n\s*)?1(?![0-9])")
MARK = re.compile(r"# grep-head-ok: \S")
COMMENT = re.compile(r"(?:^|(?<=[\s;|&()]))#")    # a # at a word start, outside quotes, begins a comment
CARRY = re.compile(r"(?:\|&?|&&)\s*$")             # a line ending in |, |&, || or && goes on to the next line

def unquoted(t):
    """t with quoted text and escaped characters blanked, one for one, so positions still match t."""
    out, q, esc = [], None, False
    for c in t:
        if esc:
            out.append(" "); esc = False
        elif c == "\\" and q != "'":
            out.append(" "); esc = True
        elif q:
            out.append(" ")
            if c == q:
                q = None
        elif c in "'\"":
            out.append(" "); q = c
        else:
            out.append(c)
    return "".join(out)

def split(line):
    """(code, comment) of one physical line; a comment ends at its line, whatever it ends with."""
    m = COMMENT.search(unquoted(line))
    return (line[:m.start()], line[m.start():]) if m else (line, "")

def odd_backslashes(code):
    return (len(code) - len(code.rstrip("\\"))) % 2 == 1

for path in sys.argv[1:]:
    if path.rsplit("/", 1)[-1] == "test-grep-first-match.sh":
        continue   # its own fixture holds the shape
    try:
        lines = open(path, encoding="utf-8", errors="surrogateescape").read().split("\n")
    except OSError as e:
        print(f"{path}:0: unreadable ({e.strerror})"); continue
    i, n = 0, len(lines)
    while i < n:
        code, com = split(lines[i]); start = i + 1; i += 1
        if not code.strip():
            continue      # a blank or comment line: it carries nothing on, even ending in a backslash
        comments = [com]
        while i < n:
            if not com and odd_backslashes(code):
                nxt, com = split(lines[i]); i += 1
                code = code[:-1] + " " + nxt; comments.append(com)
            elif CARRY.search(code):
                # a comment or blank line between a pipe and its next command joins as nothing, so the pipe carries on
                nxt, com = split(lines[i]); i += 1
                code = code + " " + nxt; comments.append(com)
            else:
                break
        if any(MARK.search(c) for c in comments):
            continue      # the marker counts only in a comment, never in quoted text
        if SHAPE.search(code):
            print(f"{path}:{start}")
PY
hits() { python3 -I "$TMP/lint.py" "$@" | sed "s|^$ROOT/||"; }

# Controls first: the instrument must see each shape it claims to see, and pass each it claims to pass.
# Lines 1-89 are #628's fixture as it stood at its round 7, every shape a review round named; under this rule all are
# found but five (pgrep, a comment, head -12, a line marked with a reason, sed -n 1p). 90 on are this PR's.
cat > "$TMP/fx.sh" <<'FX'
a=$(grep -o 'x' "$f" | head -1)
b=$(grep -n y "$f" | head -n 1 | cut -d: -f1)
c=$(printf '%s\n' "$o" | grep -E z | head -n1)
d=$(grep -m1 -o 'x' "$f" | head -n 1)
e=$(grep -a -b -m1 -o '^P' "$f" | head -n 1)
g=$(pgrep -f thing | head -1)
# h=$(grep q "$f" | head -1)
i=$(grep -q a "$f" && ls -d x* | head -n1)
j=$(grep --max-count=1 k "$f" | head -1)
k=$(grep k "$f" | head -12)
l=$(id -G | tr ' ' '\n' | grep -vx "$(id -g)" | head -n 1)
m 'x=$(grep q "$f" | head -1)'   # grep-head-ok: a from-text that must equal another file
n=$(grep q "$f" | head -1)   # grep-head-ok:
o=$(grep -m1 a "$f"):$(grep b "$f" | head -1)
p=$(grep -m1 a "$f"):$(grep -m1 b "$f" | head -1)
q=$(grep -m5 k "$f" | head -1)
r=$(grep 'x -m1' "$f" | head -1)
s=$(grep -h -m1 F "$a" "$b" | head -1)
t=$(grep -m1 -o 'x' "$f" | sed -n 1p)
u=$(grep -m10 k "$f" | head -1)
v=$(grep --max-count=1 -o k "$f" | head -1)
w=$(grep -m1 -A200000 '^match$' "$f" | head -1)
x=$(grep -m1 -C2 k "$f" | head -1)
y=$(grep -m1 -B 3 k "$f" | head -n 1)
z=$(grep -m1 --context=5 k "$f" | head -1)
aa=$(grep -m1 -5 k "$f" | head -1)
ab=$(grep -m1 -z k "$f" | head -1)
ac=$(grep -m1 -l k "$a" "$b" | head -1)
ad=$(grep -m1 -nA3 k "$f" | head -1)
ae=$(grep -m1 -n -i k "$f" | head -n 1)
af=$(grep -m1 -1A200000 x "$f" | head -1)
ag=$(grep -m1 --after=200000 x "$f" | head -1)
ah=$(grep -m1 -n5 x "$f" | head -1)
ai=$(grep -m1 -e'x' -o "$f" | head -1)
aj=$(grep -m1 --only x "$f" | head -1)
ak=$(grep -m1 --c=3 x "$f" | head -1)
al=$(grep -m1 -V | head -1)
am=$(grep -m1 -m5 x "$f" | head -1)
an=$(grep --max=1 --null -H x "$f" | head -1)
ao=$(grep -m1 -e -o "$f" | head -1)
ap=$(grep -m1 -- -o "$f" | head -1)
aq=$(grep -m 1 -ni --regexp x "$f" | head -1)
ar=$(grep -m1 'a -o b' "$f" | head -1)
as=$(printf '%s\n' "$o" | grep -m1 '-o' x | head -1)
at=$(printf '%s\n' "$o" | grep -m1 "-m5" x | head -1)
au=$(grep -m1 -d recurse x "$d" | head -1)
av=$(grep -m1 --directories=recurse x "$d" | head -1)
aw=$(grep -m1 -drec x "$d" | head -1)
ax=$(grep -m1 --dir=rec x "$d" | head -1)
ay=$(grep -m1 -d skip x "$f" | head -1)
az=$(grep -m1 --directories=read x "$f" | head -1)
ba=$(printf '%s\n' "$o" | grep -m1 \-o x | head -1)
bb=$(printf '%s\n' "$o" | grep -m1 $'-o' x | head -1)
bc=$(grep -m5 x "$f" 2> -m1 | head -1)
bd=$(grep -m1 x "$a" "$b" | head -1)
be=$(grep -m1 x "$d"/*.log | head -1)
bf=$(grep -m1 x {a,b}.log | head -1)
bg=$(grep -m1 x "$f" 2>/dev/null | head -1)
bh=$(grep -m1 -e x -e y "$f" | head -1)
bi=$(grep -m1 -e x "$a" "$b" | head -1)
bj=$(grep -m1 x "${f}" | head -1)
bk=$(grep -m1 x <"$f" | head -1)
bl=$(grep -m1 -- -x "$f" | head -1)
bm=$(printf '%s\n' "$o" | grep -m1 -A 5 x | head -1)
bn=$(printf '%s\n' "$o" | grep -m1 -e {x,-o} | head -1)
bo=$(grep -m1 x '2'</dev/null b | head -1)
bp=$(grep -m1 x "$f" 2</dev/null | head -1)
bq=$(printf '%s\n' "$o" | grep -m1 -e{x,-o} | head -1)
br=$(grep -m1 -J x 2>/dev/stdout | head -1)
bs=$(grep -m1 --text=bad x "$f" 2>&1 | head -1)
bt=$(grep -m1 -o x "$f" 2>&1 | head -1)
bu=$(grep -m1 x "$f" >&/dev/stdout | head -1)
bv=$(grep -m1 x "$f" &>/dev/stdout | head -1)
bw=$(grep -m1 x "$f" 2>/dev/null >&2 | head -1)
bx=$(grep -m1 x "$f" &>/dev/null | head -1)
by=$(grep -m1 -J x 02>/dev/stdout | head -1)
bz=$(grep -m1 -J x&>/dev/stdout | head -1)
ca=$(grep -m1 -J x 2>&1>/dev/null | head -1)
cb=$(grep -m1 -J x 2>|/dev/stdout | head -1)
cc=$(grep -m1 -o x "$f" >|/dev/stdout | head -1)
cd=$(grep -m1 -J x |& head -1)
ce=$(grep -m1 -J x 2>/dev/null |& head -1)
cf=$(grep -m1 x "$f" 2>|/dev/null | head -1)
cg=$(grep -m1 '^' <(echo) <(echo) | head -1)
ch=$(grep -m1 x "$f" 2> >(cat) | head -1)
ci=$(grep -m1 x '2'>/dev/null b | head -1)
cj=$(grep -m1 x "$f" 2>/dev/null </dev/null | head -1)
ck=$(grep -m1 x `ls` | head -1)
cl=$(grep -m1 -o 'grep -m1 x' "$f" | head -1)
co=$(grep -o grep -m1 "$f" | head -1)
cp=$(grep 'a|b' "$f" | head -1)
cq=$(grep x "$f" \
  | head -1)
cr=$(grep -m1 x "$f" | head -n 1)
cs=$(grep x "$f" | sed -n 1p)
ct=$(ls | head -1)
cu=$(grep x "$f" | head -1)   # grep-head-ok: fixture control, a marker with a reason
cv=$(grep x "$f" |
  head -n 1)
cw=$(grep x "$f" |&
  head -1)
cx=$(grep x "$f" |   # a comment after the pipe
  # and a comment line before the next command
  head -1)
# a comment is not continued by its backslash \
cy=$(grep x "$f" | head -1)
printf '%s\n' '# grep-head-ok: merely printed text'; grep x "$f" | head -1
cz=$(grep -c x "$f" ||
  echo 0)
da=$(echo $# | grep x | head -1)
db=$(grep ' #x' "$f" | head -1)
FX
want=""; for n in $(seq 1 111); do case " 6 7 10 12 19 93 95 96 97 99 101 103 104 105 108 109 " in *" $n "*) ;; *) want="$want$n " ;; esac; done
got=$(hits "$TMP/fx.sh" | cut -d: -f2 | tr '\n' ' ')
[ "$got" = "$want" ] && pass "fixture: 95 shapes are found, every one a review round named (#622; #628 r1-r7: -o, counts, context, -z, files, globs, quoting, redirections, |&, and r7's grep with the word grep as its pattern; #630 r1: a line carried on by a trailing | or |&, past a comment line too; a line after a comment ending in a backslash; a marker in quoted text), a quoted | in a pattern, a continuation line (found at its first line), a grep bounded by -m1, \$# and a quoted ' #' (neither is a comment); not found: a || carried line with no head,pgrep, a comment, head -12, a marker with a reason, sed -n 1p, head with no grep" \
  || fail "fixture: expected lines '$want', got '$got'"
grep -c . "$TMP/fx.sh" > "$TMP/n"; [ "$(cat "$TMP/n")" = 111 ] && pass "control: the fixture has its 111 lines" || fail "fixture lines: $(cat "$TMP/n")"

# The fact behind the rule, shown: -m1 -o over ONE line holding many matches still breaks on an early head, with
# SIGPIPE ignored (as in heavy-run's units: grep's write fails, rc 2) and with it default (grep dies of it, 141); the same
# grep into `sed -n 1p` does not. Python already ignores SIGPIPE itself; restore_signals decides what the child gets
# (False: ignored, as a systemd unit; True: default).
python3 -I -c 'import sys; sys.stdout.write("x " * 200000 + "\n")' > "$TMP/long"
cat > "$TMP/pipe.py" <<'PY'
import signal, subprocess, sys
ign, reader, f = sys.argv[1] == "ign", sys.argv[2], sys.argv[3]
if ign:
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)
cmd = 'set -o pipefail; grep -m1 -o x "$1" | ' + reader + ' >/dev/null 2>&1; echo $?'
print(subprocess.run(["bash", "-c", cmd, "_", f], capture_output=True, text=True, restore_signals=not ign).stdout.strip())
PY
for mode in ign:2 dfl:141; do
  want_rc=${mode#*:}; mode=${mode%:*}
  rc_head=$(python3 -I "$TMP/pipe.py" "$mode" 'head -n 1' "$TMP/long")
  rc_sed=$(python3 -I "$TMP/pipe.py" "$mode" 'sed -n 1p' "$TMP/long")
  [ "$rc_head" = "$want_rc" ] && [ "$rc_sed" = 0 ] && pass "control ($mode SIGPIPE): -m1 -o on one long line into head -1 fails under pipefail with rc $want_rc; into sed -n 1p it gives 0" \
    || fail "control ($mode SIGPIPE): head rc '$rc_head' (want $want_rc), sed rc '$rc_sed' (want 0)"
done

# The rule, over every suite and harness in tests/ and every file under scripts/ (with and without .sh, the libs, any
# Python that builds a shell line), symlinks followed: a symlinked file, or a file in a symlinked dir, is read where it
# points. The instrument must see the tree: a listing with few shell files is a broken one.
# verdict ROOT LINT [FLOOR_SH FLOOR_TESTS] prints a count line, then the hits. Status: 0 clean, 1 hits, 3 the listing
# failed, 4 the lint itself failed, 5 under the floor. Only 0 is a pass: a scan that did not run never passes.
verdict() {
  local r=$1 lint=$2 fsh=${3:-20} fts=${4:-50} list out f nsh=0 nts=0
  local -a A
  list=$( { find -L "$r/scripts" -type f ! -name '*.pyc' && find -L "$r/tests" -maxdepth 1 -type f -name '*.sh'; } | sort) || return 3
  mapfile -t A <<< "$list"
  for f in "${A[@]}"; do case "$f" in "$r"/scripts/*.sh) nsh=$((nsh + 1)) ;; "$r"/tests/*) nts=$((nts + 1)) ;; esac; done
  echo "$nts test files, $nsh .sh of $((${#A[@]} - nts)) script files"
  [ "$nsh" -ge "$fsh" ] && [ "$nts" -ge "$fts" ] || return 5
  out=$(python3 -I "$lint" "${A[@]}") || return 4
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | sed "s|^$r/||"; return 1
}

# Controls for the scan: a symlinked file in scripts/ and in tests/, and a file in a symlinked dir, are all read; a lint
# that fails, and a listing that fails, are never a pass.
T="$TMP/tree"; mkdir -p "$T/scripts" "$T/tests" "$TMP/away/d"
printf 'x=$(grep a "$f" | sed -n 1p)\n' > "$T/scripts/ok.sh"
printf 'x=$(grep a "$f" | head -1)\n' > "$TMP/away/bad.sh"
cp "$TMP/away/bad.sh" "$TMP/away/d/bad2.sh"; cp "$TMP/away/bad.sh" "$TMP/away/bad3.sh"
ln -s "$TMP/away/bad.sh" "$T/scripts/link.sh"; ln -s "$TMP/away/d" "$T/scripts/linkdir"
ln -s "$TMP/away/bad3.sh" "$T/tests/test-link.sh"
res=$(verdict "$T" "$TMP/lint.py" 1 1); rc=$?
[ "$rc" = 1 ] && [ "$(printf '%s\n' "$res" | tail -n +2 | LC_ALL=C sort | tr '\n' ' ')" = "scripts/link.sh:1 scripts/linkdir/bad2.sh:1 tests/test-link.sh:1 " ] \
  && pass "control: symlinked files (scripts/, tests/) and a symlinked dir are scanned where they point" \
  || fail "control: symlinks: rc $rc, '$res'"
printf 'raise SystemExit(2)\n' > "$TMP/broken.py"
verdict "$T" "$TMP/broken.py" 1 1 > /dev/null; rc=$?
[ "$rc" = 4 ] && pass "control: a lint that fails is a failed scan (4), never a pass" || fail "control: a failing lint gave rc $rc"
verdict "$TMP/none" "$TMP/lint.py" 0 0 > /dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && pass "control: a listing that fails (no such tree) is a failed scan (3), never a pass" || fail "control: a failing listing gave rc $rc"

res=$(verdict "$ROOT" "$TMP/lint.py"); rc=$?
case $rc in
  0) pass "no grep is piped into head -1 in tests/ or scripts/ (${res%%$'\n'*})" ;;
  1) H=$(printf '%s\n' "$res" | tail -n +2 | tr '\n' ' ')
     fail "grep|head -1 line(s): take the first line with sed -n 1p (or mark it '# grep-head-ok: <reason>'): $H" ;;
  5) fail "the scan sees ${res%%$'\n'*} (expected dozens): it is not looking at the tree" ;;
  *) fail "the scan did not run (status $rc: 3 the listing failed, 4 the lint failed)" ;;
esac

echo "grep-first-match: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
