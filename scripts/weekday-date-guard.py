#!/usr/bin/env python3
"""dreamteam — WEEKDAY-DATE GUARD, the decision half (scripts/weekday-date-guard.sh is the PreToolUse(Bash) entry).

Why: a weekday written beside a date is checked by nobody, and a wrong pair sends a reader to the wrong day. The lead
wrote 'Mon 12-22' on 2026-12-19 (12-22 is a Tuesday); the standing rule "check a weekday+date pair with cal" had no
mechanism. This is it.

WHAT IT BLOCKS (exit 2, one line naming the right weekday): a Bash call whose command text holds a trigger verb
  raven send · agent-mail send · flow order|checkpoint|expect · ask add
(each a whole word: "myraven send" and "overflow order" are not verbs) AND, anywhere in the command text (the
argument, or a heredoc that writes the message earlier in the same command), a pair
  <Weekday>[,] <MM-DD>   or   <Weekday>[,] <YYYY-MM-DD>
with Weekday one of Mon Tue Wed Thu Fri Sat Sun Monday … Sunday (capitalised, a whole word, a space before the date) whose weekday `date -d`
disagrees with, or whose date `date -d` cannot read (Mon 02-30). A shape that is no date at all (month 13, day 45) is
left alone. A bare MM-DD is the one such day from 60 days before today (`date +%F`) to 305 days after: orders name
due days ahead and recent days behind. On 12-30 "01-01" is next year's; on 01-02 "12-31" is last year's; on 06-01
"12-22" is this year's and "03-01" next year's. An explicit year is judged in that year (write it for an older day).

NOT A BOUNDARY: it reads the command text only. A message sent from a file written by an earlier call, or by a helper
script whose own command line holds no trigger verb, is not seen. Its job is the slip in the text you are sending.
Bypass for a deliberate pair: lead the command with WEEKDAY_DATE_OK=1 (one line per bypass in
$DREAMTEAM_WEEKDAYGUARD_LOG, default ~/.claude/state/dreamteam/weekday-date-guard.log).
Mode: config `weekdayguard.mode` = enforce (default, also for a missing config or any other value) | warn (stderr
"WOULD-BLOCK", rc 0) | off. The config is read with this host's overlay (scripts/lib/config_merge.py).
FAILS OPEN: a payload it cannot read passes; the entry script passes, with one line, when this file cannot run.
Exit: 0 pass · 2 block.
"""
from __future__ import annotations

import datetime
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.environ.get("CLAUDE_PLUGIN_ROOT") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CFG = os.environ.get("DREAMTEAM_CONFIG") or os.path.join(ROOT, "config.json")
LOG = os.environ.get("DREAMTEAM_WEEKDAYGUARD_LOG") or os.path.expanduser("~/.claude/state/dreamteam/weekday-date-guard.log")

TRIGGER = re.compile(r"(?<![\w.-])(?:raven\s+send|agent-mail\s+send|flow\s+(?:order|checkpoint|expect)|ask\s+add)(?![\w-])")
DAYS = {"Monday": 1, "Tuesday": 2, "Wednesday": 3, "Thursday": 4, "Friday": 5, "Saturday": 6, "Sunday": 7}
SHORT = {name[:3]: n for name, n in DAYS.items()}
NAMES = sorted(list(DAYS) + list(SHORT), key=len, reverse=True)   # longest first: "Monday" before "Mon"
PAIR = re.compile(r"(?<![A-Za-z])(" + "|".join(NAMES) + r"),?\s+(?:(\d{4})-)?(\d{1,2})-(\d{1,2})(?![\d])")
BYPASS = re.compile(r"^\s*WEEKDAY_DATE_OK=1\s")
MAX_DATES = 40          # distinct dates asked of `date -d` per call, so the hook stays inside its time
DATE_TIMEOUT = 1.0


def mode() -> str:
    try:
        spec = importlib.util.spec_from_file_location("config_merge", os.path.join(ROOT, "scripts", "lib", "config_merge.py"))
        cm = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cm)
        cfg, _err = cm.load(CFG)
        m = (cfg.get("weekdayguard") or {}).get("mode")
    except Exception:
        m = None
    return m if m in ("warn", "off") else "enforce"


def log(line: str) -> None:
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%dT%H:%M:%S%z") + " " + line + "\n")
    except OSError:
        pass


def run_date(*args: str) -> str | None:
    try:
        p = subprocess.run(["date", *args], capture_output=True, text=True, timeout=DATE_TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        return None
    return p.stdout.strip() if p.returncode == 0 else None


def today() -> datetime.date | None:
    out = run_date("+%F")
    try:
        return datetime.date.fromisoformat(out) if out else None
    except ValueError:
        return None


BACK, AHEAD = 60, 305   # a bare MM-DD lies in [today - BACK, today + AHEAD]


def resolve_year(month: int, day: int, now: datetime.date) -> int:
    """The year that puts the bare MM-DD in [now - BACK, now + AHEAD] (the earliest, if a leap year allows two); now's
    year when no candidate is a real day in the window (date -d then refuses a day that does not exist)."""
    for y in (now.year - 1, now.year, now.year + 1):
        try:
            d = datetime.date(y, month, day)
        except ValueError:
            continue
        if -BACK <= (d - now).days <= AHEAD:
            return y
    return now.year


def findings(text: str) -> list[str]:
    now = None
    asked: dict[str, int | None] = {}
    out = []
    for m in PAIR.finditer(text):
        name, year, month, day = m.group(1), m.group(2), int(m.group(3)), int(m.group(4))
        if not (1 <= month <= 12 and 1 <= day <= 31):
            continue
        if year:
            y = int(year)
        else:
            if now is None:
                now = today()
                if now is None:
                    return []          # no clock: nothing can be judged (fail open)
            y = resolve_year(month, day, now)
        iso = f"{y:04d}-{month:02d}-{day:02d}"
        if iso not in asked:
            if len(asked) >= MAX_DATES:
                break
            got = run_date("-d", iso, "+%u")
            asked[iso] = int(got) if got and got.isdigit() else None
        want = DAYS.get(name) or SHORT.get(name)
        got_n = asked[iso]
        written = m.group(0).strip()
        if got_n is None:
            out.append(f"'{written}': date -d cannot read {iso} (no such day)")
        elif got_n != want:
            right = next(k for k, v in DAYS.items() if v == got_n)
            fix = right if len(name) > 3 else right[:3]
            rest = m.group(0)[len(name):].lstrip(",").strip()
            out.append(f"'{written}': {iso} is a {right} (date -d {iso} +%A); write '{fix} {rest}'")
    return out


def main() -> int:
    try:
        payload = json.loads(sys.stdin.read())
    except Exception:
        return 0
    if not isinstance(payload, dict) or payload.get("tool_name") != "Bash":
        return 0
    cmd = (payload.get("tool_input") or {}).get("command")
    if not isinstance(cmd, str) or not TRIGGER.search(cmd):
        return 0
    found = findings(cmd)
    if not found:
        return 0
    if BYPASS.match(cmd):
        log("BYPASS " + " | ".join(found))
        return 0
    md = mode()
    if md == "off":
        return 0
    msg = ("DREAMTEAM WEEKDAY-DATE GUARD — a weekday and date that disagree: " + "; ".join(found)
           + ". Check with cal or date -d. A deliberate pair: lead the command with WEEKDAY_DATE_OK=1.")
    if md == "warn":
        print("⚠ (warn mode, not blocking) WOULD-BLOCK " + msg, file=sys.stderr)
        log("WOULD-BLOCK " + " | ".join(found))
        return 0
    print(msg, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
