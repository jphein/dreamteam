# The unit boundary covers all of systemd/ (2026-12-30)

**Suite:** `tests/test-lane-slice.sh`, the host-side files block. Order: dt#667's review, Sen 2026-12-25 10:21, Flow 20b10ab7.

**Why:** the check walked `scripts/host` and `systemd/system` only. A system unit placed one level up, among the user units, stayed
green.

**What it pins now:**
- Every file under `systemd/` is on a list by name, and is a regular file. The user units are in `TIMED` (a `.service` and a `.timer`
  each) and `USERUNITS`. A PR that ships a new unit adds its name there.
- No listed user unit has a setting that only a system unit uses: `User=`, `Group=`, `DynamicUser=`, or `WantedBy=`/`RequiredBy=`
  naming `multi-user.target`, `graphical.target` or `sysinit.target`. A comment that names one is not a setting. Units that cannot be
  read are red.

**Red first:** 8 of the 9 new checks failed on the old walk. The ninth, the comment, is a control and passed before too. 194 passed after.

**Mutants:** 12 of 12 red, run by hand on the block alone: the old walk, a drop-in directory not seen, the settings check removed, each
of `User`, `Group`, `DynamicUser`, `RequiredBy` and `multi-user.target` allowed, no leading space, comments counted, one unit left off
the list, and the file type ignored.

**Not covered:** what a user unit runs: a script that calls `sudo` is not seen here. `graphical.target` is refused but has no test.
