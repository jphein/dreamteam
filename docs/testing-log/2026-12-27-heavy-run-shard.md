# heavy-run: --shard I/N for long perturbation sets

Order: Flow a923bd22 (Sen 2026-12-27 03:59 (c)). The push-target-guard perturbation set (about 301 mutants at about 64 s
each on familiar, about 5.4 h) could run nowhere. heavy-run refuses mutants on every gate host (the PERTURB BAR), and on
the lane's own host the --small cap is 900 s. For claude-config #617 a lane hand-built a named-subset runner and ran 16
tickets of 5 to 9 mutants by hand.

**What it does:**
- `--shard I/N` (1 <= I <= N <= 999, no leading zero) sets `HEAVY_RUN_SHARD=I/N` for the job.
- The job's mutant function calls `heavy_run_shard_take` (scripts/lib/heavy-run-shard.sh), which counts calls and
  takes the K-th mutant when `(K-1) % N + 1 == I`. So the --small tickets 1/N .. N/N run every mutant exactly once, in
  near-equal shares.
- It works only on the mutant path. The job must be a perturbation (read as the PERTURB BAR reads it), and a CMD word or
  a non-comment line of its job script must name `HEAVY_RUN_SHARD` or `heavy_run_shard_take`. Otherwise it is 22: a job
  that ignored the shard would run every mutant in each ticket.
- `HEAVY_RUN_SHARD` is never taken from the caller's environment.
- `--detach`, `--host` (ssh carries no environment, so it goes as a flag) and the attached cap pass `--shard` on. The
  PERTURB BAR still refuses a heavy perturbation on a gate host.

**Suite:** `tests/test-heavy-run-shard.sh`, 34 checks. It was red before the change: 1 passed (vacuous: no duplicates
when nothing ran) and 32 failed. It covers:
- 1/3 + 2/3 + 3/3 over a 10-mutant job: each shard runs 3 or 4, the union is all ten, and none runs twice. 1/1 runs
  all; 7/7 takes only the 7th.
- Bad specs are 22, named as a --shard refusal (never the usage line), with the job not run: 0/3, 4/3, a/b, 1/0, 3, /3,
  1/, 1/3/2, -1/3, 01/3, 1/03, empty, " 1/3" and 1000/1000. Two `--shard` flags are 22.
- `--shard` with `--probe`, `--queue` or `--failed` is 22.
- A job that is no perturbation, or a perturbation that never reads HEAVY_RUN_SHARD, is 22.
- An inherited `HEAVY_RUN_SHARD` without `--shard` is dropped, and all ten run.
- A sharded heavy perturbation on a gate host is still refused.
- `--detach` gives the unit `--shard 2/5`, checked through a stub `HEAVY_RUN_SYSTEMD_RUN`.
- `--host`: a stub ssh drops HEAVY_RUN_SHARD from the environment, and the far run still takes exactly M02 and M07.

The existing heavy-run suites are unchanged and green on familiar (under ionice): test-heavy-run.sh 383/0, capacity
83/0, disk 21/0, hold 18/0, host-hold 9/0, lane-cap 23/0, summary 50/0, toolchain 29/0, wait-cpu 18/0.

**Mutants:** `tests/perturb-heavy-run-shard.sh`, 13, all applied, all red (about 5 s each). As a control, an unmutated
copy outside the repo passes 34/0. The mutants: the environment not dropped · the range not checked · a leading zero or
0 allowed · a non-perturbation job allowed · a blind job allowed · --detach drops the shard · ssh drops the shard · two
--shard flags allowed · not exported · --probe/--queue/--failed allowed · the round-robin off by one · the count not
advanced · no shard takes none.

**Not covered:**
- A real sharded ticket run through systemd. The unit side is checked through the stub only.
- The push-target-guard harness (claude-config) does not call heavy_run_shard_take yet. That is a follow-up there: it
  sources this library or writes the same rule inline.

## Round 2: shard named in every record (#793 Oracle r1 CHANGES, comment 8129669618; money-e9, Sun 2026-12-27 12:3x, familiar)

- **Blocker (Q2):** nothing joined the tickets and no record named its shard, so a ticket that ended 75 or was never submitted could not be told from the records.
- **Fix:** ` shard=I/N` after `class=` in the job record, the queue ticket and the holder line; the --detach line names it; a detached unit's start line reads `class C, shard I/N, started` and a `heavy-run: shard I/N exit R` line comes just before the last line, which stays `heavy-run: exit R at <time>` (serial-submit.sh and the toolchain suite read that last line). The header now says a set is green only when each of 1/N .. N/N has its own exit 0 at one head, and that --wait must be sized for the queue (about N x 900 s).
- **Oracle note taken:** `heavy_run_shard_take` refuses a subshell (`BASH_SUBSHELL` > 0, only when a shard is set): it says so and stops the whole job, so shard 1/N can no longer run every mutant while the others run none.
- **Checked:** tests/test-heavy-run-shard.sh 44 passed, 0 failed (34 before, 10 new). tests/perturb-heavy-run-shard.sh 19 mutants (13 + R1-R5 + L4; S1 and S9 re-anchored), 19 killed. tests/test-heavy-run.sh 383/0, test-serial-submit.sh 27/0, test-heavy-run-toolchain.sh 29/0.
- **Not done (follow-up if wanted):** a reader that checks a set from the job log; a "shard I/N: 0 of M mutants" line for a ticket that took none; other harnesses that inherit HEAVY_RUN_SHARD.

## Round 3: a TERM-trapping harness still stops (#793 Oracle r2 CHANGES, comment 8130046828; money-e9, 12:4x)

- **Blocker:** `kill -TERM $$` only runs a harness's TERM trap (`trap 'rm -rf "$TMP"' EXIT INT TERM` is in 4 perturb scripts), which then carried on: shards ran no mutant and exited 0, a false green.
- **Fix:** TERM, `sleep 1`, KILL, exit 22. The library comment names the piped-loop case (`for ...; done | tee log` is refused loudly; pipe from outside with --summary or --detach).
- **Checked:** test-heavy-run-shard.sh 45/0 (new: a TERM-trapping harness with a take in a subshell stops, nonzero). Perturbation 20 mutants (new L5: the KILL dropped), 20 killed.
