# heavy-run: mutant-ok gate hosts (Flow 654c8f86)

**Suite:** `tests/test-heavy-run.sh` section 18m; mutants in `tests/perturb-heavy-run.sh` ("mutant-ok: …").

**Why:** the perturb bar refused every perturbation or mutant run on every gate host, so mutant runs had a single host.
When that host was dark for 3 h on 2026-12-30, every mutant run in the fleet stalled.

## Round 2 (the r1 read was CHANGES: a bar its own caller can lift is not a bar)

In r1 the set came from the caller's `HEAVY_RUN_MUTANT_HOSTS` and went over ssh, so any caller could widen it. In r2:
- **Host-owned.** The set is the host's own file, `MUTOK_FILE=/etc/heavy-run/mutant-ok-hosts`, one host list. It counts
  only when it is a regular file, not a symlink, owned by `MUTOK_OWNER=0` and writable by that owner alone; otherwise it
  is ignored and said. No file means an empty set, and the bar is as before. Both values are literal constants in the
  script, not environment. `HEAVY_RUN_HOSTS` and `HEAVY_RUN_LANE_HOSTS` have no host file today (script defaults plus
  environment), so this path is new.
- **Narrow only.** `HEAVY_RUN_MUTANT_HOSTS`, when set, must name the target too. An entry the file does not list is
  ignored and said. Set and empty turns mutant runs off.
- **Never over ssh.** A `--host` run is checked on the caller's side against the caller's own file, then on the far side
  against the far host's own file, so both files must list the target.
- **`MUTOK_NEVER=serialhub`** refuses even when its own file lists it: the lane host's heavy slot stays for gates; its
  mutants use --small and --long.
- **A bad entry in the file** (r2 fold) is treated like a wrong owner or mode: the file is ignored and said, an empty
  set, so mutant runs fail closed and every other run on the host goes on (never 22 for a file only mutant runs read).
  The check is `hostlist()` run in a subshell, so there is still one reader.

Red at bb999c98 (the rows only, against the heavy-run.sh of the merge of main):
- fixture: one `MUTOK_FILE` line and one `MUTOK_OWNER` line (the fixture copy points them at per-stub-host files);
- both are literal constants;
- the host's own file lists it: runs; by gate identity;
- caller env adds a host, with no file or with a file that lists another host: 22, said;
- a group-writable file, and a file another uid owns: ignored, said, 22;
- `MUTOK_NEVER`: 22 though listed;
- the queue row (75 at `--wait 0`);
- `--host`: no list in the ssh command; the far side has no file, so 22 there though the caller's file and env name it.

Kept green (they passed on the old code as well, and pin the narrowing side):
- an unflagged target beside a flagged one, `--host auto`, and no file: 22;
- caller narrows (another host, or set and empty): 22; naming the host keeps it;
- a bad env entry: 22;
- `--host gm` with the caller narrowed to go: 22 at the caller, nothing sent.

Folds after the r2 read (MERGE, three points), red at 7edbe1c7 against 42fd15ca:
- a bad entry in the host's own file: a gate run on that host still runs; the mutant run is 22 and says the file is
  ignored, naming the entry;
- `MUTOK_NEVER`'s refusal says its reason.

Added with them, green on 42fd15ca too: a symlink to a good file and a directory at `MUTOK_FILE`, each ignored as not a
regular file.

**Mutants (15):**
- the six of r1, re-anchored on the file's set: list ignored, any gate host, auto lifts too, raw names, no host list,
  over ssh (r1's "not over ssh" inverted: it puts the list back into the ssh command);
- added: env widens, narrow ignored, any owner, others may write, lead host listed, file from env, owner from env;
- added with the folds: any file kind (drops the symlink and regular-file check; the rows read the reason, since a
  symlink's own mode 777 and an unreadable directory would still be refused by later checks), bad entry stops all.

## Round 1

Red on main (commit 16fd057b): a flagged gate host runs a heavy perturb job, by gate identity; a bad entry is 22; the
queue row; `--host` carries the list. Kept green: an unflagged gate host beside a flagged one, `--host auto`, and no
list. Six mutants.

**Not covered:**
- The lane cap and the load hold for such a job: it goes through the ordinary heavy path after the bar, with no new
  branch, and `test-heavy-run-lane-cap.sh` and `test-heavy-run-admit.sh` cover that path.
- Writing the file on any host. That is deployment by root, one line per host; no host has it yet, so every host keeps
  the bar until one does.
- A same-user caller running a copy of the script it changed. The header says this is not a privilege boundary; the set
  is out of reach of heavy-run's own inputs (flags, environment, ssh).
