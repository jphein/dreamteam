# hearth: one resolver for gitleaks 8.30.1 (2026-12-27)

**Order:** Flow 4e34f033 (Sen 11:1x; w3 order 12:25). On exchange (no mise, a source-built gitleaks whose `version` prints
"version is set by build process") tests/test-hearth-feed.sh failed 4 rows. Three were the redaction rows: an IndexError, a 0
count, a FileNotFoundError for ~/.local/bin/mise. The fourth, "an unreachable host keeps its last lanes", was a cascade: the
failed pass drops every pane line. The test and hearth_collect.py each hard-coded ~/.local/bin/mise. Exchange has since been
provisioned with mise; this is the hardening.

**Change:** `hearth_collect.gitleaks_cmd(home, path)` is the one resolver, used by the collector and by the test (from the REAL
home: run.sh points HOME at a private dir). Order: HEARTH_GITLEAKS (a seam); mise on PATH; <home>/.local/bin/mise (each
`mise exec gitleaks@8.30.1 -- gitleaks`); a gitleaks on PATH whose `version` prints 8.30.1 (a leading v allowed). Otherwise
there is none, and the reason names the paths tried and what the version said. With none, the collector runs no pass and
`redaction_error` names why. The test gives ONE FAIL with the host and the reason first, and the redaction rows then fail with
it (never a skip, as the suite header says).

**Suite:** tests/test-hearth-feed.sh, 8 new rows (99 in all):
- the resolver's order, five rows: mise on PATH first, then the home mise, then a versioned PATH gitleaks, a versionless one
  refused with its words, nothing at all;
- the seam wins;
- the collector with no seam, a home without mise and mise on PATH: no redaction error, and the PATH mise ran
  `exec gitleaks@8.30.1 -- gitleaks stdin`.

**Red:** b15a54cc on 7a18b99a: the 8 new rows fail. **Evidence by environment** (serialhub, by hand):
- exchange-like (only a source-built gitleaks on PATH, empty real home): 95/5, the reason row first, then the old 4;
- provisioned-like (an 8.30.1 release binary on PATH, no mise): 99/0.

**Not covered:** no run on exchange itself. The timing rows (tick, "flights: a hung raven costs under 3 s") are w4's (Flow
4e34f033); the flights row was seen to flake from a git clone on serialhub at load 13-17.
