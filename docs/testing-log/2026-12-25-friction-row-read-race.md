# friction-row.sh: a sha and content that disagree are read again (2026-12-25)

**Suite:** `tests/test-friction-row.sh`, section 9 (two new checks) and section 14 (one new check).

**Why:** `read_main` takes the blob sha, then the raw content, in two calls. A commit by another writer between them made
the content fail its hash and every mode exit 3 ("a partial read"); the 409 retry in `put_main` never covered that path.
Friction row of 2026-12-19 09:1x (4 of 8 `--dated` marks failed). PR 674.

**What it pins:**
- 9: one foreign row between the sha and the content read: both read again (two sha reads), one PUT, both rows on main;
- 9: the reads keep disagreeing: three sha reads, then 3, nothing sent;
- 14: `--dated` with one foreign row between the reads: the due mark and the foreign row both on main;
- control (kept): a truncated content read every time still exits 3 with nothing sent.

**Stub seam:** `$FX/metarace` in the stub `gh` (how many more times a foreign row lands right after the sha is answered).

**Mutant:** `[ "$reads" -lt 3 ]` to `-lt 1` (no re-read), on a copy of `scripts/`: red, 3 checks.

**Not covered:** a real GitHub race; only the stub stands in for it.
