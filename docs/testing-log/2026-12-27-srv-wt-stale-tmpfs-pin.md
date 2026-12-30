# srv-wt-stale suite holds on a tmpfs TMPDIR (PR #790)

**Why:** CHECK dreamteam-audit 12-27 04:10 ran the suite with TMPDIR under /tmp, a tmpfs mounted without noswap. The check rightly refuses to write there, so 241 cases failed for a reason that has nothing to do with the code under test.

**Change:** a `pin_mi` helper marks only the mount that holds the suite's dir as noswap, in a copy of the live mount table, and only when that mount is a tmpfs without noswap. Cases without a table of their own read that copy through the DREAMTEAM_SRVWT_MOUNTINFO seam. The real bind-mount cases are skipped on such a mount, saying why. The refusal itself keeps its own fixture case.

**Merge with main (12-29, drain-gpu1):** this branch also moved io-shield's three placement cases onto the fence server, for the same audit's flake. main's #797 (0ddb1647) fixed that flake another way, with one new pipe per answer and a slow-reader case, so the merge takes main's tests/test-io-shield.sh whole. This PR now carries only the srv-wt-stale part.

**Checks (gpu1, where /tmp and /run/user/1000 are both tmpfs without noswap):**
- main's suite with TMPDIR=/run/user/1000: 162 passed, 241 failed. This head: 412/0 (with a NOTE line and a SKIP of the 6 bind-mount cases). On the default TMPDIR (/var/tmp, ext4): 412/0.
- Mutants of pin_mi, each red: never marks (243 fail on tmpfs); no path-boundary match; the first overmount line instead of the last; any filesystem marked; noswap not checked.

**Not covered:** the 6 real bind-mount cases on a tmpfs host (skipped there by design); a TMPDIR on a tmpfs that already has noswap (not available on gpu1, covered by a fixture row).
