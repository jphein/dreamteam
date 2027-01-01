# 2026-12-29 · local-jobs.sh: a failed local answer leaves a local-failed record

Flow 0db29ad9 (the rule: row 50167443). Suites: `tests/test-local-jobs.sh`, `tests/test-local-model.sh`,
`tests/test-briefing-line.sh`, `tests/test-self-audit.sh`; mutants:
`tests/perturb-local-failed.sh`.

**What changed.** An answer that fails its job's check is not printed: exit 3 and `local-failed:<check>` on stderr, when a
local model gave it. `local-model.sh --tag local-failed:<check>` carries the record on a later gateway call.
The morning briefing and the self-audit then print one line, `digest withheld: local-failed:<check>` (or
`check-failed:<check> (…)` when a model not known to be local answered). A missing digest reads as an outage; a withheld
one is a finding.

**Not covered.**
- No caller makes a paid call, so no tag reaches the gateway's log yet and the weekly check keeps saying so.
- A digest's numbers and plain claims are not checked: only the file names and the quoted text in it.
- The stubs stand in for the model and the gateway; no live call was made.
- The 43 mutants run by hand, in a ticket on a gate host: the count of that run is on the PR, not here.
