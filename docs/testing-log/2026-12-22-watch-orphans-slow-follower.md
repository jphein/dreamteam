# 2026-12-22 — sen-watch.sh: a slow follower does not hold the others back (Flow 8876a395, Sen 16:1x)

**Suite:** `tests/test-watch-orphans.sh`, two new cases (`slow_case`), and the new `tests/perturb-watch-orphans.sh`
(by hand: each mutant on a copy of `scripts/`, the cases run through `WO_ROOT`).

**Why:** k7 failed on a loaded gate host (12-21, full run at d9b47b6, then 1 of 2 alone): children alive 2 s after the
wrapper's KILL, and the run's processes 10 s after. sen-watch's TERM path (`cf_cleanup`) TERMed the follower and
waited for it (up to 2 s, polling `ps`) BEFORE it signalled anything else, so every slow step (a follower in its 1 s
grace, a fork of `ps` on a loaded host) was added to plan-chat's, agent-mail's and the timer loops' lifetime. On the
lane host k7 did not fail in 27 runs (load 8-12, all CPUs and pinned to one): the race needs a slower host, so the new
cases make the follower slow by construction instead.

**What it pins:** the follower's source ignores TERM, so its wrapper must KILL it after the 1 s grace; then
- k8, the wrapper of a watch-once run KILLed: plan-chat, agent-mail and sen-watch's timer loops are all gone while
  that source still runs (told at once); every child is gone within 3 s; nothing of the run is left after 10 s;
- k9, a direct run (no group of its own) TERMed: plan-chat and agent-mail are gone while that source still runs; every
  child within 3 s.

**Red first:** at main's scripts k8 and k9 fail (2 of 8 in `WO_ONLY='^k[789]$'`); k7 passes there and here. The fix:
`cf_cleanup` TERMs the two watches' wrappers by pid and (as the group's leader) the whole group FIRST, then TERMs the
follower and waits for it.

**Mutants:** 3, all red: the watches are not told by pid (k9) · the group is told after the follower, the old order
(k8) · the group is never told (k8).

**Not covered:** whether this was the original failure's cause: the original failure kept no `got:` line, and it never reproduced
here. The 10 s leftover there could also be a host slow enough to pass every bound; the next full run on that host is the check.
