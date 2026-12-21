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
whose weekday `date -d` disagrees with, or whose date `date -d` refuses and which is no calendar day (Mon 02-30).
  Weekday: Mon Tue Wed Thu Fri Sat Sun Monday … Sunday in ANY case (mon, MON, Monday), a whole word, then whitespace.
    Case-blind because a reader takes "mon 12-22" for a Monday too; the bound that buys: a lower-case English word
    that is also a short day name (sat, sun, wed, mon) followed by a date shape is read as a weekday.
  The date ends at a token boundary: the next character is not a letter, digit, "_", "-" or "/", and not a "." or
    ":" followed by a letter or digit. So "Mon 12-22." or "Mon 12-22:" or "**Mon 12-22**" is a pair, and
    "Mon 12-22.patch", "Mon 12-22-2025", "Mon 12-22/23", "Mon 12-22:30", "Mon 2026-12-22T10:00" are not (left alone).
A shape that is no date at all (month 13, day 45) is left alone. A bare MM-DD is the one such day from 60 days before
today (`date +%F`) to 305 days after: orders name due days ahead and recent days behind. On 12-30 "01-01" is next
year's; on 01-02 "12-31" is last year's; on 06-01 "12-22" is this year's and "03-01" next year's. An explicit year is
judged in that year (write it for an older day).

THE CAP: at most 40 DISTINCT dates are asked of `date -d` per call (MAX_DATES). A date asked once is answered from
that answer for every later pair on it, so repeats never count and every pair on an asked date is judged. At the 41st
distinct date the scan stops: a wrong pair from there on is NOT judged (a stated escape), and when nothing before it
was wrong the call passes with one note line saying how many pairs were not checked.

STATED BOUNDS (not a boundary): it reads the command text only. A message sent from a file written by an earlier
call, or by a helper script whose own command line holds no trigger verb, is not seen. And the WHOLE command text is
read once a trigger verb appears anywhere in it, so a command that only prints or greps a verb (printf 'raven send x')
has its other pairs judged too; a wrong-looking pair there blocks, and the bypass is the way through.
Bypass for a deliberate pair: lead the command with WEEKDAY_DATE_OK=1 (one line per bypass in
$DREAMTEAM_WEEKDAYGUARD_LOG, default ~/.claude/state/dreamteam/weekday-date-guard.log).
Mode: config `weekdayguard.mode` = enforce (default, also for a missing config or any other value) | warn (stderr
"WOULD-BLOCK", rc 0) | off. The config is read with this host's overlay (scripts/lib/config_merge.py).

FAILS OPEN, always with ONE stderr line "dreamteam weekday-date guard could not run (<why>): this call's weekday+date
pairs were not checked" and rc 0: a payload it cannot read; a Bash payload with no command; a `date` that cannot
answer — missing or not executable, killed by a signal, past its per-call limit (DATE_TIMEOUT, 1 s; its whole process
group is killed), past the call's date budget (DATE_BUDGET, 1.5 s for all date calls together), an exit other than
0 or 1, or rc 1 for a day that does exist. Only a `date` that RAN and either named another weekday or refused (rc 1)
a day the calendar does not have may block. The entry passes with the same kind of line when this file cannot run.
Exit: 0 pass · 2 block.
"""
from __future__ import annotations

import datetime
import importlib.util
import json
import os
import re
import signal
import subprocess
import sys
import time

ROOT = os.environ.get("CLAUDE_PLUGIN_ROOT") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CFG = os.environ.get("DREAMTEAM_CONFIG") or os.path.join(ROOT, "config.json")
LOG = os.environ.get("DREAMTEAM_WEEKDAYGUARD_LOG") or os.path.expanduser("~/.claude/state/dreamteam/weekday-date-guard.log")

TRIGGER = re.compile(r"(?<![\w.-])(?:raven\s+send|agent-mail\s+send|flow\s+(?:order|checkpoint|expect)|ask\s+add)(?![\w-])")
DAYS = {"Monday": 1, "Tuesday": 2, "Wednesday": 3, "Thursday": 4, "Friday": 5, "Saturday": 6, "Sunday": 7}
SHORT = {name[:3]: n for name, n in DAYS.items()}
LOOKUP = {k.lower(): v for k, v in (*DAYS.items(), *SHORT.items())}   # "monday"/"mon" → 1: the written case is normalised
NAMES = sorted(list(DAYS) + list(SHORT), key=len, reverse=True)   # longest first: "Monday" before "Mon"
PAIR = re.compile(r"(?<![A-Za-z])(" + "|".join(NAMES) + r"),?\s+(?:(\d{4})-)?(\d{1,2})-(\d{1,2})(?![\w/-]|[.:]\w)", re.IGNORECASE)
BYPASS = re.compile(r"^\s*WEEKDAY_DATE_OK=1\s")
MAX_DATES = 40          # distinct dates asked of `date -d` per call
DATE_TIMEOUT = 1.0      # one date call
DATE_BUDGET = 1.5       # every date call of one hook call together; the entry kills the decision at 2 s


class HelperFailed(Exception):
    """`date` could not give an answer; the call fails open."""


def cannot(why: str) -> int:
    print(f"dreamteam weekday-date guard could not run ({why}): this call's weekday+date pairs were not checked",
          file=sys.stderr)
    return 0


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


def run_date(deadline: float, *args: str) -> tuple[int, str]:
    """(returncode, stdout) of a `date` that ran to its end; HelperFailed when it could not start or did not end in time.
    It runs in its own process group, and on its limit the whole group is killed, so nothing it started outlives it."""
    left = deadline - time.monotonic()
    if left <= 0:
        raise HelperFailed("date budget spent")
    try:
        p = subprocess.Popen(["date", *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, text=True, start_new_session=True)
    except OSError as e:
        raise HelperFailed(f"date cannot start: {e.strerror or type(e).__name__}") from None
    try:
        out, _ = p.communicate(timeout=min(DATE_TIMEOUT, left))
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()
        p.stdout.close()
        raise HelperFailed("date timed out" if left > DATE_TIMEOUT else "date budget spent") from None
    return p.returncode, out.strip()


def today(deadline: float) -> datetime.date:
    rc, out = run_date(deadline, "+%F")
    try:
        if rc == 0:
            return datetime.date.fromisoformat(out)
    except ValueError:
        pass
    raise HelperFailed("date +%F gave no date")


def real_day(y: int, month: int, day: int) -> bool:
    try:
        datetime.date(y, month, day)
        return True
    except ValueError:
        return False


def weekday(deadline: float, iso: str, y: int, month: int, day: int) -> int | None:
    """1-7 from `date -d`; None when date ran and refused a day the calendar does not have; else HelperFailed."""
    rc, out = run_date(deadline, "-d", iso, "+%u")
    if rc == 0 and out in ("1", "2", "3", "4", "5", "6", "7"):
        return int(out)
    if rc == 1 and not real_day(y, month, day):
        return None
    raise HelperFailed(f"date -d {iso} gave rc {rc}")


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


def findings(text: str) -> tuple[list[str], int]:
    """(what is wrong, how many pairs the cap left unjudged). Raises HelperFailed when date cannot answer."""
    deadline = time.monotonic() + DATE_BUDGET
    now = None
    asked: dict[str, int | None] = {}
    out = []
    pairs = PAIR.finditer(text)
    for m in pairs:
        name, year, month, day = m.group(1), m.group(2), int(m.group(3)), int(m.group(4))
        if not (1 <= month <= 12 and 1 <= day <= 31):
            continue
        if year:
            y = int(year)
        else:
            if now is None:
                now = today(deadline)
            y = resolve_year(month, day, now)
        iso = f"{y:04d}-{month:02d}-{day:02d}"
        if iso not in asked:
            if len(asked) >= MAX_DATES:
                return out, 1 + sum(1 for _ in pairs)
            asked[iso] = weekday(deadline, iso, y, month, day)
        want = LOOKUP[name.lower()]
        got_n = asked[iso]
        written = m.group(0).strip()
        if got_n is None:
            out.append(f"'{written}': date -d cannot read {iso} (no such day)")
        elif got_n != want:
            right = next(k for k, v in DAYS.items() if v == got_n)
            fix = right if len(name) > 3 else right[:3]
            rest = m.group(0)[len(name):].lstrip(",").strip()
            out.append(f"'{written}': {iso} is a {right} (date -d {iso} +%A); write '{fix} {rest}'")
    return out, 0


def main() -> int:
    try:
        payload = json.loads(sys.stdin.read())
    except Exception:
        return cannot("unreadable payload")
    if not isinstance(payload, dict):
        return cannot("unreadable payload: not an object")
    if payload.get("tool_name") != "Bash":
        return 0
    ti = payload.get("tool_input")
    cmd = ti.get("command") if isinstance(ti, dict) else None
    if not isinstance(cmd, str):
        return cannot("a Bash payload with no command")
    if not TRIGGER.search(cmd):
        return 0
    try:
        found, skipped = findings(cmd)
    except HelperFailed as e:
        return cannot(str(e))
    if not found:
        if skipped:
            print(f"dreamteam weekday-date guard: only the first {MAX_DATES} distinct dates were checked; "
                  f"{skipped} later pair(s) were not", file=sys.stderr)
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
