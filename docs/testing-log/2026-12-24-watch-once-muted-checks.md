# watch-once.sh muted check-fail names (2026-12-24)

**Order:** Sen 12-24 06:4x (the sweep's one improvement, lane lucid-voice). A check-fail the lead has RULED as known and repeating
(starred-cards, hourly since 01:34, ruled 01:5x) ended the sen watch every hour. Tooling class: gate line on the PR, then Sen's stamp.

**Suite:** `tests/test-watch-once-dedupe.sh`, cases 27 to 41 (52 checks in all; the first 26 are older entries' and unchanged).
Hermetic as before: the script runs whole from a copy of the tree under test, `sen-watch.sh` is a stub printing `$STUB_LINES`.
It pins:
- a line that STARTS `[check-fail] CHECK <name> ` for a muted name does not end the watch: the next unmuted line is the event (27).
- the muted line is still printed, on stderr, with ` (muted)` appended; stdout, the event stream, never carries it (28).
- nothing but muted lines: stdout empty, rc 1 as for any watch with no event, and the exit summary counts them in total and per name
  (`muted 3 check-fail line(s) (starred-cards x3)`) (29).
- an unmuted check-fail still ends the watch and nothing is said about muting (30).
- exact names only: a longer name is not muted by a shorter one and the reverse (31, 32).
- a line that merely QUOTES a muted check-fail (an agent-mail line) is still printed (33).
- a malformed entry (a glob, a path) mutes nothing (34).
- names from `scripts/watch-once.muted` (or `SEN_WATCH_MUTED_FILE`): comments, blank lines, a trailing comment on a name line (35);
  env (`SEN_WATCH_MUTED`) and file add up (36); a comma list in the env (41); a last line with no newline (40); a name written only
  inside a comment mutes nothing (39); no env and no file mutes nothing (37).
- the committed seed list holds the six ruled names (helpdesk-asks fleetwatch-run rum-tag vault-locked docuseal-cve starred-cards) and only names (38).

**Mutants:** `tests/mutants-watch-once-muted.py` (12), run by `tests/perturb-watch-once-muted.sh` under `heavy-run --small`. One is named
equivalent in the table: dropping the name-shape check in `mute_add` (the lookup is by the exact name a line carries, always a valid
name, so a malformed entry cannot match either way).

**Red first:** against main's script cases 27, 28, 29, 35, 36 and 38 fail (the others pass vacuously there: nothing is muted).

**NOT covered:** the live follower's own line format beyond the `[check-fail] CHECK <name> <state> · …` shape the suite's other cases
use; the serialhub mode (`watch-once.sh serialhub`), which shares the same loop but is run by the lead's untracked tool; whether the lead's
scratch wrapper's own muted set (the seed) still matches what it mutes today. A name is muted until someone removes it: the file
header says to add the date and the ruling and to REMOVE the name when the cause is fixed.
