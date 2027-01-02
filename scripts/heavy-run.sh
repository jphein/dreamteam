#!/usr/bin/env bash
# heavy-run.sh: run one heavy job (a full test suite, a mutant run, a build) on this host only when no other lane's
# heavy job is running (Sen 2026-12-15 00:24). Two full suites at once on serialhub turned a timing test red
# (realmwatch #653 run 1, 905 s under double load; it passed 5/5 alone); a per-lane lock queued only that lane's own runs.
#
#   heavy-run.sh [--wait SECS] [--who NAME] -- CMD [ARG...]
#   heavy-run.sh --probe      is this host free for a heavy job? 0 free (no live run queued, the lock free) · 75 busy
#                             (the line says who); takes no ticket, runs nothing. For a host picker (--host auto).
#
# One flock on one path per host (HEAVY_RUN_LOCK, default ~/.cache/heavy-job.lock). Free: CMD runs at once. Held:
# it says who holds it (lane, host, pid, start time, working dir, command), waits up to SECS (default 2700 = 45 min;
# 0 = do not wait), and says again whenever the holder changes. Not acquired in time: exit 75, CMD never ran.
# A --small job stopped at its 900 s cap: exit 76 (see LONG CLASS AND THE 15-MIN RULE); the hold cap of a heavy job
# leaves timeout's own 124 (137). Otherwise the exit status is CMD's own. Waiters are served first come, first served through a ticket queue
# (LOCK.queue/, below): a run never takes the lock while an earlier live run is still waiting for it. A heavy-run
# older than the queue still shares the lock (one job at a time holds) but does not wait its turn.
#
# Only this wrapper holds the lock; CMD runs with fd 9 closed. A job that leaves a process behind (a test suite's
# stray `sleep infinity`, measured on serialhub 2026-12-15: it held the host for 45+ min after its suite ended) can
# never keep the host locked. The trade-off: if this wrapper itself is killed, the lock frees while CMD may still run.
# The holder file (LOCK.holder) is for people to read, never trusted for a decision: the flock alone decides.
# NAME: --who, else AGENT_MAIL_FROM, else ASK_WHO, else the login user.
# Exit: CMD's status · 65 the job exited 0 and an --expect-artifact PATH is missing or empty · 69 the job runs a compiler (cargo, rustc, go) found on no PATH, or behind a mise shim with no version set (TOOLCHAIN PATH; CMD not run) · 78 its private TMPDIR's base is on a tmpfs (scripts/lane-tmp-run.sh; CMD not run) · 75 not
# acquired in time, or over the ADMISSION CAP to the end of --wait · 22 usage (also a bad admission or hold knob, also a lock path that is a symlink or not a regular file,
# or a queue path that is a symlink or not a directory; a host list or --host that is not host names, and a run, or a
# --probe --small, that cannot read this host's name: see HOST LISTS).
# SUMMARY (Sen 2026-12-23 10:3x, Flow 1e52c57e: a lane's pane went 0% -> 61% of its context in 38 min of three gates):
#   heavy-run.sh --summary LOG [any run options] -- CMD [ARG...]   |   heavy-run.sh --failed LOG
# --summary LOG appends the whole run to LOG (an absolute path; a new file, or a regular one: never a link): a marker
# line, then CMD's stdout and stderr and heavy-run's own lines (wait, host, refusal). The caller sees ONE line:
#   heavy-run: <host> exit <N> in <S>s · <counts> · log <LOG>
# <counts>, read from this run's part of LOG: run.sh's "suites n/n pass" or "suites FAILED k/n: <names>", the bash
# suites' "<name>: N passed, M failed" lines summed, pytest's last "N passed, M failed, … in Ts" tally, and the number
# of failing lines ("FAIL: …", pytest's "FAILED …") with how to see them; no tally: "no counts; last: <last line>".
# The exit status is the run's own; a run that passed but whose capture or LOG write failed is 74. Output a background
# process writes after the run has ended is not kept, and the line says so. --failed LOG prints the failing lines of the
# last --summary run in LOG (22 when LOG is missing or holds no --summary run). --summary does not go with --detach
# (whose LOG already holds the run), --probe, --queue or --failed.
# Env: HEAVY_RUN_LOCK, HEAVY_RUN_POLL (seconds per flock wait, default 60), HEAVY_RUN_QPOLL (the longest a queued
# waiter sleeps between queue looks, default 30, jittered up to half again; see THE WAIT COSTS NO CPU; never under
# HEAVY_RUN_QPOLL_MIN, default 30: a test seam). Each look
# starts ONE python3 for every ticket and holder file (qread; Flow ad0149a0 item nine: it was one per live ticket every 2 s), and
# between looks a waiter starts only sleep and flock (a small or long one also reads MemAvailable: sed and head).
# THE JOB'S LEFTOVERS (Flow d7eec8fa): a job's processes end with its slot. The job runs with HEAVY_RUN_JOB_IDS naming a
# token of its own (appended, ':'-joined, to one it inherited from an enclosing job), and every process it starts inherits
# it, whatever process group, session or parent it ends up in (a setsid child, an orphan of pid 1, a transient scope run
# in place). When the job ends, by its own exit, at its cap, or on a signal to this wrapper, every live process of this
# account whose environment carries the token gets TERM, then KILL after HEAVY_RUN_KILL_GRACE seconds (default 10,
# 0-300), and only then is the slot let go; the run says how many it ended ("N process(es) outlived the job") and
# keeps its own status. Stopping the top process and its group alone let children outlive the slot (a --small ticket's
# capped children ran 4 min past it; orphaned loops held a host's load at 15). A process the job did not start, or one
# that cleared its environment, is not touched; a --detach run started from inside a job is a ticket of its own and
# does not carry the token. Without python3 the run says it could not look, and the job's leftovers keep running.
# Test seams, ignored when unset: HEAVY_RUN_PROC (default /proc: where qread reads a waiter's stat and cgroup for the
# frozen rule) and HEAVY_RUN_CGROOT (default /sys/fs/cgroup: where it reads cgroup.freeze).
#
#   heavy-run.sh --host auto|HOST [--dir DIR] [--wait SECS] [--who NAME] -- CMD [ARG...]
#   heavy-run.sh --detach LOG [any of the above] -- CMD [ARG...]
#
# DETACHED, or capped (friction ffbb05b, 2026-12-19): under memory pressure Claude Code reaps a session's
# background shells, and every gate that ran as one died with it (the lead's watches, a lane's mutant run, two gpu0
# ssh gates). --detach LOG starts this same run (its --host/--dir/--wait/--who) as a transient user unit
# (systemd-run --user --collect, unit heavy-run-<who>-<epoch>-<pid>), stdout and stderr appended to LOG (an absolute
# path in an existing directory), and returns at once: 0 with the unit's name, or 75 when systemd-run could not
# start it (CMD not run). The unit gets PATH (less ~/.claude and what is under it) and every HEAVY_RUN_* variable, nothing
# else of the caller's environment; LOG's last line is `heavy-run: exit N at <time>`, N the run's own status. The unit belongs to the user
# manager, not to the session, so the session's reaper cannot reach it (needs lingering for a run that must outlive
# the login; serialhub and gpu0 linger). An ATTACHED run inside a Claude Code session (CLAUDECODE set) is stopped
# after HEAVY_RUN_ATTACHED_MAX seconds (default 60; the queue wait counts; --queue, a read, is never capped) with exit 124 and a line saying to run it
# with --detach LOG; --attached lifts the limit for a caller that is not reaped (a script, a unit, a person's shell
# under Claude Code that knows better). The cap keys on CLAUDECODE, not on the host: the reaper belongs to the
# session, wherever it calls from, and a session on familiar or katana is reaped the same as one on a lane host.
# Outside a Claude Code session nothing changes. --probe is never limited. A capped run sets HEAVY_RUN_CAPPED=1 for
# what it starts, and a run that finds it set is not capped again: the outer limit already bounds it, and a copy
# that ignored --attached could otherwise cap itself again and again, each in a new process group.
#
# UNDER TIMEOUT (friction 2026-12-29 12:20; Sen 12-29 12:21: bound the job, never the wait): `timeout N heavy-run.sh ... -- CMD`
# counts the queue wait too, so a busy host ends the run before CMD starts, with no result. A run that may wait and whose parent is
# timeout(1) says so once and goes on. The forms that hold: `heavy-run.sh --wait SECS -- timeout SECS CMD`, or --detach LOG.
# Only the direct parent is looked at: a timeout further up (around a shell or an ssh) is not seen.
#
# --host runs the job on a lane host instead of here (Sen 2026-12-15 05:10, Flow 2c575e47: serialhub, gpu0, gpu1).
# `auto` looks at the hosts in HEAVY_RUN_HOSTS (default "serialhub gpu0 gpu1"), in that order, and takes the FIRST
# that its own `heavy-run.sh --probe` calls free (no live run queued, the lock free); when none is free it waits (up to
# SECS) on the first that is reachable and busy, in that host's queue. A host that does not answer over ssh, has no DIR,
# has no copy of this script at the same path (HEAVY_RUN_REMOTE_SCRIPT overrides) or a copy that refuses --probe (older
# than the queue) is skipped and said. The choice is a look, not a claim: the job itself queues and takes the lock on the
# chosen host with this same script, so two jobs never run at once on one host, and a host taken between the look and
# the run only means a wait there. DIR defaults to the current directory; it must exist on the chosen host (a synced tree lags, so
# a gate runs from a clone at the PR head). On the host the job runs in DIR with ~/.local/bin and the mise shims first
# on PATH (go, node, uv). This host, found by its ROUTING name (HOST LISTS: on host lh.site-a.example, --host LH,
# lh.site-a.example. and LH.Site-A.Example all name it; lh.site-b.example does not), is run here, without ssh; any other
# host gets ssh to the name as written. No host usable: 75, CMD never ran. The exit
# status is otherwise the remote job's; 255 can also be ssh's own. The remote login shell must be bash (%q quoting).
# A set HEAVY_RUN_MAX_HOLD goes to the host with the job (the hold is enforced there); no other HEAVY_RUN_* does
# (HEAVY_RUN_MUTANT_HOSTS never: the far side reads its own mutant-ok set, MUTANT-OK GATE HOSTS).
#
#   heavy-run.sh --small [--detach LOG | --attached] [--wait SECS] [--who NAME] -- CMD [ARG...]   |   --probe --small
#
# --small is the size class for a short job (Flow bf75f578): one that needs seconds per step sat a day in a gate host's
# heavy queue and gave up (75), and took 9 min on the caller's host under ionice. It runs on THIS host, never on a
# gate-only host: it refuses --host, and refuses (22, said) when this host's short name is in the gate list
# (HEAVY_RUN_HOSTS, the default above) and not in the lane-host list (HEAVY_RUN_LANE_HOSTS, default "serialhub"; both
# read as HOST LISTS, below). A lane host is a gate host that is also a lane's own host (2026-12-21: a lane
# on serialhub could run its mutant records nowhere on its own host, the perturb bar refusing them as heavy jobs and this
# refusal as small ones); there --small runs as on any other host, perturb and mutant jobs included. An empty
# HEAVY_RUN_LANE_HOSTS makes every gate host gate-only, as before. The job runs as `ionice -c3 nice -n 15 -- CMD`. Small jobs run
# through their OWN lock, HEAVY_RUN_SMALL_LOCK (default ~/.cache/heavy-small.lock), one at a time unless this host's overlay
# gives the small class more slots (SMALL SLOTS below), with the same queue, holder file and waits as the heavy lock, which
# they never touch: a small job never waits on a heavy one, nor a heavy one on it. --probe --small asks the small lock. --detach, --wait, --who and the cap behave as for a heavy job.
# The class is named wherever a run says where and how it runs: the pick line (`heavy-run: on this host (NAME), class
# small`; with --host, `heavy-run: on HOST (...), class heavy`), the holder file (`class=small` or `class=heavy`) and a
# detached unit's first log line (`heavy-run: unit UNIT, class C, started TIME`).
#
# GATE CAPACITY (2026-12-20: one lane held all three gate hosts while 13 tickets waited):
# - SLOTS: a heavy job takes one of N slots on this host: slot 1 is LOCK itself (so an older copy that knows one lock
#   still counts against slot 1), slot K is LOCK.K, each with its own holder file (LOCK.holder, LOCK.K.holder). N is
#   HEAVY_RUN_SLOTS, else this host's short name in HEAVY_RUN_HOST_SLOTS (default "serialhub=2 gpu0=2 gpu1=2"), else 1;
#   1-8, else 22. The queue stays one line: the run with K live tickets ahead takes a free slot only while more than K
#   are free, so arrival order holds. The taken slot's lock is moved to fd 9, which the job never gets.
# - SMALL SLOTS (2027-01-01): the small class takes N slots the same way (slot 1 the small lock, slot K LOCK.K, the same
#   queue, slice and --queue/--probe counts). N is .heavyRun.smallSlots of THIS tree's config.json merged with this host's
#   overlay (scripts/lib/config_merge.py, the host by its own name: DREAMTEAM_HOST is not read here); absent, 1; anything
#   but 1-8 is 22. No caller variable raises it: HEAVY_RUN_CONFIG is not read for it, and HEAVY_RUN_SMALL_SLOTS (the tests)
#   may only lower it; a value that is not 1-8 or not lower is ignored. An overlay that config_merge.py calls invalid
#   gives 1. HEAVY_RUN_SLOTS and HEAVY_RUN_HOST_SLOTS stay the heavy class's.
# - HOLD CAP: a heavy job holds its slot at most HEAVY_RUN_MAX_HOLD seconds (0 = no cap; this cap is
#   for heavy jobs only). Unset, it is 3600, or 7200 for a FULL RUN (Flow 767715af: two green full runs were killed at 3600): a CMD
#   word, or a line that is not a comment in the script CMD runs (found as for the PERTURB BAR, one level), names
#   tests/run.sh. A set value is kept, above or below. By name only: `cd tests && bash run.sh` is not seen. At the cap the whole job (its own process group, through timeout) gets TERM, then KILL 30 s later; the run
#   says so and its status is timeout's (124, or 137). The holder line says the slot and when the hold ends
#   (`slot=K/N until=HH:MM`), so every waiting line names who holds and until when. It also says when the run was
#   submitted (`start=T submitted=S`: start= is when it took the slot, submitted= when it entered the queue; Flow
#   ad0149a0: a 04:24 submit that took the slot at 04:59 read as a 04:59 submit jumping an older waiter). The queue
#   is first come, first served per class (ticket queue, below): the oldest live waiter of the class takes a freed slot.
#   Two exceptions, each keeping its place for when it ends: a waiter under its memory floor (MEMORY FLOOR), and a waiter
#   whose cgroup is frozen (cgroup.freeze 1 on its cgroup or one above it, read under HEAVY_RUN_CGROOT; Sen 05:44
#   2026-12-25: three frozen head waiters stalled a gate host's heavy class with two slots free). A run that is sent TERM, INT or
#   HUP passes it to the job's process group.
# - SHARD (Flow a923bd22, Sen 2026-12-27 03:59 (c): push-target-guard's ~301 mutants at ~64 s each are ~5.4 h, far past
#   the 900 s --small cap): --shard I/N (1 <= I <= N <= 999, no leading zero) sets HEAVY_RUN_SHARD=I/N for the job,
#   which takes its K-th mutant when (K-1) % N + 1 == I (scripts/lib/heavy-run-shard.sh), so N --small tickets
#   1/N .. N/N run every mutant exactly once. Only on the mutant path: the job must be a perturbation (as the PERTURB
#   BAR reads it) AND a CMD word or a non-comment line of its job script must name HEAVY_RUN_SHARD or
#   heavy_run_shard_take; a job that ignored it would run every mutant in each ticket. A bad spec, a second --shard,
#   or --shard with --probe, --queue or --failed: 22, CMD not run. HEAVY_RUN_SHARD is never taken from the caller's
#   environment. --detach, --host and the attached cap pass --shard on; the PERTURB BAR still applies.
#   RECORDS (#793 Oracle r1, comment 8129669618): a sharded run names its shard in every record it writes: the job
#   record and the queue ticket (` shard=I/N` after class=), the holder line (the same), the --detach line, and a
#   detached unit's start line (`class C, shard I/N, started`) and a `heavy-run: shard I/N exit R` line just before its
#   last line, which stays `heavy-run: exit R at <time>`. A SET IS GREEN only when each of 1/N .. N/N has its own exit
#   0 at one head: no tool joins the tickets, so a ticket that ended 75 (never got a slot) or was never submitted is a
#   missing shard, not a green one; count the shard exit lines. Size --wait for the queue: tickets submitted together
#   run one at a time in the small slot (up to 900 s each), so the last of N waits up to about N x 900 s.
# - PERTURB BAR: a perturbation or mutant run never runs on a gate host (HEAVY_RUN_HOSTS): a heavy run whose target is
#   a gate host (this host when it is in the list, --host auto, or a --host in the list) is refused (22, CMD not run)
#   when a CMD word's last path part names perturb or mutant, or the job script CMD runs (its program, or an
#   interpreter's first operand, past env, timeout, nice and the like) is a readable file with such a word on a line that
#   is not a comment, read whole (Flow 6c4676a8, 80c91003: a data file the job reads is not looked at). Run those with
#   --small on the lane's own host (a lane host on the gate list
#   included: the bar is for heavy runs only, and HEAVY_RUN_LANE_HOSTS never lifts it). The look is by name and
#   one level deep, not a proof: the hold cap bounds what it misses.
#   MUTANT-OK GATE HOSTS (Flow 654c8f86: with one host for every mutant run, its 3 h dark on 2026-12-30 stalled every
#   mutant run in the fleet): a gate host takes a heavy perturb or mutant job aimed at it by name (this host, or
#   --host NAME) only when the MUTANT-OK SET of the host that checks the bar names it. That set is HOST-OWNED (PR 898
#   r1: a bar its own caller can lift is not a bar): it is read from MUTOK_FILE (a constant below,
#   /etc/heavy-run/mutant-ok-hosts, one HOST LIST), and counts only when it is a regular file, not a symlink, owned by
#   uid MUTOK_OWNER (0) and writable by that owner alone, every entry a host name; otherwise it is ignored and said
#   (an empty set: mutant runs fail closed, and every other run on the host goes on, never 22 for this file). No file:
#   an empty set, the bar as before. The path and owner are constants, never the environment, and nothing sends the set over ssh: a
#   --host run is checked here (this host's set must name the target) and again on the far side against its own set,
#   so both must. HEAVY_RUN_MUTANT_HOSTS (a HOST LIST) only NARROWS: when set, the target must be in it too; an entry
#   the set does not name is ignored and said; set and empty turns mutant runs off; it is not sent over ssh either.
#   MUTOK_NEVER (serialhub) refuses even when its own set names it: the lane host's heavy slot stays for gates; its
#   mutants use --small and --long. Nothing else changes
#   for such a job: it takes a ticket in the same heavy queue, behind every run already waiting, under the same lane
#   cap, admission limits, load hold and hold cap; it is never put ahead of a gate run. Every gate host not in the set
#   keeps the bar exactly, and --host auto keeps it whatever the set says (it may pick an unflagged host: name the
#   host). A same-user caller can still run a copy of this script it changed (HOST LISTS: not a privilege boundary);
#   the set is out of reach of heavy-run's own inputs (flags, environment, ssh), which is what the bar needs.
# - LONG CLASS AND THE 15-MIN RULE (Flow 5400d0a0, Sen 12:1x 2026-12-22: a 9000-s perturbation held familiar's small
#   slot 2.5 h while two 2-min gates waited): --long is --small's twin for a job past 15 min (this host only, never a
#   gate-only host, ionice and nice, the memory floor, no cap) through its OWN lock, HEAVY_RUN_LONG_LOCK (default
#   ~/.cache/heavy-long.lock), so a long job never takes the small slot and a small job never waits on it. --small and
#   --long together are 22.
#   THE CAP (Flow d573fa5a, 2026-12-25: long --small runs held the one slot until queued jobs ran out of --wait): a
#   small job is stopped 900 s after it STARTS (the queue wait does not count), by the same `timeout -k 30` inside the
#   run that bounds a heavy hold, attached or detached, never from outside. Exit 76 and one line: resubmit without
#   --small. HEAVY_RUN_SMALL_CAP may only lower it (the tests); no variable lifts or raises it.
#   THE MARK: the holder line carries `long-after=HH:MM` (HEAVY_RUN_SMALL_WARN seconds, default 900; 0 = no mark), so
#   every waiting line says when it passes; a mark under 900 s is also warned once in the job's own log. The wrapper
#   keeps the mark (one sleep it waits on beside the job; bash 5.1+ for wait -n -p, else no mark, said).
# - THE WAIT COSTS NO CPU (Sen 2026-12-26 16:2x, friction 5f7e122: nyx measured 32 waiters on gpu0 and 23 on gpu1 forking 20-27 times a
#   second each, 3.5-4 cores per gate host, about 45% of gpu0's load, slowing the very gates the queue held). A queued waiter used to wake
#   every 2 s and rescan the queue (a python3 per live ticket, twice a look): O(n) forks a look, O(n squared) for n waiters. Now it BLOCKS on a
#   slot lock (a shared flock, let go at once: the kernel wakes it when a holder ends, no process runs while it waits) for at most
#   HEAVY_RUN_QPOLL seconds (default 30) plus a jitter of up to half of that, so a queue does not look in step; then it looks once. A release
#   wakes the whole queue at once; the oldest ticket still alone takes the lock, in arrival order. With several slots it blocks on each in
#   turn, 5 s a slice (one flock, no queue scan), so a slot that frees while it watches another is noticed within 5 s. A lock that is free but not ours to
#   take (the oldest ticket has not taken it yet) is not a wake: it sleeps a second before looking again, so it cannot spin. The memory-floor
#   and lane-cap waits (no lock to block on) look every HEAVY_RUN_QPOLL too. A probe (--probe, --host auto's check) can read busy for the
#   instant a waiter holds the shared lock: it only picks another host.
# - LANE CAP (Sen 2026-12-24 12:39, Flow row 61837b19: one lane ran SIX units at once on serialhub, load 72, and the plan's JP-facing gate
#   waited two hours): a lane (the --who name) may have at most HEAVY_RUN_LANE_CAP units RUNNING on this host (default 2; 0 = no cap; 1-8;
#   anything else is 22), counted across the heavy, small and long classes from the holder files (who= this lane, pid alive: a stale file
#   is not a running unit). A submit above it waits like a job under the memory floor: no slot, its ticket marked so other lanes go first,
#   said once ("lane cap: ...") and runs, in its own class, when one of the lane's units ends; the wait counts against --wait (75, CMD not
#   run, when it runs out). A --detach unit waits inside its own unit, so the caller's session is never held. Waiting units are not running
#   units: submitting more than the cap queues them, it does not break the cap.
#   ONE WHILE ANOTHER WAITS (2026-12-26 17:40 rule: one heavy slot per lane per host while anyone else waits): a lane with a unit running
#   drops to cap 1 while another lane has a live ticket here (any class) waiting for a slot with FEWER units running than this lane; the
#   line says "cap 1 while another lane waits with fewer units running". Strictly fewer, so two lanes at one unit each never both step
#   aside and leave a slot idle. A set-aside ticket (its line starts with "mem": waiting for memory, on its own lane cap (on=lane)
#   or behind the lead's next mark (on=next)) waits on something a slot will not
#   give it, and does not count. Cap 0 stays off; cap 1 is already 1. The scan is one python3 a look, and only while it could change the
#   answer (cap 2+, 1 <= running < cap); it fails open to the plain cap.
# - PARALLEL CAP (2026-12-30: a lane host stood at load 25-30 on 8 cores, over the admission cap, and the largest share was one unit
#   running four mutants at once): on a lane host (HEAVY_RUN_LANE_HOSTS), in every class, a job runs at most HEAVY_RUN_PARALLEL mutants
#   side by side (default 2; it can be set to 1; anything else is 22). This script cannot count mutants inside a job, so the job is
#   told: HEAVY_RUN_PARALLEL is in its environment, and JOBS, MUTANT_JOBS and PERTURB_JOBS, the names the mutant runners read, are set
#   to it when unset, not a plain number, or above it; a lower number stays. A runner that takes its number from anywhere else (an
#   argument, a value set inside the job) must read HEAVY_RUN_PARALLEL itself. Elsewhere the environment is left as it was.
# - MEMORY FLOOR (small and long classes; 2026-12-20: three small jobs at once beside a gate and a mine left the lead host 549 MB):
#   a small job starts only while MemAvailable is at least HEAVY_RUN_MEM_FLOOR_MB (default 6144; 0 = no floor). Under
#   its floor a job waits in line WITHOUT taking a slot: its ticket says "mem who=... floor=..." and does not count as
#   ahead, so a later job whose own floor holds goes first (friction 0a8ffd0: a 6144 job holding the lock while it
#   waited for memory starved every 4096 job behind it for hours); when memory returns its ticket counts again, in its
#   old place. The wait is said once and named in every waiting line and --probe; 75 with CMD not run when the floor
#   never holds inside --wait. The floor is read again once the lock is taken; under it the lock is let go at once.
#   --probe --small says busy below it. HEAVY_RUN_MEMINFO (default /proc/meminfo) is where it reads.
# - ADMISSION CAP (Flow ad0149a0, 2026-12-25: three gate hosts reached a 1-min load of 33-69, because a job was
#   admitted by its own class's slots alone, blind to jobs started any other way and to the other classes' units):
#   every class (heavy, small, long) starts only while this host's 1-min load is under HEAVY_RUN_MAX_LOAD (decimal;
#   default 1.5 x nproc) AND fewer than HEAVY_RUN_MAX_PAYLOAD (whole number; default 6) heavy-run units have a working
#   payload, both read by scripts/heavy-run-meter.sh (HEAVY_RUN_METER; its header has the rule for "working": a
#   heuristic for a cooperating fleet, read from command lines, never a security boundary; xreview r1 of #681). The
#   check comes after the queue, with the slot held (so arrival order holds while the host is over; the holder line
#   says `admitting`), under one host-wide admission lock (HEAVY_RUN_ADMIT_LOCK, default ~/.cache/heavy-admit.lock,
#   shared by every class). Over the cap: the lock is let go, one line names the reading, and the run sleeps
#   HEAVY_RUN_ADMIT_POLL seconds (default 30, and never less: a waiter costs CPU), or what is left of --wait, and reads
#   again. The wait counts against --wait: at the deadline 75, CMD not run (--wait 0: one reading). The meter's own
#   time is bounded by what is left of --wait (at most 20 s), and a reading that returns at or after the deadline runs
#   nothing (75), save --wait 0's one first reading (xreview r1 of #681, item 2). The admission lock is NOT a queue:
#   who takes it next is the kernel's pick, so with a finite --wait a run that keeps losing it ends in 75, never runs
#   late. THE SETTLE RECORD (item 1): under the cap the run writes the time of its start to HEAVY_RUN_ADMIT_LOCK.start
#   (whole then renamed, under the lock), once at admission and again right after the job is launched (the lock held
#   between the two, so the window runs from the job's own first process, a slow launch included); the next admitter,
#   under the lock, waits until that time plus HEAVY_RUN_ADMIT_SETTLE seconds (default 15; 0 = no settle; 1-9 are 22:
#   the meter counts a process from its 10th second) before it reads the meter. The record is a file, so it outlives
#   the wrapper: a run killed after admission, or its whole unit, still keeps the next start out for the window. A
#   record from the future (the clock went back) holds at most one settle. The race bound: one start per user per
#   settle window, whatever the class; a job outside a heavy-run unit is seen by the load alone, which lags.
#   PER USER, not per host: the lock, the record and the meter's `systemctl --user` units are this account's. On the
#   gate hosts every lane runs as one account, so per user is per host there; a second account has its own cap.
#   The meter unreadable (it failed, or its line is not one): over the cap, said, until it reads or --wait ends.
#   THE DEFAULTS ARE THE CAP: load 1.5 x nproc and payload 6 (round 1 of #681 confirmed them as intended). 0 turns
#   a limit off, deliberately, never an error (both 0: no meter, no lock, no record). A knob that is not its shape
#   is 22 (HEAVY_RUN_MAX_LOAD up to 99999.999, HEAVY_RUN_MAX_PAYLOAD 0-999, HEAVY_RUN_ADMIT_POLL whole seconds,
#   HEAVY_RUN_ADMIT_SETTLE 0 or 10-999; HEAVY_RUN_MAX_HOLD, for a heavy job, 0-999999, which used to fall back to 3600 unsaid). --probe and
#   --queue never read it (--probe is never limited). A --host run is checked on the far host by its own heavy-run:
#   the run sent there carries HEAVY_RUN_MAX_HOLD, HEAVY_RUN_MAX_LOAD and HEAVY_RUN_MAX_PAYLOAD when they are set here
#   (friction 2026-12-25 04:26: a granted longer hold was lost over ssh). A --detach unit carries every HEAVY_RUN_*.
#
#   heavy-run.sh --queue [--json] [--small | --long]
#   heavy-run.sh --next PID|WHO --reason WHY [--small | --long] [--host HOST]
#
# THE LEAD'S NEXT MARK (Flow 3ae7fdd0, 2026-12-27; a small rewrite of the idea in dreamteam#526, closed unmerged): the
# lead marks ONE live queued ticket of a lock (this host's, per class) to go next, with a reason (required, one line).
# WHO IS THE LEAD: lead.session ($LEAD_WATCHDOG_STATE, default ~/.local/state/dreamteam/lead.session, written by
# scripts/lead-session-write.sh), read by `lead-stamp --am-i-lead` beside this script: its pane= line is this process's
# tmux pane. Anyone else: 77 (EX_NOPERM), nothing marked or logged. With --host the check is made HERE (the lead's host;
# gate hosts hold no lead.session) and the mark is written by the far host's own copy over ssh, told the internal
# --lead-checked HOST. Every one of these checks reads only the environment: lead-stamp trusts TMUX_PANE and
# LEAD_WATCHDOG_STATE, and --lead-checked needs only SSH_CONNECTION to be set (a variable, not proof of an ssh login).
# Every lane runs as the same user and can set them, so the mark is the lead's record plus a log line written first,
# not an authorization boundary (a forged by= is possible; a mark with no log line is not). The ticket is named by its
# waiter's pid or by its who (exactly one live waiting ticket of that who, else 22). One mark per lock at a time: a
# second is refused (75, naming the first) while the marked ticket still waits; a mark whose ticket is gone counts as
# none. The one-mark check, the log line and the mark are one step under LOCK.next.lock, so two --next calls cannot both
# pass the check; the mark is cleared under the same lock, and only while it still names the ticket that left. A marked
# waiter that is stopped (SIGSTOP) holds every other waiter until its own --wait deadline, as a stopped head of the line
# does, but a mark can promote it from any place. The mark is LOCK.next (one line `ticket= who= reason= by= at=`); every mark is one line in LOCK.next.log
# (`at= by= host= class= ticket= who= reason=`). The marked ticket counts no ticket ahead of it and every other
# waiter counts it ahead, so it takes the next free slot; nothing else changes order. It never stops a running job and
# takes one slot like any run; a waiter that wins a slot and then finds the marked ticket ahead of it gives the slot
# back, and so does one that holds the slot over the admission cap, at each reading, while its job has not started. The mark goes when its ticket leaves the line (started, or gave up). --queue lists the marked ticket first
# with its reason ("next" in JSON, null on the others); a waiter's still-waiting line names it.
#
# --queue is a read for a gate-hosts card: who holds this host's lock (from the holder file, since when) and the live
# runs waiting for it in arrival order, each with who queued it, its class and since when; never a working directory or
# a command. It takes no ticket, removes nothing and runs nothing; exit 0 (22 for usage). Each ticket now holds one line
# `who=W class=C since=T`; a ticket written by an older copy is empty, so its who is unknown (null in JSON); a dead
# waiter's ticket is skipped, not removed. --json prints one object: {"host", "class", "free", "holder": null or
# {"who", "since"}, "slots", "free_slots", "holders": [{"slot", "who", "since"}], "queue": [{"position", "who", "class",
# "since", "memory", "lane_cap", "next"}], "disk": {"mount", "free_gb", "floor_gb"}, "last": null or {"who", "class", "exit", "end"}}. On
# an N-slot host every held slot is read: "free" is any slot free, "holder" is the first held slot's, and the line reads
# `F of N slots free; held by A since T, B since T`. --small and --long read their own locks. A waiter under the memory
# floor ("mem who=W ...") is listed by W with memory true, one on its own lane's cap with lane_cap true instead; its ticket says who=W again when memory returns (dc09d9ff,
# 2026-12-22). "disk" is the free space of the filesystem --queue runs in, by df (HEAVY_RUN_DF), with the floor a run
# here would meet; asked even at floor 0, never a refusal (null when df gives no number); the mount point names it,
# never the working directory. "last" is the class's last finished run, from LOCK.last, which every run writes whole
# (temp file, then rename) as it ends: who, class, its exit status and when; a run killed by SIGKILL writes none.
#
# FREE-SPACE PREFLIGHT (Sen 2026-12-22 11:4x: a GPU gate host reached 51 MB free and a gate died mid-rsync; a lane host's root
#   filled at 05:10 the same day). Before a job takes a ticket or a slot, the filesystem of its working directory must
#   have at least the floor free: --min-free-gb N, else HEAVY_RUN_MIN_FREE_GB, else 10 (whole GB, 0-99999; anything
#   else is 22). The host overlay's .heavyRun.minFreeGB (config.json merged with config.<host>.json, or HEAVY_RUN_CONFIG)
#   can only RAISE it; a value there that is not a whole number is ignored. Under the floor, or when df cannot say
#   (unknown is never plenty), the run is 75 with one line naming the host, the free GB and the floor: CMD never runs,
#   no ticket or holder file is written, so the queue does not count it. 0 turns it off (df is not asked). --probe
#   answers 5 "low on disk", and --host auto names such a host and never picks it (not even as the busy fallback).
#   A run sent to another host (--host) is measured there, by that host's own heavy-run. HEAVY_RUN_DF is the seam.
#
# TOOLCHAIN PATH AND THE COMPILER PREFLIGHT (friction 85ea0b0, 2026-12-22: a job started over ssh or as a detached unit
#   has the login-less PATH, so a Rust job built nothing and compared two empty outputs, and a Go job died with "no go").
#   Every job run on this host gets the user's toolchain dirs APPENDED to its PATH, each only when it is a directory:
#   HEAVY_RUN_TOOLPATH (colon-separated; empty adds none), default ~/.local/bin, the mise shims and ~/.cargo/bin.
#   Appended, so a tool the caller's PATH already finds is still the one that runs. Then, before a ticket or a slot: a
#   job that runs cargo, rustc or go (`go build`, `go test` ...), in its CMD words or on a non-comment line of a file
#   it names (one level, like the perturb bar), and whose compiler is still on no PATH, is 69 with one line naming the
#   compiler; CMD never runs. A job that runs none of them is not asked. The look is by name, not a proof. When the
#   compiler found is a mise shim (in a mise/shims dir, or a link to the mise binary), it is asked for its version in
#   the job's cwd (`go version`, `cargo --version`; 30 s); a shim with no version set for its tool exits nonzero, and
#   the run is 69 with one line naming the shim and its first error line. A real binary is not asked. A job's
#   own exit 127 (command not found) is its status, never 0.
#
# --expect-artifact PATH (repeatable; opt-in, the hook a build gate adopts: its job passes the binary it built). PATH is
#   relative to the job's working directory (with --host, DIR on the far host), or absolute. When the job exits 0 and
#   a named PATH is missing or 0 bytes, the run says `heavy-run: artifact missing: PATH` or `heavy-run: artifact
#   empty: PATH`, one line per such PATH, and exits 65: a build that produced nothing is never a pass, and nothing is
#   compared against it. A nonzero job exit is the run's status as it is, unread. Without the flag nothing changes.
#   Detached, capped and --host runs carry it.
#
# HOST LISTS (HEAVY_RUN_HOSTS, HEAVY_RUN_LANE_HOSTS, HEAVY_RUN_MUTANT_HOSTS and the mutant-ok file's text; one reader,
# hostlist(), for the --small refusal, the perturb bar and --host auto): entries are separated by spaces, tabs, newlines, commas or semicolons; an empty entry is skipped; every
# entry is lowercased. Both lists, and an explicit --host, are read once, before any class goes its way: a heavy job,
# --small, --probe (heavy or small), --host, --detach and the cap alike. An entry (or --host) that is not a host name is
# 22, CMD not run, nothing started: a list that cannot be read never silently drops a gate host. A host name: labels
# split by dots, each 1-63 of a-z, 0-9 and hyphens, never starting or ending with a hyphen, none empty; one root dot
# allowed at the end; 253 at most without it. Two uses, two rules. GATE CLASS (the --small refusal, the lane list, the
# perturb bar): two names are the same host when their IDENTITY is: lowercased, the root dot dropped, the short name (the
# part before the first dot); conservative, so a gate host is never missed for its domain. ROUTING (--host NAME and
# --host auto: run here or over ssh): a name is this host only when, lowercased and its root dot dropped, it equals
# this host's own name as read (below), or is this host's bare short name; a name in another domain is another host,
# reached over ssh by the name as written. This host's name is read once: hostname -s, else hostname; it counts only
# when the command that gave it succeeded and the whole of it is a host name (the rule above). A run (or --probe
# --small) without such a name is 22: it cannot tell whether it is on a gate host. A
# heavy --probe runs nothing and still answers. The boundary: under the DEFAULT lists gpu0 and
# gpu1 refuse --small, and every gate host refuses a heavy perturb or mutant run. Both lists are the caller's own
# environment, so a caller who sets them decides the exception (HEAVY_RUN_LANE_HOSTS=gpu0 lets --small run on gpu0). That
# is configuration, the same authority that already sets the lock paths, PATH and CMD; it is not a privilege boundary,
# and nothing here stops a same-user caller who means to get round it.
#
# JOB RECORD (Flow 4c8b80bf, plan-62 2026-12-17: a day of plan-gate waits had to be rebuilt by hand): every run that
# queues on this host's lock appends ONE line to HEAVY_RUN_JOBLOG (default ~/.local/state/heavy-run/jobs.log) when it
# ends, whether its CMD ran or it gave up (75):
#   end=<ISO time> host=<short name> who=<NAME> class=heavy|small|long queue=<live runs ahead at entry> holder=<who> wait=<s>
#   run=<s> exit=<status> cmd=<first 120 printable chars>
# holder is the who= of the run holding the lock at entry (on an N-slot host the first held slot; its holder file, pid alive), or - when none. The line is written by the run that holds the queue
# and the lock, so a --detach, a capped or a --host run is recorded once, on the host where it ran (a --host run on
# its far host's own log). --probe and usage errors record nothing. One printf with O_APPEND (a line under 4 KiB):
# lines from runs ending together never interleave. A log path that is a symlink or not a regular file, or a write
# that fails, is said on stderr and never changes the run's exit status.
#
# SIDE PROCESSES (friction 2026-12-16 08:28: eight CPU hogs beside a load test ran as `timeout 900 sh -c 'busy loop'`
# and were stopped with SIGKILL to the timeout pids; SIGKILL never reaches what timeout started, so the loops ran
# orphaned for 100 min and skewed every job timed on that host):
#   heavy-run.sh --side start FILE [--owner PID] [--max SECS] [--log FILE] -- CMD [ARG...]
#   heavy-run.sh --side stop FILE [--grace SECS]   |   heavy-run.sh --side status FILE
# start runs CMD (stdin /dev/null, stdout and stderr appended to --log, default /dev/null, fd 9 closed) as the leader
# of a process group of its own (setsid), writes FILE (`pgid=P start=T owner=O max=M`; an existing FILE is never
# overwritten: 22) and says the pgid. Everything CMD starts is in that group unless it leaves it itself (setsid,
# systemd-run): that is outside the claim. A WATCHDOG in the group ends the whole group (TERM, 2 s, KILL) when the
# owner is gone (default the caller, $PPID: run start as a plain command, not inside $( ), whose subshell may be the
# parent; --owner 0 = none) or after --max seconds (default 3600; 0 = none), so a caller killed with SIGKILL leaves
# nothing running for longer than about a second. stop sends TERM to the group (kill -- -P), waits up to --grace
# seconds (default 5), then KILL, then counts the group's members that are not zombies: 0 survive is exit 0 and FILE
# is removed; any survivor is exit 1, said with the count, FILE kept. A FILE whose leader pid is now another process
# (its start time differs) is 3, nothing signalled. With the leader gone, a FILE can outlive its group (the watchdog never
# removes it) and the number can be another group's by now, so every live member must have started after the recorded
# leader and within --max of it, else 3. With --max 0 only the first half is checked. status says the live members. No lock, queue or class is touched; 22 usage or no FILE, 75 when
# setsid is missing or the group does not form (CMD then killed, nothing recorded).
set -uo pipefail

usage() { echo "usage: heavy-run.sh [--small | --long | --host auto|HOST [--dir DIR]] [--detach LOG | --attached] [--wait SECS] [--min-free-gb N] [--who NAME] [--expect-artifact PATH]... [--summary LOG] [--shard I/N] -- CMD [ARG...]  |  heavy-run.sh --failed LOG  |  heavy-run.sh --probe [--small | --long]  |  heavy-run.sh --queue [--json] [--small | --long]  |  heavy-run.sh --next PID|WHO --reason WHY [--small | --long] [--host HOST]  |  heavy-run.sh --side start|stop|status FILE ..." >&2; exit 22; }
clean() { local LC_ALL=C c=${1-}; c=${c//[![:print:]]/?}; printf '%s' "${c:0:${2:-200}}"; }   # bytes: every unprintable one is ?, then at most $2; builtins only (the wait loop calls it)
lc() { printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z'; }
okname() {   # $1, lowercased: a host name, label by label (see HOST LISTS in the header)
  local n=${1%.} re='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$'
  [ -n "$n" ] && [ "${#n}" -le 253 ] && [[ "$n" =~ $re ]]
}
ident() { local n; n=$(lc "$1"); printf '%s' "${n%%.*}"; }   # the GATE CLASS identity, never routing (the root dot goes with the domain): see HOST LISTS
hostlist() {   # $1 a host list's name, $2 its text; sets HL (see HOST LISTS in the header). Never call it inside $( ): it exits
  local t e parts=(); HL=()
  t=$(printf '%s' "$2" | LC_ALL=C tr 'A-Z' 'a-z'); t=$(printf '%s' "$t" | LC_ALL=C tr ',;\t\r\n' '     ')
  read -r -a parts <<< "$t"
  for e in "${parts[@]}"; do
    okname "$e" || { echo "heavy-run: $1 holds an entry that is not a host name: $(clean "$e" 64) (entries are host names, separated by spaces, tabs, newlines, commas or semicolons)" >&2; exit 22; }
    HL+=("$e")
  done
}

# --side (see SIDE PROCESSES in the header): one process group per record, by setsid; never the lock, queue or classes
side_stat() {   # $1 a pid: sets PS_ST PS_PG PS_T (state, pgid, start time) from /proc/PID/stat, the comm (which may
  # hold spaces and parens) skipped; 1, all three empty, when it is gone
  local s f; PS_ST=""; PS_PG=""; PS_T=""
  { read -r s < "/proc/$1/stat"; } 2>/dev/null || return 1
  read -r -a f <<< "${s##*) }"
  PS_ST=${f[0]:-}; PS_PG=${f[2]:-}; PS_T=${f[19]:-}
  [ -n "$PS_T" ]
}
side_count() {   # $1 a pgid: its members that are not zombies
  local p n=0
  for p in /proc/[0-9]*; do
    side_stat "${p#/proc/}" || continue
    [ "$PS_PG" = "$1" ] && [ "$PS_ST" != Z ] && n=$((n + 1))
  done
  echo "$n"
}
side_read() {   # $1 a record: sets SPG, SST; 22 when there is none or it does not read
  [ -f "$1" ] && [ ! -L "$1" ] || { echo "heavy-run: --side: no record at $(clean "$1" 160)" >&2; exit 22; }
  local l; read -r l < "$1" || l=""
  [[ "$l" =~ ^pgid=([1-9][0-9]*)\ start=([0-9]+)\ owner=[0-9]+\ max=([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" != 1 ] \
    || { echo "heavy-run: --side: the record $(clean "$1" 160) does not read (pgid=N start=T owner=O max=M)" >&2; exit 22; }
  SPG=${BASH_REMATCH[1]}; SST=${BASH_REMATCH[2]}; SMAX=$((10#${BASH_REMATCH[3]}))
}
side_ours() {   # 0 when the group is still the record's: its leader is the same process (same start time, a zombie's too),
  # or is gone and every live member started after it and, with a --max, within --max and a minute's margin of it
  # (start times are clock ticks since boot, so a record from before a reboot fails here as well); 1 otherwise
  local p hz
  if side_stat "$SPG"; then [ "$PS_T" = "$SST" ]; return; fi
  hz=$(getconf CLK_TCK 2>/dev/null); [[ "$hz" =~ ^[1-9][0-9]*$ ]] || hz=100
  for p in /proc/[0-9]*; do
    side_stat "${p#/proc/}" || continue
    [ "$PS_PG" = "$SPG" ] && [ "$PS_ST" != Z ] || continue
    [ "$PS_T" -ge "$SST" ] || return 1
    [ "$SMAX" = 0 ] || [ "$PS_T" -le $((SST + (SMAX + 60) * hz)) ] || return 1
  done
  return 0
}
side_main() {
  local verb=${2:-} rec=${3:-} owner=$PPID max=3600 grace=5 log=/dev/null
  [ -n "$rec" ] || { echo "usage: heavy-run.sh --side start FILE [--owner PID] [--max SECS] [--log FILE] -- CMD [ARG...]  |  --side stop FILE [--grace SECS]  |  --side status FILE" >&2; exit 22; }
  shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      --owner) [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]{1,9}$ ]] || side_main; owner=$((10#$2)); shift 2 ;;
      --max)   [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]{1,7}$ ]] || side_main; max=$((10#$2)); shift 2 ;;
      --grace) [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]{1,4}$ ]] || side_main; grace=$((10#$2)); shift 2 ;;
      --log)   [ $# -ge 2 ] && [ -n "$2" ] || side_main; log=$2; shift 2 ;;
      --) shift; break ;;
      *) side_main ;;
    esac
  done
  case $verb in
    start)
      [ $# -ge 1 ] || side_main
      [ ! -e "$rec" ] && [ ! -L "$rec" ] || { echo "heavy-run: --side start: $(clean "$rec" 160) exists; a record is never overwritten (stop it, or name another)" >&2; exit 22; }
      command -v setsid > /dev/null || { echo "heavy-run: --side start: no setsid on PATH; CMD not run" >&2; exit 75; }
      local ost=0
      if [ "$owner" != 0 ]; then
        side_stat "$owner" && [ "$PS_ST" != Z ] || { echo "heavy-run: --side start: owner pid $owner is not running; CMD not run" >&2; exit 22; }
        ost=$PS_T
      fi
      : >> "$log" 2>/dev/null || { echo "heavy-run: --side start: cannot write the log $(clean "$log" 160); CMD not run" >&2; exit 22; }
      local dsig=(); env --default-signal=INT,QUIT true 2>/dev/null && dsig=(env --default-signal=INT,QUIT --)
      # The leader: setsid makes it a session and group leader (this script runs without job control, so its child is
      # never a group leader and setsid does not fork: the pid is the pgid). It starts the watchdog in the group, then
      # becomes CMD. The watchdog ends the WHOLE group (itself included) when the owner is gone, or is another process
      # (start time), or at --max seconds: TERM, 2 s, KILL. A TERM to the group (a stop) ends the watchdog at once.
      setsid "${dsig[@]}" bash -c '
        o=$1 ost=$2 max=$3; shift 3
        (
          trap "exit 0" TERM; exec < /dev/null; t0=$SECONDS
          while sleep 1; do
            [ "$max" = 0 ] || [ $((SECONDS - t0)) -lt "$max" ] || break
            [ "$o" = 0 ] && continue
            { read -r s < "/proc/$o/stat"; } 2>/dev/null || break
            r=${s##*) }; read -r -a f <<< "$r"; [ "${f[19]}" = "$ost" ] && [ "${f[0]}" != Z ] || break
          done
          trap "" TERM; kill -TERM 0; sleep 2; kill -KILL 0
        ) &
        exec "$@"' heavy-run-side "$owner" "$ost" "$max" "$@" < /dev/null >> "$log" 2>&1 9>&- &
      local lp=$! i pg="" t=""
      for i in $(seq 1 50); do   # setsid has not run yet for a moment after the fork
        side_stat "$lp" || { pg=""; break; }   # gone: a group seen before setsid ran is this script's own, never its
        pg=$PS_PG; t=$PS_T
        [ "$pg" = "$lp" ] && break
        sleep 0.1
      done
      if [ "$pg" != "$lp" ] || [ -z "$t" ]; then
        # the child while it still runs, then the group it made (its own pid as pgid; before setsid runs its pgid is this
        # script's, never signalled). Both: setsid may have run since the last look, and a CMD that ended before a look
        # leaves its watchdog in the group it led.
        [ -z "$pg" ] || kill -KILL "$lp" 2>/dev/null
        kill -KILL -- "-$lp" 2>/dev/null
        if [ -z "$pg" ]; then
          echo "heavy-run: --side start: CMD ended at once (pid $lp); nothing recorded" >&2; exit 75
        fi
        echo "heavy-run: --side start: the group did not form (pid $lp, pgid ${pg:-gone}); nothing recorded" >&2; exit 75
      fi
      printf 'pgid=%s start=%s owner=%s max=%s\n' "$lp" "$t" "$owner" "$max" > "$rec.$$" && mv -f -- "$rec.$$" "$rec" \
        || { kill -KILL -- "-$lp" 2>/dev/null; rm -f -- "$rec.$$"; echo "heavy-run: --side start: cannot write the record $(clean "$rec" 160); the group was killed" >&2; exit 75; }
      echo "heavy-run: side group pgid $lp started (owner ${owner/#0/none}, max ${max}s); stop: heavy-run.sh --side stop $(clean "$rec" 160)"
      exit 0 ;;
    stop)
      [ $# = 0 ] || side_main
      side_read "$rec"
      side_ours || { echo "heavy-run: --side stop: pid $SPG is another process or group now (its start times differ); nothing signalled, the record stays" >&2; exit 3; }
      kill -TERM -- "-$SPG" 2>/dev/null
      local w=0 n
      while [ "$w" -lt $((grace * 10)) ] && [ "$(side_count "$SPG")" != 0 ]; do sleep 0.1; w=$((w + 1)); done
      n=$(side_count "$SPG")
      if [ "$n" != 0 ]; then
        kill -KILL -- "-$SPG" 2>/dev/null
        w=0; while [ "$w" -lt 30 ] && [ "$(side_count "$SPG")" != 0 ]; do sleep 0.1; w=$((w + 1)); done
        n=$(side_count "$SPG")
      fi
      if [ "$n" = 0 ]; then rm -f -- "$rec"; echo "heavy-run: side group pgid $SPG stopped: 0 survive"; exit 0; fi
      echo "heavy-run: side group pgid $SPG: $n survive SIGKILL (the record stays)" >&2; exit 1 ;;
    status)
      [ $# = 0 ] || side_main
      side_read "$rec"
      side_ours || { echo "heavy-run: --side status: pid $SPG is another process or group now; the group is gone" >&2; exit 3; }
      echo "heavy-run: side group pgid $SPG: $(side_count "$SPG") alive"; exit 0 ;;
    *) side_main ;;
  esac
}
[ "${1:-}" != --side ] || side_main "$@"

ARGV0=("$@")   # as given: a --summary run runs this script again with these, less each --summary LOG the parser took
WAIT=2700; PROBE=0; QUEUE=0; JSON=0; SUMMARY=""; FAILED=""; SIDX=()   # never from the environment
WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"
HOST=""; DIR=""; DIRSET=0; DETACH=""; ATTACHED=0; CLASS=heavy; MINFREE=""; MINFREESET=0; ARTS=()
NEXT=""; NEXTSET=0; REASON=""; REASONSET=0; LEADCHK=""   # --next (THE LEAD'S NEXT MARK)
CALLER=${HEAVY_RUN_CALLER:-}; unset HEAVY_RUN_CALLER   # ssh: --host sets it on the far side; none: held by nobody (THE CALLER); a job never sees it
SHARD=""; SHARDSET=0; SHW=""; unset HEAVY_RUN_SHARD   # never from the environment: only --shard sets it (see SHARD)
while [ $# -gt 0 ]; do
  case "$1" in
    --expect-artifact) [ $# -ge 2 ] && [ -n "$2" ] || usage; ARTS+=("$2"); shift 2 ;;
    --wait) [ $# -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    --who)  [ $# -ge 2 ] || usage; WHO=$2; shift 2 ;;
    --probe) PROBE=1; shift ;;
    --queue) QUEUE=1; shift ;;
    --next) [ $# -ge 2 ] || usage; NEXT=$2; NEXTSET=1; shift 2 ;;
    --reason) [ $# -ge 2 ] || usage; REASON=$2; REASONSET=1; shift 2 ;;
    --lead-checked) [ $# -ge 2 ] || usage; LEADCHK=$2; shift 2 ;;   # internal: a --next forwarded by the lead's host (see the header)
    --json) JSON=1; shift ;;
    --host) [ $# -ge 2 ] || usage; HOST=$2; shift 2 ;;
    --dir)  [ $# -ge 2 ] || usage; DIR=$2; DIRSET=1; shift 2 ;;
    --detach) [ $# -ge 2 ] || usage; DETACH=$2; [ -n "$DETACH" ] || usage; shift 2 ;;
    --attached) ATTACHED=1; shift ;;
    --summary) [ $# -ge 2 ] && [ -n "$2" ] || usage; SUMMARY=$2; SIDX+=($((${#ARGV0[@]} - $#))); shift 2 ;;   # its place in ARGV0
    --failed) [ $# -ge 2 ] && [ -n "$2" ] || usage; FAILED=$2; shift 2 ;;
    --small|--long) [ "$CLASS" = heavy ] || [ "$CLASS" = "${1#--}" ] || { echo "heavy-run: --small and --long are two classes; give one" >&2; exit 22; }; CLASS=${1#--}; shift ;;
    --min-free-gb) [ $# -ge 2 ] || usage; MINFREE=$2; MINFREESET=1; shift 2 ;;
    --shard) [ $# -ge 2 ] || usage; [ "$SHARDSET" = 0 ] || { echo "heavy-run: --shard given twice; give one I/N" >&2; exit 22; }
      SHARD=$2; SHARDSET=1; shift 2 ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
if [ "$SHARDSET" = 1 ] && { [ "$PROBE" = 1 ] || [ "$QUEUE" = 1 ] || [ -n "$FAILED" ]; }; then   # see SHARD in the header
  echo "heavy-run: --shard runs a job; it does not go with --probe, --queue or --failed" >&2; exit 22
fi
# the failing lines of a run's part of a log: bash suites' "FAIL: …", pytest's short summary "FAILED …" (run.sh's own
# "FAILED: k/n suites" is a tally, not a test: the colon, not a space, follows FAILED there)
# -a: a NUL or other binary byte in a job's output never turns the capture into a "binary file" (#633 xreview r2 #2)
failing() { grep -a -E '^(FAIL: |FAILED )' || true; }
# A --summary run reaches LOG as ONE block, appended under an flock on LOG after the run has ended (#633 xreview r1):
#   heavy-run: --summary run who=W started TS id NONCE
#   <the run's output, every line>
#   heavy-run: --summary end NONCE lines N exit R
# NONCE (16 hex) is drawn after the job has finished, so nothing the job printed can carry it. The LAST end line in LOG
# closes the last block; it is read only when the line N+1 above it opens a block with the same NONCE.
lastrun() {   # $1 a LOG: the run lines of its last complete block; 1 when there is none
  local e ln nonce n s
  e=$(grep -a -n -E '^heavy-run: --summary end [0-9a-f]{16} lines [0-9]+ exit [0-9]+$' -- "$1" 2>/dev/null | tail -n 1) && [ -n "$e" ] || return 1
  ln=${e%%:*}; read -r _ _ _ nonce _ n _ <<< "${e#*:}"
  s=$((ln - n - 1)); [ "$s" -ge 1 ] || return 1
  sed -n "${s}{p;q}" -- "$1" | grep -q -E "^heavy-run: --summary run .* id $nonce\$" || return 1
  # a NUL becomes "?": the caller holds these lines in a shell variable, which cannot hold one
  [ "$n" = 0 ] || sed -n "$((s + 1)),$((ln - 1))p" -- "$1" | tr '\000' '?'
}
# copy CAPTURE STATUS: the run's output, read from a pipe, written to CAPTURE by this process alone, so a write that fails
# (a full filesystem, a quota, a file-size limit) is seen here and never inferred (#633 xreview r2 #1); the job's own
# limits do not apply to it. At EOF, or on SIGUSR1 (the run has ended but a background process still holds the pipe:
# take only the bytes queued in it at that moment, FIONREAD, so a writer that keeps refilling it cannot keep the copier
# capturing (#633 xreview r3 #1), and stop), it writes STATUS as "<1 if a write failed> <1 if output was still coming>
# <reason>", then drains the pipe to nothing until EOF, so that background process is neither blocked nor broken. Its
# stdout and stderr are /dev/null and it closes every other inherited descriptor: a caller reading heavy-run's output
# (a command substitution) must see EOF when heavy-run exits, not when that background process does.
summary_copy() {
  python3 -I -c 'import errno, fcntl, os, select, signal, struct, sys, termios
cap, st = sys.argv[1], sys.argv[2]
os.closerange(3, os.sysconf("SC_OPEN_MAX"))   # it may outlive the run: it holds no descriptor of the caller but the pipe
stop = [False]
signal.signal(signal.SIGUSR1, lambda *_: stop.__setitem__(0, True))
err = [""]
try:
    fd = os.open(cap, os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW | os.O_CLOEXEC)
except OSError as e:
    fd, err[0] = -1, "cannot open the capture: " + (e.strerror or "error")
def put(b):
    if err[0]:
        return
    try:
        while b:
            b = b[os.write(fd, b):]
    except OSError as e:
        err[0] = "capture write failed: " + (e.strerror or "error")
held = 0
while True:
    if stop[0]:
        n = struct.unpack("i", fcntl.ioctl(0, termios.FIONREAD, b"\0\0\0\0"))[0]
        while n > 0:
            b = os.read(0, min(n, 1 << 16))
            if not b:
                break
            n -= len(b)
            put(b)
        os.set_blocking(0, False)
        try:
            held = 1 if os.read(0, 1) else 0   # a byte here came after the stop: not kept, and said
        except BlockingIOError:
            held = 1
        break
    if select.select([0], [], [], 0.2)[0]:
        b = os.read(0, 1 << 16)
        if not b:
            break
        put(b)
if fd >= 0:
    try:
        os.fsync(fd)
    except OSError as e:   # EINVAL: a file that cannot be synced (not a regular file), nothing lost
        if e.errno != errno.EINVAL:
            err[0] = err[0] or "capture fsync failed: " + (e.strerror or "error")
    os.close(fd)
with open(st + ".tmp", "w") as f:
    f.write("%d %d %s\n" % (1 if err[0] else 0, held, err[0] or "-"))
os.replace(st + ".tmp", st)
if held:
    signal.signal(signal.SIGUSR1, signal.SIG_IGN)
    os.set_blocking(0, True)
    while os.read(0, 1 << 16):
        pass' "$@"
}
# check LOG | append LOG CAPTURE HEAD NONCE EXIT. LOG is opened as it will be written: never through a link (O_NOFOLLOW),
# never waiting on a FIFO (O_NONBLOCK: with no reader the open fails), and only a regular file is kept (fstat). append
# takes an flock on that same descriptor and writes HEAD, the capture and the end line; a failed write is cut back to
# where the block began, so a half block never stands in LOG. The reason for a refusal is the one line on stderr.
summary_log() {
  python3 -I -c 'import fcntl, os, stat, sys
mode, log = sys.argv[1], sys.argv[2]
try:
    fd = os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600)
except OSError as e:
    print("cannot open it: " + (e.strerror or "error"), file=sys.stderr); sys.exit(1)
try:
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        print("not a regular file", file=sys.stderr); sys.exit(1)
    if mode == "check":
        sys.exit(0)
    cap, head, nonce, rc = sys.argv[3:7]
    fcntl.flock(fd, fcntl.LOCK_EX)
    start = os.fstat(fd).st_size
    def put(b):
        while b:
            b = b[os.write(fd, b):]
    try:
        # a LOG whose last line has no newline: one first, or the opening line would not start a line (#633 xreview r2 #3)
        # (read through a second descriptor on the same, already checked inode; unreadable: assume no newline)
        if start > 0:
            try:
                rfd = os.open("/proc/self/fd/%d" % fd, os.O_RDONLY | os.O_CLOEXEC)
                try:
                    lastb = os.pread(rfd, 1, start - 1)
                finally:
                    os.close(rfd)
            except OSError:
                lastb = b""
            if lastb != b"\n":
                put(b"\n")
        put(head.encode() + b"\n")
        n, last = 0, b"\n"
        with open(cap, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                put(chunk); n += chunk.count(b"\n"); last = chunk[-1:]
        if last != b"\n":
            put(b"\n"); n += 1
        put(("heavy-run: --summary end %s lines %d exit %s\n" % (nonce, n, rc)).encode())
        os.fsync(fd)
    except OSError as e:
        try:
            os.ftruncate(fd, start)
        except OSError:
            pass
        print("write failed: " + (e.strerror or "error"), file=sys.stderr); sys.exit(1)
finally:
    os.close(fd)' "$@"
}
if [ -n "$FAILED" ]; then
  [ -z "$SUMMARY" ] && [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ $# -eq 0 ] || { echo "heavy-run: --failed LOG takes nothing else" >&2; exit 22; }
  [ -f "$FAILED" ] && [ -r "$FAILED" ] || { echo "heavy-run: --failed: no readable log $(clean "$FAILED" 160)" >&2; exit 22; }
  sec=$(lastrun "$FAILED") || { echo "heavy-run: --failed: $(clean "$FAILED" 160) holds no --summary run" >&2; exit 22; }
  printf '%s\n' "$sec" | failing | while IFS= read -r l; do clean "$l" 300; echo; done
  exit 0
fi
if [ -n "$SUMMARY" ]; then
  [ -z "$DETACH" ] || { echo "heavy-run: --summary and --detach: --detach's LOG already holds the run; give one" >&2; exit 22; }
  [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] || { echo "heavy-run: --summary summarises a run; it does not go with --probe or --queue" >&2; exit 22; }
  case $SUMMARY in /*) ;; *) echo "heavy-run: --summary takes an absolute log path" >&2; exit 22 ;; esac
  [ -d "$(dirname -- "$SUMMARY")" ] || { echo "heavy-run: --summary: no directory for the log: $(clean "$SUMMARY" 160)" >&2; exit 22; }
  if [ -L "$SUMMARY" ] || { [ -e "$SUMMARY" ] && [ ! -f "$SUMMARY" ]; }; then
    echo "heavy-run: --summary: $(clean "$SUMMARY" 160) is a link or not a regular file; refusing to write through it" >&2; exit 22; fi
  why=$(summary_log check "$SUMMARY" 2>&1) \
    || { echo "heavy-run: --summary: $(clean "$SUMMARY" 160): $(clean "$why" 120); refusing to write through it" >&2; exit 22; }
fi
if [ "${PROBE:-0}" = 1 ] || [ "$QUEUE" = 1 ] || [ "$NEXTSET" = 1 ]; then [ $# -eq 0 ] || usage; else [ $# -ge 1 ] || usage; fi
if [ "$NEXTSET" = 1 ] || [ "$REASONSET" = 1 ] || [ -n "$LEADCHK" ]; then   # THE LEAD'S NEXT MARK: a mark, never a run
  [ "$NEXTSET" = 1 ] || { echo "heavy-run: --reason and --lead-checked go with --next" >&2; exit 22; }
  { [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$JSON" = 0 ] && [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ] && [ "$DIRSET" = 0 ] \
    && [ -z "$SUMMARY" ] && [ -z "$FAILED" ] && [ ${#ARTS[@]} = 0 ] && [ "$HOST" != auto ]; } \
    || { echo "heavy-run: --next marks a ticket; it takes no CMD, --probe, --queue, --json, --detach, --attached, --dir, --summary, --failed, --expect-artifact or --host auto" >&2; exit 22; }
  [[ "$REASON" =~ [^[:space:]] ]] || { echo "heavy-run: --next needs --reason WHY (one line, not blank); nothing marked" >&2; exit 22; }
  REASON=$(printf '%s' "$REASON" | tr '\t\r\n' '   ' | sed 's/^ *//; s/ *$//'); REASON=$(clean "$REASON" 200)
  [[ "$NEXT" =~ ^[0-9]{1,9}$ ]] || [[ "$NEXT" =~ ^[A-Za-z0-9._@:-]{1,64}$ ]] || { echo "heavy-run: --next takes a waiter's pid or its who (letters, digits, . _ @ : -): $(clean "$NEXT" 64)" >&2; exit 22; }
  if [ -n "$LEADCHK" ]; then
    # SSH_CONNECTION is only a variable: this says "probably forwarded over ssh", not "only over ssh" (see the header)
    { [ -z "$HOST" ] && [ -n "${SSH_CONNECTION:-}" ]; } || { echo "heavy-run: --lead-checked is the lead's host forwarding a --next over ssh (SSH_CONNECTION unset here); refused (77); nothing marked" >&2; exit 77; }
  fi
fi
[ "$JSON" = 0 ] || [ "$QUEUE" = 1 ] || { echo "heavy-run: --json goes with --queue" >&2; exit 22; }
[ "$QUEUE" = 0 ] || { [ "$PROBE" = 0 ] && [ -z "$HOST" ] && [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ]; } \
  || { echo "heavy-run: --queue reads this host's queue; it takes no --probe, --host, --detach or --attached" >&2; exit 22; }
[[ "$WAIT" =~ ^[0-9]{1,6}$ ]] || { echo "heavy-run: --wait must be whole seconds (0-999999)" >&2; exit 22; }
WAIT=$((10#$WAIT))
[ "$MINFREESET" = 1 ] || MINFREE=${HEAVY_RUN_MIN_FREE_GB:-10}
[[ "$MINFREE" =~ ^[0-9]{1,5}$ ]] || { echo "heavy-run: the free-space floor must be whole GB (0-99999): --min-free-gb or HEAVY_RUN_MIN_FREE_GB" >&2; exit 22; }
MINFREE=$((10#$MINFREE))
[ "$DIRSET" = 0 ] || [ -n "$HOST" ] || { echo "heavy-run: --dir goes with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || [ -z "$HOST" ] || { echo "heavy-run: --probe asks this host; it does not go with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || { [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ] && [ ${#ARTS[@]} = 0 ]; } || { echo "heavy-run: --probe runs nothing; it takes no --detach, --attached or --expect-artifact" >&2; exit 22; }
[ -z "$DETACH" ] || [ "$ATTACHED" = 0 ] || { echo "heavy-run: --detach and --attached are opposites" >&2; exit 22; }
# The ADMISSION CAP's knobs (see the header), read once, before any class or host goes its way, so a bad one is 22 for a
# --host, --detach or capped run too; --probe and --queue never use them.
AMAXLOAD=""; AMAXPAY=6; APOLL=30; ASETTLE=15; ADMIT=0
if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ]; then
  AMAXLOAD=${HEAVY_RUN_MAX_LOAD:-}   # empty: 1.5 x nproc, read from the meter
  [ -z "$AMAXLOAD" ] || [[ "$AMAXLOAD" =~ ^[0-9]{1,5}(\.[0-9]{1,3})?$ ]] || { echo "heavy-run: HEAVY_RUN_MAX_LOAD must be a load (0-99999.999; 0 = no load limit): $(clean "$AMAXLOAD" 20)" >&2; exit 22; }
  AMAXPAY=${HEAVY_RUN_MAX_PAYLOAD:-6}
  [[ "$AMAXPAY" =~ ^[0-9]{1,3}$ ]] || { echo "heavy-run: HEAVY_RUN_MAX_PAYLOAD must be a whole number (0-999; 0 = no payload limit): $(clean "$AMAXPAY" 20)" >&2; exit 22; }
  AMAXPAY=$((10#$AMAXPAY))
  APOLL=${HEAVY_RUN_ADMIT_POLL:-30}
  [[ "$APOLL" =~ ^[0-9]{1,5}$ ]] || { echo "heavy-run: HEAVY_RUN_ADMIT_POLL must be whole seconds: $(clean "$APOLL" 20)" >&2; exit 22; }
  APOLL=$((10#$APOLL)); [ "$APOLL" -ge 30 ] || APOLL=30   # never under 30 s: each waiter costs CPU
  ASETTLE=${HEAVY_RUN_ADMIT_SETTLE:-15}
  [[ "$ASETTLE" =~ ^(0|[1-9][0-9]{1,2})$ ]] || { echo "heavy-run: HEAVY_RUN_ADMIT_SETTLE must be 0 (no settle) or 10-999 whole seconds (the meter sees a process from its 10th second): $(clean "$ASETTLE" 20)" >&2; exit 22; }
  ASETTLE=$((10#$ASETTLE))
  if [ "$CLASS" = heavy ] && ! [[ "${HEAVY_RUN_MAX_HOLD:-3600}" =~ ^[0-9]{1,6}$ ]]; then
    echo "heavy-run: HEAVY_RUN_MAX_HOLD must be whole seconds (0-999999; 0 = no cap): $(clean "$HEAVY_RUN_MAX_HOLD" 20)" >&2; exit 22; fi
  # on unless both limits are 0 ("0.0" is 0 too)
  if [ "$AMAXPAY" != 0 ] || [ -z "$AMAXLOAD" ] || awk -v m="$AMAXLOAD" 'BEGIN { exit !(m > 0) }'; then ADMIT=1; fi
fi
GATES=${HEAVY_RUN_HOSTS-serialhub gpu0 gpu1}   # the gate hosts: --host auto's list, and where --small never runs
LANES=${HEAVY_RUN_LANE_HOSTS-serialhub}       # gate hosts that are also a lane's own host: --small runs there (see the header)
MUTOK_FILE=/etc/heavy-run/mutant-ok-hosts
# ^ this host's own mutant-ok set (MUTANT-OK GATE HOSTS): a constant, never the environment, never sent over ssh
MUTOK_OWNER=0
# ^ the file counts only when this uid owns it and no one else can write it
MUTOK_NEVER=serialhub   # refuses a perturb or mutant job even when listed: the lane host's heavy slot stays for gates; its mutants use --small and --long
# Both lists, an explicit --host and this host's name are read here, once, before any class goes its way (a heavy job,
# --small, --probe, --host, --detach, the cap): a list that cannot be read is 22 for every one of them (HOST LISTS).
hostlist HEAVY_RUN_HOSTS "$GATES"; GL=("${HL[@]}")
hostlist HEAVY_RUN_LANE_HOSTS "$LANES"; LL=("${HL[@]}")
mutokfile() {   # sets MF to the text of this host's mutant-ok file, or "" with MFWHY saying why it does not count
  local m e; MF=""; MFWHY=""
  if [ ! -e "$MUTOK_FILE" ] && [ ! -L "$MUTOK_FILE" ]; then MFWHY=absent; return 0; fi
  if [ -L "$MUTOK_FILE" ] || [ ! -f "$MUTOK_FILE" ]; then MFWHY="not a regular file"; return 0; fi
  m=$(stat -c '%u %a' -- "$MUTOK_FILE" 2>/dev/null) || { MFWHY=unreadable; return 0; }
  [ "${m% *}" = "$MUTOK_OWNER" ] || { MFWHY="not owned by uid $MUTOK_OWNER"; return 0; }
  [ $(( 8#${m#* } & 8#022 )) -eq 0 ] || { MFWHY="writable by group or other"; return 0; }
  MF=$(cat -- "$MUTOK_FILE" 2>/dev/null) || { MF=""; MFWHY=unreadable; return 0; }
  # a bad entry: the file is ignored like a wrong owner (fail closed for mutants), never 22 for every run on the host.
  # The one reader, hostlist(), runs in a subshell here, so its exit ends only that; its message names the entry.
  e=$( (hostlist "$MUTOK_FILE" "$MF") 2>&1 >/dev/null ) || { MF=""; e=${e##*not a host name: }; MFWHY="it holds an entry that is not a host name: ${e%% (entries*}"; return 0; }
}
mutokfile; hostlist "$MUTOK_FILE" "$MF"; FL=("${HL[@]}")       # the set: this host's own file, nothing else
hostlist HEAVY_RUN_MUTANT_HOSTS "${HEAVY_RUN_MUTANT_HOSTS-}"; NL=("${HL[@]}")   # a narrowing only (MUTANT-OK GATE HOSTS)
if [ -n "$HOST" ] && [ "$HOST" != auto ]; then okname "$(lc "$HOST")" || { echo "heavy-run: not a host name: $(clean "$HOST" 64)" >&2; exit 22; }; fi
myname() {   # sets MYNAME; 0 only when a hostname call succeeded and the whole of what it gave is a host name (HOST LISTS)
  MYNAME=$(hostname -s 2>/dev/null) || MYNAME=$(hostname 2>/dev/null) || { MYNAME=""; return 1; }
  okname "$(lc "$MYNAME")" || { MYNAME=""; return 1; }
}
MYID=""; MYFULL=""   # the gate identity (short), and this host's own name for routing (lowercased, no root dot)
if myname; then MYFULL=$(lc "$MYNAME"); MYFULL=${MYFULL%.}; MYID=${MYFULL%%.*}; fi
islocal() {   # $1 a host name: this host, for ROUTING only (HOST LISTS): its own name, or its bare short name
  local n; n=$(lc "$1"); n=${n%.}
  [ -n "$MYFULL" ] && { [ "$n" = "$MYFULL" ] || [ "$n" = "$MYID" ]; }
}
if [ "$PROBE" = 0 ] || [ "$CLASS" != heavy ]; then   # every run, and --probe --small/--long: fail closed without a name
  [ -n "$MYID" ] || { echo "heavy-run: cannot read this host's name (hostname -s, else hostname: failed, or not a host name), so cannot tell whether it is a gate host; CMD not run" >&2; exit 22; }
fi
ONLANEHOST=0; PARCAP=${HEAVY_RUN_PARALLEL-2}
for l in "${LL[@]}"; do [ -z "$MYID" ] || [ "$(ident "$l")" != "$MYID" ] || ONLANEHOST=1; done
[ "$ONLANEHOST" = 0 ] || [[ "$PARCAP" =~ ^[12]$ ]] || { echo "heavy-run: HEAVY_RUN_PARALLEL must be 1 or 2 on a lane host (default 2): $(clean "$PARCAP" 20)" >&2; exit 22; }
if [ "$CLASS" != heavy ]; then   # small and long: this host only, never a gate-only host (see the header)
  [ -z "$HOST" ] || [ "$NEXTSET" = 1 ] || { echo "heavy-run: --$CLASS runs on this host; it does not go with --host" >&2; exit 22; }   # a --next mark goes to HOST's queue
  SHORT=$MYID; onlane=0
  for l in "${LL[@]}"; do [ "$(ident "$l")" != "$SHORT" ] || onlane=1; done
  for g in "${GL[@]}"; do
    [ "$(ident "$g")" != "$SHORT" ] || [ "$onlane" = 1 ] || [ "$NEXTSET" = 1 ] || { echo "heavy-run: --$CLASS never runs on a gate host, and this host ($(clean "$SHORT" 64)) is in HEAVY_RUN_HOSTS and not in HEAVY_RUN_LANE_HOSTS; run it as a heavy job (without --$CLASS)" >&2; exit 22; }
  done
fi
jobscript() {   # the readable script CMD runs, printed; 1 when there is none
  local i=0 n=$# w script=
  local -a v=("$@")
  # the script in execution position (Flow 80c91003): past wrappers (env, timeout, nice …) with their options and
  # values and any VAR=val, CMD's program, or an interpreter's first operand after its options; an operand the script
  # reads as data is never read here
  while [ "$i" -lt "$n" ]; do
    w=${v[$i]}
    case "${w##*/}" in
      env|timeout|nice|ionice|nohup|setsid|stdbuf|chrt|taskset|time)
        i=$((i + 1))
        while [ "$i" -lt "$n" ]; do
          case "${v[$i]}" in
            -u|--unset|-C|--chdir|-n|--adjustment|-c|--class|-k|--kill-after|-s|--signal|-p|--pid) i=$((i + 2)) ;;
            -*) i=$((i + 1)) ;;
            *) if [[ ${v[$i]} =~ ^[0-9.]+[smhd]?$ ]]; then i=$((i + 1)); else break; fi ;;
          esac
        done ;;
      *) if [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then i=$((i + 1)); else break; fi ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 1
  w=${v[$i]}
  case "${w##*/}" in
    sh|bash|dash|zsh|ksh|python|python[0-9]*|pypy*|perl|perl[0-9]*|node|ruby)
      i=$((i + 1))
      while [ "$i" -lt "$n" ]; do
        case "${w##*/}:${v[$i]}" in   # inline code or a module: its words were read by name above
          sh:-c|bash:-c|dash:-c|zsh:-c|ksh:-c|py*:-c|py*:-m|perl*:-e|perl*:-E|node:-e|node:-p|ruby:-e) return 1 ;;
        esac
        case "${v[$i]}" in
          -o|-O|-W|-X) i=$((i + 2)) ;;
          -*) i=$((i + 1)) ;;
          *) break ;;
        esac
      done
      [ "$i" -lt "$n" ] && script=${v[$i]} ;;
    *) script=$w ;;
  esac
  [ -n "$script" ] && [ -f "$script" ] && [ -r "$script" ] || return 1
  printf '%s\n' "$script"
}
perturbish() {   # a CMD word whose last path part names perturb/mutant, or the job script CMD runs names one (see the header)
  local a script hits
  for a in "$@"; do
    [[ "${a##*/}" =~ [Pp][Ee][Rr][Tt][Uu][Rr][Bb]|[Mm][Uu][Tt][Aa][Nn][Tt] ]] && return 0
  done
  script=$(jobscript "$@") || return 1
  # the whole file is read (Flow 6c4676a8): grep -c reads all its input, so the comment filter never dies of SIGPIPE
  # (141 under pipefail, which an early grep -q exit made read as "no match")
  hits=$(grep -vE '^[[:space:]]*#' -- "$script" 2>/dev/null | grep -ciE 'perturb|mutant')
  [[ ${hits:-0} =~ ^[0-9]+$ ]] && [ "${hits:-0}" -gt 0 ]
}
FULLRE='(^|[^A-Za-z0-9_.-])tests/run\.sh($|[^A-Za-z0-9_.-])'
fullrun() {   # a CMD word, or a line of the job script CMD runs that is not a comment, names tests/run.sh (see HOLD CAP)
  local a script hits
  for a in "$@"; do [[ $a =~ $FULLRE ]] && return 0; done
  script=$(jobscript "$@") || return 1
  hits=$(grep -vE '^[[:space:]]*#' -- "$script" 2>/dev/null | grep -cE -- "$FULLRE")
  [[ ${hits:-0} =~ ^[0-9]+$ ]] && [ "${hits:-0}" -gt 0 ]
}
if [ "$CLASS" = heavy ] && [ "$PROBE" = 0 ]; then   # the perturb bar (see the header)
  ongate=0; tgt=""   # tgt stays empty for --host auto (set -u: the mutant-ok lines read it)
  if [ "$HOST" = auto ]; then ongate=1
  else tgt=$MYID; [ -z "$HOST" ] || tgt=$(ident "$HOST"); for g in "${GL[@]}"; do [ "$(ident "$g")" != "$tgt" ] || ongate=1; done; fi
  if [ "$ongate" = 1 ] && perturbish "$@"; then
    mok=0   # this host's own set names the target, aimed at by name; --host auto never (see MUTANT-OK GATE HOSTS)
    [ -z "$MFWHY" ] || [ "$MFWHY" = absent ] || echo "heavy-run: this host's mutant-ok file $(clean "$MUTOK_FILE" 128) is ignored: $MFWHY (it counts only when it is a regular file that uid $MUTOK_OWNER owns and only its owner can write, every entry a host name)" >&2
    for mo_n in "${NL[@]}"; do   # the environment narrows, never adds: an entry the set does not name is said
      mo_in=0; for m in "${FL[@]}"; do [ "$(ident "$m")" != "$(ident "$mo_n")" ] || mo_in=1; done
      [ "$mo_in" = 1 ] || echo "heavy-run: HEAVY_RUN_MUTANT_HOSTS names $(clean "$mo_n" 64), which this host's mutant-ok file does not list: ignored (the environment only narrows the set)" >&2
    done
    if [ "$HOST" != auto ]; then for m in "${FL[@]}"; do [ "$(ident "$m")" != "$tgt" ] || mok=1; done; fi
    if [ "$mok" = 1 ] && [ -n "${HEAVY_RUN_MUTANT_HOSTS+set}" ]; then mok=0; for m in "${NL[@]}"; do [ "$(ident "$m")" != "$tgt" ] || mok=1; done; fi
    mo_why=" unless the mutant-ok file of the host that checks names it ($(clean "$MUTOK_FILE" 128); HEAVY_RUN_MUTANT_HOSTS only narrows, --host auto never)"
    [ "$(ident "$MUTOK_NEVER")" != "$tgt" ] || { mok=0; mo_why=" ($(clean "$tgt" 64) is MUTOK_NEVER, whatever its file lists: the lane host's heavy slot stays for gates; its mutants use --small and --long)"; }
    [ "$mok" = 1 ] || { echo "heavy-run: a perturbation or mutant run never runs on a gate host (2026-12-20 rule)$mo_why: run it with --small on the lane's own host" >&2; exit 22; }
    echo "heavy-run: a perturbation or mutant run on a mutant-ok gate host ($(clean "$tgt" 64), named in $(clean "$MUTOK_FILE" 128)): it queues as any heavy job" >&2
  fi
fi
readsshard() {   # a CMD word, or a non-comment line of the job script CMD runs, names HEAVY_RUN_SHARD or heavy_run_shard_take
  local a script hits
  for a in "$@"; do [[ $a == *HEAVY_RUN_SHARD* || $a == *heavy_run_shard_take* ]] && return 0; done
  script=$(jobscript "$@") || return 1
  hits=$(grep -vE '^[[:space:]]*#' -- "$script" 2>/dev/null | grep -cE 'HEAVY_RUN_SHARD|heavy_run_shard_take')
  [[ ${hits:-0} =~ ^[0-9]+$ ]] && [ "${hits:-0}" -gt 0 ]
}
if [ "$SHARDSET" = 1 ]; then   # the mutant path only (see SHARD in the header)
  re='^([1-9][0-9]{0,2})/([1-9][0-9]{0,2})$'
  if ! [[ "$SHARD" =~ $re ]] || [ "${BASH_REMATCH[1]}" -gt "${BASH_REMATCH[2]}" ]; then
    echo "heavy-run: --shard takes I/N with 1 <= I <= N <= 999, no leading zero (got '$(clean "$SHARD" 40)'); CMD not run" >&2; exit 22
  fi
  perturbish "$@" || { echo "heavy-run: --shard is for a perturbation or mutant run (a CMD word or its job script names perturb or mutant); CMD not run" >&2; exit 22; }
  readsshard "$@" || { echo "heavy-run: --shard $(clean "$SHARD" 40): the job never reads HEAVY_RUN_SHARD (nor calls heavy_run_shard_take, scripts/lib/heavy-run-shard.sh), so each ticket would run every mutant; CMD not run" >&2; exit 22; }
  export HEAVY_RUN_SHARD="$SHARD"; SHW=" shard=$SHARD"   # every record names the shard (see SHARD)
fi

# --summary (see SUMMARY in the header): this same run again, its every line captured to a file of its own, then that
# capture appended to LOG as one block (summary_log) and one line here (#633 xreview r1: the counts come from this run's
# capture only, so a run sharing LOG, or a line the job printed, cannot change them).
if [ -n "$SUMMARY" ]; then
  # the run again: ARGV0 less the --summary LOG pairs at the places the parser took them, never by matching text, so an
  # option value that reads "--summary" or "--" stays and the run cannot come back to --summary
  drop=" ${SIDX[*]} "; rest=(); i=0
  for a in "${ARGV0[@]}"; do
    case $drop in *" $i "*|*" $((i - 1)) "*) ;; *) rest+=("$a") ;; esac
    i=$((i + 1))
  done
  cap=$(mktemp "$(dirname -- "$SUMMARY")/.heavy-run-summary.XXXXXX") \
    || { echo "heavy-run: --summary: cannot make a capture file beside $(clean "$SUMMARY" 160)" >&2; exit 22; }
  started=$(date +%Y-%m-%dT%H:%M:%S%z); t_s=$SECONDS
  # the output goes through a pipe to summary_copy, the capture's only writer, so a write to the capture that fails is
  # seen (#633 xreview r2 #1). The line never waits on a background process the job left holding the pipe: once the run
  # has ended, the copier gets 2 s to reach EOF, then SIGUSR1 (take what is in the pipe, report, stop capturing).
  capst="$cap.status"
  exec {cw}> >(trap '' USR1; exec > /dev/null 2>&1; summary_copy "$cap" "$capst") \
    || { rm -f -- "$cap"; echo "heavy-run: --summary: cannot start the capture beside $(clean "$SUMMARY" 160)" >&2; exit 22; }
  cpid=$!
  bash "$(readlink -f -- "$0")" "${rest[@]}" >&"$cw" 2>&1; r=$?
  exec {cw}>&-
  # the wait ends when STATUS is there or the copier is gone (it died before writing it: #633 xreview r3 #2)
  waitst() { local w=0; while [ ! -e "$capst" ] && [ "$w" -lt "$1" ] && kill -0 "$cpid" 2>/dev/null; do sleep 0.1; w=$((w + 1)); done; }
  waitst 20; [ -e "$capst" ] || { kill -USR1 "$cpid" 2>/dev/null; waitst 300; }
  read -r capfail capheld capwhy 2>/dev/null < "$capst" || { capfail=1; capheld=0; capwhy="the capture never reported"; }
  rm -f -- "$capst"
  capok=0; [ "$capfail" = 0 ] || capok=1
  dur=$((SECONDS - t_s))
  where=$(sed -n -E 's/^heavy-run: on this host \(([^)]*)\), class .*/\1/p; s/^heavy-run: on ([^ ]+) \(.*\), class .*/\1/p' -- "$cap" | tr '\000' '?' | tail -n 1)
  [ -n "$where" ] || where=$(hostname -s 2>/dev/null || hostname); where=${where%%.*}
  # LC_ALL=C: a byte outside printable ASCII in a suite name or a pytest tally becomes "?" before it reaches the line
  counts=$(LC_ALL=C awk '
    /^ALL SUITES PASS \([0-9]+\/[0-9]+\)/ { m = $0; sub(/^ALL SUITES PASS \(/, "", m); sub(/\).*/, "", m); su = "suites " m " pass" }
    /^FAILED: [0-9]+\/[0-9]+ suites/ { m = $0; sub(/^FAILED: /, "", m); k = m; sub(/ suites.*/, "", k); nm = m
      if (sub(/^[^ ]+ suites[^a-zA-Z0-9]*/, "", nm) == 0) nm = ""; nm = substr(nm, 1, 120); gsub(/[^ -~]/, "?", nm)
      su = "suites FAILED " k (nm != "" ? ": " nm : "") }
    # a shard of the gate (tests/run.sh under RUN_SHARD) is named as one, with its total, never as "suites n/n pass"
    # (Oracle r1 on dreamteam#802): fields SHARD R PASS (n/n of T suites) at HEAD | SHARD R FAILED: k/n of T suites — names
    # at HEAD (money r2 N1: the head, first 8 hex, is said; a line from before the head was printed has none)
    /^SHARD [a-z](-[a-z])? PASS \([0-9]+\/[0-9]+ of [0-9]+ suites\)( at ([0-9a-f]+|unknown))?$/ { split($0, f, " "); m = f[4]; sub(/^\(/, "", m)
      hd = (f[9] != "" ? " at " substr(f[9], 1, 8) : "")
      su = "shard " f[2] ": " m " suites pass (of " f[6] ")" hd }
    /^SHARD [a-z](-[a-z])? FAILED: [0-9]+\/[0-9]+ of [0-9]+ suites/ { split($0, f, " "); nm = $0; hd = ""
      if (match(nm, / at ([0-9a-f]+|unknown)$/)) { hd = " at " substr(nm, RSTART + 4, 8); nm = substr(nm, 1, RSTART - 1) }
      if (sub(/^SHARD [^ ]+ FAILED: [^ ]+ of [0-9]+ suites[^a-zA-Z0-9(]*/, "", nm) == 0) nm = ""; nm = substr(nm, 1, 120); gsub(/[^ -~]/, "?", nm)
      su = "shard " f[2] ": FAILED " f[4] " suites (of " f[6] ")" hd (nm != "" ? ": " nm : "") }
    /^[^ ]+: [0-9]+ passed, [0-9]+ failed$/ { n = split($0, f, " "); tp += f[n - 3]; tf += f[n - 1]; tb = 1 }
    /^(=+ )?[0-9]+ [a-z]+(, [0-9]+ [a-z]+)* in [0-9.]+s/ { m = $0; sub(/^=+ /, "", m); sub(/ in [0-9.]+s.*/, "", m); gsub(/[^ -~]/, "?", m); py = "pytest " m }
    END { o = su; if (tb) o = o (o != "" ? " · " : "") tp " passed, " tf " failed"; if (py != "") o = o (o != "" ? " · " : "") py; print o }' "$cap")
  counts=$(printf '%s' "$counts" | LC_ALL=C tr '[:cntrl:]' '?')
  nf=$(failing < "$cap" | wc -l)
  [ "$nf" = 0 ] || { [ "$nf" = 1 ] && fw=line || fw=lines; counts="${counts:+$counts · }$nf FAIL $fw (heavy-run.sh --failed $(clean "$SUMMARY" 160))"; }
  if [ -z "$counts" ]; then
    lastl=$(awk 'NF { l = $0 } END { print l }' "$cap" | tr '\000' '?')
    counts="no counts; last: $(clean "${lastl:-(no output)}" 120)"
  fi
  [ "$capheld" = 0 ] || counts="output after the run's end not kept (a background process held it) · $counts"
  [ "$capok" = 0 ] || counts="capture INCOMPLETE ($(clean "$capwhy" 80)) · $counts"
  nonce=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
  why=$(summary_log append "$SUMMARY" "$cap" "heavy-run: --summary run who=$(clean "$WHO" 64) started $started id $nonce" "$nonce" "$r" 2>&1); lw=$?
  if [ "$lw" = 0 ]; then
    rm -f -- "$cap"; tail="log $(clean "$SUMMARY" 160)"
  else   # the run's output is not lost: the capture stays, named
    tail="LOG NOT WRITTEN ($(clean "$SUMMARY" 160): $(clean "$why" 120)); output kept at $(clean "$cap" 200)"
  fi
  printf 'heavy-run: %s exit %s in %ss · %s · %s\n' "$(clean "$where" 64)" "$r" "$dur" "$counts" "$tail"
  # the run's own status; a run that passed but whose capture or LOG failed is 74 (EX_IOERR), never a quiet 0
  if [ "$r" = 0 ] && { [ "$lw" != 0 ] || [ "$capok" != 0 ]; }; then exit 74; fi
  exit "$r"
fi

# THE LEAD'S NEXT MARK (see the header): who the lead is, asked HERE; with --host the far host's copy writes the mark
if [ "$NEXTSET" = 1 ]; then
  BY=$(clean "$(hostname -s 2>/dev/null || hostname)" 64)
  if [ -n "$LEADCHK" ]; then BY="lead@$(clean "$LEADCHK" 64)"
  else
    python3 -I "$(dirname -- "$(readlink -f -- "$0")")/lead-stamp" --am-i-lead >/dev/null 2>&1 \
      || { echo "heavy-run: --next: only the lead marks a ticket to go next (lead.session, by lead-stamp --am-i-lead: this is not the lead's pane); nothing marked" >&2; exit 77; }
    BY="lead@$BY"
  fi
  if [ -n "$HOST" ] && ! islocal "$HOST"; then
    SELF=${HEAVY_RUN_REMOTE_SCRIPT:-$(readlink -f -- "$0")}
    fwd="bash $(printf '%q' "$SELF") --next $(printf '%q' "$NEXT") --reason $(printf '%q' "$REASON") --lead-checked $(printf '%q' "${BY#lead@}")"
    [ "$CLASS" = heavy ] || fwd="$fwd --$CLASS"
    exec "${HEAVY_RUN_SSH:-ssh}" -o BatchMode=yes -o ConnectTimeout=8 "$HOST" "$fwd"
  fi
  HOST=""
fi
# THE JOB'S LEFTOVERS (see the header): end every live process of this account whose environment names $JOBID in
# HEAVY_RUN_JOB_IDS: TERM (a process found later gets it then), KILL to what is left after $GRACE s, then up to 5 s for it
# to go. The look rereads each environment, so a reused pid is never taken for the job's. Prints one line when it ended any.
LEFTPY='import os, sys, time, signal
tok, grace, me = sys.argv[1].encode(), int(sys.argv[2]), os.getpid()
def find():
    out = []
    for d in os.listdir("/proc"):
        if not d.isdigit() or int(d) in (me, os.getppid()): continue
        try:
            with open("/proc/" + d + "/environ", "rb") as f: env = f.read()
        except OSError: continue
        for e in env.split(b"\0"):
            if e.startswith(b"HEAVY_RUN_JOB_IDS=") and tok in e[18:].split(b":"):
                out.append(int(d)); break
    return out
def send(sig, ps):
    for p in ps:
        try: os.kill(p, sig)
        except OSError: pass
seen, left = [], find()
end = time.monotonic() + grace
while left:
    new = [p for p in left if p not in seen]; seen += new; send(signal.SIGTERM, new)
    if time.monotonic() >= end: break
    time.sleep(0.1); left = find()
killed = len(left)
send(signal.SIGKILL, left); end = time.monotonic() + 5
while left and time.monotonic() < end:
    time.sleep(0.1); left = find(); send(signal.SIGKILL, left)
print(len(seen), killed, len(left), ",".join(map(str, seen[:10])), ",".join(map(str, left[:10])))'
leftovers() {
  local out n k l pids lpids
  out=$(python3 -I -c "$LEFTPY" "$JOBID" "$GRACE" 2>/dev/null) && read -r n k l pids lpids <<< "$out" && [[ "$n" =~ ^[0-9]+$ ]] \
    || { echo "heavy-run: could not look for processes the job left (python3); any it left keep running" >&2; return 0; }
  [ "$n" = 0 ] && return 0
  local s=es; [ "$n" = 1 ] && s=""
  local msg="heavy-run: $n process$s outlived the job (pid $pids): ended with TERM"
  [ "$k" = 0 ] || msg="$msg; $k needed KILL after ${GRACE}s"
  echo "$msg" >&2
  [ "$l" = 0 ] || echo "heavy-run: $l still alive after KILL (pid $lpids)" >&2
  return 0
}
# the same run again, for the unit or under the cap: its own options, never --detach, always --attached
again() { AGAIN=(--wait "$WAIT" --who "$WHO" --attached); [ -z "$HOST" ] || AGAIN+=(--host "$HOST"); [ "$DIRSET" = 0 ] || AGAIN+=(--dir "$DIR"); [ "$CLASS" = heavy ] || AGAIN+=("--$CLASS")
  [ "$SHARDSET" = 0 ] || AGAIN+=(--shard "$SHARD")
  [ "$CALLER" != none ] || export HEAVY_RUN_CALLER=none
  local a; for a in "${ARTS[@]}"; do AGAIN+=(--expect-artifact "$a"); done; }
if [ -n "$DETACH" ]; then
  case $DETACH in /*) ;; *) echo "heavy-run: --detach takes an absolute log path" >&2; exit 22 ;; esac
  [ -d "$(dirname -- "$DETACH")" ] || { echo "heavy-run: no directory for the log: $(clean "$DETACH" 160)" >&2; exit 22; }
  again
  [ -z "$HOST" ] || export HEAVY_RUN_CALLER_SILENT="${HEAVY_RUN_CALLER_SILENT:-0}"   # silence never ends a detached run (THE CALLER)
  unit="heavy-run-$(printf '%s' "$WHO" | LC_ALL=C tr -c 'A-Za-z0-9_-' '_' | head -c 40)-$(date +%s)-$$"
  # a session's ~/.claude entries (its rm-guard shim) do not go into the unit: a suite that forbids touching ~/.claude fails on them
  left=$PATH:; PATH=""; while [ -n "$left" ]; do e=${left%%:*}; left=${left#*:}; case $e in "$HOME/.claude"|"$HOME/.claude/"*) ;; *) PATH+="${PATH:+:}$e" ;; esac; done
  unset HEAVY_RUN_JOB_IDS   # a detached run is a ticket of its own, never an enclosing job's leftover (THE JOB'S LEFTOVERS)
  envs=(-E "PATH=$PATH"); for v in ${!HEAVY_RUN_@}; do envs+=(-E "$v=${!v}"); done
  "${HEAVY_RUN_SYSTEMD_RUN:-systemd-run}" --user --collect --quiet --unit="$unit" --working-directory="$PWD" "${envs[@]}" \
    -p "StandardOutput=append:$DETACH" -p "StandardError=append:$DETACH" -- \
    bash -c 'echo "heavy-run: unit $1, class $2${3:+, shard $3}, started $(date +%Y-%m-%dT%H:%M:%S%z)"; s=$3; shift 3; bash "$@"; r=$?; [ -z "$s" ] || echo "heavy-run: shard $s exit $r"; echo "heavy-run: exit $r at $(date +%Y-%m-%dT%H:%M:%S%z)"' \
    heavy-run "$unit.service" "$CLASS" "$SHARD" "$(readlink -f -- "$0")" "${AGAIN[@]}" -- "$@" < /dev/null
  r=$?
  [ "$r" = 0 ] || { echo "heavy-run: systemd-run could not start the job (rc $r); CMD not run" >&2; exit 75; }
  echo "heavy-run: detached as $unit.service, class $CLASS${SHW}; log $(clean "$DETACH" 160) (its last line: heavy-run: exit N)" >&2
  exit 0
fi
# started under timeout(1) (see UNDER TIMEOUT in the header); a capped run's timeout is our own, and --host on this host execs
# back into this script with the same pid, so the line is said once
if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$WAIT" != 0 ] && [ -z "${HEAVY_RUN_CAPPED:-}" ] \
  && [ "${HEAVY_RUN_TIMEOUT_SAID:-}" != "$$" ] && [ "$(cat "/proc/$PPID/comm" 2>/dev/null)" = timeout ]; then
  echo "heavy-run: started under timeout(1): its limit also counts the wait in the queue, so it can end this run before CMD starts, with no result; limit the job instead: heavy-run.sh --wait SECS -- timeout SECS CMD, or --detach LOG" >&2
fi
if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ] && [ -z "${HEAVY_RUN_CAPPED:-}" ]; then
  # (--probe and --queue are reads that end at once: never capped; friction 214a367: a capped --queue printed usage, no queue)
  MAX=${HEAVY_RUN_ATTACHED_MAX:-60}; [[ "$MAX" =~ ^[1-9][0-9]{0,5}$ ]] || MAX=60
  echo "heavy-run: attached inside a Claude Code session: limited to ${MAX}s (its reaper kills session background shells); a long job: --detach LOG" >&2
  again
  HEAVY_RUN_CAPPED=1 timeout -k 5 "$MAX" bash "$(readlink -f -- "$0")" "${AGAIN[@]}" -- "$@"; r=$?
  case $r in
    124|137) echo "heavy-run: stopped after ${MAX}s (attached inside a Claude Code session); run it again with --detach LOG" >&2; exit 124 ;;
  esac
  exit "$r"
fi

if [ -n "$HOST" ]; then   # run on a lane host (see the header); this host's lock is never touched here
  if [ "$HOST" = auto ]; then HOSTS=("${GL[@]}"); else HOSTS=("$HOST"); fi   # every name already checked, above
  [ "${#HOSTS[@]}" -ge 1 ] || { echo "heavy-run: HEAVY_RUN_HOSTS is empty" >&2; exit 22; }
  [ -n "$DIR" ] || DIR=$PWD
  SELF=${HEAVY_RUN_REMOTE_SCRIPT:-$(readlink -f -- "$0")}
  SSH=${HEAVY_RUN_SSH:-ssh}
  q() { printf '%q' "$1"; }
  # the look, by the host's own heavy-run --probe (the queue and the lock): 0 free · 75 busy · 22 a copy that refuses
  # --probe · 3 no DIR · 4 no script · anything else (ssh's 255) unreachable
  probe="cd -- $(q "$DIR") 2>/dev/null || exit 3; [ -f $(q "$SELF") ] || exit 4; bash $(q "$SELF") --probe >/dev/null 2>&1"
  pick=""; busy=""; seen=()
  for h in "${HOSTS[@]}"; do
    if islocal "$h"; then bash -c "$probe" < /dev/null; r=$?   # this host, by its routing name; ssh gets $h
    else "$SSH" -o BatchMode=yes -o ConnectTimeout=8 "$h" "$probe" < /dev/null; r=$?; fi
    case $r in
      0) seen+=("$h free"); pick=$h; break ;;
      75) seen+=("$h busy"); [ -n "$busy" ] || busy=$h ;;
      3) seen+=("$h has no $(clean "$DIR" 160)") ;;
      4) seen+=("$h has no $(clean "$SELF" 160)") ;;
      5) seen+=("$h low on disk") ;;
      22) seen+=("$h refuses --probe (an older heavy-run, or a bad lock path)") ;;
      *) seen+=("$h unreachable (rc $r)") ;;
    esac
  done
  said=$(IFS=';'; printf '%s' "${seen[*]}" | sed 's/;/; /g')
  [ -n "$pick" ] || pick=$busy
  [ -n "$pick" ] || { echo "heavy-run: no host can run it ($said); CMD not run" >&2; exit 75; }
  echo "heavy-run: on $pick ($said), class $CLASS" >&2
  run="cd -- $(q "$DIR") && export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\""
  # here, this run already chose attached or capped: --attached keeps the inner run from capping again. Never sent over
  # ssh, where an older copy of this script would refuse it; ssh does not carry CLAUDECODE.
  att=""; ! islocal "$pick" || att=" --attached"
  # who holds the far run: this ssh (THE CALLER). In the environment, since an older copy would refuse an option
  if ! islocal "$pick" && [ "$CALLER" != none ]; then
    run="$run && export HEAVY_RUN_CALLER=ssh"
    [ -z "${HEAVY_RUN_CALLER_SILENT:-}" ] || run="$run && export HEAVY_RUN_CALLER_SILENT=$(q "$HEAVY_RUN_CALLER_SILENT")"
  fi
  # the hold cap and the admission limits set here go with the run (friction 2026-12-25 04:26); ssh carries no
  # environment, so without this the far side applied its own defaults. Each was checked above (a bad one is 22).
  for v in HEAVY_RUN_MAX_HOLD HEAVY_RUN_MAX_LOAD HEAVY_RUN_MAX_PAYLOAD; do   # never the mutant-ok set (MUTANT-OK GATE HOSTS)
    [ -z "${!v:-}" ] || run="$run && export $v=$(q "${!v}")"
  done
  run="$run && exec bash $(q "$SELF")$att --wait $WAIT --who $(q "$WHO")"
  for a in "${ARTS[@]}"; do run="$run --expect-artifact $(q "$a")"; done
  [ "$SHARDSET" = 0 ] || run="$run --shard $(q "$SHARD")"   # ssh carries no environment (see SHARD)
  run="$run --"
  for a in "$@"; do run="$run $(q "$a")"; done
  export HEAVY_RUN_TIMEOUT_SAID=$$   # the exec below keeps this pid (see UNDER TIMEOUT)
  if islocal "$pick"; then exec bash -c "$run"; fi
  # the sign of life the far side listens for; 60 unanswered ones (30 min), so a host that sleeps a while keeps its run.
  # Never a shared connection (ControlMaster): the master owns that one, so it sends no such sign and outlives this ssh.
  exec "$SSH" -o BatchMode=yes -o ConnectTimeout=8 -o ControlMaster=no -o ControlPath=none -o ServerAliveInterval=30 -o ServerAliveCountMax=60 "$pick" "$run"
fi
# The free-space preflight (see FREE-SPACE PREFLIGHT in the header): this host, before any ticket or slot.
HR_ROOT=$(cd "$(dirname "$(readlink -f -- "$0")")/.." 2>/dev/null && pwd)
ov=$(python3 -I "$HR_ROOT/scripts/lib/config_merge.py" "${HEAVY_RUN_CONFIG:-$HR_ROOT/config.json}" 2>/dev/null | jq -r '.heavyRun.minFreeGB // empty' 2>/dev/null)
if [[ "$ov" =~ ^[0-9]{1,5}$ ]] && [ "$((10#$ov))" -gt "$MINFREE" ]; then MINFREE=$((10#$ov)); fi
QFKB=""; QMNT=""
if [ "$QUEUE" = 1 ]; then   # a read (dc09d9ff): the card's free disk and floor, asked even at floor 0, never a refusal
  read -r QFKB QMNT < <(timeout -k 2 10 "${HEAVY_RUN_DF:-df}" -Pk -- "$PWD" 2>/dev/null | awk 'NR == 2 { print $4, $6 }')
  [[ "${QFKB:-}" =~ ^[0-9]{1,15}$ ]] || QFKB=""   # the mount point names the filesystem; never the working directory
elif [ "$NEXTSET" = 0 ] && [ "$MINFREE" -gt 0 ]; then   # a --next mark runs nothing: no floor
  fkb=$(timeout -k 2 10 "${HEAVY_RUN_DF:-df}" -Pk -- "$PWD" 2>/dev/null | awk 'NR == 2 { print $4 }')
  if ! [[ "$fkb" =~ ^[0-9]{1,15}$ ]]; then
    if [ "$PROBE" = 1 ]; then echo "heavy-run: low on disk: free space on $(clean "$PWD" 160) unknown (df gave no number); the floor is $MINFREE GB"; exit 5; fi
    echo "heavy-run: not started: ${MYID:-this host}: free space on $(clean "$PWD" 160) unknown (df gave no number), the floor is $MINFREE GB; retry later; CMD not run" >&2; exit 75
  fi
  if [ "$fkb" -lt "$((MINFREE * 1048576))" ]; then
    fgb=$(awk -v k="$fkb" 'BEGIN { printf "%.1f", k / 1048576 }')
    if [ "$PROBE" = 1 ]; then echo "heavy-run: low on disk: $fgb GB free on $(clean "$PWD" 160), under the $MINFREE GB floor"; exit 5; fi
    echo "heavy-run: not started: ${MYID:-this host} has $fgb GB free on $(clean "$PWD" 160), under the $MINFREE GB floor (--min-free-gb, HEAVY_RUN_MIN_FREE_GB, overlay .heavyRun.minFreeGB); retry later; CMD not run" >&2
    exit 75
  fi
fi
# TOOLCHAIN PATH and the compiler preflight (see the header): this host, before any ticket or slot.
if [ "$PROBE" = 0 ]; then
  TP=${HEAVY_RUN_TOOLPATH-$HOME/.local/bin:$HOME/.local/share/mise/shims:$HOME/.cargo/bin}
  IFS=: read -r -a tpd <<< "$TP"
  for d in "${tpd[@]}"; do   # appended: a tool the caller's PATH already finds stays the one that runs
    [ -n "$d" ] && [ -d "$d" ] || continue
    case ":$PATH:" in *":$d:"*) ;; *) PATH="${PATH:+$PATH:}$d" ;; esac
  done
  export PATH
  jobtext=$(printf '%s ' "$@"; echo; for a in "$@"; do
    if [ -f "$a" ] && [ -r "$a" ]; then head -c 2000000 -- "$a" 2>/dev/null | grep -avE '^[[:space:]]*#'; fi
  done)
  pre='(^|[[:space:];&|(`"'\''])' post='([[:space:];&|)`"'\'']|$)'
  for c in cargo rustc go; do
    re="$pre$c$post"; [ "$c" != go ] || re="${pre}go[[:space:]]+(build|test|run|vet|install|generate|mod|tool|list|env|version|get|work|clean|fmt)$post"
    grep -qE -- "$re" <<< "$jobtext" || continue
    cp=$(type -P "$c" 2>/dev/null) || { echo "heavy-run: the job runs $c, and no $c is on its PATH on ${MYID:-this host} (its PATH plus the toolchain dirs: $(clean "$TP" 200)); CMD not run" >&2; exit 69; }
    # a mise shim is on PATH whether or not a version is set for its tool: ask it (here, the job's cwd, so a local
    # mise config counts). A real binary is not asked.
    case "$cp" in */mise/shims/*) shim=1 ;; *) shim=0; [ "$(basename -- "$(readlink -f -- "$cp" 2>/dev/null)")" != mise ] || shim=1 ;; esac
    if [ "$shim" = 1 ]; then
      vargs=(--version); [ "$c" != go ] || vargs=(version)
      if ! verr=$(timeout -k 5 30 "$cp" "${vargs[@]}" 2>&1 >/dev/null); then
        echo "heavy-run: the job runs $c, and the $c on its PATH on ${MYID:-this host} is a mise shim that resolves to no version ($(clean "$cp" 200): $(clean "$(head -1 <<<"$verr")" 200)); CMD not run" >&2; exit 69
      fi
    fi
  done
fi
POLL=${HEAVY_RUN_POLL:-60}
[[ "$POLL" =~ ^[1-9][0-9]{0,4}$ ]] || POLL=60

FLOOR=${HEAVY_RUN_MEM_FLOOR_MB:-6144}; [[ "$FLOOR" =~ ^[0-9]{1,7}$ ]] || FLOOR=6144; FLOOR=$((10#$FLOOR))
# PER-LANE RUNNING CAP (Sen 2026-12-24 12:39, Flow row 61837b19: one lane ran six units at once, load 72): see the header.
LANECAP=${HEAVY_RUN_LANE_CAP-2}
[[ "$LANECAP" =~ ^[0-8]$ ]] || { echo "heavy-run: HEAVY_RUN_LANE_CAP must be 0-8 (0 = no cap; default 2): $(clean "$LANECAP" 20)" >&2; exit 22; }
memavail() {   # MemAvailable in MB; unreadable counts as 0, so the floor holds the job (fail closed)
  local kb; kb=$(sed -n 's/^MemAvailable:[[:space:]]*\([0-9]\{1,12\}\) kB$/\1/p' "${HEAVY_RUN_MEMINFO:-/proc/meminfo}" 2>/dev/null | head -n 1)
  printf '%s' "$(( ${kb:-0} / 1024 ))"
}
if [ "$CLASS" != heavy ]; then
  [ "$PROBE" = 1 ] || [ "$QUEUE" = 1 ] || [ "$NEXTSET" = 1 ] || echo "heavy-run: on this host ($(clean "$SHORT" 64)), class $CLASS" >&2   # --queue prints only its read
  if [ "$CLASS" = small ]; then LOCK=${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}
  else LOCK=${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}; fi
else LOCK=${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}; fi
HOLDER="$LOCK.holder"
if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && [ ! -f "$LOCK" ]; }; then
  echo "heavy-run: $LOCK is not a regular file; refusing to lock through it" >&2; exit 22
fi
mkdir -p -- "$(dirname -- "$LOCK")" || exit 22
exec 9>>"$LOCK" || { echo "heavy-run: cannot open $LOCK" >&2; exit 22; }
SLOTS=1; SLOT=1   # the gate-capacity slots (see the header); slot 1 is LOCK on fd 9
if [ "$CLASS" = heavy ]; then
  if [ -n "${HEAVY_RUN_SLOTS:-}" ]; then SLOTS=$HEAVY_RUN_SLOTS
  else
    MES=$(hostname -s 2>/dev/null || hostname); MES=${MES%%.*}
    for e in ${HEAVY_RUN_HOST_SLOTS-serialhub=2 gpu0=2 gpu1=2}; do [ "${e%%=*}" != "$MES" ] || SLOTS=${e#*=}; done
  fi
  [[ "$SLOTS" =~ ^[1-8]$ ]] || { echo "heavy-run: slots must be 1-8 (HEAVY_RUN_SLOTS, HEAVY_RUN_HOST_SLOTS): $(clean "$SLOTS" 20)" >&2; exit 22; }
elif [ "$CLASS" = small ]; then   # SMALL SLOTS (see the header): this tree's overlay only; a caller variable may only lower it
  SS=""
  if mj=$(env -u DREAMTEAM_HOST python3 -I "$HR_ROOT/scripts/lib/config_merge.py" "$HR_ROOT/config.json" 2>/dev/null); then
    SS=$(jq -r 'if (.heavyRun | type) == "object" and (.heavyRun | has("smallSlots"))
                then (.heavyRun.smallSlots | if type == "number" then tostring else "not a number: " + tojson end) else "" end' <<<"$mj" 2>/dev/null)
  fi
  [ -n "$SS" ] || SS=1
  [[ "$SS" =~ ^[1-8]$ ]] || { echo "heavy-run: the host overlay's .heavyRun.smallSlots must be 1-8: $(clean "$SS" 40)" >&2; exit 22; }
  SLOTS=$SS
  if [[ "${HEAVY_RUN_SMALL_SLOTS:-}" =~ ^[1-8]$ ]] && [ "$HEAVY_RUN_SMALL_SLOTS" -lt "$SLOTS" ]; then SLOTS=$HEAVY_RUN_SMALL_SLOTS; fi
fi
slotlock() { if [ "$1" = 1 ]; then printf '%s' "$LOCK"; else printf '%s.%s' "$LOCK" "$1"; fi; }
for ((k = 2; k <= SLOTS; k++)); do
  sl=$(slotlock "$k")
  if [ -L "$sl" ] || { [ -e "$sl" ] && [ ! -f "$sl" ]; }; then echo "heavy-run: $sl is not a regular file; refusing to lock through it" >&2; exit 22; fi
done
nfree() {   # how many slots are free now (a look: each lock tried and let go at once)
  local k fd c=0
  for ((k = 1; k <= SLOTS; k++)); do
    exec {fd}>>"$(slotlock "$k")" || continue
    if flock -n "$fd"; then flock -u "$fd"; c=$((c + 1)); fi
    exec {fd}>&-
  done
  printf '%s' "$c"
}
take() {    # with $1 live tickets ahead: take a slot only while more than $1 are free; its lock moves to fd 9
  local k fd
  [ "$(nfree)" -gt "$1" ] || return 1
  for ((k = 1; k <= SLOTS; k++)); do
    exec {fd}>>"$(slotlock "$k")" || continue
    if flock -n "$fd"; then exec 9>&"$fd" {fd}>&-; SLOT=$k; return 0; fi
    exec {fd}>&-
  done
  return 1
}

# holder: one line about the current holder(s), for people; a missing or junk file says so. It reads HOLDL, the holder
# lines the last scan read through the bounded reader (qread: no follow, non-blocking, a regular file, 600 bytes), so a
# FIFO or a link at a .holder never blocks or redirects a look (xreview r1 of #681, item 6). Builtins only.
HOLDL=()
holder() {
  local h pid k out=""
  for ((k = 1; k <= SLOTS; k++)); do
    h=${HOLDL[$((k - 1))]:-}
    [ -n "$h" ] || continue
    pid=""; [[ "$h" =~ (^|[[:space:]])pid=([0-9]{1,9})([[:space:]]|$) ]] && pid=${BASH_REMATCH[2]}
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then h="$h (pid $pid gone: a stale holder file; the lock is held by something else)"; fi
    out="${out:+$out; }$(clean "$h" 600)"
  done
  [ -n "$out" ] || { echo "holder unknown (no $HOLDER: an older heavy-run, or a raw flock on the lock)"; return; }
  printf '%s' "$out"
}
held() { local k; for ((k = 1; k <= SLOTS; k++)); do [ ! -s "$(slotlock "$k").holder" ] || return 0; done; return 1; }
lane_running() {   # this lane's RUNNING units on this host, every class: holder files whose who= is this lane and whose pid still runs
  local base f h p w me c=0; me=$(clean "$WHO" 64)
  for base in "${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}" "${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}" "${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}"; do
    for f in "$base.holder" "$base".{2..8}.holder; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      h=$(head -c 600 -- "$f" 2>/dev/null | head -n 1)
      w=$(sed -n 's/^who=\([^ ]*\) .*/\1/p' <<<"$h"); p=$(sed -n 's/.*\bpid=\([0-9]\{1,9\}\)\b.*/\1/p' <<<"$h")
      [ "$w" = "$me" ] && [ -n "$p" ] && kill -0 "$p" 2>/dev/null && c=$((c + 1))
    done
  done
  printf '%s' "$c"
}
# lane_behind <running>: how many OTHER lanes have a live ticket waiting for a slot on this host (any class) while running fewer
# units than this lane's <running>. A ticket marked "mem ..." (waiting for memory or on its own lane cap) is not waiting for a
# slot and does not count. ONE python3 for the whole scan (friction 5f7e122: a waiter's look must not fork per ticket). Tickets
# and holder files are opened as tickethead does (O_NOFOLLOW, O_NONBLOCK, a regular file by fstat, at most 300/600 bytes).
# No python3, or any error: 0 (fail open to the plain cap).
lane_behind() {
  python3 -I -c 'import os, re, stat, sys
me, mine = sys.argv[1], int(sys.argv[2])
def head(p, n):
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_NOCTTY)
    except OSError:
        return None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None
        return os.read(fd, n).split(b"\n", 1)[0].decode("utf-8", "replace")
    except OSError:
        return None
    finally:
        os.close(fd)
def pid_alive(pid):
    try:
        os.kill(pid, 0); return True
    except PermissionError:
        return True
    except OSError:
        return False
def started(pid):
    try:
        s = open("/proc/%d/stat" % pid).read()
    except OSError:
        return None
    f = s.rsplit(") ", 1)[-1].split()
    return f[19] if len(f) > 19 else None
running = {}
waiting = set()
for base in sys.argv[3:]:
    for h in [base + ".holder"] + ["%s.%d.holder" % (base, k) for k in range(2, 9)]:
        l = head(h, 600)
        if not l:
            continue
        w = re.match(r"who=(\S+) ", l); p = re.search(r"\bpid=([0-9]{1,9})\b", l)
        if w and p and pid_alive(int(p.group(1))):
            running[w.group(1)] = running.get(w.group(1), 0) + 1
    q = base + ".queue"
    try:
        names = os.listdir(q)
    except OSError:
        continue
    for b in names[:500]:
        m = re.fullmatch(r"[0-9]{20}\.([0-9]{1,9})\.([0-9]{1,20})", b)
        if not m:
            continue
        st = started(int(m.group(1)))
        if st is None or (m.group(2) != "0" and st != m.group(2)):
            continue
        l = head(os.path.join(q, b), 300)
        if not l or l.startswith("mem "):
            continue
        w = re.match(r"who=(\S+) ", l)
        if w and w.group(1) != me:
            waiting.add(w.group(1))
print(sum(1 for w in waiting if running.get(w, 0) < mine))' "$(clean "$WHO" 64)" "$1" \
    "${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}" "${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}" "${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}" 2>/dev/null || printf 0
}

# The queue: one ticket file per waiting run, named <20-digit ns arrival>.<pid>.<pid's start time in clock ticks>.
# Only the run whose ticket is the oldest LIVE one may try the flock, so the lock goes to waiters in arrival order and
# a newcomer can never jump the line (realmwatch-dt, serialhub 2026-12-15: queued 04:42, waited 2700 s while three
# later arrivals each took the lock; exit 75). A ticket is live only while its pid runs AND that pid's start time still
# matches (a reused pid is a different process); a dead or stale ticket is removed by whoever meets it, never waited on.
pstart() {   # field 22 of /proc/PID/stat (start time in clock ticks); the comm field may hold spaces or ')'. Builtins only
  local s f; { read -r s < "/proc/$1/stat"; } 2>/dev/null || return 1
  s=${s##*) }; read -r -a f <<<"$s"; [[ "${f[19]:-}" =~ ^[0-9]+$ ]] || return 1; printf '%s' "${f[19]}"
}
alive() { local s; s=$(pstart "$1") || return 1; [ "$2" = 0 ] || [ "$s" = "$2" ]; }
# tickethead <path>: a ticket's first line (at most 300 bytes read), or nothing and 1. (xreview r2 of 571, finding 1) The
# ONE reader of a ticket, and no path test before it: a check-then-open lets the ticket be swapped in between. It opens
# once with O_NONBLOCK (a FIFO never blocks the open), O_NOFOLLOW and O_NOCTTY, then the OPENED descriptor must be a
# regular file (fstat): a replacement after the open cannot redirect it. O_NOFOLLOW refuses a symlink only as the LAST
# component (the ticket itself); directories above it are followed as usual, so the claim holds for a ticket in a queue
# directory that is not itself swapped (QDIR is this user's, checked at start, not pinned after). It reads at most 300
# bytes: that bounds the input taken from a ticket, not how long a scan takes (a look starts one python3 for all tickets, qread;
# the deadline is re-checked after any acquisition, below, so a slow scan cannot run CMD late). A ticket it cannot read is an
# ordinary live ticket: it keeps its place in line and is never reported as a memory waiter. No python3: every ticket
# reads as ordinary (fail closed: a memory waiter then takes a place in line again, as before 0a8ffd0).
tickethead() {
  python3 -I -c 'import os, stat, sys
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_NOCTTY)
except OSError:
    sys.exit(1)
try:
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        sys.exit(1)
    b = os.read(fd, 300)
finally:
    os.close(fd)
sys.stdout.write(b.split(b"\n", 1)[0].decode("utf-8", "replace"))' "$1" 2>/dev/null
}
# THE LEAD'S NEXT MARK (see the header): LOCK.next names one ticket; it counts only while that ticket is a live waiter.
markname() {   # the marked ticket's name while it is a live waiting ticket, else nothing and 1
  local l t
  [ -e "$LOCK.next" ] || [ -L "$LOCK.next" ] || return 1
  l=$(tickethead "$LOCK.next") || return 1
  t=$(sed -n 's/^ticket=\([0-9]\{20\}\.[0-9]\{1,9\}\.[0-9]\{1,20\}\) .*/\1/p' <<<"$l")
  [[ "$t" =~ ^[0-9]{20}\.([0-9]{1,9})\.([0-9]{1,20})$ ]] || return 1
  [ -e "$QDIR/$t" ] && alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" || return 1
  printf '%s' "$t"
}
markfield() {   # who | reason: that field of the mark (the reason is last on its line). The FIRST " by=" ends the who and
  local l r      # the first " reason=" starts the reason, so a reason holding " by=x at=y reason=z" shifts neither
  l=$(tickethead "$LOCK.next") || return 1
  [[ "$l" == "ticket="*" who="*" by="*" reason="* ]] || return 1
  case "$1" in
    who) r=${l#* who=}; printf '%s' "${r%% by=*}" ;;
    reason) printf '%s' "${l#* reason=}" ;;
  esac
}
nextsays() { [ -e "$LOCK.next" ] && markname >/dev/null || return 0; printf '; next: %s (%s)' "$(markfield who)" "$(markfield reason)"; }
# qread <nholders> <holder path>... <ticket path> <pid> <start>...: ONE python3 for a whole look (Flow ad0149a0 item nine,
# Sen 05:43, 2026-12-25: one python3 per live ticket per look, every 2 s, from about 30 waiters, held a gate host's load
# at 38). Every file is opened as tickethead opens a ticket (O_NONBLOCK, O_NOFOLLOW, O_NOCTTY, then fstat: a regular
# file) and its first line kept: 600 bytes of a holder, 300 of a ticket. Output, in order: one line per holder file,
# then two lines per ticket: its waiter's cgroup, then its head. The cgroup is read from HEAVY_RUN_PROC/PID/cgroup (the
# v2 line "0::PATH"; default /proc) BETWEEN two reads of PID's start time, both equal to the ticket's (xreview r1 of
# #681, item 4: a pid reused between the scan's check and the cgroup read is another process); a changed or unreadable
# start time, or a path with a control or non-ASCII byte, gives an empty line (not frozen). An unreadable file gives
# an empty line too (an ordinary live ticket; a holder unknown). No python3: no lines (every ticket ordinary, counted).
qread() {
  python3 -I -c 'import os, stat, sys
proc = os.environ.get("HEAVY_RUN_PROC") or "/proc"
def head(p, n):
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_NOCTTY)
    except OSError:
        return b""
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return b""
        return os.read(fd, n).split(b"\n", 1)[0]
    except OSError:
        return b""
    finally:
        os.close(fd)
def start(pid):
    try:
        with open(proc + "/" + pid + "/stat", "rb") as f:
            s = f.read(4096)
    except OSError:
        return None
    f = s.rsplit(b") ", 1)[-1].split()
    return f[19] if len(f) > 19 and f[19].isdigit() else None
def cgroup(pid, st):
    s1 = start(pid)
    if s1 is None or (st != b"0" and s1 != st):
        return b""
    try:
        with open(proc + "/" + pid + "/cgroup", "rb") as f:
            lines = f.read(65536).split(b"\n")
    except OSError:
        return b""
    c = next((l[3:] for l in lines if l.startswith(b"0::")), b"")
    if start(pid) != s1 or any(ch < 32 or ch > 126 for ch in c):
        return b""
    return c
out = sys.stdout.buffer
a = sys.argv[1:]
nh = int(a[0])
for p in a[1:1 + nh]:
    out.write(head(p, 600).replace(b"\r", b"?") + b"\n")
t = a[1 + nh:]
for i in range(0, len(t) - 2, 3):
    out.write(cgroup(t[i + 1], t[i + 2].encode()) + b"\n")
    out.write(head(t[i], 300).replace(b"\r", b"?") + b"\n")' "$@" 2>/dev/null
}
# frozen <cgroup path>: that cgroup, one above it, or the root is frozen (cgroup.freeze holds 1; Flow ad0149a0, Sen
# 05:44: three head waiters in an older freeze stalled a gate host's heavy class with two slots free for 30+ min). The
# path is the waiter's, from qread (identity-checked); each cgroup.freeze is read under HEAVY_RUN_CGROOT (default
# /sys/fs/cgroup); builtins only. CONFINED (xreview r1 of #681, item 4): a path that is not absolute, or that has a
# "." or ".." component (a namespace-relative path can), is refused, never joined to the root: not frozen. A file it
# cannot read counts as not frozen (the ticket counts, as a live one does). SNAPSHOT SEMANTICS: this is one look; a
# freeze or a thaw after it is seen at the next look. There is no atomic claim from "frozen" to a slot: a run admitted
# past a frozen ticket stays admitted when that ticket is thawed, and the thawed ticket counts again in its old place.
frozen() {
  local cg=$1 v root=${HEAVY_RUN_CGROOT:-/sys/fs/cgroup}
  [[ "$cg" == /* ]] || return 1
  [[ "$cg" =~ (^|/)\.\.?(/|$) ]] && return 1
  cg=${cg%/}
  while :; do
    v=""; { read -r -n 4 v < "$root$cg/cgroup.freeze"; } 2>/dev/null
    [ "$v" = 1 ] && return 0
    [ -n "$cg" ] || break
    cg=${cg%/*}
  done
  return 1
}
# scan: one look at the queue, ONE python3 (qread) for every live ticket but ours and every holder file. Sets AHEAD, the live tickets
# before ours that count, and MEMW, "; N waiting for memory: who=... floor=...MB since=HH:MM, ...", then
# "; N waiting for its lane cap: who=... since=HH:MM, ..." (each "" when there is none). Dead or
# stale tickets before ours are removed on the way. Two kinds take no slot and do not count: a waiter under its memory
# floor ("mem ..." in its ticket; friction 0a8ffd0) and a waiter whose cgroup is frozen (Sen 05:44). Each keeps its
# place: its ticket is not touched, so when memory returns or it is thawed it counts again where it was.
scan() {
  local f b p st i l c k=0 lk=0 lw="" nt=0 hp=() tk=() older=() lines=() mk
  # "before" is BYTE order whatever the caller's locale (Flow 4b609ff6, Oracle R2): a tie on the 20 digits falls to
  # .pid.start, and en_US.UTF-8 collation skips the dots, so two waiters in different locales could each count the other
  # ahead and leave a free slot idle until a deadline. The local LC_ALL is restored on return; CMD never sees it.
  local LC_ALL=C
  AHEAD=0; MEMW=""; HOLDL=()
  mk=$(markname) || mk=""   # the lead's next mark (see the header): it counts none ahead of it, and every other waiter counts it
  for ((i = 1; i <= SLOTS; i++)); do f=$LOCK; [ "$i" = 1 ] || f="$LOCK.$i"; hp+=("$f.holder"); done
  for f in "$QDIR"/*; do
    b=${f##*/}
    [[ "$b" =~ ^[0-9]{20}\.([0-9]{1,9})\.([0-9]{1,20})$ ]] || continue
    p=${BASH_REMATCH[1]}; st=${BASH_REMATCH[2]}
    [ "$b" != "${ME:-}" ] || continue
    if alive "$p" "$st"; then
      tk+=("$f" "$p" "$st"); nt=$((nt + 1)); if [[ "$b" < "$ME" ]] || { [ -n "$mk" ] && [ "$b" = "$mk" ]; }; then older+=(1); else older+=(0); fi
    elif [[ "$b" < "$ME" ]]; then rm -f -- "$f"; fi
  done
  [ "$nt" -gt 0 ] || held || return 0
  mapfile -t lines < <(qread "${#hp[@]}" "${hp[@]}" "${tk[@]}")
  HOLDL=("${lines[@]:0:${#hp[@]}}")
  for ((i = 0; i < nt; i++)); do
    c=${lines[$((${#hp[@]} + 2 * i))]:-}; l=${lines[$((${#hp[@]} + 2 * i + 1))]:-}
    if [[ "$l" =~ ^mem\ (who=.*)\ floor=[0-9]+MB(\ since=[0-9:]+)\ on=(lane|next)$ ]]; then   # set aside, but not by memory
      [ "${BASH_REMATCH[3]}" = next ] || { lk=$((lk + 1)); lw="${lw:+$lw, }$(clean "${BASH_REMATCH[1]}${BASH_REMATCH[2]}" 200)"; }
    elif [ "${l:0:4}" = "mem " ]; then k=$((k + 1)); MEMW="${MEMW:+$MEMW, }$(clean "${l:4}" 200)"
    elif [ "${older[$i]}" = 1 ] && ! frozen "$c"; then AHEAD=$((AHEAD + 1)); fi
  done
  [ "$k" = 0 ] || MEMW="; $k waiting for memory: $MEMW"
  [ "$lk" = 0 ] || MEMW="$MEMW; $lk waiting for its lane cap: $lw"
  [ -z "$mk" ] || [ "$mk" != "${ME:-}" ] || AHEAD=0
}
AHEAD=0; MEMW=""
# mark 0: an ordinary ticket. mark mem|lane|next: set aside (it holds up nobody), and by what. The first word stays "mem" for all
# three: an older copy of this script still running beside us reads only that word.
mark() { if [ "$1" != 0 ]; then printf 'mem who=%s floor=%sMB since=%s%s\n' "$(clean "$WHO" 64)" "$FLOOR" "$(date +%H:%M)" "$([ "$1" = mem ] || printf ' on=%s' "$1")" > "$QDIR/$ME"; else printf '%s\n' "${TLINE:-}" > "$QDIR/$ME"; fi; }
says() {     # the holder, plus the queue ahead of us when there is one, plus any job waiting for memory (from the last scan)
  local n=$1
  if [ "$n" -gt 0 ]; then
    if held; then printf '%s; %s queued ahead' "$(holder)" "$n"; else printf 'no holder; %s queued ahead' "$n"; fi
  else holder; fi
  nextsays
  printf '%s' "$MEMW"   # from the last scan
}

QDIR="$LOCK.queue"
if [ -L "$QDIR" ] || { [ -e "$QDIR" ] && [ ! -d "$QDIR" ]; }; then
  echo "heavy-run: $QDIR is not a directory; refusing to queue through it" >&2; exit 22
fi
mkdir -p -m 700 -- "$QDIR" || { echo "heavy-run: cannot create $QDIR" >&2; exit 22; }
# checked once, here (item nine: the wait loop probes no path): this user's, and nobody else's to write (0700)
[ -O "$QDIR" ] || { echo "heavy-run: $QDIR is not this user's; refusing to queue through it" >&2; exit 22; }
chmod 700 -- "$QDIR" 2>/dev/null || { echo "heavy-run: cannot make $QDIR this user's alone (0700)" >&2; exit 22; }
if [ "$NEXTSET" = 1 ]; then   # THE LEAD'S NEXT MARK, written here (the lead was asked above, on this host or on the lead's)
  cand=(); cw=""; cp=""
  for f in "$QDIR"/*; do
    b=${f##*/}
    [[ "$b" =~ ^[0-9]{20}\.([0-9]{1,9})\.([0-9]{1,20})$ ]] || continue
    p=${BASH_REMATCH[1]}; alive "$p" "${BASH_REMATCH[2]}" || continue
    t=$(tickethead "$f")
    if [ "${t:0:4}" = "mem " ]; then w=$(sed -n 's/^mem who=\(.*\) floor=.*/\1/p' <<<"$t"); else w=$(sed -n 's/^who=\(.*\) class=.*/\1/p' <<<"$t"); fi
    if [[ "$NEXT" =~ ^[0-9]+$ ]]; then [ "$p" = "$NEXT" ] || continue; else [ "$w" = "$NEXT" ] || continue; fi
    cand+=("$b"); cw=$w; cp=$p
  done
  [ "${#cand[@]}" -ge 1 ] || { echo "heavy-run: --next: no live waiting ticket for $(clean "$NEXT" 64) in this host's $CLASS queue; nothing marked" >&2; exit 22; }
  [ "${#cand[@]}" = 1 ] || { echo "heavy-run: --next: $(clean "$NEXT" 64) has ${#cand[@]} waiting tickets in this $CLASS queue; name one by its pid; nothing marked" >&2; exit 22; }
  for x in "$LOCK.next" "$LOCK.next.log" "$LOCK.next.lock"; do
    if [ -L "$x" ] || { [ -e "$x" ] && [ ! -f "$x" ]; }; then echo "heavy-run: $x is not a regular file; refusing to write through it; nothing marked" >&2; exit 22; fi
  done
  # the one-mark check, the log line and the mark: one step under LOCK.next.lock (Oracle R2 of #823; two calls used to both
  # pass the check, and the first was told its mark took when the second's replaced it)
  exec {nl}>>"$LOCK.next.lock" || { echo "heavy-run: cannot open $(clean "$LOCK.next.lock" 160); nothing marked" >&2; exit 74; }
  flock -w 30 "$nl" || { echo "heavy-run: --next: another mark of this $CLASS queue held its lock for 30s; nothing marked" >&2; exit 75; }
  if markname >/dev/null; then
    echo "heavy-run: --next: $(markfield who) is already marked to go next in this $CLASS queue ($(markfield reason)); one mark at a time, until that ticket starts; nothing marked" >&2; exit 75
  fi
  at=$(date +%Y-%m-%dT%H:%M:%S%z); hn=$(clean "$(hostname -s 2>/dev/null || hostname)" 64); cw=$(clean "$cw" 64)
  # the log first: a mark that cannot be logged is not made (74)
  printf 'at=%s by=%s host=%s class=%s ticket=%s who=%s reason=%s\n' "$at" "$BY" "$hn" "$CLASS" "${cand[0]}" "$cw" "$REASON" >> "$LOCK.next.log" 2>/dev/null \
    || { echo "heavy-run: cannot write $(clean "$LOCK.next.log" 160); nothing marked" >&2; exit 74; }
  nt=""   # a new temporary name (mktemp: O_EXCL, so a file planted at a guessed name is never written through)
  { nt=$(mktemp -- "$LOCK.next.XXXXXX") && printf 'ticket=%s who=%s by=%s at=%s reason=%s\n' "${cand[0]}" "$cw" "$BY" "$at" "$REASON" > "$nt" && mv -f -- "$nt" "$LOCK.next"; } 2>/dev/null \
    || { [ -z "$nt" ] || rm -f -- "$nt"; echo "heavy-run: cannot write $(clean "$LOCK.next" 160); nothing marked (the log line stays)" >&2; exit 74; }
  echo "heavy-run: next in $hn's $CLASS queue: $cw (pid $cp), by $BY: $REASON"
  exit 0
fi
if [ "$QUEUE" = 1 ]; then   # a read (see the header): the holder and the live waiters; no ticket, nothing removed or run
  iso() { date -d "@$1" +%Y-%m-%dT%H:%M:%S%z 2>/dev/null || printf '?'; }
  js() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }
  jsn() { if [ -n "$1" ]; then js "$1"; else printf 'null'; fi; }
  nf=0; hk=(); hw=(); hs=()   # every slot (gate capacity): a held one's holder file says who and since (cwd and cmd stay in the file)
  for ((k = 1; k <= SLOTS; k++)); do
    exec {fd}>>"$(slotlock "$k")" || continue
    if flock -n "$fd"; then flock -u "$fd"; nf=$((nf + 1))
    else
      h=$(tickethead "$(slotlock "$k").holder")   # the one reader (no follow, a regular file, 300 bytes)
      hk+=("$k"); hw+=("$(sed -n 's/^who=\(.*\) host=.*/\1/p' <<<"$h")"); hs+=("$(sed -n 's/.* start=\([^ ]*\) .*/\1/p' <<<"$h")")
    fi
    exec {fd}>&-
  done
  free=0; [ "$nf" = 0 ] || free=1
  qw=(); qc=(); qs=(); qm=(); ql=(); qn=()
  mk=$(markname) || mk=""; mr=""; [ -z "$mk" ] || mr=$(markfield reason)   # the lead's next mark: listed first (see the header)
  qfiles() { local LC_ALL=C; QF=("$QDIR"/*); }   # arrival order is byte order, as in scan(), whatever the locale
  qfiles
  for f in "${QF[@]}"; do
    b=${f##*/}
    [[ "$b" =~ ^([0-9]{20})\.([0-9]{1,9})\.([0-9]{1,20})$ ]] || continue
    alive "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" || continue
    n=${BASH_REMATCH[1]}; t=$(tickethead "$f"); m=false; lcap=false
    if [ "${t:0:4}" = "mem " ]; then w=$(sed -n 's/^mem who=\(.*\) floor=.*/\1/p' <<<"$t")   # set aside: by memory, unless its last word says otherwise
      case "$t" in *" on=lane") lcap=true ;; *" on=next") ;; *) m=true ;; esac
    else w=$(sed -n 's/^who=\(.*\) class=.*/\1/p' <<<"$t"); fi
    c=$(sed -n 's/.* class=\([a-z]*\) .*/\1/p' <<<"$t"); c=${c:-$CLASS}; sn=$(iso "$((10#${n:0:11}))")
    if [ -n "$mk" ] && [ "$b" = "$mk" ]; then qw=("$w" "${qw[@]}"); qm=("$m" "${qm[@]}"); ql=("$lcap" "${ql[@]}"); qc=("$c" "${qc[@]}"); qs=("$sn" "${qs[@]}"); qn=("$mr" "${qn[@]}")
    else qw+=("$w"); qm+=("$m"); ql+=("$lcap"); qc+=("$c"); qs+=("$sn"); qn+=(""); fi
  done
  me=$(hostname -s 2>/dev/null || hostname)
  fgb=null; [ -z "$QFKB" ] || fgb=$(awk -v k="$QFKB" 'BEGIN { printf "%.1f", k / 1048576 }')
  l=$(tickethead "$LOCK.last"); lw=$(sed -n 's/^who=\(.*\) class=.*/\1/p' <<<"$l")
  lc=$(sed -n 's/.* class=\([a-z]*\) .*/\1/p' <<<"$l"); le=$(sed -n 's/.* exit=\([0-9]\{1,3\}\) .*/\1/p' <<<"$l")
  lt=$(sed -n 's/.* end=\([^ ]*\)$/\1/p' <<<"$l")
  if [ "$JSON" = 1 ]; then
    printf '{"host":%s,"class":%s,"free":%s,"holder":' "$(js "$(clean "${me%%.*}" 64)")" "$(js "$CLASS")" "$([ "$free" = 1 ] && echo true || echo false)"
    if [ "${#hw[@]}" = 0 ]; then printf 'null'; else printf '{"who":%s,"since":%s}' "$(jsn "${hw[0]}")" "$(jsn "${hs[0]}")"; fi
    printf ',"slots":%d,"free_slots":%d,"holders":[' "$SLOTS" "$nf"
    for i in "${!hw[@]}"; do
      [ "$i" = 0 ] || printf ','
      printf '{"slot":%d,"who":%s,"since":%s}' "${hk[$i]}" "$(jsn "${hw[$i]}")" "$(jsn "${hs[$i]}")"
    done
    printf ']'
    printf ',"queue":['
    for i in "${!qw[@]}"; do
      [ "$i" = 0 ] || printf ','
      printf '{"position":%d,"who":%s,"class":%s,"since":%s,"memory":%s,"lane_cap":%s,"next":%s}' "$((i + 1))" "$(jsn "${qw[$i]}")" "$(js "${qc[$i]}")" "$(js "${qs[$i]}")" "${qm[$i]}" "${ql[$i]}" "$(jsn "${qn[$i]}")"
    done
    printf '],"disk":{"mount":%s,"free_gb":%s,"floor_gb":%d}' "$(jsn "$(clean "${QMNT:-}" 160)")" "$fgb" "$MINFREE"
    printf ',"last":'
    if [ -n "$le" ]; then printf '{"who":%s,"class":%s,"exit":%d,"end":%s}' "$(jsn "$lw")" "$(js "${lc:-$CLASS}")" "$((10#$le))" "$(jsn "$lt")"
    else printf 'null'; fi
    printf '}\n'
  else
    hl=""; for i in "${!hw[@]}"; do hl="${hl:+$hl, }${hw[$i]:-unknown} since ${hs[$i]:-?}"; done
    if [ "$SLOTS" = 1 ]; then
      if [ "$free" = 1 ]; then line="heavy-run: free"; else line="heavy-run: held by ${hl:-unknown since ?}"; fi
    else
      line="heavy-run: $nf of $SLOTS slots free"; [ -z "$hl" ] || line="$line; held by $hl"
    fi
    if [ "${#qw[@]}" = 0 ]; then line="$line; nothing queued"
    else
      line="$line; ${#qw[@]} queued:"
      for i in "${!qw[@]}"; do [ "$i" = 0 ] || line="$line,"; line="$line $((i + 1)) ${qw[$i]:-unknown} since ${qs[$i]}"; [ -z "${qn[$i]}" ] || line="$line (next: ${qn[$i]})"; done
    fi
    printf '%s\n' "$line"
  fi
  exit 0
fi
if [ "${PROBE:-0}" = 1 ]; then   # is this host free? no live ticket queued AND the flock free; takes no ticket, runs nothing
  ME=99999999999999999999; scan; n=$AHEAD
  if [ "$SLOTS" -gt 1 ]; then f=$(nfree)
    [ "$f" -gt "$n" ] || { echo "heavy-run: busy: $(says "$n")"; exit 75; }
    echo "heavy-run: free ($f of $SLOTS slots)"; exit 0
  fi
  [ "$n" = 0 ] || { echo "heavy-run: busy: $(says "$n")" ; exit 75; }
  flock -n 9 || { echo "heavy-run: busy: $(holder)$MEMW"; exit 75; }
  flock -u 9
  if [ "$CLASS" != heavy ] && [ "$FLOOR" != 0 ] && [ "$(memavail)" -lt "$FLOOR" ]; then echo "heavy-run: busy: MemAvailable $(memavail) MB, under the $CLASS-job floor of ${FLOOR} MB$MEMW"; exit 75; fi
  if [ "$CLASS" != heavy ]; then echo "heavy-run: free (class $CLASS)$MEMW"; else echo "heavy-run: free"; fi; exit 0
fi
# THE QUEUE LOCK (xreview r1 of #681, item 6): LOCK.queue.lock (beside the queue dir, not in it: the dir holds
# tickets only), flock; a link or a non-regular file there is refused (22). Held while a ticket is named and written, and over
# each look's scan and slot take, so a look sees every older ticket whole and two looks never count the same free
# slots: FIFO is slot-TAKE order (a run admitted later can still start its CMD after a younger one: the admission cap
# comes after the take, and its lock is no queue). It is held for one look's scan (one python3) and one take, never
# across a wait; 10 s without it: this look takes nothing (a ticket that cannot be written: 75, CMD not run).
QLK="$QDIR.lock"
if [ -L "$QLK" ] || { [ -e "$QLK" ] && [ ! -f "$QLK" ]; }; then echo "heavy-run: $QLK is not a regular file; refusing to lock through it" >&2; exit 22; fi
exec {QFD}>>"$QLK" || { echo "heavy-run: cannot open $QLK" >&2; exit 22; }
flock -w 10 "$QFD" || { echo "heavy-run: the queue lock ($QLK) stayed held for 10 s; CMD not run" >&2; exit 75; }
# The arrival (Flow 4b609ff6): EPOCHREALTIME first (bash 5, no fork, so it cannot fail under load; its decimal mark follows
# the locale, so only its digits are kept), in ns; else date +%s%N. A run whose sub-second is unknown is named at the END of
# its second (it used to be the start, so it went ahead of every run that arrived earlier in that second), and one with no
# clock at all at the end of the line. bash 5's EPOCHREALTIME has 6 decimals, so 16 digits (17 after 2286); any other
# length is not taken (an 8-digit value used to become a name that sorted ahead of everyone).
ns=${EPOCHREALTIME:-}; ns=${ns//[!0-9]/}; if [ ${#ns} -ge 16 ] && [ ${#ns} -le 17 ]; then ns="${ns}000"; else ns=$(date +%s%N); fi
if ! [[ "$ns" =~ ^[0-9]{1,19}$ ]]; then
  ns=$(date +%s); if [[ "$ns" =~ ^[0-9]{1,10}$ ]]; then ns="${ns}999999999"; else ns=9223372036854775807; fi
fi
ME="$(printf '%020d' "$((10#$ns))").$$.$(pstart $$ || echo 0)"
trap 'rm -f -- "$QDIR/$ME"' EXIT
SUBMITTED=$(date +%Y-%m-%dT%H:%M:%S%z)   # the queue entry: the holder line's submitted=, beside start= (the slot taken)
TLINE="who=$(clean "$WHO" 64) class=$CLASS${SHW} since=$SUBMITTED"
printf '%s\n' "$TLINE" > "$QDIR/$ME" \
  || { echo "heavy-run: cannot write a ticket in $QDIR" >&2; exit 22; }   # who queued it, for --queue
flock -u "$QFD"
# between two queue looks a waiter sleeps QPOLL s: default 30 and never under HEAVY_RUN_QPOLL_MIN (default 30; a test
# seam, never a lane's knob). Flow ad0149a0 item nine: at 2 s, about 30 waiters were a gate host's load.
QMIN=${HEAVY_RUN_QPOLL_MIN:-30}; [[ "$QMIN" =~ ^[1-9][0-9]{0,3}$ ]] || QMIN=30
QPOLL=${HEAVY_RUN_QPOLL:-30}
[[ "$QPOLL" =~ ^[1-9][0-9]{0,3}$ ]] || QPOLL=30
[ "$QPOLL" -ge "$QMIN" ] || QPOLL=$QMIN
JOBLOG=${HEAVY_RUN_JOBLOG:-$HOME/.local/state/heavy-run/jobs.log}
t_in=$SECONDS; q_in=""; h_in=-   # the entry: the clock, the live runs ahead, the live holder (its who=, else -)
holder_who() {   # the who= of the first slot holder whose pid still runs, else -; for the record only, never a decision
  local k h p w   # from HOLDL, the last scan's bounded reads (item 6); builtins only
  for ((k = 1; k <= SLOTS; k++)); do
    h=${HOLDL[$((k - 1))]:-}; p=""; w=""
    [[ "$h" =~ (^|[[:space:]])pid=([0-9]{1,9})([[:space:]]|$) ]] && p=${BASH_REMATCH[2]}
    [[ "$h" =~ ^who=([^ ]*)\  ]] && w=${BASH_REMATCH[1]}
    if [ -n "$p" ] && [ -n "$w" ] && kill -0 "$p" 2>/dev/null; then clean "$w" 64; return 0; fi
  done
  printf -- -
}
jobrec() {   # <exit> <wait s> <run s>: one line per job (see the header); never changes the exit status
  local ln d e=$1 w=$2 r=$3; shift 3; d=$(dirname -- "$JOBLOG")
  ln="end=$(date +%Y-%m-%dT%H:%M:%S%z) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) who=$(clean "$WHO" 64) class=$CLASS${SHW} queue=${q_in:-0} holder=$h_in wait=$w run=$r exit=$e cmd=$(clean "$*" 120)"
  if [ -L "$JOBLOG" ] || { [ -e "$JOBLOG" ] && [ ! -f "$JOBLOG" ]; }; then
    echo "heavy-run: $(clean "$JOBLOG" 160) is not a regular file; job not recorded" >&2; return 0; fi
  { mkdir -p -- "$d" && printf '%s\n' "$ln" >> "$JOBLOG"; } 2>/dev/null || echo "heavy-run: cannot write $(clean "$JOBLOG" 160); job not recorded" >&2
  return 0
}

mark_waits() {   # 0: the lead's next mark names ANOTHER waiter that could take our slot now (not set aside, not frozen, no other slot free)
  local mk
  mk=$(markname) && [ "$mk" != "$ME" ] || return 1
  ME="" scan   # with no place of our own in line, only the mark counts
  [ "$AHEAD" -gt 0 ] && [ "$(nfree)" = 0 ]
}

# THE CALLER (Flow ed636f91). sshd does not signal a command without a terminal when its client goes away: the waiter stayed in
# this host's queue and ran a stale head later (twice by 2026-12-25). So a run that an ssh caller holds ends with it, queued or
# running. Held: started by --host on another host (HEAVY_RUN_CALLER=ssh; the caller is our parent, sshd's process for that
# connection), or --attached typed over ssh (the nearest sshd above us; not under nohup, which asks to outlive it). A tmux
# pane, a unit on this host (--detach) and a run without --attached are held by nobody. Gone is one of two things:
#   * that process has ended: the client was stopped or killed, or the network said so;
#   * for --host, whose ssh sends a sign of life every 30 s: the connection has brought neither data nor an acknowledgement for
#     HEAVY_RUN_CALLER_SILENT s (900; 0 turns this off): the caller's host sleeps or has no power, which sshd does not notice.
#     A connection that `ss` cannot show ends nothing.
# --detach LOG --host X: the unit is on the CALLER'S host and holds the far run by ssh. Stopping the unit ends the far run; silence
# does not (the unit sends the limit 0, unless one is set). A connection that breaks still ends it. HEAVY_RUN_CALLER=none, set for
# the call, has the run held by nobody (--host, --detach --host, --attached over ssh); its output still goes through that ssh. What
# needs nothing of the caller's host is a unit on the far one: ssh X heavy-run.sh --detach LOG -- CMD.
# One background shell looks every HEAVY_RUN_CALLER_POLL s (5) and sends this run ONE TERM, so the traps below do the rest.
# A waiter is written to the job record as exit=143, its CMD not run. The shell ends by itself within a look of this run.
CPID=""; CBEAT=0
if [ "$CALLER" = ssh ]; then CPID=$PPID; CBEAT=${HEAVY_RUN_CALLER_SILENT:-900}; [[ "$CBEAT" =~ ^[0-9]{1,6}$ ]] || CBEAT=900; CBEAT=$((10#$CBEAT)); unset HEAVY_RUN_CALLER_SILENT
elif [ "$CALLER" != none ] && [ "$ATTACHED" = 1 ] && [ -n "${SSH_CONNECTION:-}" ] \
  && ! { [[ "$(sed -n 's/^SigIgn:[[:space:]]*//p' "/proc/$$/status")" =~ ([0-9a-f])$ ]] && [ $((16#${BASH_REMATCH[1]} & 1)) = 1 ]; }; then
  p=$PPID
  for ((k = 0; k < 40 && p > 1; k++)); do
    case $(cat "/proc/$p/comm" 2>/dev/null) in sshd*) CPID=$p; break ;; esac
    p=$(sed -n 's/^PPid:[[:space:]]*//p' "/proc/$p/status" 2>/dev/null); [[ "$p" =~ ^[0-9]+$ ]] || break
  done
fi
caller_silent() {   # 0: the caller's connection has been silent for the limit
  local cip cport sip sport out r a
  [ "$CBEAT" != 0 ] && read -r cip cport sip sport <<< "${SSH_CONNECTION:-}" && [ -n "$sport" ] || return 1
  out=$(timeout -k 2 10 ss -tniH state established "sport = :$sport and dst = $cip and dport = :$cport" 2>/dev/null) || return 1
  [[ "$out" =~ lastrcv:([0-9]{1,15}) ]] || return 1; r=${BASH_REMATCH[1]}   # ms; ss leaves out a 0
  [[ "$out" =~ lastack:([0-9]{1,15}) ]] || return 1; a=${BASH_REMATCH[1]}
  [ "$r" -ge $((CBEAT * 1000)) ] && [ "$a" -ge $((CBEAT * 1000)) ]
}
if [ -n "$CPID" ]; then
  CPOLL=${HEAVY_RUN_CALLER_POLL:-5}; [[ "$CPOLL" =~ ^[1-9][0-9]?$ ]] || CPOLL=5
  cst=$(pstart "$CPID") && case $(cat "/proc/$CPID/comm" 2>/dev/null) in systemd|init) false ;; esac \
    || { echo "heavy-run: the ssh caller is already gone; CMD not run" >&2; jobrec 143 0 0 "$@"; exit 143; }   # (we were adopted)
  mst=$(pstart $$)
  ( exec < /dev/null > /dev/null 2>&1   # it holds no lock and no end of the caller's pipes: every descriptor above 2 is closed
    for fd in "/proc/$BASHPID/fd/"*; do fd=${fd##*/}; [[ "$fd" =~ ^[0-9]+$ ]] && [ "$fd" -gt 2 ] && [ "$fd" != 255 ] && exec {fd}>&-; done
    while alive $$ "$mst"; do
      if ! alive "$CPID" "$cst" || caller_silent; then
        [ ! -e "$QDIR/$ME" ] || jobrec 143 $((SECONDS - t_in)) 0 "$@"
        kill -TERM $$; exit 0
      fi
      sleep "$CPOLL"
    done ) &
fi

have=0   # set ONLY by a flock that succeeded: any other way out of the loop below (an error included) never runs CMD
# The deadline in microseconds (xreview r3 of 571, finding 1): integer SECONDS rounds, so a check "before the deadline"
# could pass most of a second after it. EPOCHREALTIME (bash 5; its decimal mark follows the locale, so only its digits
# are kept; 16 or 17 digits, as the arrival); without it, date +%s%N; a date with no %N, date +%s (whole seconds: the
# wait can run up to a second long). With no clock at all now_us fails, left_us says 0 (the deadline has passed), and
# the run leaves with 75, CMD not run (a date with no %N used to end that way too, through an arithmetic error).
now_us() { local t=${EPOCHREALTIME:-}; t=${t//[!0-9]/}
  if [ ${#t} -lt 16 ] || [ ${#t} -gt 17 ]; then
    t=$(date +%s%N 2>/dev/null)
    if [[ "$t" =~ ^[0-9]{10,19}$ ]]; then t=$((10#$t / 1000))
    else t=$(date +%s 2>/dev/null); [[ "$t" =~ ^[0-9]{1,11}$ ]] || return 1; t="${t}000000"; fi
  fi
  printf '%s' "$((10#$t))"; }
left_us() { local n; n=$(now_us) || { printf 0; return 0; }; printf '%s' "$(( dl_us - n ))"; }   # microseconds to the deadline (0 or less: past it; no clock: 0)
before_dl() { [ "$(left_us)" -gt 0 ]; }
nap() {   # sleep until the next look: QPOLL seconds at most; it REQUESTS at most the time left (fractional), so it can
  # return a little after the deadline (scheduling); the deadline is a wall clock (EPOCHREALTIME), not a monotonic one
  local l; l=$(left_us); [ "$l" -gt 0 ] || return 0
  [ "$l" -gt $((QPOLL * 1000000)) ] && l=$((QPOLL * 1000000))
  sleep "$((l / 1000000)).$(printf '%06d' $((l % 1000000)))"
}
qwait() {   # a queued look's wait: BLOCK on a slot lock, at most QPOLL seconds plus a jitter of up to half of it (the header: THE WAIT COSTS NO CPU)
  local l us end_us rem slice k fd t0 rc j=0 dead=0
  l=$(left_us); [ "$l" -gt 0 ] || return 0
  us=$(( QPOLL * 1000000 + ( (RANDOM * 32768 + RANDOM) % (QPOLL * 500000 + 1) ) ))
  [ "$us" -gt "$l" ] && us=$l
  end_us=$(( $(now_us) + us ))
  while :; do
    rem=$(( end_us - $(now_us) )); [ "$rem" -gt 0 ] || return 0
    slice=$rem; [ "$SLOTS" -gt 1 ] && [ "$slice" -gt 5000000 ] && slice=5000000   # several slots: rotate, 5 s on each, so a slot we did not watch is noticed
    k=$(( ($1 + j) % SLOTS + 1 )); j=$((j + 1))                                  # the first slot follows our place in line
    if ! exec {fd}<>"$(slotlock "$k")"; then   # (Oracle r1 of 761, F3) a lock we cannot open is skipped, the others are still watched; all dead: nap
      dead=$((dead + 1)); [ "$dead" -ge "$SLOTS" ] && { nap; return 0; }
      continue
    fi
    dead=0   # only CONSECUTIVE unopenable slots mean "all dead": a rotation that meets the dead one again after a good slice is not
    t0=$SECONDS
    flock -s -w "$((slice / 1000000)).$(printf '%06d' $((slice % 1000000)))" "$fd"; rc=$?
    if [ "$rc" = 0 ]; then
      flock -u "$fd"; exec {fd}>&-
      [ "$((SECONDS - t0))" -ge 1 ] || sleep 1   # the lock was free at once: not a wake (the oldest ticket has not taken it yet): do not spin
      return 0
    fi
    exec {fd}>&-
    [ "$rc" = 1 ] || { nap; return 0; }          # (F2) only 1 is "the slice ran out"; any other code is an error (flock -s on a lock it cannot share): nap, never spin
    [ "$SLOTS" -gt 1 ] || return 0               # one slot: the whole interval was one blocking wait
  done
}
dl_us=$(( $(now_us) + WAIT * 1000000 )); said=0; memsaid=0; marked=0; looked=0; first=1; capsaid=0
# THE LANE LOCK (incident 2026-12-26 20:0x: the lane cap did not hold). The cap check below counts this lane's holder files, the
# slot is taken after it, and a holder file used to be written only after that, with nothing lane-wide between: every waiter of
# one lane that looked in that gap counted the same units and took a slot. Now a waiter that has taken a slot takes this lane's
# lock (one path per lane for every class, beside the heavy lock), counts the lane's running units again (its own holder file is
# not written yet, so it is not among them) and, still under the cap of that look, writes its holder file before it lets the lane
# lock go; at the cap it lets the slot go and waits again. The next waiter of the lane counts it. Cap 0: no lock, no recount.
LANELOCK="$(dirname -- "${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}")/heavy-lane.$(clean "$WHO" 64 | LC_ALL=C tr -c 'A-Za-z0-9_-' '_').lock"
if [ "$LANECAP" != 0 ]; then
  if [ -L "$LANELOCK" ] || { [ -e "$LANELOCK" ] && [ ! -f "$LANELOCK" ]; }; then echo "heavy-run: $LANELOCK is not a regular file; refusing to lock through it" >&2; exit 22; fi
  mkdir -p -- "$(dirname -- "$LANELOCK")" || exit 22
fi
lane_claim() {   # holding slot $SLOT on fd 9: 0 = ours (our holder file is written, under the lane lock), 1 = the lane is at its cap now
  [ "$LANECAP" != 0 ] || return 0
  local lr2 lf
  exec {lf}>>"$LANELOCK" || return 1   # a free descriptor (as nfree and take do): a caller's fd 8 stays its own
  flock -w 30 "$lf" || { exec {lf}>&-; return 1; }
  lr2=$(lane_running)
  if [ "$lr2" -ge "${capnow:-$LANECAP}" ]; then flock -u "$lf"; exec {lf}>&-; return 1; fi
  HOLDER="$(slotlock "$SLOT").holder"; tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
  printf '%s\n' "who=$(clean "$WHO" 64) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) class=$CLASS${SHW} $tok slot=$SLOT/$SLOTS cwd=$(clean "$PWD" 160) cmd=$(clean "$*" 200)" > "$HOLDER.$$" \
    && mv -f -- "$HOLDER.$$" "$HOLDER" || { flock -u "$lf"; exec {lf}>&-; return 1; }
  trap 'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT
  flock -u "$lf"; exec {lf}>&-
  return 0
}
underfloor() { [ "$CLASS" != heavy ] && [ "$FLOOR" != 0 ] && [ "$(memavail)" -lt "$FLOOR" ]; }
while :; do   # once more only when the admission wait below gives the slot to the lead's next mark
while :; do
 while :; do
  if underfloor; then   # under our floor: wait in line without a slot, marked, so later jobs are not held (0a8ffd0)
    [ "$marked" = mem ] || { mark mem; marked=mem; }
    [ "$memsaid" = 1 ] || { scan; echo "heavy-run: waiting for memory: MemAvailable $(memavail) MB, under the $CLASS-job floor of ${FLOOR} MB; later jobs whose floor holds go first$MEMW" >&2; memsaid=1; }
    before_dl || { echo "heavy-run: MemAvailable stayed under ${FLOOR} MB for ${WAIT}s (now $(memavail) MB); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
    looked=1; nap; continue
  fi
  capnow=$LANECAP; capwhy="cap $LANECAP, HEAVY_RUN_LANE_CAP"; lr=$(lane_running)
  # 2026-12-26 17:40 rule: one slot per lane while another lane waits. A lane with a unit running steps down to cap 1 while some
  # other lane has a ticket waiting for a slot here with FEWER units running than this lane (strictly fewer: two lanes at one
  # unit each never both step aside and leave a slot idle). Scanned only when it could change the answer (cap 2+, 1 <= running < cap).
  if [ "$LANECAP" -gt 1 ] && [ "$lr" -ge 1 ] && [ "$lr" -lt "$LANECAP" ] && [ "$(lane_behind "$lr")" -gt 0 ]; then
    capnow=1; capwhy="cap 1 while another lane waits with fewer units running; $LANECAP when none does, HEAVY_RUN_LANE_CAP"
  fi
  if [ "$LANECAP" != 0 ] && [ "$lr" -ge "$capnow" ]; then   # the lane is at its running cap: wait without a slot, marked, so other lanes go first
    [ "$marked" = lane ] || { mark lane; marked=lane; }
    [ "$capsaid" = "$capnow" ] || { echo "heavy-run: lane cap: $(clean "$WHO" 64) has $lr units running on this host ($capwhy); waiting for one to end, holding no slot" >&2; capsaid=$capnow; }
    before_dl || { echo "heavy-run: lane cap: $(clean "$WHO" 64) stayed at its cap of $capnow running units for ${WAIT}s ($capwhy); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
    looked=1; nap; continue
  fi
  [ "$marked" = 0 ] || { mark 0; marked=0; }
  # (xreview r2 of 571, finding 2) only the FIRST look may try for the lock at or past the deadline (--wait 0's one
  # non-blocking try); after any sleep, memory wait or release, the deadline is read first, so a lock or memory that
  # comes back at the deadline never runs CMD after it. first says whether THIS look is that first one: the check
  # after the loop (r3, finding 1) exempts only it.
  if [ "$looked" = 1 ]; then first=0; before_dl || break; fi
  looked=1; nb=0
  qok=0; flock -w 10 "$QFD" && qok=1   # the queue lock: this look's scan and take are one step (see THE QUEUE LOCK)
  scan; n=$AHEAD; [ -n "$q_in" ] || { q_in=$n; h_in=$(holder_who); }   # one python3 per look, whatever the ticket count
  if [ "$qok" = 0 ]; then :   # no queue lock in 10 s: this look takes nothing
  elif [ "$SLOTS" -gt 1 ]; then   # one of N slots, still in arrival order
    if [ "$n" -lt "$SLOTS" ] && take "$n"; then rm -f -- "$QDIR/$ME"; flock -u "$QFD"; have=1; break; fi
    flock -u "$QFD"
  elif [ "$n" = 0 ]; then   # first in line: only now may we try the lock
    step=$(( $(left_us) / 1000000 )); [ $step -gt "$POLL" ] && step=$POLL
    if [ "$said" = 0 ] || [ $step -le 0 ]; then
      flock -n 9 && { rm -f -- "$QDIR/$ME"; flock -u "$QFD"; have=1; break; }; nb=$said; flock -u "$QFD"
    else   # the blocking wait holds no queue lock: first in line, no younger run tries the one slot
      flock -u "$QFD"; flock -w "$step" 9 && { rm -f -- "$QDIR/$ME"; have=1; break; }; fi
  else flock -u "$QFD"
  fi
  if [ "$said" = 0 ]; then
    last=$(says "$n")
    if [ "$WAIT" -eq 0 ]; then echo "heavy-run: busy: $last; not waiting (--wait 0)" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; fi
    if [ "$SLOTS" = 1 ]; then echo "heavy-run: waiting up to ${WAIT}s (one $CLASS job per host): $last" >&2
    else echo "heavy-run: waiting up to ${WAIT}s ($SLOTS $CLASS jobs at once on this host): $last" >&2; fi; said=1
  else
    now=$(says "$n"); [ "$now" != "$last" ] && { echo "heavy-run: still waiting: $now" >&2; last=$now; }
  fi
  before_dl || break
  # (xreview r4 of 571, finding 1) a non-blocking try after the first look (under a second left: the step truncates to
  # 0) sleeps like a queued look, at most to the deadline; it used to try again at once, a busy poll to the deadline
  if [ "$n" != 0 ] || [ "$SLOTS" -gt 1 ] || [ "$nb" = 1 ]; then qwait "$n"; fi
 done
 [ "$have" = 1 ] || break
 if underfloor; then why=mem   # memory fell between the look and the lock: let it go at once, wait again
 elif mk=$(markname) && [ "$mk" != "$ME" ] && { scan; [ "$(nfree)" -lt "$AHEAD" ]; }; then why=next   # the lead's next mark came while we took the slot: it goes first
   # (only a LIVE mark on ANOTHER ticket: ours is gone from the queue once we hold the slot, so "no live mark" here is never
   # a reason to count the waiters ahead and give the slot back; gpu1 12-28, 23 and 23p)
   echo "heavy-run: the lead's next mark came while this job took the slot: the slot is let go to it$(nextsays)" >&2
 elif lane_claim "$@"; then break   # the lane lock: still under the cap, and our holder file is written (see THE LANE LOCK)
 else why=lane; fi
 # our ticket back first, in its old place and marked (Oracle r1 of 761, F1: this run naps up to QPOLL now, and a plain
 # ticket would hold the queue behind a FREE lock); then the slot goes. Both under the queue lock, as the take was.
 flock -w 10 "$QFD"; mark "$why"; marked=$why; flock -u 9; flock -u "$QFD"; have=0
 if [ "$why" = next ]; then
   before_dl || { echo "heavy-run: the slot went to the lead's next mark; not acquired in ${WAIT}s; CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
 elif [ "$why" = lane ]; then
   [ "$capsaid" = "$capnow" ] || { echo "heavy-run: lane cap: $(clean "$WHO" 64) reached its cap of $capnow running units on this host while this job took a slot ($capwhy); the slot is let go, waiting for one to end" >&2; capsaid=$capnow; }
   before_dl || { echo "heavy-run: lane cap: $(clean "$WHO" 64) was at its cap of $capnow running units each time it took a slot, for ${WAIT}s; CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
 else
   before_dl || { echo "heavy-run: MemAvailable fell under ${FLOOR} MB each time the lock was taken for ${WAIT}s; CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
 fi
 nap   # the retry waits its turn like any other look
done
# (xreview r3 of 571, finding 1) the deadline read AFTER the acquisition: a retry's queue scan (one python3 per live
# ticket) or a flock -w that returns at the boundary can win the lock past the deadline, and the memory check after the
# lock adds its own time. Only the very first look may run CMD past it (--wait 0's one try); any later acquisition at
# or after the deadline lets the lock go and runs nothing.
if [ "$have" = 1 ] && [ "$first" = 0 ] && ! before_dl; then
  flock -u 9; have=0
  echo "heavy-run: the lock came only at or after the ${WAIT}s deadline (a late retry): released, CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75
fi
rm -f -- "$QDIR/$ME"   # holding, or giving up: either way we are out of the line
if [ -e "$LOCK.next" ] && [ ! -L "$LOCK.next.lock" ]; then   # and so is the lead's mark on us: under the mark lock, and only
  # while it still names us (Oracle R3 of #823: a --next landing between the read and the rm used to lose its new mark).
  # A lock not had in 30 s leaves the mark: it is inert, its ticket is gone.
  if exec {nl}>>"$LOCK.next.lock"; then
    if flock -w 30 "$nl"; then ml=$(tickethead "$LOCK.next" 2>/dev/null) && [ "${ml%% *}" = "ticket=$ME" ] && rm -f -- "$LOCK.next"; fi
    exec {nl}>&-
  fi 2>/dev/null
fi
exec {QFD}>&-          # the queue lock's fd: never the job's
[ "$have" = 1 ] || { scan; echo "heavy-run: not acquired in ${WAIT}s; held by: $(says "$AHEAD"); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }

# ours: say so in the holder file (written whole, then renamed), and take it away only while it is still ours
HOLDER="$(slotlock "$SLOT").holder"
# The ADMISSION CAP (see the header): with the slot held, under the host-wide admission lock (fd $AFD), read the meter;
# over the cap, let the lock go, say the reading, sleep APOLL (or what is left of --wait) and read again.
# AFD is a descriptor bash picks (as nfree, take and lane_claim do): a caller's fd 8 stays its own. With the cap off it is
# only /dev/null, so the launch line below closes a descriptor that is always open.
exec {AFD}</dev/null
if [ "$ADMIT" = 1 ]; then
  tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
  printf 'who=%s host=%s class=%s %s slot=%s/%s admitting cwd=%s cmd=%s\n' "$(clean "$WHO" 64)" "$(clean "$(hostname -s 2>/dev/null || hostname)" 64)" "$CLASS" "$tok submitted=$SUBMITTED" "$SLOT" "$SLOTS" "$(clean "$PWD" 160)" "$(clean "$*" 200)" > "$HOLDER.$$" && mv -f -- "$HOLDER.$$" "$HOLDER"
  trap '! grep -qF -- "$tok" "$HOLDER" 2>/dev/null || rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT   # (the final trap, below, the same)
  ALOCK=${HEAVY_RUN_ADMIT_LOCK:-$HOME/.cache/heavy-admit.lock}; AREC="$ALOCK.start"
  METER=${HEAVY_RUN_METER:-$(dirname -- "$(readlink -f -- "$0")")/heavy-run-meter.sh}
  for f in "$ALOCK" "$AREC"; do
    if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then
      echo "heavy-run: $(clean "$f" 160) is not a regular file; refusing to use it; CMD not run" >&2; jobrec 22 $((SECONDS - t_in)) 0 "$@"; exit 22; fi
  done
  mkdir -p -- "$(dirname -- "$ALOCK")" 2>/dev/null
  exec {AFD}>&-
  exec {AFD}>>"$ALOCK" || { echo "heavy-run: cannot open $(clean "$ALOCK" 160); CMD not run" >&2; jobrec 22 $((SECONDS - t_in)) 0 "$@"; exit 22; }
  us_s() { printf '%s.%06d' "$(($1 / 1000000))" "$(($1 % 1000000))"; }   # microseconds as fractional seconds
  # the settle record (see THE SETTLE RECORD in the header): written whole, then renamed; read only as a regular file
  recwrite() { printf '%s\n' "$(now_us)" > "$AREC.$$" && mv -f -- "$AREC.$$" "$AREC"; }
  recread() { REC=""; [ -f "$AREC" ] && [ ! -L "$AREC" ] && { IFS= read -r -n 24 REC < "$AREC"; } 2>/dev/null; [[ "$REC" =~ ^[0-9]{1,20}$ ]] || REC=""; }
  admit() {   # 0: under the cap, fd $AFD holding the admission lock, the record written; 1: not within --wait (said); 2: the slot goes to the lead's next mark
    local rd rc p l np lim over reading s mt reads=0 settled=""
    while :; do
      if ! flock -n "$AFD"; then   # another start's reading or settle: wait for it, never past the deadline
        s=$(left_us)
        if [ "$s" -le 0 ] || ! flock -w "$(us_s "$s")" "$AFD" 9>&- || ! before_dl; then
          flock -u "$AFD" 2>/dev/null
          echo "heavy-run: admission: the admission lock ($(clean "$ALOCK" 160)) was held by other starts to the ${WAIT}s deadline; CMD not run" >&2; return 1
        fi
      fi
      if [ "$ASETTLE" != 0 ]; then   # the last start's window first: no reading inside it
        recread
        if [ -n "$REC" ] && [ "$REC" != "$settled" ]; then
          s=$(( 10#$REC + ASETTLE * 1000000 - $(now_us) ))
          [ "$s" -le $((ASETTLE * 1000000)) ] || s=$((ASETTLE * 1000000))   # from the future (the clock went back): one settle at most
          if [ "$s" -gt 0 ]; then
            flock -u "$AFD"
            [ "$WAIT" -gt 0 ] || { echo "heavy-run: admission: the last start on this host was under ${ASETTLE}s ago (HEAVY_RUN_ADMIT_SETTLE); not waiting (--wait 0); CMD not run" >&2; return 1; }
            l=$(left_us); [ "$l" -gt 0 ] || { echo "heavy-run: admission: still settling at the ${WAIT}s deadline; CMD not run" >&2; return 1; }
            [ "$s" -le "$l" ] || s=$l
            echo "heavy-run: admission: the last start on this host was under ${ASETTLE}s ago; waiting $(us_s "$s" | sed 's/\.\?0*$//')s for it to show in the meter (HEAVY_RUN_ADMIT_SETTLE)" >&2
            sleep "$(us_s "$s")" 9>&- {AFD}>&-
            settled=$REC
            before_dl || { echo "heavy-run: admission: still settling at the ${WAIT}s deadline; CMD not run" >&2; return 1; }
            continue
          fi
        fi
      fi
      # the meter's time is bounded by what is left (item 2); --wait 0's one first reading keeps its 20 s
      mt=20
      if [ "$WAIT" -gt 0 ] || [ "$reads" -gt 0 ]; then
        s=$(left_us)
        [ "$s" -gt 0 ] || { flock -u "$AFD"; echo "heavy-run: admission: no time left for a reading at the ${WAIT}s deadline; CMD not run" >&2; return 1; }
        [ "$s" -ge 20000000 ] || mt=$(us_s "$s")
      fi
      rd=$(timeout -k 2 "$mt" bash "$METER" 2>&1); rc=$?; reads=$((reads + 1))
      over=0
      if [ "$rc" = 0 ] && [[ "$rd" =~ ^payload=([0-9]{1,4})\ load=([0-9]{1,6}(\.[0-9]{1,3})?)\ nproc=([1-9][0-9]{0,4})$ ]]; then
        p=$((10#${BASH_REMATCH[1]})); l=${BASH_REMATCH[2]}; np=${BASH_REMATCH[4]}
        lim=$AMAXLOAD; [ -n "$lim" ] || lim=$(awk -v n="$np" 'BEGIN { printf "%.1f", 1.5 * n }')
        reading="load $l (limit $lim${AMAXLOAD:+, HEAVY_RUN_MAX_LOAD}${AMAXLOAD:- = 1.5 x $np cpus}), $p working heavy-run units (limit $AMAXPAY)"
        if awk -v l="$l" -v m="$lim" 'BEGIN { exit !(m > 0 && l >= m) }'; then over=1; fi
        if [ "$AMAXPAY" != 0 ] && [ "$p" -ge "$AMAXPAY" ]; then over=1; fi
      else
        over=1; reading="the meter cannot read (rc $rc: $(clean "$(head -n 1 <<< "$rd")" 160)), counted as over"
      fi
      if [ "$over" = 0 ]; then   # under the cap: in time (or --wait 0's first reading), the record written, fd $AFD kept
        if ! { [ "$WAIT" = 0 ] && [ "$reads" = 1 ]; } && ! before_dl; then
          flock -u "$AFD"; echo "heavy-run: admission: the reading ($reading) came at or after the ${WAIT}s deadline; CMD not run" >&2; return 1
        fi
        [ "$ASETTLE" = 0 ] || recwrite || { flock -u "$AFD"; echo "heavy-run: admission: cannot write the settle record $(clean "$AREC" 160); CMD not run" >&2; return 1; }
        return 0
      fi
      flock -u "$AFD"
      [ "$WAIT" -gt 0 ] || { echo "heavy-run: admission: ${MYID:-this host} over the cap: $reading; not waiting (--wait 0); CMD not run" >&2; return 1; }
      before_dl || { echo "heavy-run: admission: ${MYID:-this host} still over the cap at the ${WAIT}s deadline: $reading; CMD not run" >&2; return 1; }
      ! mark_waits || return 2
      s=$(left_us); [ "$s" -le $((APOLL * 1000000)) ] || s=$((APOLL * 1000000))
      echo "heavy-run: admission: ${MYID:-this host} over the cap: $reading; reading again in $(us_s "$s" | sed 's/\.\?0*$//')s (HEAVY_RUN_MAX_LOAD, HEAVY_RUN_MAX_PAYLOAD)" >&2
      sleep "$(us_s "$s")" 9>&- {AFD}>&-
      before_dl || { echo "heavy-run: admission: ${MYID:-this host} over the cap to the ${WAIT}s deadline: $reading; CMD not run" >&2; return 1; }
    done
  }
  admit; ar=$?
  if [ "$ar" = 2 ]; then   # our ticket back in its old place, set aside for the mark, then the slot goes: both under the queue lock
    exec {AFD}>&-
    echo "heavy-run: the lead's next mark is waiting and this job has not started (over the admission cap): the slot is let go to it$(nextsays)" >&2
    exec {QFD}>>"$QLK" || { echo "heavy-run: cannot open $QLK; CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
    flock -w 10 "$QFD"; mark next; marked=next; rm -f -- "$HOLDER"; flock -u 9; flock -u "$QFD"; have=0
    nap; continue
  fi
  [ "$ar" = 0 ] || { exec {AFD}>&-; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }
fi
break
done
t_run=$SECONDS; w_in=$((t_run - t_in))
HOLDMAX=0
if [ "$CLASS" = heavy ]; then
  HOLDDEF=3600; ! fullrun "$@" || HOLDDEF=7200
  HOLDMAX=${HEAVY_RUN_MAX_HOLD:-$HOLDDEF}; [[ "$HOLDMAX" =~ ^[0-9]{1,6}$ ]] || HOLDMAX=$HOLDDEF; HOLDMAX=$((10#$HOLDMAX))
fi
capw=""; [ "$HOLDMAX" = 0 ] || capw=" until=$(date -d "+$HOLDMAX seconds" +%H:%M)"
SWARN=0; SCAP=0   # the 15-min rule for the small slot (see the header): the mark, and the cap
if [ "$CLASS" = small ]; then SCAP=${HEAVY_RUN_SMALL_CAP:-900}; { [[ "$SCAP" =~ ^[1-9][0-9]{0,2}$ ]] && [ "$SCAP" -le 900 ]; } || SCAP=900; SWARN=${HEAVY_RUN_SMALL_WARN:-900}; [[ "$SWARN" =~ ^[0-9]{1,6}$ ]] || SWARN=900; SWARN=$((10#$SWARN)); fi
if [ "$SWARN" != 0 ] && ! { [ "${BASH_VERSINFO[0]}" -gt 5 ] || { [ "${BASH_VERSINFO[0]}" = 5 ] && [ "${BASH_VERSINFO[1]}" -ge 1 ]; }; }; then
  echo "heavy-run: bash $(clean "$BASH_VERSION" 32) has no wait -n -p (5.1+): no 15-min warn for this job" >&2; SWARN=0
fi
[ "$SWARN" = 0 ] || capw=" long-after=$(date -d "+$SWARN seconds" +%H:%M)"
tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
line="who=$(clean "$WHO" 64) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) class=$CLASS${SHW} $tok submitted=$SUBMITTED slot=$SLOT/$SLOTS$capw cwd=$(clean "$PWD" 160) cmd=$(clean "$*" 200)"
printf '%s\n' "$line" > "$HOLDER.$$" && mv -f -- "$HOLDER.$$" "$HOLDER"
trap 'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT
# The job starts with SIGHUP and SIGINT at their default (friction 36a929a, Sen 16:3x 2026-12-17): a gate launched
# detached (nohup … &, or setsid … & from a script) hands this wrapper both ignored, bash cannot reset an ignore it
# inherits (trap - does nothing there), and a suite that tests its own signal handling then fails for the launch, not
# the code (#488, #490). env --default-signal resets them in the job (GNU coreutils 9.0+, uutils); an env without it
# is said, and the job runs with what it inherited. SIGPIPE too (friction 2026-12-27 06:03): a systemd user unit starts with it
# ignored (every --detach job), and so does a Claude Code session's shell, so a suite that tests SIGPIPE was red only here.
# "--" keeps a dash-led CMD the job's, never env's option.
# Either way fd 9 is closed for the job: a process the job leaves behind must not hold the host.
# A small job runs at idle I/O priority and nice 15 (see the header); "--" keeps a dash-led CMD the job's here too.
if [ "$ONLANEHOST" = 1 ]; then   # the PARALLEL CAP (see the header): said to the job in the names its mutant runners read
  export HEAVY_RUN_PARALLEL="$PARCAP"
  for v in JOBS MUTANT_JOBS PERTURB_JOBS; do
    [[ "${!v-}" =~ ^[1-9]$ ]] && [ "${!v}" -le "$PARCAP" ] || export "$v=$PARCAP"
  done
fi
CMD_IN=("$@")   # the job as given, for the record (before a small job's ionice and nice)
[ "$CLASS" = heavy ] || set -- ionice -c3 nice -n 15 -- "$@"
# The job runs through lane-tmp-run.sh beside this script (2026-12-20): a private TMPDIR and PYTHONDONTWRITEBYTECODE=1
# (no PYTHONPYCACHEPREFIX since Flow 2467f0f1: a per-run prefix let a kept work dir run a previous mutant's bytecode),
# ~/.cache/hr/<id> (short: headroom for a unix socket under it), removed on every way out, never a tmpfs (78, CMD not run). On a --host
# run this is the far host's own copy of both scripts, so the job is wrapped there. A --small job is wrapped too, outside
# its ionice and nice, so CMD stays the job they run. A tree without it runs CMD as before.
JOB=("$@"); LTR="$(dirname -- "$(readlink -f -- "$0")")/lane-tmp-run.sh"
if [ -f "$LTR" ]; then JOB=(bash "$LTR" "$@")
else echo "heavy-run: no $LTR; the job runs with the TMPDIR it inherited" >&2; fi
# The hold cap: timeout runs the job in its own process group and ends all of it at the cap (see the header).
[ "$HOLDMAX" = 0 ] || JOB=(timeout -k 30 "$HOLDMAX" "${JOB[@]}")
[ "$SCAP" = 0 ] || JOB=(timeout -k 30 "$SCAP" "${JOB[@]}")   # a small job's cap (HOLDMAX is 0 for it)
# A long job has no cap, so no process group of its own, and a TERM would reach only its first process: one that a caller holds
# gets a group from a limit it never meets (0 would do, but uutils' timeout then never sends the KILL). 10 s to the KILL:
# lane-tmp-run.sh gives its job 5.
[ -z "$CPID" ] || [ "$HOLDMAX$SCAP" != 00 ] || JOB=(timeout -k 10 999999 "${JOB[@]}")
# The admission lock (fd $AFD) stays held from the reading to the launch; the job never gets it. Right after the launch the
# settle record is written again, so the window runs from the job's own first process, however slow the launch was
# (see THE SETTLE RECORD in the header), and only then does the lock leave this wrapper.
# THE JOB'S LEFTOVERS (see the header): the job's token, inherited by every process it starts
ts=${EPOCHREALTIME:-}; JOBID="j$$x${ts//[!0-9]/}x$RANDOM"; JOBIDS="${HEAVY_RUN_JOB_IDS:+$HEAVY_RUN_JOB_IDS:}$JOBID"   # EPOCHREALTIME may be unset (set -u; 20u)
GRACE=${HEAVY_RUN_KILL_GRACE:-10}; [[ "$GRACE" =~ ^[0-9]{1,3}$ ]] && [ "$((10#$GRACE))" -le 300 ] || GRACE=10; GRACE=$((10#$GRACE))
held_at=$SECONDS
if env --default-signal=HUP,INT,PIPE true 2>/dev/null; then
  HEAVY_RUN_JOB_IDS=$JOBIDS env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&- {AFD}>&- <&0 &
else
  echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2
  HEAVY_RUN_JOB_IDS=$JOBIDS "${JOB[@]}" 9>&- {AFD}>&- <&0 &
fi
jp=$!; stop=0; r=0; spid=""; reaped=0
# Set before anything else runs: a signal during the record write below would otherwise end this wrapper, free the slot and
# leave the job running (Oracle on the merge of #681).
trap 'stop=1; kill -TERM -- "-$jp" 2>/dev/null || kill -TERM "$jp" 2>/dev/null' TERM INT HUP
if [ "$ADMIT" = 1 ]; then
  [ "$ASETTLE" = 0 ] || recwrite || echo "heavy-run: admission: cannot write the settle record $(clean "$AREC" 160) after the launch; the window runs from the admission" >&2
fi
exec {AFD}>&-
# The 15-min mark (xreview r1 of 595): the wrapper owns it. One plain sleep, its pid ours, waited on beside the job; the
# warn is said only here, while the job is still unreaped (so it ran past the mark), never by a process of its own.
# The sleep is ended and reaped on every way out but SIGKILL of this wrapper (then it ends at the mark, holding no lock).
# The signal trap (above) is set before the sleep starts: a signal between the two would otherwise end this wrapper and orphan it.
[ "$SWARN" = 0 ] || { sleep "$SWARN" 9>&- </dev/null & spid=$!; }
while :; do   # a passed-on signal ends a wait early: wait again for the job's own status
  dp=""
  if [ -n "$spid" ]; then wait -n -p dp "$jp" "$spid"; w=$?; else wait "$jp"; w=$?; fi
  if [ -n "$spid" ] && [ "${dp:-}" = "$spid" ]; then   # a signal leaves dp unset (bash), so ${dp:-}
    spid=""
    [ "$SWARN" -ge "$SCAP" ] || echo "heavy-run: past ${SWARN}s on a small slot (HEAVY_RUN_SMALL_WARN; the 15-min rule): a small slot is held past 15 min; run a job this long with --long" >&2
    continue
  fi
  # 127 from a wait AFTER the job was reaped (a signal ended the wait that collected it) is wait's own "no such job":
  # keep the status already had. Before that, 127 is the job's own (command not found), and stays (friction 85ea0b0: a
  # job whose compiler was missing exited 127 and the run said 0).
  [ "$w" = 127 ] && [ "$reaped" = 1 ] || r=$w
  [ "$w" -gt 128 ] || reaped=1
  [ "$stop" = 1 ] || break
  stop=0
done
[ -z "$spid" ] || { kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null; }
leftovers   # every process the job left, ended before the slot is let go (THE JOB'S LEFTOVERS)
if [ "$HOLDMAX" != 0 ] && { [ "$r" = 124 ] || [ "$r" = 137 ]; } && [ $((SECONDS - held_at)) -ge "$HOLDMAX" ]; then
  echo "heavy-run: stopped at the hold cap (${HOLDMAX}s, HEAVY_RUN_MAX_HOLD): one job never holds a gate host longer; split it" >&2
fi
if [ "$SCAP" != 0 ] && { [ "$r" = 124 ] || [ "$r" = 137 ]; } && [ $((SECONDS - held_at)) -ge "$SCAP" ]; then
  echo "heavy-run: stopped at the --small cap (${SCAP}s; the 15-min rule): resubmit without --small (--long on this host, or as a heavy job)" >&2; r=76
fi
[ -z "$CPID" ] || [ "$r" = 0 ] || ! caller_silent || echo "heavy-run: ended: the caller's connection was silent for ${CBEAT}s (HEAVY_RUN_CALLER_SILENT; its host slept?)" >&2
if [ "$r" = 0 ]; then   # --expect-artifact (see the header): a 0 that built nothing is not a pass
  for a in "${ARTS[@]}"; do
    if [ ! -e "$a" ]; then echo "heavy-run: artifact missing: $(clean "$a" 300)" >&2; r=65
    elif [ ! -s "$a" ]; then echo "heavy-run: artifact empty: $(clean "$a" 300)" >&2; r=65; fi
  done
fi
# the class's last finished run, for --queue (dc09d9ff): who, class, exit and end, written whole then renamed
{ printf 'who=%s class=%s exit=%s end=%s\n' "$(clean "$WHO" 64)" "$CLASS" "$r" "$(date +%Y-%m-%dT%H:%M:%S%z)" > "$LOCK.last.$$" \
    && mv -f -- "$LOCK.last.$$" "$LOCK.last"; } 2>/dev/null || rm -f -- "$LOCK.last.$$"
jobrec "$r" "$w_in" $((SECONDS - t_run)) "${CMD_IN[@]}"
exit "$r"
