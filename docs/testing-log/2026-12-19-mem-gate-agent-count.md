# 2026-12-19 mem-gate: every block message carries a real agent count

**Order:** TOOLING-FRICTION row 2026-11-10 11:0x (`scripts/mem-gate.sh` printed `agents=?` in its block message: the count runs after
the RAM blocks and was never passed to `block`); the lead, 2026-12-19 15:2x. An earlier fix (#133) replaced `?` with "not counted".

**Change:** the three RAM blocks (floor, swap floor, budget) fire before the gate's own count, whose CLI half (`claude agents --json`)
can take 4 s inside the hook's 5 s timeout, and a timed-out hook is no block. So a RAM block now counts processes only (`pgrep -fc
claude/versions`, bounded at 1 s) plus the outstanding reservations, read as decimal, and says it is the process count. A count it
cannot read prints `unreadable`, never a made-up 0. The count-cap block still passes its own full count.

**Suite:** `tests/test-mem-gate.sh` (new, 11 checks; stub `free`, `pgrep`, `systemctl` and a `claude` that hangs 10 s; temp config,
state, reservations and host lock).
- floor, budget and swap-floor blocks name `agents=N` with the stubbed process count; no `?`, no "not counted"; the wording names the
  process count;
- an admitted spawn's reservation is counted in a later block (5 live + 1 reserved = 6); the admit is the negative control;
- a `pgrep` that fails prints `agents=unreadable` and the gate still blocks;
- a RAM block never calls the CLI, with `scripts/lib.sh` present so `count_agents` exists (0 calls, under 2.5 s);
- the count-cap block names its own count and not the process count (control);
- a count of `08` reads as 8.

**Red first:** on the old gate 7 of 10 checks failed (the three controls passed); the `08` check was added with the fix and is
pinned by M07.

**Mutants:** `tests/perturb-mem-gate.sh`, 8 mutants (old message, reservations left out, the CLI count on a RAM block, unreadable as 0,
no process-count wording, cap block loses its own count, octal read, no number check): 8 RED, problems=0. `tests/test-gates.sh` (the
existing mem-gate and reuse-gate suite) is unchanged and passes.

**Not covered:** the real `pgrep` against live sessions (the count it gives is what `count_agents` uses as its floor); the 5 s hook
timeout itself is not exercised (the suite only shows the block path makes no CLI call).
