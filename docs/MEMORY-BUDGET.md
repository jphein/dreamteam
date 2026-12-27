# The memory budget, from measured sizes

`config.json .memory` sets how the spawn gate (`scripts/mem-gate.sh`) admits a sub-agent:
`budget = (available − hostReserveMB − balloonReserveMB − local reserve) / perAgentMB`, with `minAvailableMB`
(and, where set, `minSwapFreeMB`) as hard floors. A host overlay (`config.<host>.json`, untracked) replaces any of
these values for one host. This page records where the numbers come from, so a later change starts from a measurement.

## Measure

```bash
scripts/claude-mem.py            # one line per kind: n, total, mean, p50, max (MiB)
scripts/claude-mem.py --list     # one line per process first: pid, kind, rss, swap, size, age in hours
scripts/claude-mem.py --json
```

A **teammate** is a sub-agent (its argv holds `--agent-id`): the only kind the spawn gate admits. A **session** is a
lead or a lane, started fresh or resumed: no gate admits it. Size is RSS **plus swap** (`/proc/<pid>/status`
`VmRSS + VmSwap`): on a host that swaps, RSS alone hides what a process holds. Take two samples some minutes apart
before you change a number; one sample is a snapshot.

## Measured 2026-12-19, the fleet host (31 GB RAM, 23 GB swap, Claude Code 2.1.345)

Two samples, 10:29 (an independent `/proc` read) and 10:30 (`claude-mem.py`); they agree within 5 %.

| kind | n | total MiB | mean | p50 | max |
|---|---|---|---|---|---|
| session | 9–10 | 10183–10213 | 1021–1131 | 820 | 1614–1636 |
| teammate | 4 | 2044–2191 | 511–547 | 494 | 711–786 |

- **Sessions grow with age.** The five sessions 8.4 days old held 1.1–1.6 GB each; two 5 days old held 0.75–0.82 GB;
  a session started fresh held about 0.1 GB. Rotating a long-lived session (the lead and lane rotation runbooks,
  in review in a separate change) returns most of its size.
- **Teammates** 3–6 days old held 0.3–0.8 GB.
- Claude processes held about 12.3 GB of the host's 31 GB. Swap in use was 13.6 GB; Claude processes held about
  2 GB of it, the host's own services (speech, the memory daemon, local model servers) most of the rest.
- Available memory read 4.9 GB, so the spawn gate admitted nobody: with the overlay's `hostReserveMB` 2048 and the
  default `balloonReserveMB` 4000, headroom was below zero.

## What follows

| key | was | from the measurement | where |
|---|---|---|---|
| `perAgentMB` (default) | 300 (measured 2026-07-01) | **550**, the measured teammate mean | `config.json`, after the open change to the same file's floors pin lands |
| `perAgentMB` (the fleet host) | 750 | **800**, the largest teammate measured (786), rounded up | the host overlay (host data, not in this repo) |
| a lane's size | not planned for | **1.1 GB** mean, **1.7 GB** at 8 days | no admission yet: a lane is started by `scripts/lane-launch.sh`, which checks no memory |

`perAgentMB` is a throttle on how fast admissions approach the floor; the floors and the balloon reserve stay the
real guards. Raising it to the measured size means the gate stops counting each new sub-agent as half of what one
holds.

**Not yet measured or done:** a lane admission check (a lane holds two to three teammates' worth and nothing
counts it before it starts); how fast a session grows per day of age (two age groups only); teammate size on a host
that does not swap.
