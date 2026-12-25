# lane-workdir.sh, the ship template's default stage, ship-lint W4 (2026-12-25)

**Suites:** `tests/test-lane-workdir.sh` (new), `tests/test-ship-lint.sh` (W4 and template-stage checks added).
Mutants: `tests/perturb-lane-workdir.sh` (new), `tests/perturb-ship-lint.sh` (3 added).

**Why:** per-run working state (gate comments, PR bodies, ship stages, bundles, payloads) was written in a synced scratch
tree and copied to every host on each rewrite (1948 writes in 24 h in one lane's scratch, 65 MB of bundles). Flow
6d0bc531. PR 676.

**What it pins:**
- lane-workdir: the path and 0700 modes (put back on existing dirs), XDG_STATE_HOME honoured, a relative one refused;
  bad names refused with nothing made; synced roots from both Syncthing config places (a `~/` folder too) and the
  built-in ~/Projects and ~/.claude; a symlink into a synced root refused; a garbage config falls back with one note;
  `--check` 0 / 22 naming the path; controls: a config whose folders are elsewhere, a path outside every root.
- ship-lint W4: a body, a bundle and a gate comment under ~/Projects or ~/.claude warn, exit 0; controls: a findings
  note in scratch, a body in the lane work dir.
- ship-template: no SHIP_STAGE stages in the work dir, nothing under ~/Projects; a synced stage, a synced message and
  a missing helper exit 2 with no commit.

**Mutants (all red):** synced result made, config not read, names unchecked, symlink not resolved, umask mode kept; W4
off, template synced check dropped, default stage back in a fixed home dir.

**Not covered:** a `/home/<user>/...` spelling (W4 sees `~` and `$HOME` only); writers that use neither the helper nor
the template.
