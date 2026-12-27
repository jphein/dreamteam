#!/usr/bin/env python3
"""hearth collect: one host's half of the hearth/1 feed (Flow 0e097724), printed as one JSON object.

Runs ON the host it reads (locally on familiar, over one ssh on serialhub/gpu0/gpu1) and redacts before anything
leaves it. Read-only: tmux capture-pane, the agent-mail mailboxes, systemctl --user list-units/show, heavy-run's
holder files. It types nothing and writes nothing.

  lanes  one per tmux session that runs Claude Code (its first pane whose command is `claude` or a version number):
         name (the raven id: --map SESSION=ID:MAILBOX from the registry, else ALIASES, else the session), pane, model, ctx_pct, state, the last 8
         plain lines (scripts/lib/pane_plain.py), raven_last (the mailbox's newest line), redactions
  gate   every heavy-run unit on this host: lane, unit, since, class, holding

Redaction (contract "Redaction"): every pane line and every mailbox text goes through gitleaks 8.30.1's rules
(`gitleaks stdin`), each finding's secret replaced by [redacted]. When the pass cannot run or its report cannot be
read, no line is judged: every line is dropped and `redaction_error` says why.

Usage: hearth_collect.py [--host NAME] [--no-lanes] [--map SESSION=ID:MAILBOX ...]
Seams for the tests (never set in production): HEARTH_TMUX, HEARTH_SYSTEMCTL, HEARTH_GITLEAKS (a command line),
HEARTH_MAILDIR, HEARTH_CACHE (heavy-run lock dir), HEARTH_PROC.
"""
import json
import os
import re
import shlex
import socket
import subprocess
import sys
import datetime as dt

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "lib"))
import pane_plain  # noqa: E402  (the one reader of a capture: a faint suggestion is not typed text)

ALIASES = {"spire": "sen"}               # session name -> raven agent name, beside the builder's --map
MAX_LINES = 8
MAX_LINE = 240
MAX_RAVEN = 160
REDACTED = "[redacted]"
WALL = re.compile(r"usage limit|limit reached|Continuing automatically|429|temporarily limiting|Resend your message",
                  re.I)
# A wall under the input frame (Claude Code's "⚠ Usage limit reached … Continuing automatically"). With an agent team the
# teammate list sits below it, so it is never in the last 3 lines (e059705e). Phrases only: the status line's numbers
# ("8429MiB free") can hold WALL's "429".
FOOT_WALL = pane_plain.FOOT_WALL   # one definition: the sweep and Hearth read a wall the same way (oracle dt766 r2 #3)
VERSION = re.compile(r"^\d+\.\d+\.\d+$")
CTX = re.compile(r"\bctx (\d{1,3})%")
MODEL = re.compile(r"\b(Opus|Sonnet|Haiku|Fable|Mythos) (\d+(?:\.\d+)?)\b")
MAIL = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4}) from=(\S+?): (.*)$")
UNIT = re.compile(r"^heavy-run-(.+)-(\d+)-(\d+)\.service$")


def run(cmd, timeout=4, data=None):
    p = subprocess.run(cmd, input=data, capture_output=True, timeout=timeout)
    return p.returncode, p.stdout.decode("utf-8", "surrogateescape"), p.stderr.decode("utf-8", "replace")


def tool(env, default):
    return shlex.split(os.environ.get(env, default))


def iso(ts: str):
    """'2026-12-22T13:09:13-0800' -> '2026-12-22T13:09:13-08:00'."""
    return ts[:-2] + ":" + ts[-2:] if re.search(r"[+-]\d{4}$", ts) else ts


def lane_panes():
    rc, out, _ = run(tool("HEARTH_TMUX", "tmux") + ["list-panes", "-a", "-F",
                                                     "#{session_name}\t#{window_index}\t#{pane_index}\t#{pane_id}\t#{pane_current_command}"])
    if rc != 0:
        return {}
    best = {}
    for row in out.splitlines():
        parts = row.split("\t")
        if len(parts) != 5:
            continue
        sess, win, idx, pid, cmd = parts
        if cmd != "claude" and not VERSION.match(cmd):
            continue
        key = (int(win), int(idx)) if win.isdigit() and idx.isdigit() else (1 << 30, 0)
        if sess not in best or key < best[sess][0]:
            best[sess] = (key, pid)
    return {s: v[1] for s, v in best.items()}


def classify(capture: str, plain_lines):
    """lane-survey.sh's classes (dreamteam scratch/lead/lane-survey.sh, Sen 12-21 03:4x), busy read by pane_plain."""
    nonempty = [ln for ln in plain_lines if ln.strip()]
    if any(re.match(r"^\s*❯ 1\.", ln) for ln in nonempty):
        return "dialog"
    try:
        b = pane_plain.busy(capture)
    except Exception:
        b = "unknown"
    if b == "busy":
        return "busy"
    if any(WALL.search(ln) for ln in nonempty[-3:]) or wall_under_frame(capture):
        return "walled"
    if b == "idle":
        return "idle"
    return "unknown"


def wall_under_frame(capture: str) -> bool:
    try:
        raws = capture.split("\n")
        wholes = [pane_plain.split_line_plain(r) for r in raws]
        box = pane_plain.box_index(wholes)
        if box is None:
            box = pane_plain.hint_box(raws, wholes)
        if box is None:
            return False
        bottom = min((i for i, w in enumerate(wholes) if i > box and pane_plain.RULE.match(w)), default=box)
        return any(FOOT_WALL.search(w) for w in wholes[bottom + 1:])
    except Exception:
        return False


def status_bits(plain_lines):
    model = ctx = None
    for ln in reversed(plain_lines):
        if ctx is None and (m := CTX.search(ln)):
            ctx = min(100, int(m.group(1)))
        if model is None and (m := MODEL.search(ln)):
            model = "claude-" + m.group(1).lower() + "-" + m.group(2).replace(".", "-")
        if model and ctx is not None:
            break
    return model, ctx


def last_mail(name):
    path = os.path.join(os.path.expanduser(os.environ.get("HEARTH_MAILDIR", "~/.local/state/agent-mail")), name + ".md")
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 8192))
            tail = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return None
    for ln in reversed(tail):
        if m := MAIL.match(ln):
            return {"at": iso(m.group(1)), "from": m.group(2), "text": m.group(3)}
    return None


def redact(texts):
    """[str] -> ([str or None], count, error). gitleaks over all of them at once; None = dropped (not judged)."""
    if not texts:
        return [], 0, None
    clean = [t.replace("\n", " ") for t in texts]
    cmd = tool("HEARTH_GITLEAKS", os.path.expanduser("~/.local/bin/mise") + " exec gitleaks@8.30.1 -- gitleaks") + [
        "stdin", "--no-banner", "--log-level", "error", "--report-format", "json", "--report-path", "/dev/stdout",
        "--exit-code", "0"]
    try:
        rc, out, err = run(cmd, timeout=20, data=("\n".join(clean) + "\n").encode("utf-8", "surrogateescape"))
        if rc != 0:
            raise RuntimeError(f"gitleaks exit {rc}")
        findings = json.loads(out) if out.strip() else []
        if not isinstance(findings, list):
            raise ValueError("report is not a list")
    except Exception as e:
        return [None] * len(texts), 0, f"redaction pass failed ({type(e).__name__}: {str(e)[:120]}); lines dropped"
    n = 0
    for f in findings:
        secrets = {s for s in (f.get("Secret"), f.get("Match")) if isinstance(s, str) and s}
        start, end = int(f.get("StartLine", 0)), int(f.get("EndLine", f.get("StartLine", 0)))
        if not secrets or start < 1:
            return [None] * len(texts), 0, "redaction report without a line or secret; lines dropped"
        for i in range(start - 1, min(end, len(clean))):
            for s in sorted(secrets, key=len, reverse=True):
                if s in clean[i]:
                    n += clean[i].count(s)
                    clean[i] = clean[i].replace(s, REDACTED)
    return clean, n, None


def gate_units():
    sc = tool("HEARTH_SYSTEMCTL", "systemctl")
    rc, out, _ = run(sc + ["--user", "list-units", "--state=running", "--no-legend", "--plain", "heavy-run-*"])
    if rc != 0:
        return [], "systemctl list-units failed"
    holders = holder_pids()
    units = []
    for row in out.splitlines():
        unit = row.split()[0] if row.split() else ""
        m = UNIT.match(unit)
        if not m:
            continue
        rc, show, _ = run(sc + ["--user", "show", unit, "-p", "ActiveEnterTimestamp", "-p", "ExecStart", "-p",
                                "ControlGroup"])
        props = dict(ln.split("=", 1) for ln in show.splitlines() if "=" in ln)
        argv = props.get("ExecStart", "")
        cls = "small" if re.search(re.escape(unit) + r" small\b", argv) else "heavy" if re.search(
            re.escape(unit) + r" heavy\b", argv) else None
        cg = props.get("ControlGroup", "")
        units.append({"lane": m.group(1), "unit": unit, "since": since(props.get("ActiveEnterTimestamp", "")),
                      "class": cls, "holding": any(pid_in(p, unit, cg) for p in holders)})
    return units, None


def since(ts: str):
    """systemd 'Tue 2026-12-22 13:04:19 PST' -> RFC 3339 in local time; None if unreadable."""
    try:
        t = dt.datetime.strptime(" ".join(ts.split()[1:3]), "%Y-%m-%d %H:%M:%S")
        return t.astimezone().isoformat(timespec="seconds")
    except (ValueError, IndexError):
        return None


def holder_pids():
    d = os.path.expanduser(os.environ.get("HEARTH_CACHE", "~/.cache"))
    pids = []
    try:
        names = os.listdir(d)
    except OSError:
        return pids
    for n in names:
        if re.match(r"^heavy-(job|small)\.lock(\.\d+)?\.holder$", n):
            try:
                with open(os.path.join(d, n), encoding="utf-8", errors="replace") as f:
                    m = re.search(r"\bpid=(\d+)\b", f.readline(600))
                if m:
                    pids.append(m.group(1))
            except OSError:
                pass
    return pids


def pid_in(pid: str, unit: str, cg: str) -> bool:
    """The holder's process is inside this unit's cgroup (the holder file is for people; the cgroup is the kernel's)."""
    try:
        with open(os.path.join(os.environ.get("HEARTH_PROC", "/proc"), pid, "cgroup"), encoding="utf-8") as f:
            text = f.read()
    except OSError:
        return False
    return any(ln.split(":", 2)[-1].rstrip("/").endswith("/" + unit) or (cg and ln.split(":", 2)[-1] == cg)
               for ln in text.splitlines())


def collect(host: str, want_lanes: bool, names=None) -> dict:
    names = names or {}
    now = dt.datetime.now().astimezone().isoformat(timespec="seconds")
    lanes, texts, where = [], [], []
    if want_lanes:
        for sess, pane in sorted(lane_panes().items()):
            name, mailbox = names.get(sess, (ALIASES.get(sess, sess), ALIASES.get(sess, sess)))
            lane = {"name": name, "host": host, "pane": pane, "model": None, "ctx_pct": None, "state": "unknown",
                    "lines": [], "redactions": 0, "raven_last": None, "error": None}
            rc, cap, _ = run(tool("HEARTH_TMUX", "tmux") + ["capture-pane", "-p", "-e", "-t", pane])
            if rc != 0:
                lane["error"] = "pane could not be read"
            else:
                try:
                    plain = pane_plain.process(cap)[0]
                except Exception:
                    plain = pane_plain.split_line_plain(cap).splitlines()
                lane["state"] = classify(cap, plain)
                lane["model"], lane["ctx_pct"] = status_bits(plain)
                for ln in [ln.rstrip()[:MAX_LINE] for ln in plain if ln.strip()][-MAX_LINES:]:
                    where.append((len(lanes), "line"))
                    texts.append(ln)
            mail = last_mail(mailbox)
            if mail:
                lane["raven_last"] = {"at": mail["at"], "from": mail["from"], "text": None}
                where.append((len(lanes), "raven"))
                texts.append(mail["text"])
            lanes.append(lane)
    judged, n, rerr = redact(texts)
    counts = [0] * len(lanes)
    for (i, kind), orig, out in zip(where, texts, judged):
        if out is None:
            continue
        hits = out.count(REDACTED) - orig.count(REDACTED)
        counts[i] += max(0, hits)
        if kind == "line":
            lanes[i]["lines"].append(out)
        else:
            lanes[i]["raven_last"]["text"] = out[:MAX_RAVEN]
    for i, lane in enumerate(lanes):
        lane["redactions"] = counts[i]
        if lane["raven_last"] and lane["raven_last"]["text"] is None:
            lane["raven_last"] = None
    units, gerr = gate_units()
    return {"host": host, "sampled_at": now, "lanes": lanes, "gate": units,
            "errors": [e for e in (rerr, gerr) if e], "redactions": n}


def main(argv) -> int:
    host, want, names = socket.gethostname().split(".")[0], True, {}
    args = argv[1:]
    while args:
        a = args.pop(0)
        if a == "--host" and args:
            host = args.pop(0)
        elif a == "--no-lanes":
            want = False
        elif a == "--map" and args and re.match(r"^[A-Za-z0-9_.-]+=[a-z][a-z0-9-]*:[A-Za-z0-9_.-]+$", args[0]):
            sess, rest = args.pop(0).split("=", 1)
            names[sess] = tuple(rest.split(":", 1))
        else:
            print(__doc__.strip(), file=sys.stderr)
            return 22
    print(json.dumps(collect(host, want, names), sort_keys=True, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
