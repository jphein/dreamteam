#!/usr/bin/env python3
"""dreamteam - scripts/lib/check-fail-dedupe.py: print each NEW CHECK fail state once.

  python3 -I check-fail-dedupe.py STATE_FILE   < lines  >  "CHECK ..." lines (trimmed to 200 chars)

Reads journal text on stdin. A line counts only when it is exactly `CHECK <name> <ok|warn|fail> · <rest>` (the shape
scripts/lib/check-line.sh publishes; name = [a-z0-9][a-z0-9-]{0,63}, a host suffix is part of it). Anything else (other
text, an unknown status, an empty line, a line over 4096 bytes, a line with a control character) is ignored.
The state file (JSON {name: "<status> · <rest>"}) holds the LAST state per name:
  fail  -> printed unless the record is the identical fail (same status and same text after it)
  ok/warn -> the record is updated, nothing is printed (so a later fail prints again)
The line is printed BEFORE the state is saved (a crash in between can print a fail twice after the restart, never lose
one), all under an flock on STATE_FILE.lock (load, decide, print, save per line), so two dedupers on one state file lose
no entry and never both announce one new fail. The stream has no timestamps (-o cat): ordering across a restart is the
follower's journal cursor (check-fail-follow.sh), not this script's job. The state file is written atomically (temp +
rename) only when a record changes; one that cannot be read or is not a {str: str} object is treated as empty, with
one stderr line. Stdout is flushed per line. CHECK_FAIL_FAULT_AFTER_PRINT=1 is a test seam: exit between print and save.
"""
import fcntl, json, os, re, sys

MAXLINE = 4096
NAME = re.compile(r'^[a-z0-9][a-z0-9-]{0,63}$')
CTRL = re.compile(r'[\x00-\x1f\x7f]')
MAXNAMES = 2000
_warned = False


def warn_once(msg):
    global _warned
    if not _warned:
        _warned = True
        print(msg, file=sys.stderr)


def load(path):
    try:
        with open(path, 'rb') as f:
            raw = f.read(4 * 1024 * 1024 + 1)
    except FileNotFoundError:
        return {}
    except OSError as e:
        warn_once('check-fail-dedupe: state unreadable (%s); treated as empty' % e.__class__.__name__)
        return {}
    try:
        d = json.loads(raw.decode('utf-8'))
        if not isinstance(d, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in d.items()):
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


def parse(line):
    """-> (name, status, rest) or None"""
    if not line.startswith('CHECK '):
        return None
    parts = line[6:].split(' ', 2)
    if len(parts) < 3 or not NAME.match(parts[0]) or parts[1] not in ('ok', 'warn', 'fail'):
        return None
    if not parts[2].startswith('· '):
        return None
    return parts[0], parts[1], parts[2]


def handle(path, lockf, line):
    p = parse(line)
    if p is None:
        return
    name, status, rest = p
    cur = '%s %s' % (status, rest)
    fcntl.flock(lockf, fcntl.LOCK_EX)
    try:
        state = load(path)
        if state.get(name) == cur:
            return
        if name not in state and len(state) >= MAXNAMES:
            return
        state[name] = cur
        if status == 'fail':
            sys.stdout.write(line[:200] + '\n')
            sys.stdout.flush()
            if os.environ.get('CHECK_FAIL_FAULT_AFTER_PRINT') == '1':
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
