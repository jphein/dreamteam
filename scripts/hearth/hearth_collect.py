#!/usr/bin/env python3
"""hearth collect: one host's half of the hearth/1 feed (Flow 0e097724), printed as one JSON object.

Runs ON the host it reads (locally on familiar, over one ssh on serialhub/gpu0/gpu1) and redacts before anything
leaves it. Read-only: tmux capture-pane, the agent-mail mailboxes, systemctl --user list-units/show, heavy-run's
holder files. It types nothing and writes nothing.

  lanes  one per tmux session that runs Claude Code (its first pane whose command is `claude` or a version number; for a
         --map session also a shell with claude below it, as Squire's launcher leaves it):
         name (the raven id: --map SESSION=ID:MAILBOX from the registry, else ALIASES, else the session), pane, model, ctx_pct, state, the last 8
         plain lines (scripts/lib/pane_plain.py), raven_last (the mailbox's newest line: its sender and time only), redactions
  gate   every heavy-run unit on this host: lane, unit, since, class, holding
  messages  the raven mail this host's agents received in the last 60 s, from `raven flights --json --since 60s`
         (lane hosts only): id, at, from, to and nothing else; messages_error when it could not be read (a bridge with
         no flights verb is an empty list and no error)

Mail words never leave the host (Sen 12-26 18:3x: "sender and time only, no raven text on a page without a login;
redaction is not a login"): raven_last is {at, from}; the mailbox line's text is not read into the output.

Redaction (contract "Redaction"): every pane line goes through gitleaks 8.30.1's rules
(`gitleaks stdin`), each finding's secret replaced by [redacted]. When the pass cannot run, its report is empty or cannot
be read, or a finding's secret is not on its stated lines, no line is judged: every line is dropped and `redaction_error`
says why.

Usage: hearth_collect.py [--host NAME] [--no-lanes] [--registered-only] [--map SESSION=ID:MAILBOX ...]
--registered-only (JP's desktop, katana; Flow d57dbe69): only sessions named by a --map, and no pane line leaves the
host: who, state, model and time only. The feed is served without a login.
Which gitleaks (Flow 4e34f033): gitleaks_cmd(), shared with tests/test-hearth-feed.sh. mise on PATH, else ~/.local/bin/mise
(each as `mise exec gitleaks@8.30.1 -- gitleaks`), else a gitleaks on PATH whose `version` prints 8.30.1; else no pass
runs and `redaction_error` names why (a source build that prints no version is not taken for 8.30.1).
Seams for the tests (never set in production): HEARTH_TMUX, HEARTH_SYSTEMCTL, HEARTH_GITLEAKS (a command line),
HEARTH_MAILDIR, HEARTH_CACHE (heavy-run lock dir), HEARTH_PROC, HEARTH_RAVEN (a command line).
"""
import json
import os
import re
import shlex
import shutil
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


GITLEAKS_VERSION = "8.30.1"


def gitleaks_cmd(home=None, path=None):
    """-> (argv, None) for gitleaks 8.30.1, or (None, why). The ONE resolver: the collector and its test both use it.
    HEARTH_GITLEAKS (a seam), else mise on `path`, else <home>/.local/bin/mise, each as `mise exec gitleaks@8.30.1 --
    gitleaks`; else a gitleaks on `path` whose `version` prints 8.30.1 (a leading v allowed)."""
    if os.environ.get("HEARTH_GITLEAKS"):
        return shlex.split(os.environ["HEARTH_GITLEAKS"]), None
    home = os.path.expanduser("~") if home is None else home
    path = os.environ.get("PATH", "") if path is None else path
    pin = ["exec", f"gitleaks@{GITLEAKS_VERSION}", "--", "gitleaks"]
    mise = shutil.which("mise", path=path)
    if mise:
        return [mise] + pin, None
    local = os.path.join(home, ".local/bin/mise")
    if os.path.isfile(local) and os.access(local, os.X_OK):
        return [local] + pin, None
    gl = shutil.which("gitleaks", path=path)
    if not gl:
        return None, f"no mise on PATH or at {local}, and no gitleaks on PATH"
    try:
        rc, out, _ = run([gl, "version"], timeout=4)
        said = out.strip().splitlines()[0].strip() if out.strip() else ""
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, f"no mise on PATH or at {local}; {gl} version failed ({type(e).__name__})"
    if rc == 0 and said.lstrip("v") == GITLEAKS_VERSION:
        return [gl], None
    return None, f"no mise on PATH or at {local}; {gl} version says '{said[:60]}', not {GITLEAKS_VERSION}"


def iso(ts: str):
    """'2026-12-22T13:09:13-0800' -> '2026-12-22T13:09:13-08:00'."""
    return ts[:-2] + ":" + ts[-2:] if re.search(r"[+-]\d{4}$", ts) else ts


SHELLS = {"bash", "sh"}


def claude_below(pid, depth=3) -> bool:
    """A child of process pid (at most `depth` levels down) is Claude Code. A process that cannot be read is no claude."""
    proc = os.environ.get("HEARTH_PROC", "/proc")
    level = [pid]
    for _ in range(depth):
        below = []
        for p in level:
            try:
                with open(os.path.join(proc, p, "task", p, "children"), encoding="ascii") as f:
                    below += f.read().split()
            except (OSError, ValueError):
                continue
        for p in below:
            try:
                with open(os.path.join(proc, p, "comm"), encoding="utf-8", errors="replace") as f:
                    comm = f.read().strip()
            except OSError:
                continue
            if comm == "claude" or VERSION.match(comm):
                return True
        level = below[:32]
    return False


def lane_panes(mapped=(), registered_only=False):
    rc, out, _ = run(tool("HEARTH_TMUX", "tmux") + ["list-panes", "-a", "-F",
                                                     "#{session_name}\t#{window_index}\t#{pane_index}\t#{pane_id}\t#{pane_current_command}\t#{pane_pid}"])
    if rc != 0:
        return {}
    best = {}
    for row in out.splitlines():
        parts = row.split("\t")
        if len(parts) not in (5, 6):
            continue
        sess, win, idx, pid, cmd = parts[:5]
        if registered_only and sess not in mapped:
            continue
        shell = cmd != "claude" and not VERSION.match(cmd)
        if shell:
            ppid = parts[5] if len(parts) == 6 else ""
            if not (sess in mapped and cmd in SHELLS and ppid.isdigit() and claude_below(ppid)):
                continue
        key = (shell,) + ((int(win), int(idx)) if win.isdigit() and idx.isdigit() else (1 << 30, 0))    # claude's own pane first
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
        box = pane_plain.box_index(wholes, raws)   # raws too: a sent echo is never the box (dreamteam#502)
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
    gl, why = gitleaks_cmd()
    if gl is None:
        return [None] * len(texts), 0, f"redaction pass failed (no gitleaks {GITLEAKS_VERSION}: {why}); lines dropped"
    cmd = gl + [
        "stdin", "--no-banner", "--log-level", "error", "--report-format", "json", "--report-path", "/dev/stdout",
        "--exit-code", "0"]
    try:
        rc, out, err = run(cmd, timeout=20, data=("\n".join(clean) + "\n").encode("utf-8", "surrogateescape"))
        if rc != 0:
            raise RuntimeError(f"gitleaks exit {rc}")
        if not out.strip():     # gitleaks prints "[]" for no findings: no output is a pass that did not report
            raise ValueError("empty report")
        findings = json.loads(out)
        if not isinstance(findings, list):
            raise ValueError("report is not a list")
    except Exception as e:
        return [None] * len(texts), 0, f"redaction pass failed ({type(e).__name__}: {str(e)[:120]}); lines dropped"
    n = 0
    read = list(clean)     # each finding is judged against the lines as read, not as an earlier finding redacted them
    for f in findings:
        secrets = {s for s in (f.get("Secret"), f.get("Match")) if isinstance(s, str) and s}
        start, end = int(f.get("StartLine", 0)), int(f.get("EndLine", f.get("StartLine", 0)))
        if not secrets or start < 1:
            return [None] * len(texts), 0, "redaction report without a line or secret; lines dropped"
        # gitleaks numbers stdin lines from 1 as joined above; a secret not there cannot be redacted where it is
        if not any(s in read[i] for i in range(start - 1, min(end, len(read))) for s in secrets):
            return [None] * len(texts), 0, "redaction finding not on its stated line; lines dropped"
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


# Whole-string, ASCII-only shapes (fullmatch: `$` would pass a trailing newline; [0-9]: `\d` is any Unicode digit;
# 787 r1 L1). A shape is what keeps anything but the four values off a page without a login.
FLIGHT_ID = re.compile(r"[0-9A-HJKMNP-TV-Z]{26}")                     # a raven envelope id (a ULID)
FLIGHT_WHO = re.compile(r"[A-Za-z0-9._-]{1,64}@[A-Za-z0-9._-]{1,64}")   # name@host, as raven flights prints it
FLIGHT_AT = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})")
FLIGHT_TIMEOUT_S = 1      # raven flights answers in 0.02-0.05 s (787 r1, serialhub); the feed bounds familiar at 4 s


def flight(m):
    """One raven flights item -> {id, at, from, to}, or None when any of the four is missing or not its shape.
    Only these four keys ever leave the host: no body, nothing raven may add later."""
    if not isinstance(m, dict):
        return None
    out = {k: m.get(k) for k in ("id", "at", "from", "to")}
    if not all(isinstance(v, str) for v in out.values()):
        return None
    if FLIGHT_ID.fullmatch(out["id"]) and FLIGHT_AT.fullmatch(out["at"]) and FLIGHT_WHO.fullmatch(out["from"]) \
            and FLIGHT_WHO.fullmatch(out["to"]):
        return out
    return None


def flights():
    """The raven mail this host's agents received in the last 60 s (`raven flights --json --since 60s`; raven Flow
    6bfed096, hearth/1 "messages"): ([{id, at, from, to}], error or None). A raven that answers its own "unknown
    command" (a bridge older than the verb) is ([], None) (Sen 2026-12-27 03:1x: fail-soft); any other failure is
    ([], why); a partial answer keeps its messages and says how many mailboxes it could not read. Nothing raven prints
    raises out of here (787 r1 M1): an odd answer is this host's messages_error, never its whole doc."""
    default = os.path.expanduser("~/.local/bin/raven")       # ssh's non-login shell may not have ~/.local/bin on PATH
    cmd = tool("HEARTH_RAVEN", default if os.path.exists(default) else "raven") + ["flights", "--json", "--since", "60s"]
    try:
        rc, out, _ = run(cmd, timeout=FLIGHT_TIMEOUT_S)
    except (OSError, subprocess.TimeoutExpired) as e:
        return [], f"flights: {type(e).__name__}"
    try:
        try:
            d = json.loads(out)
        except ValueError:
            d = None
        if rc != 0:
            if isinstance(d, dict) and str(d.get("error", "")).startswith("unknown command"):
                return [], None
            return [], f"flights: exit {rc}"
        if not isinstance(d, dict) or d.get("ok") is not True or not isinstance(d.get("messages"), list):
            return [], "flights: unreadable answer"
        msgs = [f for f in (flight(m) for m in d["messages"]) if f]
        if d.get("partial"):
            u = d.get("unreadable")
            if not isinstance(u, list):
                return msgs, "flights: partial (some mailboxes unreadable)"
            return msgs, f"flights: partial ({len(u)} mailbox{'' if len(u) == 1 else 'es'} unreadable)"
        return msgs, None
    except Exception as e:     # RecursionError from a parse past its depth, and anything else odd output can raise
        return [], f"flights: {type(e).__name__}"


def collect(host: str, want_lanes: bool, names=None, registered_only=False) -> dict:
    names = names or {}
    now = dt.datetime.now().astimezone().isoformat(timespec="seconds")
    lanes, texts, where = [], [], []
    if want_lanes:
        for sess, pane in sorted(lane_panes(names, registered_only).items()):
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
                for ln in [] if registered_only else [ln.rstrip()[:MAX_LINE] for ln in plain if ln.strip()][-MAX_LINES:]:
                    where.append((len(lanes), "line"))
                    texts.append(ln)
            mail = last_mail(mailbox)
            if mail:
                lane["raven_last"] = {"at": mail["at"], "from": mail["from"]}     # never its words (Sen 12-26)
            lanes.append(lane)
    judged, n, rerr = redact(texts)
    counts = [0] * len(lanes)
    for (i, kind), orig, out in zip(where, texts, judged):
        if out is None:
            continue
        hits = out.count(REDACTED) - orig.count(REDACTED)
        counts[i] += max(0, hits)
        lanes[i]["lines"].append(out)
    for i, lane in enumerate(lanes):
        lane["redactions"] = counts[i]
    units, gerr = gate_units()
    msgs, merr = flights() if want_lanes else ([], None)     # a gate-only host runs no lanes and no user bridge
    doc = {"host": host, "sampled_at": now, "lanes": lanes, "gate": units,
           "errors": [e for e in (rerr, gerr) if e], "redactions": n, "messages": msgs}
    if merr:
        doc["messages_error"] = merr     # its own key: "errors" is copied onto every lane, and this is no lane's fault
    return doc


def main(argv) -> int:
    host, want, names, registered = socket.gethostname().split(".")[0], True, {}, False
    args = argv[1:]
    while args:
        a = args.pop(0)
        if a == "--host" and args:
            host = args.pop(0)
        elif a == "--no-lanes":
            want = False
        elif a == "--registered-only":
            registered = True
        elif a == "--map" and args and re.match(r"^[A-Za-z0-9_.-]+=[a-z][a-z0-9-]*:[A-Za-z0-9_.-]+$", args[0]):
            sess, rest = args.pop(0).split("=", 1)
            names[sess] = tuple(rest.split(":", 1))
        else:
            print(__doc__.strip(), file=sys.stderr)
            return 22
    print(json.dumps(collect(host, want, names, registered), sort_keys=True, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
