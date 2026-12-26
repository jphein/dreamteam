#!/usr/bin/env python3
"""turn_held.py TRANSCRIPT HOURS: print "since MM-DD HH:MM" when the transcript's last message leaves a turn open (a
prompt or a tool result with no answer, or a tool call with no result) and is older than HOURS; else nothing.
A presence check counts a session; this reads progress (friction 2026-12-14 07:40). Unreadable = nothing: the CHECK's
other facts stand, and a guess is not a stall."""
import datetime
import json
import sys

TAIL = 4 * 1024 * 1024
# user entries that are not a prompt anyone waits on: an interrupt, and what a local slash command leaves behind
QUIET = ("[Request interrupted", "<local-command-", "<command-name>")


def open_turn(path):
    with open(path, "rb") as fh:
        fh.seek(0, 2)
        fh.seek(max(0, fh.tell() - TAIL))
        lines = fh.read().decode("utf-8", "replace").split("\n")
    for raw in reversed(lines):
        try:
            e = json.loads(raw)
            if e.get("type") not in ("user", "assistant") or e.get("isMeta") or e.get("isSidechain"):
                continue
            content = e["message"]["content"]
            parts = content if isinstance(content, list) else [{"type": "text", "text": content}]
            if e["type"] == "assistant":
                if not any(p.get("type") == "tool_use" for p in parts):
                    return None
            elif any(str(p.get("text", "")).startswith(QUIET) for p in parts):
                return None
            return datetime.datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00"))
        except (ValueError, KeyError, TypeError, AttributeError):
            continue
    return None


if __name__ == "__main__":
    try:
        at = open_turn(sys.argv[1])
        if at and datetime.datetime.now(datetime.timezone.utc) - at > datetime.timedelta(hours=float(sys.argv[2])):
            print("since " + at.astimezone().strftime("%m-%d %H:%M"))
    except (OSError, ValueError, TypeError, IndexError):
        pass
