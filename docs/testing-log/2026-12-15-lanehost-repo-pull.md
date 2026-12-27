- **tests/test-lanehost-repo-pull.sh** (50 checks; Flow a7ee39d4, PR #431, rounds r1–r4 notes): `scripts/lanehost-repo-pull.sh` fast-forwards the whitelisted clones on a lane host and never discards. It refuses with a line, and it reads the folder's paused flag from Syncthing's config API, never assuming it. Local, with one exception: test 15 runs real git, with a 1 s fetch timeout, against the three allowed GitHub URL forms, to show they pass the allowlist (the fetch itself is expected to fail or time out):
  - **Fake Syncthing:** a python server answering `/rest/config/folders/projects` from a file. Its status, a Location header and a cut-short 200 are set by files, every request is logged, and a second server answers on a second port.
  - **git spy:** `FAKE_STATUS_FAIL`, `FAKE_MERGE_KILL`, `FAKE_LSREMOTE_LATE_FAIL` (runs the real ls-remote, then exits 128). The kill walks ancestors matching the script's path and stops at the first non-match, so nothing above the script is signalled.

  **Pins:**
  - fast-forward only; a dirty, diverged or lock-held clone is refused and named. The tracking ref does not move on a refusal made before the fetch (a lock, an operation in progress, a symbolic tracking ref). A dirty or diverged clone is fetched first, so its tracking ref does move; its branch and files do not;
  - a change hidden from `git status` (an assume-unchanged or skip-worktree index entry) refuses the clone, current or behind (r3 #1);
  - a submodule `ignore=` setting cannot hide a moved gitlink: status runs with `--ignore-submodules=none`, and test 26 moves a submodule's commit under `ignore=all` and expects the clone refused (r4 #1);
  - a symbolic `refs/remotes/origin/<default>` is refused before the fetch, and a symbolic-ref read that fails is "cannot read";
  - an absent clone is a warn;
  - every git call carries `gc.auto=0`, `maintenance.auto=false` and `submodule.recurse=false`;
  - curl runs as `-q --max-redirs 0 --proto =http` and needs HTTP 200 and rc 0 (a redirect, a non-200 and a cut-short 200 each fail);
  - the run fails only when every clone that asked origin got no answer: a lock-refused clone is not a network failure, and an `ls-remote` failure counts as one, including one that printed a full answer before exiting non-zero (r3 #2).

  **Mutants:** r4: dropping `--ignore-submodules=none` red; `--ignore-submodules=untracked` stays green, an equivalent mutant (a moved gitlink still shows under it). r3 5/5 red (ls-remote status ignored, a late ls-remote failure not counted as network, the hidden-entry check off, each of its two index tags alone); earlier 12/12 red (symref check, absent-ok, the three `-c` switches, curl `-q`, follow, http code, curl rc, fail-on-no-fetch, ls-remote not counted, busy after fetch).

  **Not covered:** a real Syncthing; a real lane host's whitelist; a filter driver or transport configured in a clone, which runs by design (named in the script header).
