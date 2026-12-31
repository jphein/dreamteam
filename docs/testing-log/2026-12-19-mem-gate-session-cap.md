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

## xreview r2 on #529 (MERGE-AFTER-FIXES, guard class, round 2 of 3), fixed 2026-12-22

**Fixes:**
- **#1 (High)**: a late start now counts.
  - When an unstarted reservation expired before SubagentStart (pruned by `start` or already a tombstone), `start` appends the late-start line as before.
  - It then writes a STARTED record for the late lane at `<tombstone name>-late`: the same MB, session, type and id, bound to the agent.
  - Only after that does it delete the tombstone.
  - The record counts for the session cap (`session`) and in the MB sums (`outstanding`, `live`, the GPU probe) until the lane's SubagentStop releases it, like any started record.
  - The name is derived from the tombstone, so a start replayed after a crash rewrites the record and never adds a second one.
- **#2 (Medium)**: `session_children.py` reads the whole cmdline up to 16 MiB.
  - One byte past that is exit 1 naming the pid, never a silent zero.
  - Linux caps argv plus envp at a few MiB, so the bound does not bind on a real process table.

**Contracts:** none of the pinned ones changed.
- `start` still exits 5 on a late start and still logs it.
- `start-hook` still exits 0.
- A log append that fails still keeps the tombstone (exit 1). So does a record write that fails, which is new.
- A day-late start (a tombstone older than the prune age) is still a late start, and it now leaves a counting record too.
- What changed: a late start is no longer "logged and deleted with nothing left". It leaves the started record, and its SubagentStop (by id from the transcript, else by agent_id) releases it. The late-starts.log line now says that a started record covers the lane.

**Red:** 0ba13fd (tests only), at 8c4c7c9: `tests/test-gates.sh` 157 passed, 7 failed. All 7 are new cases:
- a late start leaving nothing counting: the expired and the tombstoned way in;
- the follow-on release cases for both;
- a replayed late start;
- the 1.2 MB argument list counted 0;
- the over-bound argument list counted 0.

**Green:** 069a9ef: `tests/test-gates.sh` 164 passed, 0 failed. `tests/test-gpu.sh` 404 passed, 0 failed; its byte-identical record-rule check is unchanged, because the rule block was not touched. Both ran on the fleet host under `ionice -c3 nice -n 15`, one at a time.

**New controls** (green before and after): a long argument list of another session does not count.

**Mutants:** the runner (eight mutants, each on a fresh `git archive` copy, one at a time) is with the lane's scratch notes, not in the repo. It was not run on the fleet host; the lead runs it on a lane host. Every mutant applies (checked with no suite run).

| Mutant | Fix |
|---|---|
| the late record not written | #1 |
| the late record written unstarted | #1 |
| the late record not bound to the agent | #1 |
| a new late-record name on every run | #1 |
| the late record under another session | #1 |
| the old 1 MiB read | #2 |
| the bound check dropped | #2 |
| the bound off by one | #2 |

**Not covered:**
- No test exercises a late-record write that fails (the tombstone kept, exit 1). Making the write fail while the tombstone can still be removed needs a filesystem error such as ENOSPC or EIO; a read-only directory fails both.
- A late lane whose SubagentStop never comes keeps its session at the cap, the same limit as any started record (r1 F4). The release is by hand.
- The 16 MiB bound rests on the kernel's argv limit as documented, not as measured on the fleet host.
