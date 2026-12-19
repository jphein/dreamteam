# weekday-date guard: a weekday beside a date must be that date's weekday (2026-12-19)

**Order:** the lead, 2026-12-19 13:5x. A weekday+date pair in an order ('Mon 12-22'; 12-22 is a Tuesday) went out unchecked, and
the standing rule "check a weekday+date pair with cal" had no mechanism. Build `scripts/weekday-date-guard.sh`, a PreToolUse Bash
guard over the text of `raven send`, `agent-mail send`, `flow order|checkpoint|expect` and `ask add`, blocking when `date -d`
disagrees and naming the right weekday; hermetic tests with a stub `date`, red first, mutants. A guard path: the round cap is 3.
The `hooks/hooks.json` entry follows the lead's stamp, so this PR ships the guard and its tests only.

**What it reads:** the whole command text of a Bash call that holds a trigger verb as a whole word (so a heredoc that writes the
message earlier in the same command is read too), for `<Weekday>[,] <MM-DD>` and `<Weekday>[,] <YYYY-MM-DD>`, Weekday capitalised,
short or long. A bare MM-DD lies from 60 days before today to 305 days after (orders name due days ahead and recent days
behind); an explicit year is judged in that year. A day `date -d` cannot read (02-30) blocks; a shape that is no date (13-45) is
left alone. Bypass: `WEEKDAY_DATE_OK=1` leading the command, logged. Modes: `weekdayguard.mode` enforce (default) | warn | off,
read with this host's overlay. It fails open, with one line, when its decision cannot run: it is a correctness speed bump.

**Not seen, by design:** a message sent by a helper whose own command line holds no trigger verb, or from a file written by an
earlier call.

**Suites:** `tests/test-weekday-date-guard.sh`, 46 checks. A stub `date` on PATH answers `date +%F` with the test's today
(`WDG_TODAY`, default 2026-12-19) and hands every other call to the real `date`, so weekdays are the real calendar's and the
year rule is the test's. Config and log are temp files; `CLAUDE_PLUGIN_ROOT` is unset so the suite tests its own tree.

- Red first: with no guard, 38 of 38 failed (the suite then had 38 checks).
- Negative controls: the right pair passes (`Tue 12-22`, `Tuesday 2026-12-22`, `Sun 12-20`), a non-trigger command (`echo`,
  `flow show`), a verb inside a longer word (`myraven send`, `overflow order`, `ask adds`), a weekday with a time and no date,
  a lower-case word, a day name inside a word or run into a date, an explicit past year that is right (`Mon 2025-12-22`), a Read
  payload, a malformed payload.
- Year rule at its edges (stub clock): on 12-30 `Thu 01-01` blocks and `Fri 01-01` passes; on 01-02 `Thu 12-31` passes; on
  06-01 `Tue 12-22` passes, 60 days back (`Thu 04-02`) is this year and 61 days back (`Wed 04-01`) is next year's, so it blocks.
- The weekday comes from `date -d` (the stub records the call).
- Fail-open: with the decision file missing the entry passes with a "could not run" line. Python itself exits 2 when it cannot
  open its file, so the entry counts rc 2 as a block only with the guard's own message.

**Mutants:** `tests/perturb-weekday-date-guard.sh` (by hand): a BASELINE run first, then 32 mutants on a copy of the guard, its
config reader and the suite. A mutant is RED only when the suite exits 1 with a FAIL line; NOT APPLIED, SURVIVED and BROKEN are
problems. Result: BASELINE 46/46, 32 mutants, 32 RED, problems=0. One mutant survived the first run (removing `\b` after the day
name): with `\s+` after it the `\b` was redundant, so it was removed from the guard and the mutant repointed at the space rule
(`\s+` to `\s*`), pinned by the "day name run into a date" check.

**Live probe (by hand):** the entry run as a hook line runs it, under `sh -c 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/…"'`, with a
real payload: `raven send s 'Mon 12-22'` rc 2 with the message, `'Tue 12-22'` rc 0, `ls -la` rc 0; about 30 ms a call.
