# local-gate-status: no internal host on a public repo's status (2026-12-26)

**Order:** the lead fleet lane, 2026-12-26 06:28. Friction row 2026-12-26 06:53 (local-gate-status.sh, commit status on a
public repo): a local-gate status on a public claude-config PR read "<lane host> (via <host>): …", which publishes
internal host names on every merge commit. The rule is the same as signing a review by role instead of a lane name.

**Suite:** `tests/test-local-gate-status.sh`, 52 checks (16 new). The `gh` stub now answers the visibility read
(`--jq .private`, default `true`, so the existing checks still model a private repo) and records only the status POST.
Made-up hosts only (`hostA`, `buildbox`, `10.1.2.3`). The new checks pin these. On a public repo, or when the visibility read
is refused or answers empty or anything but true or false (fail closed):
- the description is "lane host: <suite> rc N (", and neither the ran-on host nor the posting host appears anywhere
  in the POST;
- a host named in the suite text is replaced, in any case;
- a target url on the ran-on host, on a one-label host or on a private address is refused (exit 2, nothing posted); a
  github.com url is kept;
- `--json` gives `visibility: "public"` and the generic description; `--dry-run` shows the generic line and posts
  nothing.

On a private repo the real hosts stay ("hostA (via testhost): …"), and an internal target url is allowed.

**Red first:** the tests went in first (4271aa3) and failed 12 times against main's script (40 passed, 12 failed).

**Mutants** (9, all red, on a copy of the fix):
- visibility ignored (12 FAIL)
- unknown visibility taken as private (3)
- public taken as private (9)
- suite text not scrubbed (1)
- target url not checked (3)
- a one-label url host allowed (1)
- a 10.x url allowed (1)
- the ran-on host kept beside "lane host" (8)
- scrub case-sensitive (1)

`tests/test-pr-merge-local-gate.sh` is unchanged and passes: pr-merge.sh passes `--ran-on` through, and its own
output stays local.

**Not covered:**
- The suite text is scrubbed only of the two hosts this script knows (the posting host and `--ran-on`). Another
  internal name a caller writes into the suite is posted as written.
- An IPv6 literal url is always refused on a public repo, even a public address.
- shellcheck's one warning (SC1007, `ran_on=` on the options line) predates this change.
