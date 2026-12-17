# local-gate-status --ran-on HOST (2026-12-16)

**Order:** Sen 2026-12-16 21:38: fix friction row e46c651, lane ubox0's own find. dreamteam#478's gate ran on serialhub through
heavy-run, but the `local-gate` status was posted from familiar and read "familiar: tests/run.sh rc 0" (status 61840663376). Lane
tooling, so self-merge on the dreamteam gate.

**Suite:** `tests/test-local-gate-status.sh`, 27 checks (9 new). A recording `gh` stub and a `hostname` stub that says `testhost`;
nothing reaches GitHub. The new checks pin:
- `--ran-on serialhub`: the description starts "serialhub (via testhost): <suite> rc N (", and stdout says the same;
- `--ran-on=serialhub` works the same way;
- `--ran-on testhost` (the posting host itself): plain "testhost: …", with no "(via …)";
- a 200-char suite name: the host prefix survives GitHub's 140-char cut;
- refusals, each exit 2 with nothing posted: a malformed host ("bad host"), a flag-like value ("-x"), `--ran-on` with no value,
  and `--ran-on` after the positionals (it is never taken as the target url).

Without `--ran-on` the description is unchanged (the existing checks still pass).

**Red first:** the tests went in first (a8d2bdf) and failed 6 times against the old script (21 passed, 6 failed). The three
refusals passed already, because the old script refused any extra argument as a usage error.

**Mutants** (6, all red, on the committed fix; the checkout was clean after): no via line · "(via …)" even on the same host · host-name
check skipped · no `--ran-on=` form · ran-on replaces the host without "(via …)" · a host regex that takes anything.

**Not covered:** the caller still has to pass `--ran-on`. Nothing reads heavy-run's own log to find the host. The skill's merge
recipe now shows the flag.
