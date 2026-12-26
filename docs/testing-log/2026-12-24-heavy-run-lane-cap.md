# 2026-12-24 · heavy-run.sh: a per-lane running cap on the host

Order: Sen 12-24 12:39, Flow row 61837b19 (lane lucid-voice). One lane ran SIX heavy-run units at once on serialhub (load 72) and the
plan's JP-facing gate waited two hours behind them. Tooling class: gate line on the PR, then Sen's stamp.

## What it does

`scripts/heavy-run.sh`: a lane (the `--who` name) may have at most `HEAVY_RUN_LANE_CAP` units RUNNING on this host (default 2; 0 = no
cap; 1 to 8; anything else is 22), counted across the heavy, small and long classes from the holder files (`who=` this lane, `pid`
still alive: a stale holder file is not a running unit). A submit above the cap waits like a job under the memory floor: no slot, its
ticket marked so other lanes go first, said once (`heavy-run: lane cap: <lane> has N units running on this host (cap C, ...)`), and it
runs, in its own class, when one of the lane's units ends. The wait counts against `--wait` (75, CMD not run, when it runs out). Waiting
units are not running units: submitting more than the cap queues them. Sen's wording was "a submit above it queues as --long": a job
moved to the long class would start at once on the idle long lock and the cap would limit nothing, so it queues behind the cap and
keeps its class; Sen 17:13: the cap is per lane per host across classes, a move to --long is a loophole, not a reading, and a `--long` submit above the cap stays queued too (test case 8).

## Suite: `tests/test-heavy-run-lane-cap.sh` (23 checks; 19 at first)

Private locks under a temp dir (heavy with 4 slots so only the cap can hold a job, small, long); jobs wait on release files. A negative
("did not start") is asserted through the job's own stderr naming the lane cap, never through a sleep: serialhub's load made a clock
window vacuous (the first draft passed on the unmodified script).
Red first: against the unmodified script 12 of the 19 fail. It pins: 2 running + 1 queued and a finish releases the next; another lane
is not held; a small and a heavy unit of one lane count together and a third waits; HEAVY_RUN_LANE_CAP 1 holds the second, 3 lets three
run and holds the fourth, 0 is no cap; x, 9, -1, empty and 1.5 are 22; a wait that runs out is 75 with CMD not run, naming the lane, its
count and the cap; a queued submit holds no slot (two other-lane jobs run beside the lane's two); two stale holder files do not count.
Sen 12-24 17:13: the cap is per lane per host across classes, and a move to --long is no way round it. Cases 8 and 9 (4 checks):
a lane at two units that submits `--long` stays queued (says lane cap, has not started) and starts when one of the two ends; a heavy and a
long unit running count as two, so a third (small) unit waits. They were green on the first run (the check is class-blind); mutant L13
(the long lock dropped from the count) pins the second.

Case 6 first raced (second perturbation run: L8, the waiting ticket not marked, SURVIVED once at load): the other lane submitted before lane1's
third job had written its ticket, so the ticket was never 'ahead'. It now waits for the third job's lane-cap line before the other lane
submits (the ticket exists by then); L8 is red on it and the suite is 23/0 on the real script.

Mutants: `tests/mutants-heavy-run-lane-cap.py` (12), run by `tests/perturb-heavy-run-lane-cap.sh` under heavy-run --small.

## NOT covered

a lane whose units run under another
`--who` spelling (the name is compared as given, cleaned); other hosts (the cap is per host: each host's copy counts its own holder
files); a `--detach` unit waits inside its own unit, which is a unit the caller sees as running to systemd (the cap counts heavy-run
holders, not units).
