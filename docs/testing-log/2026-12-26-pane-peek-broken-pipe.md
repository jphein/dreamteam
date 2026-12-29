# tests/test-pane-peek.sh: no pipeline ends in grep -q (2026-12-26)

**Order:** PR #737 (opened 12-26 PST), tests only. A gate on an unrelated PR failed 1 suite of 146 with "echo: write error: Broken pipe" and then "FAIL: no-helper fallback"; eight reruns at the same head were green. Finished by drain-gpu1 (Sen 12-27 17:15, finish register; Sen 12-29 01:38: red + mutants + own suites, then the cb12/cb13 train gate).

**Change (tests only):**
- The 22 assertions in tests/test-pane-peek.sh that piped `echo "$out"` into `grep -q` now read a here-string. `grep -q` exits at its first match, so a writer still writing gets SIGPIPE or EPIPE.
- New tests/test-pane-peek-race.sh has a static check that no pipeline ends in `grep -q`. It also runs the whole file with every write delayed 3 ms under strace, once with SIGPIPE ignored and once with it default, and skips where strace cannot trace.

**Checks (gpu1, main merged in cleanly):**
- At the head: test-pane-peek 40/0; test-pane-peek-race 3/0.
- The race suite against main's test-pane-peek.sh fails 0/3:
  - the static check (22 lines);
  - the forced race with SIGPIPE ignored: 36/4, with 4 broken-pipe lines;
  - the forced race with SIGPIPE default: 35/5.
- Mutant: one here-string put back as a pipeline (line 105). The static check goes red (2/1).

**Not covered:** other suites with the same pipe shape (only this file is checked); hosts without strace (the forced runs skip there).
