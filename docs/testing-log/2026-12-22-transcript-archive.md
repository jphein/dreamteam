# transcript-archive: move this host's big, finished, mined transcripts to the archive

Order: Flow row de3e7154 (Sen 12-21 13:31; dry run the default, red first, one xreview, the first real run on Sen's go).

**Suite:** `tests/test-transcript-archive.sh` (28 checks; PATH-stubbed `curl` for the palace, `ssh`, the lane registry, the
origin filter and `rsync`; every path is a temp dir, nothing real is read or written).

What it pins:
- Dry run is the default: the file is listed as `would archive`, nothing is copied or removed.
- `--real` moves a file. The copy lands at `<dest>/<host>/<project>/<sid>.jsonl`. The archive's own sha256 and size must equal
  this host's. Then a 1-line `.archived` marker carrying the sha256 is written, and only then is the source removed.
- A file under the size floor is not listed at all.
- Each guard below keeps the file and names the reason in its line:
  - live by a `sessions/<pid>.json` of a RUNNING pid (control: a dead pid's sessions file does not protect it)
  - named by any lane-registry record, on any host
  - a lane registry that cannot be read
  - named by `lead.session`
  - another host's transcript by Syncthing's record (an origin error moves nothing and exits non-zero)
  - changed within the quiet window
  - held open by a process
  - the palace holds 0 drawers for it
  - the palace is unreachable
  - the palace has no key
  - the mining lag is over the bound
  - free space at the archive is under the file plus the floor
- A copy whose sha256 does not match keeps the source (rc 1, no marker).
- A source that changed after the copy is kept (rc 1).
- A different file of that name already at the archive is never overwritten.
- A symlinked transcript is not followed.
- A `host:/dir` destination goes over ssh, with the sha256 taken there.
- Two candidates with stdin readers inside the loop (an ssh and a curl stub that read stdin) are both archived. Every
  command at the destination runs `ssh -n`. (Found by the first dry run on the fleet host: an ssh in the free-space
  step read the candidate list, and 4 of 17 files got no line.)
- The origin filter is asked with `--last-writer`. That rule is `st_origin.py`'s new opt-in `last_writer_is_me`:
  modifiedBy is this device, whatever other counters the vector holds. Its 7-case table includes a mixed vector the
  strict rule still refuses. (Found the same way: two finished sessions on the fleet host carry one old counter of
  another host, so the strict rule left them archivable nowhere.) transcripts-push keeps the strict rule.
- No destination configured (TA_DEST or `.transcriptArchive.dest` in the host's overlay) exits 2 and touches nothing.
- An unknown flag exits 2 and touches nothing.

**Mutants:** `tests/perturb-transcript-archive.sh`, 28, one per rule, all applied once and all red (control green in 2 s):
dry run not the default · size floor ignored · another host's file moves · origin error read as mine · registry failure
ignored · sessions file not read · dead pid still protects · lead.session not read · registry not read · quiet window
ignored · open holder ignored · palace failure moves · 0 drawers moves · lag ignored · no key still asks · free space
ignored · clash overwritten · copy not proven · source change not seen · no marker · source not removed · dry run moves ·
remote not over ssh · unknown flag accepted · no destination still runs · the list shares stdin · strict origin rule · ssh may read
stdin.

**Live (by hand, dry run, on a lane host, 2026-12-22):**
- 17 transcripts over 200 MB, 0 would be archived, 17 kept:
  - 15 are another host's by Syncthing's record (~/.claude syncs, so removing one here would remove it fleet-wide).
  - 1 is live (a running session's sessions file).
  - 1 (a finished session) changed 307 min ago, inside the 24 h quiet window.
- The palace instrument was checked against a real 740 MB transcript: 31,777 drawers, lag 0.

**Not covered:**
- A mutant of `st_origin.py`'s `last_writer_is_me` (the runner mutates the script only; the table pins it).
- A real `--real` run against the archive host (Sen's go).
- A holder of another uid (it cannot write this user's files).
- An rsync killed mid-copy at the archive: rsync's own temp file, never the final name, is left there. The sha256 check
  refuses a partial final file.
