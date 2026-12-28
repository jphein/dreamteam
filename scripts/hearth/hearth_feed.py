#!/usr/bin/env python3
"""hearth feed: writes the hearth/1 feed (contract: ~/.local/state/hearth/CONTRACT.md on familiar; Flow 0e097724).

Every tick (about 5 s) on familiar:
  - hearth_collect.py here (familiar's lanes), and over ONE ssh each on serialhub, gpu0 and gpu1 (lanes + gate)
    and katana (JP's desktop: registered sessions only, no pane line), in parallel; each host's lines are redacted on that host before they leave it;
  - the plan's /api/flow (one read): each lane's current row (in-progress, else blocked, else needs-jp, else ordered;
    the newest), blocked_since = state_at while the row is blocked;
  - hearth_edges.py in the hearth venv: the broker's per-subject counts as the read-only checker; an edge is the rise of
    a subject's count since the last tick (clamped at 0: the streams keep 7 days, so an expiry can hide an arrival);
  - each lane host's ravens in flight (the collector's `messages`, from raven flights): merged into "messages", one
    per (id, to), oldest first, {id, at, from, to} only; messages_error names a host whose list could not be read;
then writes fleet.json by tmp + rename, mode 0640. Read-only everywhere else; it types nothing.

Usage: hearth_feed.py [--once] [--out FILE] [--every SECONDS]
Seams (tests only): HEARTH_SSH, HEARTH_COLLECT (local command), HEARTH_REMOTE_COLLECT (path on the remote host),
HEARTH_EDGES (command), HEARTH_FLOW_JSON (a file instead of the plan), HEARTH_REGISTRY, HEARTH_HOSTS.
"""
import datetime as dt
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from hearth_collect import flight  # noqa: E402  (one shape rule for a raven in flight, on the host and here)
OUT = os.path.expanduser("~/.local/state/hearth/fleet.json")
WINDOW_S, STALE_S = 5, 15
DESKTOP_MAIL = 20       # ravens in flight a desktop may show at once
MODEL_ID = r"claude-(opus|sonnet|haiku|fable|mythos)-[0-9]{1,2}(-[0-9]{1,2})?"      # what the collector's MODEL can give
LANE_HOSTS = ("familiar", "serialhub", "gpu0", "gpu1", "katana")
DESKTOPS = ("katana",)      # a person's own machine: only registered sessions, never a pane line (Flow d57dbe69)
HOSTS = LANE_HOSTS
GATE_HOSTS = ("serialhub", "gpu0", "gpu1")
ORDER = {"in-progress": 0, "blocked": 1, "needs-jp": 2, "ordered": 3}
OPEN = set(ORDER)


def now_iso():
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def registry(path=None):
    """agents.yaml -> {id: {host, teams, mailbox}}, {alias or id: id}."""
    import yaml
    path = path or os.environ.get("HEARTH_REGISTRY", os.path.expanduser("~/Projects/raven/agents.yaml"))
    with open(path, encoding="utf-8") as f:
        agents = (yaml.safe_load(f) or {}).get("agents") or {}
    info, names = {}, {}
    for aid, a in agents.items():
        a = a or {}
        info[aid] = {"host": a.get("host"), "teams": list(a.get("teams") or []), "mailbox": a.get("mailbox") or aid}
        names[aid] = aid
        for al in a.get("aliases") or []:
            names.setdefault(al, aid)
    names.setdefault("spire", "sen")
    names.setdefault("ember", "squire")      # Squire's tmux session on katana (raven's wake target there)
    return info, names


def raven_who(r):
    """A lane's last raven as served: its sender and time, never its words or subject (Sen 12-26 18:3x: "no raven text
    on a page without a login; redaction is not a login"). Kept here too for a host still running an older collector."""
    return {"at": r.get("at"), "from": r.get("from")} if isinstance(r, dict) else None


def shaped(v, rx):
    return v if isinstance(v, str) and re.fullmatch(rx, v) else None


def recent(v):
    """A time a desktop gives, parsed and written anew: within the last 31 days (or a day ahead), else None."""
    try:
        t = dt.datetime.fromisoformat(v).astimezone()
        return t.isoformat(timespec="seconds") if -31 * 86400 < t.timestamp() - time.time() < 86400 else None
    except (TypeError, ValueError, OverflowError):
        return None


def opaque(mid):
    """A raven's id as a digest in the same shape: enough to tell two apart, and nobody's choice of letters."""
    return "0" + "".join("0123456789ABCDEFGHJKMNPQRSTVWXYZ"[b % 32] for b in hashlib.sha256(mid.encode()).digest()[:25])


def senders(got, names):
    """Who a desktop may name as a sender: the registry's agents and aliases, and the lanes the other hosts showed this
    tick (a lane needs no registry row). Never a name only the desktop itself gives."""
    out = set(names)
    for h, (d, _) in got.items():
        lanes = d.get("lanes") if h not in DESKTOPS and isinstance(d, dict) else None
        out |= {ln["name"] for ln in (lanes if isinstance(lanes, list) else []) if isinstance(ln, dict) and isinstance(ln.get("name"), str)}
    return out


def desktop_doc(host, data, info, known):
    """A desktop's document, held to the promise here too, whatever the collector there sent: agents the registry has on
    that host, each value only in its own shape, no pane line, no text of the collector's (oracle 820 K1)."""
    lanes = []
    for ln in data.get("lanes") if isinstance(data.get("lanes"), list) else []:
        name = ln.get("name") if isinstance(ln, dict) else None
        if not isinstance(name, str) or info.get(name, {}).get("host") != host or name in [x["name"] for x in lanes]:
            continue
        r = raven_who(ln.get("raven_last")) or {}
        at, frm = recent(r.get("at")), shaped(r.get("from"), r"[A-Za-z0-9._@-]{1,130}")
        who, _, at_host = (frm or "").partition("@")
        frm = None if who not in known else frm if at_host in HOSTS else who      # both halves are the desktop's own words
        ctx = ln.get("ctx_pct")
        lanes.append({"name": name, "host": host, "pane": shaped(ln.get("pane"), r"%[0-9]{1,6}"), "lines": [], "redactions": 0,
                      "model": shaped(ln.get("model"), MODEL_ID), "ctx_pct": ctx if type(ctx) is int and 0 <= ctx <= 100 else None,
                      "state": shaped(ln.get("state"), "busy|idle|dialog|walled") or "unknown",
                      "raven_last": {"at": at, "from": frm} if at and frm else None,
                      "error": "collector error" if ln.get("error") or data.get("errors") else None})
    mail = [m for m in map(flight, data["messages"] if isinstance(data.get("messages"), list) else []) if m
            and m["from"].partition("@")[0] in known and info.get(m["to"].partition("@")[0], {}).get("host") == host]
    mail = [dict(m, id=opaque(m["id"]), at=recent(m["at"])) for m in mail if recent(m["at"])][-DESKTOP_MAIL:]
    return {"sampled_at": recent(data.get("sampled_at")), "lanes": lanes, "gate": [], "errors": [],
            "messages": mail, "messages_error": "flights: error" if data.get("messages_error") else None}


def collect_cmd(host, info, names):
    maps = []
    for sess, aid in sorted(names.items()):
        if info.get(aid, {}).get("host") == host:
            maps += ["--map", f"{sess}={aid}:{info[aid]['mailbox']}"]
    lanes = host in LANE_HOSTS
    args = ["--host", host] + ([] if lanes else ["--no-lanes"]) + (maps if lanes else []) + (["--registered-only"] if host in DESKTOPS else [])
    if host == "familiar":
        return shlex.split(os.environ.get("HEARTH_COLLECT", f"python3 -I {HERE}/hearth_collect.py")) + args
    remote = os.environ.get("HEARTH_REMOTE_COLLECT", "~/Projects/dreamteam/scripts/hearth/hearth_collect.py")
    ssh = shlex.split(os.environ.get("HEARTH_SSH", "ssh -o BatchMode=yes -o ConnectTimeout=4"))
    return ssh + [host, "python3 -I " + remote + " " + " ".join(shlex.quote(a) for a in args)]


def run_json(cmd, timeout):
    try:
        p = subprocess.run(cmd, capture_output=True, timeout=timeout)
        data = json.loads(p.stdout.decode("utf-8", "replace"))
        return data if isinstance(data, dict) else None, None if isinstance(data, dict) else "not an object"
    except subprocess.TimeoutExpired:
        return None, "timed out"
    except (ValueError, OSError) as e:
        return None, type(e).__name__


def flow_rows():
    src = os.environ.get("HEARTH_FLOW_JSON")
    if src:
        with open(src, encoding="utf-8") as f:
            return json.load(f).get("rows") or []
    url = "http://127.0.0.1:7810"
    try:
        with open(os.path.expanduser("~/.config/plan-realm-watch/plan-url"), encoding="utf-8") as f:
            url = f.read().strip() or url
    except OSError:
        pass
    with open(os.path.expanduser("~/Projects/plan.realm.watch/data/ask.key"), encoding="utf-8") as f:
        key = f.read().strip()
    req = urllib.request.Request(url.rstrip("/") + "/api/flow?limit=500", headers={"X-Ask-Key": key})
    with urllib.request.urlopen(req, timeout=4) as r:
        return json.load(r).get("rows") or []


def ts_iso(v):
    return dt.datetime.fromtimestamp(float(v)).astimezone().isoformat(timespec="seconds") if v else None


def flow_for(rows, lane):
    mine = [r for r in rows if r.get("lane") == lane and r.get("state") in OPEN]
    if not mine:
        return None
    r = min(mine, key=lambda r: (ORDER[r["state"]], -(r.get("updated_at") or 0)))
    cp = None
    if r.get("last_checkpoint_at") and r.get("last_line"):
        cp = {"at": ts_iso(r["last_checkpoint_at"]), "text": str(r["last_line"])[:300]}
    return {"row": r.get("id"), "title": str(r.get("what") or "")[:120], "status": r["state"], "last_checkpoint": cp,
            "blocked_since": ts_iso(r.get("state_at")) if r["state"] == "blocked" else None}


def pick_gate(units):
    """Oldest holding unit, else the oldest queued; queued = the others."""
    if not units:
        return None
    best = sorted(units, key=lambda u: (not u["holding"], u.get("since") or ""))[0]
    return {"host": best["host"], "unit": best["unit"], "since": best.get("since"), "class": best.get("class"),
            "holding": bool(best["holding"]), "queued": len(units) - 1}


def edge_deltas(prev, cur, info):
    """Per-subject count rises -> (edges, host_edges). Subjects: raven.inbox.TO.from.FROM, raven.team.T.from.FROM."""
    edges, hosts = {}, {}
    for subj, n in cur.items():
        d = n - prev.get(subj, n)
        if d <= 0:
            continue
        p = subj.split(".")
        if len(p) != 5 or p[0] != "raven" or p[3] != "from":
            continue
        frm = p[4]
        fh = info.get(frm, {}).get("host")
        if p[1] == "inbox":
            to = p[2]
            edges[(frm, to)] = edges.get((frm, to), 0) + d
            th = [info.get(to, {}).get("host")]
        elif p[1] == "team":
            to = "team:" + p[2]
            edges[(frm, to)] = edges.get((frm, to), 0) + d
            th = sorted({a["host"] for a in info.values() if p[2] in a["teams"] and a.get("host")})
        else:
            continue
        for h in th:
            if fh and h:
                hosts[(fh, h)] = hosts.get((fh, h), 0) + d
    return ([{"from": f, "to": t, "count": c} for (f, t), c in sorted(edges.items())],
            [{"from": f, "to": t, "count": c} for (f, t), c in sorted(hosts.items())])


FLIGHT_ERR = re.compile(r"flights: [A-Za-z0-9 ()]{1,80}")    # hearth_collect.flights()'s error lines, nothing else


def flight_at(m):
    try:
        return dt.datetime.fromisoformat(m["at"].replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def merge_messages(got, hosts):
    """Each host's ravens in flight -> (fleet.json "messages", messages_error or None): one per (id, to), whichever host
    saw it (a host lists only its own agents' mail, so a repeat is the same delivery), oldest first; every item
    re-shaped to {id, at, from, to} here too, so an older or odd collector cannot put another key on the page. The
    host half of from and to stays only for a host in the feed's list; any other is the bare agent name, and the
    message still counts (787 L2, Sen 03:3x)."""
    known = set(hosts)

    def who(w):
        name, _, host = w.partition("@")
        return w if host in known else name

    seen, msgs, errs = set(), [], []
    for h in hosts:
        data = got[h][0]
        if not isinstance(data, dict):
            continue
        items = data.get("messages")
        for m in items if isinstance(items, list) else []:      # an odd doc never stops the tick (787 r1 M1)
            f = flight(m)
            if f and (f["id"], f["to"]) not in seen:
                seen.add((f["id"], f["to"]))
                msgs.append(dict(f, **{"from": who(f["from"]), "to": who(f["to"])}))
        e = data.get("messages_error")
        if e:
            # only the collector's own vocabulary reaches the page; any other text is one fixed line (787 r1 Info)
            errs.append(f"{h}: {e if isinstance(e, str) and FLIGHT_ERR.fullmatch(e) else 'flights: unreadable error'}")
    msgs.sort(key=lambda m: (flight_at(m), m["id"], m["to"]))
    return msgs, ("; ".join(errs) or None)


class Feed:
    def __init__(self):
        self.prev_subjects = None
        self.seen = {}        # host -> the lanes last read there (name, pane), re-emitted while it is unreachable

    def tick(self):
        info, names = registry()
        hosts = os.environ.get("HEARTH_HOSTS", ",".join(HOSTS)).split(",")
        with ThreadPoolExecutor(len(hosts) + 1) as ex:
            futs = {h: ex.submit(run_json, collect_cmd(h, info, names), 4 if h == "familiar" else 6) for h in hosts}
            efut = ex.submit(run_json, shlex.split(os.environ.get(
                "HEARTH_EDGES", os.path.expanduser("~/.local/share/hearth/venv/bin/python") + f" -I {HERE}/hearth_edges.py")), 9)
            try:
                rows, ferr = flow_rows(), None
            except Exception as e:
                rows, ferr = [], f"flow: {type(e).__name__}"
            got = {h: f.result() for h, f in futs.items()}
            known = senders(got, names)
            got = {h: (desktop_doc(h, d, info, known) if d is not None and h in DESKTOPS else d, e) for h, (d, e) in got.items()}
            edata, eerr = efut.result()
        out_hosts, lanes, units = [], [], {}
        for h in hosts:
            data, err = got[h]
            out_hosts.append({"name": h, "reachable": data is not None, "sampled_at": data.get("sampled_at") if data else None})
            if not data:
                for name, pane in self.seen.get(h, []):
                    lanes.append({"name": name, "host": h, "pane": pane, "model": None, "ctx_pct": None,
                                  "state": "unknown", "lines": [], "redactions": 0, "raven_last": None,
                                  "error": "host unreachable" + (f" ({err})" if err else "")})
                continue
            if h in LANE_HOSTS:
                self.seen[h] = [(ln.get("name"), ln.get("pane")) for ln in data.get("lanes") or []]
            if h in GATE_HOSTS:
                for u in data.get("gate") or []:
                    units.setdefault(u["lane"], []).append({**u, "host": h})
            for ln in data.get("lanes") or []:
                ln = {k: ln.get(k) for k in ("name", "host", "pane", "model", "ctx_pct", "state", "lines", "redactions",
                                             "raven_last", "error")}
                ln["raven_last"] = raven_who(ln.get("raven_last"))      # an older collector may still send words
                if data.get("errors") and not ln.get("error"):
                    ln["error"] = "; ".join(data["errors"])[:200]
                lanes.append(ln)
        for ln in lanes:
            ln["flow"] = flow_for(rows, ln["name"])
            ln["gate"] = pick_gate(units.get(ln["name"], []))
            if ferr and not ln.get("error"):
                ln["error"] = ferr
        edges, host_edges = [], []
        if edata and edata.get("ok"):
            cur = edata.get("subjects") or {}
            if self.prev_subjects is not None:
                edges, host_edges = edge_deltas(self.prev_subjects, cur, info)
            self.prev_subjects = cur
        doc = {"schema": "hearth/1", "generated_at": now_iso(), "window_s": WINDOW_S, "stale_after_s": STALE_S,
               "hosts": out_hosts, "lanes": lanes, "edges": edges, "host_edges": host_edges}
        if not (edata and edata.get("ok")):
            doc["edges_error"] = (edata or {}).get("error") or eerr or "edges unavailable"
        doc["messages"], merr = merge_messages(got, hosts)
        if merr:
            doc["messages_error"] = merr
        return doc


def write(doc, out):
    d = os.path.dirname(out)
    os.makedirs(d, mode=0o750, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".fleet.", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(doc, f, ensure_ascii=False, sort_keys=True)
        os.chmod(tmp, 0o640)
        os.replace(tmp, out)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def main(argv):
    once, out, every = False, OUT, float(WINDOW_S)
    args = argv[1:]
    while args:
        a = args.pop(0)
        if a == "--once":
            once = True
        elif a == "--out" and args:
            out = os.path.expanduser(args.pop(0))
        elif a == "--every" and args:
            every = max(1.0, float(args.pop(0)))
        else:
            print(__doc__.strip(), file=sys.stderr)
            return 22
    feed = Feed()
    while True:
        start = time.monotonic()
        write(feed.tick(), out)
        if once:
            return 0
        time.sleep(max(0.0, every - (time.monotonic() - start)))


if __name__ == "__main__":
    sys.exit(main(sys.argv))
