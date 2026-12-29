# 2026-12-29 sen-stamp signed

**Order:** Flow 9358f391 (Sen, via the teamclaude lead ORD-W3-0005), from dt#835's r1 review (comment 8178839155) notes N1 and
N2: an unsigned `sen-stamp: <sha>` let any lane posting as the owner account stamp its own PR with plain gh, and stamp-guard
neither knew that shape nor saw a post made through `scripts/gh-paced.sh`.

**What changed:** `scripts/lead-stamp --sen-stamp` signs the stamp with the lead's existing ed25519 key (SSHSIG, namespace
`sen-stamp`, over `sen-stamp v1 <owner/repo lower-cased>#<N> <sha40>`) and posts two lines, `sen-stamp: <sha40>` and
`sen-stamp-sig: v1 <token>`; `scripts/pr-merge.sh` counts only that body and verifies the token against
`scripts/lead-stamp.allowed_signers` (the key's PUBLIC half; `$DREAMTEAM_STAMP_SIGNERS` in tests); `scripts/stamp-guard.py`
blocks a hand-typed `sen-stamp:` line and reads `gh-paced.sh` (directly or under a shell) as gh. Sen's order said HMAC; an HMAC
can only be checked where its key is, and pr-merge.sh runs on lane hosts, so the asymmetric key lead-stamp already holds (vault
item "lead-stamp ed25519 (familiar)", lead host only) signs instead.

**Suites:**
- `tests/test-pr-merge-stamp.sh`: unsigned refused and named; signed by the allowed key merges (also on --gated-sha); another
  key, PR, repo, a fully signed other sha, the head's line over another sha's signature, a changed token, a signed short sha, an
  extra line, a COLLABORATOR: refused; signers file missing or empty: exit 3; the repo ships the sen-stamp line. Every older
  positive and markup row now carries the signed body (fences, quotes, NULs, pages, CRLF between the lines), so they still test
  the whole-body rule; the old form's quirks (no space after the colon, upper case, short prefix) are refused.
- `tests/test-lead-stamp.sh`: the guard rows (sen-stamp inline, by file, by the lead; stamp posts through gh-paced.sh relative,
  by install path and under bash; ordinary gh-paced posts, reads and a mid-line mention pass); `--sen-stamp` posts the signature
  line, the token verifies only over its own message and namespace, no key refuses (3), a changed signature line on read-back is
  4, `--init` names sen-stamp; pr-merge.sh's own SIGNED_RE takes the posted body.
- `tests/oracle-stamp-guard.*`: the real gh-paced.sh in the sandbox; five cases (two stamp posts through it, two sen-stamps,
  one ordinary pacer post).
- The other suites that feed pr-merge.sh a stamp sign theirs with the throwaway key: pr-merge-base, -filelist-error,
  -gate-line, -local-gate, cascade-local-gate, pr-tools. `tests/lib/sen-stamp-key.sh` makes that key in the suite's own temp
  dir; no test reads a real key.

**Red first:** a2a13c68 (pr-merge-stamp 7 FAIL, lead-stamp 11 FAIL, oracle 2 FAIL-OPEN at main d365797e).

**Mutants:** by hand on familiar, ionice -c3, PYTHONDONTWRITEBYTECODE=1 and every `__pycache__` removed before and after each
mutant (FLEET-WARN-0040): see the PR body for the count. perturb-pr-merge.sh M16, M20 and M21 now mutate SIGNED_RE (STAMP_RE only
names an unsigned line in the refusal).

**Not covered:** a real stamp on GitHub verified by a real pr-merge.sh; realmwatch's copy of the allowed_signers line does not
carry the sen-stamp namespace (it does not need it: the infra gate reads the xreview stamp, not this one).
