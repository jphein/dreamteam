# tests/test-pane-plain.sh: a sent prompt's echo is never the input box (2026-12-19)

**Order:** Sen 2026-12-18 16:0x (plan-62's pane read TYPED-NOT-SENT from a line already submitted and answered); PR #502
(12-19, lane morpheus-raven). Finished by drain-gpu1 (Sen 12-27 17:15, finish register, oldest first).

**Change:** scripts/lib/pane_plain.py treats a line drawn on the sent-prompt echo background (palette 237 in any spelling,
or truecolour 58;58;58) as the conversation's echo, never the input box: box_index() and hint_box() take the raw lines.
Every caller passes them: quota_resume.py, process(), busy(), and, after main was merged in (12-28), main's newer tasks()
and scripts/hearth/hearth_collect.py's wall_under_frame(), which still called box_index(wholes). Both swallow exceptions,
so the one-argument call made --tasks print the whole pane and made a wall under the frame read 'unknown'.

**Suite:** tests/test-pane-plain.sh's sent-echo, r1, r2 and r3 rows; tests/test-sweep-remote-compact.sh's fixtures.

**Checks (gpu1, main merged in, 66dbb6fd):** before the caller fix, pane-plain 166/11 (all eleven --tasks rows) and
hearth-feed 106/1 (`e059705e: a wall under the frame ... got 'unknown'`). After: pane-plain 177/0, hearth-feed 107/0,
sweep-remote-compact 54/0. The branch's test against main's pane_plain.py: 157/20, the echo rows red.

**Not covered:** a live pane on a newer Claude Code build whose echo background differs from palette 237.
