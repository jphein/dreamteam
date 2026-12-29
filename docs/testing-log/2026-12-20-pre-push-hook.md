# .githooks/pre-push: the personal-data pass on the public push path

**Suite:** `tests/test-pre-push-hook.sh` (15 checks). **Mutants:** `tests/perturb-pre-push-hook.sh` (12, by hand).
**Order:** the public-repo personal-data pass (DEFERRALS 11-16 row 50), step 2: the scanner merged in the owner's config
tree is not a mechanism until a push runs it (the lead, 2026-12-20 12:02). Owner: maintainers.

What it pins. Every push goes from a fixture clone (`core.hooksPath` pointed at this repo's `.githooks`) to a local bare
remote, under a temp HOME; nothing reaches a real remote, config or contacts set.

- Part A, a stand-in pass: a missing pass refuses the push and names itself; with `PD_PREPUSH` unset the hook looks under
  `$HOME/.claude/scripts/` and refuses when nothing is there; a pass that is not executable refuses; a pass that exits 1
  refuses and the remote tip stays absent; a pass that exits 0 lets the push through and is handed git's two arguments
  (remote name, URL) and the ref line on stdin.
- Part B, the installed pass end to end, under a fixture contacts set (the hash of one made-up name) and an allow list
  (`@example.com`): a clean push goes through (negative control); a planted contact name is refused and the remote tip does
  not move; a planted phone number (built at run time, so this repo holds no phone-shaped text) is refused; a missing
  contacts set refuses. Part B names block mode outright (`PD_PREPUSH_MODE_FILE` → a fixture file holding `block`): a pass
  that reads a per-host mode file refuses only where it says block, and only warns elsewhere. Control: with that file left
  out, the pass that reads it lets the planted name through (8 passed, 3 failed); the pass that predates the mode file
  ignores the variable (11/0 under both).

Red first: on main there is no `.githooks/pre-push`, so the executable check and every refusal check fail.

Mutants (each on a fresh copy; the baseline must be green first; NOT APPLIED and SURVIVED are reported, never counted red):
M1 a missing pass allows; M2 the pass is never called; M3 git's arguments are dropped; M4 the pass's exit code is ignored;
M5 the default path is not under HOME; M6 the `PD_PREPUSH` seam is ignored; M7 an existing but non-executable pass is
run; M8 the ref lines on stdin are dropped. The first run left M7 alive: a non-executable pass also stops the push when
`exec` fails (rc 126, "Permission denied"), so a check on rc and tip alone cannot tell the two apart. The non-executable
case now also requires the hook's own refusal message and no exec error.

Round 2 (review nits): the hook's comment and CONTRIBUTING.md now say it guards against accidents, not against the person
pushing (`PD_PREPUSH=/bin/true` and `--no-verify` go round it; the override stays for the tests). New rows: an empty
`PD_PREPUSH` refuses in its own words (it no longer falls to the default path); `HOME` unset refuses in its own words; a
DELETE line on stdin reaches the pass byte for byte. New mutants: M9 an empty seam falls through, M10 HOME unset is not
refused, M11 a delete line is dropped from stdin (killed only by the delete row). M1 now targets the missing-pass refusal
itself, not the first `exit 1` in the file. Part B stays a hard fail where the pass is absent: a skip would hide a missing pass.

Round 3: `HOME` set but empty refuses too (row), M12 (the HOME check tests for unset only) is killed by it; the HOME message is the hook's own, one line, no doubled prefix; M10 now targets that check.

Round 4: under `tests/run.sh` (a private `HOME`, the real one in `DREAMTEAM_REAL_HOME`) part B looked for the installed pass in the private home and failed on a host that has it (1 of 154 suites on the full run). The default now comes from `${DREAMTEAM_REAL_HOME:-$HOME}` (read only; `PD_PREPUSH_UNDER_TEST` still overrides). `tests/test-pre-push-hook-runsh-env.sh` runs the suite in that environment shape: red before, green after. A missing pass still fails part B (never a skip).
Round 5: the wrapper's scratch dir fell back to `DREAMTEAM_REAL_HOME`'s `.cache` when `XDG_RUNTIME_DIR` is unset; it is now `${XDG_RUNTIME_DIR:-$HOME/.cache}` (the private home under run.sh), so nothing is written under the real home. `tests/test-pre-push-hook-runsh-env-hermetic.sh` runs the wrapper with `XDG_RUNTIME_DIR` unset and a fixture real home (pass linked in, read-only `.cache`) and compares the fixture's listing before and after: red at c40eb16c, green after.

Not covered: the opt-in itself (`git config core.hooksPath .githooks` is per clone and per host; nothing here checks that
a clone has it set); the pass's own detectors (its suite lives with it); GitHub visibility
lookups (the fixture remote is a local path, which the pass treats as public).
