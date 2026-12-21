# weekday-date guard: a weekday beside a date must be that date's weekday (2026-12-19)

**Order:** the lead, 2026-12-19 13:5x. A weekday+date pair in an order ('Mon 12-22'; 12-22 is a Tuesday) went out unchecked, and
the standing rule "check a weekday+date pair with cal" had no mechanism. Build `scripts/weekday-date-guard.sh`, a PreToolUse Bash
guard over the text of `raven send`, `agent-mail send`, `flow order|checkpoint|expect` and `ask add`, blocking when `date -d`
disagrees and naming the right weekday; hermetic tests with a stub `date`, red first, mutants. A guard path: the round cap is 3.
The wiring rides in this PR (owner's yes 2026-12-19 18:18, relayed by the lead): `hooks/hooks.json` gains its own PreToolUse
`Bash` entry, `bash "${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh"`, timeout 5 (seconds), after stamp-guard; CLAUDE.md's
hooks line names it.

**What it reads:** the whole command text of a Bash call that holds a trigger verb as a whole word (so a heredoc that writes the
message earlier in the same command is read too), for `<Weekday>[,] <MM-DD>` and `<Weekday>[,] <YYYY-MM-DD>`. The weekday is short
or long in ANY case (`mon`, `MON`, `Monday`), found case-blind and looked up lower-cased; the fix it suggests is written in the
usual case. The date ends at a token boundary: the next character is not a letter, digit, `_`, `-` or `/`, and not a `.` or `:`
followed by a letter or digit (so `Mon 12-22.`, `Mon 12-22:` and `**Mon 12-22**` are pairs; `Mon 12-22.patch`, `Mon 12-22-2025`,
`Mon 12-22/23`, `Mon 12-22:30` and `Mon 2026-12-22T10:00` are not, and are left alone). A bare MM-DD lies from 60 days before today
to 305 days after (orders name due days ahead and recent days behind); an explicit year is judged in that year. A day `date -d`
refuses (rc 1) that the calendar does not have (02-30) blocks; a shape that is no date (13-45) is left alone. Bypass:
`WEEKDAY_DATE_OK=1` leading the command, logged. Modes: `weekdayguard.mode` enforce (default) | warn | off, read with this host's
overlay.

**The cap:** at most 40 DISTINCT dates are asked of `date -d` per call. A repeated date is asked once and every pair on it is
judged from that answer, so repeats never count toward the cap. At the 41st distinct date the scan stops: a wrong pair from there
on is not judged (a stated escape), and if nothing before it was wrong the call passes with one note line naming how many pairs
were not checked.

**Fails open, always with one line** (`dreamteam weekday-date guard could not run (<why>): this call's weekday+date pairs were not
checked`, rc 0): an unreadable payload (not JSON, not an object), a Bash payload with no command, and a `date` that cannot answer:
missing or not executable, killed by a signal, past its 1 s per-call limit (its whole process group is killed, so nothing it
started lives on), past the 1.5 s budget for all date calls of the hook call, any exit other than 0 or 1, or rc 1 for a day that
does exist. Only a `date` that ran and named another weekday, or refused a day the calendar does not have, can block. The entry
fails open the same way when the decision cannot run.

**Time:** hooks.json gives the hook 5 s. The entry reads the payload for at most 1 s and gives the decision TERM at 2 s and KILL
0.5 s later, so its worst case ends by about 3.5 s (measured 3507 ms with stdin held open and a decision deaf to TERM), 1.5 s inside
the limit. The decision's date budget (1.5 s) normally ends it before the 2 s TERM. (Before round 1: 1 s + `timeout -k 1 3`, about
5 s, at the hook's ceiling: measured 5007 ms.)

**Not seen, by design (stated bounds):** a message sent by a helper whose own command line holds no trigger verb, or from a file
written by an earlier call. And the reverse: the whole command text is read once a trigger verb appears ANYWHERE in it, so a
command that only prints or greps a verb (`printf '%s\n' 'raven send example' 'Mon 12-22'`) has its other pairs judged too and
blocks on a wrong-looking one; the bypass is the way through. A lower-case English word that is also a short day name (`sat`,
`sun`, `wed`, `mon`) before a date shape is read as a weekday, the price of reading `mon 12-22` as a Monday.

**Suites:** `tests/test-weekday-date-guard.sh`, 91 checks. A stub `date` on PATH answers `date +%F` with the test's today
(`WDG_TODAY`, default 2026-12-19) and hands every other call to the real `date`, so weekdays are the real calendar's and the
year rule is the test's; `WDG_DATE_FAIL` makes it hang (with a child of its own), run slow, die by SIGKILL, or exit 1 or 3. Config,
log and every stub live in the suite's own temp dir, which is checked before anything is written (a failed mkdir or mktemp stops
the suite with rc 2 and one line); `CLAUDE_PLUGIN_ROOT` is unset so the suite tests its own tree.

- Red first: with no guard, 38 of 38 failed (the suite then had 38 checks).
- Negative controls: the right pair passes (`Tue 12-22`, `Tuesday 2026-12-22`, `Sun 12-20`, `tue 12-22`, `TUESDAY 2026-12-22`), a
  non-trigger command (`echo`, `flow show`), a verb inside a longer word (`myraven send`, `overflow order`, `ask adds`), a weekday
  with a time and no date, a day name inside a word or run into a date, a date inside a longer token (`.patch`, `.5`, `-2025`,
  `/23`, `:30`, `x`, `_a`), an explicit past year that is right (`Mon 2025-12-22`), a Read payload (silent).
- Year rule at its edges (stub clock): on 12-30 `Thu 01-01` blocks and `Fri 01-01` passes; on 01-02 `Thu 12-31` passes; on
  06-01 `Tue 12-22` passes, 60 days back (`Thu 04-02`) is this year and 61 days back (`Wed 04-01`) is next year's, so it blocks.
- The weekday comes from `date -d` (the stub records the call).
- Wiring: exactly one registration of the guard in the whole of `hooks/hooks.json`; it is under PreToolUse with matcher exactly
  `Bash`, type `command`, the command exactly `bash "${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh"`, a timeout of 4-10
  (seconds), and its group comes after stamp-guard's. A runtime check holds stdin open and puts a TERM-deaf `python3` on PATH and
  requires the entry to end in less than the wired timeout less 1 s, with rc 0 and one "could not run" line.
- Fail-open: with the decision file missing the entry passes with a "could not run" line. Python itself exits 2 when it cannot
  open its file, so the entry counts rc 2 as a block only with the guard's own message.

**Round 1 of the cross-model review (seven findings), each fixed red first.** The new suite against the 1b136e7 scripts: 66 passed,
32 FAIL lines (rc 1); at the fix: 91 passed, 0 failed.

1. A failed helper blocked a right pair ("no such day"). Now only a `date` that ran and refused a day the calendar does not have
   blocks; every other failure fails open with one line. Tests: no `date` on PATH, a hung `date` (and its child is gone after),
   a `date` killed by SIGKILL, rc 1 on a real day, rc 3, an unreadable `date +%F`, and a slow `date` that runs out the 1.5 s budget.
2. The suite and the mutant runner did not check their temp dir. Both now stop with rc 2 before writing anything. Tests: the
   suite runs itself with a TMPDIR that does not exist (rc 2, nothing created, its child stops right after the temp setup) and
   with a HOME whose `.cache` cannot be made; it runs the runner's setup alone (everything down to `# end of temp setup`) with a
   TMPDIR that does not exist. Shown by hand: the 1b136e7 suite with `TMPDIR=/nonexistent` tried `/bin/date`, `/cfg-*.json`,
   `/broken` (refused for a non-root user) and ran on to 42 passed, 6 failed; the fixed suite printed one line and exited 2.
3. Weekday case: chosen case-blind detection AND a lower-cased lookup (not a narrower contract), because a reader takes `mon
   12-22` for a Monday too; the bound it buys is written above. Tests both ways: `monday`, `MON`, `mOn` wrong pairs block; `tue
   12-22`, `TUESDAY 2026-12-22` pass; `they sat 12-22 minutes` blocks (the stated bound).
4. Token boundaries: as above, with tests each way, the review's `artifact Mon 12-22.patch; delivery Tue 2026-12-22` passing, and
   the whole-command bound pinned (`printf` of a verb blocks).
5. The cap counts distinct dates, and now says so. Tests: the 40th distinct date is checked; a wrong 41st distinct date passes
   with one note and `date -d` is asked exactly 40 times; 40 repeats of one date then a wrong pair on it blocks, with `date -d`
   asked once; a wrong pair first still blocks when 40 more follow.
6. A malformed payload now gives rc 0 and the one line the contract claims (also a JSON payload that is not an object). The
   test reads the stderr.
7. Wiring pinned as above; the entry's limits are now 1 s + `timeout -k 0.5 2`, with the runtime check.

**Mutants:** `tests/perturb-weekday-date-guard.sh` (by hand, not under run.sh): a BASELINE run first, then
57 mutants on a copy of the guard, its config reader, `hooks/hooks.json`, the suite and the runner. A mutant is RED only when the
suite exits 1 with a FAIL line; NOT APPLIED, SURVIVED and BROKEN are problems. Round 1 repointed M14, M23, M24, M25, M26 and M30 at
the new code and added M37-M57: any date failure read as no such day (M37), a refusal of a real day blocks (M38), a timed-out
date's process group left alive (M39), no today means a silent pass (M40), no date budget (M41), the entry's old 3 s + 1 s limits
(M42), the suite's and the runner's temp check gone (M43, M44), case-sensitive detection (M45), an un-normalised lookup (M46), any
non-digit ends the date (M47), a dot or colon always ends it (M48), cap 41 (M49), a repeated date asked again (M50), the cap
counting pairs (M51), the cap note dropped (M52), a silent malformed payload (M53), and the wiring as type `prompt` (M54), a command
that only echoes (M55), the entry moved before stamp-guard (M56) and registered twice (M57). Every anchor occurs exactly once at
the fix (a checker that reads the table and counts each anchor in its file; its positive control finds the 19 new or moved anchors
absent from the 1b136e7 files and the 36 old anchors present once there). Applied by hand to copies: M39, M44 and M56 each turn
the plain suite red (90 passed, 1 failed). Earlier runs: with the wiring, BASELINE 48/48, 36 of 36 RED; before the wiring, 46/46,
32 of 32 RED. One mutant survived the first run (removing `\b` after the day name): with `\s+` after it the `\b` was redundant,
so it was removed from the guard and the mutant repointed at the space rule (`\s+` to `\s*`), pinned by the "day name run into a
date" check.

**Live probe (by hand):** the entry run as a hook line runs it, under `sh -c 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/…"'`, with a
real payload: `raven send s 'Mon 12-22'` rc 2 with the message, `'Tue 12-22'` rc 0, `ls -la` rc 0; about 30 ms a call.
