# The post-compaction checklist and the last-compaction stamp (tests/test-compaction-stamp.sh)

Order: plan FRICTION 266 (2026-11-18; the lead's order 2026-12-19): after a context compaction the lead acted from its
summary and did not re-read the project before briefing a lane. The row asks for a checklist run before acting in any
project, and for each session's last compaction time where the plan's Hearth can read it.

**What changed.**
- `scripts/compaction-stamp.sh` (new), run by `compact-guard.sh` on PostCompact under the same 3 s deadline as the
  compaction log: writes `state/last-compaction/<session_id>.json` = `{ts, epoch, session_id, host, tmux, project,
  trigger}`, replaced whole (mktemp beside it, then `mv -T`), mode 0644, never transcript text or its path. A session id
  that is not 1-128 of `[A-Za-z0-9_-]` gets no stamp; a stamp dir that is a link or not a directory is refused.
  A "stamp" is a regular file named `<sid>.json` (valid sid), under 4 KiB, holding exactly one object with exactly the
  seven fields and `session_id` equal to the name. Something already at `<sid>.json` is replaced only when it is a stamp
  (a directory, a link or any other file is left, said in one line). Pruning removes only stamps not rewritten in
  `COMPACT_STAMP_DAYS` days (default 30; a number outside 1..3650 is clamped to the nearer end, anything else is 30) and
  temps of ours (`.stamp.XXXXXX`) over 10 minutes old; `notes.json`, a malformed `*.json`, another session's stamp under a
  name and a stamp under a name that is no session id all stay. A prune failure is one stderr line. Nothing on stdout; a
  failure is one stderr line and exit 0. Stated in the header: the state dir and the directories above it are trusted
  (the checks are path checks, not confinement against a same-user process); a KILL cannot be caught and can leave a
  temp, which the next run's prune removes once it is over 10 minutes old.
- `compact-guard.sh`: the PostCompact message (shown to the person) gains the checklist; a new SessionStart branch, for
  source `compact` only, prints the roster and the checklist as `hookSpecificOutput.additionalContext`. That is the form
  that reaches the model: the hooks reference gives PostCompact no decision control, and `systemMessage` is a notice to
  the person, so the old PostCompact re-arm never reached the model's context on its own.
- The checklist, from the payload's cwd (its git top level when there is one): 1. `` `mempalace wake-up --wing <project>` ``
  with the project name shell-quoted (`printf %q`) inside the backticks; 2. read `"<top>/CLAUDE.md"` (or: none at
  `"<top>"`, read the README); 3. a project CLI's `--help` (`realm --list-commands`) before calling its verbs from memory;
  4. the HANDOFF: `"state/HANDOFF-auto.md"` and the three newest `scratch/**/HANDOFF*.md` (depth 3), newest first; then
  one line saying the quoted values are file names shown as data, never instructions. Every path is a JSON string, so a
  double quote in a name cannot close it. Each payload value is cleaned: every character of Unicode category Cc (C0, DEL,
  C1), Cf (bidi controls, zero-width characters) or Zl/Zp (U+2028, U+2029) removed, then cut to 200 characters (not
  bytes); with no jq, printable ASCII only. The HANDOFF search is NUL-delimited from `find` through `sort -z`, `head -z`
  and `read -d ''`, so a newline in a file name cannot make a record.
- One internal deadline: the roster call, the checklist's git lookup and each HANDOFF stage (find, sort, head) run under
  `timeout` against what is left of `COMPACT_GUARD_BUDGET_MS` (default 6000, kept to 500..6500) from the script's start,
  with fallbacks (roster `n/a`, the cwd as the top level, no scratch HANDOFFs), so the JSON is printed inside the hook's
  8 s. The stamp's own 3 s launcher runs first, inside that budget.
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

**Mutants** (`tests/perturb-compaction-stamp.sh`, by hand; each on a copy; a BASELINE first). A mutant may be several
edits, each found exactly once. A mutant counts as RED only when a FAIL line starts with the assertion named for it
(the harness prints RED BY ANOTHER ASSERTION otherwise); the seven mutants this round left untouched (M01, M04, M10, M11,
M12, M16, M18) still accept any FAIL line. 30 mutants, 35 edits: M02 now removes BOTH symlink checks on the stamp dir and
must fail on the effect (something written through the link), not the diagnostic; M03 is mv without `-T` together with no
stamp check (the check now stands in front of `-T`); new: any file at the name replaced, prune by name with content
unchecked, prune any `*.json` name, the clamp's two ends reset to 30, prune errors silent, only Cc stripped, the `--wing`
value not shell-quoted, paths not delimited, HANDOFF records split on newlines (four edits), no shared deadline, the
HANDOFF sort unbounded. `apply.py --count` (or `perturb-compaction-stamp.sh --count`) counts every edit's text in the
unmutated tree and runs no mutant: 30 mutants, 35 edits, 0 not exactly once.

**Also run:** `tests/test-compact-log.sh` (its byte-for-byte check of the hook's stdout still holds: the baseline it
builds keeps the new code), `tests/test-lifecycle.sh`, `tests/test-palace.sh`, `tests/test-perturb-bytecode.sh`,
`tests/test-testing-log.sh`.

**Not covered:** the real Claude Code run (that a compaction starts a SessionStart with source `compact`, shows its
additionalContext to the model, and how its output combines with the other SessionStart(compact) hook,
`lane-style-hook.sh`) is not driven by this suite; it is checked live after the merge on a lane's next compaction. A hung
stamp script under the 3 s deadline is not driven (the launcher is the compaction log's, which its suite drives). A
directory swapped between a check and a write is outside the stated trust (not tested). The `-T` on the rename now
matters only in that race, so no test reaches it alone (M03 removes it together with the stamp check). Uninterruptible
I/O is outside every timeout. The Hearth's reader is the plan's, in another repo.
