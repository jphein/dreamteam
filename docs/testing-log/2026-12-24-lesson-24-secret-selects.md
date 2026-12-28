# 2026-12-24: Fleet lesson 24, a SELECT on a config or secret table never prints a value

**Suite:** `tests/test-lessons.sh`.

**What it pins now:** lessons 1–24 are all numbered inside the Fleet lessons section (the `seq` goes to 24). Lesson 24
carries three phrases, each checked within the section only:
- the rule heading "A SELECT on a config or secret table never prints a value";
- "is not redaction" (truncating with `cut -c1-200` prints the start of the value);
- the dated mechanism line "*Mechanism:* none yet (2026-12-24)".

**Red first:** a new mutant, `delete lesson 24`, removes the lesson whole (heading, Why and the mechanism line), and
`lessons_ok` must go red on that copy. It does. The existing mutants are unchanged. Run: 60 passed, 0 failed.

**Not covered:** no guard enforces the rule yet. The candidate (a PreToolUse guard on `psql` and `docker exec … psql`
SELECT lists) is named in the lesson and has no suite. The test checks the wording, not lane behaviour.

**Source:** Sen 2026-12-24 16:40 item (3), relayed by the lead. TOOLING-FRICTION row 686f16a. The incident is realmwatch
Flow 754bc9ef (16:07, Immich `system_metadata`).
