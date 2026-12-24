# tests/test-pr-json.sh (new): --json on pr-gate.sh, pr-merge.sh and cascade.sh

**The order:** issue 199, the remainder of its `partial_json` gap for the verbs lexicon lists; PR 519.

**What it pins:** with `--json` each script prints one object on stdout when it exits; every human line goes to stderr; the exit
code does not change. `--json` is found before the option parse, so a usage error is reported in JSON too; with no working jq the
script exits 5 before any API call. Fields: pr-gate `verdict` (green, not_green, usage, unreadable, no_checks), `failing` as
`{name, conclusion, status}`, `ignored_names` kept whole; pr-merge `outcome`, `reason`, `stamp`, `gate`, `gate_exit`; cascade
`outcome`, `reason`, `prs`, `stopped_at`, `behind_by`.

**No behaviour change without --json:** main's copy (bbced1d) and the branch's copy of the three scripts run through 28 scenarios
(pr-gate 6, pr-merge 13, cascade 9); stdout, stderr, the exit code and every API call are compared byte for byte: 28 identical.
The comparison caught a usage line that had gained `[--json]`; it was restored to main's text.

**Checks:** red on a copy of main: 32 of 36 cases (the comparison skipped there, no git history). Green 64/64. Existing suites
green: test-pr-tools 74, test-pr-merge-stamp, test-overnight-guarded 236, test-no-poll-guard 92 (1 skipped),
test-overnight-workflow 13. Mutants: 17, each on a fresh copy, 17 red.

**After merging main (aeb6caf, 2026-12-24):** main's pr-merge.sh had gained `--gate-rc/--suite/--ran-on`, a stamp on
every merge read twice, a validated compare file list and a checked merge answer. The `--json` delta was ported onto it:
the pre-scan skips the new valued options' arguments, `stamp` is `found|missing` (every merge needs one now), and new
reasons `head_unreadable`, `stamp_gone`. The test's fixtures follow main's rules (40-hex shas, a stamp comment on each
merging PR) and its comparison base is aeb6caf. Green 64/64, the 28 comparisons identical; test-pr-tools 85,
test-pr-merge-stamp all ok, test-pr-merge-local-gate 31.

**Not covered:** a real GitHub call (gh is a stub serving fixtures through the real jq); cascade's `--rebase` path under `--json`.
