#!/usr/bin/env python3
"""dreamteam - scripts/lib/check-fail-dedupe.py: print each NEW CHECK fail state once.

  python3 -I check-fail-dedupe.py STATE_FILE   < journal lines  >  "[check-fail] CHECK ..." lines

Input is `journalctl --user -o short-iso-precise` text:
  2026-12-14T08:47:21.138805-08:00 serialhub bash[187810]: CHECK lane-liveness-serialhub ok · 2 of 2 ... · ...
A line counts only with a parseable leading ISO timestamp (no timestamp: ignored, nothing printed) and the message
`CHECK <name> <ok|warn|fail> · <rest>` (the shape scripts/lib/check-line.sh publishes; name = [a-z0-9][a-z0-9-]{0,63},
a host suffix is part of it). Anything else (other text, unknown status, empty line, a line over 4096 bytes, a control
character) is ignored.
State file: JSON {name: [timestamp_in_microseconds, "<status> · <rest>" (cut to 300 chars)]}: the LAST state per name
with the time of its journal line. A line whose timestamp is OLDER than or EQUAL to the recorded one for its name is
ignored, so a replay of the journal (a follower restart re-reads the last lines) can never overwrite a newer state.
Otherwise: fail -> printed unless the record is the identical fail; ok/warn -> record updated, nothing printed.
Delivery before commit: the line (with its "[check-fail] " prefix, flushed) is written BEFORE the state is saved; if
the write fails (closed pipe) the process exits 1 without saving, so a fail the lead did not receive is replayed. A hard
kill between print and save can at worst re-announce that one fail. All of load, decide, print, save run under an flock
on STATE_FILE.lock. At most MAXNAMES names are kept: a new name evicts the oldest non-fail record (else the oldest
record), a new fail is never refused. Unreadable / corrupt / wrong-shape state is treated as empty, one stderr line.
Test seam (only with CHECK_FAIL_TEST_MODE=1): CHECK_FAIL_FAULT_AFTER_PRINT=1 exits between print and save.
"""
import datetime, fcntl, json, os, re, sys

MAXLINE = 4096
MAXNAMES = 2000
MAXCUR = 300          # stored detail; 2000 * (64 + 300 + overhead) is under 1 MB, far below the 4 MiB read bound
READMAX = 4 * 1024 * 1024
NAME = re.compile(r'^[a-z0-9][a-z0-9-]{0,63}$')
CTRL = re.compile(r'[\x00-\x1f\x7f]')
JLINE = re.compile(r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:[+-]\d\d:\d\d|Z)) \S{1,64} \S{1,128}: (CHECK .*)$')
_warned = False


def warn_once(msg):
    global _warned
    if not _warned:
        _warned = True
        print(msg, file=sys.stderr)


def load(path):
    try:
        with open(path, 'rb') as f:
            raw = f.read(READMAX + 1)
    except FileNotFoundError:
        return {}
    except OSError as e:
        warn_once('check-fail-dedupe: state unreadable (%s); treated as empty' % e.__class__.__name__)
        return {}
    try:
        if len(raw) > READMAX:
            raise ValueError('too big')
        d = json.loads(raw.decode('utf-8'))
        if not isinstance(d, dict) or not all(
                isinstance(k, str) and isinstance(v, list) and len(v) == 2 and isinstance(v[0], int)
                and not isinstance(v[0], bool) and isinstance(v[1], str) for k, v in d.items()):
            raise ValueError('shape')
        return d
    except Exception:
        warn_once('check-fail-dedupe: state file corrupt; treated as empty')
        return {}


def save(path, state):
    tmp = '%s.tmp.%d' % (path, os.getpid())
    try:
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(state, f)
        os.replace(tmp, path)
    except OSError as e:
        print('check-fail-dedupe: cannot write state (%s)' % e.__class__.__name__, file=sys.stderr)
        try:
            os.unlink(tmp)
        except OSError:
            pass


def micros(ts):
    try:
        d = datetime.datetime.fromisoformat(ts)
    except ValueError:
        return None
    if d.tzinfo is None:
        return None
    return (d - datetime.datetime(1970, 1, 1, tzinfo=datetime.timezone.utc)) // datetime.timedelta(microseconds=1)


def parse(line):
    """-> (ts_micros, name, status, rest) or None"""
    m = JLINE.match(line)
    if not m:
        return None
    t = micros(m.group(1))
    if t is None:
        return None
    msg = m.group(2)
    parts = msg[6:].split(' ', 2)
    if len(parts) < 3 or not NAME.match(parts[0]) or parts[1] not in ('ok', 'warn', 'fail'):
        return None
    if not parts[2].startswith('· '):
        return None
    return t, parts[0], parts[1], parts[2]


def evict_for(state):
    """make room for one new name: the oldest non-fail record, else the oldest record"""
    pool = [k for k, v in state.items() if not v[1].startswith('fail ')] or list(state)
    del state[min(pool, key=lambda k: state[k][0])]


def handle(path, lockf, line):
    p = parse(line)
    if p is None:
        return
    t, name, status, rest = p
    cur = ('%s %s' % (status, rest))[:MAXCUR]
    fcntl.flock(lockf, fcntl.LOCK_EX)
    try:
        state = load(path)
        rec = state.get(name)
        if rec is not None and t <= rec[0]:
            return                                  # a replay or a duplicate: never overwrites a newer state
        announce = status == 'fail' and (rec is None or rec[1] != cur)
        if rec is None and len(state) >= MAXNAMES:
            evict_for(state)
        state[name] = [t, cur]
        if announce:
            try:
                sys.stdout.write('[check-fail] ' + ('CHECK %s %s %s' % (name, status, rest))[:200] + '\n')
                sys.stdout.flush()
            except (OSError, ValueError, AttributeError):   # EPIPE, a closed file, or no stdout at all (fd 1 closed)
                print('check-fail-dedupe: cannot write stdout; not saved', file=sys.stderr)
                os._exit(1)
            if os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and os.environ.get('CHECK_FAIL_FAULT_AFTER_PRINT') == '1':
                os._exit(9)
        save(path, state)
    finally:
        fcntl.flock(lockf, fcntl.LOCK_UN)


def main(argv):
    if len(argv) != 2:
        print('usage: check-fail-dedupe.py STATE_FILE', file=sys.stderr)
        return 2
    path = argv[1]
    lockf = open(path + '.lock', 'a')
    inp = sys.stdin.buffer
    while True:
        raw = inp.readline(MAXLINE + 1)
        if not raw:
            break
        if len(raw) > MAXLINE and not raw.endswith(b'\n'):
            while True:                      # drain the rest of an over-long line
                more = inp.readline(MAXLINE)
                if not more or more.endswith(b'\n'):
                    break
            continue
        line = raw.rstrip(b'\n').decode('utf-8', 'replace')
        if CTRL.search(line):
            continue
        handle(path, lockf, line)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
