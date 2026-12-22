# tests/test-watch-once-dedupe.sh (4 cases added): watch-once ignores durations when it compares lines

Source: TOOLING-FRICTION row of 2026-12-19 09:53 (the quota-resume warn line counted down, so the 10-min identical-line dedupe never matched and woke the lead every 2 min).

**Pins (18 checks, 4 new):**
- 13: a line that differs only in its minutes is skipped.
- 14: seconds, hours and unspaced forms (`412 s`, `2h`, `30s`) count as durations.
- 15: counts are not durations (`22 steps`, `3 hosts`); each change is printed.
- 16: the same countdown about another pane is printed.

**Red on main:** 16/18, cases 13 and 14 fail. **Fix:** 18/18.

**Mutants (on a copy): 4/4 red.**
- single-letter units dropped;
- no word boundary;
- every number normalised;
- no normalising.

shellcheck `-S warning`: clean.

**Not verified:** the live lead watch after deploy.
