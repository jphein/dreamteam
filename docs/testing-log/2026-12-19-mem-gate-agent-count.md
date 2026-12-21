# 2026-12-19 mem-gate: every block message carries a real agent count

**Order:** TOOLING-FRICTION row 2026-11-10 11:0x (`scripts/mem-gate.sh` printed `agents=?` in its block message: the count runs after
the RAM blocks and was never passed to `block`); the lead, 2026-12-19 15:2x. An earlier fix (#133) replaced `?` with "not counted".

**Change:** the three RAM blocks (floor, swap floor, budget) fire before the gate's own count, whose CLI half (`claude agents --json`)
can take 4 s inside the hook's 5 s timeout, and a timed-out hook is no block. So a RAM block now counts processes only (`pgrep -fc
claude/versions`) plus the outstanding reservations, read as decimal, and says it is the process count. A count it cannot read prints
`unreadable`, never a made-up 0. The count-cap block still passes its own full count.

**Round 2 (cross-model review r1 on #540):**
- the count is hard-bounded: `timeout -k 0.5 1` (TERM at 1 s, KILL 0.5 s later), so a `pgrep` that ignores TERM cannot hold the block
  past the hook limit;
- the count is believed only on exit 0, or exit 1 (no match) with a count of 0; a number written before a timeout (124), with an
  error exit (3), with exit 1 and a nonzero count, a missing `pgrep` (127) or a count above 100000 is `unreadable`, and the message
  names the exit status (the raw output is cut to 40 characters and reduced to a safe character set);
- the reservation numbers are normalised to decimal right after they are validated (`10#`), so a count of `08` is not an arithmetic
  error and `010` is 10, not 8. Before this, `08` on the count-cap path was an arithmetic error that left the agent count unchanged
  and ADMITTED a spawn over the cap (exit 0).

**Suite:** `tests/test-mem-gate.sh` (23 checks; stub `free`, `pgrep`, `systemctl` and a `claude` that hangs 10 s or answers a given
JSON; temp config, state, reservations and host lock; a copy of the gate beside a stub reservation helper for the reservation cases).
- floor, budget and swap-floor blocks name `agents=N` with the stubbed process count; no `?`, no "not counted"; the wording names the
  process count;
- an admitted spawn's reservation is counted in a later block (5 live + 1 reserved = 6); the admit is the negative control;
- a `pgrep` that fails prints `agents=unreadable` and the gate still blocks;
- a RAM block never calls the CLI, with `scripts/lib.sh` present so `count_agents` exists (0 calls, under 2.5 s);
- the count-cap block names its own count and not the process count (control), including a CLI count (31) that differs from the
  process count (2);
- a count of `08` reads as 8;
- a `pgrep` that ignores TERM, run under an 8 s outer watchdog standing in for the hook timeout: the block lands in under 4 s as
  `unreadable` (measured about 1.65 s); the stub's life is bounded at 12 s and its pid is swept;
- numeric output with exit 124 and with exit 3, and a count of 4 with exit 1, are `unreadable`; 0 with exit 1 is a count of 0
  (control); 100001 is `unreadable`; no `pgrep` on PATH (a mirror of PATH without it, with a positive control that it is not found)
  is `unreadable` with exit 127;
- reservation counts `08` and `010` read as 8 and 10 on the floor block (13 and 15), and `08` on the count-cap path blocks with
  33 (25 + 8); a spawn with room is admitted through the stub helper (control).

**Red first:** round 1: on the old gate 7 of 10 checks failed (the three controls passed); the `08` check was added with the fix and
is pinned by M07. Round 2: the final suite against the round-1 gate (bcc71df): 8 of 23 failed (TERM-resistant pgrep: watchdog
rc 124 at 8 s; exit 124, exit 3 and exit 1 with 4 printed as counts; missing pgrep: already `unreadable`, red only on the new
`exit 127` wording; reserved `08` printed an empty count; `010` printed 13; the cap path with `08` admitted). The controls passed.

**Mutants:** `tests/perturb-mem-gate.sh`, 15 mutants. Round 1: M01-M08 (old message, reservations left out, the CLI count on a RAM
block, unreadable as 0, no process-count wording, cap block loses its own count, octal read, no number check). Round 2: M09 no
kill-after on the count, M10 the count not bounded at all, M11 exit status of the count ignored, M12 exit 1 believed with any count,
M13 exit 1 never believed, M14 reservation count read as octal, M15 oversized count accepted; M03 and M08 re-anchored to the new
line. Each anchor is found exactly once in the gate. M09 was applied by hand to a scratch copy: 1 failing (the TERM-resistant case,
watchdog rc 124 at 8 s). The full mutant run is not part of this entry. `tests/test-gates.sh` (the existing mem-gate and
reuse-gate suite) is unchanged.

**Not covered:** the real `pgrep` against live sessions. This count is NOT the floor `count_agents` uses: `count_agents` takes
`pgrep -af claude/versions` and drops every line containing ` agents ` (a running `claude agents --json` helper), while the block
count is `pgrep -fc claude/versions` and counts such a helper too, so with one live session and one concurrent helper the block
prints 2 where the `count_agents` floor is 1. The message calls it the process count for that reason. The real hook runner's 5 s
limit is stood in for by the outer watchdog, not exercised. The count-cap path's own `pgrep` fallback and `count_agents`' `pgrep -af`
are not bounded by this change.
