# The frozen testing log is pinned byte for byte (tests/test-testing-log.sh)

Order: TOOLING-FRICTION row 2026-12-18 18:53 (the lead, 2026-12-21): four PRs (#504, #505, #506, #508) each appended a line to
`docs/TESTING-LOG.md` three days after it was frozen, conflicted with each other, and each needed a rebase and a re-stamp. The
suite's own header said it did not detect an append.

**What the suite pins now.** Besides the directory, the name rule, the freeze notice and the CLAUDE.md lines, the old log itself:
its line count (255) and its sha256 (`40c0401f…42aa`) as of 59595b7 (#508, 2026-12-18 19:00, the last append; unchanged since).
An appended entry, an edited line, a dropped line or a missing file fails the suite, and the message says where an entry belongs.
A PR that must change the old log for another reason updates both pins in the same diff and says why.

**Checks.** Red first on a copy: the old suite passed (7/7) on a copy of the docs with one entry appended. The new suite: 9/9 on
the tree. Perturbations, each on a copy of the docs (the real log is never written): one entry appended (2 FAIL: lines and
sha), one character changed in place (1 FAIL: sha), the last line dropped (2 FAIL), the log removed (3 FAIL, the notice too).

**Not covered.** That an entry in `docs/testing-log/` is read before a suite changes (CLAUDE.md: none yet). A rewrite of the
pins in the same PR as the change passes by design; review catches that.
