# tests/test-install-units.sh: one step installs a CHECK timer pair from the tree (2026-12-25)

**Order:** friction row 2026-12-14 01:49 ("dreamteam user units (deployed infra, by hand per host)"); PR #700 (opened
12-25 PST). Finished by drain-gpu1 (Sen 12-27 17:15, finish register, oldest first). Infra class: one independent read
before the merge.

**Change:** new scripts/install-units.sh `[--dry-run] install <name>... | check`. Every name is checked before anything
changes, and one bad name installs nothing. Checks: both units exist in the tree as regular files, not symlinks; a timer
is present; each ExecStart script path, with %h expanded, exists on this host; `systemd-analyze --user verify` passes on
a staged copy. Then each file is copied and renamed into place (never linked into a synced tree), daemon-reload runs, and
the timer is enabled --now with its next fire read back. `check` lists the dreamteam-* units that differ from the tree.

**Suite:** tests/test-install-units.sh, 22 rows, hermetic: a fake tree (CLAUDE_PLUGIN_ROOT), a fake HOME and
XDG_CONFIG_HOME, and stub systemctl and systemd-analyze on PATH.

**Checks (gpu1, main merged in, ce441e55):** 22/0. With no script: 0/1. Mutants, each red: symlink allowed (21/1); a
missing ExecStart path allowed (21/1); verify skipped (20/2); linked, not copied (20/2). gpu1's real
~/.config/systemd/user was unchanged by the runs (nothing newer than the run's start).

**Not covered:** a real systemd user manager (stubbed); a unit whose ExecStart is not a .sh/.py path; a host whose
`systemd-analyze` is older than `--user verify`.
