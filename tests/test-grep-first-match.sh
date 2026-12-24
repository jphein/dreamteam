#!/bin/bash
# The first-match shape `grep … | head -1` is not used in tests/ or scripts/ (Flow 1bc19222, Flow 76d7fdfa).
#
# Why: head exits after its first line. When grep still has output to write, the write fails. Where SIGPIPE is ignored
# (a systemd unit, as heavy-run starts full runs) grep exits 2 with "grep: write error: Broken pipe"; where it is
# default grep dies of the signal (141). Under pipefail either one fails the pipeline, so a check built on it goes red
# at random (test-transcripts-push-mux, 2026-12-23: 33/24 in a full run, 57/0 alone). The fix is `| sed -n 1p`, which
# prints the first line and reads to the end, or `${x%%$'\n'*}` on a captured value.
#
# THE CLAIM (the contract, #630 r6; trimmed to what the fixture and controls pin, #647 r4): the lint finds the shapes
# a person writes in this repo; a regex lint over shell is never a parser. A command line where a grep word (grep then
# whitespace) is followed anywhere later by a pipe (| or |&) into head taking its first line is a hit, unless a comment
# on it carries `# grep-head-ok: <reason>` (a marker in quoted text does not count). Pinned before head: command,
# command -p, env, !, { or (, and redirections. Pinned after it: -q, -v, -z, --quiet, --silent, --verbose,
# --zero-terminated, and redirections. The count: -1, -01, -n1, -n 1, -n 01, -n +1, --lines=1, --lines 1. It reads no
# grep option: a grep bounded by -m1 is a hit too. pgrep, zgrep, grep-helper and other names do not count.
# NOT covered, by the claim: a quoted or escaped command name (gr''ep, grep'', "grep", 'grep', \head, 'head', "head",
# $'gr\x65p'), a path (/usr/bin/head), a variable, function or alias, and a loop or if block piped into head.
# The fixture pins this boundary both ways: covered spellings found, excluded spellings not found.
#
# Command lines come from one pass over the whole file that keeps word and quote state across lines (#630 r1-r6).
# Pinned: '…', $'…', "…", $( … ), ` … ` and ${ … } nest (a nested ${ … ${ … } … } too); ( … ) and { … } groups hold
# a command over newlines; a name() { … } body stays line by line; a # that begins an unquoted word starts a comment,
# which ends at its line (a # inside ${ … } is content); backslash-newline is removed with no space; a newline outside
# every context ends the command unless a trailing |, |& or && carries it; a heredoc body (<<EOF, <<'EOF') is linted as
# text of its own. A hit is reported at the line of its grep word. A shell file that ends inside a '…' quote is
# reported (the lint cannot read it), never passed. A file is Python by its shebang's interpreter through env (-u NAME,
# -C DIR and -C/tmp attached, --unset, --chdir, -S STRING, -SSTRING, --split-string[=]STRING, a quoted -S word, a
# -iu cluster, NAME=VALUE), else by a .py name; Python is read one physical line at a time. Lexical still: grep and
# head in two pipelines on one command line are a hit (rewrite it, or mark it).
#
# LIMITS (#647 r4): the code reads these too, but no case pins them, so a change there can go unseen. Repeated
# prefixes (command -p env head) and repeated or clustered options after head (-q -v, -qvz); head-side redirections
# other than <, >|, &>, {fd}>, N<&M, <> and a double-quoted target (N>>, N>&M, a '…', concatenated or $var target); a
# newline inside "…" or $'…' carrying a pipeline; a quoted nested "${ … ${ … } … }"; a $( … ) inside ${ … }; a
# backtick ending a word; a top-level || carry; a `function name {` body; heredocs <<-, <<"EOF" and <<\EOF, two bodies
# on one line, a heredoc inside a code context; a direct interpreter (#!/usr/bin/python3) and env's other options (-i,
# --ignore-environment, -uNAME, a cluster with C or S after another option); an unreadable file's report, a backslash
# in a file name, the line an open quote is reported at, an open ", $' or ` at the end, the test-file floor, the default
# floors, and the scan's count line.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$TMP"' EXIT

cat > "$TMP/lint.py" <<'PY'
import os, re, sys
# the shapes, and which of them a case pins, are the header's (THE CLAIM and LIMITS; #630 r6, trimmed #647 r4).
# A redirection is blanked (same length, so a hit keeps its line) before the shape is matched, wherever it stands and
# however it is attached. Pinned at head: <, >|, &>, {fd}>, N<&M, <> and a double-quoted target (head</dev/stdin -1,
# >"out file", >|out, &>/dev/null, {fd}>out); the pattern also blanks N>, N>>, N>&M and '…', concatenated or $var
# targets, not pinned at head. A heredoc (<<) and a process substitution (<( >() are not redirections to a file and stay.
REDIR = re.compile(r"""(?:(?<![^\s|;&()])(?:\{[A-Za-z_][A-Za-z0-9_]*\}|[0-9]+))?(?:&>>?|>&|<&|<>|>>|>\|?(?!\()|<(?![<(]))"""
                   r"""\s*(?:"(?:[^"\\$`]|\\.|\$\{?\w+\}?)*"|'[^']*'|(?:\\.|\$\{?\w+\}?|[^\s|;&<>()"'\\$`])+)+""")
PREFIX = r"(?:\s*(?:!|\{|\(|command(?:\s+-p)?(?=\s)|env(?=\s)))*"
OPTS = r"(?:\s+(?:-[qvz]+|--quiet|--silent|--verbose|--zero-terminated))*"
COUNT = r"\s+(?:-(?:n\s*\+?0*1|0*1)|--lines(?:=|\s+)\+?0*1)(?=[\s|;&)}`\"']|$)"
SHAPE = re.compile(r"(?<![\w\-\\/])(?!(?<=['\"])grep['\"])grep(?=\s).*\|&?" + PREFIX + r"\s*head" + OPTS + COUNT)
MARK = re.compile(r"# grep-head-ok: \S")
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([A-Za-z_0-9]+))")
CARRY = re.compile(r"(?:\||\|&|&&)$")   # unquoted operators that carry a command on past its newline
CODE = ("$(", "(")                      # the contexts a ) closes
FUNC = re.compile(r"(?:\(\s*\)|(?:^|[\s;&|])function\s+\S+)\s*$")   # code ending a function head: its { is a body


def commands(text, first=1):
    """([(line, code, comments) per command line of shell text], (the context still open at the end, the line it
    opened on) or None), in one pass that keeps word and quote state across physical lines. What it reads, and which
    of those a case pins, is in the header (THE CLAIM and LIMITS)."""
    i, n, line = 0, len(text), first
    code, coms, start, where = [], [], first, []   # where: the line of each code chunk
    stack, word_start, ops, pending = [], True, "", []   # stack: [(context, line opened)]
    out = []

    def put(chunk):
        code.append(chunk); where.append(line)

    def emit():
        if "".join(code).strip() or coms:
            at, k = [], 0
            for chunk, ln in zip(code, where):
                at.append((k, ln)); k += len(chunk)
            out.append((start, "".join(code).replace("\n", " "), list(coms), at))

    while i < n:
        c = text[i]
        top = stack[-1][0] if stack else None
        if top == "'":                     # single quotes: everything literal up to the next '
            put(c); i += 1; line += c == "\n"
            if c == "'":
                stack.pop()
            continue
        if c == "\\" and i + 1 < n:
            if text[i + 1] == "\n":        # continuation: removed, nothing put in its place
                i += 2; line += 1
                continue
            put(text[i:i + 2]); i += 2; line += text[i - 1] == "\n"
            word_start, ops = False, ""
            continue
        if top == "$'":
            put(c); i += 1; line += c == "\n"
            if c == "'":
                stack.pop()
            continue
        if top in ("${", '"${'):           # a parameter expansion: a # in it is content, never a comment
            if c == "}":
                stack.pop(); put(c); i += 1; word_start, ops = False, ""
                continue
            if text.startswith("${", i):
                stack.append((top, line)); put("${"); i += 2
                continue
            if text.startswith("$(", i):
                stack.append(("$(", line)); put("$("); i += 2; word_start, ops = True, ""
                continue
            if c == '"' or (c == "'" and top == "${"):
                stack.append((c, line))
            put(c); i += 1; line += c == "\n"
            continue
        if top == '"':
            if text.startswith("${", i):
                stack.append(('"${', line)); put("${"); i += 2
                continue
            if text.startswith("$(", i):
                stack.append(("$(", line)); put("$("); i += 2; word_start, ops = True, ""
                continue
            if c == "`":
                stack.append(("`", line)); put(c); i += 1; word_start, ops = True, ""
                continue
            put(c); i += 1; line += c == "\n"
            if c == '"':
                stack.pop()
            continue
        # code: the top level, or inside $( … ) or ` … `
        if c == "`":                       # a backtick substitution opens, or the open one ends (part of a word)
            if top == "`":
                stack.pop(); word_start = False
            else:
                stack.append(("`", line)); word_start = True
            put(c); i += 1; ops = ""
            continue
        if c == "#" and word_start:
            j = text.find("\n", i)
            j = n if j < 0 else j
            coms.append(text[i:j]); i = j
            continue
        if c == "\n":
            i += 1; line += 1
            for strip, delim in pending:   # the bodies of this line's heredocs come first, in order
                body, body_start = [], line
                while i < n:
                    j = text.find("\n", i)
                    j = n if j < 0 else j
                    raw = text[i:j]; i = j + 1; line += 1
                    if (raw.lstrip("\t") if strip else raw) == delim:
                        break
                    body.append(raw)
                out.extend(commands("\n".join(body), body_start)[0])
            pending = []
            if stack or CARRY.search(ops):  # inside $( … ), or a pipe carries it: the command goes on
                put(" "); word_start = True
                continue
            emit()
            code, coms, start, where, word_start, ops = [], [], line, [], True, ""
            continue
        if c == "'":
            stack.append(("'", line))
        elif c == '"':
            stack.append(('"', line))
        elif text.startswith("$'", i):
            stack.append(("$'", line)); put("$"); i += 1; c = "'"
        elif text.startswith("$(", i):
            stack.append(("$(", line)); put("$"); i += 1; c = "("
        elif text.startswith("${", i):
            stack.append(("${", line)); put("$"); i += 1; c = "{"
        elif c == "(":                     # a subshell or group: a newline in it does not end the command
            stack.append(("(", line))
        elif c == "{" and word_start and text[i + 1:i + 2] in (" ", "\t", "\n") and not FUNC.search("".join(code)):
            stack.append(("{", line))      # a { } group (never a function body, which stays line by line)
        elif c == "}" and word_start and top == "{":
            stack.pop()
        elif c == ")" and top in CODE:
            if stack.pop()[0] == "$(":     # the end of a substitution is part of a word ($(x)#y is one word)
                put(c); i += 1; word_start, ops = False, ""
                continue
        elif text.startswith("<<", i) and not text.startswith("<<<", i) and (i == 0 or text[i - 1] != "<"):
            m = HEREDOC.match(text, i)
            if m:
                pending.append((m.group(1) == "-", next(g for g in m.groups()[1:] if g is not None)))
        put(c); i += 1
        if c in "'\"":
            word_start, ops = False, ""
        elif c in " \t":
            word_start = True
        elif c in ";|&()<>":
            word_start = True
            ops = ops + c if c in "|&" else ""
        else:
            word_start, ops = False, ""
    emit()
    return out, stack[-1] if stack else None


def env_command(args):
    """The program env runs: its options and their operands skipped, NAME=VALUE skipped, and -S / --split-string read
    as the start of the command line (#630 r6: `env -u python3 bash` runs bash). The pinned spellings, and the limits,
    are in the header."""
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("--unset", "--chdir"):
            i += 2; continue
        if a == "--split-string":
            args, i = args[i + 1:], 0; continue
        if a.startswith("--split-string="):
            args, i = [a.split("=", 1)[1]] + args[i + 1:], 0; continue
        if a.startswith("--") or a == "-":
            i += 1; continue
        if a.startswith("-"):
            step, split = 1, None
            for j, c in enumerate(a[1:], 1):
                if c in "uC":
                    step = 1 if a[j + 1:] else 2   # the operand is attached, or the next word
                    break
                if c == "S":
                    split = [a[j + 1:]] if a[j + 1:] else []
                    break
            if split is not None:
                args, i = split + args[i + 1:], 0; continue
            i += step; continue
        if "=" in a:
            i += 1; continue
        return a
    return None


def python_file(path, text):
    """The shebang decides (its interpreter, through env and its options); with none, a .py name is Python."""
    m = re.match(r"#!\s*(\S+)([^\n]*)", text)
    if m:
        prog, rest = os.path.basename(m.group(1)), m.group(2).split()
        if prog == "env":
            prog = os.path.basename((env_command(rest) or "").strip("\"'"))   # env -S "python3": a quoted word
        return re.fullmatch(r"python[0-9.]*", prog) is not None
    return path.endswith(".py")


def scan(path, text):
    """(hit lines, the context left open at the end of a shell file, else None). A Python file is not shell: each of
    its physical lines is read alone, so its own quoting rules can reach no further than the line."""
    if python_file(path, text):
        res = []
        for k, raw in enumerate(text.split("\n"), 1):
            res.extend(commands(raw, k)[0])
        open_ctx = None
    else:
        res, open_ctx = commands(text)
    hits = []
    for _, code, coms, at in res:
        m = SHAPE.search(REDIR.sub(lambda r: " " * len(r.group()), code))
        if m and not any(MARK.search(c) for c in coms):   # reported at the line its grep word came from
            hits.append(max(ln for k, ln in at if k <= m.start()))
    return hits, open_ctx


args = sys.argv[1:]
self_path = None
if args[:1] == ["--self"]:
    self_path, args = os.path.abspath(args[1]), args[2:]
for path in args:
    if self_path and os.path.abspath(path) == self_path:
        continue   # this suite itself, by its own path only (a link to it is read): its fixture holds the shape
    shown = path.replace("\\", "\\\\").replace("\n", "\\n")   # one report line per hit, whatever the name holds
    try:
        text = open(path, encoding="utf-8", errors="surrogateescape").read()
    except OSError as e:
        print(f"{shown}:0: unreadable ({e.strerror})"); continue
    hits, open_ctx = scan(path, text)
    for s in hits:
        print(f"{shown}:{s}")
    if open_ctx:
        print(f"{shown}:0: a {open_ctx[0]} opened at line {open_ctx[1]} is still open at the end: the lint cannot read it")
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
dc=$(grep 'x'#suffix "$f" | head -1)
dd=$(grep x\ #suffix "$f" | head -1)
de=$(gre\
p x "$f" | head -1)
df=$(grep x "$f" | head -\
1)
grep x "$f" | head -1; printf '%s\n' 'text|
# grep-head-ok: this is quoted data, not a comment
end'
cat > "$x" <<'EOF'
it's a body
EOF
dg=$(grep x "$f" | head -1)
cat > "$x" <<EOF
grep y "$f" | head -1
EOF
dh="$(printf '%s' "$y" | grep x | head -1)"
di="$(grep x "$f" | sed -n 1p)" # it's a control
dj=$(grep x "$f" | head -1)
dk=$(grep x $'it\'s' "$f" | head -1)
grep x "$f" |
  head -1
grep x "$f" |&
  head -1
grep x "$f" |   # a comment
  # and a comment line
  head -1
grep "$(printf x)"#suffix "$f" | head -1
grep $(printf x)#suffix "$f" | head -1
(true)#a comment after a subshell: grep x "$f" | head -1
grep x `ls
` | head -1
dm="`grep x "$f" | head -1`"
dn="`echo " #"`"; grep x "$f" | head -1
do=`case x in x) echo y;; esac`; grep x "$f" | head -1
: ${v:- #}; grep x "$f" | head -1
: ${v# #}; grep x "$f" | head -1
x="${v% #}"; grep x "$f" | head -1
{
  grep x "$f"
} | head -1
(
  grep x "$f"
) | head -1
grep x "$f" | (
  head -1
)
grep x "$f" | {
  head -1
}
grep x "$f" | command head -1
grep x "$f" | command -p head -1
grep x "$f" | env head -1
grep x "$f" | ! head -1
grep x "$f" | { head -1; }
grep x "$f" | (head -1)
grep x "$f" | </dev/stdin head -1
grep x "$f" | head </dev/stdin -1
grep x "$f" | head 2>/dev/null -1
grep x "$f" | head -q -1
grep x "$f" | head -q -n 1
grep x "$f" | head --lines=1
grep x "$f" | head --lines 1
grep x "$f" | head -n +1
grep x "$f" | head -n 01
grep x "$f" | head -n 10
grep x "$f" | head --lines=12
grep x "$f" | head -n +12
f() {
  grep a "$f" > "$x"
  ls | head -1
}
gr''ep x "$f" | head -1
grep x "$f" | \head -1
grep x "$f" | /usr/bin/head -1
$'gr\x65p' x "$f" | head -1
grep x "$f" | 'head' -1
x="${v:-" #"}"; grep x "$f" | head -1
grep x "$f" | head</dev/stdin -1
grep x "$f" | head>/dev/null -1
grep x "$f" | head -q</dev/stdin -1
grep x "$f" | >"out file" head -1
grep x "$f" | head >"out file" -1
grep x "$f" | >|out head -1
grep x "$f" | head >|out -1
grep x "$f" | &>/dev/null head -1
grep x "$f" | head &>/dev/null -1
grep x "$f" | {fd}>out head -1
grep x "$f" | head {fd}>out -1
grep x "$f" >| head -1
grep x "$f" | head 2>&1 -12
grep x "$f" | &>>"out file" head -1
grep x "$f" | head &>>"out file" -1
printf '%s\n' x >"$(grep x "$f" | head -1)"
grep x "$f" | head >out\ file -1
grep x "$f" | head >"out\" file" -1
\grep x "$f" | head -1
'grep' x "$f" | head -1
/usr/bin/grep x "$f" | head -1
grep x "$f" | head -1x
grep x "$f" | head -n 1x
grep x "$f" | envhead -1
grep x "$f" | commandhead -1
grep x f | head -1>out
grep x f | head -n1>out
printf x >"$(( $(grep x f | head -1) + 0 ))"
printf x >"`grep x f | head -1`"
grep x f | command -phead -1
grep x "$f" | head -v -1
grep x "$f" | head -z -1
grep x "$f" | head --quiet -1
grep x "$f" | head --silent -1
grep x "$f" | head --verbose -1
grep x "$f" | head --zero-terminated -1
grep x "$f" | head -01
grep x "$f" &&
  printf '%s\n' x | head -1
grep x "$f" | "head" -1
grep x "$f" | head 0<&3 -1
"grep" x "$f" | head -1
grep x "$f" | head <>file -1
: ${v:-${w:-x} #}; grep x f | head -1
grep-helper x f | head -1
grep'' x f | head -1
grep"" x f | head -1
FX
want=""; for n in $(seq 1 236); do case " 6 7 10 12 19 93 95 96 97 99 101 103 104 105 108 109 115 117 119 120 121 122 123 125 127 129 133 135 137 138 141 143 150 152 153 155 157 158 160 161 177 178 179 180 181 182 183 184 185 186 187 188 201 202 208 209 210 211 212 213 214 219 228 229 231 234 235 236 " in *" $n "*) ;; *) want="$want$n " ;; esac; done
got=$(hits "$TMP/fx.sh" | cut -d: -f2 | tr '\n' ' ')
[ "$got" = "$want" ] && pass "fixture: 168 shapes are found, every one a review round named (#622; #643 r1: N<&M attached to head (found), and a double-quoted \"grep\" (not found); #647 r1: <> attached to head (found); #647 r3: a # inside a nested \${ … \${ … } … } (found); #647 r4: grep-helper, grep'' and grep\"\" (not found: another name, and quoted spellings of the name); #638 r4: head -v, -z, --quiet, --silent, --verbose and --zero-terminated, each option the rule promises; #638 r5: a bare -01; #638 r6: a pipeline carried over a newline by && (found at its first line), and a double-quoted \"head\" (not found); #628 r1-r7: -o, counts, context, -z, files, globs, quoting, redirections, |&, and r7's grep with the word grep as its pattern; #630 r1: a line carried on by a trailing | or |&, past a comment line too; a line after a comment ending in a backslash; a marker in quoted text; #630 r2: a # after a quoted part or an escaped space, a command name or option split by backslash-newline, a quote running over lines with a marker-like line in it, a quote in a heredoc body, a heredoc body holding the shape, \"\$( … )\" nesting, an escaped quote in \$'…', a top-level pipe or |& carried over a newline and over comment lines; #630 r6 (the claim): a redirection attached to head or its option (head</dev/stdin -1), >|, &>, {fd}> and a quoted target, before or after head; a # inside \${ … } (a quoted \" #\" in \"\${ … }\" too), { } and ( ) groups over newlines (found at the grep), command/env/!/{/(/redirections before head, -q and redirections after it, -n 01, -n +1, --lines=1, --lines 1; #630 r4: a newline inside a backtick substitution, backticks inside double quotes (a quoted # in them), a case ) inside backticks; #630 r3: a # right after a closing \"\$( … )\" or \$( … )); a quoted | in a pattern, a continuation line (found at its first line), a grep bounded by -m1, \$# and a quoted ' #' (neither is a comment); not found: head -n 10 / --lines=12 / -n +12, a clobber into a file named head (>| head), head 2>&1 -12, a function body's lines (no group), the spellings NOT covered (gr''ep, \\head, /usr/bin/head, \$'gr\\x65p', 'head'), a # after a subshell's ), a || carried line with no head, heredoc bodies and their lines, pgrep, a comment, head -12, a marker with a reason, sed -n 1p, head with no grep" \
  || fail "fixture: expected lines '$want', got '$got'"
grep -c . "$TMP/fx.sh" > "$TMP/n"; [ "$(cat "$TMP/n")" = 236 ] && pass "control: the fixture has its 236 lines" || fail "fixture lines: $(cat "$TMP/n")"
# a redirection is BLANKED to its own length, never cut: the hit's line is read from its offset, so a pipeline that
# goes on to the next line after redirections would be reported a line early (its mutant was green on the r3 head)
printf 'cat 2>>e1 3>>e2 4>>e3 "$f" |\ngrep x | head -1\n' > "$TMP/blank.sh"
got=$(hits "$TMP/blank.sh" | cut -d: -f2); [ "$got" = 2 ] && pass "a grep on the line after redirections is reported at its own line, 2" \
  || fail "blanked redirections: expected line 2, got '$got'"
# and never LENGTHENED: twelve redirections before a grep near the end of line 1 would push its offset onto line 2
# (#638 r4; the case above pins only the shortening)
printf 'cat 2>>e1 3>>e2 4>>e3 5>>e4 6>>e5 7>>e6 8>>e7 9>>e8 10>>e9 11>>e10 12>>e11 13>>e12 "$f" | grep x |\nhead -1\n' > "$TMP/lengthen.sh"
got=$(hits "$TMP/lengthen.sh" | cut -d: -f2); [ "$got" = 1 ] && pass "a grep after twelve redirections on line 1 is reported at line 1" \
  || fail "lengthened redirections: expected line 1, got '$got'"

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
  local r=$1 lint=$2 fsh=${3:-20} fts=${4:-50} out f nsh=0 nts=0
  local -a A
  # names NUL-delimited end to end: a name holding a newline is one file, never two (#630 r3)
  { find -L "$r/scripts" -type f ! -name '*.pyc' -print0 && find -L "$r/tests" -maxdepth 1 -type f -name '*.sh' -print0; } \
    | sort -z > "$TMP/list" || return 3
  mapfile -d '' -t A < "$TMP/list"
  for f in "${A[@]}"; do case "$f" in "$r"/scripts/*.sh) nsh=$((nsh + 1)) ;; "$r"/tests/*) nts=$((nts + 1)) ;; esac; done
  echo "$nts test files, $nsh .sh of $((${#A[@]} - nts)) script files"
  [ "$nsh" -ge "$fsh" ] && [ "$nts" -ge "$fts" ] || return 5
  out=$(python3 -I "$lint" --self "$r/tests/test-grep-first-match.sh" "${A[@]}") || return 4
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
cp "$TMP/away/bad.sh" "$T/scripts/test-grep-first-match.sh"   # this suite's name, elsewhere: scanned
cp "$TMP/away/bad.sh" "$T/tests/test-grep-first-match.sh"     # this suite's own path: skipped
ln -s "$T/tests/test-grep-first-match.sh" "$T/scripts/self-link.sh"   # a link to it is another path: read
printf "x='never closed\ny=1\n" > "$T/scripts/open.sh"
printf "s = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/py.py"   # Python, read line by line: line 2
printf '#!/bin/bash\ngrep x "$f" |\n  head -1\n' > "$T/scripts/sh.py"            # a bash shebang wins over .py: line 2
printf '#!/usr/bin/env -S bash # python\ngrep x "$f" |\n  head -1\n' > "$T/scripts/envs"   # env -S bash is bash
printf "#!/usr/bin/env -S python3 -u\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envpy"   # env -S python3: Python, line 3
printf "#!/usr/bin/env -Spython3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envsa"   # env -Spython3 (attached): Python, line 3 (#647 r1)
printf "#!/usr/bin/env --split-string=python3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envss1"   # env --split-string=STRING: Python, line 3 (#647 r2)
printf "#!/usr/bin/env --split-string python3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envss2"   # env --split-string STRING: Python, line 3 (#647 r2)
printf '#!/usr/bin/env -iu python3 bash\ngrep x "$f" |\n  head -1\n' > "$T/scripts/enviu"   # env -iu NAME bash: u after another option takes its operand: bash, line 2 (#647 r2)
printf "#!/usr/bin/env -C/tmp python3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envca"   # env -C/tmp (operand attached): Python, line 3 (#647 r3)
printf "#!/usr/bin/env TEST=value python3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envnv"   # env NAME=VALUE skipped: Python, line 3 (#647 r3)
printf "#!/usr/bin/env -S \"python3\" -u\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envsq"   # env -S with a quoted interpreter word: Python, line 3 (#647 r4)
printf '#!/usr/bin/env -u python3 bash\ngrep x "$f" |\n  head -1\n' > "$T/scripts/envu"   # env -u NAME bash is bash: NAME is -u's operand
printf "#!/usr/bin/env -C /tmp python3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envc"   # env -C DIR python3: Python, line 3
printf '#!/usr/bin/env --unset python3 bash\ngrep x "$f" |\n  head -1\n' > "$T/scripts/envlu"   # env --unset NAME bash is bash (#638 r6)
printf "#!/usr/bin/env --chdir /tmp python3\ns = 'it\\\\'s'\ncmd = \"grep x f | head -1\"\n" > "$T/scripts/envlc"   # env --chdir DIR python3: Python, line 3 (#638 r6)
cp "$TMP/away/bad.sh" "$T/scripts/new"$'\n'"line.sh"   # a name holding a newline is one file, reported as one line
printf ':\n' > "$T/scripts/new"                        # the two halves exist and are clean: they must not stand in for it
res=$(verdict "$T" "$TMP/lint.py" 1 1); rc=$?
want="scripts/envc:3 scripts/envca:3 scripts/enviu:2 scripts/envlc:3 scripts/envlu:2 scripts/envnv:3 scripts/envpy:3 scripts/envs:2 scripts/envsa:3 scripts/envsq:3 scripts/envss1:3 scripts/envss2:3 scripts/envu:2 scripts/link.sh:1 scripts/linkdir/bad2.sh:1 scripts/new\\nline.sh:1 scripts/open.sh:0: a ' opened at line 1 is still open at the end: the lint cannot read it scripts/py.py:2 scripts/self-link.sh:1 scripts/sh.py:2 scripts/test-grep-first-match.sh:1 tests/test-link.sh:1 "
got=$(printf '%s\n' "$res" | tail -n +2 | LC_ALL=C sort | tr '\n' ' ')
[ "$rc" = 1 ] && [ "$got" = "$want" ] \
  && pass "control: symlinked files (scripts/, tests/) and a symlinked dir are scanned where they point; a file with this suite's name outside its path, and a link to the suite, are scanned; a shell file ending inside a quote is reported, never passed; a Python file is read line by line (its own quoting reaches no further), and the shebang decides what is Python (a bash shebang on a .py, env -S bash with 'python' in a comment); a name holding a newline is read as one file" \
  || fail "control: scan: rc $rc, got '$got', want '$want'"
printf 'raise SystemExit(2)\n' > "$TMP/broken.py"
verdict "$T" "$TMP/broken.py" 1 1 > /dev/null; rc=$?
[ "$rc" = 4 ] && pass "control: a lint that fails is a failed scan (4), never a pass" || fail "control: a failing lint gave rc $rc"
verdict "$TMP/none" "$TMP/lint.py" 0 0 > /dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && pass "control: a listing that fails (no such tree) is a failed scan (3), never a pass" || fail "control: a failing listing gave rc $rc"
mkdir -p "$TMP/few/scripts" "$TMP/few/tests"; printf ':\n' > "$TMP/few/scripts/ok.sh"; printf ':\n' > "$TMP/few/tests/test-ok.sh"
verdict "$TMP/few" "$TMP/lint.py" 2 1 > /dev/null 2>&1; rc=$?; verdict "$TMP/few" "$TMP/lint.py" 1 1 > /dev/null 2>&1; rc2=$?
[ "$rc" = 5 ] && [ "$rc2" = 0 ] && pass "control: a listing under its floor (1 .sh in scripts/, floor 2) is a failed scan (5); the same clean tree at a floor it meets is clean (0) (#647 r3)" \
  || fail "control: floor: under it rc $rc (want 5), at it rc $rc2 (want 0)"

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
