# tests/test-lane-tmp-run.sh: the base is never group- or other-writable (2026-12-21)

**Order:** PR #572 (draft 12-21), after test-transcripts-push-mux went red on a lane host (12-20 21:5x). lane-tmp-run made
`~/.cache/hr` under the caller's umask (0775 under umask 002), and ssh-mux's `mux_trusted` refuses any socket root under a group-
or other-writable directory, so every heavy-run job ran without the mux. The hot fix was a `chmod 700` per host. Finished by
drain-gpu1 under Flow 81da1808 (Sen 12-28 08:15).

**Change:** scripts/lane-tmp-run.sh makes the base under umask 077 (it and every directory `mkdir -p` makes are 0700). A base this
user already owns (`-O`) loses only its group and other write bits: setgid and read bits stay, and a 0755 base is left alone.

**Suite:** section 8 of tests/test-lane-tmp-run.sh: a base made under umask 002 is 0700, and so is its parent; an existing 0775
base becomes write-free with nothing said; 2770 becomes 2750; a 0755 base stays 0755 and the run dir is 0700. Section 5 also gains
three rows from #568's mutant record: missing/.. and a symlinked parent make nothing before the refusal, and a df answer with no
type is refused (78).

**Checks (gpu1, main f22a2ab0 merged in, 88360944):** 56 passed, 0 failed at the head; on main's script, 53/3 (the three
section-8 rows red). Mutants (tests/perturb-lane-tmp-run.sh, `ONLY=` the three this PR adds): the base made under the caller's
umask, an owned writable base left writable, and `chmod 700` in place of `chmod go-w` (setgid lost): 3 red, 0 green. gpu1's
own base reads `700 jp` (the hot fix).

**Not covered:** a base owned by another user is not changed (the `-O` branch is not tested). The other 29 perturb mutations
were not rerun here: they run copies of test-heavy-run.sh outside the heavy queue, and the gpu1 full suite covers the tree.
