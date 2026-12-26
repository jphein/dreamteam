# tests/: no grep piped into head -1; grep -m1 instead (2026-12-23)

**Suite:** `tests/test-grep-first-match.sh` (new; a lint over `tests/*.sh`). Order: Flow row 1bc19222 (12-24 12:00), after
6f636d30: `test-transcripts-push-mux.sh` went red at random in full runs (33/24) because of
`grep X | head -1 | grep -q` under pipefail (fixed in that suite by #619).

## The shape

`head -1` exits after one line. If grep still has output to write, the write fails:
- where SIGPIPE is ignored (heavy-run's systemd units), grep exits 2 and prints `grep: write error: Broken pipe`;
- where SIGPIPE is default, grep dies of the signal (141).

Under pipefail either one fails the pipeline. A check built on it goes red only when grep's output is bigger than one write,
which is why it showed up at random. `grep -m1` stops after its first matching line and exits 0. With `-o`, or with several
files, one line or one file can still give more than one match, so there a `| head` stays after `-m1`. grep's output is then
bounded, so nothing is left to break.

## The lint

A grep with no `-m`/`--max-count` in the same pipeline segment, piped into `head -1` or `head -n 1`, on a line that is not a
comment.
- pgrep and other `*grep` names do not count.
- A grep argument may hold `$( )`.
- A line marked `# grep-head-ok: <reason>` is skipped. One such line exists: `perturb-friction-row.sh:38`, a mutant's
  from-text that must equal `scripts/friction-row.sh`.
- The lint skips its own file and uses here-strings, never a grep piped into an early reader.

The fixture is the instrument's control. Five unbounded shapes must be found and eight bounded or non-grep ones must not.
Those include `-m1`, `--max-count=1`, pgrep, a comment, `head -12`, a grep followed by `&& ls | head`, and a marker with a
reason. A marker with no reason must still be found.

## Red first

- The lint over main's `tests/`: 29 lines (1 passed, 1 failed). At the head: 0.
- The rewrite: 31 exact edits in 17 files. Each states how many times its text occurs on its line, and any mismatch stops the
  script before anything is written.
  - Where grep reads a pipe from printf, the input became a here-string. Otherwise `-m1` would move the early close upstream,
    to the printf.
- Every changed suite passes at the head:

| suite | result |
|---|---|
| fleet-mount-scratch | 28/0 |
| heavy-run | 360/0 |
| json-contract | 50/0 |
| lane-registry | 198/0 |
| lane-survey | 18/0 |
| local-gate-status | 37/0 |
| local-model | 45/0 |
| plugin-cache-check | 58/0 |
| roster | 54/0 |
| roster-watch | 30/0 |
| self-audit | 65/0 |
| sen-watch-sweep-stderr | 36/0 |
| sweep-remote-compact | 33/0 |
| timers | 63/0 |
| unpushed-commits | 477/0 |

- `tests/perturb-grep-first-match.sh` (by hand): baseline green, then 6 red, 0 still green, 0 not applied:
  - a `-m1` grep is not exempt;
  - pgrep counts;
  - comments are not skipped;
  - a marker needs no reason;
  - a `$( )` argument is missed;
  - one real line comes back.
- The marker mutant first stayed green, and that was an instrument bug. `IFS=: read -r n l` drops a trailing `:` from the
  last field, so the bare marker `# grep-head-ok:` never reached the reason check. The lint now reads each line whole and
  splits it by hand.

## Not covered

- Several changed lines run only when a check fails: the self-audit messages, and the perturb harnesses' red lines. Green
  suites do not execute them.
- `scripts/` has 5 lines of the same shape, in 4 files. They are outside this row (tests only). They are bounded by what they
  read, but nothing lints them.
- `printf … | grep -q` and other early readers fed by a pipe are not linted. The guard case of that shape is #620.
