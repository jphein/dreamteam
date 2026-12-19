# tests/test-sweep-remote-compact.sh and tests/test-pane-plain.sh: item 2 holds /compact for a busy or queued pane

**The order:** Flow 3010dc18, Sen 2026-12-18 15:3x. The sweep's item 2 sent /compact to panes that were mid-turn; one lane got three
in a day. PR 501.

**What changed:** `scripts/sweep-remote-compact.sh` holds a busy, queued, typed or box-less pane with a printed line
(`/compact held (busy)`) and writes no marker, so the first idle pass compacts it. It records every attempt BEFORE poke runs
(`tried-<lane>`): one send per 30 min whatever poke's exit. The 6 h hold after a confirmed send stays. The live marker dir held no
marker at all. The busy reader is `scripts/lib/pane_plain.py --busy`: the footer "esc to interrupt", or a present-progressive
spinner just above the frame. Past tense is idle.

**Checks:** test-sweep-remote-compact 26 (+12), test-pane-plain 98 (+9). Red on main a770123: 12 and 9. Green 24/24 and 98/98.
Perturbation on a copy (the attempt marker not written): 5 red. Also run: test-sen-watch-sweep-stderr 36, test-watch-orphans 31,
test-poke 27, test-pane-peek 40.

**Two controls (Sen 17:1x):** a frame holding only a sent-prompt echo (background 48;5;237) is held as `typed text in its box`
under this parser, and as `no input box` under dreamteam PR 502's reading (state none, `--typed` empty; a stub through
SRC_PLAIN). A copy whose catch-all state arm lets anything through fails the second (1 red).

**Not covered:** a real Claude Code pane; a spinner line more than 8 non-blank lines above the frame (read as idle).
