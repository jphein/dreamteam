# 2026-12-19 mem-gate: every block message carries a real agent count

**Order:** TOOLING-FRICTION row 2026-11-10 11:0x (`scripts/mem-gate.sh` printed `agents=?` in its block message: the count runs after
the RAM blocks and was never passed to `block`); the lead, 2026-12-19 15:2x. An earlier fix (#133) replaced `?` with "not counted".

**Change:** the three RAM blocks (floor, swap floor, budget) fire before the gate's own count, whose CLI half (`claude agents --json`)
can take 4 s inside the hook's 5 s timeout, and a timed-out hook is no block. So a RAM block now counts processes only (`pgrep -fc
claude/versions`) plus the outstanding reservations, read as decimal, and says it is the process count. A count it cannot read prints
`unreadable`, never a made-up 0. The count-cap block still passes its own full count.

**Round 2 (cross-model review r1 on #540):**
- the count is hard-bounded: `timeout -k 0.5 1` (TERM at 1 s, KILL 0.5 s later), so the count itself adds at most about 1.5 s. That
  alone did not keep the whole hook inside its limit (a late host lock could still push it past 5 s); round 3 adds the budget;
- the count is believed only on exit 0, or exit 1 (no match) with a count of 0; a number written before a timeout (124), with an
  error exit (3), with exit 1 and a nonzero count, a missing `pgrep` (127) or a count above 100000 is `unreadable`, and the message
  names the exit status (the raw output is cut to 40 characters and reduced to a safe character set);
- the reservation numbers are normalised to decimal right after they are validated (`10#`), so a count of `08` is not an arithmetic
  error and `010` is 10, not 8. Before this, `08` on the count-cap path was an arithmetic error that left the agent count unchanged
  and ADMITTED a spawn over the cap (exit 0). So this normalisation can change a decision and the exit code: it corrects that
  over-cap admission (and, for the reserved MB, an admission on unreduced RAM). This PR is not message-only.

**Round 3 (cross-model review r2 on #540):**
- the count no longer counts its own supervisor. `pgrep -f` reads whole argvs, and `timeout -k 0.5 1 pgrep -fc claude/versions`
  keeps running while pgrep reads /proc with the pattern in its own argv, so it matched itself: one spurious process in every
  real RAM-block count, even with no session running. The pattern is now the needle with its first character in a bracket class
  (`[c]laude/versions`): it matches every argv that holds the needle, so no real session is excluded, and it does not match its
  own text, so the `timeout` parent (or any wrapper that carries the pattern) is not counted. Chosen over dropping the ancestor
  chain of `$$`, which needs a /proc walk inside the time budget and still misses a wrapper that is not an ancestor. Seam:
  `DREAMTEAM_MEMGATE_COUNT_NEEDLE` (default `claude/versions`; only `[A-Za-z0-9/_-]`, anything else is `unreadable`);
- one deadline for the hook. `HOOK_MS=5000` is the hooks.json timeout (the suite pins the two together); the clock starts at the
  top of the script (bash start-up before that line is not counted). The host-lock wait is cut to what is left after 1000 ms kept
  for the steps after the lock, so a lock that comes free too late is a lock block inside the limit rather than a timeout (the
  default 5 s wait is now about 3.9 s in practice); `DREAMTEAM_HOST_LOCK_WAIT` must be seconds with up to 3 decimals, or it is a
  block naming it. The RAM block's count runs only with 2000 ms left (1.5 s bound plus the message); otherwise the message reads
  `agents=unread (time: N ms of the hook's 5000 ms left ...)`;
- the reserved MB has a leading-zero regression and its own mutant (round 2 pinned only the reserved count).
The deadline covers the lock wait and the RAM block's count only. Not bounded by it: the config reads, `systemctl`, the
reservation helper and, on the admit and count-cap path, `count_agents` (its CLI call alone can take 4 s); a hook that spends its
time there can still time out.

Known pre-existing item, not changed here: the count-cap path adds `NAGENTS` from `count_agents` (or its plain `pgrep -fc`
fallback) without validation, so `08` can fail, `010` can mean 8 and a huge value can overflow. A tracker row is filed for it.

**Suite:** `tests/test-mem-gate.sh` (37 checks after round 3, 23 after round 2; stub `free`, `pgrep`, `systemctl` and a `claude` that hangs 10 s or answers a given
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
  33 (25 + 8); a spawn with room is admitted through the stub helper (control);
- round 3: reserved MB `0800` blocks at 7700 (8500 - 800, floor 8000, no host or balloon reserve) with `800 0` as the control, and
  `0100` reads as 100, not octal 64;
- round 3, the REAL `pgrep` and `timeout` (no stub): with the needle seam on a token unique to the run, nothing carries it
  (precondition, then `agents=0`), and one `sleep` started with the token in its argv gives `agents=1` (positive control; killed
  by pid). A regex needle (`.*`) is `unreadable`. A final sweep finds no process with the token;
- round 3, the deadline, each under an 8 s outer watchdog: a holder keeps the host lock 4 s and `pgrep` ignores TERM: exit 2 in
  about 4.0 s with `agents=unread (time`; a holder keeps it 7 s: the lock block lands in about 4.0 s; 3.5 s spent before the lock
  (a slow `systemctl` stub): exit 2 in about 3.6 s, count skipped; control: a lock released at 1 s still runs the count
  (`agents=3`); `DREAMTEAM_HOST_LOCK_WAIT=abc` blocks naming it; the gate's `HOOK_MS` equals the hooks.json timeout x 1000.

**Red first:** round 1: on the old gate 7 of 10 checks failed (the three controls passed); the `08` check was added with the fix and
is pinned by M07. Round 2: the final suite against the round-1 gate (bcc71df): 8 of 23 failed (TERM-resistant pgrep: watchdog
rc 124 at 8 s; exit 124, exit 3 and exit 1 with 4 printed as counts; missing pgrep: already `unreadable`, red only on the new
`exit 127` wording; reserved `08` printed an empty count; `010` printed 13; the cap path with `08` admitted). The controls passed.
Round 3: the 37-check suite against the round-2 gate (b1088ab): 8 of 37 failed (real pgrep with no token holder printed
`agents=2`, with one holder `agents=2`: the needle seam did not exist and the `timeout` parent was counted with the runner's own
session; regex needle printed 3; no `HOOK_MS`; lock released at 4 s: 5517 ms with exit 137 from the killed count; lock held 7 s:
5115 ms; 3.5 s before the lock: 5225 ms; `abc` wait: flock's own error). The leading-zero MB checks passed there (b1088ab already
normalises it); they are pinned by M16. After the fix: 37 of 37, twice.

**Mutants:** `tests/perturb-mem-gate.sh`, 15 mutants. Round 1: M01-M08 (old message, reservations left out, the CLI count on a RAM
block, unreadable as 0, no process-count wording, cap block loses its own count, octal read, no number check). Round 2: M09 no
kill-after on the count, M10 the count not bounded at all, M11 exit status of the count ignored, M12 exit 1 believed with any count,
M13 exit 1 never believed, M14 reservation count read as octal, M15 oversized count accepted; M03 and M08 re-anchored to the new
line. Each anchor is found exactly once in the gate. M09 was applied by hand to a scratch copy: 1 failing (the TERM-resistant case,
watchdog rc 124 at 8 s). Round 3: M16 reserved MB read as octal, M17 the `timeout` parent counted (needle not bracketed), M18
needle not validated, M19 no time budget on the count, M20 lock wait not cut to the hook, M21 the clock restarts at the lock, M22
budget not the hook timeout, M23 lock wait not validated; M03 re-anchored; `mk` also copies `hooks/hooks.json`. 23 mutants;
statically each anchor is found exactly once, each mutated gate passes `bash -n` and differs. The full mutant run is not part of
this entry. `tests/test-gates.sh` (the existing mem-gate and
reuse-gate suite) is unchanged.

**Not covered:** the real `pgrep` against live sessions (the real-`pgrep` case uses a token, not `claude/versions`). This count is
NOT the floor `count_agents` uses: `count_agents` takes `pgrep -af claude/versions` and drops every line containing ` agents ` (a
running `claude agents --json` helper), while the block count is `pgrep -fc '[c]laude/versions'` and counts such a helper if its
argv holds the needle, so with one live session and one concurrent helper the block can print 2 where the `count_agents` floor is
1. The message calls it the process count for that reason. Up to round 2 the block count also included its own `timeout` parent
(round 3 removes that). The real hook runner's 5 s limit is stood in for by the outer watchdog, not exercised; bash start-up before
the clock starts is not measured. The count-cap path's own `pgrep` fallback and `count_agents`' `pgrep -af` are not bounded by this
change.
