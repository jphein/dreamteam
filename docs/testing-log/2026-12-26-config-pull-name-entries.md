# tests/test-sync-phase2.sh: config-pull names each local edit and skip (2026-12-26)

**Order:** issue #269 part 2 (the config-pull line counted local edits, but nothing named them); PR #753 (12-26). Finished by
drain-gpu1 under Flow b1bdfcd1 (Sen 12-28 18:48).

**Change:** scripts/lib/config_deploy.py prints one `EDIT <path>` per local edit and one `SKIP <path>` per tracked entry it did
not handle, on stderr, at most 50 (NAME_CAP), then `... and N more entries not named`; control characters in a path print as `?`.
scripts/config-pull.sh no longer sends the core's stderr to /dev/null, so the names reach the journal. The CHECK line (stdout)
is one line and unchanged.

**Suite:** three rows in tests/test-sync-phase2.sh: the named entries for a local edit and a symlink; config-pull's stderr
carries them while its stdout stays the one CHECK line; 57 entries name 50 and say "... and 7 more".

**Checks (gpu1, main merged in, c17d5114):** sync-phase2 186/0 at the head (161 s); with main's config_deploy.py and
config-pull.sh in place, 183/3, all three new rows red (`named entries: ''`, `cp stderr: ''`, `cap: 0 named of 57`).

**Not covered:** the journal itself (the test reads config-pull's stderr, not systemd's capture). A core traceback now
reaches the journal too, which is intended but was not exercised.
