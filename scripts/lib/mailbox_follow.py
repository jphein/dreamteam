#!/usr/bin/env python3
"""dreamteam - scripts/lib/mailbox_follow.py: follow an agent-mail mailbox FROM WHERE THE LAST WATCH STOPPED.

    python3 -I mailbox_follow.py --state FILE [--prefix P] MAILBOX

Why (friction 9a9bf5b, 2026-12-19 10:39): sen-watch followed the mailbox with `agent-mail watch` (tail -n0 -F), which
starts at the END of the file. watch-once.sh ends the watch on its first line and the lead starts the next one when its
turn is over, so every line appended in that gap was never printed (10:39:23 and 10:39:55 were lost between 10:39:11
and 10:40:23). The follower reads the file, so it must print every line appended to it, whatever route wrote it.

How:
  * STATE holds "<inode> <byte offset>": the end of the last line this follower wrote. Each line is written to stdout
    first and the offset saved after (TERM/HUP/INT ignored across the pair): a kill between the two repeats a line,
    never loses one. With no state the follow starts at the end of the file (a first start does not replay history).
  * REPLAY: a line written into the pipe is lost when watch-once ends the pipeline before reading it. So a start also
    replays the lines BEFORE the saved offset whose timestamp is within REPLAY seconds (default 600, the window of
    watch-once's dedupe, which skips the ones it already printed). Residual: a line lost in the pipe AND a next watch
    more than REPLAY seconds later.
  * BACKLOG: more than MAX lines (default 50) waiting at start prints one line naming how many were skipped and how to
    read them, then the newest MAX. Each printed line wakes the lead; a day's backlog would be a flood.
  * The mailbox replaced (another inode) or shorter than the offset: read from its start. A last line with no newline
    waits for its newline. A missing mailbox is waited for.
  * Output: PREFIX + the line with terminal controls removed (agent-mail's show(): C0 but tab, DEL, C1 as UTF-8), cut
    to 4000 bytes with "[cut]", ONE os.write per line (sen-watch's line-atomic rule). A closed stdout ends it, exit 1.
Seams: MAILBOX_FOLLOW_POLL (s, default 1), MAILBOX_FOLLOW_REPLAY (s), MAILBOX_FOLLOW_MAX (lines), MAILBOX_FOLLOW_NOW
(epoch, tests). Exit 1 stdout closed · 22 usage. An unwritable state never silences a line (one stderr note).
"""
import datetime
import os
import re
import signal
import sys
import time

CAP = 4000
TS = re.compile(rb"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4}) ")
CTRL = re.compile(rb"[\x00-\x08\x0b-\x1f\x7f]|\xc2[\x80-\x9f]")


def envint(name, default):
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return default


def usage(msg):
    sys.stderr.write("mailbox_follow: %s\nusage: mailbox_follow.py --state FILE [--prefix P] MAILBOX\n" % msg)
    sys.exit(22)


class Follower:
    def __init__(self, path, state, prefix):
        self.path, self.state, self.prefix = path, state, prefix.encode()
        self.noted = False

    def note(self, msg):
        if not self.noted:
            sys.stderr.write("mailbox_follow: %s\n" % msg)
            self.noted = True

    def load(self):
        try:
            with open(self.state) as f:
                ino, off = f.read().split()
            return int(ino), int(off)
        except (OSError, ValueError):
            return None

    def save(self, ino, off):
        tmp = "%s.tmp.%d" % (self.state, os.getpid())
        try:
            with open(tmp, "w") as f:
                f.write("%d %d\n" % (ino, off))
            os.replace(tmp, self.state)
        except OSError as e:
            self.note("cannot save the position (%s); lines are still printed" % e.__class__.__name__)
            try:
                os.unlink(tmp)
            except OSError:
                pass

    def emit(self, line):
        s = self.prefix + CTRL.sub(b"", line)
        if len(s) > CAP:
            s = s[:CAP - 5].decode("utf-8", "ignore").encode() + b"[cut]"
        s += b"\n"
        try:
            while s:
                s = s[os.write(1, s):]
        except BrokenPipeError:
            sys.exit(1)

    def emit_mark(self, line, ino, off):
        old = [signal.signal(sg, signal.SIG_IGN) for sg in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)]
        try:
            self.emit(line)
            self.save(ino, off)
        finally:
            for sg, h in zip((signal.SIGTERM, signal.SIGHUP, signal.SIGINT), old):
                signal.signal(sg, h)


def recent_start(f, before, cutoff):
    """Offset of the first line ending at or before `before` whose timestamp is >= cutoff; `before` if none."""
    lo = max(0, before - (1 << 20))
    f.seek(lo)
    data = f.read(before - lo)
    pos = lo
    lines = data.split(b"\n")
    if lo > 0:                       # the first piece is a partial line
        pos += len(lines[0]) + 1
        lines = lines[1:]
    for ln in lines:
        if pos >= before:
            break
        m = TS.match(ln)
        if m:
            try:
                t = datetime.datetime.strptime(m.group(1).decode(), "%Y-%m-%dT%H:%M:%S%z").timestamp()
            except ValueError:
                t = None
            if t is not None and t >= cutoff:
                return pos
        pos += len(ln) + 1
    return before


def main(argv):
    state = prefix = path = None
    prefix = ""
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("--state", "--prefix"):
            if i + 1 >= len(argv):
                usage("%s needs a value" % a)
            if a == "--state":
                state = argv[i + 1]
            else:
                prefix = argv[i + 1]
            i += 2
        elif a.startswith("-"):
            usage("unknown option '%s'" % a)
        else:
            if path is not None:
                usage("one mailbox only")
            path = a
            i += 1
    if not state or not path:
        usage("--state and a mailbox are required")
    try:
        poll = max(0.05, float(os.environ.get("MAILBOX_FOLLOW_POLL", "1")))
    except ValueError:
        poll = 1.0
    replay = envint("MAILBOX_FOLLOW_REPLAY", 600)
    mx = max(1, envint("MAILBOX_FOLLOW_MAX", 50))
    now = envint("MAILBOX_FOLLOW_NOW", 0) or time.time()
    fo = Follower(path, state, prefix)
    saved = fo.load()
    name = os.path.basename(path)[:-3] if path.endswith(".md") else os.path.basename(path)
    absent = not os.path.exists(path)   # a mailbox that appears later is new from its first byte
    first = True
    f = None
    ino = off = None
    pend = b""
    while True:
        try:
            st = os.stat(path)
        except OSError:
            if f:
                f.close()
                f = None
            time.sleep(poll)
            continue
        if f is None or st.st_ino != ino or st.st_size < off:
            if f:
                f.close()
            try:
                f = open(path, "rb")
            except OSError:
                time.sleep(poll)
                continue
            if first:
                if absent:
                    off = 0                                  # it did not exist when the follow started
                elif saved is None:
                    off = st.st_size                         # first start ever: no history replay
                elif saved[0] != st.st_ino or saved[1] > st.st_size:
                    off = 0                                  # replaced or shortened since: all of it is new
                else:
                    off = recent_start(f, saved[1], now - replay)
            else:
                off = 0                                      # replaced or shortened while following
            ino = st.st_ino
            pend = b""
            if saved is None and first:
                fo.save(ino, off)
        if st.st_size > off + len(pend) and off > 0 and not pend:
            # shortened AND refilled past the offset between two polls: the byte before the offset is no longer
            # the end of a line, so the offset points into the new content: read the file from its start
            f.seek(off - 1)
            if f.read(1) != b"\n":
                off = 0
        if st.st_size > off + len(pend):
            f.seek(off + len(pend))
            pend += f.read(st.st_size - off - len(pend))
        if b"\n" in pend:
            body, pend = pend.rsplit(b"\n", 1)
            lines = body.split(b"\n")
            if first and len(lines) > mx:
                skipped = lines[:-mx]
                off += sum(len(x) + 1 for x in skipped)
                fo.emit_mark(b"%d earlier mailbox lines not shown (the watch was away): agent-mail inbox %s %d"
                             % (len(skipped), name.encode(), len(lines)), ino, off)
                lines = lines[-mx:]
            for ln in lines:
                off += len(ln) + 1
                fo.emit_mark(ln, ino, off)
        first = False
        time.sleep(poll)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except KeyboardInterrupt:
        sys.exit(130)
