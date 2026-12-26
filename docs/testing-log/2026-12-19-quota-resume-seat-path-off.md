# 2026-12-19: quota-resume seat path, composer-positive typing, on by default since 2026-12-26 (dreamteam #514)

Suite: `tests/test-quota-resume.sh`. Order: TOOLING-FRICTION 2026-12-18 19:14 (a faint box got a bare Enter), Sen 12-19 09:4x (#514 DO-NOT-MERGE twice, the seat path shipped off), Sen 12-26 01:4x (#514 Oracle r1 medium 1: off, no seat-walled lane resumed, so the path is on by default).

Pins:
- The seat path types only into a positively identified composer: the frame rules enclose exactly one line, the cursor line, not shaped like a menu option; checked on the first look, before the text and before Enter. A faint menu, a menu-shaped line, a typed box and the real trust prompt get no key; a menu drawn in the gap gets no Enter (the text is already in the box and is left there).
- A faint box gets `continue`, the gap capture, then Enter; once per 30 min per pane; live_seats 0 types nothing. The quota comes from a fake HTTP endpoint through `QUOTA_RESUME_QUOTA_URL`.
- The path is ON by default (Sen 2026-12-26 01:4x, superseding the 12-19 off): unset, empty, `1`, `yes`, `off`, ` 0`, `0\n`, `0 ` each type `continue` and Enter; only `QUOTA_RESUME_SEAT_TYPE` exactly `0` gives no key and the whole off line `seat wall: the seat path is off (QUOTA_RESUME_SEAT_TYPE is 0): not typed into`; the unit files name no such variable.

Mutants (all must go red): the faint box back to Enter; a typed box typed into; the retry back to 10 min; the URL setting ignored; the seat check skipped; each composer check dropped; the switch read as `.strip() != "0"`; the default turned back off; the off wording shortened.

Not covered: the window from a capture to its send-keys (tmux cannot check and type in one step); a refused gap check or Enter leaves `continue` in the box, and later runs see a typed box and send no key (main pressed Enter on the next run; Flow 0f601dbe); a pane with both a seat footer and a pool block goes by the inherited pool path; live typing into a real pane (by hand, not under run.sh).
