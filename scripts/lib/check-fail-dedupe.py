#!/usr/bin/env python3
"""dreamteam - scripts/lib/check-fail-dedupe.py: print each NEW CHECK fail state once.

  python3 -I check-fail-dedupe.py STATE_FILE   < lines  >  "CHECK ..." lines (trimmed to 200 chars)

Reads journal text on stdin. A line counts only when it is exactly `CHECK <name> <ok|warn|fail> · <rest>` (the shape
scripts/lib/check-line.sh publishes; name = [a-z0-9][a-z0-9-]{0,63}, a host suffix is part of it). Anything else (other
text, an unknown status, an empty line, a line over 4096 bytes, a line with a control character) is ignored.
The state file (JSON {name: "<status> · <rest>"}) holds the LAST state per name:
  fail  -> printed unless the record is the identical fail (same status and same text after it)
  ok/warn -> the record is updated, nothing is printed (so a later fail prints again)
The state file is written atomically (temp + rename) only when a record changes; one that cannot be read or is not a
{str: str} object is treated as empty, with one stderr line. Stdout is flushed per line.
"""
import json, os, re, sys

MAXLINE = 4096
NAME = re.compile(r'^[a-z0-9][a-z0-9-]{0,63}$')
CTRL = re.compile(r'[\x00-\x1f\x7f]')
MAXNAMES = 2000


def load(path):
    try:
        with open(path, 'rb') as f:
            raw = f.read(4 * 1024 * 1024 + 1)
    except FileNotFoundError:
        return {}
    except OSError as e:
        print('check-fail-dedupe: state unreadable (%s); treated as empty' % e.__class__.__name__, file=sys.stderr)
        return {}
    try:
        d = json.loads(raw.decode('utf-8'))
        if not isinstance(d, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in d.items()):
            raise ValueError('shape')
        return d
    except Exception:
        print('check-fail-dedupe: state file corrupt; treated as empty', file=sys.stderr)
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


def main(argv):
    if len(argv) != 2:
        print('usage: check-fail-dedupe.py STATE_FILE', file=sys.stderr)
        return 2
    path = argv[1]
    state = load(path)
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
        p = parse(line)
        if p is None:
            continue
        name, status, rest = p
        cur = '%s %s' % (status, rest)
        if state.get(name) == cur:
            continue
        if name not in state and len(state) >= MAXNAMES:
            continue
        state[name] = cur
        save(path, state)
        if status == 'fail':
            sys.stdout.write(line[:200] + '\n')
            sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
