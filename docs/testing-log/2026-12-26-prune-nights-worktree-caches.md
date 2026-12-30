# scripts/lib/prune_nights.py: tool caches in an agent worktree no longer keep its clone (2026-12-26)

**Order:** PR #762 (opened 12-26 PST), part of #250. Finished by drain-gpu1 (Sen 12-27 17:15, finish register; Sen 12-29 01:38: red + mutants + own suites, then the cb12/cb13 train gate).

**Change:** in a linked worktree, an ignored entry under a tool-cache directory (`__pycache__`, `.pytest_cache`, `.ruff_cache`, `.mypy_cache`, `.hypothesis`, `.venv`, `node_modules`) no longer keeps its night clone. The next run rebuilds such a cache, and the clone still goes to quarantine first, for `--keep-days`.
- A cache counts only as a directory matched by a whole path component, so `.venv-notes/` doesn't count.
- It counts only with no `.git` anywhere below it.
- At its top it may hold only what its tool writes (CACHE_LAYOUT).
- One level down, a node_modules top directory must be a package, a scope, or .bin/.pnpm/.cache, and a .venv's lib holds only interpreter directories.
- Any other ignored file still keeps the clone (rule 5b). Four rounds of reading ended in r4 MERGE at b8e292d1.

**Checks (gpu1, main merged in cleanly; main didn't touch either file since b8e292d1):**
- test-prune-nights: 235 passed, 0 failed.
- The suite against main's prune_nights.py: 222/13.
- Mutants, all RED:
  - a file counts as a cache dir: 2 failing;
  - a substring, not a whole component: 22 failing;
  - a hand-made node_modules top dir passes: 2 failing.

**Not covered:** a real night run on familiar (the suite builds its own clones); a hand edit deeper than one level inside a real package (named in the contract header).
