#!/usr/bin/env python3
"""rm_guard_check.py FILE...: Sen's rule (2026-12-10): every rm / rmdir / unlink / find -delete / mv -f on a variable path is
written with ${VAR:?}. Prints `FILE:LINE: text` for each deleting command that has a double-quoted or bare argument holding a
$VAR or ${VAR...} that is not exactly ${VAR:?} (a command substitution $( ) is not a bare variable). Exit 1 if any."""
import re
import sys

CMD = re.compile(r'(?<![\w./-])(rm|rmdir|unlink|find|mv)(?=\s)')
TOK = re.compile(r'''"(?:[^"\\]|\\.)*"|[^\s;|&)"']+|\s+''')
BAD = re.compile(r'\$(?!\{\w+:\?\})(?!\()')   # a $ that opens neither ${NAME:?} nor $( )
bad = 0
for fn in sys.argv[1:]:
    for n, line in enumerate(open(fn, errors="replace"), 1):
        if line.lstrip().startswith("#"):
            continue
        for m in CMD.finditer(line):
            verb = m.group(1)
            # inside a single-quoted string it is data (a test fixture, a mutation pattern), except a trap's command string
            if line[:m.start()].count("'") % 2 == 1 and not re.match(r'\s*trap\s', line):
                continue
            rest = line[m.end():]
            toks = []
            pos = 0
            while pos < len(rest):
                t = TOK.match(rest, pos)
                if not t:
                    break
                toks.append(t.group(0))
                pos = t.end()
            text = "".join(toks)
            if verb == "find" and "-delete" not in text:
                continue
            if verb == "mv" and not re.search(r'\s-\w*[fT]', " " + text):
                continue
            if any(BAD.search(re.sub(r'\$\{\w+:\?\}|\$\([^)]*\)', '', t)) for t in toks if t.strip()):
                print(f"{fn}:{n}: {line.strip()[:150]}")
                bad = 1
                break
sys.exit(bad)
