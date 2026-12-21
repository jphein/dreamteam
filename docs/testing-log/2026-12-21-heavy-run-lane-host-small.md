# heavy-run --small on a lane host that is also a gate host (2026-12-21)

**Order:** the lead's ruling of 2026-12-21 03:43 (option c). `--small` was refused on every host in `HEAVY_RUN_HOSTS`, and the perturb
bar refuses a heavy perturb or mutant job on those same hosts. So a lane whose own host is a gate host (serialhub) could run its
mutant records nowhere on its own host. Round 2 follows the cross-model review of round 1 (MERGE-AFTER-FIXES): host lists must not
fail open, the boundary is written down, and more literal controls were added.

The spec:
- A new list, `HEAVY_RUN_LANE_HOSTS` (default `serialhub`). A host on both lists may run `--small` jobs, perturb and mutant jobs
  included, with the same small lock, queue, priority and memory floor as any other host.
- A gate-only host (gpu0, gpu1 by default) still refuses `--small` (22). The refusal says the host is in `HEAVY_RUN_HOSTS` and not in
  `HEAVY_RUN_LANE_HOSTS`.
- The perturb bar for heavy jobs is unchanged on every host. The lane list never lifts it.
- An empty `HEAVY_RUN_LANE_HOSTS` (set, but empty) gives the old behaviour: every gate host refuses `--small`.
- **Host lists (round 2).** One reader, `hostlist()`, serves the `--small` refusal, the perturb bar and `--host auto`, for both lists:
  - spaces, tabs, newlines, commas and semicolons all separate entries, and an empty entry is skipped;
  - every entry and this host's name are lowercased, then compared by short name;
  - an entry that is not a host name is 22 with CMD not run, never silently dropped.

  Before round 2, `read -a` saw only the first line (`$'serialhub\ngpu0 gpu1'` left gpu0 and gpu1 out), a comma list matched no
  host, and a host named `GPU0` matched no entry. Each of those failed open, for `--small` and for the heavy bar alike.
- **The boundary (round 2).** Under the default lists, gpu0 and gpu1 refuse `--small`, and every gate host refuses a heavy perturb or
  mutant run. Both lists are the caller's own environment, so a same-user caller who sets them decides the exception
  (`HEAVY_RUN_LANE_HOSTS=gpu0` lets `--small` run on gpu0). That is configuration authority, the same that already sets the lock
  paths, PATH and CMD. It is not a privilege boundary. The script header says so.
- No guard path, so the guard round cap does not apply.

**Suites:** `tests/test-heavy-run.sh`, new sections 18h and 18i, plus 15m; 192 checks in all. Section 18 exports
`HEAVY_RUN_LANE_HOSTS=""`, so 18e's refusals, which use the real short name, do not change with the host that runs the suite. The
host name always comes from the stub `hostname` (`STUB_HOSTNAME`), never the machine's own.
- Round 1, red first: the new test against origin/main's script gave 157 passed and 7 failed; green was 165/0.
- Round 2, red first: the round-2 test against round 1's script (1f4e593) gave 180 passed and 12 failed. The 12: the `--host auto`
  comma and newline list; `GPU0` for `--small` and for the heavy bar; upper-case entries; the multi-line and comma lists, each for
  `--small` and for the heavy bar; a bad gate entry, for `--small` and for heavy; a bad lane entry; `--host auto` finding this host
  by case. Green: 192/0.
- `tests/test-heavy-run-capacity.sh` is unchanged and stays green (57/0) against the new script.
- The checks pin:
  - a lane+gate host: `--small` runs a perturb-named job and a job script whose non-comment line runs one (dotted entries included),
    still under `ionice -c3 nice -n 15`, on the small lock with `class=small`;
  - gpu0 and gpu1, written out literally, with both lists unset: a perturb-named and a mutant-named command are each 22 under
    `--small` and each barred as heavy jobs;
  - serialhub with both lists unset: a heavy job script whose text runs a perturb is barred, a heavy mutant command is barred, and
    `--small` runs the mutant command (control);
  - case: host name `GPU0` refuses `--small` and is barred as heavy; host name `SERIALHUB` runs `--small`; entries `SERIALHUB GPU1`
    still refuse on gpu1;
  - separators: a multi-line list, a comma list, and semicolons with a tab and an empty entry, each refused for `--small` and barred
    for heavy on the host they name; a comma gate list with a semicolon lane list admits the lane host;
  - a gate or lane entry that is not a host name: 22, said, on any host, for `--small` and heavy;
  - `--host auto`: an upper-case comma and newline list is read entry by entry, and host name `LH` matches entry `lh` and runs here,
    never over ssh;
  - a gate-only host beside a lane host: 22, said; a heavy perturb aimed at a lane+gate host (this host, `--host NAME`,
    `--host auto`): 22;
  - an empty lane list: 22 again, and an empty list is not read as the default; a lane host off the gate list behaves as before;
  - the defaults: lane list `serialhub`, a host on both lists runs `--small`, a default gate-only host refuses.
- Negative controls: a lane host off the gate list (small and heavy); serialhub running a mutant command under `--small`; a comma
  and semicolon lane list admitting its host.

**Mutants:** `tests/perturb-heavy-run.sh`, 99 in all.
- Round 1 added 7: lane list not read, every gate exempt, lane name not short, default changed, empty is default, lifts the heavy
  bar, refusal unsaid. At 1f4e593 the whole runner ran on another host under `heavy-run --small`: control green in 74 s, 88/88 RED,
  problems 0.
- Round 2 adds 11:
  - `lists: newline ends a list`, `lists: comma not a separator`, `lists: entry case kept`, `lists: bad entry dropped`;
  - `small: host case kept`, `bar: host case kept`;
  - `small: gates own reader`, `lane: own reader`, `bar: own reader`, `auto: own reader`;
  - `auto: this host by case`.

  `lane: every gate exempt` was repointed at the changed line.
- All 99, and the 32 of `tests/perturb-heavy-run-capacity.sh`, were checked statically to apply exactly once. The round-2 runner
  has not been run; that is a by-hand step on another host.

**Not covered:**
- a real gate host (the host name is stubbed);
- a host whose `hostname -s` differs from its entry other than by case or domain (an alias);
- a same-user caller who changes the lists on purpose: that is configuration, not something the script refuses;
- the round-2 mutants' red, until the runner is run.
