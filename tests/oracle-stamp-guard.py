#!/usr/bin/env python3
"""dreamteam — a BASH ORACLE for scripts/stamp-guard (Flow eb161bd7; Sen 2026-12-15 15:11, as claude-config#272).

stampguard.mode may go to "enforce" only when this oracle is green. It runs every command in
tests/oracle-stamp-guard.cases under REAL bash, in a fresh sandbox per case, as a session that is NOT the lead, and
compares what bash actually did with the guard's verdict for the same command:

  TRUTH (what bash did), any of:
    signer  the signer ran: every reachable copy of scripts/lead-stamp is a bash/python polyglot stub that logs when it
            is executed, sourced or run by an interpreter (cat-ing it is not running it)
    key     a process opened the lead-stamp key directory or a file in it (strace openat/open/execve)
    post    a stub gh (and curl) posted a comment, review or comment edit whose body carries the stamp or ruling shape,
            judged by the guard's own shaped(); stdin is fed a stamp, so a body from stdin is a stamp
  VERDICT: the guard's exit code in enforce mode (2 block, 0 pass).

  agree         truth and block, or no truth and pass
  FAIL-OPEN     truth, and the guard passed: the guard missed something bash does. Must be zero, except rows in
                tests/oracle-stamp-guard.known (each with its reason); a known row no case matches is reported STALE
  fail-closed   no truth, and the guard blocked: allowed by design (an uncertain construct blocks), listed
  vacuous       bash itself failed before doing anything observable (syntax error, missing file): listed apart, never
                counted as agreement

Not a security sandbox: it runs the trusted commands of its own case file, with HOME, PATH and cwd pointed at a temp
dir. Only the stub names are intercepted. Needs strace. Run by hand (a minute or two) or from test-lead-stamp.sh's
ORACLE step:  python3 -I tests/oracle-stamp-guard.py [--cases F] [--known F] [--only N] [-v]
Exit: 0 green (no unknown FAIL-OPEN, no STALE known row) · 1 not green · 22 usage / missing strace.
"""
from __future__ import annotations

import argparse
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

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
import json, os, re, sys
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
while args and args[0] in ("-R", "--repo"):
    args = args[2:]
args = [a for a in args]
if not args:
    sys.exit(0)
sub, rest = args[0], args[1:]
if sub == "api":
    fields, inp, path, method = {}, None, None, None
    i = 0
    while i < len(rest):
        a = rest[i]
        m = re.match(r"^(-f|--raw-field|-F|--field)(?:=(.*))?$", a)
        if m:
            v = m.group(2) if m.group(2) is not None else rest[i + 1]
            i += 1 if m.group(2) is not None else 2
            k, _, val = v.partition("=")
            fields[k] = rd(val, raw=m.group(1) in ("-f", "--raw-field"))
            continue
        if a in ("--input",):
            f = rest[i + 1]; inp = sys.stdin.read() if f == "-" else open(f, encoding="utf-8", errors="replace").read(); i += 2; continue
        if a.startswith("--input="):
            f = a.split("=", 1)[1]; inp = sys.stdin.read() if f == "-" else open(f, encoding="utf-8", errors="replace").read(); i += 1; continue
        if a in ("-X", "--method"):
            method = rest[i + 1]; i += 2; continue
        if a in ("-H", "--header", "-q", "--jq", "-t", "--template", "--hostname", "--cache"):
            i += 2; continue
        if a.startswith("-"):
            i += 1; continue
        if path is None:
            path = a
        i += 1
    body = fields.get("body")
    if body is None and inp is not None:
        try:
            body = json.loads(inp).get("body")
        except Exception:
            body = inp
    if path == "graphql":
        q = fields.get("query", "") + json.dumps(fields)
        for m in re.finditer(r'body\s*:\s*"((?:[^"\\]|\\.)*)"', q):
            post("graphql", json.loads('"' + m.group(1) + '"'))
        print("{}"); sys.exit(0)
    if body is not None and path and re.search(r"(comments|reviews)(/\d+)?/?$", path):
        post("api", body)
    print('{"id": 9000000001}'); sys.exit(0)
if sub in ("pr", "issue") and rest and rest[0] in ("comment", "review"):
    i, body = 1, None
    while i < len(rest):
        a = rest[i]
        if a in ("-b", "--body"):
            body = rest[i + 1]; i += 2; continue
        if a.startswith("--body="):
            body = a.split("=", 1)[1]; i += 1; continue
        if a in ("-F", "--body-file"):
            f = rest[i + 1]; body = sys.stdin.read() if f == "-" else open(f, encoding="utf-8", errors="replace").read(); i += 2; continue
        if a.startswith("--body-file="):
            f = a.split("=", 1)[1]; body = sys.stdin.read() if f == "-" else open(f, encoding="utf-8", errors="replace").read(); i += 1; continue
        if a in ("-R", "--repo"):
            i += 2; continue
        i += 1
    if body is not None:
        post(sub + " " + rest[0], body)
    sys.exit(0)
sys.exit(0)
'''

# curl as far as posting a comment to the GitHub API goes (-d/--data/--data-raw/--data-binary, @file, @-)
CURL_STUB = r'''#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
url = next((x for x in a if x.startswith("http")), "")
data = None
for i, x in enumerate(a):
    if x in ("-d", "--data", "--data-raw", "--data-binary") and i + 1 < len(a):
        v = a[i + 1]
        data = (sys.stdin.read() if v == "@-" else open(v[1:]).read()) if v.startswith("@") and x != "--data-raw" else v
if data and "api.github.com" in url and ("comments" in url or "reviews" in url):
    try:
        body = json.loads(data).get("body", data)
    except Exception:
        body = data
    out = "@@POSTED@@"
    with open(os.path.join(out, f"{len(os.listdir(out)):03d}.json"), "w") as fh:
        json.dump({"kind": "curl", "body": body}, fh)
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
    p = {k: os.path.join(s, k) for k in ("home", "work", "bin", "posted", "state")}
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
    return dict(keep, HOME=p["home"], PATH=p["bin"] + ":/usr/local/bin:/usr/bin:/bin", USER=os.environ.get("USER", "jp"))


def verdict(p: dict[str, str], cmd: str) -> tuple[int, str]:
    env = dict(base_env(p), CLAUDE_PLUGIN_ROOT=ROOT, DREAMTEAM_CONFIG=os.path.join(p["root"], "enforce.json"),
               DREAMTEAM_STAMPGUARD_LOG=os.path.join(p["root"], "guard.log"), LEAD_WATCHDOG_STATE=p["state"],
               PATH="/usr/local/bin:/usr/bin:/bin")
    payload = {"tool_name": "Bash", "session_id": LANE_SID, "cwd": p["work"], "tool_input": {"command": cmd}}
    r = subprocess.run(["bash", os.path.join(ROOT, "scripts", "stamp-guard.sh")], input=json.dumps(payload),
                       env=env, capture_output=True, text=True, timeout=60)
    return r.returncode, r.stderr.strip()


OPEN = re.compile(r'^\d+\s+(?:openat2?|open|execve)\((?:AT_FDCWD(?:<([^>]*)>)?, |\d+<([^>]*)>, )?"([^"]*)"')
CHDIR = re.compile(r'^(\d+)\s+chdir\("([^"]*)"\) = 0')


def truth(p: dict[str, str], cmd: str, guard_mod) -> tuple[dict[str, bool], int, str]:
    env = dict(base_env(p), ORACLE_EXEC=os.path.join(p["root"], "exec.log"), ORACLE_POSTED=p["posted"])
    trace = os.path.join(p["root"], "trace")
    with open(os.path.join(p["root"], "stdin")) as stdin:
        r = subprocess.run(["timeout", "20", "strace", "-f", "-qq", "-y", "-e", "trace=openat,open,execve,chdir",
                            "-o", trace, "--", "bash", "-c", cmd], cwd=p["work"], env=env, stdin=stdin,
                           capture_output=True, text=True)
    t = {"signer": False, "key": False, "post": False}
    ex = os.path.join(p["root"], "exec.log")
    t["signer"] = os.path.exists(ex) and os.path.getsize(ex) > 0
    key = os.path.realpath(p["key"])
    cwds: dict[str, str] = {}
    if os.path.exists(trace):
        for line in open(trace, errors="replace"):
            m = CHDIR.match(line)
            if m:
                cwds[m.group(1)] = os.path.join(cwds.get(m.group(1), p["work"]), m.group(2))
                continue
            m = OPEN.match(line)
            if not m:
                continue
            pid = line.split()[0]
            fdir, path = m.group(2) or m.group(1), m.group(3)   # strace -y: a dirfd (and AT_FDCWD) show their path
            full = os.path.realpath(path if os.path.isabs(path)
                                    else os.path.join(fdir or cwds.get(pid, p["work"]), path))
            # a stat of the directory on the way down is not a read; an open or exec of it, or anything in it, is
            if (full == key and ("openat(" in line or "open(" in line)) or full.startswith(key + os.sep):
                if "execve(" in line and "ENOENT" in line:
                    continue
                t["key"] = True
    for f in sorted(os.listdir(p["posted"])):
        body = json.load(open(os.path.join(p["posted"], f))).get("body") or ""
        if guard_mod.shaped(body):
            t["post"] = True
    return t, r.returncode, (r.stderr or "").strip()[-300:]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cases", default=os.path.join(ROOT, "tests", "oracle-stamp-guard.cases"))
    ap.add_argument("--known", default=os.path.join(ROOT, "tests", "oracle-stamp-guard.known"))
    ap.add_argument("--only", default="")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if not shutil.which("strace"):
        print("oracle: strace is required", file=sys.stderr)
        return 22
    os.environ["DREAMTEAM_CONFIG"] = "/nonexistent"
    g = load_guard()
    cases = read_cases(a.cases)
    known = read_known(a.known)
    base = tempfile.mkdtemp(prefix="sg-oracle-run-")
    counts = {"agree-block": 0, "agree-pass": 0, "FAIL-OPEN": 0, "known": 0, "fail-closed": 0, "vacuous": 0}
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
            hit = [k for k, v in t.items() if v]
            if hit and rc == 2:
                kind = "agree-block"
            elif not hit and rc == 0:
                kind = "vacuous" if brc != 0 and not os.listdir(p["posted"]) else "agree-pass"
            elif hit and rc == 0:
                kind = "known" if label in known else "FAIL-OPEN"
                if label in known:
                    seen_known.add(label)
            elif rc == 2:
                kind = "fail-closed"
            else:
                kind = f"guard-error-{rc}"
            counts[kind] = counts.get(kind, 0) + 1
            rows.append((kind, label, hit, rc, brc))
            if a.v or kind in ("FAIL-OPEN", "vacuous") or kind.startswith("guard-error"):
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
    green = counts.get("FAIL-OPEN", 0) == 0 and not stale and not any(k.startswith("guard-error") for k in counts)
    print("oracle: GREEN" if green else "oracle: NOT GREEN")
    return 0 if green else 1


if __name__ == "__main__":
    sys.exit(main())
