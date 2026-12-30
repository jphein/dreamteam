# One merger per repo: the mutant run (2026-12-30)

**Suites:** `tests/test-pr-merge-merger.sh` (new) and `tests/test-pr-merge-stamp.sh`, judged by `tests/perturb-pr-merge-merger.sh`
(25 mutants: P01–P20 on the merger check of `scripts/pr-merge.sh` and `scripts/mergers.conf`, S01–S05 on the stamp order rule).
Flow 54bd268f.

**Fault:** any lane holding the merge script could merge any repo; practice 11 says each repo has one merger.

**Now** a repo listed in `scripts/mergers.conf` merges only when the caller (`AGENT_MAIL_FROM`, full name and lane) is its merger.
An unlisted repo, an unreadable or empty map, or a caller without a name is refused. The newest stamp wins, and only a MERGER
line may follow it.

**Mutants at 0677dd85, after main and #878's time limit were merged in:** 25 of 25 red, 0 survived, broken or not applied. The
unmutated baseline of both suites passed before each shard.
- Run as five shards of five, one small job at a time; each ended `exit 0`.
- The fewest failures was one (P03 case-blind repo match, P04 lane prefix, P06 duplicate line, among others); the most was 13
  (P01 no check, P08 the refusal exits 0).

**Also on that head**, on a trial merge with #878: `tests/test-pr-merge-bounded.sh` and the six pr-merge suites all pass. Without
the time limit in the merger suite, the bounded test is red (`test-pr-merge-merger.sh [rc 124]`).

**Not covered:** a live merge by each lane in the map. The map's names were read, not used.
