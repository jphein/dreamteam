# Testing log, one file per PR

From 2026-12-15 (Sen 16:23) each PR that adds or changes a suite writes its entry as its OWN file here, so two PRs never edit the same
file. `docs/TESTING-LOG.md` holds every earlier entry and is frozen.

**Name:** `YYYY-MM-DD-<slug>.md` (lowercase letters, digits and hyphens; the date is the PR's opening day, the slug names the suite
or the change: `2026-12-15-open-work-forks.md`). `tests/test-testing-log.sh` refuses any other name in this directory.

**Body:** what the old log's entries said, in the same shape: the suite (`tests/test-<thing>.sh`) and what it pins, the checks and
mutants (red first), what is NOT covered, the PR number and the source of the order (friction row, Sen's time). One entry per file; a
PR that touches three suites writes one file naming all three. Read the entry for the suite you change before you change it
(`ls docs/testing-log/ | grep <thing>`, then the older log).

Why a directory and not `.gitattributes`: GitHub's merge button and its mergeable check do not use `merge=union` or any merge driver,
so the PR still shows as dirty there even where a local `git merge` resolves it.
