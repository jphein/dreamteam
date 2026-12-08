#!/usr/bin/env python3
"""lead-watchdog's reader of one Claude Code sessions file (~/.claude/sessions/<pid>.json), read from stdin.

    session_meta.py <pid>   → prints "<pid> <session id> <cwd> <procStart>" and exits 0, or prints nothing and exits 1.

The whole file or nothing (xreview rounds 2 to 6 on Flow row 0adf5ec4, each a way for a prefix, a repaired byte or a
dropped byte to pass for a whole valid file with jq or a shell variable): at most 64 KB; strict UTF-8 (a lone or
over-range sequence is an error, never U+FFFD); exactly one JSON document, strict (a raw NUL, a control character in
a string, NaN, a trailing byte, a BOM are errors); an object whose kind is "interactive", whose pid is an integer equal
to the file's own name, whose session id is a lowercase UUID, whose cwd is a plain absolute path and whose procStart is
a decimal string. Every other key is ignored. The caller still compares procStart with the process's own start time.
"""
import json
import re
import sys

UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\Z")
PLAIN = re.compile(r"/[A-Za-z0-9_./-]+\Z")
DIGITS = re.compile(r"[0-9]+\Z")


def _no_constant(name):
    raise ValueError(name)


def main(argv):
    if len(argv) != 2 or not DIGITS.match(argv[1]):
        return 1
    raw = sys.stdin.buffer.read(65537)
    if len(raw) > 65536:
        return 1
    try:
        doc = json.loads(raw.decode("utf-8"), parse_constant=_no_constant)
    except (ValueError, RecursionError):
        return 1
    if not isinstance(doc, dict) or doc.get("kind") != "interactive":
        return 1
    pid, sid, cwd, start = doc.get("pid"), doc.get("sessionId"), doc.get("cwd"), doc.get("procStart")
    if type(pid) is not int or str(pid) != argv[1]:
        return 1
    if not (isinstance(sid, str) and UUID.match(sid) and isinstance(cwd, str) and PLAIN.match(cwd)
            and isinstance(start, str) and DIGITS.match(start)):
        return 1
    print(pid, sid, cwd, start)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
