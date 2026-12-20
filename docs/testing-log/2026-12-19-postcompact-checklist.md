# The post-compaction checklist and the last-compaction stamp (tests/test-compaction-stamp.sh)

Order: plan FRICTION 266 (2026-11-18; the lead's order 2026-12-19): after a context compaction the lead acted from its
summary and did not re-read the project before briefing a lane. The row asks for a checklist run before acting in any
project, and for each session's last compaction time where the plan's Hearth can read it.

**What changed.**
- `scripts/compaction-stamp.sh` (new), run by `compact-guard.sh` on PostCompact under the same 3 s deadline as the
  compaction log: writes `state/last-compaction/<session_id>.json` = `{ts, epoch, session_id, host, tmux, project,
  trigger}`, replaced whole (mktemp beside it, then `mv -T`), mode 0644, never transcript text or its path. A session id
  that is not 1-128 of `[A-Za-z0-9_-]` gets no stamp; a stamp dir that is a link or not a directory is refused; a stamp
  not rewritten in `COMPACT_STAMP_DAYS` (default 30) days and a temp file a KILL left (over 10 minutes old) are pruned.
  Nothing on stdout; a failure is one stderr line and exit 0.
- `compact-guard.sh`: the PostCompact message (shown to the person) gains the four checklist lines; a new
  SessionStart branch, for source `compact` only, prints the roster and the checklist as
  `hookSpecificOutput.additionalContext`. That is the form that reaches the model: the hooks reference gives PostCompact
  no decision control, and `systemMessage` is a notice to the person, so the old PostCompact re-arm never reached the
  model's context on its own.
- The checklist, from the payload's cwd (its git top level when there is one): 1. `mempalace wake-up --wing <project>`;
  2. read `<top>/CLAUDE.md` (or: none there, read the README); 3. a project CLI's `--help` (`realm --list-commands`)
  before calling its verbs from memory; 4. the HANDOFF: `state/HANDOFF-auto.md` and the three newest
  `scratch/**/HANDOFF*.md` (depth 3, 2 s deadline), newest first. Payload text is stripped of control characters and
  capped at 200 characters per value.
- `hooks/hooks.json`: a SessionStart entry, matcher `compact`, runs `compact-guard.sh` (timeout 8 s).

**The suite (new, 48 checks), red first:** against main's scripts 36 of 48 failed; the 12 that passed on main are the
negative controls (no transcript path in a stamp, SessionStart from startup/resume/clear/no source prints nothing,
PreCompact writes no stamp, the 29-day boundary keeps a stamp, the PostCompact wiring, a valid message). It pins: the
stamp's path, seven fields, values, epoch, offset and mode; one file per session, replaced on the next compaction;
five unusable session ids (`../../escape`, a slash, a newline, empty, 129 characters) write nothing anywhere; a
symlinked stamp dir is refused and nothing goes through it; a directory at the stamp's name is refused with no temp left;
a symlink at the name is replaced and its target untouched; pruning at 31 days, kept at 29, `COMPACT_STAMP_DAYS=2`, other
files kept, old and new temps; the PostCompact message carries the roster, the snapshot and all four lines; the
SessionStart context has exactly four numbered lines, the top level's name and CLAUDE.md (cwd in a subdirectory), the
README fallback, the HANDOFF order; a cwd with a newline, an escape and `$(touch pwned)` still gives four lines and runs
nothing; the stamp script alone with no state dir; the hooks.json entry and its timeout in seconds.

**Mutants** (`tests/perturb-compaction-stamp.sh`, by hand; each on a copy; a BASELINE first): 18 mutants, 18 RED,
problems 0: any session id; a symlinked stamp dir used (also caught by the not-a-directory check after it); mv without
`-T`; mode left at 0600; no prune; prune a day early; `COMPACT_STAMP_DAYS` ignored; old temps kept; a temp left on a
refused write; no stamp on PostCompact; SessionStart from any source; the checklist as a systemMessage only; the cwd
instead of the git top level; control characters kept; HANDOFFs oldest first; no checklist for the person; no CLAUDE.md
fallback; the hooks.json matcher not `compact`.

**Also run:** `tests/test-compact-log.sh` (its byte-for-byte check of the hook's stdout still holds: the baseline it
builds keeps the new code), `tests/test-lifecycle.sh`, `tests/test-palace.sh`.

**Not covered:** the real Claude Code run (that a compaction starts a SessionStart with source `compact` and shows its
additionalContext to the model) is not driven by this suite; it is checked live after the merge on a lane's next
compaction. A hung stamp script under the 3 s deadline is not driven (the launcher is the compaction log's, which its
suite drives). The Hearth's reader is the plan's, in another repo.
