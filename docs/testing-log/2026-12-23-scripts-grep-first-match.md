# scripts/: no grep piped into head -1; the lint now covers scripts/ too (2026-12-23)

**Suite:** `tests/test-grep-first-match.sh` (from #622; it now scans every file under `scripts/` as well as `tests/*.sh`).
The `scripts/` lines were named out of scope on #622. Why the shape fails (an early `head` breaks grep's write, rc 2 or
141, so a pipeline under pipefail goes red at random) is in `2026-12-23-tests-grep-first-match.md`.

## The lines

The `scripts/` part has seven lines in five files. `friction-row.sh` and `lane-style-hook.sh` set pipefail. `lib.sh` is
sourced, so it runs under whatever its caller sets. `gh-paced.sh` and `callwatch.sh` set neither, so there the shape was
latent. Each line became a form that has no early reader:

| file | line | form now |
|---|---|---|
| `scripts/friction-row.sh` | `http_status` | `grep -m1 -oE …`, then the first match by `${s%%$'\n'*}` (`-o` can give two on one line) |
| `scripts/gh-paced.sh` | `retry_after` | `grep -m1 -ihE … \| tr -cd '0-9'` (tr reads everything) |
| `scripts/lane-style-hook.sh` | the lead record's `session=` and `pane=` | `sed -n '/^session=/{s/^session=//p;q}'` (sed stops by itself) |
| `scripts/lib.sh` | `dreamteam_current_team` | `grep -rl` whole, then the first file by `${hit%%$'\n'*}` (`-m1` does not bound a list of files) |
| `scripts/gpu/callwatch.sh` | the docker id, twice | `grep -m1 -o …`, then the first match |

The two lane-style lines are `sed | head`. The lint finds them because the `grep -c` earlier on the line reaches across
`$(`, which #622 kept on purpose. They are rewritten anyway: the hazard is the same one.

The rewrites give the same output as the old forms. I compared each old and new form on 16 inputs with zero, one and
several matches, including two statuses on one line, two `session=` lines, an empty first `session=`, two team configs
naming one id, and two docker ids. All 16 agreed. That comparison was a one-off script, not a suite.

## A gap in the lint, found while adding these

A grep segment was allowed to run over a later grep. In `$(grep -m1 a f):$(grep b f | head -1)` the match began at the
first grep, its `-m1` excused the pair, and the unbounded second grep was never seen. The segment may no longer contain
another `grep`, so the match starts at the last grep before the head. #622's own harness had one such line, hidden by this
gap (`perturb-grep-first-match.sh:33`, a mutant's to-text). It and three new to-texts now carry `# grep-head-ok:`.

Two fixture lines were added: that shape must be found, and the same shape with a bounded second grep must not. The fixture
is now six found and nine not found.

## Red first

- The new lint over main's `tests/` and `scripts/`: 1 passed, 2 failed. The failures are the seven `scripts/` lines and
  the hidden harness line. At the head it is 3/0, with 114 `.sh` files of 158 under `scripts/` scanned.
- The scan fails if it sees fewer than 20 `.sh` files: a scan that cannot see the tree is a broken instrument, not a green.
- The suites that reach the changed lines all pass at the head:

| suite | result |
|---|---|
| grep-first-match | 3/0 |
| friction-row | 199/0 |
| gh-paced | 49/0 |
| lane-style | 98/0 |
| gpu | 404/0 |
| gates | 164/0 |
| roster | 54/0 |
| lessons | 56/0 |

- `tests/perturb-grep-first-match.sh` (by hand): baseline green, then 14 red, 0 still green, 0 not applied. It now copies
  `scripts/` with `tests/`. The mutants are #622's six (the `$( )` one repointed at the new segment), each of the seven
  `scripts/` lines put back as on main, a bounded earlier grep excusing a later one, and a scan that no longer reaches
  `scripts/`.
  - A first gh-paced mutant that only dropped `-m1`, and another that only added the head back, stayed green. The lint
    was right: neither is the shape. Main's line is both changes at once, and that is the mutant now.

## Not covered

- The comparison of old and new forms is by hand, not a suite.
- The changed `scripts/` lines are bounded by what they read (one error file, one header block, a small record, a
  cgroup file). None of them was seen failing; this change removes the shape so that none can.
- `printf … | grep -q` and other early readers fed by a pipe are still not linted, as on #622.
