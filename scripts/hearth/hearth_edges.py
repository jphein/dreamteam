#!/usr/bin/env python3
"""hearth edges: per-subject message counts from the raven broker, as the read-only checker (Flow 0e097724).

Prints one JSON object: {"ok": true, "at": RFC 3339, "subjects": {"raven.inbox.<to>.from.<from>": n, ...}} with every
INBOX_* and TEAM_* stream's per-subject counts (STREAM.INFO with subjects_filter; the checker's existing grants, no
bodies), or {"ok": false, "error": "..."}. The counts are what the stream holds now (limits retention, 7 d max age), so
the feed's per-window edge is the rise of a count between two samples (hearth_feed.edge_deltas).

The seed is read by path only (nats-py's nkeys_seed); it never reaches argv, the environment or the output.
Runs in the hearth venv (nats-py 2.17.0, nkeys 0.2.1): ~/.local/share/hearth/venv/bin/python hearth_edges.py
"""
import asyncio
import datetime as dt
import json
import os
import sys

URL = os.environ.get("HEARTH_BROKER_URL", "tls://raven.jphe.in:4222")
SEED = os.path.expanduser(os.environ.get("HEARTH_CHECKER_SEED", "~/.config/raven/checker.nk"))
INBOX_PREFIX = "_INBOX_checker"          # the checker may subscribe here only
PREFIXES = ("INBOX_", "TEAM_")
FILTERS = {"INBOX_": "raven.inbox.>", "TEAM_": "raven.team.>"}
TIMEOUT = float(os.environ.get("HEARTH_EDGES_TIMEOUT", "3"))


async def sample() -> dict:
    import nats  # the venv's; imported here so --help and the tests need no venv

    nc = await nats.connect(URL, nkeys_seed=SEED, inbox_prefix=INBOX_PREFIX, connect_timeout=TIMEOUT,
                            max_reconnect_attempts=0, allow_reconnect=False)
    try:
        js = nc.jsm()
        names = [n for n in await js.streams_info() if n.config.name.startswith(PREFIXES)]
        subjects = {}
        for si in names:
            name = si.config.name
            flt = FILTERS["INBOX_" if name.startswith("INBOX_") else "TEAM_"]
            info = await js.stream_info(name, subjects_filter=flt)
            for subj, n in (info.state.subjects or {}).items():
                subjects[subj] = subjects.get(subj, 0) + int(n)
        return {"ok": True, "at": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
                "streams": len(names), "subjects": subjects}
    finally:
        await nc.close()


def main(argv) -> int:
    if len(argv) > 1:
        print(__doc__.strip(), file=sys.stderr)
        return 22
    try:
        out = asyncio.run(asyncio.wait_for(sample(), TIMEOUT * 3))
    except Exception as e:  # one line, never a trace (a trace could quote config)
        out = {"ok": False, "error": f"{type(e).__name__}: {str(e)[:200]}"}
    print(json.dumps(out, sort_keys=True))
    return 0 if out.get("ok") else 3


if __name__ == "__main__":
    sys.exit(main(sys.argv))
