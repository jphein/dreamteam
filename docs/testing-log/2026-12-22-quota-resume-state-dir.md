# quota_resume.py: state and log out of the synced tree

**Order:** Flow 6b75702e (from c2f83cd2), Sen 2026-12-22 19:2x. The backup peer of the projects folder spent about one
core pulling 15 to 25 items a minute; one of the hottest was `scripts/quota_resume_state.<host>.json`, rewritten every
2 minutes by the quota-resume timer beside the script, in a Syncthing'd tree, so every peer pulled each write.

**Change:** with no `QUOTA_RESUME_STATE_DIR`, state and log go to `${XDG_STATE_HOME:-~/.local/state}/dreamteam/quota-resume`
(made 0700 by a run that writes; a dry run makes nothing). This host's old state file beside the script is read once
when the new one is missing and removed after the first write; another host's old file is left for that host. The old
log beside the script is left as it is (nothing writes it any more).

**Suite:** `tests/test-quota-resume.sh`, new section at the end (9 cases). The whole suite now exports its own
`XDG_STATE_HOME`, so no case (dry runs included, which read the state) can reach the real default dir.
- with no seam: the state and the log under `XDG_STATE_HOME/dreamteam/quota-resume`, nothing beside the script, the dir 0700;
- with no `XDG_STATE_HOME` either: `$HOME/.local/state/dreamteam/quota-resume`;
- a dry run creates no state dir (control);
- the move: this host's old state is carried into the new dir and then removed; another host's old file is left (control).

**Red first:** at main's script the 7 positive cases fail and the 2 controls pass.

**Mutants:** `tests/perturb-quota-resume-statedir.sh` (by hand), 8 mutants on a copy of the tracked tree: the default
beside the script again, `XDG_STATE_HOME` not read, the log left beside the script, the dir not 0700, a dry run making the
dir, the old state not carried over, the old state not removed, every host's old state removed.

**Not covered:** the live timer on a lane host after the merge (read back on the host: the new dir written, the old
file gone, and the disks pull rate after, on the Flow row); a host whose `$HOME` is unset.
