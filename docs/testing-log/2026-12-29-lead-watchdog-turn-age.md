# lead-watchdog: turn age on an alive lead (#743)

**Suite:** `tests/test-lead-watchdog.sh` (eleven turn-age cases from 28f16e8, two more from 1b367bca).

**Why:** TOOLING-FRICTION 2026-12-18 13:21 (lead session liveness). The lead took no turn for 18 h while its process
stayed alive; its crons queued, its followers ended, and the watchdog said ok because the process table is its
instrument. The row asks the watchdog to measure output.

**Change:** when the recorded pane is alive (both ok branches: a running child, or a Claude as the pane's own process),
the watchdog also reads the mtime of the lead's transcript
(`$HOME/.claude/projects/<recorded cwd, non-alphanumerics as "-">/<recorded session id>.jsonl`). No new line for
`LEAD_STALL_MIN` minutes (default 45) inside `LEAD_STALL_WINDOW` (local hours, default 06-22) is a warn and one mail per
stall (the stalled mtime in `<state>/lead-stall.told`; a fresh line forgets it). Nothing is typed or relaunched. No
transcript, a symlink, or outside the window: ok as before.

**Pins:** the warn and its one mail; a second tick on the same stall mails nothing; a fresh line forgets the marker and a
new stall mails again; outside the window ok; `LEAD_STALL_MIN=90` keeps a 60-min-old line ok; a bad `LEAD_STALL_MIN`
falls back to 45 (a bad `LEAD_STALL_WINDOW` is not pinned); a dry run says the warn and
writes and mails nothing; no transcript ok (fails open). Added on 12-29 for two mutant survivors: the childless-Claude
branch warns on a stale transcript too, and a transcript that is a symlink is not read (ok).

**Red first:** main's script against the head suite: 237 passed, 6 failed (after the merge of main at c4e54fc7). Head:
245/0 (1b367bca, run gated by `|| exit 1` before its commit).

**Mutants:** red: the window check, the minutes fallback, the told marker written, the told marker forgotten, the dry
guard. Two survived the PR's suite (the symlink check dropped; the childless-Claude branch back to a plain ok), so
1b367bca pins both; then (12-29, scratch, each red against the 245-check suite): symlink allowed 244/1; second branch
plain ok 243/2 (its second failure, "shell pane not relaunched", passes at the head and was not chased); the cwd mapping
keeping dots 238/7.

**Reads (12-29):** oracle-700r4 MERGE-WITH-ROWS (8193463216: a window past midnight never fired; `LEAD_STALL_MIN=0`
warned every tick) and teamclaude-oracle-fg r1 MERGE-AFTER-FIXES (8193438687), two blocks reproduced: a failed mail was
lost for the whole stall (the marker was written whatever the mailer said) and an unwritable marker mailed on every
tick. Fixed: the marker is written first and taken back when the mail fails (`mail_rc` returns the mailer's status;
`tell` is unchanged for its other callers); an unwritable marker sends no mail and the warn line says so; LO > HI wraps
past midnight, LO = HI is never; `LEAD_STALL_MIN` under 1 is 45. Pins, red first: wrap holding / leaving out this
hour, the upper bound, the 06-22 default, MIN=0, a failing mailer (retried, not marked, said; then one mail once it
works), an unwritable marker (0 mails in 3 ticks, said). docs/CHECKS.md's lead-liveness row names the warn.
Known gaps, in the script's header (r1 findings 3, 5, 7): error or queue lines count as activity (the clock is the
file's mtime); a transcript never found leaves the check silently off; an idle night is mailed at the first tick
after the window opens.

**Not covered:** the tmux Enter nudge and the three-channel alert the friction row also asks for (left for the lead's
word: noisier and less reversible); a transcript on a cwd whose derived project dir differs from Claude Code's own rule
for some character class not exercised here (the suite's cwd is letters, digits, "/" and "-").

**Order:** Flow b185818d (drain-gpu1), Sen's standing drain order 13:27.
