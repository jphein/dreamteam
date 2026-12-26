# lane-workdir.sh, the ship template's synced-path refusal, ship-lint W4 (2026-12-25)

**Suites:** `tests/test-lane-workdir.sh` (new), `tests/test-ship-lint.sh` (W4 and template checks added).
Mutants: `tests/perturb-lane-workdir.sh` (new), `tests/perturb-ship-lint.sh` (template mutants added).

**Why:** per-run working state (gate comments, PR bodies, ship stages, bundles, payloads) was written in a synced scratch
tree and copied to every host on each rewrite (1948 writes in 24 h in one lane's scratch, 65 MB of bundles). Flow
6d0bc531. PR 676; round-1 review findings 1-4, 6 and 7 folded in (5, case folding, is named under Not covered); round-2
findings 1-6 round-3 findings 1-4 and round-4 findings 1-4
folded in.

**Threat model:** a single-user host where no other user can write the state dir. The guard stops our own tools from
writing per-run state into a synced tree by accident; it is not a defence against an attacker who already controls
$HOME.

**What it pins:**
- lane-workdir: the path, dirs made 0700, idempotent; XDG_STATE_HOME honoured, a relative one refused; bad names refused
  with nothing made; synced roots from both Syncthing config places (a `~/` folder too), an explicit override, and the
  built-in ~/Projects and ~/.claude; `link/..` resolved through the link, for creation and `--check`; a symlinked
  lane-work or lane dir refused even when its target is not synced (the work dir must resolve inside the state dir);
  an existing dir wider than 0700 refused and left as it was; a file where the task dir goes refused; a config that does
  not parse, one with another XML root, and a missing explicit override fail closed (22); no config at all: one warning;
  a group- or world-writable state dir refused (0755 fine); lane-work swapped for a replacement after the walk refused
  (st_dev/st_ino of the path against the walked descriptor; seam `LANE_WORKDIR_HOLD_AFTER_WALK`, test mode); a folder
  entry with no path, an empty, a relative or an unexpanded `~user` path refused and named; a default config behind an
  unreadable dir and an empty override refused. The suite pins `umask 022` (a 0002 umask makes fixtures group-writable,
  and the state-dir check would then mask the per-component checks: two mutants survived until it was pinned); a
  caller umask of 0002 with no state dir yet still makes it 0700, and an existing 0775 state dir is refused by design;
  a relative XDG_CONFIG_HOME (creation and --check) and a relative XDG_STATE_HOME (--check too) refused, named;
  resolution strict but for a missing tail: a configured root or a candidate behind an unsearchable dir, a symlink
  loop, a dangling symlink into ~/Projects, and a '..' after a missing name all refused (22); a missing tail under an
  ordinary dir is fine; a stubbed Python 3.9 refused (22, 'needs Python 3.10+', no traceback) in both modes, by the module run directly;
  the shell wrapper probes the version before it loads the module (a python3 that fails the probe: 22, said), so a
  Python too old even to parse the module gets the same clean refusal (the module alone refuses 3.7-3.9; older fails to
  parse); a
  relative XDG_CONFIG_HOME refused under an explicit override too; a dangling XDG_STATE_HOME refused by --check, with
  and without an override.
- ship-lint W4: a body, a bundle, a gate comment and a payload under ~/Projects or ~/.claude warn, exit 0; controls: a
  findings note in scratch, a body in the lane work dir.
- ship-template: an unset SHIP_STAGE keeps `$HOME/ship-stage`, and a filled one commits; a synced stage or message exits
  2, through the helper or, without it, the built-in check; without the helper an ordinary stage still commits with one
  warning that configured sync folders are not checked; a realpath that fails refuses (2, said); without the helper the longest existing prefix
  resolves strictly (`realpath -e` walking up; below it a missing name must sit in a searchable dir), so a stage behind
  a real chmod 000 dir is 2. Paths stay lossless through `$( )`: a newline in a given path is refused before any
  substitution, and `realpath` output carries a sentinel (`printf .`, stripped after) so a trailing newline is seen,
  never trimmed; a resolved name with a newline is refused. Regressions: ~/Projects a symlink to a real dir named
  `sync<newline>`, a stage under it and a stage elsewhere both 2 (the root cannot be established); a message path with a
  newline in it 2. STAGE and MSG_FILE are made absolute once (ship-template.sh lines 39-40), checked (72), and the same
  values used after the only cd, into REPO (88: 84/86 read them before it, 96/106/119 after); a relative SHIP_STAGE run
  from another dir commits that dir's files (so a relative SHIP_STAGE or SHIP_MSG_FILE is relative to the caller's
  working directory, never to REPO; the template says so).
- round 6: a synced root that resolves to `/` (~/Projects a symlink to /) makes every stage synced in the no-helper
  fallback (2): the boundary slash goes on the root with its trailing slash stripped, so `/` gives `/*`, never `//*`.
  The strip is done into variables first: bash 5.3 did not apply `${r%/}` written inside the case pattern (measured).
  A dangling default config is not "no config": `config_present` walks the path from / with lstat, so the config
  itself a dangling symlink, or a dangling dir on the way to it (~/.config/syncthing, the state dir's syncthing),
  is 22, said, no dir made; control: a live symlinked config dir with no config.xml in it is still "no config".
  Grep of the whole change for the same two shapes: `under()` already strips before its boundary (`rstrip("/") +
  "/"`, plus equality), `resolve()` already tells absent from dangling by lstat, the template's walk by `[ -e ] ||
  [ -L ]`, W4 is a text match; no other site.

**Mutants (all red):** synced result made, config folders not read, names unchecked, '..' before symlinks, symlinks
followed in the walk, existing wide dir accepted, unparseable config skipped, unexpected root accepted, no-config warning
dropped, state dir unchecked, dir identity not compared, uninterpretable folder dropped, a stat error read as absent,
an empty override read as unset, resolution not strict, a relative XDG value falling back silently, a dangling
symlink accepted, a '..' after a missing name accepted, an old Python not refused, XDG_CONFIG_HOME unvalidated under
an override, --check not resolving the state dir; W4 off, template synced check dropped, helper verdict inverted, built-in check
dropped, a failed realpath passes, the no-helper warning dropped, a missing name below an unsearchable dir accepted, a
lenient realpath -m in the fallback; round 5: the sentinel dropped, a resolved name with a newline accepted, a newline
in a given path not refused, a relative STAGE not made absolute, the wrapper's version check dropped; round 6: a root's trailing slash kept, a dangling link on the way to the config
read as absent, the config walk following links (stat, not lstat); two anchors moved with the code (the stat error on a
config, the built-in check) and still go red.

**Red on 3ed8808 (8f82db2, tests only):** 4 FAIL: the dangling config, ancestor and state-dir ancestor (3), the root of
/ (1).

**Red on c88d54d (ad5fb57, tests only):** 4 FAIL: the wrapper check (1), the newline root under/elsewhere (2), the
relative stage (1). The newline-in-a-given-path test was added with the fix: dropping that input check survived until
then (the resolved-name check gives the same synced verdict, since trimming never removes a root prefix), so the
documented refusal got its own test.

**Not covered:** a swap after the post-walk stat or after the path is printed (the identity check is a snapshot:
it narrows the race, it does not close it); case folding (a case-insensitive mount could alias a root); a swap of the state dir itself, or of a dir
above it, during the run; a dir owned by another user (cannot be made without privilege in a test); the post-walk
attacker who controls $HOME (threat model); a swap of a dir above the state dir; configured sync folders when the
template runs without the helper (warned); a `/home/<user>/...` spelling in W4.
