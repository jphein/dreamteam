# pr-merge.sh: every gated merge names its rc and suite (2026-12-27)

**Suites:** `tests/test-pr-merge-gate-line.sh` (new), `tests/test-pr-merge-stamp.sh`, `tests/test-pr-tools.sh`,
`tests/test-pr-merge-local-gate.sh`, `tests/test-cascade-local-gate.sh`.
**Mutants:** `tests/perturb-pr-merge.sh` (M39-M58 new or rewritten). Order: Flow row fb20a266 (Sen, 2026-12-12 and
2026-12-27 15:52).

## What happened

ubox0#248 merged with one suite red. The PR said so, but no row tracked it. Since 2026-12-25 a sensitive PR needed
`--gate-rc 0 --suite` with `--gated-sha`; any other PR could merge on `--gated-sha` alone, saying nothing.

Reading results out of gate comments was measured first and dropped: 154 gate comments in six repos held 143 lines with
a non-zero failure count, nearly all of them red-first runs and perturbations.

## The change

- `--gated-sha` without both `--gate-rc 0` and `--suite <cmd>` is exit 2 before any API call, on every PR.
- `--suite none` is for a docs-only PR with no executable file. It still needs `--gate-rc 0`.
  - Every changed path, a rename's old one too, must be `.md`, `.rst` or `.adoc`, or text or a picture under `docs/`.
  - Not counted as documents: sensitive paths, `skills/`, `agents/`, `commands/`, `output-styles/`, `CLAUDE.md`, `AGENTS.md`, `SKILL.md`
    (agents run on those), and `.svg` (it can hold a script).
  - The mode comes from the head's git tree: only 100644 passes. A tree that cannot be read whole is exit 3. A changed
    file that is not in the tree is refused, unless GitHub lists it as removed or it is a rename's old name.
  - Over 300 changed files it is refused: that list has no count to be held to.
  - `none.`, `none (docs only)` and the like are held to the same rule.
- A failing rc was already refused and still is. There is no flag that merges a red suite.
- `scripts/cascade.sh` always merges with `--gated-sha`, so each PR in a queue needs its own line (dreamteam#799).

## Red first

The new suite on the old script: 31 failed, 4 passed (the three controls and the failing rc).

A mutant survived the first run: M03 (40 characters, not hex). The old usage cases gave no suite, so they were refused
for that before the hex rule was reached. They now carry the full flags.

## The review's find (round 1)

Names and tree entries were joined by newlines and compared line by line. A file name with a newline in it could so
borrow the mode of a plain file, or hide an executable: `docs/a.md` plus a newline, mode 100755, merged with
`--suite none`. Names and paths are now JSON-encoded, one per line. Red on the first version: 12 new cases, the three
newline shapes and a forged tree line among them.

Two traps in writing those cases. A loop variable left at its last spelling made every later case red for the wrong
reason. And the fixture's tree listed the odd name first; git lists the plain name first, and the hole needs that order.

## Not covered

- How GitHub's live API returns such names was not looked at; the cases use its JSON as documented.
- The suite is the caller's word. The script does not run it or check it.
- A merge without `--gated-sha` goes through the CI gate and names no suite, as before.
- `gh pr merge` by hand, or a cron's own merge, is outside this script.
