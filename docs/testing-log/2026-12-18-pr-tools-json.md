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

**Round 1 (xreview MERGE-AFTER-FIXES at 08888c8, 2026-12-25):** no merge-decision bypass; five blocking points on the
JSON side, fixed. Ignored check names reach jq after `--args --` (a name like `--help` stays a name); cascade rows are
built as JSON objects when they happen, so a lane holding a tab or a newline cannot shift a field or add a row; text
read through @tsv is decoded (`\t \n \r \\`) in the JSON and left as it was in the human lines; the no-jq and
build-failure objects carry every key (`error`, reason `no_jq` or `json_build_failed`); the cascade resets its per-PR
fields; pr-merge's `stamp` is null when the comments cannot be read; each header says an uncatchable kill prints no
object. The harness logs every argument of every call (`%q`), drops caller overrides of the child scripts (proved with a
bogus one), checks the baseline extraction, pins each comparison's exit code and call count, and adds paired safety
cases with and without `--json` (stamp gone at the second read, comments or file list unreadable, head moved).
Red 68387c8: 15 of 98 fail on 08888c8. Green: test-pr-json 98/0 (35 comparisons with main identical), test-pr-tools 85,
test-pr-merge-stamp and test-pr-merge-local-gate ok. Mutants: 14, one or more per fix, each on a fresh copy, 14 red.
shellcheck not run this round (the gate hosts were frozen), so it is skipped, not passed.

**Round 2 (xreview MERGE-AFTER-FIXES at 12095a5, 2026-12-25):** one blocker: under `--json` a TERM, HUP or INT could
reach the EXIT trap with the last command's status, so an interrupted run printed ok:true (merged, green, complete).
The red tests showed it, and showed that an INT sent to pr-merge alone during the gate let the merge go on (bash
waits for the child and carries on when the child exits normally). Now, under `--json` only, each of the three
signals is trapped, recorded and turned into `exit 128+n`; the object names it (reason `signal:TERM` …, ok false).
pr-merge marks the merge call in flight from just before the PUT until its answer is judged: a signal then gives
outcome `unknown`, a new key `merged` null and reason `interrupted_during_merge` (`merged` is true after GitHub said
merged, false otherwise). A signal during the gate leaves `gate` `unknown`; pr-gate's verdict is `unknown`; cascade
gives the PR whose merge was cut off an `unknown` row. Without `--json` no trap is set: the 35 comparisons with main
stay identical. The tests block the stub on a fifo at a named call and send each signal while the script waits
(`set -m`: a background job ignores INT otherwise), before the PUT, during the gate and during the merge call, and
check the exit status, one object and its fields. Also: a row-build-only failure, an ignored check named `--`, a
lane with a quote and a backslash, an invalid-UTF-8 check name (jq normalises it to U+FFFD; the headers say so).
Red f06dd4d: 22 of 139 fail on 12095a5. Green: test-pr-json 139/0, test-pr-tools 85, test-pr-merge-stamp and
test-pr-merge-local-gate ok. Mutants (trap, exit status, in-flight flag, gate state): 12 of 12 red.
shellcheck not run (the gate hosts were frozen).

**Round 3 (xreview MERGE-AFTER-FIXES at 4d10eef, 2026-12-25):** two blockers. (1) A signal while the EXIT emitter
waited on its jq ran `exit 143` inside the trap and printed nothing: the emitter now records TERM/HUP/INT instead,
builds the object again with a recorded signal, prints it and exits 128+n. (2) A merge call killed or failed with no
answer said merged false: now only GitHub's own answer (a 200 saying merged false, or a refusal with its HTTP 4xx
status) is merged false; no answer is outcome unknown, merged null, reason merge_result_unknown, exit 3 as before. A
signal after GitHub answered merged keeps outcome merged. The headers say a closed stdout or SIGPIPE delivers no
object. Tests: a jq that blocks once on the final builder (TERM during the emitter, all three scripts); a PUT stub
that merges on the server and dies unanswered; TERM to the gh child alone during the PUT; GitHub's 405 as a fixture;
TERM after a known merge; a cascade signalled between two PRs; a deadline on every wait. Red 8968d48: 6 of 148 fail on
4d10eef. Green: test-pr-json 149/0 (35 comparisons with main identical), test-pr-tools 85, test-pr-merge-stamp and
test-pr-merge-local-gate ok, testing-log 7. Mutants: 11 on the changed lines, 11 red (one survived the first run: a 200 answer saying merged false had no test; the test was added and the mutant re-run red). shellcheck not run.

**Round 4 (xreview MERGE-AFTER-FIXES at 924980e, 2026-12-25):** three blockers. (1) A late signal was swallowed: the
emitter looked at its record once and stayed record-only through the print. It is now a publication boundary: TERM/HUP/
INT are recorded (the first one recorded wins) while the object is built, then ignored (children inherit it) from
before the last look at the record to the exit; a recorded signal rebuilds the object, and one after the boundary is
ignored by design. (2, 3) The merge answer was classified from TSV text and a stderr substring. Under --json the merge
call adds -i: merged true = HTTP 200 and the boolean true; merged false = HTTP 200 and the boolean false, or a 405, 409
or 422; anything else (a 202, a 5xx, no status, a string, missing) is unknown, merged null, ok false. Without --json
the call is main's. Tests: TERM in the first build and a second signal to the whole process group in the rebuild (all
three scripts; on 924980e the group signal killed the rebuild's jq and gave the fallback object); the rebuild's jq
failing after a signal; a signal sent as the last build's jq exits; two signals during one build (the first kept:
TERM and HUP only, since bash handles an INT during a child's run apart); the string "true", a 202, a 500 saying
"(HTTP 405)", the string "false", a 409, a 422, a 200 with the boolean true; 5 new comparisons with main. Red 2ecedb6: 7
of 169 fail on 924980e. Fix a9627e2. Green: test-pr-json 171/0 twice (40 comparisons with main identical), test-pr-tools
85, test-pr-merge-stamp and test-pr-merge-local-gate ok. Mutants: 15 on the changed lines, 15 red, 0 survived (no boundary, x3 scripts; the last signal wins, x2; no rebuild; merged true without 200; the type unchecked; any 4xx/5xx a refusal; only 405; a 200 saying false not a refusal; the success branch untyped; ok true when unknown; CR kept; the stderr text read again). shellcheck not run.

**Main merged in, and the two points the review of c3b5651a left open (2026-12-29).** Merge of main 1e95d83b: main's new
EXIT trap in pr-merge.sh would have replaced the one that prints the object, and main uses exit 5 for "merged, the branch
kept", so `--json` without a working jq is exit 6 now in all three scripts. The comparison runs against main 1e95d83b.
(1) cascade reads pr-merge's own object under `--json`: a merge whose result is unknown gives that PR an `unknown` row, is not in
merged_count, and the outcome is `unknown`, ok false; the exit code stays main's. A merge that went through and was then
interrupted is a merged row (`interrupted_after_merge`). (2) A signal's handler calls the emitter itself, and after a signal the
three stay ignored: a second signal to the group while the object is built, or one as the EXIT trap starts, still gives
one full object. Red 710a6fbc: 9 of the 11 new rows fail; the twelfth row was red on its own. shellcheck not run.
