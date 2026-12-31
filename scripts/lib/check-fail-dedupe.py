#!/usr/bin/env python3
"""dreamteam - scripts/lib/check-fail-dedupe.py: print each NEW CHECK fail state once.

  python3 -I check-fail-dedupe.py STATE_FILE   < journal lines  >  "[check-fail] CHECK ..." lines
  python3 -I check-fail-dedupe.py --host-id     print the host id this host puts in temp file names

Input is `journalctl --user -o short-iso-precise` text:
  2026-12-14T08:47:21.138805-08:00 serialhub bash[187810]: CHECK lane-liveness-serialhub ok · 2 of 2 ... · ...
A line counts only with a parseable leading ISO timestamp (no timestamp, or one more than a day ahead of this host's
clock: ignored, nothing printed, one stderr line for the future kind) and the message
`CHECK <name> <ok|warn|fail> · <rest>` (the shape scripts/lib/check-line.sh publishes; name = [a-z0-9][a-z0-9-]{0,63},
a host suffix is part of it). Anything else (other text, unknown status, empty line, a line over 4096 bytes, a control
character) is ignored.
State file: JSON {name: [timestamp_in_microseconds, digest, "<status> · <rest>" cut to 300 chars]}: the LAST state per
name. The digest is the first 32 hex chars of SHA-256 over the FULL status+detail, and is the identity (two fails that
differ only after char 300 differ); the cut text is for display and eviction only. A line whose timestamp is OLDER than
the recorded one, or EQUAL with the same digest, is ignored: a replay of the journal (a follower restart re-reads the
last 200 lines) can never overwrite a newer state while the state lock is held. An equal timestamp with a different
digest is applied. UNLOCKED saves (made when the lock call fails, e.g. no flock on the file system) are atomic (a
rename) but last-writer-wins: two writers that both run without the lock, or one with it and one without, can lose a
concurrent update or step a recorded timestamp back.
Otherwise: fail -> printed unless the record is the identical fail; ok/warn -> record updated, nothing printed.
Delivery before commit: the line (with its "[check-fail] " prefix, flushed) is written BEFORE the state is saved; if
the write fails (closed pipe) the process exits 1 without saving. A TERM or HUP between the lock and the save waits for
the save, then ends the process by that signal (watch-once TERMs the follower right after its first line); only a hard
kill (KILL) between print and save can re-announce that one fail. Its temp file (<state>.tmp.<host id>.<pid>; host_id()
says what must be unique per host) is swept by a later start on the same host once it is 10 min old and its pid is gone
(sweep_tmp, under the state lock, skipped when the lock is busy); another host's file, and the old host-less
<state>.tmp.<pid> form, are never removed (the latter counted). A TERM and a HUP during the window: the FIRST RECORDED
one decides (_on_signal says when that can differ from the first delivered). While the state cannot be WRITTEN, a fail is still printed once per process lifetime per
name+digest (an in-memory SET of digests per name, and the latest unsaved state per name overriding the loaded record, cleared by an ok/warn; consulted only then, so with a working state
the decision is always from the freshly loaded record, never from this process's history), with one stderr line per failure kind, so an unwritable state dir does not re-announce
every check. Load, decide, print and save run under an flock on STATE_FILE.lock when it can be taken; when the lock call
fails they run without it (atomic but last-writer-wins, above). At most MAXNAMES names are kept: a
new name evicts the oldest non-fail record (else the oldest record), a new fail is never refused. Unreadable / corrupt /
wrong-shape (including the older two-element shape) state is treated as empty, one stderr line.

INVARIANT (Sen 2026-12-14 10:40): when in doubt, PRINT. A fail line yields one print per new observed state in the
stream. The only silent case is an identical repeat of a state this process itself observed and printed, or one the
state file records (loaded fine, so recorded successfully by some run). An unwritable dir, an unreadable or corrupt
state file, or a lock file that cannot be opened never silences a fail: each is treated as "no record" (and the
process's own memory of what it printed and saw takes over), so the fail prints.

Environment, set by check-fail-follow.sh for a host read over ssh: CHECK_FAIL_HOST puts " (on <host>)" at the end of each
printed line; CHECK_FAIL_READ_MARKS is two file names with a ":" between, removed at the first line that starts as a journal
line does (the host is read; a login banner is not a reading); without such a line in CHECK_FAIL_FIRST_LINE s: exit 3.

KNOWN GAPS (documented, not fixed; this is a watch, not a ledger):
 (a) A clock stepped BACKWARDS makes later journal lines look older than the record: they are ignored until the clock
     passes the record's time.
 (b) There is no durable pending-delivery position. If this process dies after reading a fail but before the print+save,
     and more than 200 further journal entries arrive before the follower restarts, the restart cannot replay it. A
     fail that is still failing is announced at its next CHECK line (its record is absent or older, so it prints); a
     fail that cleared in the meantime is never announced.
 (c) At the 2000-name cap an eviction can forget an announced fail; a restart inside the replay window can then
     re-announce it, and a round-robin of more than 2000 simultaneously failing names would re-announce every pass (far
     above this fleet's size).
A state lock that cannot be taken (ENOLCK, EOPNOTSUPP) is one stderr line and the run goes on without it. A state file that
is saved fine but cannot be read back (an odd umask) is replaced, for decisions, by this process's own last state.
Test seams (only with CHECK_FAIL_TEST_MODE=1): CHECK_FAIL_FAULT_AFTER_PRINT=1 exits between print and save;
CHECK_FAIL_HOLD_AFTER_PRINT=<file> waits there until <file> exists (30 s at most: a signal lands between print and
save); CHECK_FAIL_HOLD_IN_SAVE=<file> waits the same way inside save(), the temp file written and not yet renamed;
CHECK_FAIL_HOLD_BEFORE_DIE=<file> waits after the save, before a pending signal ends the process; each hold
writes <file>.entered first;
CHECK_FAIL_FAULT_LOCK=1 makes the lock call fail.
"""
import datetime, errno, fcntl, hashlib, hmac, json, os, re, signal, socket, sys, tempfile, time

MAXLINE = 4096
MAXNAMES = 2000
MAXCUR = 300          # displayed/stored detail; 2000 * (64 + 300 + 32 + overhead) is under 1 MB, far below the 4 MiB read bound
READMAX = 4 * 1024 * 1024
FUTURE = 86400        # a line more than a day ahead of the host clock is not believed
NAME = re.compile(r'^[a-z0-9][a-z0-9-]{0,63}$')
CTRL = re.compile(r'[\x00-\x1f\x7f]')
JLINE = re.compile(r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:[+-]\d\d:?\d\d|Z)) \S{1,64} \S{1,128}: (CHECK .*)$')
ON = ' (on %s)' % os.environ['CHECK_FAIL_HOST'] if os.environ.get('CHECK_FAIL_HOST') else ''
_warned = set()
_seen = {}            # name -> set of fail digests this process has printed; consulted ONLY while the state cannot be written
_eff = {}             # name -> [ts, digest, text]: the latest state this process saw whose save FAILED; it overrides the
                      # loaded record (a stale persisted fail must not hide a fail after an observed ok) and is merged into the
                      # next save that works, so the file converges when permissions return
_last = {}            # the state this process last decided on; the base when the file cannot be read (saved fine but unreadable)
_nolock = False       # True once the state lock could not be taken: carry on without it
_unwritable = False   # True from a failed save (or lock open) until a save succeeds


def warn_once(msg):
    if msg not in _warned:
        _warned.add(msg)
        print(msg, file=sys.stderr)


def load(path):
    try:
        with open(path, 'rb') as f:
            raw = f.read(READMAX + 1)
    except FileNotFoundError:
        return {}
    except OSError as e:
        warn_once('check-fail-dedupe: state unreadable (%s); using this process\'s own memory of it' % e.__class__.__name__)
        return None
    try:
        if len(raw) > READMAX:
            raise ValueError('too big')
        d = json.loads(raw.decode('utf-8'))
        if not isinstance(d, dict) or not all(
                isinstance(k, str) and isinstance(v, list) and len(v) == 3 and isinstance(v[0], int)
                and not isinstance(v[0], bool) and isinstance(v[1], str) and isinstance(v[2], str)
                for k, v in d.items()):
            raise ValueError('shape')
        return d
    except Exception:
        warn_once('check-fail-dedupe: state file corrupt; using this process\'s own memory of it')
        return None


_busy = False         # True from the lock to the save: a TERM/HUP then waits for the save (friction row 2026-12-18 21:16)
_deferred = None      # the signal that arrived while _busy


_SIGS = {signal.SIGTERM, signal.SIGHUP}


def _die(signum):
    """End by the signal itself (the caller sees 128+n), its default action restored first. TERM and HUP are blocked
    for the whole transition, so no second signal can run a handler in it. Only `signum` is unblocked, last: this is
    the one place a mask is not restored, because the pending own signal (now at SIG_DFL) must be delivered to end
    the process. os._exit is the fallback if it somehow is not."""
    signal.pthread_sigmask(signal.SIG_BLOCK, _SIGS)
    signal.signal(signum, signal.SIG_DFL)
    os.kill(os.getpid(), signum)                     # pending while blocked
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signum})
    os._exit(128 + signum)


def _on_signal(signum, frame):
    """While _busy, record the FIRST RECORDED signal (TERM then HUP ends by TERM) and return; else end by this one.
    TERM and HUP are blocked while the record is made, so a second signal cannot run its handler between the test
    and the assignment. Limit (CPython runs Python-level handlers between bytecodes): a second signal that lands in
    the first instructions of this handler, before the mask call returns, can still run its handler first and be the
    one recorded. So the contract is "first recorded", which is the first delivered in every case but that one."""
    global _deferred
    old = signal.pthread_sigmask(signal.SIG_BLOCK, _SIGS)
    try:
        if _busy:
            if _deferred is None:
                _deferred = signum
            return
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, old)
    _die(signum)


_HOST_ID_KEY = b'dreamteam check-fail-dedupe temp-file host id v1'   # app-specific: machine-id(5) asks for this


def host_id():
    """This host's id in temp file names: the first 16 hex chars of HMAC-SHA256, keyed by an app-specific constant,
    over /etc/machine-id, else over the FULL host name (never cut at the first dot). An app-specific keyed hash, so the
    name does not publish a value that matches other software's machine-id hashes, and no sanitizing step can fold two
    values together. It is 64 bits: two hosts can collide, with negligible odds; the requirement below still holds.
    Test seams (CHECK_FAIL_TEST_MODE=1): CHECK_FAIL_MACHINE_ID_FILE, CHECK_FAIL_HOSTNAME."""
    test = os.environ.get('CHECK_FAIL_TEST_MODE') == '1'
    mid_file = (test and os.environ.get('CHECK_FAIL_MACHINE_ID_FILE')) or '/etc/machine-id'
    try:
        with open(mid_file, 'rb') as f:
            mid = f.read(256).strip()
    except OSError:
        mid = b''
    if mid:
        src = b'machine-id\0' + mid
    else:
        src = b'hostname\0' + ((test and os.environ.get('CHECK_FAIL_HOSTNAME')) or socket.gethostname()).encode('utf-8', 'surrogateescape')
    return hmac.new(_HOST_ID_KEY, src, hashlib.sha256).hexdigest()[:16]


HOST = host_id()      # in each temp file's name
SWEEP_MIN_AGE = 600   # seconds: a save takes milliseconds, so a temp file this old has no writer left on THIS host


# ASSUMPTION (unique host): every host that writes into one state dir (a shared or NFS dir) has its own /etc/machine-id,
#   or, when none has one, its own full host name. A cloned image that kept its machine-id breaks the "this host" test.
# ASSUMPTION (one pid namespace): every writer of the state dir on one host shares one pid namespace; a writer in
#   another namespace (a container) has pids that mean nothing to the probe here (the age floor and the lock still apply).


def sweep_tmp(path):
    """Remove temp files a killed save left on THIS host: STATE_FILE.tmp.<this host's id>.<pid>, when the pid does not
    exist here AND the file is older than SWEEP_MIN_AGE (CHECK_FAIL_SWEEP_MIN_AGE in test mode). Never touched: another
    host's file (its pid means nothing here), a file younger than the floor, one whose pid answers (alive, or reused),
    any other name, and the old host-less form STATE_FILE.tmp.<pid>: its writer may be live on another host sharing
    the dir (a suspended host, stalled I/O: age is no proof of death), so those are only counted, in one stderr line,
    together with leftover unlocked-save files STATE_FILE.nolock.* (a hard kill mid-save in unlocked mode), also never
    removed here. By hand, once no deduper runs on any host sharing the dir:
        find DIR -maxdepth 1 -regextype posix-extended -regex '.*/STATE_FILE\\.tmp\\.[0-9]+' -delete
        rm -f DIR/STATE_FILE.nolock.*
    (the old-format pattern is the exact shape: a <host id> may start with a digit, so never STATE_FILE.tmp.[0-9]*)."""
    d = os.path.dirname(os.path.abspath(path))
    pat = re.compile(re.escape(os.path.basename(path)) + r'\.tmp\.' + re.escape(HOST) + r'\.([0-9]+)$')
    legacy = re.compile(re.escape(os.path.basename(path)) + r'\.tmp\.[0-9]+$')
    nolock = re.compile(re.escape(os.path.basename(path)) + r'\.nolock\.')
    floor = SWEEP_MIN_AGE
    if os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and os.environ.get('CHECK_FAIL_SWEEP_MIN_AGE'):
        floor = float(os.environ['CHECK_FAIL_SWEEP_MIN_AGE'])
    try:
        names = os.listdir(d)
    except OSError:
        return
    now = time.time()
    old = sum(1 for n in names if legacy.match(n))
    nl = sum(1 for n in names if nolock.match(n))
    if old or nl:
        b = os.path.basename(path)
        print('check-fail-dedupe: %d old-format temp file%s (%s.tmp.<pid>, no host in the name) and %d unlocked-save temp '
              'file%s (%s.nolock.*) left in place, never removed here: remove by hand once no deduper runs on any host '
              'sharing %s (see sweep_tmp)' % (old, '' if old == 1 else 's', b, nl, '' if nl == 1 else 's', b, d),
              file=sys.stderr)
    for n in names:
        m = pat.match(n)
        if not m or int(m.group(1)) == os.getpid():
            continue
        f = os.path.join(d, n)
        try:
            if now - os.lstat(f).st_mtime < floor:
                continue
        except OSError:
            continue
        try:
            os.kill(int(m.group(1)), 0)
            continue
        except ProcessLookupError:
            pass
        except (OSError, OverflowError):
            continue
        try:
            os.unlink(f)
        except OSError:
            pass


def _hold(var):
    """Test seam (CHECK_FAIL_TEST_MODE=1 only): write <file>.entered (the ack a test waits for), then wait until the
    file named by $var exists, 30 s at most."""
    f = os.environ.get(var) if os.environ.get('CHECK_FAIL_TEST_MODE') == '1' else None
    if not f:
        return
    open(f + '.entered', 'w').close()
    end = time.monotonic() + 30
    while not os.path.exists(f) and time.monotonic() < end:
        time.sleep(0.02)


def save(path, state, locked=True):
    """Write the state through a temp file beside it, then rename. A LOCKED save uses <state>.tmp.<host id>.<pid>,
    the name sweep_tmp may remove once its writer is gone (the sweep holds the same lock, so never mid-save). An
    UNLOCKED save (the lock call failed) cannot be fenced off from a sweep by the lock, so it uses
    <state>.nolock.<host id>.<pid>.<random>, made by tempfile.mkstemp: O_CREAT|O_EXCL, so it never opens a file that
    is already there and never follows a symlink planted at that name, mode 0600 (so the state file is 0600 after an
    unlocked save). No sweep ever matches it; only this call removes it (renamed, or unlinked on an error, and only
    once mkstemp has created it). A hard kill mid-save leaves that one file behind, counted by sweep_tmp."""
    global _unwritable
    tmp = None
    try:
        if locked:
            tmp = '%s.tmp.%s.%d' % (path, HOST, os.getpid())
            f = open(tmp, 'w', encoding='utf-8')
        else:
            fd, tmp = tempfile.mkstemp(prefix='%s.nolock.%s.%d.' % (os.path.basename(path), HOST, os.getpid()),
                                       dir=os.path.dirname(os.path.abspath(path)))
            f = os.fdopen(fd, 'w', encoding='utf-8')
        with f:
            json.dump(state, f)
        _hold('CHECK_FAIL_HOLD_IN_SAVE')        # test seam: the temp file is written, not yet renamed
        os.replace(tmp, path)
        _unwritable = False
        return True
    except OSError as e:
        _unwritable = True
        warn_once('check-fail-dedupe: cannot write state (%s); fails are announced once per process' % e.__class__.__name__)
        if tmp is not None:                     # only a file this call named (locked) or created (mkstemp)
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False


def micros(ts):
    if re.search(r'[+-]\d{4}$', ts):          # older systemd prints -0800, newer -08:00: same instant
        ts = ts[:-2] + ':' + ts[-2:]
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
    if t > (time.time() + FUTURE) * 1_000_000:
        warn_once('check-fail-dedupe: a journal line dated more than a day ahead of this clock was ignored')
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
    pool = [k for k, v in state.items() if not v[2].startswith('fail ')] or list(state)
    del state[min(pool, key=lambda k: state[k][0])]


def handle(path, lockf, line):
    p = parse(line)
    if p is None:
        return
    t, name, status, rest = p
    full = '%s %s' % (status, rest)
    dig = hashlib.sha256(full.encode('utf-8', 'replace')).hexdigest()[:32]
    cur = full[:MAXCUR]
    global _last, _nolock, _busy
    locked = False
    if not _nolock:
        try:
            if os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and os.environ.get('CHECK_FAIL_FAULT_LOCK') == '1':
                raise OSError(errno.ENOLCK, 'test fault')    # test seam: the lock call fails
            fcntl.flock(lockf, fcntl.LOCK_EX)
            locked = True
        except OSError as e:           # ENOLCK, EOPNOTSUPP ...: print anyway, with this process's memory only
            _nolock = True
            warn_once('check-fail-dedupe: cannot lock the state (%s); running without the lock' % e.__class__.__name__)
    _busy = True
    try:
        state = load(path)
        if state is None:
            state = {k: list(v) for k, v in _last.items()}
        for k, v in _eff.items():
            if k not in state or state[k][0] <= v[0]:
                state[k] = v
        rec = state.get(name)
        if rec is not None and (t < rec[0] or (t == rec[0] and dig == rec[1])):
            return                                  # a replay or a duplicate: never overwrites a newer state
        announce = status == 'fail' and (rec is None or rec[1] != dig) and not (_unwritable and dig in _seen.get(name, ()))
        if status != 'fail':
            _seen.pop(name, None)
        if rec is None and len(state) >= MAXNAMES:
            evict_for(state)
        state[name] = [t, dig, cur]
        if announce:
            try:
                sys.stdout.write('[check-fail] ' + ('CHECK %s %s %s' % (name, status, rest))[:200] + ON + '\n')
                sys.stdout.flush()
            except (OSError, ValueError, AttributeError):   # EPIPE, a closed file, or no stdout at all (fd 1 closed)
                print('check-fail-dedupe: cannot write stdout; not saved', file=sys.stderr)
                os._exit(1)
            _seen.setdefault(name, set()).add(dig)
            if os.environ.get('CHECK_FAIL_TEST_MODE') == '1' and os.environ.get('CHECK_FAIL_FAULT_AFTER_PRINT') == '1':
                os._exit(9)
            _hold('CHECK_FAIL_HOLD_AFTER_PRINT')    # test seam: a signal lands here
        _last = state
        if save(path, state, locked):
            _eff.clear()
        elif name in _eff or len(_eff) < MAXNAMES:
            _eff[name] = state[name]
    finally:
        if locked:
            fcntl.flock(lockf, fcntl.LOCK_UN)
        mask = signal.pthread_sigmask(signal.SIG_BLOCK, _SIGS)  # from the end of the save through _die: a signal
        _busy = False                                     # now waits, so a pending first signal always decides
        _hold('CHECK_FAIL_HOLD_BEFORE_DIE')     # test seam: the shutdown window
        if _deferred is not None:
            _die(_deferred)
        signal.pthread_sigmask(signal.SIG_SETMASK, mask)  # nothing pending: the caller's mask back; a held signal runs


def main(argv):
    global _unwritable
    if argv[1:] == ['--host-id']:
        print(HOST)
        return 0
    if len(argv) != 2:
        print('usage: check-fail-dedupe.py STATE_FILE', file=sys.stderr)
        return 2
    path = argv[1]
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _on_signal)
    try:
        lockf = open(path + '.lock', 'a')
    except OSError as e:
        warn_once('check-fail-dedupe: cannot write state (%s); fails are announced once per process' % e.__class__.__name__)
        _unwritable = True
        lockf = open(os.devnull, 'a')
    else:
        # the sweep runs under the state lock that every LOCKED save holds, so no locked writer can be between its temp
        # write and its rename meanwhile (a dead writer's pid reused by a new writer would otherwise be mid-save with
        # that very name); an unlocked save uses a .nolock. name the sweep never matches (save()); lock busy or
        # unavailable here: no sweep this start, the next one does it
        try:
            fcntl.flock(lockf, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            pass
        else:
            try:
                sweep_tmp(path)
            finally:
                fcntl.flock(lockf, fcntl.LOCK_UN)
    inp = sys.stdin.buffer
    marks = [m for m in os.environ.get('CHECK_FAIL_READ_MARKS', '').split(':') if m]
    if marks:                               # nothing is printed or saved before the first journal line, so nothing is cut
        signal.signal(signal.SIGALRM, lambda *_: os._exit(3))
        signal.alarm(int(os.environ.get('CHECK_FAIL_FIRST_LINE') or 30))
    while True:
        raw = inp.readline(MAXLINE + 1)
        if not raw:
            break
        if marks and re.match(rb'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d', raw):
            signal.alarm(0)
            for m in marks:
                try:
                    os.unlink(m)
                except OSError:
                    pass
            marks = []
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
