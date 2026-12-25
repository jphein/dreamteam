#!/usr/bin/env python3
"""ship_lint.py: the reader behind scripts/ship-lint.sh (TOOLING-FRICTION 2026-11-27 09:55, luna-deadlines' ship scripts).

Twice on 2026-11-27 a one-off ship script committed without the work it claimed: `set -uo pipefail` without `-e`, a
patch step that stopped early, a `cp` of a missing test file that nobody checked, and a commit that still ran. This
reads a ship script as TEXT and names each line that lets that happen:

  R1 no-errexit     the script never turns on errexit (`set -e`, `set -euo pipefail`, `set -o errexit`, ...) before
                    its first stage
  R2 unguarded      a `cp` / `mv` / `git add` / `git commit` stage runs where errexit is off (no `set -e` yet, or
                    after a `set +e`) and its line has no `|| exit`, `|| return`, `|| die` or `|| { ... exit ...}`
  R3 write-after    a repo write (`cp`, `mv`, `sed -i`, `git add`, or `>`/`>>` into a relative path) comes AFTER the
                    first `git commit`: the commit may not hold it

and one warning, which never changes the exit:

  W4 synced-draft   a PR body, gate comment, payload or bundle path under ~/Projects or ~/.claude (spelled ~, $HOME or
                    ${HOME}): per-run working state rewritten there is copied to every synced host; it goes in
                    `lane-workdir.sh <lane> <task>` (Flow 6d0bc531). An absolute /home/... spelling is not seen.

Exit 0 clean · 1 a finding (one line each: `<file>:<line>: <rule>: <text>`) · 2 usage or an unreadable file.

What it cannot see (it is a text reader, not a shell): functions or files it sources (`source`, `.`); commands built
in strings (`eval`, `bash -c "..."`); errexit being suppressed inside `if`/`while` conditions, `&&`/`||` lists and
command substitutions; a failure in a pipeline without `pipefail`; aliases. A clean result means these three rules
found nothing, not that the script is safe; the template (scripts/ship-template.sh) is the safe shape.
"""
from __future__ import annotations

import re
import sys

STAGE = re.compile(r"(?:^|[;&|(]\s*|\bthen\s+|\bdo\s+|\belse\s+|\{\s*)(cp|mv|git\s+(?:-[cC]\s+\S+\s+)*(?:add|commit))\b")
WRITE = re.compile(r"(?:^|[;&|(]\s*|\bthen\s+|\bdo\s+|\{\s*)(cp|mv|sed\s+(?:-[a-zA-Z]*\s+)*-i|git\s+(?:-[cC]\s+\S+\s+)*add)\b")
COMMIT = re.compile(r"(?:^|[;&|(]\s*|\bthen\s+|\bdo\s+|\{\s*)git\s+(?:-[cC]\s+\S+\s+)*commit\b")
REDIR = re.compile(r"(?<![<>&0-9])>>?\s*(?!&)")
TARGET = re.compile(r"""(['"]?)([^'"\s;|&)]+)""")
GUARD = re.compile(r"\|\|\s*(?:exit|return|die|fail|\{[^}]*\bexit\b)")
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
SYNCED = re.compile(r"""(?:~|\$HOME|\$\{HOME\})/(?:Projects|\.claude)/[^\s'"`;|&)]*""")
DRAFT = re.compile(r"(?:body|comment|payload)[^/]*$|\.bundle$", re.I)
SET = re.compile(r"(?:^|[;&]\s*)set\s+([-+][^;&|]*)")


def errexit_change(line: str):
    """True if this line turns errexit on, False if off, None if it does not touch it."""
    m = SET.search(line)
    if not m:
        return None
    args = m.group(1).split()
    state = None
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-o", "+o") and i + 1 < len(args):
            if args[i + 1] == "errexit":
                state = a == "-o"
            i += 2
            continue
        if a.startswith("-") and not a.startswith("--") and "e" in a[1:]:
            state = True
        elif a.startswith("+") and "e" in a[1:]:
            state = False
        i += 1
    return state


def mask(s: str, state: str):
    """Fill the inside of quotes with "_" (one token, so a word in a string is not a command and `-c k="a b"` stays
    one argument) and drop a trailing comment.
    state is the quote still open from the previous physical line ('', "'" or '"'); returns (masked, state)."""
    out, i = [], 0
    while i < len(s):
        c = s[i]
        if state == "'":
            if c == "'":
                state = ""
                out.append(c)
            else:
                out.append("_")
        elif state == '"':
            if c == "\\" and i + 1 < len(s):
                out.append("__")
                i += 2
                continue
            if c == '"':
                state = ""
                out.append(c)
            else:
                out.append("_")
        else:
            if c == "\\" and i + 1 < len(s):
                out.append(s[i:i + 2])
                i += 2
                continue
            if c in "'\"":
                state = c
                out.append(c)
            elif c == "#" and (i == 0 or s[i - 1] in " \t;"):
                break
            else:
                out.append(c)
        i += 1
    return "".join(out), state


def logical_lines(text: str):
    """(first line number, masked text) per logical line: continuations and multi-line quotes joined, quoted text
    blanked, comments and heredoc bodies dropped."""
    out, buf, rbuf, start, body_end, state = [], "", "", None, None, ""
    for n, raw in enumerate(text.splitlines(), 1):
        if body_end is not None:
            if raw.strip() == body_end or raw.lstrip("\t") == body_end:
                body_end = None
            continue
        s = raw.rstrip()
        if not buf and not state and (not s.strip() or s.lstrip().startswith("#")):
            continue
        if start is None:
            start = n
        # the heredoc word is read before masking, which blanks a quoted <<'EOF'
        hd = HEREDOC.search(s) if not state else None
        m, state = mask(s, state)
        r = s[: len(m)]  # the raw text over the same offsets (a dropped comment is dropped from both)
        if state or m.endswith("\\"):
            cont = m.endswith("\\")
            buf += (m[:-1] if cont else m) + ("_" if state else " ")  # a newline inside a quote stays in the token
            rbuf += (r[:-1] if cont else r) + " "
            continue
        buf += m
        rbuf += r
        out.append((start, buf, rbuf))
        if hd:
            body_end = hd.group(2)
        buf, rbuf, start = "", "", None
    if buf:
        out.append((start, buf, rbuf))
    return out


def lint(path: str):
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError as e:
        return None, None, f"{path}: cannot read ({e.strerror})"
    findings, warnings = [], []
    errexit = False
    seen_errexit = False
    first_stage = None
    commit_line = None
    for n, line, raw in logical_lines(text):
        ch = errexit_change(line)
        if ch is not None:
            errexit = ch
            seen_errexit = seen_errexit or ch
        st = STAGE.search(line)
        if st:
            first_stage = first_stage or n
            if not errexit and not GUARD.search(line):
                words = st.group(1).split()
                name = f"git {words[-1]}" if words[0] == "git" else words[0]
                findings.append((n, "R2 unguarded", f"`{name}` runs with errexit off and no `|| exit`: {line.strip()[:120]}"))
        if commit_line is not None:
            w = WRITE.search(line)
            red = []
            for rm in REDIR.finditer(line):  # the '>' is outside quotes (masked); its target is read from the raw text
                tm = TARGET.match(raw, rm.end())
                if tm and not re.match(r"(/|~|\$|&|-$)", tm.group(2)):
                    red.append(tm.group(2))
            if w or red:
                what = w.group(1) if w else f"> {red[0]}"
                findings.append((n, "R3 write-after", f"`{what}` after the commit on line {commit_line}: the commit may not hold it: {line.strip()[:120]}"))
        for sm in SYNCED.finditer(raw):
            if DRAFT.search(sm.group(0)):
                warnings.append((n, "W4 synced-draft", f"`{sm.group(0)[:80]}` is per-run working state in a synced tree: use lane-workdir.sh <lane> <task>"))
                break
        if COMMIT.search(line) and commit_line is None:
            commit_line = n
    if not seen_errexit and first_stage:
        findings.insert(0, (first_stage, "R1 no-errexit", "no `set -e` (or -euo pipefail / -o errexit) before the first cp/mv/git stage; a failed step does not stop the script"))
    return sorted(findings), sorted(warnings), None


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if argv else 2
    rc = 0
    for path in argv:
        findings, warnings, err = lint(path)
        if err:
            print(f"ship-lint: {err}", file=sys.stderr)
            rc = max(rc, 2)
            continue
        for n, rule, msg in sorted(findings + warnings):
            print(f"{path}:{n}: {rule}: {msg}")
        if findings:
            rc = max(rc, 1)
        else:
            w = f"; {len(warnings)} warning(s)" if warnings else ""
            print(f"{path}: ok (R1-R3 found nothing{w}; see --help for what this cannot see)")
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
