# 2027-01-02: tests/test-heavy-run.sh section 18i no longer reads the host's real mutant-ok file

**Suite:** `tests/test-heavy-run.sh`, section 18i (the boundary with the default host lists). Test-only; `scripts/heavy-run.sh` is
unchanged.

**Why:** the script's `MUTOK_FILE` is a literal constant, `/etc/heavy-run/mutant-ok-hosts` (18m pins that). Since 2027-01-02 05:20
two hosts carry that file, listing `gpu0`. 18i ran the unpatched script as stub host `gpu0`, so the real file lifted the bar. Four
rows expect a heavy perturb or mutant job on gpu0 to be barred (22), and they failed on every run on those hosts, main included:
- gpu0 heavy perturb;
- gpu0 heavy mutant;
- GPU0 heavy perturb;
- the comma separator list, gpu0 heavy.

This breaks the Hermetic rule in CLAUDE.md: "No test names a real state path".

**What 18i pins now:** the bar with no mutant-ok set. 18i runs a copy of the script whose `MUTOK_FILE` is an absent path under
`$T`. This is the same awk fixture 18m uses, pointed at a path that does not exist. A fixture row checks three things:
- exactly one `MUTOK_FILE` line was rewritten;
- the path is absent;
- the copy names it.

All 16 of 18i's script runs use the copy. 18m still tests the file itself: a listed host, the owner, the mode and the pinned host.

**Red first:** main's suite on a host that has the real file, 4 FAIL, all in 18i.

**Mutants** (each on a copy; 18i's behaviour rows must go red):
- (a) the fixture dropped: 18i runs the unpatched script, which reads the real file again;
- (b) a mutant-ok file planted in the fixture's stead, naming the gate host `gpu0`, owned by the test's user.

**Not covered:** other sections that run the unpatched script as a stub gate host are not audited here. The gate run shows 0 failed
with the real file present.

**Source:** the lead's order 2027-01-02 06:03 and its addendum 06:05 (two mutants, cite the Hermetic rule).
