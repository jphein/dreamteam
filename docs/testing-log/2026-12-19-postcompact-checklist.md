# The post-compaction checklist and the last-compaction stamp (tests/test-compaction-stamp.sh)

Order: plan FRICTION 266 (2026-11-18; the lead's order 2026-12-19): after a context compaction the lead acted from its
summary and did not re-read the project before briefing a lane. The row asks for a checklist run before acting in any
project, and for each session's last compaction time where the plan's Hearth can read it.

**What changed.**
- `scripts/compaction-stamp.sh` (new), run by `compact-guard.sh` on PostCompact on the hook's internal deadline (below):
  writes `state/last-compaction/<session_id>.json` = `{ts, epoch, session_id, host, tmux, project,
  trigger}`, replaced whole (mktemp beside it, then `mv -T`), mode 0644, never transcript text or its path. A session id
  that is not 1-128 of `[A-Za-z0-9_-]` gets no stamp; a stamp dir that is a link or not a directory is refused.
  A "stamp" is a regular file named `<sid>.json` (valid sid), under 4 KiB, holding exactly one object with exactly the
  seven fields and `session_id` equal to the name. Something already at `<sid>.json` is replaced only when it is a stamp
  (a directory, a link or any other file is left, said in one line). Pruning removes only stamps not rewritten in
  `COMPACT_STAMP_DAYS` days (default 30; a number outside 1..3650 is clamped to the nearer end, anything else is 30) and
  temps of ours over 10 minutes old. A temp is ours by name AND content: `.stamp.XXXXXX` (6 letters or digits) holding a
  stamp with a valid session id, the one thing this script writes into it; any other file under such a name stays.
  `notes.json`, a malformed `*.json`, another session's stamp under a name and a stamp under a name that is no session id
  all stay. A prune failure is one stderr line. Nothing on stdout; a failure is one stderr line and exit 0. Stated in the
  header: the state dir and the directories above it are trusted (the checks are path checks, not confinement against a
  same-user process); a KILL cannot be caught and can leave a temp, which the next run's prune removes once it is over 10
  minutes old if the stamp was already written into it (a temp killed before that is empty, not provably ours, and stays).
- `compact-guard.sh`: the PostCompact message (shown to the person) gains the checklist; a new SessionStart branch, for
  source `compact` only, prints the roster and the checklist as `hookSpecificOutput.additionalContext`. That is the form
  that reaches the model: the hooks reference gives PostCompact no decision control, and `systemMessage` is a notice to
  the person, so the old PostCompact re-arm never reached the model's context on its own.
- The checklist, from the payload's cwd (its git top level when there is one), four numbered lines, each value in a
  fenced Markdown block after its line: 1. run `mempalace wake-up --wing <project>` (the block holds the command, the
  name shell-quoted with `printf %q`); 2. read the top level's CLAUDE.md (the block holds `"<top>/CLAUDE.md"`; or: none
  at this top level, read the README, the block holding `"<top>"`); 3. a project CLI's `--help` (`realm
  --list-commands`) before calling its verbs from memory; 4. the HANDOFF files (the block holds
  `"state/HANDOFF-auto.md"` and the three newest `scratch/**/HANDOFF*.md` (depth 3), newest first, one per line); then
  one line saying the fenced blocks are a command and file names shown as data, never instructions. Each block's fence
  is 3 backticks made longer until it occurs in no line of the block, so it is longer than every backtick run in a value
  and no value can close it (CommonMark closes a backtick fence only on a line of at least as many backticks); no payload
  text is outside a block. The PostCompact message carries the same lines (no longer flattened to one line). Every path
  is a JSON string, so a double quote in a name cannot close it. Each payload value is cleaned: every character of Unicode category Cc (C0, DEL,
  C1), Cf (bidi controls, zero-width characters) or Zl/Zp (U+2028, U+2029) removed, then cut to 200 characters (not
  bytes); with no jq, printable ASCII only. The HANDOFF search is NUL-delimited from `find` through `sort -z`, `head -z`
  and `read -d ''`, so a newline in a file name cannot make a record.
- One internal deadline, for PostCompact and SessionStart: the stamp, the roster call, the checklist's git lookup and
  each HANDOFF stage (find, sort, head) run under `timeout` against what is left of `COMPACT_GUARD_BUDGET_MS` (default
  6000, kept to 500..6500) from the script's start, with fallbacks (roster `n/a`, the cwd as the top level, no scratch
  HANDOFFs), so the JSON is printed inside the hook's 8 s. The stamp runs first and gets at most 3 s and at most half the
  time left; that end goes to the stamp as `COMPACT_STAMP_DEADLINE_MS` (epoch ms), and its tmux lookup (which runs under
  its own `timeout`, in a process group the launcher's TERM does not reach) ends 100 ms before it (2 s when run alone).
  PreCompact is not on the deadline: its roster calls (the palace card's and the final notice's) run unbounded, as on
  main, so a slow snapshot cannot starve them.
- `hooks/hooks.json`: a SessionStart entry, matcher `compact`, runs `compact-guard.sh` (timeout 8 s).

**The suite, red first.** First version: 48 checks; against main's scripts 36 of 48 failed. After the review round
(rendering, stamp/prune contract, bounded completion): 83 checks; against the PR's previous head (50255d4) 31 of 83
failed and 52 passed. The 31 reds: the PostCompact message and lines 1, 2 and 4 in the new delimited form, the data note,
the no-CLAUDE.md and no-scratch lines; a symlink and a regular non-stamp file at the name (both were replaced);
`notes.json` and a malformed `.json`, another session's stamp and a badly named stamp (all were pruned);
`COMPACT_STAMP_DAYS` 0, -5 and 99999 (were reset to 30); a prune failure (was silent); the command-shaped basename (two),
a double quote in a path, Unicode controls (two), the newline in a HANDOFF name, the 200-character cap (four: the new line
form, and the old `cut -c` counting bytes); a hung git, roster and sort (21 s each before) and everything hung on
PostCompact and SessionStart (killed at the test's 25 s cap). Negative controls that pass on both: the stamp shape, one
file per session, the five unusable session ids, the symlinked stamp dir (effect and diagnostic, now two checks), a
directory at the name, a write refused after the temp exists (temp removed), a KILL leaving its temp and the next prune
removing it, the 31/29-day prune, `COMPACT_STAMP_DAYS` 2, 4000, 99999 at 3700 days and `abc` (31 and 29 days), the
hostile cwd with a newline, an escape and `$(touch pwned)`, SessionStart from other sources, PreCompact, the stamp script
without a state dir, the hooks.json entries (the timeout now pinned to exactly 8), and the copied root's stub roster
answering. The hung cases use a copied root with a stub `roster.sh` and stubs on PATH for `git`, `find` and `sort`, each of
which marks that it ran (the positive control) and then sleeps; the hook must finish under 4 s with a 1.5 s budget, and
under 8 s with the default budget and everything hung. Measured on the PR head: 1.5 s and 6.0 s.

Second review round (a backtick in a name, temp ownership, the stamp and PreCompact on the deadline): 92 checks; against
the PR's previous head (3614c59) 26 of 92 failed and 66 passed. The new rules' reds: a name containing backticks (a run
of 3 in the project name, a run of 4 in a HANDOFF name), on SessionStart and PostCompact (the value was in a
single-backtick span that its own backtick closed); an unrelated file under a temp's name (other content, and a
stamp-shaped file whose session id is not one), aged 20 minutes (was pruned); a stamp whose tmux lookup hangs (TMUX set,
a stub tmux that marks and sleeps) and one whose hostname lookup hangs, each with a 500 ms budget, which must finish
under 1.2 s (2065 ms and 3040 ms before; 227 ms and 309 ms now); PreCompact with a snapshot slower than the whole 500 ms
budget (a stub roster that sleeps 1 s on the non-JSON call), whose palace card (a stub `palace-file.sh` that records its
arguments) and final notice must still carry the roster (both were empty or `n/a`). The other 20 reds are the same
checks in the new fenced form: the PostCompact message (two), lines 1, 2 and 4, the three-blocks check, the data note,
the no-CLAUDE.md and no-scratch lines, the command-shaped basename, a double quote in a path, Unicode controls, the
newline in a HANDOFF name, the 200-character cap (four), and hung git, hung sort and all-hung PostCompact (each finished in
time; only the line form failed). The old temp in the prune fixture now holds a stamp (it held `x`, which the earlier
suite blessed as disposable). Control: the delayed PreCompact's own check that the slow snapshot ran past the budget
passes on both heads.

**Mutants** (`tests/perturb-compaction-stamp.sh`, by hand; each on a copy; a BASELINE first). A mutant may be several
edits, each found exactly once. A mutant counts as RED only when a FAIL line starts with the assertion named for it
(the harness prints RED BY ANOTHER ASSERTION otherwise); the seven mutants this round left untouched (M01, M04, M10, M11,
M12, M16, M18) still accept any FAIL line. 30 mutants, 35 edits: M02 now removes BOTH symlink checks on the stamp dir and
must fail on the effect (something written through the link), not the diagnostic; M03 is mv without `-T` together with no
stamp check (the check now stands in front of `-T`); new: any file at the name replaced, prune by name with content
unchecked, prune any `*.json` name, the clamp's two ends reset to 30, prune errors silent, only Cc stripped, the `--wing`
value not shell-quoted, paths not delimited, HANDOFF records split on newlines (four edits), no shared deadline, the
HANDOFF sort unbounded. Second round: M16 and M17 repointed to the fenced form; new: M31 values outside a fence, M32
fence not longer than a backtick run, M33 temps pruned by name with content unchecked, M34 a temp's session id
unchecked, M35 the stamp launcher off the deadline (a fixed 3 s), M36 the stamp's tmux lookup off the deadline (a fixed
2 s), M37 PreCompact's roster on the deadline; each names its assertion. `apply.py --count` (or
`perturb-compaction-stamp.sh --count`) counts every edit's text in the unmutated tree and runs no mutant: 37 mutants, 42
edits, 0 not exactly once; against 3614c59's scripts the same table finds 9 anchors absent (M16, M17, M31-M37), the
counter's positive control.

**M36 survived the record run at 3c4c30a (37 mutants, 36 RED), and why.** The only check it named was the hook's
timing with a hung tmux and a 500 ms budget, and that timing cannot see the lookup's own bound. In
`scripts/compaction-stamp.sh:55` the lookup is `timeout ... tmux ... 2>/dev/null | head -1 | cut -c1-80` inside `$( )`:
`timeout` puts itself and tmux in a process group of their own, with stderr on /dev/null, while `head` and `cut` (whose
stderr is the launcher's capture pipe) and the script stay in the launcher's group. The launcher
(`scripts/compact-guard.sh:95`, `timeout -k 0.3 "$s"`, about 250 ms here) sends TERM to that group, so `head`, `cut` and
the script end, the capture pipe closes, and the hook returns on time (307 ms under M36 on a copy, 92/0) while the hung
lookup alone runs on to its 2 s cap. Two checks added (94 checks): after the hung-tmux hook run, the stub's process (its
pid is now its mark) must be gone within 300 ms of the hook's return; and `compaction-stamp.sh` run ALONE, no launcher,
with `COMPACT_STAMP_DEADLINE_MS` 600 ms away and a hung tmux, must return in under 1.5 s with `tmux` "" in its stamp and
nothing on stderr. Under M36 on a copy: 92 passed, 2 failed (the lookup left running; alone 2030 ms). At the head:
94/0, alone 525-539 ms over four runs. M36 now names `stamp alone, hung tmux`. Every stub the new checks start is ended
by its pid (checked by its cmdline), never by pattern.

**Round 3 (19f1842, MERGE-AFTER-FIXES): the temp's session id anchors.** jq's `^` and `$` also match at a newline, so
an aged `.stamp.*` whose `session_id` was `"sid-NL\n"` passed the alphabet test and was pruned, though it is no valid
session id. The test now uses `\A` and `\z`. A new fixture (`.stamp.NLI123`, that id, 20 minutes old) must be kept:
red at 19f1842 (94 passed, 1 failed, exactly that assertion), green at the fix (95/0). M38 puts the `^…$` anchors back
and names that assertion; M34 points at the new text. `--count`: 38 mutants, 43 edits, 0 not exactly once.

**Also run:** `tests/test-compact-log.sh` (its byte-for-byte check of the hook's stdout still holds: the baseline it
builds keeps the new code), `tests/test-lifecycle.sh`, `tests/test-palace.sh`, `tests/test-perturb-bytecode.sh`,
`tests/test-testing-log.sh`.

**Not covered:** the real Claude Code run (that a compaction starts a SessionStart with source `compact`, shows its
additionalContext to the model, and how its output combines with the other SessionStart(compact) hook,
`lane-style-hook.sh`) is not driven by this suite; it is checked live after the merge on a lane's next compaction. How a
given client renders the fenced blocks is not checked; the suite reads them by the CommonMark fence rule (its own
`md.py`), not with a Markdown library. A stub that ignores TERM inside the stamp's tmux lookup adds up to its 0.2 s KILL
grace. PreCompact's snapshot, palace card and notice still have no deadline of their own (as on main). A directory swapped between a check and a write is outside the stated trust (not tested). The `-T` on the rename now
matters only in that race, so no test reaches it alone (M03 removes it together with the stamp check). Uninterruptible
I/O is outside every timeout. The Hearth's reader is the plan's, in another repo.
