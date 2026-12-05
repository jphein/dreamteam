#!/usr/bin/env python3
"""transcript_cwd.py <transcript.jsonl> — print the directory a Claude Code session was started in.

A transcript is one JSON object per line; the lines that carry a turn hold "cwd". The FIRST such value is the
directory the session started in. Printed as it is, one line, exit 0. Exit 1 with nothing printed when the file
cannot be read, is not that shape, or no line among the first 4000 (or the first 64 MiB) carries a cwd that is a
plain absolute path. Memory is bounded: a line is read with readline(MAX_LINE + 1), and a line longer than
MAX_LINE (with or without a newline at its end) is a refusal BEFORE anything of it is parsed. A line whose "cwd"
key is PRESENT with any value that is not a plain absolute path (null too) is a refusal; only a line WITHOUT the
key is passed over. Used by the lane relaunch: the project dir's NAME is a lossy key (a_b and a-b share one), the
transcript's own cwd is not.
"""
import json
import sys

MAX_LINES, MAX_BYTES, MAX_LINE = 4000, 64 << 20, 16 << 20


def first_cwd(path):
    seen = 0
    with open(path, "rb") as f:
        for n in range(MAX_LINES):
            raw = f.readline(MAX_LINE + 1)
            if not raw:
                return None
            if len(raw) > MAX_LINE:
                return None                               # an oversized line: refused before it is parsed
            seen += len(raw)
            if seen > MAX_BYTES:
                return None
            try:
                d = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(d, dict) or "cwd" not in d:
                continue                                  # no cwd key on this line: look further
            c = d["cwd"]
            if isinstance(c, str) and c.startswith("/") and "\n" not in c and "\r" not in c:
                return c
            return None                                   # a first cwd that is not a plain path: not a transcript we know
    return None


if __name__ == "__main__":
    try:
        c = first_cwd(sys.argv[1]) if len(sys.argv) == 2 else None
    except Exception:
        c = None
    if c is None:
        sys.exit(1)
    sys.stdout.write(c + "\n")
