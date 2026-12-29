# 2026-12-29 · heavy-run.sh: a second --small slot, gated by the load

Flow row 5b5b26a5. On an 8-core gate host 19 `--small` jobs waited behind one running job, at a load of 9 to 13 with 17 GB free.

## What it does

The small class has 2 slots on `serialhub` (`HEAVY_RUN_HOST_SMALL_SLOTS`, default `serialhub=2`; `HEAVY_RUN_SMALL_SLOTS` overrides it),
1 elsewhere. A small job starts beside a running one only while the 1-minute load is under 1.5 x the core count (12 on 8 cores,
rounded down). Otherwise it waits for the running one, as before. There is never a third.

- The rule is on the second job, not on the second lock: with slot 2 held and slot 1 free, a high load still keeps the next job out.
- Arrival order holds. With both slots free at a high load only the oldest waiter starts. The first version let a younger waiter
  take one of the two free slots, and the load then kept the older one out: the suite failed now and then until a row pinned it.
- A job that would run alone never asks for the load here. The admission cap, also 1.5 x the cores, still applies to every job.
- A load that cannot be read counts as high.
- A waiter kept out by the load blocks on the held slot. It does not come back every second for the free one. The head of the line
  reads the load again at most every 5 s, so a falling load is noticed without waiting for the next look (30 to 45 s).
- `--queue` says `1 of 2 slots free (a second small job starts only while ...)` and `"free": false` while the load shuts the free slot;
  `--probe --small` is busy (75) then.

## Suite

`tests/test-heavy-run.sh`, section 18s, 33 checks. The load is a file and the core count a number (`HEAVY_RUN_LOADAVG`,
`HEAVY_RUN_NPROC`, the meter's own seams), so the host that runs it never decides. Red first: 20 of the 33 fail on the unmodified script.
Every other suite that runs `--small` pins `HEAVY_RUN_SMALL_SLOTS=1`.

Mutants: `tests/mutants-heavy-run-small-slots.py` (23), run by `tests/perturb-heavy-run-small-slots.sh`, four at a time, each in a fresh
copy.

## The limit, and how it will be judged

The first version used the core count itself (8). The host's load was 10.8 to 13.4 that morning, so the slot would have stayed shut.
After one day, compare from `~/.local/state/heavy-run/jobs.log` (a line per job: `queue=`, `wait=`, `run=`, `class=`):

- the small queue: the median and the 90th percentile of `queue=` and `wait=` of the small jobs, the day before against the day after;
- the gates: the median `run=` of the heavy gate units, the same suites compared with themselves.

Back to the core count if the gates' median run grows by more than a fifth.

## Known limits

- The 1-minute load lags. Two jobs that start within a minute of each other are both judged on the load before them. Two is the most
  there can be.
- An older copy of the script knows slot 1 only and takes it whatever the load is.
