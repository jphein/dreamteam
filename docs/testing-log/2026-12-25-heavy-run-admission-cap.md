# heavy-run: admission cap on load and working payload; the payload meter; --host carries the hold cap (2026-12-25)

**Order:** Flow ad0149a0 (the lead, 2026-12-25): three gate hosts reached a 1-min load of 33-69 overnight, because
heavy-run admitted a job by its own class's slot count alone; jobs started over plain ssh or any other way, and every
other class's units, were invisible to it. The cap: before ANY start, 1-min load < 1.5 x nproc AND fewer than 6
heavy-run units with a working payload. Also the tooling-friction row of 2026-12-25 04:26 (a --host run did not carry
HEAVY_RUN_MAX_HOLD over ssh, so a granted longer hold was lost on the far host).

**Change:**
- `scripts/heavy-run-meter.sh` (new): `payload=N load=L nproc=P`, or `--json` with every unit. A heavy-run-* user unit is
  WORKING when its cgroup (or one below it) holds a process that has run at least 10 s and is none of heavy-run's own
  waiting processes: heavy-run.sh itself (program or a shell's script operand, by exact basename), the --detach wrapper
  line, sleep, flock, and the ssh of a --host run (its command names heavy-run.sh). Age from /proc (uptime less the
  start tick). The rule was proven on a loaded host: the CPU-delta rule counted waiters. Two corrections to the field
  meter, both seen live on the lane host at 04:4x: a waiter's `flock -w 60 9` (a one-slot host's lock wait) read as
  payload, and a --host unit's ssh read as payload here although its job ran on the far host.
- `scripts/heavy-run.sh`: after the queue, with the slot held (arrival order kept; the holder line says `admitting`),
  under one host-wide admission lock, read the meter; over either limit, let the lock go, print the reading, sleep
  HEAVY_RUN_ADMIT_POLL (default 30, never less) or what is left of --wait, read again; at the deadline 75, CMD not run,
  recorded. Every class obeys. The admission lock stays held HEAVY_RUN_ADMIT_SETTLE (default 15) s past each start by a
  sleep of the wrapper's own (the job never gets fd 8), so the next start's meter can see the job: one start per host per
  settle window. An unreadable meter counts as over, said, bounded by --wait. 0 turns a limit off; both 0 skip the meter
  and the lock. Knobs are validated before any class or host goes its way (22); HEAVY_RUN_MAX_HOLD, for a heavy job,
  is now validated too (it fell back to 3600 unsaid). --probe and --queue never read the meter.
- FIFO per class (the lead's add-on, 05:00): a 04:59 holder looked like it had jumped a waiter from 03:59. The ticket
  queue (2026-12-15) already serves each class first come, first served. On the other lead host the holder had submitted at
  04:24:51 and taken the slot at 04:59:43, after the older waiters had run; the holder line's start= is the slot-take
  time. Fix for the misread: the holder line now says `start=T submitted=S` (S = the queue entry, the ticket's since=).
  FIFO is pinned (pins pass on main; red comes from the mutants). The one stated exception stays and is pinned: a waiter
  under its memory floor yields its place (friction 0a8ffd0).
- `--queue` inside a Claude Code session (CLAUDECODE set) went through the attached-run cap, which dropped --queue, so
  it printed usage (22). The cap now skips --queue.
- What a waiter costs (item nine, the lead 05:43: about 30 waiters with payload 0 held a gate host's load at 38; the top
  of ps was their python3 ticket reads and `sleep 2`). It was one python3 per live ticket per look (ahead, then memwaiters
  again) every 2 s, plus cat and tr. Now: ONE python3 per look reads every ticket (`ticketheads`: tickethead's own
  O_NOFOLLOW|O_NONBLOCK open, fstat and 300-byte read, batched; the reviewed reader is unchanged and still serves
  --queue). pstart (/proc/PID/stat), the holder lines and clean() are builtins. A look sleeps HEAVY_RUN_QPOLL, default 30
  and never under HEAVY_RUN_QPOLL_MIN (default 30, a test seam the suites set to 1). The queue dir is checked once at
  entry: this user's, and set to 0700. A small or long waiter still reads MemAvailable with sed and head (the capacity
  suite's sequencing seam). dpkg-query is not ours: nothing in this repo calls it; the SessionStart inventory hook does.
- Frozen waiters (Sen 05:44): a ticket whose waiter's cgroup, or one above it, has cgroup.freeze 1 does not count as
  ahead, like the memory-floor waiter, and keeps its place. Read from /proc/PID/cgroup and HEAVY_RUN_CGROOT, builtins.
- `--host` exports HEAVY_RUN_MAX_HOLD, HEAVY_RUN_MAX_LOAD and HEAVY_RUN_MAX_PAYLOAD into the far run string when they are
  set here; the far side's heavy-run applies the cap on the far host.

**Suites:**
- `tests/test-heavy-run-meter.sh` (new, 23 checks; stub systemctl, cgroup and /proc trees, loadavg, nproc, CLK_TCK). Red on
  main: the meter does not exist (0/1).
- `tests/test-heavy-run-admit.sh` (new, 78 checks; the real meter through its seams, a stand-in sleep that logs each request and
  returns at once for 5 s or more, STUB_ON_SLEEP to change the reading "during" a wait, a stub ssh that drops the
  HEAVY_RUN_MAX_* variables as ssh does). Red on main: 28 passed, 50 failed. The passes are the controls (under the
  cap, --probe, both limits off, the thawed-ticket controls) and the eight FIFO and memory-floor pins, which pass on main
  by design (red comes from their mutants).
  Pins: under both limits runs at once; over the load waits 30 s, says the reading, runs when it falls; over the payload
  the same; waiter-only and fresh-helper units are not payload; expiry 75 with CMD not run, said, recorded; a reading
  that falls only at the deadline does not run late; --wait 0 over is 75 at once; the holder says `admitting` while it
  waits and not once running; poll under 30 is 30, 45 is 45; an unreadable or missing meter is over; --small and --long
  obey; 0 turns each limit off, both 0 skip the meter and the lock; an explicit HEAVY_RUN_MAX_LOAD replaces the default;
  --probe is never limited and ignores a bad knob; the defaults (6, 30, 15); eleven bad knob values are 22 with CMD not
  run, a --host one before any ssh; a symlinked admission lock is 22 and not followed; the settle holds the lock past a
  start and the job holds no fd 8; two runs released together start a settle apart; --host forwards the three
  variables when set and nothing when not, and the far host applies the cap. FIFO: an older live small ticket keeps a
  younger small run off a free slot; a small ticket does not block heavy or long, and a heavy one does not block small;
  on two slots with one held, an older live ticket keeps the last free slot; a dead older ticket is reaped and the
  younger run proceeds; two real small waiters behind a held lock run oldest first. An older waiter under its memory floor
  does not block a younger run. The holder line has `start=` and `submitted=`, submitted earlier by the queue wait.
  `--queue` and `--queue --json --small` under CLAUDECODE are the read (rc 0).
  Waiter cost (PATH spies log every program heavy-run starts; the stand-in sleep naps 0.3 s): behind three older live
  tickets each look starts exactly one python3 (main: six, and six cat), nothing else but sleep and flock, every nap is
  30 s or more, HEAVY_RUN_QPOLL=2 still naps 30, the defaults are 30 and 30, a world-writable queue dir is made 0700.
  Frozen: an older live ticket in a frozen cgroup lets a younger run take the free slot; thawed, the same ticket blocks
  again; a freeze one cgroup up counts; two slots with one held and a frozen head: the younger takes the free slot;
  --probe is free with the head frozen and busy once it is thawed.
- The five existing heavy-run suites now pin the cap off (`HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0`), as they pin the
  memory floor and the free-space preflight: the host's own load and units never decide there. With the change, one at a
  time under ionice/nice: test-heavy-run 383/0, -capacity 73/0, -disk 21/0, -summary 50/0, -toolchain 29/0; also
  test-testing-log 7/0, test-roster 54/0.

**Mutants:** `tests/perturb-heavy-run-admit.sh` (both new suites per mutant, a control first): 53, all applied, all red.
Admission (26): no admission · load limit ignored · payload limit ignored · payload off by one · load default 3 x nproc ·
payload default 7 · settle default 0 · unreadable meter is under · poll floor gone · wait 0 waits · no deadline after a
wait · expiry not 75 · admission lock not taken · no settle · job keeps fd 8 · heavy class only · both 0 still meters ·
holder: no admitting · admit lock link followed · bad MAX_LOAD / MAX_PAYLOAD / ADMIT_POLL / ADMIT_SETTLE / MAX_HOLD
accepted · --host forwards nothing · --host forwards hold only. Queue (12): ticket order ignored · one queue for every
class · mem waiter counts ahead · holder: no submitted · --queue capped · per-ticket python restored · qpoll floor gone ·
qpoll floor default 1 · qpoll default 2 · queue dir not made 0700 · frozen ignored · freeze above ignored. Meter (15):
sleep counts · flock counts · heavy-run.sh program · script operand counts · substring basename · wrapper counts ·
--host ssh counts · age ignored · age 11 s · child cgroups ignored · systemctl failure = 0 · second load field · nproc
unchecked · any unit name · clock unchecked.

Other runners: `tests/perturb-heavy-run.sh` had eight mutants whose text this change moved (no cleaning, newest first,
dead tickets block, stale tickets kept, probe ignores the lock, probe capped, record: none on a give-up, holder file left
behind); each was repointed to the new text and dry-applied (exactly one match, as on main). That runner was not run
here (a full test-heavy-run per mutant).

**Not covered:**
- The meter's race where a unit's cgroup vanishes between the directory check and the read (a gone cgroup is not payload;
  the read of one that still exists and cannot be read is 3). Not reproducible hermetically without a timing seam.
- A job outside a heavy-run unit is seen by the load alone, which lags about a minute; two attached runs released together
  inside one settle window are bounded by the settle, not by the meter.
- The live path: the meter was run by hand on the lane host (11 units, payload 2, agreeing with the field meter but for the
  two corrections above); no admission wait was run on a real host.
