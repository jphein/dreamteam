# pane_plain.py: `empty` only when the whole box is blank and nothing but the footer follows it (2026-12-30)

**Suite:** `tests/test-pane-plain.sh`, rows "row A" and "row B". Friction row of 2026-12-27 05:35 (rows A and B of the third review of #497).

**What it pins:** a caller presses Enter on an `empty` box, so `empty` must mean that Enter submits nothing.
- Row A: a draft whose first line is blank reads `typed`, with its text; faint text alone on a later line reads `ghost`; a box of blank lines (no-break spaces too) stays `empty`, and so does one with only the echo of a sent prompt above the bare prompt line.
- Row B: an old empty box above another program's prompt (`[Y/n]`, a password, a shell) reads `none`. A footer line is one indented by two spaces: measured on 28 panes with a box, on two hosts, with no exception. One older fixture (r1 #4) had a prompt-looking line at column 0 under the frame and expected `empty`; it now expects `none`, and the same fixture without that line still expects `empty`.

**Mutants:** E1 to E10 in `tests/mutants-pane-plain-tasks.py`, run by `tests/perturb-pane-plain-tasks.sh`.

**Not covered:** another program's prompt that is itself indented by two spaces or more still passes as a footer. An `empty` box drawn by a terminal that wraps a footer line to column 0 reads `none`: no Enter, the safe side.
