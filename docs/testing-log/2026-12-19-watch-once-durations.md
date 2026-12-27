# tests/test-watch-once-dedupe.sh (5 cases added): watch-once ignores durations when it compares check-fail lines

Source: the TOOLING-FRICTION row of 2026-12-19 09:53. The quota-resume warn line counted down, so the 10-min identical-line dedupe never matched and woke the lead every 2 min.

**Scope:** `[check-fail]` lines only, after main's `[sweep]` key fold. Main's rows 25 and 26 pin that another source's age or countdown stays a new line (an agent-mail wait, typed text), and row 50 adds one for a duration.

**Pins (62 checks, 5 new):**
- 46: a check-fail line that differs only in its minutes is skipped.
- 47: seconds, hours and unspaced forms (`412 s`, `2h`, `30s`) count as durations.
- 48: counts are not durations (`22 steps`, `3 hosts`); each change is printed.
- 49: the same countdown about another lane is printed.
- 50: another source's duration (`waits 412 s` → `300 s` on an agent-mail line) is printed both times.

**12-19 (the first head, 2414035):** red on main 16/18; fixed 18/18; 4/4 mutants red.

**12-26 (main 1340e77 merged in):**
- **The merge, 5255f5f:** this branch's fold applied to main's key for every source fails 4 of 61. Main's 25 and 26 fail, and this branch's rows collide with main's own rows 13 and 14.
- **Red, bdf830e:** the rows renumbered to 46-50 on their own state dirs and markers. 3 FAIL: 25, 26, 50.
- **Fix, bf8166d:** the fold for `[check-fail]` lines only. 62 passed, 0 failed. With main's `watch-once.sh`: 2 FAIL (46, 47).
- The other watch-once test files: agents-pane 11/0, host-mute 55/0, notes 19/0.
- shellcheck `-S warning` (memory-capped): clean.

**Not verified:** the live lead watch after deploy.
