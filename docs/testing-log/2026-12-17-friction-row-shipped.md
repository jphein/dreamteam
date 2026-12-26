# 2026-12-17: friction-row.sh --shipped and --count

**The order:** Sen 15:4x on 2026-12-17 (G1 scope): TOOLING-FRICTION.md has no status column, so "tooling fixes shipped" can't
be counted cheaply. Add a `--shipped <row-sha-or-key> <fix-sha>` verb that appends `fixed: <sha> <date>` to the row's fix
cell on main (same contents-API path), plus a count mode the 08:11 pass can call; red-first test.

**The rule now:**
- `--shipped <row> <fix>`: `<row>` is the commit that added the row (7-40 hex; that commit must have added exactly one dated
  row to the ledger, and that row must still be on main byte for byte) or a key, a plain string found in exactly one dated row
  (`| YYYY-…`; the header is not a row). `<fix>` is a sha or `owner/repo@sha`. The row's last cell gains
  `; fixed: <fix> <YYYY-MM-DD>`. The same fix on the same row again is 4; a different fix is appended after the first.
- Same path as a new row: one read with the blob-sha check, one PUT carrying that sha, a 409 read again (three tries, then 5).
  `--dry-run` shows the new row and sends nothing.
- `--count [--since YYYY-MM-DD]` reads main and prints one line, `shipped=N since=D marked=M rows=R`: a dated row counts by its
  LATEST `fixed: <sha> <date>` mark, `--since` inclusive. Free-text "fixed" (every row before this PR) is not a mark, so the
  count starts at 0 on main (live read 2026-12-17: `shipped=0 since=all marked=0 rows=673`).
- Argument shapes (a fix that is not a sha, an empty or multi-line key, a stray argument, `--since` without `--count` or not a
  date, `--shipped`/`--count` with `--row-file`) are 22 before any call.
- The read and the PUT are now two functions (`read_main`, `put_main`) shared by both writers; the row writer's behaviour is
  unchanged (its 43 checks pass as before).

**Suite: `tests/test-friction-row.sh`, 74 checks** (43 before). The stub gh answers `repos/…/commits/<sha>` from a fixture.
Red first: the 31 new checks run against main's script gave 18 FAIL (the rest are refusals main also gives, as usage errors).

**Mutants: `tests/perturb-friction-row.sh`, 48 red, 0 still green, 0 not applied** (30 before; two retry mutants repointed
from `continue` to `return 1`, the dry-run mutant given more context since the text now appears twice; 18 new).

**Not covered:** the live PUT of a mark (only `--dry-run --shipped 76b9812` was run against main: it found line 686, the
right row); a commit whose patch GitHub truncates (a very large ledger commit reads as 0 rows: 22, give a key); the 08:11
pass calling `--count` is the lead's.
