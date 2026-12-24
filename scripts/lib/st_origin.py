#!/usr/bin/env python3
"""st_origin — keep only the transcripts THIS host wrote, by Syncthing's own record (Flow row fa1cd859).

~/.claude syncs between the fleet hosts, so every host's ~/.claude/projects also holds every other host's transcripts.
transcripts-push.sh sends a host's transcripts to the share; without this filter each host also sent the copies it had
merely RECEIVED, and the share held every transcript once per host (measured 12-18: 1.04 GB a day of copies).

The rule is the one stignore-live settled (claude-config#302, origin_is_me, Sen 12-18 13:4x), so the two tools agree
on what "this host's session" means: Syncthing's global record names this device as the last modifier (modifiedBy)
AND every counter of the version vector is this device's. A transcript another device created or ever changed
(a session resumed on another host) is not this host's. Anything unknown is NOT sent: a file Syncthing has no record
of yet (404: not scanned; the next pass asks again), a lookup that fails, an answer without a version vector.

  st_origin.py [--last-writer] --src <dir> --summary <file>   < records > kept-records

--last-writer (transcript-archive.sh only) keeps a file whose last modifier is this device, whatever other counters
its version vector holds (a session once resumed elsewhere). transcripts-push keeps the strict rule below.

Records are NUL-ended `<size> <path below src>` (find -printf '%s %P\\0'); the kept ones are written unchanged. The
summary file gets one line: `mode=<m> kept=K foreign=F unknown=U failed=X[ why=<word>]`, where mode is
  syncthing   <src> lies in a Syncthing folder: the rule above decided each file
  nosync      no Syncthing config.xml on this host (looked for in ${XDG_STATE_HOME:-~/.local/state}/syncthing,
              ${XDG_CONFIG_HOME:-~/.config}/syncthing and the two default places): nothing can have been
              received, every file is kept
  nofolder    <src> lies in no Syncthing folder of this host: nothing can have been received, every file is kept
  error       the API could not be used at all (why=...): NOTHING is kept (unknown = not sent). This includes:
              the status call failing; EVERY file lookup failing operationally (why=lookups); the whole origin
              phase running past its deadline (why=deadline; TRANSCRIPTS_ORIGIN_DEADLINE, unix seconds, or
              TRANSCRIPTS_ORIGIN_BUDGET_S from now, default 300 s). The deadline is one interval timer over each
              whole request, status included (connect, headers and every read of the body: a body that trickles in
              cannot outlast it). A request that runs out drops the files kept before it. Every call in a
              Syncthing folder makes the status request first, so a call with no records past the deadline is
              mode=error too (the caller's three calls share one deadline)
unknown counts files Syncthing answered for but cannot place: not scanned yet (404), an answer without a usable
version vector, or an answer of the wrong shape. The shape is Syncthing's own serialization (protocol.ShortID and
Vector.String): modifiedBy is a 7-character base32 short id ([A-Z2-7]{7}), and each version entry is
<short id>:<decimal counter>; a missing or empty modifiedBy, or any other entry, is unknown, never ownership. failed counts lookups that failed operationally (another HTTP
status, a timeout, unreadable JSON): those files are not sent either, and the caller turns failed > 0 into a warn.
Exit 0 always when the summary was written (the caller reads the mode); 64 usage; 1 the summary could not be written.

The Syncthing API key is read from config.xml into a variable, sent only in a header, and never printed. Requests go
only to a loopback address, never through a proxy, and a redirect is refused (the header is never forwarded).

  st_origin.py --scan --src <dir> [--] <path below dir>...

--scan (transcript-archive.sh, after a move; Flow row 637922f6) asks this host's Syncthing to rescan those paths now
(POST /rest/db/scan?folder=<id>&sub=<path>...), so a removal reaches the other hosts at once instead of at their next
rescan. One line out: scan=asked | nosync | nofolder (exit 0) or scan=error why=<word> (exit 1); 64 usage.

Seams (tests): TRANSCRIPTS_ST_CONFIG (the config.xml), TRANSCRIPTS_ST_API (base URL, loopback only),
TRANSCRIPTS_ORIGIN_BUDGET_S / TRANSCRIPTS_ORIGIN_DEADLINE (the phase deadline), TRANSCRIPTS_SCAN_BUDGET_S (--scan, 30)."""
import ipaddress, json, os, re, signal, sys, time, urllib.error, urllib.parse, urllib.request
import xml.etree.ElementTree as ET

E = os.environ.get
HOME = os.path.expanduser("~")
SHORT_ID = re.compile(r"[A-Z2-7]{7}")                 # protocol.ShortID.String(): 7 base32 characters
VERSION = re.compile(r"[A-Z2-7]{7}:[0-9]+")           # protocol.Vector.String() entry: <short id>:<uint64 counter>


def origin_is_me(d, me):
    """claude-config#302 stignore-live, verbatim: last modifier is me and every version counter is mine."""
    g = d.get("global") or {}
    ver = g.get("version") or []
    return g.get("modifiedBy", "") == me and bool(ver) and all(str(v).split(":", 1)[0] == me for v in ver)


def last_writer_is_me(d, me):
    """--last-writer (transcript-archive.sh): the last modifier is me, whatever other counters the vector holds. A
    session once resumed on another host keeps that host's counter for ever; for MOVING a finished file what matters
    is that nobody wrote it after this host (any later write anywhere would name that device as modifiedBy)."""
    g = d.get("global") or {}
    return g.get("modifiedBy", "") == me and bool(g.get("version") or [])


def well_formed(d):
    """The answer has Syncthing's own shape: global is an object whose modifiedBy is a short id and whose version is
    a non-empty list of "<short id>:<decimal counter>" strings. Anything else is unknown, never a crash."""
    if not isinstance(d, dict):
        return False
    g = d.get("global")
    if not isinstance(g, dict):
        return False
    mod = g.get("modifiedBy")
    if not isinstance(mod, str) or not SHORT_ID.fullmatch(mod):
        return False
    ver = g.get("version")
    return isinstance(ver, list) and bool(ver) and all(isinstance(v, str) and VERSION.fullmatch(v) for v in ver)


class Unusable(Exception):
    pass


class Deadline(BaseException):
    """Raised by the interval timer. A BaseException, so no `except Exception` on the way out can count it as an
    ordinary failed lookup."""


def _ring(*_):
    raise Deadline()


def bounded(deadline, call, cap=15.0):
    """call(timeout) with the WHOLE call bounded by the phase deadline (connect, headers and every body read), and
    its socket timeout capped at min(cap, time left). Past the deadline before or during: Deadline."""
    left = deadline - time.time()
    if left <= 0:
        raise Deadline()
    old = signal.signal(signal.SIGALRM, _ring)
    signal.setitimer(signal.ITIMER_REAL, left)
    try:
        return call(min(cap, left))
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, old)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


class Api:
    def __init__(self, root):
        g = root.find("gui")
        if g is None:
            raise Unusable("noguiconfig")
        self._key = g.findtext("apikey") or ""
        if not self._key:
            raise Unusable("noapikey")
        tls = g.get("tls", "false") == "true"
        addr = (g.findtext("address") or "").replace("0.0.0.0", "127.0.0.1")
        self.base = E("TRANSCRIPTS_ST_API") or (("https://" if tls else "http://") + addr)
        host = urllib.parse.urlsplit(self.base).hostname or ""
        try:
            loop = host == "localhost" or ipaddress.ip_address(host).is_loopback
        except ValueError:
            loop = False
        if not loop:
            raise Unusable("notloopback")
        handlers = [urllib.request.ProxyHandler({}), _NoRedirect()]
        if self.base.startswith("https://"):
            import ssl
            handlers.append(urllib.request.HTTPSHandler(context=ssl._create_unverified_context()))  # self-signed, loopback
        self.opener = urllib.request.build_opener(*handlers)

    def get(self, path, timeout=15, **q):
        url = self.base + path + ("?" + urllib.parse.urlencode(q) if q else "")
        req = urllib.request.Request(url, headers={"X-API-Key": self._key})
        with self.opener.open(req, timeout=timeout) as r:
            return json.loads(r.read().decode() or "{}")

    def post(self, path, pairs, timeout=15):
        """POST with the query as ordered (name, value) pairs (a name may repeat); the body is read and dropped."""
        url = self.base + path + ("?" + urllib.parse.urlencode(pairs) if pairs else "")
        req = urllib.request.Request(url, data=b"", method="POST", headers={"X-API-Key": self._key})
        with self.opener.open(req, timeout=timeout) as r:
            r.read()


def folder_of(root, src):
    """(folder id, rel prefix) of the Syncthing folder holding src, or None."""
    best = None
    for f in root.findall("folder"):
        p = f.get("path")
        if not p:
            continue
        p = os.path.realpath(os.path.expanduser(p))
        if src == p or src.startswith(p.rstrip("/") + "/"):
            if best is None or len(p) > len(best[2]):
                best = (f.get("id"), os.path.relpath(src, p), p)
    if best is None:
        return None
    pre = "" if best[1] == "." else best[1].rstrip("/") + "/"
    return best[0], pre


def find_cfg():
    """The config.xml this host's Syncthing reads, or None (TRANSCRIPTS_ST_CONFIG in tests)."""
    if E("TRANSCRIPTS_ST_CONFIG"):
        cfgs = [E("TRANSCRIPTS_ST_CONFIG")]
    else:   # Syncthing's own order: XDG state, XDG config, then the defaults (same paths when XDG is unset)
        cfgs = [(E("XDG_STATE_HOME") or HOME + "/.local/state") + "/syncthing/config.xml",
                (E("XDG_CONFIG_HOME") or HOME + "/.config") + "/syncthing/config.xml",
                HOME + "/.local/state/syncthing/config.xml", HOME + "/.config/syncthing/config.xml"]
    return next((c for c in cfgs if os.path.isfile(c)), None)


def scan_main(argv):
    """--scan --src <dir> [--] <path below dir>...: ask this host's Syncthing to rescan those paths now (one POST
    /rest/db/scan, one sub per path). Prints one line: scan=asked | nosync | nofolder (exit 0) or
    scan=error why=<word> (exit 1); 64 usage. A path that is empty, absolute or holds a `..` part is never sent."""
    src, rels, it = None, [], iter(argv)
    for a in it:
        if a == "--src":
            src = next(it, None)
        elif a == "--":
            rels.extend(it)
        elif a.startswith("-"):
            src = None
            break
        else:
            rels.append(a)
    bad = [r for r in rels if not r or r.startswith("/") or ".." in r.split("/")]
    if not src or not rels or bad:
        print("usage: st_origin.py --scan --src <dir> [--] <path below dir>...", file=sys.stderr)
        return 64
    src = os.path.realpath(src)
    try:
        deadline = time.time() + float(E("TRANSCRIPTS_SCAN_BUDGET_S") or 30)
    except ValueError:
        deadline = time.time() + 30.0
    cfg = find_cfg()
    try:
        if cfg is None:
            print("scan=nosync")
            return 0
        try:
            root = ET.parse(cfg).getroot()
        except (ET.ParseError, OSError):
            raise Unusable("configunreadable")
        fo = folder_of(root, src)
        if fo is None:
            print("scan=nofolder")
            return 0
        fid, pre = fo
        api = Api(root)
        pairs = [("folder", fid)] + [("sub", pre + r) for r in rels]
        try:
            bounded(deadline, lambda t: api.post("/rest/db/scan", pairs, timeout=t))
        except Deadline:
            raise Unusable("deadline")
        except urllib.error.HTTPError as e:
            raise Unusable(f"http{e.code}")
        except Exception as e:
            raise Unusable(type(e).__name__)
    except Unusable as e:
        print(f"scan=error why={e}")
        return 1
    print("scan=asked")
    return 0


def main(argv):
    if argv[:1] == ["--scan"]:
        return scan_main(argv[1:])
    src = summ = None
    last_writer = False
    it = iter(argv)
    for a in it:
        if a == "--last-writer":
            last_writer = True
        elif a == "--src":
            src = next(it, None)
        elif a == "--summary":
            summ = next(it, None)
        else:
            src = None
            break
    if not src or not summ:
        print("usage: st_origin.py [--last-writer] --src <dir> --summary <file> < records", file=sys.stderr)
        return 64
    src = os.path.realpath(src)
    recs = [r for r in sys.stdin.buffer.read().split(b"\0") if r]
    kept, foreign, unknown, failed, mode, why = [], 0, 0, 0, "syncthing", ""
    # One deadline for the whole origin phase: the caller passes TRANSCRIPTS_ORIGIN_DEADLINE (unix seconds) so its
    # three calls share it; alone, TRANSCRIPTS_ORIGIN_BUDGET_S (default 300) from now.
    try:
        deadline = float(E("TRANSCRIPTS_ORIGIN_DEADLINE") or (time.time() + float(E("TRANSCRIPTS_ORIGIN_BUDGET_S") or 300)))
    except ValueError:
        deadline = time.time() + 300.0

    cfg = find_cfg()
    try:
        if cfg is None:
            mode, kept = "nosync", recs
        else:
            try:
                root = ET.parse(cfg).getroot()
            except (ET.ParseError, OSError):
                raise Unusable("configunreadable")
            fo = folder_of(root, src)
            if fo is None:
                mode, kept = "nofolder", recs
            else:
                fid, pre = fo
                api = Api(root)
                try:
                    me = str(bounded(deadline, lambda t: api.get("/rest/system/status", timeout=t)).get("myID", ""))[:7]
                except Deadline:
                    raise Unusable("deadline")
                except Exception as e:
                    raise Unusable("status:" + type(e).__name__)
                if not SHORT_ID.fullmatch(me):
                    raise Unusable("nomyid")
                asked = 0
                for r in recs:
                    try:
                        rel = r.split(b" ", 1)[1].decode("utf-8", "surrogateescape")
                    except IndexError:
                        unknown += 1
                        continue
                    asked += 1
                    try:
                        d = bounded(deadline, lambda t: api.get("/rest/db/file", timeout=t, folder=fid, file=pre + rel))
                    except Deadline:       # the phase is over: what was kept so far is dropped with the rest
                        raise Unusable("deadline")
                    except urllib.error.HTTPError as e:
                        if e.code == 404:  # not scanned yet: unknown, asked again next pass
                            unknown += 1
                        else:              # 403, 5xx: the check itself is failing
                            failed += 1
                        continue
                    except Exception:      # timeout, refused, unreadable JSON: the check itself is failing
                        failed += 1
                        continue
                    if not well_formed(d):
                        unknown += 1
                    elif (last_writer_is_me(d, me) if last_writer else origin_is_me(d, me)):
                        kept.append(r)
                    else:
                        foreign += 1
                if asked and failed == asked:
                    raise Unusable("lookups")
    except Unusable as e:
        mode, why, kept, unknown, foreign, failed = "error", str(e), [], len(recs), 0, 0
    line = f"mode={mode} kept={len(kept)} foreign={foreign} unknown={unknown} failed={failed}" + \
        (f" why={why}" if why else "")
    try:
        with open(summ, "w") as fh:
            fh.write(line + "\n")
    except OSError:
        return 1
    sys.stdout.buffer.write(b"".join(r + b"\0" for r in kept))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
