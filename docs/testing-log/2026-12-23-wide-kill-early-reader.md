# wide-kill guard: a reader that stops early neither fails the guard open nor adds a stderr line (2026-12-23)

**Suite:** `tests/test-wide-kill.sh` (`scripts/wide-kill-guard.sh`). Order: Flow row 1a2948f9 (12-24 12:00), found as a
1-of-160 red in a full run: `erroring judge → exit 2: … wide-kill-guard.sh: line 79: printf: write error: Broken pipe`.
The guard exists because of Flow row 62d79dae (2026-11-20): one lane's `pkill -f`/`ps | grep | kill` restart loop ended
every lane's suite on the host.

## The red

The guard runs under `set -uo pipefail` and fed the command text to three readers with `printf '%s' … | reader`.

- **The pre-filter: `printf | grep -Eq … || exit 0`. A fail-open.** `grep -q` exits at its first match. For a command of more
  than one line and over a pipe buffer (64 KiB), grep matches on line 1 and leaves while printf is still writing. printf then
  fails: it dies of SIGPIPE (141) where the signal is default, or exits 1 with "write error" where it is ignored. Under
  pipefail the pipeline fails, so `|| exit 0` let the command through with no judgment.
- **The judge: `printf | python3 …`.** A judge that exits without reading leaves printf a broken pipe. Where SIGPIPE is
  ignored (the full run's systemd unit), bash printed `printf: write error: Broken pipe`, a second line on a block message
  that must be one. `JRC` is the pipeline's status, the rightmost non-zero: a verdict (20, 21) still wins, and a judge that
  exits 0 leaves printf's 1 or 141, which is a failure and so a block.
- **The jq parse: `printf | jq`.** jq stops early on malformed JSON. That path fails open by design, so the only effect was
  the same stderr line.

## The fail-open, demonstrated

`pkill -f pytest` on line 1 of a two-line command, run against main's guard with SIGPIPE set by a helper
(`signal.signal(SIGPIPE, SIG_IGN | SIG_DFL)`, then exec). Counts are "let through / blocked":

| second line | SIGPIPE ignored | SIGPIPE default |
|---|---|---|
| 32 000 bytes | 0 / 10 | 0 / 10 |
| 60 000 bytes | 0 / 10 | 0 / 10 |
| 65 000 bytes | 0 / 10 | 3 / 7 |
| 66 000 bytes | 1 / 9 | 5 / 5 |
| 70 000 bytes | 8 / 2 | 5 / 5 |
| 100 000 bytes | **30 / 0** | **30 / 0** |

The same 100 000-byte command against this head is blocked 30/30 in both modes. A single-line command does not reproduce it:
GNU grep reads a whole line before it can match.

## The change

- The pre-filter is a here-string: `grep -Eq … <<<"$CMD"`, then `[ "$?" -eq 1 ] && exit 0`. Only grep's own status counts, and
  only "no match" (1) leaves. A grep error (2 and up) goes on to the judge (xreview r1).
  - One case still leaves unjudged: a here-string that cannot be set up also returns 1.
- The printfs into the judge and into jq send their own stderr to /dev/null. Only stderr changes; the comments now say that
  the status is the pipeline's.

## Red first

The suite's new cases run the guard through the helper. The helper is checked first: `/proc/<pid>/status` SigIgn has the
SIGPIPE bit for "ign" and not for "dfl".

| case (100 kB, two lines) | main | r1 head 84734a65 | this head |
|---|---|---|---|
| wide kill on line 1 blocked, SIGPIPE ign / dfl | red / red | pass | pass |
| early pre-filter match, judge reads all: stderr empty (ign) | red | pass | pass |
| pre-filter grep exits 2: wide kill goes to the judge, blocked | red | **red** | pass |
| judges that read nothing, exit 20 / 21 / 0 / 3, ign and dfl: block / allow / one-line block / one-line block | red (through the pre-filter) | pass | pass |
| 100 kB of malformed stdin: fails open, stderr empty (ign) | red | pass | pass |

- Suite: 163/12 at main, 174/1 with r1's guard, 175/0 at this head.
- `tests/perturb-wide-kill-epipe.sh` (by hand): baseline green, then 4 red, 0 still green, 0 not applied:
  - pre-filter a pipe again: 11 red;
  - pre-filter leaves on a grep error: 1 red;
  - judge's printf keeps its stderr: 4 red;
  - jq printf keeps its stderr: 1 red.

## Other guards

Every `printf … | grep -q` in `scripts/` was listed. The other hits feed short strings (names, pane captures, model lists) that
fit a pipe buffer, so printf finishes before grep can leave. The other hook gates feed the hook input only to jq, which reads it
all on valid JSON. Only this guard piped the unbounded command text into an early reader. The test-file shape `grep | head -1`
is row 1bc19222.

## Not covered

- Whether Claude Code starts hook commands with SIGPIPE default or ignored was not measured. Both are tested, and the
  fail-open happened under both.
- The cases depend on this platform's 64 KiB pipe and GNU grep's line reading. On a platform with bigger pipes or a grep that
  reads differently, they might pass without exercising the early close. The helper check proves the signal disposition,
  not the early close.
- A here-string that bash cannot set up (no temp storage) still exits 0 unjudged. No test makes that happen.
