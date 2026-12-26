#!/usr/bin/env python3
"""dreamteam — mail_from.py: count the mails of the last N hours whose sender is the bare default `agent`.

    mail_from.py DIR [--hours 24] [--now EPOCH]

Prints one `<mailbox>\\t<count>\\t<MM-DD HH:MM>\\t<raven id or ->` line per mailbox with at least one such mail (the
mailbox the mails LANDED in, i.e. the recipient, and its newest such mail by its own timestamp and raven id, so it can
be found with one grep), then `TOTAL\\t<n>\\tFILES\\t<m>`.
Exit 0 read everything; 3 DIR cannot be read; 4 a mailbox could not be read (its name is on stderr: unknown is never zero).

A mailbox line is `<ISO time with offset> from=<sender>[@<host>]: [raven <id>] <text>` (agent-mail, raven's append). The
sender is `agent` only when AGENT_MAIL_FROM was unset where the lane sent: Flow row e57241c9 found 2273 of sen.md's mails
that way, every familiar lane, so a reply could not be told from any other. Only the first 120 bytes of a line are read
for the sender (text never decides anything) and each mailbox is read from its last 8 MB, so a huge file is bounded.
"""
import os, re, sys, time
from datetime import datetime

LINE = re.compile(rb"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4}) from=agent(?:@[A-Za-z0-9.-]+)?:(?: \[raven ([0-9A-Z]{6,26})\])?")
TAIL = 8 * 1024 * 1024


def main(argv):
    if not argv or argv[0].startswith("-"):
        print("usage: mail_from.py DIR [--hours N] [--now EPOCH]", file=sys.stderr)
        return 22
    d, hours, now = argv[0], 24.0, None
    i = 1
    while i < len(argv):
        if argv[i] == "--hours" and i + 1 < len(argv):
            hours = float(argv[i + 1]); i += 2
        elif argv[i] == "--now" and i + 1 < len(argv):
            now = float(argv[i + 1]); i += 2
        else:
            print("usage: mail_from.py DIR [--hours N] [--now EPOCH]", file=sys.stderr)
            return 22
    now = time.time() if now is None else now
    since = now - hours * 3600
    try:
        names = sorted(n for n in os.listdir(d) if n.endswith(".md"))
    except OSError as e:
        print("cannot read %s: %s" % (d, e.strerror), file=sys.stderr)
        return 3
    total = files = 0
    bad = 0
    for n in names:
        p = os.path.join(d, n)
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        try:
            with open(p, "rb") as f:
                size = os.fstat(f.fileno()).st_size
                if size > TAIL:
                    f.seek(size - TAIL)
                    f.readline()                      # the first line of a cut read is partial
                data = f.read()
        except OSError as e:
            print("cannot read %s: %s" % (n, e.strerror), file=sys.stderr)
            bad = 1
            continue
        files += 1
        c = 0
        newest = None                                 # (epoch, "MM-DD HH:MM" as the mailbox spells it, raven id or "-")
        for raw in data.split(b"\n"):
            m = LINE.match(raw[:120])
            if not m:
                continue
            try:
                t = datetime.strptime(m.group(1).decode("ascii"), "%Y-%m-%dT%H:%M:%S%z").timestamp()
            except ValueError:
                continue
            if t >= since:
                c += 1
                if newest is None or t >= newest[0]:
                    stamp = m.group(1).decode("ascii")[5:16].replace("T", " ")
                    newest = (t, stamp, (m.group(2) or b"-").decode("ascii"))
        if c:
            print("%s\t%d\t%s\t%s" % (n[:-3], c, newest[1], newest[2]))
            total += c
    print("TOTAL\t%d\tFILES\t%d" % (total, files))
    return 4 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
