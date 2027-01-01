# lane-launch: a lane on familiar starts in the idle I/O class at nice 15 (2026-12-31)

**Suite:** `tests/test-lane-launch-idle-class.sh` (26 rows, new). Friction row 2026-12-31 07:06: a lane's Claude ran at I/O class none on familiar, and its reads stalled the NVMe until the lead set the class by hand.

**What it pins:** on familiar (short or full name) the launch line has `ionice -c3 nice -n 15` right before `claude`, for a fresh lane, a resumed one, and one with no mail name; on every other host, and for a caller that sets no HOST, the line is word for word what it was; with no `ionice` on PATH the lane still starts and one line says so. The line is also run, with a stand-in for Claude: it and its child read class idle and nice +15, and it keeps the pane's own pid. `lane-launch.sh` and `lane-relaunch.sh` both reach it.

**Red first:** 18 passed, 8 failed on the old library.

**Mutants:** 12 of 12 red, run by hand: every host, short name only, a prefix match, no nice, no ionice, another class, tools not checked, no note, never called, an unset HOST, the mail name lost, a launcher that never reaches it.

**Not covered:** whether the class changes anything on familiar's NVMe. The kernel honours it only under an I/O scheduler that reads it (mq-deadline, bfq); under `none` only nice is left. Read `/sys/block/<dev>/queue/scheduler` there. Pane teammates are started by the tmux server and get neither. The row also asked for the class in `lane-slice.sh name`; that is left out, since `launch()` discards that output.
