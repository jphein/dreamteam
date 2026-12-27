# 2026-12-26 · heavy-run.sh: a waiting client costs no CPU

Order: Sen 12-26 16:2x, friction row 5f7e122 (lane lucid-voice, ahead of the queue). nyx measured at 16:20 (realmwatch scratch
`gate-hosts-load-1620.md`): 32 waiting heavy-run pollers on gpu0 and 23 on gpu1 each forked 20-27 times a second; the queue alone took
about 3.5 cores on gpu0 (45% of its load) and 4 on gpu1, slowing every gate it queued. Tooling class, guard class by Sen's word: sibling
Oracle rounds, mutants at the head, then Sen's stamp.

## Cause

Every queued waiter woke every `HEAVY_RUN_QPOLL` (default 2 s) and rescanned the queue: `ahead` starts one python3 per live ticket
(`tickethead`), `says` calls `memwaiters` (another python3 per live ticket) and `holder`, `lane_running` forks head and sed per holder
file. That is O(n) forks a look and O(n squared) forks a second for n waiters, the 20-27 a second nyx counted.

## What changed

`scripts/heavy-run.sh`: the queued look's wait (`qwait`) BLOCKS on a slot lock instead of sleeping: a shared flock, let go at once, so the
kernel wakes the waiter when a holder ends and no process runs while it waits; it blocks for at most `HEAVY_RUN_QPOLL` seconds (default now
30) plus a jitter of up to half of that, so a queue does not look in step, then looks once. A release wakes the whole queue; the oldest
ticket alone still takes the lock, in arrival order. With several slots (the heavy class on a gate host has two) it blocks on each in turn,
5 s a slice (one flock, no queue scan), so a slot that frees while it watches another is noticed within 5 s. A lock that is free at once
is not a wake (the oldest ticket has not taken it yet): it sleeps a second before looking again, so it cannot spin. The block is clamped
to the time left of `--wait`. The memory-floor and lane-cap waits have no lock to block on and look every `HEAVY_RUN_QPOLL` too. A probe
(`--probe`, `--host auto`) can read busy for the instant a waiter holds the shared lock; it only picks another host.
Cost, said plainly: with two slots a handoff to the second waiter can take up to one slice (about 13 s for a chain of three jobs in the
test, 4 s before); a one-slot class (small, long) wakes at once.

## Suite: `tests/test-heavy-run-wait-cpu.sh` (12 checks), default poll settings

A python3 shim counts starts; the waiters' CPU is read from /proc (utime, stime, cutime, cstime of the heavy-run bash).
Red first, against the unmodified script: six waiters behind one holder started 176 python3 and burned 476 clock ticks in 10 s; three
waiters behind two slots started 24 in 6 s. After: 0 starts, 0 ticks; 0 starts and 1 tick for the two-slot case.
Controls that are green on the unmodified script and pin the other half of the change (a bare "raise the poll to 30 s" fails them): a
release runs three queued jobs within 12 s, in arrival order (with a 30 s fallback and no blocking each step would take 30 s); the same
with two slots (within 25 s). Two more pin the rest: a free lock with a stalled older ticket does not spin (12 python3 starts in 6 s, a
bare return into the lock would be hundreds), and a `--wait 3` waiter behind a holder gives up with 75 after 3 s.

## Perturbation

`tests/mutants-heavy-run-wait-cpu.py` and `tests/perturb-heavy-run-wait-cpu.sh`: 6 mutants (the look polls again; the default poll back to
2 s; no clamp to the deadline; no spin guard; no 5 s slices; the slot rotation never advances). Result in the PR. Not in the table because
they are equivalent by observation: the jitter (no clock-stable assertion on it) and shared versus exclusive for the momentary lock.

## Not covered

The jitter is not asserted (a queue's looks spreading is a clock property). The other heavy-run suites are the regression gate. A real queue
of 30 waiters on a gate host is not reproduced; the measure is six waiters on serialhub.
