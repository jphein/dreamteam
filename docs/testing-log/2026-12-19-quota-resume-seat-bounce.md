# tests/test-quota-resume.sh: a bounced Enter on the faint line switches to the typed path

Source: TOOLING-FRICTION row 2026-12-18 19:14 PST (quota_resume.py, open, due 2026-12-22). A lane sat on Claude Code's
per-seat notice ("Usage limit reached · limit resets 10pm") while the proxy read live_seats 6. The host's
quota_resume log shows one try: `19:13:31 bounced %2 (claude): seat wall, Enter pressed on the line in its box, the
notice is still up after 5 s`. A lead typed "continue" by hand at 19:14 and the lane went straight on.

Every resume in the logs (8 on one host since 12-08, 2 on the other) used "continue typed" or Enter on the faint
line. The one try that bounced was Enter on the faint line, on the newest Claude Code build in use there. A typed
line resumed that pane a minute later.

**What changed (scripts/quota_resume.py, seat_wall):**
- When Enter on the faint line bounces, the pane is marked (`_seatbounce:<pane>`, kept 1 h). The next try comes
  after 2 min (`SEAT_BOUNCE_RETRY`), not 10, and types "continue" over the faint line. It then waits the gap, looks
  at the box again and presses Enter: the same path an empty box takes.
- The short wait applies only straight after that Enter bounced. A typed-over try that bounces too waits the full
  10 min.
- The mark is cleared when the pane resumes, so the next wall gets Enter on its faint line again.
- A seat notice on a pane whose input box cannot be read (pane_plain: `none`) is now named in the CHECK line
  ("no input box read on screen: not typed into"). Before, it was skipped in silence. The header says every walled
  pane is named.

**What it pins (12 new checks; the suite is 208/208):**
- A bounce of Enter on the faint line: one key, the line says "next try in 2 min", and the mark is written.
- Within 2 min: no key, and the line says when the next try is.
- After 2 min: `-l continue …` then Enter, and the line says "continue typed over the faint line (Enter on it
  bounced), resumed".
- The resume clears the mark.
- If the typed text never lands, no Enter follows.
- A typed-over try that bounces waits 10 min. At 2 min there is no key; at 10 min it is tried again.
- A frameless box under the notice reads as `none`, and the pane is named with no key sent.
- The existing "once per 10 min" pins still hold. They now go through the typed path, the one the 10-min rule
  governs after a bounce.

**Red first:** with main's quota_resume.py, the new suite fails 7 checks.

**Mutants (all on a copy of the tree, one at a time): 6/6 red.**
- always Enter: 6 red;
- no short retry: 5 red;
- a `none` box skipped in silence: 1 red;
- the mark kept after a resume: 1 red;
- the short wait after a typed-over bounce: 1 red;
- the mark pruned at once: 6 red.

**Not verified:**
- That Enter on the faint line fails on that Claude Code build every time. One bounce is the whole record; seat
  affinity could also explain it.
- The read-back that decides "resumed" compares the box state. After a typed try that bounced, the box shows the
  typed text faint, which reads as changed, so that try can be logged "resumed" when it was not. This is older than
  this change and is not changed here.
- The 6 runs before 19:13 that typed nothing are not explained. The host's log names no try before 19:13. The
  `none` branch was silent then; it is named now.
