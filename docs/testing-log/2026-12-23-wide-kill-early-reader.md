# wide-kill guard: a reader that stops early neither fails the guard open nor adds a stderr line (2026-12-23)

**Suite:** `tests/test-wide-kill.sh` (`scripts/wide-kill-guard.sh`). Order: Flow row 1a2948f9 (12-24 12:00), found as a
1-of-160 red in a full run: `erroring judge → exit 2: … wide-kill-guard.sh: line 79: printf: write error: Broken pipe`.

## The red

The guard runs under `set -uo pipefail` and feeds the command text to three readers with `printf '%s' … | reader`.

- **The pre-filter (line 56): `printf | grep -Eq … || exit 0`. A fail-open.** `grep -q` exits at its first match. When the
  command is longer than a pipe buffer (64 KiB) and has more than one line, grep can match on line 1 and leave while printf is
  still writing. printf then fails: it dies of SIGPIPE (141) where the signal is default, or exits 1 with "write error" where
  it is ignored. Under pipefail the pipeline fails, so `|| exit 0` lets the command through without a judgment. A wide kill on
  line 1 of a heredoc over 64 KiB is allowed.
- **The judge (line 79): `printf | python3 …`.** A judge that exits without reading leaves printf a broken pipe. Where SIGPIPE
  is ignored (the full run's systemd unit), bash prints `printf: write error: Broken pipe`, a second line on a block message
  that must be one. The exit status is not affected: `JRC` is the judge's own, the rightmost failure.
- **The jq parse (line 52): `printf | jq`.** jq stops early on malformed JSON. That path fails open by design, so it only adds
  the same stderr line.

Why 1 of 11 runs: with a short command, printf has usually written everything into the pipe buffer before the stub judge exits.
A 100 kB command makes it certain.

## The change

- The pre-filter is a here-string, `grep -Eq … <<<"$CMD" || exit 0`, so only grep's status counts. No pipe, so no fork either.
- The printfs into the judge and into jq send their own stderr to /dev/null. What is judged is still the reader's status.

## Red first

New checks, each at main (main's guard, this suite):

| check | main | head |
|---|---|---|
| SIGPIPE ignored, 100 kB, judge exits unread: BLOCK with ONE line | red (2 lines) | pass |
| SIGPIPE ignored, 100 kB two lines, early grep match: stderr empty | red (line 56 write error) | pass |
| SIGPIPE ignored: wide kill on line 1 of 100 kB is blocked | red (exit 0) | pass |
| SIGPIPE default: wide kill on line 1 of 100 kB is blocked | red (exit 0) | pass |
| SIGPIPE ignored, 100 kB malformed stdin: fails open, stderr empty | added after; red under the jq mutant | pass |

- Suite at main with the new checks: 160 passed, 4 failed. At the head: 165 passed, 0 failed.
- `tests/perturb-wide-kill-epipe.sh` (new, by hand): baseline green first, then 3 red, 0 still green, 0 not applied:
  - the pre-filter is a pipe again: 3 red;
  - the judge's printf keeps its stderr: 1 red;
  - the jq printf keeps its stderr: 1 red.
- A single-line command does not reproduce the pre-filter case: grep reads a whole line before it can match. That is why the
  checks use two lines.

## Other guards

Every `printf … | grep -q` in `scripts/` was listed. The other hits feed short strings (names, pane captures, model lists)
that fit a pipe buffer, so printf has finished before grep can leave. The other hook gates feed the hook input only to jq,
which reads it all on valid JSON. Only this guard pipes the unbounded command text into an early reader. The test-file shape
`grep | head -1` is row 1bc19222.

## Not covered

- Whether Claude Code starts hook commands with SIGPIPE default or ignored was not measured. Both are tested, and the
  fail-open happened under both.
