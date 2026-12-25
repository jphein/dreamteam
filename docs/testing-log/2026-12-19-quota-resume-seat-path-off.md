# 2026-12-19: quota-resume seat path off by default, composer-positive typing (dreamteam #514)

Suite: `tests/test-quota-resume.sh`. Order: TOOLING-FRICTION 2026-12-18 19:14 (a faint box got a bare Enter), Sen 12-19 09:4x (#514 DO-NOT-MERGE twice, the seat path stays off).

Pins:
- The seat path types only into a positively identified composer: the frame rules enclose exactly one line, the cursor line, not shaped like a menu option; checked on the first look, before the text and before Enter. A faint menu, a menu-shaped line, a typed box and the real trust prompt get no key; a menu drawn in the gap gets no Enter (the text is already in the box and is left there).
- A faint box gets `continue`, the gap capture, then Enter; once per 30 min per pane; live_seats 0 types nothing. The quota comes from a fake HTTP endpoint through `QUOTA_RESUME_QUOTA_URL`.
- The path is OFF unless `QUOTA_RESUME_SEAT_TYPE` is exactly `1` (#514 round 3 item 3): unset, empty, `0`, `yes`, ` 1`, `1\n`, `1 ` each give no key and the whole off line `seat wall: the seat path is off (QUOTA_RESUME_SEAT_TYPE is not 1): not typed into`; the unit files name no such variable.

Mutants (all must go red): the faint box back to Enter; a typed box typed into; the retry back to 10 min; the URL setting ignored; the seat check skipped; each composer check dropped; the flag read as `.strip() == "1"`; the off wording shortened.

Not covered: the window from a capture to its send-keys (tmux cannot check and type in one step); a pane with both a seat footer and a pool block goes by the inherited pool path; live typing into a real pane (by hand, not under run.sh).
