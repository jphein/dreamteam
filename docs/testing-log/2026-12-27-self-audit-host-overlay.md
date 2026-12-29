# self-audit step 5: the fleet host's overlay is an audit fact; test-gates stops reading it (2026-12-27)

**Order:** PR #788 (opened 12-27 PST). CHECK dreamteam-audit went red at 04:10 on 12-27 because tests/test-gates.sh read the host's own config.familiar.json. The lead decided at 04:2x: a suite never reads the host it runs on. Finished by drain-gpu1 (Sen 12-27 17:15, finish register; Sen 12-29 01:38: red + mutants + own suites, then the cb12/cb13 train gate).

**Change:** scripts/self-audit.sh gains step 5, which reads the overlay read-only.
- It checks the accepted floors exactly: memory 3000/2048/800/2048, with no other .memory key but maxPerSession; lane 6800/4096; overnight 5500/4096.
- maxPerSession must be absent or a whole number from 1 to 4.
- The CHECK line says `familiar overlay ok (maxPerSession N)`, `absent`, or `off (<first problem>, and N more)`. An overlay that is off fails the line.

**Merge with main:** main's #795 (Sen 08:2x, Flow b948ed04) had fixed the same red another way: test-gates kept reading the host's overlay and accepted maxPerSession up to a ceiling of 4. The resolution keeps #795's floors_ok fixture rows, which are hermetic, and removes only the read of `$ROOT/config.familiar.json`, replaced by this PR's pointer to self-audit step 5.

**Checks (gpu1):**
- test-gates 170/0; test-self-audit 88/0.
- Red:
  - test-self-audit against main's self-audit.sh: 69/19.
  - With a bad config.familiar.json in the clone root, main's test-gates fails 170/1 ("config.familiar.json content") and this PR's passes 170/0.
- Mutants, all RED: a ceiling of 5; a fraction accepted; the overnight floor unchecked; an off overlay not named (73/15); the separator not scrubbed.

**Not covered:** the weekly audit run on familiar itself, which reads the real overlay.
