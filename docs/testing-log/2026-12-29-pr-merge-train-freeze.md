# pr-merge.sh holds a train freeze (Flow 7d8ce926), 2026-12-29

- **Why:** a repo's main moved twice in one evening while a train was in flight, each time by a stamped merge.
- **What:** `scripts/train-freeze.sh set|clear|show` keeps one marker per repo in one shared directory; while it is set,
  `pr-merge.sh` merges into the default branch only the PRs it lists, each at the listed head. All else is exit 23.
- **Fails closed:** a marker that is not whole, or a marker directory that is there but cannot be listed, is exit 3. There
  is no override.
- **An absent directory is no freeze** (ruling of 2026-12-29: a missing mount must not stop every merge). One line on
  stderr says so. The price: a host without the directory does not see a freeze set on another.
- **The marker says who set it and when,** and `show` gives the age. There is no expiry, and no check of who may set or
  clear it: both are rulings of 2026-12-29.
- **Test:** `tests/test-pr-merge-train-freeze.sh`. The other pr-merge suites get an empty marker directory of their own from
  `tests/lib/sen-stamp-key.sh`, so none reads the real one.
- shellcheck not run.
- **Mutants:** 40 in `tests/perturb-train-freeze.sh`; every one applies. Not run yet: they wait for their turn.
