#!/usr/bin/env python3
"""dreamteam GPU fleet: the inventory, the claims ledger, windows, admission math, the board, and the
launch guard's decision. Spec: docs/superpowers/specs/2026-09-29-gpu-fleet-design.md.

Called by scripts/gpu.sh (the `dreamteam gpu` front door) and scripts/gpu-guard.sh (the PreToolUse
hook). Identity comes in as DREAMTEAM_AGENT_ID, which the bash callers compute with lib/agent-id.sh:
the ancestry walk lives in ONE place, so two copies cannot drift. Empty = an orchestrator or JP.

Env seams (tests): DREAMTEAM_GPU_FLEET (inventory), DREAMTEAM_GPU_STATE (ledger dir), DREAMTEAM_CONFIG,
DREAMTEAM_GPU_NOW (epoch seconds), DREAMTEAM_GPU_SSH (the ssh binary), DREAMTEAM_GPU_LOCAL_HOST.
"""
from __future__ import annotations

import argparse
from collections import Counter
import contextlib
import fcntl
import fnmatch
import hashlib
import json
import math
import os
import re
import select
import shlex
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gpu_detect  # noqa: E402  (the launch parser, beside this file)

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
REFUSED, NOPERM, USAGE = 75, 77, 2


# ── paths, config, time ───────────────────────────────────────────────────────────────────────────

def fleet_path() -> str:
    return os.environ.get("DREAMTEAM_GPU_FLEET") or os.path.join(ROOT, "gpu", "fleet.json")


def state_dir() -> str:
    return os.environ.get("DREAMTEAM_GPU_STATE") or os.path.expanduser("~/.claude/state/dreamteam/gpu")


def load_config() -> dict:
    path = os.environ.get("DREAMTEAM_CONFIG") or os.path.join(ROOT, "config.json")
    try:
        with open(path) as f:
            return json.load(f).get("gpu") or {}
    except (OSError, ValueError):
        return {}


def guard_mode(cfg: dict) -> str:
    """warn (the rollout default), enforce, or off. A missing or unreadable config is warn, never off:
    an absent switch is not a disabled guard (the no-poll-guard lesson)."""
    m = str(cfg.get("guard", "warn")).lower()
    return m if m in ("warn", "enforce", "off") else "warn"


def granters(cfg: dict) -> list:
    g = cfg.get("granters")
    return list(g) if isinstance(g, list) else ["nyx*", "morpheus-gems"]


def now() -> float:
    v = os.environ.get("DREAMTEAM_GPU_NOW")
    return float(v) if v else time.time()


def load_fleet() -> dict:
    with open(fleet_path()) as f:
        return json.load(f)


# ── parsing ───────────────────────────────────────────────────────────────────────────────────────

def parse_mb(v) -> int:
    """'2500M', '3G', '1.5G', '4096' (MB) -> MB. The systemd-style units safe_run and guest_run take."""
    s = str(v).strip().upper()
    m = re.fullmatch(r"(\d+(?:\.\d+)?)([KMGT]?)B?", s)
    if not m:
        raise ValueError(f"bad size {v!r} (use e.g. 2500M, 3G, or MB as a number)")
    n, u = float(m.group(1)), m.group(2)
    return int(math.ceil(n * {"": 1, "K": 1 / 1024, "M": 1, "G": 1024, "T": 1024 * 1024}[u]))


def parse_until(s: str, t0: float) -> float:
    """'2h', '90m', '1d', '18:00' (next occurrence, local), '2026-09-29T18:00' -> epoch seconds."""
    s = s.strip()
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*([mhd])", s)
    if m:
        return t0 + float(m.group(1)) * {"m": 60, "h": 3600, "d": 86400}[m.group(2)]
    m = re.fullmatch(r"(\d{1,2}):(\d{2})", s)
    if m:
        lt = time.localtime(t0)
        target = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, int(m.group(1)), int(m.group(2)), 0, 0, 0, -1))
        return target if target > t0 else target + 86400
    for fmt in ("%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M", "%Y-%m-%dT%H:%M:%S"):
        with contextlib.suppress(ValueError):
            return time.mktime(time.strptime(s, fmt))
    raise ValueError(f"bad --until {s!r} (use 2h, 90m, 18:00 or 2026-09-29T18:00)")


def window_open(spec: str, t: float) -> bool:
    """'always', 'never', or 'HH:MM-HH:MM' in local time; a window may cross midnight."""
    spec = (spec or "always").strip().lower()
    if spec == "always":
        return True
    if spec == "never":
        return False
    m = re.fullmatch(r"(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})", spec)
    if not m or int(m.group(1)) > 23 or int(m.group(3)) > 23 or int(m.group(2)) > 59 or int(m.group(4)) > 59:
        raise ValueError(f"bad window {spec!r} (use HH:MM-HH:MM with hours 00-23, always or never)")
    lt = time.localtime(t)
    cur = lt.tm_hour * 60 + lt.tm_min
    a = int(m.group(1)) * 60 + int(m.group(2))
    b = int(m.group(3)) * 60 + int(m.group(4))
    return a <= cur < b if a < b else (cur >= a or cur < b)


def cap_mb(peak_mb: float, grows: bool, fleet: dict) -> int:
    d = fleet.get("defaults", {})
    return int(math.ceil(peak_mb * (d.get("grows_margin", 1.5) if grows else d.get("cap_margin", 1.2))))


def fmt_t(t: float | None) -> str:
    return time.strftime("%a %H:%M", time.localtime(t)) if t else "-"


# ── identity ──────────────────────────────────────────────────────────────────────────────────────

def caller() -> str:
    """name@team for a teammate, '' for an orchestrator or JP (computed by lib/agent-id.sh)."""
    return os.environ.get("DREAMTEAM_AGENT_ID", "").strip()


def lane_of(agent_id: str) -> str:
    return agent_id.split("@", 1)[0] if agent_id else ""


def is_granter(agent_id: str, cfg: dict) -> bool:
    if not agent_id:
        return True  # an orchestrator session or JP's own shell
    lane = lane_of(agent_id)
    return any(fnmatch.fnmatch(lane, p) for p in granters(cfg))


# ── the ledger ────────────────────────────────────────────────────────────────────────────────────

class Ledger:
    """claims.json under an exclusive flock; written atomically (tmp + rename).

    claims: {claim_id: claim}, claim_id = "<card>#<lane>#<from>". Several claims may share a card (GEMS runs
    two lanes' jobs on gpu0's one card) and a claim may start later (--from: the schedule's handoffs). A v1.0
    ledger keyed by card is migrated on read."""

    def __init__(self, write: bool = False):
        self.dir, self.write = state_dir(), write
        self.path = os.path.join(self.dir, "claims.json")

    def __enter__(self):
        os.makedirs(self.dir, exist_ok=True)
        self._lock = open(os.path.join(self.dir, "claims.lock"), "a+")
        fcntl.flock(self._lock, fcntl.LOCK_EX if self.write else fcntl.LOCK_SH)
        try:
            with open(self.path) as f:
                self.data = json.load(f)
        except (OSError, ValueError):
            self.data = {}
        self.data.setdefault("claims", {})
        self.data.setdefault("windows", {})
        self.data.setdefault("history", [])
        cl = self.data["claims"]
        if cl and all("#" not in k for k in cl):  # v1.0: {card: claim}
            self.data["claims"] = {}
            for v in cl.values():
                if isinstance(v, dict) and v.get("card"):
                    v.setdefault("from", v.get("since", 0))
                    self.data["claims"][claim_key(v)] = v
        return self

    def __exit__(self, exc_type, *_):
        try:
            if self.write and exc_type is None:
                tmp = self.path + ".tmp"
                with open(tmp, "w") as f:
                    json.dump(self.data, f, indent=1, sort_keys=True)
                os.replace(tmp, self.path)
        finally:
            fcntl.flock(self._lock, fcntl.LOCK_UN)
            self._lock.close()
        return False

    def live(self, t: float) -> dict:
        return {k: v for k, v in self.data["claims"].items() if _start(v) <= t < v.get("until", 0)}

    def overlapping(self, t0: float, t1: float) -> dict:
        return {k: v for k, v in self.data["claims"].items() if _start(v) < t1 and v.get("until", 0) > t0}

    def upcoming(self, t: float) -> dict:
        return {k: v for k, v in self.data["claims"].items() if _start(v) > t}

    def log(self, event: str, **kw):
        self.data["history"].append({"ts": now(), "event": event, **kw})
        self.data["history"] = self.data["history"][-500:]


def _start(c: dict) -> float:
    return c.get("from", c.get("since", 0))


def claim_key(c: dict) -> str:
    return f"{c['card']}#{c['lane']}#{int(_start(c))}"


def fmt_span(c: dict) -> str:
    return (f"from {fmt_t(_start(c))} " if _start(c) > now() else "") + f"until {fmt_t(c.get('until'))}"


# ── admission ─────────────────────────────────────────────────────────────────────────────────────

class Refused(Exception):
    """An admission or permission refusal; .code is the exit code."""

    def __init__(self, msg: str, code: int = REFUSED):
        super().__init__(msg)
        self.code = code


def card_of(fleet: dict, card: str) -> dict:
    c = fleet["cards"].get(card)
    if not c:
        raise Refused(f"unknown card {card!r}; cards: {', '.join(sorted(fleet['cards']))}", USAGE)
    return c


def eff_peak(c: dict, fleet: dict) -> int:
    """The peak the pair rule sums: the measured full-run peak, x1.5 when it grows with run length (rule 3
    amendment). Raw, not the x1.2 cap: 'apply drift's rule to its full-run peak (2 x peak + 1.5 <= 10.2,
    no margin needed)' (STAGE3.md, 00:27)."""
    return int(math.ceil(c["peak_ram_mb"] * (fleet.get("defaults", {}).get("grows_margin", 1.5) if c.get("grows") else 1)))


def eff_vram(c: dict, fleet: dict) -> int:
    """VRAM the card sum counts: the measured peak, x1.5 when the job grows with run length (rule 3)."""
    return int(math.ceil(c.get("peak_vram_mib", 0) * (fleet.get("defaults", {}).get("grows_margin", 1.5) if c.get("grows") else 1)))



def lane_footprint(fleet: dict, host: str) -> tuple:
    """(MB, line): the live RSS of the claude sessions and their children on a host that also runs lanes (#241, Sen
    2026-11-17 option b). The lane floor keeps a lane from starting beside a pair; this keeps a pair from being admitted
    beside a running lane, which the fixed pair limit never saw. UNREADABLE REFUSES (xreview #256 r1 item 1): an
    asleep host runs no job anyway (wake it, then claim); an older probe without the LANE line is an update to make;
    a failed sampler (LANE,ERR) is not a measured zero (LANE,OK,0). Hosts without "lanes" in fleet.json: nothing."""
    h = fleet["hosts"][host]
    if not h.get("lanes"):
        return 0, ""
    p = probe(fleet, host)
    if not p.get("reachable"):
        raise Refused(f"{host} lane footprint: unreadable (asleep?): an asleep host runs no job anyway; wake it "
                      f"(realm wol wake {host}), then claim")
    if p.get("lane_err"):
        raise Refused(f"{host} lane footprint: ps failed on the host (LANE,ERR), and a failure is not a measured "
                      f"zero; check the host, then claim")
    if p.get("resv_err"):
        raise Refused(f"{host} lane footprint: the reservations could not be read on the host (RESV,ERR: a listing, "
                      f"a file or a value failed), and a failure is not a zero; check ~/.local/state/dreamteam/"
                      f"reservations there, then claim")
    if "lane_mb" not in p or "resv_mb" not in p:
        raise Refused(f"{host} lane footprint: the probe has no {'LANE' if 'lane_mb' not in p else 'RESV'} line (an "
                      f"older dreamteam on {host}?); update it, then claim")
    # + the reservations (scripts/reservation.sh LIFECYCLE): lanes mem-gate admitted under the host lock. An unstarted
    # reservation is PLANNED and counts its MB for 90 s (then it is a tombstone, not counted); a started one is TRACKED,
    # 0 MB, because the lane's memory is already in the LANE line (its record stays until SubagentStop, never by time)
    total = p["lane_mb"] + p["resv_mb"]
    return total, (f"{host} lane footprint: {total} MB = {p['lane_mb']} MB live (claude sessions and their children) "
                   f"+ reserved {p['resv_mb']} MB (lanes admitted, not yet running), subtracted from the pair limit "
                   f"(#241, #256)")

def host_budget(fleet: dict, host: str, claims: list, add: dict | None = None, lane: tuple | None = None) -> list:
    """The host-level arithmetic over claims that overlap in time, as lines. Raises Refused when it fails."""
    h = fleet["hosts"][host]
    b = h.get("budget", {})
    on_host = list(claims) + ([add] if add is not None else [])
    lines = []
    solo = [c for c in on_host if c.get("solo")]
    if solo and len(on_host) > 1:
        raise Refused(f"{host}: {solo[0]['lane']} holds a SOLO claim on {solo[0]['card']} (an unmeasured peak runs "
                      f"alone on its host until measured)")
    form = h.get("launch_form")
    if form == "remote":
        lim = b.get("pair_limit_mib", h["ram_mb"] - 512)
        margin = b.get("pair_margin_mib", 1536)
        lane_mb, lane_line = lane or (0, "")
        if lane_line:
            lines.append(lane_line)
        eff_lim = lim - lane_mb
        peaks = [(c["lane"], eff_peak(c, fleet)) for c in on_host]
        need = sum(p for _, p in peaks) + margin
        lines.append(f"{host} pair rule: peaks {' + '.join(f'{p} ({l})' for l, p in peaks) or '0'} + {margin} margin"
                     f" = {need} MB <= limit {lim} MB" + (f" - lane footprint {lane_mb} MB = {eff_lim} MB" if lane_mb else ""))
        if need > eff_lim:
            raise Refused(lines[-1].replace("<=", ">") + " (FAMILIAR-RULES rule 7, keyed to the host's idle MemAvailable)")
    elif form == "guest":
        caps = [cap_mb(c["peak_ram_mb"], c.get("grows", False), fleet) for c in on_host]
        gtot = sum(c.get("peak_vram_mib", 0) for c in on_host)
        lines.append(f"{host} guest budget: RAM caps {sum(caps)} MB <= {b['guest_ram_mb']} MB; "
                     f"GPU {gtot} MiB <= {b['guest_gpu_mib']} MiB")
        if sum(caps) > b["guest_ram_mb"]:
            raise Refused(f"{host} guest budget: RAM caps {sum(caps)} MB > {b['guest_ram_mb']} MB (the sum of every guest "
                          f"scope, not each job alone: reverie's 6G + 8G + 4G stack, 2026-09-28 23:53)")
        if gtot > b["guest_gpu_mib"]:
            raise Refused(f"{host} guest budget: GPU {gtot} MiB > {b['guest_gpu_mib']} MiB")
    elif form == "familiar":
        heavy = [c for c in on_host if cap_mb(c["peak_ram_mb"], c.get("grows", False), fleet) >= 1024]
        mx = b.get("max_heavy_jobs", 1)
        lines.append(f"{host}: heavy jobs {len(heavy)} <= {mx} (rule 2: one heavy job at a time)")
        if len(heavy) > mx:
            raise Refused(f"{host}: {len(heavy)} heavy claims > {mx} ({', '.join(c['lane'] for c in heavy)}): one heavy "
                          f"job at a time (rule 2)")
    return lines


def check_claim(fleet: dict, claims: dict, new: dict, windows: dict, vulkan: bool = False,
                override: str | None = None, lane: tuple | None = None) -> list:
    """Every check a new claim must pass against the claims overlapping it in time. Returns the arithmetic lines,
    or raises Refused. A granter's --override REASON passes a window, exclusivity, solo or host-budget refusal
    (and says so in the lines); nothing overrides the physics: a compute-blocked card, or VRAM."""
    c = card_of(fleet, new["card"])
    lines = []

    def soft(msg: str):
        if not override:
            raise Refused(msg)
        lines.append(f"OVERRIDDEN ({override}): {msg}")

    if not c.get("compute_ok", True) and not vulkan:
        raise Refused(f"{new['card']} ({c['model']}) cannot run compute: {c.get('blocked_by', 'compute_ok is false')}."
                      f" Pass --vulkan for a Vulkan-only job.")
    if vulkan and c.get("caps", {}).get("vulkan") is False:   # a dead card has neither (Flow eb9d9f0e)
        raise Refused(f"{new['card']} ({c['model']}) has no Vulkan: {c.get('blocked_by', 'caps.vulkan is false')}.")
    if new.get("estimate") and not new.get("solo"):
        raise Refused("an estimated peak needs --solo: an unmeasured job runs alone on its host until measured "
                      "(FAMILIAR-RULES rule 7: '46 bands: unmeasured; run it solo first')", USAGE)
    if new["until"] <= new["from"]:
        raise Refused("--until must be after --from", USAGE)
    spec = windows.get(new["card"], {}).get("spec", "always")
    if not window_open(spec, new["from"]):
        soft(f"{new['card']}'s window is {spec!r} and it is closed at {fmt_t(new['from'])}")
    over = [v for v in claims.values() if _start(v) < new["until"] and v.get("until", 0) > new["from"]
            and not (v["card"] == new["card"] and v["lane"] == new["lane"])]  # the lane's own claim is replaced
    on_card = [v for v in over if v["card"] == new["card"]]
    excl = [v for v in on_card if v.get("exclusive")]
    if excl:
        soft(f"{new['card']} is held exclusively by {excl[0]['lane']} {fmt_span(excl[0])} ({excl[0].get('purpose', '')})")
    elif new.get("exclusive") and on_card:
        soft(f"--exclusive, but {new['card']} is shared by {', '.join(v['lane'] for v in on_card)} in that time")
    margin = fleet.get("defaults", {}).get("vram_margin_mib", 1024)
    res = resident_vram(c)
    physical = c["vram_mib"] - res
    tenants = on_card + [new]
    # VRAM that grows with run length counts x1.5 (morpheus-gems rule 3: familiar:0 beside its llama-servers takes a
    # growing job only at <= 4.4 GiB, since x1.5 <= 6.6). The x1.5 IS that job's headroom; the 1 GiB margin covers
    # fixed-shape tenants only, so it is not stacked on top.
    eff = [eff_vram(v, fleet) for v in tenants]
    used = sum(eff)
    fixed = any(not v.get("grows") and v.get("peak_vram_mib", 0) > 0 for v in tenants)
    room = physical - (margin if fixed else 0)
    shared = f" (sharing with {', '.join(v['lane'] for v in on_card)})" if on_card else ""
    lines.append(f"{new['card']} VRAM: {' + '.join(f'{e}' + ('(x1.5)' if v.get('grows') else '') for v, e in zip(tenants, eff))}"
                 f" = {used} MiB <= {c['vram_mib']}" + (f" - {res} resident services" if res else "")
                 + (f" - {margin} margin" if fixed else " (growth x1.5 is the headroom)") + f" = {room} MiB")
    if used > physical:   # the physics: never overridden
        raise Refused(f"{new['card']} VRAM: {used} MiB > {c['vram_mib']}" + (f" - {res} resident services" if res else "")
                      + f" = {physical} MiB: it does not fit on the card at all{shared}")
    if used > room:       # the 1 GiB margin is policy (guest_run's 'free >= cap + 1 GB'): a granter may override it
        soft(lines[-1].replace("<=", ">") + shared)
    on_host = [v for v in over if fleet["cards"].get(v["card"], {}).get("host") == c["host"]]
    try:
        lines += host_budget(fleet, c["host"], on_host, add=new, lane=lane)
    except Refused as e:
        soft(str(e))
    return lines


# ── verbs: claim / release / window / admit ───────────────────────────────────────────────────────

def cmd_claim(a, fleet, cfg) -> int:
    me = caller()
    if not is_granter(me, cfg):
        raise Refused(f"only a granter (the orchestrator, or {', '.join(granters(cfg))}) claims cards; "
                      f"ask your lead: SendMessage \"please claim {a.card} for {lane_of(me)} ...\"", NOPERM)
    t = now()
    start = parse_until(a.from_, t) if a.from_ else t
    new = {"card": a.card, "lane": a.lane, "purpose": a.purpose or "", "since": t, "from": start,
           "until": parse_until(a.until, start), "peak_ram_mb": parse_mb(a.peak_ram), "peak_vram_mib": parse_mb(a.peak_vram),
           "grows": a.grows, "protected": a.protected, "estimate": a.estimate, "solo": a.solo, "exclusive": a.exclusive,
           "override": a.override or None, "by": lane_of(me) or "orchestrator", "jobs": []}
    host = card_of(fleet, a.card)["host"]
    with HostLock(fleet, host), Ledger(write=not a.dry_run) as L:   # the lock spans probe → record (#256 r1 item 3)
        lines = check_claim(fleet, L.data["claims"], new, L.data["windows"], vulkan=a.vulkan, override=a.override,
                            lane=lane_footprint(fleet, host))
        new["cap_mb"] = cap_mb(new["peak_ram_mb"], new["grows"], fleet)
        for ln in lines:
            print("  " + ln)
        span = fmt_span(new)
        if a.dry_run:
            print(f"DRY-RUN: would claim {a.card} for {a.lane} {span}, cap {new['cap_mb']} MB")
            return 0
        replaced = [k for k, v in L.data["claims"].items() if v["card"] == a.card and v["lane"] == a.lane
                    and _start(v) < new["until"] and v.get("until", 0) > new["from"]]
        for k in replaced:
            del L.data["claims"][k]
        L.data["claims"][claim_key(new)] = new
        L.log("claim", card=a.card, lane=a.lane, by=new["by"], start=new["from"], until=new["until"],
              override=new["override"], replaced=len(replaced))
    print(f"claimed {a.card} for {a.lane} {span}: peak {new['peak_ram_mb']} MB RAM (cap {new['cap_mb']} MB"
          f"{', grows x1.5' if a.grows else ''}), {new['peak_vram_mib']} MiB VRAM"
          f"{', exclusive' if a.exclusive else ''}{', OVERRIDE: ' + a.override if a.override else ''}")
    return 0


def _job_alive(job: dict) -> bool:
    """A recorded job is alive while its pid answers on its host (best effort; unknown = alive)."""
    host, pid = job.get("host"), job.get("pid")
    if not pid:
        return False
    try:
        rc = _ssh(host, f"kill -0 {int(pid)} 2>/dev/null", timeout=8).returncode
    except Exception:  # noqa: BLE001: unreachable reads as alive, the safe side for release
        return True
    return rc == 0


def cmd_release(a, fleet, cfg) -> int:
    me = caller()
    t = now()
    with Ledger(write=not a.dry_run) as L:
        mine = {k: v for k, v in L.data["claims"].items() if v["card"] == a.card and v.get("until", 0) > t}
        if not is_granter(me, cfg):
            if a.lane and a.lane != lane_of(me):
                raise Refused(f"only a granter releases another lane's claim ({a.lane})", NOPERM)
            want = lane_of(me)
        else:
            lanes = sorted({v["lane"] for v in mine.values()})
            want = a.lane or (lanes[0] if len(lanes) == 1 else None)
            if want is None and lanes:
                raise Refused(f"{a.card} has claims by {', '.join(lanes)}: name one with --lane", USAGE)
        mine = {k: v for k, v in mine.items() if v["lane"] == want}
        if not mine:
            print(f"{a.card}: no live or upcoming claim for {want or 'anyone'}")
            return 0 if is_granter(me, cfg) else NOPERM
        live = [j for v in mine.values() for j in v.get("jobs", []) if _job_alive(j)]
        if live and not a.force:
            raise Refused(f"{a.card}: {len(live)} job(s) of {want}'s claim still run "
                          f"({', '.join(str(j.get('pid')) for j in live)}); stop them or pass --force")
        if a.dry_run:
            print(f"DRY-RUN: would release {a.card} for {want} ({len(mine)} claim(s))")
            return 0
        for k in mine:
            del L.data["claims"][k]
        L.log("release", card=a.card, lane=want, by=lane_of(me) or "orchestrator", forced=bool(a.force and live))
    print(f"released {a.card} for {want} ({len(mine)} claim(s))")
    return 0


def cmd_window(a, fleet, cfg) -> int:
    me = caller()
    if not is_granter(me, cfg):
        raise Refused("only a granter sets windows", NOPERM)
    card_of(fleet, a.card)
    window_open(a.spec, now())  # validates the spec
    with Ledger(write=not a.dry_run) as L:
        if a.dry_run:
            print(f"DRY-RUN: would set {a.card} window {a.spec!r}")
            return 0
        L.data["windows"][a.card] = {"spec": a.spec.lower(), "note": a.note or "", "by": lane_of(me) or "orchestrator",
                                     "ts": now()}
        L.log("window", card=a.card, spec=a.spec.lower())
    print(f"{a.card} window: {a.spec.lower()} (open now: {window_open(a.spec, now())})")
    return 0


def _peaks_for_run(a, claim: dict, fleet: dict) -> tuple:
    peak = parse_mb(a.peak_ram) if a.peak_ram else claim["peak_ram_mb"]
    grows = bool(a.grows or claim.get("grows"))
    return peak, grows, cap_mb(peak, grows, fleet)


def _authorize_run(a, fleet, cfg, L, t) -> dict:
    me = caller()
    on_card = [v for v in L.live(t).values() if v["card"] == a.card]
    if not on_card:
        raise Refused(f"{a.card} holds no live claim: a granter claims it first "
                      f"(dreamteam gpu claim {a.card} --lane <lane> --until … --peak-ram … --peak-vram …)", NOPERM)
    if me:
        mine = [v for v in on_card if v["lane"] == lane_of(me)]
        if not mine:
            raise Refused(f"{a.card} is held by {', '.join(v['lane'] for v in on_card)}, not {lane_of(me)}", NOPERM)
        claim = mine[0]
    else:
        pick = [v for v in on_card if v["lane"] == a.lane] if a.lane else on_card
        if len(pick) != 1:
            raise Refused(f"{a.card} has claims by {', '.join(v['lane'] for v in on_card)}: name one with --lane", USAGE)
        claim = pick[0]
    spec = L.data["windows"].get(a.card, {}).get("spec", "always")
    if not window_open(spec, t):
        raise Refused(f"{a.card}'s window is {spec!r} and it is closed now")
    return claim


def _recheck_peak(a, fleet, L, t, claim, peak, grows):
    """A run's peak above its claim's re-runs the host budget beside the other claims live now."""
    if peak <= claim["peak_ram_mb"] and grows == bool(claim.get("grows")):
        return []
    host = fleet["cards"][a.card]["host"]
    others = [v for v in L.live(t).values() if claim_key(v) != claim_key(claim)
              and fleet["cards"].get(v["card"], {}).get("host") == host]
    return host_budget(fleet, host, others, add={**claim, "peak_ram_mb": peak, "grows": grows}, lane=lane_footprint(fleet, host))


def resolve_index(fleet: dict, card: str, p: dict | None = None) -> tuple[int, dict | None]:
    """(the CUDA index of CARD now, the probe read). fleet.json's index is a snapshot: CUDA renumbers when a card leaves the
    bus or returns (Flow eb9d9f0e, row 8b5f1d55), so a CUDA card with a pci on a host whose nvidia-smi answers gets the
    index nvidia-smi gives that pci now. A card it does not list is refused (off the bus), never sent to whatever card now
    has its old index. No pci, no CUDA, an unreachable host or no GPU rows: fleet.json's index, as before."""
    c = fleet["cards"][card]
    if not c.get("caps", {}).get("cuda") or not c.get("pci"):
        return c["index"], p
    p = probe(fleet, c["host"]) if p is None else p
    if not p.get("reachable") or not p.get("gpus"):
        return c["index"], p
    idx = p.get("pci_to_idx", {}).get(short_pci(c["pci"]))   # a fleet pci with a domain matches too (dt#803 r1)
    if idx is None:
        raise Refused(f"{card}: nvidia-smi on {c['host']} lists no GPU at {c['pci']} (off the bus? mark it in fleet.json; "
                      f"inventory --check {c['host']} shows what it lists)")
    return idx, p


def live_vram_check(fleet: dict, card: str, peak_vram_mib: int, p: dict | None = None) -> str:
    """Refuse when the card's LIVE free VRAM cannot hold the claim's peak + margin (another process, e.g.
    llama-server on familiar:0, may already hold it). An unreadable card (no nvidia-smi, asleep) passes with
    a note: the claim's static check still ran, and the launcher's preflight is next."""
    c = fleet["cards"][card]
    if not c.get("caps", {}).get("cuda"):
        return f"{card}: live VRAM not readable for {c['arch']} (no nvidia-smi); static check only"
    idx, p = resolve_index(fleet, card, p)
    p = probe(fleet, c["host"]) if p is None else p
    g = p.get("gpus", {}).get(idx) if p.get("reachable") else None
    if not g:
        return f"{card}: live VRAM unreadable ({'asleep' if not p.get('reachable') else 'no nvidia-smi row'}); static check only"
    margin = fleet.get("defaults", {}).get("vram_margin_mib", 1024)
    free = g["total_mib"] - g["used_mib"]
    line = f"{card} live VRAM: free {free} MiB >= peak {peak_vram_mib} + {margin} margin"
    if free < peak_vram_mib + margin:
        holders = "; ".join(f"{x['pid']} {x['used_mib']}MiB {proc_label(x['name'])}"
                            for x in p.get("apps", []) if x.get("index") == idx)
        raise Refused(line.replace(">=", "<") + (f" (in use: {holders})" if holders else ""))
    return line


def cmd_admit(a, fleet, cfg) -> int:
    t = now()
    host = card_of(fleet, a.card)["host"]
    with HostLock(fleet, host), Ledger(write=True) as L:   # the lock spans the peak recheck and the ledger, as in claim (#256 r3 item 6)
        claim = _authorize_run(a, fleet, cfg, L, t)
        peak, grows, cap = _peaks_for_run(a, claim, fleet)
        print(f"  cap: peak {peak} MB x {'1.5 (grows)' if grows else '1.2'} = {cap} MB")
        print("  " + live_vram_check(fleet, a.card, claim.get("peak_vram_mib", 0)))
        for ln in _recheck_peak(a, fleet, L, t, claim, peak, grows):
            print("  " + ln)
        # the admission is on the ledger's history, written while the host lock is still held: the lock order is what
        # makes "admitted" and "recorded" one step (the stub's UNLOCK line counts admits; #280 r1 item 5)
        L.log("admit", card=a.card, lane=claim["lane"], peak=peak, cap=cap, by=caller() or "orchestrator")
    print(f"ADMITTED (static): {a.card} for {claim['lane']}, cap {cap} MB. The launcher re-checks live memory on the host.")
    return 0

# ── the board ─────────────────────────────────────────────────────────────────────────────────────

PROBE = r"""
__RULE__
nvidia-smi --query-gpu=index,pci.bus_id,memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits 2>/dev/null | sed 's/^/GPU,/'
nvidia-smi --query-compute-apps=gpu_bus_id,pid,used_memory,process_name --format=csv,noheader,nounits 2>/dev/null | sed 's/^/APP,/'
awk '/MemAvailable/{a=$2}/SwapTotal/{t=$2}/SwapFree/{f=$2}END{print "MEM,"a","t","f}' /proc/meminfo
d="${DREAMTEAM_RESERVATIONS:-$HOME/.local/state/dreamteam/reservations}"; r=0; ok=1; now=$(date +%s)
if dst=$(stat -c %F -- "$d" 2>&1); then if [ "$dst" != directory ] || ! [ -r "$d" ] || ! [ -x "$d" ]; then ok=0; else for f in "$d"/*; do [ "$f" = "$d/*" ] && break; [ -L "$f" ] && { ok=0; break; }; stat -c %n -- "$f" >/dev/null 2>&1 || { ok=0; break; }; case "$f" in *.tmp) ok=0; break ;; esac; [ -f "$f" ] && [ -r "$f" ] || { ok=0; break; }; one_line "$f" || { ok=0; break; }; read -r mb exp ses typ st rid rag extra < "$f" 2>/dev/null || { ok=0; break; }; record_ok "${mb:-}" "${exp:-}" "${ses:-}" "${typ:-}" "${st:-}" "${rid:--}" "${rag:--}" "${extra:-}" || { ok=0; break; }; case "$f" in *.expired) continue ;; esac; if [ "$st" = 0 ] && [ "$((10#$exp))" -gt "$now" ]; then r=$((r + 10#$mb)); fi; done; [ "$r" -le 1000000 ] || ok=0; fi; else case "$dst" in *"No such file or directory"*) : ;; *) ok=0 ;; esac; fi
if [ "$ok" = 1 ]; then echo "RESV,OK,$r"; else echo "RESV,ERR"; fi
pr="${DREAMTEAM_LANE_PROC_ROOT:-/proc}"
if lane=$(ps -eo pid=,ppid=,rss=,comm= 2>/dev/null) && [ -n "$lane" ]; then { ls -l -- "$pr"/[0-9]*/exe 2>/dev/null | awk -v r="$pr/" '{i=index($0, " -> "); if (!i) next; t=substr($0, i + 4); sub(/ \(deleted\)$/, "", t); m=split(substr($0, 1, i - 1), w, " "); p=w[m]; if (substr(p, 1, length(r)) != r) next; p=substr(p, length(r) + 1); sub(/\/exe$/, "", p); if (p !~ /^[0-9]+$/) next; k="no"; if (t ~ /^\/.*\/claude$/ || t ~ /^\/.*\/claude\/versions\/[0-9]+\.[0-9]+\.[0-9]+$/) k="cc"; else if (t ~ /^\/.*\/node[0-9.]*$/) k="node"; print p, k}' | while read -r p k; do if [ "$k" = node ]; then if tr '\0' '\n' < "$pr/$p/cmdline" 2>/dev/null | grep -qE '/@anthropic-ai/claude-code/cli\.m?js$'; then k=cc; else k=no; fi; fi; echo "@ $p $k"; done; printf '%s\n' "$lane"; } | awk '$1 == "@" {k[$2]=$3; next} {pp[$1]=$2; rss[$1]=$3; c[$1]=$4; n++; id[n]=$1} END{for(i=1;i<=n;i++){q=id[i]; while(q>1 && (q in pp)){cl=(c[q]=="claude"); if (!cl) cl=((q in k) ? (k[q]=="cc") : (c[q] ~ /^[0-9]+\.[0-9]+\.[0-9]+$/)); if(cl){s+=rss[id[i]]; break}; q=pp[q]}}; print "LANE,OK," s+0}'; else echo LANE,ERR; fi
for p in __PATHS__; do printf 'DISK,%s,%s\n' "$p" "$(df -BG --output=avail "$p" 2>/dev/null | tail -1 | tr -dc 0-9)"; done
if [ -n "__PAUSE__" ] && [ -e "__PAUSE__" ]; then echo PAUSE,1; else echo PAUSE,0; fi
"""


def local_host() -> str:
    return os.environ.get("DREAMTEAM_GPU_LOCAL_HOST") or socket.gethostname().split(".")[0]


def _ssh(host: str, script: str, timeout: float = 12):
    if host == local_host() and not os.environ.get("DREAMTEAM_GPU_SSH"):   # a stubbed ssh serves tests for every host
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=timeout)
    ssh = os.environ.get("DREAMTEAM_GPU_SSH", "ssh")
    return subprocess.run([ssh, "-o", "ConnectTimeout=5", "-o", "BatchMode=yes", host, script],
                          capture_output=True, text=True, timeout=timeout)


HOST_LOCK_SCRIPT = ('mkdir -p "$HOME/.local/state/dreamteam" && exec flock -w 5 "$HOME/.local/state/dreamteam/host.lock" '
                    "-c 'echo LOCKED; cat >/dev/null'")


class HostLock:
    """The host-level lock a claim holds from its probe to its record, shared with the lane start on that host
    (scripts/mem-gate.sh takes the same file around its measurement): xreview #256 r1 item 3. Over ssh: flock -w 5 on
    ~/.local/state/dreamteam/host.lock, held by a cat on our pipe until we close it after the record is written. Not
    taken within the wait (a lane is starting there, or the host is unreachable) → Refused: fail closed. Hosts without
    lanes: no lock."""

    def __init__(self, fleet: dict, host: str):
        self.host, self.needed, self.proc, self.rc = host, bool(fleet["hosts"][host].get("lanes")), None, None

    def __enter__(self):
        if not self.needed:
            return self
        if self.host == local_host() and not os.environ.get("DREAMTEAM_GPU_SSH"):
            argv = ["bash", "-c", HOST_LOCK_SCRIPT]
        else:
            argv = [os.environ.get("DREAMTEAM_GPU_SSH", "ssh"), "-o", "ConnectTimeout=5", "-o", "BatchMode=yes",
                    self.host, HOST_LOCK_SCRIPT]
        self.proc = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                     text=True)
        ready, _, _ = select.select([self.proc.stdout], [], [], 12)
        line = self.proc.stdout.readline().strip() if ready else ""
        if line != "LOCKED":
            self._release()
            if self.rc == 255:          # ssh could not reach the host: asleep
                raise Refused(f"{self.host} unreachable (asleep?): an asleep host runs no job anyway; wake it "
                              f"(realm wol wake {self.host}), then claim")
            raise Refused(f"{self.host} host lock not taken within 5 s (a lane is starting there): try again")
        return self

    def _release(self):
        if self.proc is None:
            return
        with contextlib.suppress(OSError):
            self.proc.stdin.close()
        try:
            self.rc = self.proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.rc = self.proc.wait()
        self.proc = None

    def __exit__(self, *_):
        self._release()
        return False


def record_rule() -> str:
    """The ONE record rule, read out of scripts/reservation.sh (the block between its begin and end markers) and
    carried verbatim into the probe: the helper and the probe validate a reservation record with the same functions
    (#289 r3 ruling 5). Unreadable or missing → Refused: the probe never runs without the rule."""
    p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "reservation.sh")
    try:
        with open(p, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        raise Refused(f"the record rule cannot be read from {p} ({e}): no probe without it")
    m = re.search(r"^# --- record rule begin\n.*?^# --- record rule end\n", text, re.S | re.M)
    if not m:
        raise Refused(f"the record rule block is missing from {p}: no probe without it")
    return m.group(0)


def probe_script(fleet: dict, host: str) -> str:
    h = fleet["hosts"][host]
    paths = " ".join(shlex.quote(f["path"]) for f in h.get("disk_floors", [])) or "/"
    pause = (h.get("pause_file") or "").replace("~", "$HOME")
    return PROBE.replace("__RULE__", record_rule().rstrip("\n")).replace("__PATHS__", paths).replace("__PAUSE__", pause)


def cmd_probe_script(a, fleet, cfg) -> int:
    """Print the probe script for a host: the tests run it against a stubbed ps (the sampler, #256 r1 item 5)."""
    print(probe_script(fleet, a.host))
    return 0


def short_pci(bus: str) -> str:
    """nvidia-smi's '00000000:04:00.0' as fleet.json writes it: '04:00.0' (domain dropped, lower case)."""
    b = (bus or "").strip().lower()
    return b.split(":", 1)[1] if b.count(":") == 2 else b


def probe(fleet: dict, host: str) -> dict:
    script = probe_script(fleet, host)
    try:
        r = _ssh(host, script)
    except subprocess.TimeoutExpired:
        return {"host": host, "reachable": False}
    if r.returncode == 255 or (not r.stdout.strip() and r.returncode != 0):
        return {"host": host, "reachable": False}
    out = {"host": host, "reachable": True, "gpus": {}, "apps": [], "disk": {}, "pause": False}
    bus_to_idx = {}
    out["pci_to_idx"] = {}    # "04:00.0" -> the CUDA index nvidia-smi gives that card now (Flow eb9d9f0e)
    for line in r.stdout.splitlines():
        parts = [p.strip() for p in line.split(",")]
        if parts[0] == "GPU" and len(parts) >= 6:
            bus_to_idx[parts[2].lower()] = int(parts[1])
            out["pci_to_idx"][short_pci(parts[2])] = int(parts[1])
            out["gpus"][int(parts[1])] = {"used_mib": int(parts[3]), "total_mib": int(parts[4]), "util": parts[5]}
        elif parts[0] == "APP" and len(parts) >= 5:
            out["apps"].append({"bus": parts[1].lower(), "pid": parts[2], "used_mib": parts[3], "name": parts[4]})
        elif parts[0] == "MEM" and len(parts) >= 4 and parts[1]:
            a, tot, free = (int(x or 0) for x in parts[1:4])
            out["avail_mb"] = a // 1024
            out["swap_pct"] = int(100 * (tot - free) / tot) if tot else 0
        elif parts[0] == "LANE" and len(parts) >= 3 and parts[1] == "OK" and parts[2].isdigit():   # kB (#241)
            out["lane_mb"] = int(parts[2]) // 1024
        elif parts[0] == "LANE":                                       # LANE,ERR: ps failed on the host (#256 r1 item 2)
            out["lane_err"] = True
        elif parts[0] == "RESV" and len(parts) >= 3 and parts[1] == "OK" and parts[2].isdigit():   # MB reserved (#256 r2)
            out["resv_mb"] = int(parts[2])
        elif parts[0] == "RESV":                                       # RESV,ERR: the reservations could not be read (r3 item 5)
            out["resv_err"] = True
        elif parts[0] == "DISK" and len(parts) >= 3:
            out["disk"][parts[1]] = int(parts[2]) if parts[2].isdigit() else None
        elif parts[0] == "PAUSE":
            out["pause"] = parts[1] == "1"
    for app in out["apps"]:
        app["index"] = bus_to_idx.get(app["bus"])
    return out


DESKTOP_APPS = re.compile(r"(gnome|xorg|xwayland|xdg-|mutter|kwin|plasmashell|firefox|chrom|code|electron|ghostty|"
                          r"kitty|alacritty|obs|gsd-|evolution|nautilus|totem|thunderbird|slack|discord|spotify|"
                          r"crashpad|renderD\d+)", re.I)   # the full name: Chromium/Electron GPU procs report their args


def proc_label(name: str) -> str:
    """A GPU process's short name for the board and refusals. Chromium and Electron GPU processes report their whole
    command line to nvidia-smi, so the basename of the full string lands inside an argument
    ('renderD128 --crashpad-handler-pid=…' from --render-node-override=/dev/dri/renderD128)."""
    n = (name or "").strip()
    if not n or n.startswith("["):     # "[Not Found]": a process in another pid namespace, e.g. a container
        return n or "?"
    first = n.split()[0]
    return os.path.basename(first) or first


def unclaimed_use(apps: list, residents: list | None = None) -> list:
    """Compute processes that look like jobs (not the desktop, not a known resident service) holding >= 256 MiB."""
    pats = [re.compile(r["match"]) for r in (residents or []) if r.get("match")]
    out = []
    for x in apps:
        with contextlib.suppress(ValueError):
            if (int(x["used_mib"]) >= 256 and not DESKTOP_APPS.search(x["name"])
                    and not any(pt.search(x["name"]) for pt in pats)):
                out.append(x)
    return out


def resident_vram(card: dict) -> int:
    return sum(int(r.get("vram_mib", 0)) for r in card.get("residents", []))


# ── the guard's status (the board's guard section; spec §5.3) ──────────────────────────────────────

def hook_arrival(root: str = ROOT, needle: str = "gpu-guard") -> float | None:
    """When this plugin checkout's hooks/hooks.json first registered the guard: the first reflog entry that moved
    HEAD to a commit containing the commit that added it. Plugin hooks load at session start, so a session started
    before this never runs the guard. Seam: DREAMTEAM_GPU_HOOK_SINCE (epoch seconds, or "none")."""
    seam = os.environ.get("DREAMTEAM_GPU_HOOK_SINCE")
    if seam:
        return None if seam == "none" else float(seam)

    def git(*args):
        r = subprocess.run(["git", "-C", root, *args], capture_output=True, text=True, timeout=5)
        return r.stdout if r.returncode == 0 else ""
    try:
        first = git("log", "-S" + needle, "--reverse", "--format=%H", "--", "hooks/hooks.json").split()
        if not first:
            return None
        for line in reversed(git("reflog", "--date=unix", "--format=%H %gd").splitlines()):   # oldest first
            sha, _, gd = line.partition(" ")
            m = re.search(r"@\{(\d+)\}", gd)
            if m and subprocess.run(["git", "-C", root, "merge-base", "--is-ancestor", first[0], sha],
                                    capture_output=True, timeout=5).returncode == 0:
                return float(m.group(1))
    except (OSError, subprocess.SubprocessError):
        pass
    return None


def claude_sessions() -> list:
    """Live Claude Code sessions on this machine: [{"pid", "agent", "start"}]. agent is the --agent-id (a lane,
    name@team) or "" (a main or orchestrator session); one row per agent, its earliest process.
    Seam: DREAMTEAM_GPU_SESSIONS (a JSON list of such rows)."""
    seam = os.environ.get("DREAMTEAM_GPU_SESSIONS")
    if seam:
        return json.loads(seam)
    try:
        boot = next(int(ln.split()[1]) for ln in open("/proc/stat") if ln.startswith("btime"))
        hz = os.sysconf("SC_CLK_TCK")
    except (OSError, StopIteration, ValueError):
        return []
    rows = {}
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            argv = [x.decode(errors="replace") for x in open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0") if x]
            stat = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
        except OSError:
            continue
        if not argv or not (re.search(r"/claude/versions/[^/]+$", argv[0]) or os.path.basename(argv[0]) == "claude"):
            continue
        agent = next((argv[i + 1] for i, x in enumerate(argv[:-1]) if x == "--agent-id"), "")
        start = boot + int(stat[19]) / hz
        key = agent or f"pid:{pid}"
        if key not in rows or start < rows[key]["start"]:
            rows[key] = {"pid": int(pid), "agent": agent, "start": start}
    return sorted(rows.values(), key=lambda r: r["start"])


def guard_status(fleet: dict, cfg: dict) -> dict:
    """Mode, the lane sessions the hook cannot reach yet, and today's replay (incremental; gpu_replay.cached)."""
    since = hook_arrival()
    lanes = [r for r in claude_sessions() if "@" in (r.get("agent") or "")]
    unguarded = [r for r in lanes if since is None or r["start"] < since]
    out = {"mode": guard_mode(cfg), "hook_since": since, "lane_sessions": len(lanes),
           "unguarded": [{"agent": r["agent"], "start": r["start"], "pid": r["pid"]} for r in unguarded]}
    t0 = time.mktime(time.localtime(now())[:3] + (0, 0, 0, 0, 0, -1))     # local midnight today
    try:
        import gpu_replay
        st = gpu_replay.cached(ROOT, fleet, decide, t0, os.environ.get("DREAMTEAM_GPU_PROJECTS")
                               or os.path.expanduser("~/.claude/projects"), state_dir())
        out["replay"] = {"since": t0, "calls": st["calls"], "blocks": st["launches"], "misses": st["misses"],
                         "by_lane": dict(Counter(x["lane"] for x in st["launches"]).most_common())}
    except Exception as e:                              # the board must never fail on its guard section
        out["replay"] = {"error": f"{type(e).__name__}: {e}"}
    return out


def board_data(fleet: dict, cfg: dict | None = None) -> dict:
    t = now()
    with Ledger() as L:
        live, upcoming, windows = L.live(t), L.upcoming(t), dict(L.data["windows"])
    from concurrent.futures import ThreadPoolExecutor  # lazy: the guard path never pays ~14 ms for it
    with ThreadPoolExecutor(max_workers=len(fleet["hosts"]) + 1) as ex:
        guard = ex.submit(guard_status, fleet, cfg if cfg is not None else load_config())   # beside the probes
        probes = dict(zip(fleet["hosts"], ex.map(lambda h: probe(fleet, h), fleet["hosts"])))
        guard = guard.result()
    cards = []
    for cid, c in fleet["cards"].items():
        p = probes.get(c["host"], {})
        try:
            idx = resolve_index(fleet, cid, p)[0] if p else c["index"]
        except Refused:
            idx = None   # nvidia-smi lists no GPU at its pci: no numbers, never another card's (row 8b5f1d55)
        g = p.get("gpus", {}).get(idx) if c.get("caps", {}).get("cuda") and idx is not None else None
        holders = sorted((v for v in live.values() if v["card"] == cid), key=lambda v: v["until"])
        nxt = sorted((v for v in upcoming.values() if v["card"] == cid), key=_start)
        spec = windows.get(cid, {}).get("spec", "always")
        apps = [x for x in p.get("apps", []) if x.get("index") == idx] if g else []
        cards.append({
            "card": cid, "model": c["model"], "vram_mib": c["vram_mib"], "compute_ok": c.get("compute_ok", True),
            "holders": [{"lane": v["lane"], "until": v["until"], "purpose": v.get("purpose"), "exclusive": bool(v.get("exclusive")),
                         "cap_mb": cap_mb(v["peak_ram_mb"], v.get("grows", False), fleet),
                         "peak_vram_mib": v.get("peak_vram_mib", 0), "override": v.get("override")} for v in holders],
            "next": [{"lane": v["lane"], "from": _start(v), "until": v["until"]} for v in nxt[:3]],
            "window": spec, "window_open": window_open(spec, t),
            "used_mib": g["used_mib"] if g else None, "apps": apps, "host_reachable": p.get("reachable", False),
            "cuda_index": idx if c.get("caps", {}).get("cuda") else None,
            "unclaimed_use": [] if holders else unclaimed_use(apps, c.get("residents")),
            "resident_mib": resident_vram(c)})
    hosts = {h: {k: v for k, v in p.items() if k in ("reachable", "avail_mb", "swap_pct", "disk", "pause")}
             for h, p in probes.items()}
    return {"ts": t, "cards": cards, "hosts": hosts, "guard": guard}

def cmd_board(a, fleet, cfg) -> int:
    d = board_data(fleet, cfg)
    if a.json:
        print(json.dumps(d, indent=1, sort_keys=True))
        return 0
    print(f"GPU fleet, {fmt_t(d['ts'])} (guard: {guard_mode(cfg)})")
    for c in d["cards"]:
        state = "asleep" if not c["host_reachable"] else (f"{c['used_mib']}/{c['vram_mib']} MiB" if c["used_mib"] is not None
                                                           else ("compute blocked" if not c["compute_ok"] else "-"))
        if c["holders"]:
            who = " + ".join(f"{h['lane']}{' (excl)' if h['exclusive'] else ''} until {fmt_t(h['until'])}"
                             f" cap {h['cap_mb']} MB" for h in c["holders"])
        else:
            who = "IN USE, NO CLAIM" if c.get("unclaimed_use") else "free"
        nxt = "; next " + ", ".join(f"{n['lane']} {fmt_t(n['from'])}" for n in c["next"]) if c["next"] else ""
        win = "" if c["window"] == "always" else f"  window {c['window']} ({'open' if c['window_open'] else 'closed'})"
        apps = sorted(c["apps"], key=lambda x: -int(x["used_mib"]) if str(x["used_mib"]).isdigit() else 0)
        jobs = "; ".join(f"{x['pid']} {x['used_mib']}MiB {proc_label(x['name'])}" for x in apps[:3])
        if len(apps) > 3:
            jobs += f"; +{len(apps) - 3} more"
        print(f"  {c['card']:<14} {c['model'][:26]:<26} {state:<18} {who}{nxt}{win}" + (f"  [{jobs}]" if jobs else ""))
    for h, s in d["hosts"].items():
        if not s.get("reachable"):
            print(f"  {h:<9} asleep or unreachable (the board never wakes a host)")
            continue
        disk = " ".join(f"{p} {g}G" for p, g in s.get("disk", {}).items())
        print(f"  {h:<9} RAM available {s.get('avail_mb', '?')} MB · swap {s.get('swap_pct', '?')}% · {disk}"
              f"{' · PAUSED' if s.get('pause') else ''}")
    print_guard(d["guard"], every=getattr(a, "guard", False))
    return 0


def print_guard(gd: dict, every: bool = False, recent: int = 10) -> None:
    since = gd.get("hook_since")
    un = gd.get("unguarded", [])
    head = (f"hook in this checkout since {time.strftime('%m-%d %H:%M', time.localtime(since))}" if since
            else "hook arrival unknown (not a git checkout?): every lane counted as unguarded")
    print(f"  guard     {gd.get('mode')} · {head} · {len(un)} of {gd.get('lane_sessions', 0)} lane sessions unguarded"
          + (" (started before it; guarded once respawned):" if un else ""))
    if un:
        names = [f"{r['agent'].split('@')[0]} {time.strftime('%m-%d %H:%M', time.localtime(r['start']))}" for r in un]
        for k in range(0, len(names), 5):
            print("            " + ", ".join(names[k:k + 5]))
    rp = gd.get("replay") or {}
    if "error" in rp:
        print(f"            replay unavailable: {rp['error']}")
        return
    blocks = rp.get("blocks", [])
    lanes = ", ".join(f"{k} {v}" for k, v in (rp.get("by_lane") or {}).items())
    print(f"            would-blocks since {time.strftime('%H:%M', time.localtime(rp.get('since', 0)))} "
          f"(replay of {rp.get('calls', 0)} lane calls, claims at the time): {len(blocks)}" + (f" · {lanes}" if lanes else ""))
    shown = blocks if every else blocks[-recent:]
    for x in shown:
        tgt = ",".join(x["cards"] + [f"{h}:*" for h in x["host_any"]])
        print(f"              {time.strftime('%H:%M:%S', time.localtime(x['ts']))} {x['lane']:<18} {tgt:<12} "
              f"{x['why'][:48]:<48} {x['cmd'][:70]}")
    if len(blocks) > len(shown):
        print(f"              … {len(blocks) - len(shown)} earlier: `dreamteam gpu board --guard` lists all")
    for x in rp.get("misses", []):
        print(f"              PRE-FILTER MISS {time.strftime('%H:%M:%S', time.localtime(x['ts']))} {x['lane']} {x['why'][:60]}")

def cmd_inventory(a, fleet, cfg) -> int:
    if a.check:
        p = probe(fleet, a.check)
        if not p.get("reachable"):
            print(f"{a.check}: unreachable (asleep?); not woken")
            return 3
        drift = 0
        for cid, c in fleet["cards"].items():
            if c["host"] != a.check or not c.get("caps", {}).get("cuda"):
                continue
            idx = c["index"]
            if c.get("pci"):      # match by PCI address: CUDA renumbers when a card leaves the bus (Flow eb9d9f0e)
                pci = short_pci(c["pci"])
                idx = p.get("pci_to_idx", {}).get(pci)
                if idx is None:
                    drift += 1
                    print(f"ABSENT {cid}: nvidia-smi lists no GPU at {pci} (off the bus? mark it in fleet.json)")
                    continue
                if idx != c["index"]:
                    drift += 1
                    print(f"INDEX DRIFT {cid}: fleet.json says index {c['index']}, nvidia-smi has {pci} at index {idx}")
            live = p["gpus"].get(idx)
            if not live or live["total_mib"] != c["vram_mib"]:
                drift += 1
                print(f"DRIFT {cid}: fleet.json says {c['vram_mib']} MiB, measured {live and live['total_mib']}")
        print(f"{a.check}: {'no drift' if not drift else f'{drift} drift(s)'} (cards checked against nvidia-smi)")
        return 1 if drift else 0
    if a.json:
        print(json.dumps(fleet, indent=1))
        return 0
    for cid, c in fleet["cards"].items():
        caps = ", ".join(k for k, v in c.get("caps", {}).items() if v is True) + f", fp16 {c['caps'].get('fp16')}"
        print(f"{cid:<14} {c['model']:<28} {c['vram_mib']:>6} MiB  {c['arch']:<10} cc {c.get('compute_cap') or '-':<4} "
              f"{caps}{'' if c.get('compute_ok', True) else '  [COMPUTE BLOCKED]'}")
    return 0


# ── run: the single launcher ──────────────────────────────────────────────────────────────────────

def _script(name: str) -> str:
    return os.path.join(ROOT, "scripts", "gpu", name)


def _install(host: str, name: str) -> str:
    """Copy a launcher to ~/.local/lib/dreamteam-gpu/<name>.<sha8> on a remote host (content-addressed,
    so a running copy is never overwritten) and verify it. Returns the remote path."""
    path = _script(name)
    with open(path, "rb") as f:
        body = f.read()
    sha = hashlib.sha256(body).hexdigest()
    ssh = os.environ.get("DREAMTEAM_GPU_SSH", "ssh")
    # An existing copy is reused only when its digest is right; otherwise the body goes to a temp file of its
    # own (mktemp: concurrent installs never share one), is checked BEFORE the rename (a truncated transfer is
    # never published, so it cannot poison the cache), and the temp is removed on failure, on exit and on
    # HUP/INT/TERM (a dropped ssh session mid-transfer; xreview #425 r3). POSIX sh.
    # History: `[ -f f ] || cat > f.part && mv …` parsed as `([ -f f ] || cat) && mv`, which refused every run
    # after the first on a host (mv of a .part never written; xreview #425 r1; tests/test-gpu.sh "_install").
    # Every path is quoted (a HOME with spaces), and anything at the destination that is not a regular file (a
    # directory, any symlink) is refused before the move, since `mv t dir` would move INTO it (xreview #425 r2).
    cmd = (f"d=\"$HOME/.local/lib/dreamteam-gpu\" && mkdir -p \"$d\" && f=\"$d/{name}.{sha[:8]}\" && "
           f"if [ -L \"$f\" ] || {{ [ -e \"$f\" ] && [ ! -f \"$f\" ]; }}; then echo \"not a regular file: $f\" >&2; exit 1; fi && "
           f"if [ -f \"$f\" ] && [ \"$(sha256sum < \"$f\" | cut -d' ' -f1)\" = {sha} ]; then :; else "
           f"t=$(mktemp \"$f.XXXXXX\") || exit 1; "
           f"trap 'rm -f \"$t\"' EXIT; trap 'rm -f \"$t\"; exit 1' HUP INT TERM; "
           f"if cat > \"$t\" && [ \"$(sha256sum < \"$t\" | cut -d' ' -f1)\" = {sha} ] && chmod 644 \"$t\" "
           f"&& mv -f \"$t\" \"$f\"; then :; else rm -f \"$t\"; exit 1; fi; fi && "
           f"printf '%s %s\\n' \"$(sha256sum < \"$f\" | cut -d' ' -f1)\" \"$f\"")
    r = subprocess.run([ssh, "-o", "ConnectTimeout=5", "-o", "BatchMode=yes", host, cmd], input=body,
                       capture_output=True, timeout=30)
    got = r.stdout.decode().rstrip("\n").split(" ", 1)  # "<sha> <path>": the path may contain spaces
    if r.returncode != 0 or len(got) != 2 or got[0] != sha:
        raise Refused(f"could not install {name} on {host} (checksum {got[:1]} != {sha[:12]}): {r.stderr.decode()[:200]}", 5)
    return got[1]


def build_launch(a, fleet: dict, claim: dict, index: int | None = None) -> tuple:
    """(host, argv-or-remote-string, human description). Pure: no side effects (tested). INDEX is the card's live CUDA
    index (resolve_index); None means fleet.json's."""
    c = fleet["cards"][a.card]
    idx = c["index"] if index is None else index
    host, h = c["host"], fleet["hosts"][c["host"]]
    peak, grows, cap = _peaks_for_run(a, claim, fleet)
    form = h["launch_form"]
    name = a.name or f"{claim['lane']}-{int(now())}"
    log = a.log or f"$HOME/.cache/dreamteam-gpu/{name}.log"
    cmd = " ".join(shlex.quote(x) for x in a.cmd)
    if form == "familiar":
        b = h.get("budget", {})
        env = (f"GPU_REGEN_HEADROOM_MB={b.get('regenerable_headroom_mb', 2048)} "
               f"GPU_PROT_MIN_AVAIL_MB={b.get('protected_min_available_mb', 6144)} "
               f"GPU_PROT_MAX_SWAP_PCT={b.get('protected_max_swap_pct', 50)} "
               f"GPU_ONE_HEAVY={1 if b.get('max_heavy_jobs', 1) == 1 else 0} "
               f"GPU_HEAVY_PATHS={shlex.quote(b.get('heavy_paths', 'fwork/gems|/archive/gems/'))} "
               f"CUDA_VISIBLE_DEVICES={idx}")
        launcher = "safe_run.sh"
        args = f"{'--protected ' if (a.protected or claim.get('protected')) else ''}{cap}M {cmd}"
    elif form == "guest":
        b = h["budget"]
        gpu_mem = a.gpu_mem if a.gpu_mem is not None else claim.get("peak_vram_mib", 0) / 1024
        floor = next((f["min_free_gb"] for f in h.get("disk_floors", []) if f["path"] == "/"), 0)
        env = (f"GUEST_MAX_MEM_MB={b['guest_ram_mb']} GUEST_MAX_GPU_MIB={b['guest_gpu_mib']} "
               f"GUEST_HEADROOM_MB={b['headroom_mb']} GUEST_ROOT_MIN_GB={floor} "
               f"GUEST_PAUSE={shlex.quote((h.get('pause_file') or '~/.gems-pause').replace('~', '$HOME'))} "
               f"CUDA_VISIBLE_DEVICES={idx}")
        launcher = "guest_run.sh"
        args = f"--mem {cap}M --gpu-mem {gpu_mem:.2f} --disk-need {a.disk_need or 0} -- {cmd}"
    elif form == "remote":
        env = ""
        launcher = "remote_run.sh"
        args = f"--gpu {idx} --cap {cap}M --name {shlex.quote(name)} --log {log} -- {cmd}"
    else:
        raise Refused(f"{host}: unknown launch_form {form!r}", USAGE)
    return host, launcher, env, args, log, cap


def cmd_run(a, fleet, cfg) -> int:
    if not a.cmd:
        raise Refused("usage: dreamteam gpu run --card <host:idx> [options] -- CMD...", USAGE)
    t = now()
    with Ledger() as L:
        claim = _authorize_run(a, fleet, cfg, L, t)
        if not fleet["cards"][a.card].get("compute_ok", True) and not a.vulkan:
            raise Refused(f"{a.card} cannot run compute: {fleet['cards'][a.card].get('blocked_by')}")
        if a.vulkan and fleet["cards"][a.card].get("caps", {}).get("vulkan") is False:   # Flow eb9d9f0e
            raise Refused(f"{a.card} has no Vulkan: {fleet['cards'][a.card].get('blocked_by', 'caps.vulkan is false')}")
        peak, grows, cap = _peaks_for_run(a, claim, fleet)
        _recheck_peak(a, fleet, L, t, claim, peak, grows)
    c = fleet["cards"][a.card]
    p = probe(fleet, c["host"]) if c.get("caps", {}).get("cuda") and c.get("pci") else None   # one probe for both reads
    if p is not None and (not p.get("reachable") or not p.get("gpus")):   # dt#803 r1: no snapshot index for a launch
        raise Refused(f"{a.card}: cannot read nvidia-smi on {c['host']}: its CUDA index is unknown (fleet.json's is a "
                      f"snapshot, and CUDA renumbers); retry, or claim another card")
    vram_line = live_vram_check(fleet, a.card, claim.get("peak_vram_mib", 0), p)
    idx, _ = resolve_index(fleet, a.card, p)
    host, launcher, env, args, log, cap = build_launch(a, fleet, claim, idx)
    detach = host != local_host() or a.detach
    if a.dry_run:
        where = "locally" if host == local_host() else f"on {host} (installed, checksum-verified)"
        print(f"DRY-RUN: {a.card} for {claim['lane']}, cap {cap} MB, {launcher} {where}")
        print(f"  {vram_line}")
        print(f"  {env} bash <{launcher}> {args}" + (f"  (detached; log {log})" if detach else ""))
        return 0
    if host == local_host():
        path = _script(launcher)
        full = f"{env} bash {shlex.quote(path)} {args}"
        if not detach:
            return subprocess.call(["bash", "-c", full])
        remote = f"mkdir -p \"$(dirname {log})\"; {full} > {log} 2>&1 < /dev/null & echo $!"
        r = subprocess.run(["bash", "-c", f"setsid bash -c {shlex.quote(remote)}"], capture_output=True, text=True)
    else:
        path = _install(host, launcher)
        qp = shlex.quote(path)
        if launcher == "remote_run.sh":  # it detaches its own job and exits
            remote = f"{env} bash {qp} {args}"
        else:
            remote = (f"mkdir -p \"$(dirname {log})\"; setsid nohup bash -c {shlex.quote(f'{env} bash {qp} {args}')} "
                      f"> {log} 2>&1 < /dev/null & echo $!")
        r = _ssh(host, remote, timeout=60)
    sys.stdout.write(r.stdout)
    sys.stderr.write(r.stderr)
    if r.returncode != 0:
        return r.returncode
    pid = (re.findall(r"\b(\d+)\s*$", r.stdout.strip()) or [None])[-1]
    with Ledger(write=True) as L:
        cl = L.data["claims"].get(claim_key(claim))
        if cl:
            cl.setdefault("jobs", []).append({"host": host, "pid": pid, "log": log, "cap_mb": cap, "started": now(),
                                              "cmd": " ".join(a.cmd)[:300]})
            L.log("run", card=a.card, lane=cl["lane"], pid=pid, cap_mb=cap)
    print(f"launched on {a.card} ({host}) for {claim['lane']}: pid {pid}, cap {cap} MB, log {log}")
    return 0


# ── the guard's decision ──────────────────────────────────────────────────────────────────────────

def detect(cmd: str, fleet: dict, cwd: str | None = None) -> dict:
    """Which cards a Bash command launches GPU work on: by command position, never by mention (v1.3).
    The parser lives in gpu_detect.py; cwd is where the lane ran the command (its scripts resolve there)."""
    return gpu_detect.detect(cmd, fleet, local_host(), cwd)


def decide(cmd: str, fleet: dict, cfg: dict, agent_id: str, t: float, cwd: str | None = None) -> dict:
    mode = guard_mode(cfg)
    d = detect(cmd, fleet, cwd)
    res = {"action": "allow", "mode": mode, **d, "message": ""}
    if mode == "off" or not d["launch"] or not agent_id or "@" not in agent_id:
        return res  # not a launch (`gpu run` checks its own), or an orchestrator/unknown identity (fail open)
    lane = lane_of(agent_id)
    with Ledger() as L:
        live = L.live(t)
    held = {v["card"] for v in live.values() if v.get("lane") == lane}
    holders = {}
    for v in live.values():
        holders.setdefault(v["card"], []).append(v)
    missing = [c for c in d["cards"] if c not in held]
    for host in d["host_any"]:
        if not any(fleet["cards"].get(c, {}).get("host") == host for c in held):
            missing.append(f"{host}:<any card>")
    if not missing:
        return res
    who = "; ".join(f"{c} held by {', '.join(v['lane'] + ' until ' + fmt_t(v['until']) for v in holders[c])}"
                    for c in missing if c in holders)
    msg = (f"GPU launch without a claim: {lane} does not hold {', '.join(missing)} ({d['why']})."
           + (f" {who}." if who else "")
           + f" Ask your lead (SendMessage): 'please claim {missing[0]} for {lane} --until … --peak-ram <measured MB>"
             f" --peak-vram <MiB>'. Then launch with `dreamteam gpu run --card {missing[0]} -- CMD`.")
    res.update(action="block" if mode == "enforce" else "warn", message=msg)
    return res


def cmd_guard(a, fleet, cfg) -> int:
    """Read the PreToolUse payload on stdin; print the decision as JSON; log warns and blocks."""
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        print(json.dumps({"action": "allow", "message": "unparseable payload (fail open)"}))
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    res = decide(command, fleet, cfg, caller(), now(), cwd=payload.get("cwd"))
    if res["action"] != "allow":
        with contextlib.suppress(OSError):
            os.makedirs(state_dir(), exist_ok=True)
            with open(os.path.join(state_dir(), "guard.log"), "a") as f:
                f.write(json.dumps({"ts": now(), "agent": caller(), "action": res["action"], "cards": res["cards"],
                                    "host_any": res["host_any"], "why": res["why"], "cmd": command[:400]}) + "\n")
    print(json.dumps(res))
    return 0


def cmd_detect(a, fleet, cfg) -> int:
    print(json.dumps(detect(" ".join(a.command), fleet), indent=1))
    return 0


# ── CLI ───────────────────────────────────────────────────────────────────────────────────────────

def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="dreamteam gpu", description="The GPU fleet: board, claims, windows, one launcher.")
    sub = ap.add_subparsers(dest="verb", required=True)
    p = sub.add_parser("board", help="who holds which card, windows, live VRAM and host memory")
    p.add_argument("--json", action="store_true")
    p.add_argument("--guard", action="store_true", help="list every would-block since midnight, not the last 10")
    p.set_defaults(fn=cmd_board)
    p = sub.add_parser("probe-script", help="print the probe script for HOST (the sampler; tests run it against a stubbed ps)")
    p.add_argument("host")
    p.set_defaults(fn=cmd_probe_script)
    p = sub.add_parser("inventory", help="the cards and their capabilities (--check HOST re-measures)")
    p.add_argument("--json", action="store_true")
    p.add_argument("--check", metavar="HOST")
    p.set_defaults(fn=cmd_inventory)
    p = sub.add_parser("claim", help="(granters) give a lane a card until a time, with its measured peaks")
    p.add_argument("card")
    p.add_argument("--lane", required=True)
    p.add_argument("--until", required=True)
    p.add_argument("--peak-ram", required=True, help="measured peak host RAM, e.g. 2900M or 2.81G")
    p.add_argument("--peak-vram", required=True, help="measured peak VRAM, e.g. 3500M")
    p.add_argument("--purpose", default="")
    p.add_argument("--grows", action="store_true", help="memory grows with run length: cap x1.5")
    p.add_argument("--protected", action="store_true", help="a training run (familiar: -300, strict admission)")
    p.add_argument("--estimate", action="store_true", help="the peak is not measured yet (needs --solo)")
    p.add_argument("--solo", action="store_true", help="alone on its host until measured")
    p.add_argument("--vulkan", action="store_true", help="a Vulkan-only job on a compute-blocked card")
    p.add_argument("--from", dest="from_", metavar="T", help="start later (10:15, 30m, 2026-09-29T10:15): a handoff")
    p.add_argument("--exclusive", action="store_true", help="no co-tenant on the card (a bench); default: share while VRAM fits")
    p.add_argument("--override", metavar="REASON", help="(granters) pass a window/exclusive/solo/host-budget refusal, recorded; "
                                                       "never VRAM or a compute block")
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(fn=cmd_claim)
    p = sub.add_parser("release", help="(granters or the holder) free a card")
    p.add_argument("card")
    p.add_argument("--lane", help="(granters) whose claim, when several lanes hold the card")
    p.add_argument("--force", action="store_true")
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(fn=cmd_release)
    p = sub.add_parser("window", help="(granters) when a card may be used: HH:MM-HH:MM, always, never")
    p.add_argument("card")
    p.add_argument("spec")
    p.add_argument("--note", default="")
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(fn=cmd_window)
    for verb, fn, hlp in (("admit", cmd_admit, "dry-run the admission for a run"),
                          ("run", cmd_run, "the single launcher: run CMD on a card you hold")):
        p = sub.add_parser(verb, help=hlp)
        p.add_argument("--card", required=True)
        p.add_argument("--lane", help="(orchestrators) whose claim to run under, when several lanes hold the card")
        p.add_argument("--peak-ram")
        p.add_argument("--grows", action="store_true")
        p.add_argument("--protected", action="store_true")
        p.add_argument("--gpu-mem", type=float, default=None, help="GiB of VRAM for the guest form's watchdog")
        p.add_argument("--disk-need", type=float, default=0)
        p.add_argument("--log")
        p.add_argument("--name")
        p.add_argument("--vulkan", action="store_true")
        p.add_argument("--detach", action="store_true")
        p.add_argument("--dry-run", action="store_true")
        p.add_argument("cmd", nargs=argparse.REMAINDER)
        p.set_defaults(fn=fn)
    p = sub.add_parser("guard", help="(the hook) read a PreToolUse payload on stdin, print the decision")
    p.set_defaults(fn=cmd_guard)
    p = sub.add_parser("detect", help="(debug) which cards a command would launch on")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(fn=cmd_detect)
    p = sub.add_parser("replay", help="replay the lanes' real Bash calls through the guard (the warn-phase review)",
                       add_help=False)
    p.add_argument("rest", nargs=argparse.REMAINDER)
    p.set_defaults(fn=lambda a, fleet, cfg: __import__("gpu_replay").main(a.rest))
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv[:1] == ["replay"]:                    # its own flags (--since, --until, --plugin, …) pass through
        return __import__("gpu_replay").main(argv[1:])
    a = ap.parse_args(argv)
    if getattr(a, "cmd", None) and a.cmd[:1] == ["--"]:
        a.cmd = a.cmd[1:]
    try:
        return a.fn(a, load_fleet(), load_config())
    except Refused as e:
        print(f"REFUSED: {e}", file=sys.stderr)
        return e.code
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return USAGE


if __name__ == "__main__":
    sys.exit(main())
