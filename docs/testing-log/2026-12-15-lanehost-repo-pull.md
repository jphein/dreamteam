- **tests/test-lanehost-repo-pull.sh** (47 checks; Flow a7ee39d4, PR #431, rounds r1–r2 notes): `scripts/lanehost-repo-pull.sh` fast-forwards the whitelisted clones on a lane host and never discards. It refuses with a line, and it reads the folder's paused flag from Syncthing's config API, never assuming it. Hermetic:
  - **Fake Syncthing:** a python server answering `/rest/config/folders/projects` from a file. Its status, a Location header and a cut-short 200 are set by files, every request is logged, and a second server answers on a second port.
  - **git spy:** `FAKE_STATUS_FAIL`, `FAKE_MERGE_KILL`. The kill walks ancestors matching the script's path, stops at the first non-match, and runs under `setsid -w`.

  **Pins:**
  - fast-forward only; a dirty, diverged or lock-held clone is refused and named; the tracking ref does not move on a refusal;
  - a symbolic `refs/remotes/origin/<default>` is refused before the fetch, and a symbolic-ref read that fails is "cannot read";
  - an absent clone is a warn;
  - every git call carries `gc.auto=0`, `maintenance.auto=false` and `submodule.recurse=false`;
  - curl runs as `-q --max-redirs 0 --proto =http` and needs HTTP 200 and rc 0 (a redirect, a non-200 and a cut-short 200 each fail);
  - the run fails only when every clone that asked origin got no answer: a lock-refused clone is not a network failure, and an `ls-remote` failure counts as one.

  **Mutants:** 12/12 red (symref check, absent-ok, the three `-c` switches, curl `-q`, follow, http code, curl rc, fail-on-no-fetch, ls-remote not counted, busy after fetch).

  **Not covered:** a real Syncthing; a real lane host's whitelist; a filter driver or transport configured in a clone, which runs by design (named in the script header).
