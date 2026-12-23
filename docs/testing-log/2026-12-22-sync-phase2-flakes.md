# sync-phase2: the two flaky cases on main (2026-12-22)

**Suite:** `tests/test-sync-phase2.sh` (transcripts-push). Test-only change; `scripts/` is untouched. Order: Flow row 44b19a80
(owner Sen, Wed 12-23 17:00), main's two known reds "no reuse" and "remote df hang".

## 1. "no reuse": rsync matches whole blocks

A retry after a cut copy must reuse the partial. The case asserted `matched >= partial size`, which a correct retry misses
whenever the partial is not a whole number of rsync blocks: rsync's block is the square root of the basis size with the low 3
bits cleared, at least 700 (generator.c `sum_sizes_sqroot`), and only whole blocks match. Seen on a loaded host: partial 786432,
block 880, 785840 matched = 893 whole blocks, the 592-byte tail resent.

- New helper `reused <partial> <matched>`: every whole block matched. Both reuse assertions (local and over ssh) use it.
- Two control lines: the measured numbers count as reused; nothing matched, one whole block short (784960), or no partial at all
  do not.

## 2. "remote df hang": the stand-in answered to "df" anywhere

The stand-in ssh slept 20 s on `*df*` in its arguments. The mux's control path holds 24 hex of a sha256 of the runtime dir,
which the suite makes random, so roughly one run in 12 that hex held "df". The stand-in then also slept on the master's open
(20 s, cut at 30) and on `-O check` and `-O exit` (cut at 10 s each): about 41 s against the case's 12 s bound. The script's
bound was never at fault.

- Both such stand-ins (the free-space one and the hang one) now match `" df -Pk "` only.
- New pin: a runtime dir is chosen so the control-path hash holds "df"; the case requires the ssh log to show such a path, the
  warn line, and 12 s at most.

## Red first

- The pin with the old stand-in: red, 42 s (the plain df-hang case passed in the same run).
- Suite at the head: 181 passed, 0 failed.
- Mutants (each on a copy of the tree, each red):
  - the old rule `matched >= partial` (it also failed the real retry: 785840 of 786432);
  - the block not rounded down to 8;
  - anything matched counts;
  - the loose stand-in back (`*df*`): 41 s.

## Not covered

- The one-in-12 rate is worked out from the hash length, not measured.
- rsync versions other than the host's (3.2.7 when the case was written) are not run; the block rule is protocol 30+.
