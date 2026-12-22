# tests/test-mailbox-follow.sh (new): scripts/lib/mailbox_follow.py, sen-watch's mailbox follow from a cursor

Source: TOOLING-FRICTION 9a9bf5b (2026-12-19 10:39). The lead's watch printed the mailbox lines at 10:39:11 and 10:40:23 but not those at 10:39:23 or 10:39:55. `agent-mail watch` (`tail -n0 -F`) starts at the end of the file, and watch-once.sh ends the watch on its first line. Every line appended before the next watch started was therefore never printed, whatever route raven used to deliver it.

**What it pins (19 checks, on a private mailbox):**
- First start: history is not replayed, and a line appended during the watch is printed with its prefix.
- **The bug:** three lines appended while no watch runs (one routed by wake, no_poke) are all printed by the next watch, in order, and not printed again by the one after.
- Replay:
  - a line before the cursor and within the replay window (default 600 s, watch-once's dedupe window) is printed again on the next start;
  - an older one is not.
- A line with no newline waits for its newline.
- The mailbox replaced or shortened, both between watches and during one, is read from its start.
- Terminal controls are removed, and a line over 4000 bytes is cut with `[cut]`.
- A backlog over the maximum gives one line naming the skipped count and how to read them, then the newest lines.
- An unwritable state still prints, with one stderr note.
- A mailbox created after the start is read from its first byte.
- Usage exits 22.
- sen-watch.sh runs the follower with its cursor in its state dir.
- test-sen-watch-lineatomic.sh: the `[agent-mail]` writer check now accepts the follower: one os.write per line, capped at 4000.
- test-watch-orphans.sh: the follower takes the place of the faked agent-mail in the "no orphans" checks (31/31).

**Red on main:** 13 of 19 fail.

**Mutants (on a copy): 6/6 red.**
- always start at the end;
- no replay;
- no backlog cap;
- a partial line printed;
- no re-read when the mailbox is replaced during a watch;
- no check that the offset still follows a newline (shortened and refilled between two polls).

**Neighbour suites:**
- sen-watch-lineatomic 47/47;
- seen-mark 8/8;
- check-fail 128/128;
- lanes 33/33;
- watch-once-dedupe 14/14.

**Not verified:**
- the live lead watch;
- a line lost in the pipe when the next watch starts more than the replay window later (stated in the follower's header);
- the kill-between-print-and-mark case (signals are ignored across the pair, as in emit_seen).
