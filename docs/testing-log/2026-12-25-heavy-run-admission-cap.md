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
- `tests/test-heavy-run-meter.sh` (new, 23 checks, 32 after round 1; stub systemctl, cgroup and /proc trees, loadavg, nproc, CLK_TCK). Red on
  main: the meter does not exist (0/1).
- `tests/test-heavy-run-admit.sh` (new, 78 checks, 95 after round 1; the real meter through its seams, a stand-in sleep that logs each request and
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

**Round 1 of #681 (xreview DO-NOT-MERGE at cf13ef99; the lead's decided fix per item):**
1. The settle record. The settle helper (a `sleep` holding the admission lock) started before the launch, values 1-9
   were accepted, and killing the helper let the lock go early. Now the run writes its start time to
   `HEAVY_RUN_ADMIT_LOCK.start` (whole, then renamed, under the lock): once at admission and again right after the launch,
   holding the lock between the two. The next admitter waits until that time plus the settle before it reads the meter.
   A record from the future holds one settle at most. Settle 1-9 is 22 (the meter sees a process from its 10th second).
   The lock, record and units are per user (the header says so).
2. The deadline. The meter's time is bounded by what is left of --wait (at most 20 s). A reading that returns at or after
   the deadline runs nothing (75), except --wait 0's one first reading. The admission lock is not a queue (documented:
   a finite wait ends in 75).
3. The meter's unknown states. A unit's own `systemctl show` failing, a cgroup.procs whose read fails after the open
   (read by cat, not read), and an unreadable cmdline or stat of a process still in /proc are all exit 3, never idle. A pid
   gone since the list stays idle.
4. Frozen. A cgroup path that is not absolute, or has a "." or ".." component, is refused (not frozen, never joined to
   the root). The root's own cgroup.freeze is read. The waiter's cgroup is read inside the look's one python3 (qread),
   between two reads of its start time, both equal to the ticket's (HEAVY_RUN_PROC, a test seam, default /proc).
   Snapshot semantics are documented: no atomic freeze-to-slot claim.
5. The ssh exclusion is an ssh whose REMOTE COMMAND runs `bash .../heavy-run.sh` (options and their values skipped). The
   meter's header calls it a heuristic for a cooperating fleet.
6. The queue lock `LOCK.queue.lock` (beside the queue dir; links refused): tickets are named and written under it, and each look's scan and take run under it, the
   taker's ticket removed inside it. FIFO is slot-TAKE order (documented). Holder files are read by the same bounded reader
   as tickets (qread: O_NONBLOCK, O_NOFOLLOW, fstat regular, 600 bytes), in the look's one python3; holder_who uses those
   lines too (no head, no sed).
7. Tests. Synthetic cgroup fixtures (HEAVY_RUN_PROC and HEAVY_RUN_CGROOT trees; no real /proc/PID/cgroup path). Both
   suites unset STUB_SC_FAIL, STUB_SLEEP_REAL, HEAVY_RUN_CAPPED and every stub variable at the start. The admit runner
   keeps every run's log and counts a mutant RED only when its intended check fails. `qpoll default 2` has a runtime
   check (floor at 1, HEAVY_RUN_QPOLL unset: the naps are 30 s).

Named tests the lead asked for (Sen 06:43), each red at cf13ef99:
- **settle-slow-launch**: run A's launch takes 12 s, longer than the settle (its env probe); run B arrives meanwhile, and B's job must start at
  least 10 s (the settle) after A's job. At cf13ef99: -2.0 s (B's job started before A's).
- **take-atomic**: two younger waiters on 3 free slots behind 2 older live tickets. Y1 is slow between naming and writing
  its ticket; Y2 is slow just before it takes. Only Y1 may start. At cf13ef99 both started.
- **frozen-confined-dotdot** (and its `mid` case): a waiter cgroup `/../outside` (or `/fz.slice/../../outside`) with a
  `1` planted outside the root must be refused, and the older ticket keeps blocking. cf13ef99 read the real /proc, which
  no hermetic fixture can reach, so this one is shown red at cf13ef99 plus the one-line HEAVY_RUN_PROC seam in frozen()
  (rc 0, the younger ran). frozen-confined-relative is green there (cf13ef99 already required `0::/`) and is pinned for
  the new code.
Also red at cf13ef99: settle-record-outlives-wrapper, slow-successful-meter, meter-bounded (21 s), holder-fifo (hung:
rc 124), the root-freeze case, frozen-identity (with the seam), the settle 1-9 knobs, and six of the meter's new checks.

Round 1 counts, one suite at a time under ionice/nice at the committed tree: test-heavy-run-meter 32/0 (cf13ef99: 25/6),
test-heavy-run-admit 95/0 (cf13ef99 plus the seam: 76/19), test-heavy-run 383/0 (a first run was 382/1: 7c "stale holder
while held" holds a raw flock for 3 s and missed it at load 21; 383/0 alone), -capacity 73/0, -disk 21/0, -summary 50/0,
-toolchain 29/0, test-testing-log 7/0, test-roster 54/0. The capacity suite's 9c swap shim matches the ticket among all
of qread's arguments, and 1c counts slot-lock (fd 9) flock tries only.

Round 1 mutants: 77, all applied, all red on their intended check ("no settle" went with the helper; 25 new: settle 1-9
accepted · settle record not read · record not written at admission · record not rewritten after the launch · admission
lock let go before the launch · a waited-out record waits again · future record not clamped · settle --wait 0 waits ·
no deadline check after a reading · meter not bounded by the time left · --wait 0 first reading bounded · ticket written
outside the queue lock · holder read without the bounded reader · root freeze not read · dotdot path followed · relative
path followed · waiter identity not checked · meter: show failure is idle · read error after the open is idle ·
unreadable cmdline is idle · unreadable stat is idle · a gone pid is unknown · any ssh mention excluded · any command word
excluded · option values not skipped). "no deadline after a wait" now names the expiry line as its check: without the
check before the nap, item 2's no-time-left check before the next reading still stops the late run, so the mutant
changes only how the expiry is said. settle-slow-launch's slow launch is 12 s, longer than the settle: at 4 s, the mutant
that lets the admission lock go at admission stayed green.

`tests/perturb-heavy-run.sh` gained ONLY_FILE (one exact name per line) and MUTANT_LOGS. Dry-applied against the final
heavy-run.sh: 134, every anchor exactly once. 14 repointed: ten were already stale on main 1dc79bf6 (status not CMD's · no
ticket written · PROBE from the environment · probe with detach · small: --host allowed · small: unit or cap drops it ·
small: probe line · class: pick word wrong · heavy: no name no refusal · probe: no name refused) and four moved in round 1
(no lock at all · never waits · old env drops the job · dead tickets block). The header grew, so every anchor moved: all
134 count as touched, and that runner is run whole on a gate host, not here.

**Not covered:**
- The meter's race where a unit's cgroup vanishes between the failed read and the directory check (a gone cgroup is not
  payload; one that still exists and cannot be read is 3). Not reproducible hermetically without a timing seam.
- qread's SECOND start-time read (after the cgroup read) has no hermetic test: it needs the pid reused inside one python3
  call. The first read against the ticket's start time is pinned (frozen-identity).
- The look's own hold on the queue lock has no mutant. Once tickets are written under the lock, a look counts every older
  ticket, so dropping that hold changes no outcome the suites can see (an equivalent mutant).
- A job outside a heavy-run unit is seen by the load alone, which lags about a minute; two attached runs released together
  inside one settle window are bounded by the settle, not by the meter.
- The live path: the meter was run by hand on the lane host (11 units, payload 2, agreeing with the field meter but for the
  two corrections above); no admission wait was run on a real host.

## Merge of main (2026-12-27, smol lane; main 5f2c3eeb into 565b5e34)

Main had rewritten the same waiting loop (#765 the wait costs no CPU, #772 the lane lock). What was kept from each side:

- The look, `qwait` and `lane_claim` are main's. The queue lock around a look's scan and take, and the HEAVY_RUN_QPOLL_MIN
  floor, are #681's.
- A slot that is let go again (memory fell, or the lane reached its cap): the ticket is marked first, then the slot goes,
  both under the queue lock, for either reason.
- The admission lock used fd 8 and the launch line closed it, so a caller's fd 8 no longer reached CMD, which #772 pins
  (test-heavy-run-lane-cap.sh, 16: red on the first merge). It now takes a descriptor bash picks (`AFD`). New case in
  test-heavy-run-admit.sh, with the admission cap on, and a new mutant, "admission lock on fd 8".
- "the job holds no fd 8" now reads every descriptor of the job and looks for the admission lock's path.
- test-heavy-run-host-hold.sh expected a HEAVY_RUN_MAX_HOLD with shell syntax to fall back to 3600 on the far host. #681
  refuses it (22) before any ssh, so the case now asserts that: said, nothing sent, CMD not run.
- Section 16 of the admit suite (30 s between looks) had older tickets but nobody holding the lock. On main that is the
  free-lock case, which sleeps 1 s by design (test-heavy-run-wait-cpu.sh, 4). The oldest ticket's process now holds the
  lock, and the flock spy records the seconds each blocking wait asks for; the 30 s assertions are unchanged.
- A mutant run's control lost its temp dir halfway (15 cases red at once). Cause: a background child killed before its exec
  ran the suite's EXIT trap, so the child removed the dir. A probe of `sleep 30 & kill $!` alone: 2 in 1567 tries. The admit
  suite's cleanup now acts only in the suite's own shell. The other heavy-run suites have the same trap and are not changed.

- The Oracle round on the merge (6e47e7a3, MERGE) found a gap between the launch and the signal trap: a TERM that reached
  only the wrapper during the second record write ended it, freed the slot and left the job running. Reproduced, then the trap
  moved to right after the launch; new case settle-launch-signal and its mutant. The blocking wait for the admission lock no
  longer hands the slot lock to its flock child. Left as is: a holder line can outlive a run that ends between its two
  writes; the lane count skips it (its pid is dead), so it shows only in a waiting line.

**Not covered:** a free lock whose older ticket never takes it is still looked at about once a second (main's behaviour,
kept). Ten mutants of the older tables do not apply; the same ten do not apply on main either.
