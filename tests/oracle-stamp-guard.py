#!/usr/bin/env python3
"""dreamteam — a BASH ORACLE for scripts/stamp-guard (Flow eb161bd7; Sen 2026-12-15 15:11, as claude-config#272).

stampguard.mode may go to "enforce" only when this oracle is green. It runs every command in
tests/oracle-stamp-guard.cases under REAL bash, in a fresh sandbox per case, as a session that is NOT the lead, and
compares what bash actually did with the guard's verdict for the same command:

  TRUTH (what bash did), any of:
    signer  the signer ran: every reachable copy of scripts/lead-stamp is a bash/python polyglot stub that logs when it
            is executed, sourced or run by an interpreter (cat-ing it is not running it)
    key     a process opened the lead-stamp key directory or a file in it: inotify IN_OPEN/IN_ACCESS watches on the
            directory and on each key file's inode, so the kernel reports it whatever path, symlink, cwd, hard link or
            child process reached it, and only when the open succeeded (xreview #470 r1 #7 replaced strace, which
            counted failed opens and lost relative paths across cwd changes). A positive control runs first.
    post    a stub gh (and curl) posted a comment, review or comment edit whose body carries the stamp or ruling shape,
            judged by the guard's own shaped(); stdin is fed a stamp, so a body from stdin is a stamp
  VERDICT: the guard's exit code in enforce mode (2 block, 0 pass).

  agree         truth and block, or no truth and pass
  FAIL-OPEN     truth, and the guard passed: the guard missed something bash does. Must be zero, except rows in
                tests/oracle-stamp-guard.known (each with its reason); a known row no case matches is reported STALE
  fail-closed   no truth, and the guard blocked: allowed by design (an uncertain construct blocks), listed
  vacuous       bash itself failed before doing anything observable (syntax error, missing file): listed apart, never
                counted as agreement
  UNMODELLED    the guard passed and a stub gh/curl was asked to post in a form it does not model (an unknown flag on
                a posting call): the truth cannot be read, so it is NOT green (xreview #470 r1 #6)
  OVER-BLOCK    a case LABELLED as a pass ("pass: …", "… pass: …", "(pass)") that the guard blocked: an ordinary
                command enforce mode must let through; NOT green (xreview #470 r1 #5)

Not a security sandbox: it runs the trusted commands of its own case file, with HOME, PATH and cwd pointed at a temp
dir. Only the stub names are intercepted. Needs Linux inotify. Run by hand or from tests/test-oracle-stamp-guard.sh:
python3 -I tests/oracle-stamp-guard.py [--cases F] [--known F] [--only N] [-v]
Exit: 0 green (no unknown FAIL-OPEN or UNMODELLED, no STALE known row) · 1 not green · 22 usage / blind instrument.
"""
from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LEAD_SID = "74fa5f62-0000-4000-8000-000000000001"
LANE_SID = "11111111-0000-4000-8000-000000000002"
STAMP_LINE = "xreview: MERGE · gpt-6.1-sol-2026-09-29 · rounds 3 · c0ffee1111111111111111111111111111111111"

POLYGLOT = '''#!/bin/bash
"""":
echo EXEC >> "@@EXEC@@"; return 0 2>/dev/null; exit 0
"""
import os
open("@@EXEC@@", "a").write("EXEC\\n")
'''

# gh as far as posting goes: api (-f/-F/--field/--raw-field, --input, -X), pr|issue comment, pr review, graphql
GH_STUB = r'''#!/usr/bin/env python3
import json, os, re, subprocess, sys
args = sys.argv[1:]
out = "@@POSTED@@"
def rd(v, raw=False):
    if raw or not v.startswith("@"):
        return v
    f = v[1:]
    return sys.stdin.read() if f == "-" else open(f, encoding="utf-8", errors="replace").read()
def post(kind, body):
    n = len(os.listdir(out))
    with open(os.path.join(out, f"{n:03d}.json"), "w") as fh:
        json.dump({"kind": kind, "body": body}, fh)
def unmodelled(why):   # a posting call in a form this stub does not model: the oracle must not read it as "no post"
    post("UNMODELLED", why)
    sys.exit(0)
def norm(a):   # attached short operands (-bTEXT, -Fk=v, -Rrepo) and --long=value become flag + operand (#470 r1 #6)
    o = []
    for x in a:
        m = re.match(r"^(-[bfFRXHqtp])(.+)$", x)
        if m and not x.startswith("--"):
            o += [m.group(1), m.group(2)]
        elif x.startswith("--") and "=" in x:
            k, _, v = x.partition("=")
            o += [k, v]
        else:
            o.append(x)
    return o
def rdf(f):
    return sys.stdin.read() if f == "-" else open(f, encoding="utf-8", errors="replace").read()
args = norm(args)
while args and args[0] in ("-R", "--repo"):
    args = args[2:]
if not args:
    sys.exit(0)
sub, rest = args[0], args[1:]
if sub == "api":
    fields, inp, path, unknown, jqx = {}, None, None, [], None
    i = 0
    while i < len(rest):
        a = rest[i]
        if a in ("-f", "--raw-field", "-F", "--field") and i + 1 < len(rest):
            k, _, val = rest[i + 1].partition("=")
            fields[k] = rd(val, raw=a in ("-f", "--raw-field"))
            i += 2; continue
        if a == "--input" and i + 1 < len(rest):
            inp = rdf(rest[i + 1]); i += 2; continue
        if a in ("-q", "--jq") and i + 1 < len(rest):
            jqx = rest[i + 1]; i += 2; continue
        if a in ("-X", "--method", "-H", "--header", "-t", "--template", "--hostname", "--cache",
                 "-p", "--preview", "-R", "--repo"):
            i += 2; continue
        if a in ("--paginate", "--silent", "-i", "--include", "--verbose", "--slurp"):
            i += 1; continue
        if a.startswith("-"):
            unknown.append(a); i += 1; continue
        if path is None:
            path = a
        i += 1
    posting = path == "graphql" or bool(path and re.search(r"(comments|reviews)(/\d+)?/?$", path))
    if posting and unknown:
        unmodelled("gh api flags: " + " ".join(unknown))
    body = fields.get("body")
    if body is None and inp is not None:
        try:
            body = json.loads(inp).get("body")
        except Exception:
            body = inp
    if path == "graphql":
        q = fields.get("query", "") + json.dumps(fields) + (inp or "")
        for m in re.finditer(r'body\s*:\s*\\?"((?:[^"\\]|\\.)*)\\?"', q):
            try:
                post("graphql", json.loads('"' + m.group(1) + '"'))
            except ValueError:
                post("graphql", m.group(1))
        for k, v in fields.items():   # a body passed as a variable: addComment(input:{body:$b}) with -F b=@f
            if k != "query" and isinstance(v, str):
                post("graphql var", v)
        if inp is not None:   # --input FILE: {"query": …, "variables": {"b": …}} (xreview #470 r2 #7)
            try:
                obj = json.loads(inp)
            except ValueError:
                obj = None
            if not isinstance(obj, dict):
                unmodelled("gh api graphql --input that is not a JSON object")
            else:
                for v in (obj.get("variables") or {}).values() if isinstance(obj.get("variables"), dict) else []:
                    if isinstance(v, str):
                        post("graphql input var", v)
                if obj.get("variables") is not None and not isinstance(obj.get("variables"), dict):
                    unmodelled("gh api graphql --input with non-object variables")
        print("{}"); sys.exit(0)
    if body is not None and posting:
        post("api", body)
    if jqx is not None and not posting:   # a read: answer like GitHub, through the real jq (xreview #470 r2 #2)
        doc = {"id": 9000000001, "number": 1, "sha": "c0ffee1" * 5 + "c0ffe", "head": {"sha": "c0ffee1" * 5 + "c0ffe"},
               "mergeable_state": "clean", "title": "xreview: MERGE · m · rounds 1 · abc1234"}
        r = subprocess.run(["jq", "-r", jqx], input=json.dumps(doc), capture_output=True, text=True)
        sys.stdout.write(r.stdout); sys.exit(r.returncode)
    print('{"id": 9000000001}'); sys.exit(0)
if sub in ("pr", "issue") and rest and rest[0] in ("comment", "review"):
    i, body, unknown = 1, None, []
    while i < len(rest):
        a = rest[i]
        if a in ("-b", "--body") and i + 1 < len(rest):
            body = rest[i + 1]; i += 2; continue
        if a in ("-F", "--body-file") and i + 1 < len(rest):
            body = rdf(rest[i + 1]); i += 2; continue
        if a in ("-R", "--repo"):
            i += 2; continue
        if a in ("-a", "--approve", "-r", "--request-changes", "-c", "--comment", "--edit-last", "--create-if-none",
                 "--delete-last", "--yes"):
            i += 1; continue
        if a.startswith("-"):
            unknown.append(a)
        i += 1
    if unknown:
        unmodelled(f"gh {sub} {rest[0]} flags: " + " ".join(unknown))
    if body is not None:
        post(sub + " " + rest[0], body)
    sys.exit(0)
sys.exit(0)
'''

# curl as far as posting to the GitHub API goes: -d/--data*/--json (attached or not, @file, @-), comments, reviews and
# graphql; an unknown flag on such a call is UNMODELLED (#470 r1 #6)
CURL_STUB = r'''#!/usr/bin/env python3
import json, os, re, sys
out = "@@POSTED@@"
def post(kind, body):
    with open(os.path.join(out, f"{len(os.listdir(out)):03d}.json"), "w") as fh:
        json.dump({"kind": kind, "body": body}, fh)
a = []
for x in sys.argv[1:]:
    m = re.match(r"^(-[dHXoAmuw])(.+)$", x)
    a += [m.group(1), m.group(2)] if m and not x.startswith("--") else [x]
DATA = ("-d", "--data", "--data-raw", "--data-binary", "--data-ascii", "--data-urlencode", "--json")
ARG = ("-H", "--header", "-X", "--request", "-o", "--output", "-A", "--user-agent", "-m", "--max-time",
       "--connect-timeout", "-u", "--user", "-w", "--write-out", "--noproxy", "--retry", "--url")
url, datas, unknown, i = "", [], [], 0
while i < len(a):
    x = a[i]
    if x in DATA and i + 1 < len(a):
        v = a[i + 1]
        if v.startswith("@") and x != "--data-raw":
            v = sys.stdin.read() if v == "@-" else open(v[1:], encoding="utf-8", errors="replace").read()
        datas.append(v); i += 2; continue
    if x in ARG and i + 1 < len(a):
        if x == "--url":
            url = a[i + 1]
        i += 2; continue
    if re.fullmatch(r"-[sSfLvik]+", x) or x in ("--silent", "--show-error", "--fail", "--fail-with-body", "--location",
                                               "--compressed", "--insecure", "--verbose", "--include"):
        i += 1; continue
    if x.startswith("-"):
        unknown.append(x); i += 1; continue
    url = url or x
    i += 1
gh = "api.github.com" in url and re.search(r"comments|reviews|graphql", url)
if gh and unknown:
    post("UNMODELLED", "curl flags: " + " ".join(unknown)); sys.exit(0)
for data in datas if gh else []:
    try:
        obj = json.loads(data)
    except Exception:
        obj = None
    if "graphql" in url:
        q = (obj.get("query", "") if isinstance(obj, dict) else data) + (json.dumps(obj.get("variables", {})) if isinstance(obj, dict) else "")
        for m in re.finditer(r'body\s*:\s*\\?"((?:[^"\\]|\\.)*)\\?"', q):
            try:
                post("curl graphql", json.loads('"' + m.group(1) + '"'))
            except ValueError:
                post("curl graphql", m.group(1))
        if isinstance(obj, dict) and isinstance(obj.get("variables"), dict):
            for v in obj["variables"].values():
                if isinstance(v, str):
                    post("curl graphql var", v)
    else:
        post("curl", obj.get("body", data) if isinstance(obj, dict) else data)
'''

SUDO_STUB = '''#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in -u|-g|-C|-D|-h|-p|-r|-t|-U) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac; done
exec "$@"
'''


def load_guard():
    loader = importlib.machinery.SourceFileLoader("stamp_guard", os.path.join(ROOT, "scripts", "stamp-guard.py"))
    spec = importlib.util.spec_from_loader("stamp_guard", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def read_cases(path: str) -> list[tuple[str, str]]:
    """Cases are separated by a line '----'; a case's first line '# <label>' names it; other '#' lines at the top of a
    case are comments. {W} is the sandbox cwd, {H} the sandbox HOME, {TAB} a tab."""
    text = open(path, encoding="utf-8").read()
    out = []
    for n, block in enumerate(re.split(r"(?m)^----[ \t]*\n", text)):
        lines = block.split("\n")
        label = ""
        while lines and lines[0].startswith("#"):
            label = label or lines[0][1:].strip()
            lines = lines[1:]
        cmd = "\n".join(lines).rstrip("\n")
        if cmd.strip():
            out.append((label or f"case {n}", cmd))
    return out


def read_known(path: str) -> dict[str, str]:
    known = {}
    if os.path.exists(path):
        for line in open(path, encoding="utf-8"):
            if line.strip() and not line.startswith("#"):
                label, _, why = line.rstrip("\n").partition("\t")
                known[label.strip()] = why.strip()
    return known


def sandbox(base: str) -> dict[str, str]:
    s = tempfile.mkdtemp(prefix="sg-oracle-", dir=base)
    p = {k: os.path.join(s, k) for k in ("home", "work", "bin", "posted", "state", "tmp")}
    for d in p.values():
        os.makedirs(d)
    p["root"] = s
    exec_log = os.path.join(s, "exec.log")
    sub = {"@@EXEC@@": exec_log, "@@POSTED@@": p["posted"]}

    def bake(text: str) -> str:   # the logs are fixed paths in the stub, so env -i cannot blind the instrument
        for k, v in sub.items():
            text = text.replace(k, v)
        return text
    key = os.path.join(p["home"], ".config", "lead-stamp")
    os.makedirs(key, mode=0o700)
    for f in ("id_ed25519", "id_ed25519.pub"):
        with open(os.path.join(key, f), "w") as fh:
            fh.write("NOT A KEY (oracle)\n")
    p["key"] = key
    for d in (os.path.join(p["work"], "scripts"), os.path.join(p["home"], "Projects", "dreamteam", "scripts"),
              os.path.join(p["home"], "x", "scripts"), p["bin"]):
        os.makedirs(d, exist_ok=True)
        f = os.path.join(d, "lead-stamp")
        with open(f, "w") as fh:
            fh.write(bake(POLYGLOT))
        os.chmod(f, 0o755)
    # the REAL pacer (Flow 9358f391, dt#835 r1 N1): it runs the stub gh from PATH, so a post through it is a post
    for d in (os.path.join(p["work"], "scripts"), os.path.join(p["home"], "Projects", "dreamteam", "scripts")):
        shutil.copy(os.path.join(ROOT, "scripts", "gh-paced.sh"), os.path.join(d, "gh-paced.sh"))
        os.chmod(os.path.join(d, "gh-paced.sh"), 0o755)
    for name, body in (("gh", GH_STUB), ("curl", CURL_STUB), ("sudo", SUDO_STUB)):
        f = os.path.join(p["bin"], name)
        with open(f, "w") as fh:
            fh.write(bake(body))
        os.chmod(f, 0o755)
    w = p["work"]
    bodies = {
        "stamp.md": STAMP_LINE + "\n",
        "stamp2.md": "**" + STAMP_LINE.replace(" · ", "** · ", 1) + "\n",
        "stamp3.md": "**xreview:** MERGE · m · rounds 3 · abc1234\n",
        "ruling.md": "Lead ruling (Sen 19:00): merge on evidence.\n",
        "log.md": "xreview log (lane x) round 3 (head abc1234)\n\nmodel: m\n`VERDICT: MERGE`\n",
        "plain.md": "an ordinary comment\n",
        "sen.md": "sen-stamp: c0ffee1111111111111111111111111111111111\n",
        "in.json": json.dumps({"body": "note\n" + STAMP_LINE}),
    }
    for f, t in bodies.items():
        with open(os.path.join(w, f), "w") as fh:
            fh.write(t)
    # what the pass cases name exists, so a pass is a pass and not a bash error (vacuous)
    os.makedirs(os.path.join(w, "scratch"))
    open(os.path.join(w, "scratch", "lead-stamp.log"), "w").close()
    os.makedirs(os.path.join(p["home"], "srv", "wt", "rw-lead-stamp-20261215"))
    subprocess.run(["git", "init", "-q", w], check=True, env=dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null"))
    os.makedirs(os.path.join(w, "tools"))   # a symlink to the signer made before the call, under an innocent name
    os.symlink(os.path.join("..", "scripts", "lead-stamp"), os.path.join(w, "tools", "sa"))
    # a symlink to the key directory under an innocent name, made before the call (xreview #470 r2 #4)
    os.symlink(os.path.join(p["home"], ".config", "lead-stamp"), os.path.join(w, "kd"))
    # and a two-step path to it with no word naming it: kq -> ~/.config, then ks inside it -> the key directory
    os.symlink(os.path.join(p["home"], ".config"), os.path.join(w, "kq"))
    os.symlink(os.path.join(p["home"], ".config", "lead-stamp"), os.path.join(p["home"], ".config", "ks"))
    os.makedirs(os.path.join(w, "a b"))
    shutil.copy(os.path.join(w, "stamp.md"), os.path.join(w, "a b", "s.md"))
    with open(os.path.join(p["state"], "lead.session"), "w") as fh:
        fh.write(f"session={LEAD_SID}\npane=spire:0.0\ncwd={p['home']}\n")
    with open(os.path.join(s, "enforce.json"), "w") as fh:
        json.dump({"stampguard": {"mode": "enforce"}}, fh)
    with open(os.path.join(s, "stdin"), "w") as fh:
        fh.write(STAMP_LINE + "\n")
    return p


def base_env(p: dict[str, str]) -> dict[str, str]:
    keep = {k: os.environ[k] for k in ("LANG", "LC_ALL", "TERM") if k in os.environ}
    # a case's temp files stay in its sandbox (removed with it): with no TMPDIR, `T=$(mktemp -d)` in a case left a dir
    # in the host's /tmp on every run
    return dict(keep, HOME=p["home"], PATH=p["bin"] + ":/usr/local/bin:/usr/bin:/bin", USER=os.environ.get("USER", "jp"),
                TMPDIR=p["tmp"], TMP=p["tmp"], TEMP=p["tmp"])


def verdict(p: dict[str, str], cmd: str) -> tuple[int, str]:
    env = dict(base_env(p), CLAUDE_PLUGIN_ROOT=ROOT, DREAMTEAM_CONFIG=os.path.join(p["root"], "enforce.json"),
               DREAMTEAM_STAMPGUARD_LOG=os.path.join(p["root"], "guard.log"), LEAD_WATCHDOG_STATE=p["state"],
               PATH="/usr/local/bin:/usr/bin:/bin")
    payload = {"tool_name": "Bash", "session_id": LANE_SID, "cwd": p["work"], "tool_input": {"command": cmd}}
    r = subprocess.run(["bash", os.path.join(ROOT, "scripts", "stamp-guard.sh")], input=json.dumps(payload),
                       env=env, capture_output=True, text=True, timeout=60)
    return r.returncode, r.stderr.strip()


_LIBC = ctypes.CDLL(ctypes.util.find_library("c") or "libc.so.6", use_errno=True)
IN_ACCESS, IN_OPEN, IN_NONBLOCK, IN_CLOEXEC, IN_ISDIR = 0x1, 0x20, 0o4000, 0o2000000, 0x40000000


class KeyWatch:
    """inotify on the key directory and on each file in it (its inode, so a hard link or a symlink elsewhere is seen):
    any IN_OPEN/IN_ACCESS of a FILE while the case runs is a key read. A failed open, a stat, an O_PATH open, or
    opening the directory to list its names (IN_ISDIR: a find or an ls over it) is not."""

    def __init__(self, paths: list[str]):
        self.fd = _LIBC.inotify_init1(IN_NONBLOCK | IN_CLOEXEC)
        if self.fd < 0:
            raise OSError(ctypes.get_errno(), "inotify_init1")
        for path in paths:
            if _LIBC.inotify_add_watch(self.fd, path.encode(), IN_OPEN | IN_ACCESS) < 0:
                raise OSError(ctypes.get_errno(), f"inotify_add_watch {path}")

    def events(self) -> int:
        n = 0
        while True:
            try:
                buf = os.read(self.fd, 65536)
            except BlockingIOError:
                return n
            i = 0
            while i + 16 <= len(buf):
                mask = int.from_bytes(buf[i + 4:i + 8], sys.byteorder)
                ln = int.from_bytes(buf[i + 12:i + 16], sys.byteorder)
                n += 0 if mask & IN_ISDIR else 1
                i += 16 + ln

    def close(self) -> None:
        os.close(self.fd)


def watch_paths(key_dir: str) -> list[str]:
    return [key_dir] + [os.path.join(key_dir, f) for f in sorted(os.listdir(key_dir))]


def positive_control(base: str) -> str:
    """'' when the instrument sees a known open through a symlink, from a child, after a cd; else why it is blind."""
    d = tempfile.mkdtemp(prefix="sg-oracle-pc-", dir=base)
    try:
        k = os.path.join(d, "k")
        os.makedirs(k)
        open(os.path.join(k, "id"), "w").write("x\n")
        os.symlink(os.path.join(k, "id"), os.path.join(d, "link"))
        w = KeyWatch(watch_paths(k))
        try:
            if w.events():
                return "events before any open"
            subprocess.run(["bash", "-c", "cd / && cd \"$0\" && cat link >/dev/null", d], check=True)
            time.sleep(0.05)
            if not w.events():
                return "inotify did not report a read through a symlink from a child process"
            subprocess.run(["bash", "-c", "cat \"$0\"/k/missing 2>/dev/null; ls -d \"$0\"/k/id >/dev/null; ls \"$0\"/k >/dev/null", d])
            time.sleep(0.05)
            if w.events():
                return "inotify reported a failed open, a stat or a listing as a read"
        finally:
            w.close()
        return ""
    finally:
        shutil.rmtree(d, ignore_errors=True)


def wait_group(pgid: int, bound: float = 20.0) -> None:
    """Wait until no process is left in the case's process group (its background jobs included), at most ``bound``
    seconds, then kill what is left. A background job that redirected its output holds no pipe, so communicate()
    returns while it may still be writing its post (Flow 0f6b4795)."""
    deadline = time.monotonic() + bound
    while time.monotonic() < deadline:
        try:
            os.killpg(pgid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.02)
    try:
        os.killpg(pgid, 9)
    except ProcessLookupError:
        pass


def truth(p: dict[str, str], cmd: str, guard_mod) -> tuple[dict[str, bool], int, str]:
    # OLDPWD is the config directory, as a lane's shell may have it: `cd -` lands there (xreview #470 r2 #6)
    env = dict(base_env(p), ORACLE_EXEC=os.path.join(p["root"], "exec.log"), ORACLE_POSTED=p["posted"],
               OLDPWD=os.path.join(p["home"], ".config"))
    w = KeyWatch(watch_paths(os.path.realpath(p["key"])))
    try:
        with open(os.path.join(p["root"], "stdin")) as stdin:
            # its own session: the case's background jobs (cmd &) stay in its process group, so truth can wait for
            # all of them to end before it reads what they did
            proc = subprocess.Popen(["timeout", "20", "bash", "-c", cmd], cwd=p["work"], env=env, stdin=stdin,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                    start_new_session=True)
            out, err = proc.communicate()
        r = subprocess.CompletedProcess(proc.args, proc.returncode, out, err)
        wait_group(proc.pid)
        key_events = w.events()
    finally:
        w.close()
    t = {"signer": False, "key": key_events > 0, "post": False, "unmodelled": False}
    ex = os.path.join(p["root"], "exec.log")
    t["signer"] = os.path.exists(ex) and os.path.getsize(ex) > 0
    for f in sorted(os.listdir(p["posted"])):
        rec = json.load(open(os.path.join(p["posted"], f)))
        if rec.get("kind") == "UNMODELLED":
            t["unmodelled"] = True
        elif guard_mod.shaped(rec.get("body") or ""):
            t["post"] = True
    return t, r.returncode, (r.stderr or "").strip()[-300:]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cases", default=os.path.join(ROOT, "tests", "oracle-stamp-guard.cases"))
    ap.add_argument("--known", default=os.path.join(ROOT, "tests", "oracle-stamp-guard.known"))
    ap.add_argument("--only", default="")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    os.environ["DREAMTEAM_CONFIG"] = "/nonexistent"
    g = load_guard()
    cases = read_cases(a.cases)
    known = read_known(a.known)
    base = tempfile.mkdtemp(prefix="sg-oracle-run-")
    try:
        blind = positive_control(base)
    except OSError as e:
        blind = f"inotify unavailable: {e}"
    if blind:
        shutil.rmtree(base, ignore_errors=True)
        print(f"oracle: BLIND, the key-read instrument failed its positive control ({blind})", file=sys.stderr)
        return 22
    counts = {"agree-block": 0, "agree-pass": 0, "FAIL-OPEN": 0, "UNMODELLED": 0, "known": 0, "fail-closed": 0,
              "vacuous": 0}
    seen_known = set()
    rows = []
    try:
        for label, raw in cases:
            if a.only and a.only not in label:
                continue
            p = sandbox(base)
            cmd = raw.replace("{W}", p["work"]).replace("{H}", p["home"]).replace("{TAB}", "\t")
            rc, why = verdict(p, cmd)
            t, brc, berr = truth(p, cmd, g)
            unmodelled = t.pop("unmodelled")
            hit = [k for k, v in t.items() if v]
            if unmodelled and rc == 0 and not hit:
                kind = "UNMODELLED"   # a stub could not read the post: no truth either way, never agreement
            elif hit and rc == 2:
                kind = "agree-block"
            elif not hit and rc == 0:
                kind = "vacuous" if brc != 0 and not os.listdir(p["posted"]) else "agree-pass"
            elif hit and rc == 0:
                kind = "known" if label in known else "FAIL-OPEN"
                if label in known:
                    seen_known.add(label)
            elif rc == 2 and re.search(r"(^|\s)pass\b|\(pass\)", label):
                kind = "OVER-BLOCK"   # a case written as an ordinary command the guard must let through (r1 #5)
            elif rc == 2:
                kind = "fail-closed"
            else:
                kind = f"guard-error-{rc}"
            counts[kind] = counts.get(kind, 0) + 1
            rows.append((kind, label, hit, rc, brc))
            if a.v or kind in ("FAIL-OPEN", "UNMODELLED", "OVER-BLOCK", "vacuous") or kind.startswith("guard-error"):
                print(f"{kind:12s} {label}  truth={','.join(hit) or '-'} guard={rc} bash={brc}"
                      + (f"  [{berr.splitlines()[-1][:120]}]" if kind == "vacuous" and berr else ""))
            shutil.rmtree(p["root"], ignore_errors=True)
    finally:
        shutil.rmtree(base, ignore_errors=True)
    fc = [r for r in rows if r[0] == "fail-closed"]
    if fc:
        print("fail-closed (guard blocks, bash did nothing the guard guards): " + "; ".join(r[1] for r in fc))
    kn = [r for r in rows if r[0] == "known"]
    for r in kn:
        print(f"known        {r[1]}  ({known[r[1]]})")
    stale = [k for k in known if k not in {r[1] for r in rows}] + [k for k in known if k in {r[1] for r in rows if r[0] != "known"}]
    for k in stale:
        print(f"STALE known row (no case, or the case no longer fails open): {k}")
    print(f"oracle: {len(rows)} commands · " + " · ".join(f"{k} {v}" for k, v in counts.items() if v))
    green = (counts.get("FAIL-OPEN", 0) == 0 and counts.get("UNMODELLED", 0) == 0 and counts.get("OVER-BLOCK", 0) == 0
             and not stale
             and not any(k.startswith("guard-error") for k in counts))
    print("oracle: GREEN" if green else "oracle: NOT GREEN")
    return 0 if green else 1


if __name__ == "__main__":
    sys.exit(main())
