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
- A started reservation whose SubagentStop never came keeps counting for its session. That holds a still-live
  session at the cap too (its sub-agent crashed, or the session was resumed with the same id), not only a dead one
  (corrected after xreview r1 F4). The release is by hand: `scripts/reservation.sh stop <session> <type>` (or
  `--id ID`).
- In-process sub-agents are counted only through their reservations: a spawn that bypassed the gate has none.

## xreview r1 on #529 (MERGE-AFTER-FIXES, guard class, round 1 of 3), fixed 2026-12-20

**Fixes:**
- **F1 (High)**: an unreadable process no longer fails open. `session_children.py` skips a process only when it ended
  between the listing and the read (ENOENT, ESRCH). Any other error on one cmdline (EACCES, EIO) is exit 1 with the pid
  named, and the gate blocks.
- **F2 (High)**: the count is now an upper bound. It is the SUM of teammate processes, started reservations and
  unstarted reservations, where it was max(processes, started) + unstarted. Nothing ties a teammate's process to its
  reservation, so max() admitted a teammate with no reservation beside a different in-process sub-agent. A teammate WITH
  its own started reservation now counts twice. That is an over-count, so it fails closed, and at cap 1 (the only value
  set) every decision is the same.
- **F3**: the session id is checked on the hook's JSON value before any text step. It must be one string matching
  `\A[A-Za-z0-9._:-]{1,128}\z`, so a number, `true`, or a string ending in a newline blocks.
- **F6**: `reservation.sh` `parse()` takes exactly one newline-terminated record line. A second line (even a valid record
  of another session) or trailing garbage is malformed. Every verb then fails, and the gate blocks.
- **F4, stated**: the limit above (a missed SubagentStop holds the session at the cap) is in the gate's comment and the
  config note, with the release command.
- **F5, stated**: any process whose argument list holds `--parent-session-id <id>` counts, Claude Code or not. That is an
  over-count, so it blocks rather than admits. A teammate signature check was not added: a wrong signature would
  under-count, the unsafe direction.
- **F7**: `floors_ok` accepts `maxPerSession` absent or exactly 1, and refuses an explicit `null`, as the gate does.

**Red first:** e4fef45 against 0ee907b: 146 passed, 10 failed. Each new check failed as expected:
- one unreadable cmdline admitted;
- cap 2 with a teammate beside a started reservation admitted (the earlier "counts once" expectation is reversed);
- `session_id` 123, `true` and `"abc\n"` admitted;
- a second record line, valid or garbage, read as `0 0` and admitted;
- `maxPerSession: null` passed `floors_ok`.

**New pins** (green before and after):
- a process that ended (no cmdline) is skipped;
- a blocked cap decision writes no reservation.

**Green:** 6f7f558: `tests/test-gates.sh` 156 passed, 0 failed. `tests/test-gpu.sh`, which also reads `reservation.sh`,
404 passed, 0 failed.

**Mutants, each on a fresh copy of HEAD, one at a time** (the runner is kept with the lane's scratch notes, not in the
repo):

| Mutant | Checks red |
|---|---|
| F1: an unreadable cmdline skipped | 1 |
| F2: max, not sum | 1 |
| F2: started reservations left out of the sum | 1 |
| F3: the id checked after the text step | 3 |
| F3: `\A..\z` anchors as `^..$` | 1 |
| F6: the one-line check dropped | 4 |
| F6: a second line allowed | 4 |

7 red, 0 still green, 0 not applied. The first-round mutant "summed, not max" in the table above is now the code; its
opposite is the F2 mutant here.

**Not covered:**
- Missing Python, a scanner timeout and malformed scanner output block through the same exit-status and number checks
  as an unlisted proc root, but have no test of their own.
- Expired records and tombstones read through the `session` verb have no case of their own.
- Teammate-originated hook identity: a teammate's own Agent call is counted under its own session id, not the root
  session's.
