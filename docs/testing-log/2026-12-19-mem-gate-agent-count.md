# 2026-12-19 mem-gate: every block message carries a real agent count

**Order:** TOOLING-FRICTION row 2026-11-10 11:0x (`scripts/mem-gate.sh` printed `agents=?` in its block message: the count runs after
the RAM blocks and was never passed to `block`); the lead, 2026-12-19 15:2x. An earlier fix (#133) replaced `?` with "not counted".

**Change:** the three RAM blocks (floor, swap floor, budget) fire before the gate's own count, whose CLI half (`claude agents --json`)
can take 4 s inside the hook's 5 s timeout, and a timed-out hook is no block. So a RAM block now counts processes only (`pgrep -fc
claude/versions`) plus the outstanding reservations, read as decimal, and says it is the process count. A count it cannot read prints
`unreadable`, never a made-up 0. The count-cap block still passes its own full count.

**Round 2 (cross-model review r1 on #540):**
- the count is bounded by `timeout -k 0.5 1` (TERM at 1 s, KILL 0.5 s later), so the count itself adds at most about 1.5 s. That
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
  own text, so the count's own supervisor (and a wrapper that carries only the bracketed pattern) is not counted. An ancestor or
  wrapper that carries the LITERAL needle elsewhere in its argv (for example `sh -c '... claude/versions/...'`) still counts: this
  is a process count, not a session count (round 4 pins a wrapper that is counted). Chosen over dropping the ancestor
  chain of `$$`, which needs a /proc walk inside the time budget and still misses a wrapper that is not an ancestor. Seam:
  `DREAMTEAM_MEMGATE_COUNT_NEEDLE` (default `claude/versions`; only `[A-Za-z0-9/_-]`, anything else is `unreadable`);
- one deadline for the hook. `HOOK_MS=5000` is the hooks.json timeout (the suite pins the two together); the clock starts at the
  top of the script (bash start-up before that line is not counted). The host-lock wait is cut to what is left after 1000 ms kept
  for the steps after the lock, so a lock that comes free too late is a lock block before the limit rather than a timeout (the
  default 5 s wait is now about 3.9 s in practice; round 4 states this as an admission change); `DREAMTEAM_HOST_LOCK_WAIT` must be
  plain seconds (round 4 widens the round-3 form), or it is a block naming it. The RAM block's count runs only with 2000 ms left
  (1.5 s bound plus the message); otherwise the message reads
  `agents=unread (time: N ms of the hook's 5000 ms left ...)`;
- the reserved MB has a leading-zero regression and its own mutant (round 2 pinned only the reserved count).
The deadline covers the lock wait and the RAM block's count only; it is a budget for those two steps, not an end-to-end bound,
and nothing in this PR claims a hard 5 s bound for the hook. Not bounded by it (each can still run the hook past its limit, or hang
it until the hook runner kills it): reading the hook input (`cat`) and the `jq` reads of it; loading `scripts/lib.sh`,
`scripts/lib/config.sh` and the merged config; the filesystem steps (the lock directory and file, the temp file); `systemctl`;
the reservation helper (`outstanding`, `record-session`, `add`); the reservation id read (`od` from `/dev/urandom`, and the `tr` after it); the three `free` calls; the output writes (the block message,
the updatedInput JSON); the exit cleanup (the EXIT trap); and the admission path's and the count-cap path's own counting
(`count_agents`, whose CLI call alone can take 4 s, or its plain `pgrep -fc` fallback). The 1000 ms kept after the lock is a
margin, not a bound on what follows it. The clock is `EPOCHREALTIME` (or `date +%s%3N`): wall-clock time, not a monotonic
clock, so a clock step or a scheduling delay between two readings can make a sampled margin wrong.

**Round 4 (cross-model review r3 on #540):**
- admission changes of the lock budget, stated as such (the earlier rounds named them only as timing):
  (a) the lock-wait seam `DREAMTEAM_HOST_LOCK_WAIT`. Main hands it to `flock -w` unread, and util-linux flock takes `.5`, `5.`,
  `0.0001`, `99999`, `1e0`, `+1`, `0x1` and ` 1` (checked by hand against flock 2.39.3: exit 0 on a free lock for each; `abc`, `.`
  and the empty string exit 64). Round 3 read only `N` or `N.NNN` (up to 4 integer and 3 decimal digits), so `.5`, which main
  admits on a free lock, became a block. Round 4 does not keep that regression: every plain decimal form flock takes is read
  (`5`, `0.5`, `.5`, `5.`, an integer part of any length, any number of decimals, read to the millisecond: finer digits are
  dropped, which only shortens a wait by under 1 ms). Still refused, a block naming the seam: exponent, sign, hex and
  leading-space forms (`1e0`, `+1`, `0x1`, ` 1`), which flock takes and main admits. That is a deliberate admission change: the
  seam is a test and host override documented as seconds, and a gate that cannot read the value it waits on fails closed;
  (b) the cut wait. Main waits the full `DREAMTEAM_HOST_LOCK_WAIT` (5 s), so a memory-safe spawn whose host lock frees between
  the cut wait (about 3.9 to 4 s, after start-up) and 5 s was admitted on main; at this head it is a lock block (exit 2, naming
  the host lock). This trades those admissions for a block that lands before the hook limit instead of a hook timeout;
- the wrapper claim narrowed (above, round 3), with a negative control that a wrapper carrying the literal needle is counted;
- the "Not bounded" list above names every unbudgeted step, and the clock is said to be wall-clock;
- the suite and the gate's comments no longer say the 5 s limit "holds"; they say the timed cases land under 5 s.

**Round 5 (cross-model review r4 on #540; the owner's read, no further review round):**
- an integer part over 9 digits (after leading zeros) is refused, a block naming the seam. Round 4 read it as a very long
  wait and cut it to the time left, so 400 nines, which flock rejects (main then blocks), admitted on a free lock with room:
  an admission main does not make. Refusing keeps the direction of main for every value flock rejects. Values of 10 or more
  integer digits that flock does take (a wait of 31 years or longer) are refused too: a stated narrowing, a block, never an
  admission. Red at round 4's head: the 400-nines, 10-digit and leading-zero 13-digit cases admitted (rc 0).
- each plain form is now pinned by its own case: `5.`, `0`, `0.0`, `000000005`, `0000000005` (10 characters, 1 digit),
  `0.0005`, `999999999` admit on a free lock with room; a lock held 0.8 s with a wait of `0.95` admits (the fraction is
  waited on); `+1`, `0x1` and ` 1` block and name the seam (with `1e0`, already pinned).
- mutants M28 (a long wait saturates again), M29 (leading zeros kept) and M30 (the fraction dropped), first checked statically; run live later,
  all 30 mutants of `tests/perturb-mem-gate.sh` were RED, and M31 (the integer cap one digit wide), M32 (the fraction not
  padded) and M33 (the fraction cut from digit two) were added, each RED. A fraction cut to its first digit survives: no case
  can pin a sub-100 ms difference against the gate's own start-up time.

Known pre-existing item, not changed here: the count-cap path adds `NAGENTS` from `count_agents` (or its plain `pgrep -fc`
fallback) without validation, so `08` can fail, `010` can mean 8 and a huge value can overflow. A tracker row is filed for it.

**Suite:** `tests/test-mem-gate.sh` (42 checks after round 4, 37 after round 3, 23 after round 2; stub `free`, `pgrep`, `systemctl` and a `claude` that hangs 10 s or answers a given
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
  (`agents=3`); `DREAMTEAM_HOST_LOCK_WAIT=abc` blocks naming it; the gate's `HOOK_MS` equals the hooks.json timeout x 1000;
- round 4, real `pgrep`: a wrapper `sh -c "sleep 30; : /x/<token>/y"` whose argv holds the token (its child `sleep` does not) is
  counted, `agents=1` (negative control for the bracket; the child and the wrapper are killed by pid);
- round 4, the admission changes, each with room for the spawn (60000 MiB, count 0): `DREAMTEAM_HOST_LOCK_WAIT=.5` on a free
  lock admits (exit 0) and `0.5` admits (control); `1e0` blocks naming the seam (main admits it); a host lock freed at 4.5 s is a
  lock block, exit 2 with `host lock ... not taken within` (about 4.0 s; main takes the lock at about 4.5 s and admits).

**Red first:** round 1: on the old gate 7 of 10 checks failed (the three controls passed); the `08` check was added with the fix and
is pinned by M07. Round 2: the final suite against the round-1 gate (bcc71df): 8 of 23 failed (TERM-resistant pgrep: watchdog
rc 124 at 8 s; exit 124, exit 3 and exit 1 with 4 printed as counts; missing pgrep: already `unreadable`, red only on the new
`exit 127` wording; reserved `08` printed an empty count; `010` printed 13; the cap path with `08` admitted). The controls passed.
Round 3: the 37-check suite against the round-2 gate (b1088ab): 8 of 37 failed (real pgrep with no token holder printed
`agents=2`, with one holder `agents=2`: the needle seam did not exist and the `timeout` parent was counted with the runner's own
session; regex needle printed 3; no `HOOK_MS`; lock released at 4 s: 5517 ms with exit 137 from the killed count; lock held 7 s:
5115 ms; 3.5 s before the lock: 5225 ms; `abc` wait: flock's own error). The leading-zero MB checks passed there (b1088ab already
normalises it); they are pinned by M16. After the fix: 37 of 37, twice.
Round 4: the 42-check suite against the round-3 gate (f668083): 1 of 42 failed, the `.5` admit (blocked: `not seconds`). The
wrapper-counted control, `1e0` blocked and the 4.5 s lock block all pass at f668083: the control already holds there, and the
other two pin f668083's own behaviour. Against main's gate (20d58e2) both admission changes show: `1e0` exit 0, and the lock freed
at 4.5 s exit 0 in 4531 ms (main fails 32 of 42 in all, most of them the round 1-3 message checks). After the fix: 42 of 42.

**Mutants:** `tests/perturb-mem-gate.sh`, 15 mutants. Round 1: M01-M08 (old message, reservations left out, the CLI count on a RAM
block, unreadable as 0, no process-count wording, cap block loses its own count, octal read, no number check). Round 2: M09 no
kill-after on the count, M10 the count not bounded at all, M11 exit status of the count ignored, M12 exit 1 believed with any count,
M13 exit 1 never believed, M14 reservation count read as octal, M15 oversized count accepted; M03 and M08 re-anchored to the new
line. Each anchor is found exactly once in the gate. M09 was applied by hand to a scratch copy: 1 failing (the TERM-resistant case,
watchdog rc 124 at 8 s). Round 3: M16 reserved MB read as octal, M17 the `timeout` parent counted (needle not bracketed), M18
needle not validated, M19 no time budget on the count, M20 lock wait not cut to the hook, M21 the clock restarts at the lock, M22
budget not the hook timeout, M23 lock wait not validated; M03 re-anchored; `mk` also copies `hooks/hooks.json`. Round 4: M24 a
lock wait of `.5` refused again (the round-3 form), M25 an exponent wait accepted, M26 no reserve after the lock (the 4.5 s lock
is taken and admitted), M27 only an argv led by the needle is counted (the wrapper control). 27 mutants; statically each anchor is
found exactly once, each mutated gate passes `bash -n` and differs. That is not a kill count: the full mutant run is not part of
this entry and has not been done. `tests/test-gates.sh` (the existing mem-gate and
reuse-gate suite) is unchanged.

**Not covered:** the real `pgrep` against live sessions (the real-`pgrep` case uses a token, not `claude/versions`). This count is
NOT the floor `count_agents` uses: `count_agents` takes `pgrep -af claude/versions` and drops every line containing ` agents ` (a
running `claude agents --json` helper), while the block count is `pgrep -fc '[c]laude/versions'` and counts such a helper if its
argv holds the needle, so with one live session and one concurrent helper the block can print 2 where the `count_agents` floor is
1. The message calls it the process count for that reason. Up to round 2 the block count also included its own `timeout` parent
(round 3 removes that). The real hook runner's 5 s limit is stood in for by the outer watchdog, not exercised; bash start-up before
the clock starts is not measured. The count-cap path's own `pgrep` fallback and `count_agents`' `pgrep -af` are not bounded by this
change.
