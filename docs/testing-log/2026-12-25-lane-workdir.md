# lane-workdir.sh, the ship template's synced-path refusal, ship-lint W4 (2026-12-25)

**Suites:** `tests/test-lane-workdir.sh` (new), `tests/test-ship-lint.sh` (W4 and template checks added).
Mutants: `tests/perturb-lane-workdir.sh` (new), `tests/perturb-ship-lint.sh` (4 added).

**Why:** per-run working state (gate comments, PR bodies, ship stages, bundles, payloads) was written in a synced scratch
tree and copied to every host on each rewrite (1948 writes in 24 h in one lane's scratch, 65 MB of bundles). Flow
6d0bc531. PR 676; round-1 review findings 1-4, 6 and 7 folded in (5, case folding, is named under Not covered).

**What it pins:**
- lane-workdir: the path, dirs made 0700, idempotent; XDG_STATE_HOME honoured, a relative one refused; bad names refused
  with nothing made; synced roots from both Syncthing config places (a `~/` folder too), an explicit override, and the
  built-in ~/Projects and ~/.claude; `link/..` resolved through the link, for creation and `--check`; a symlinked
  lane-work or lane dir refused even when its target is not synced (the work dir must resolve inside the state dir);
  an existing dir wider than 0700 refused and left as it was; a file where the task dir goes refused; a config that does
  not parse, one with another XML root, and a missing explicit override fail closed (22); no config at all: one warning.
- ship-lint W4: a body, a bundle, a gate comment and a payload under ~/Projects or ~/.claude warn, exit 0; controls: a
  findings note in scratch, a body in the lane work dir.
- ship-template: an unset SHIP_STAGE keeps `$HOME/ship-stage`, and a filled one commits; a synced stage or message exits
  2, through the helper or, without it, the built-in check; without the helper an ordinary stage still commits.

**Mutants (all red):** synced result made, config folders not read, names unchecked, '..' before symlinks, symlinks
followed in the walk, existing wide dir accepted, unparseable config skipped, unexpected root accepted, no-config warning
dropped; W4 off, template synced check dropped, helper verdict inverted, built-in check dropped.

**Not covered:** case folding (a case-insensitive mount could alias a root); a swap of the state dir itself, or of a dir
above it, during the run; a dir owned by another user (cannot be made without privilege in a test); the post-walk
re-check (only a race reaches it); a `/home/<user>/...` spelling in W4.
