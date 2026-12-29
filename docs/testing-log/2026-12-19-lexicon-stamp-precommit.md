# The lexicon stamp paths, and lexicon's validate pre-commit hook in lane launches (2026-12-19)

**Order:** Flow 6ea8e0bf, Sen 2026-12-19: option B at 20:2x, and "go/ only" at 20:3x, with no catalog/ pattern
("a dormant pattern is a rule nobody can see"). It enforces the standing word in the project memory
feedback_catalog_data_prs_merge_on_own_gate: catalog DATA-only lexicon PRs merge on the lane's own gate; a schema or
validator change needs Sen's word.

**Suites:**
- `tests/test-pr-merge-stamp.sh`, 62 checks (red first: 9 failed). `run()` now takes `REPO` (default `o/r`). It pins:
  - in `jphein/lexicon.realm.watch`, any path under `go/` is refused without a stamp: the validator, the schema, their
    commands and tests, `go/catalog.go`, other commands, `go/go.mod`. The repo name is matched case-folded;
  - the same paths in other repos (`o/r`, `jphein/other`, a lexicon-named fork) merge;
  - a lexicon PR touching only `catalog/*.yaml` merges (one file, and three), with its comments never read. This pins the
    data rule: no catalog/ path is a stamp path;
  - paths outside `go/` merge (`README.md`, `docs/go/…`, `js/go/…`): `go/` is anchored at the repo root;
  - a stamp at the head lets a `go/` change through.
- `tests/test-lane-lexicon-hook.sh` (new), 29 checks (red first: 12 passed, 17 failed). It uses real throwaway git repos
  under a temporary HOME, and tmux is a stub. It pins `lane_lexicon_hooks`, called by `launch()` after a new-session that
  succeeded:
  - the hook is linked as lexicon's hooks/README.md says, in the start dir (also when the lane starts in a subdir) and in
    work trees one or two levels under the roots `LANE_LEXICON_ROOTS` lists (the default roots `$HOME/work` and
    `$HOME/Projects` were removed on 2026-12-27, below);
  - a worktree gets it in its main clone's common git dir;
  - git really runs it: a failing validate refuses the commit, in a clone and through a worktree;
  - left alone and reported: an existing pre-commit (kept byte for byte), a set `core.hooksPath`, a separate git dir;
  - untouched: depth 3, a root outside the list, non-lexicon repos, the script without `catalog/projects.yaml`, non-git
    dirs;
  - `LANE_LEXICON_ROOTS` names the only roots scanned;
  - a second launch changes nothing and does not report its own links;
  - an unwritable hooks dir never fails the launch (rc 0, stdout only the pane id); a failed new-session installs nothing.
- `tests/test-lane-registry.sh` 172/0 and `tests/test-lane-slice.sh` 175/0, unchanged.

**Mutants (on copies, one at a time):**
- 7 for the stamp gate, all caught:
  - pattern dropped; repo scope dropped; case folding dropped;
  - narrowed to validator/schema file names; narrowed to `.go` files;
  - unanchored; catalog/ added.
- 18 for the hook, all caught:
  - not called; called after a failed launch; notes on stdout; notes lost;
  - start dir dropped; depth 2 dropped; roots not split; roots override ignored; override added to the defaults;
  - taken where it starts instead of at the top; no catalog check; the worktree's own git dir instead of the common one;
  - `core.hooksPath` ignored; separate git dir not refused; an existing pre-commit overwritten;
  - own link reported as kept; wrong link target; a failed install not reported.

**Not covered:**
- A real launch.
- `lexicon validate` itself (the fixture hook is a stand-in that exits as told). With no binary built, the real hook falls
  back to `go run`: slow, and it needs go on PATH.
- A host reaches clones other than the lane's own only when it sets `LANE_LEXICON_ROOTS` in the launcher's environment.
- A stack or owner change in catalog data: no path rule can tell it from other data, so it stays the lane's own ask.

## 2026-12-27: merged with main, and the installer scoped to the lane's own clone

**Order:** Sen 2026-12-27 00:1x: suites stay hermetic, and the installer is scoped to the lane's own clone unless it is
given a root.
- Main merged in. On main every merge needs a stamp (Flow 696adf23). The lexicon rows of `tests/test-pr-merge-stamp.sh`
  now pin that: unstamped catalog-only, non-`go/` and other-repo merges get main's plain refusal, with no path listed;
  `go/` paths are listed as schema/validator paths and counted on the stamp line. Red over main's `pr-merge.sh`: 10
  rows.
- Run outside `tests/run.sh`, main's `test-lane-session-key.sh` reached `launch()` with the real HOME and linked the
  hook into that host's lexicon clones (the links were removed). Every suite, perturb and probe that can reach
  `launch()` now exports `LANE_LEXICON_ROOTS` empty (section 9 of `test-lane-lexicon-hook.sh` lints it).
- `lane_lexicon_hooks` has no default root: unset or empty, the candidate is the start dir alone. Section 10 pins it:
  roots unset, clones under the test HOME's `work/` and `Projects/` get no link and no note, and the lane's own clone
  gets the hook (red first: 4 failed on the default roots). Sections 1-5 pass their roots explicitly.
- Oracle rows on the scoped installer (2026-12-27; red first: 6 failed on the scoped head):
  - a lane started in a git worktree whose main clone lies outside the start dir linked the hook into the main clone's
    common hooks dir. Now a worktree links only when its main clone's work tree is the start dir, under it, or under a
    listed root; otherwise it is left out with a note (section 11, and section 1's second worktree). No per-worktree
    `core.hooksPath`: it needs `extensions.worktreeConfig` in the shared config, another write into the main clone;
  - `LANE_LEXICON_ROOTS` was split by an unquoted loop, so a root glob-expanded. It is now read with `read -ra` into
    literal paths: no glob or `~` expansion, and a path holding a space cannot be named (section 12, and the header);
  - mutants, all caught: the worktree check dropped (5 failed), the unquoted loop back (1), roots not a scope (3), the
    start dir not a scope (1), the scope prefix without its trailing slash (1: a sibling `lane-main` beside `lane`).

## 2026-12-29: main merged in (drain-gpu1, finish register)

- Main merged at d365797e. One textual conflict, in `tests/test-pr-merge-stamp.sh`:
  - the fake-tool setup now keeps main's local-gate-status poster (`$t/lgs`) and this PR's `${REPO-o/r}` in `run()`;
  - at the end, this PR's lexicon rows come first, then main's `--gated-sha` rows (Flow 343a0ea8).
  - Result: pr-merge-stamp all ok.
- Section 9 went red on the merge: main has four new suites that reach `launch()` without the export:
  `perturb-lane-model.sh`, `test-lane-launch-diff-panel.sh`, `test-model-default-check.sh` and `test-perturb-lane-timeout.sh`.
  Each now carries the export line. test-lane-lexicon-hook went from 42/1 to 43/0.
- The hooks dir of gpu1's one real lexicon clone (`~/Projects/lexicon.realm.watch`: 14 entries, no link) was read before
  and after the lane suites ran outside `tests/run.sh`, and it was unchanged.
