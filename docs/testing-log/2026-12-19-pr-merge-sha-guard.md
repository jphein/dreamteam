# pr-merge.sh: the full sha as the guard, and a merge only when the API says so (tests/test-pr-tools.sh)

Order: TOOLING-FRICTION row 2026-11-10 22:5x (the lead, 2026-12-19): a merge job passed a 7-character sha as the `sha` guard
of `PUT pulls/N/merge`; GitHub refused it (422), the job printed the refusal and exited 0, and the PR sat unmerged until
someone read the output.

**What changed in the script.** `--gated-sha` takes the full 40-hex sha only (either case, folded to lower case); anything
shorter, longer or not hex is a usage error (exit 2) before any API call, and the message says the full 40-hex sha is
needed. The head sha read from the API, which is the merge call's guard, must be 40 hex too (exit 3 before the PUT). The
merge counts only when the call exits 0 AND its answer says `merged: true`; otherwise exit 3 with what GitHub said (the raw
body on stdout and gh's `gh: <message> (HTTP <code>)` line on stderr, read apart so a warning on stderr cannot stand in front
of the answer). Before, the call's output was thrown away (`>/dev/null 2>&1`) and an exit-0 answer was a merge.

**What changed in the suite.** The fixture shas are now 40 hex (each old 8-character sha padded with zeros, so the gate and
cascade checks read the same as before). The `gh` stub gains two fixture forms: `<METHOD>_<key>.http` is an HTTP error the
way the real gh reports one (probed with a 404 on 2026-12-19: the raw body on stdout, the --jq filter not applied, the
`gh:` line on stderr, exit 1), and `<METHOD>_<key>.exit` is an exit code after a normal answer. `test-pr-merge-stamp.sh`'s
fake now answers the merge with `true` (the `.merged` field) instead of a sha.

**New checks (11), all red against main's script before the change (74 passed, 11 failed of 85):**
- `--gated-sha` of 7 characters (the row's case), 39 hex, 41 hex, and 40 characters that are not hex: exit 2, no API call;
- the short-sha refusal names the 40-hex rule;
- negative control: the full head sha in upper case is the head (gate skipped, merged);
- a merge the API refuses (HTTP 409, "Head branch was modified"): exit 3, no MERGED line, GitHub's message and the code on stderr;
- an exit-0 answer with `merged: false`: exit 3 with the message; an empty answer: exit 3;
- a non-zero exit whose body says `merged: true`: exit 3, the exit code named;
- a PR whose head from the API is not 40 hex: exit 3 before the PUT.

**Mutants** (`tests/perturb-pr-merge.sh`, by hand; each on a copy, both suites; a BASELINE first): M01 any `--gated-sha`
length, M02 a 7-character prefix is enough, M03 40 of anything, M04 no 40-hex message, M05 upper case not folded, M06 the
API head not checked, M07 the merge exit code ignored, M08 `merged: true` not required, M09 GitHub's words not shown, M10 the
call's stderr dropped, M11 a refusal exits 0 (the row itself). 11 mutants, 11 RED, problems=0. Suite 85/0 at the head;
`test-pr-merge-stamp.sh` all ok; `test-perturb-bytecode.sh` 14/0.

**Not covered:** a real merge on GitHub (the stub answers the PUT); what gh prints for a 422 on the merge endpoint is
assumed to match the 404 probe's shape; callers that wrap pr-merge.sh and discard its exit code are outside this script.
