# 2026-12-19: mem-gate per-session sub-agent cap (memory.maxPerSession)

**The order:** 2026-12-19 10:2x, from the lead. The fleet host read 452 MB free, 2.4 GB available, 15 GB of swap used
and PSI some avg60 0.75. Eight lanes and the lead were nine Claude processes of 0.3 to 1.7 GB each, and seven
sub-agent panes ran beside them. Cap each session at one sub-agent on that host, enforced by the memory gate.

**What changed:**
- `scripts/mem-gate.sh`: `memory.maxPerSession` (absent = 0 = off). After the host-wide count cap, the gate counts
  THIS session's sub-agents as max(teammate processes, started reservations) + unstarted reservations, under the host
  lock, and blocks at the cap. A missing session id, one that is not a plain token, or a count that cannot be read
  blocks: an unread count is never zero.
- `scripts/lib/session_children.py`: counts processes whose argument list holds `--parent-session-id` followed by
  exactly the session id, as two arguments (the form Claude Code starts a teammate with, read from live processes on
  2.1.345 and 2.1.346). Exit 1, and no number, when the process table cannot be listed.
- `scripts/reservation.sh session <id>`: a read-only verb, "<started> <unstarted>" counting records of one session.
- `config.json`: a `_notes` entry; the key itself is set only in a host overlay.
- `tests/test-gates.sh`: 13 cases for the cap; `floors_ok` allows `.memory.maxPerSession` absent or 1 and refuses a
  raised one.

**Suite: `tests/test-gates.sh`, 145 checks.** Processes come from a fake proc root (`DREAMTEAM_PROC_ROOT`),
reservations from a private ledger, RAM is plentiful throughout so only the cap can block. It checks:
- no sub-agent yet: allowed; one teammate process of this session: blocked, the message naming the cap and the count;
- **controls:** a teammate of ANOTHER session does not count; the id inside one argument (`--parent-session-id=<id>`
  and `"--parent-session-id <id>"`), after another flag (`--resume <id>`), or as a prefix of a longer id does not count;
- an unstarted reservation of this session (a spawn in flight) blocks; a started one with no process (an in-process
  sub-agent) blocks; a teammate WITH its started reservation counts once (cap 2 admits);
- another session's reservation does not count; the base config (no key) never blocks on this;
- no session id, an odd session id, an unreadable proc root, and `"1"` as a string all block;
- `reservation.sh session` on an empty ledger prints `0 0`;
- the overlay floors with `maxPerSession` 1 pass, with 3 are refused.

**Red first:** with the tests and without the gate change, 8 of 143 failed (d82c44a).

**Mutants, each on a copy of the tree:**

| Mutant | Checks red |
|---|---|
| processes and started reservations summed, not max | 1 |
| unstarted reservations ignored | 1 |
| an unreadable process table read as 0 | 1 |
| a prefix of the id matched | 1 |
| an unknown session admitted | 1 |
| other sessions' reservations counted | 1 |

**Live read on the fleet host (read-only):** `session_children.py` counted 2 for a lane with two teammate panes, 1 for
a lane with one, 0 for an id with none; a bad id exits 2.

**shellcheck** (`-S warning`): nothing new; one warning in `tests/test-gates.sh` (SC2010 on the `ls | grep` of the
reservation tmp check) is on main already.

**Not covered:**
- The cap is not live until a host overlay sets it, after this merges; setting it before would turn the overlay floors
  check red on main.
- A started reservation whose SubagentStop never came (a crashed session) keeps counting for that session; a new
  session has a new id, so only the dead session is affected.
- In-process sub-agents are counted only through their reservations: a spawn that bypassed the gate has none.
