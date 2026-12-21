# heavy-run --small on a lane host that is also a gate host (2026-12-21)

**Order:** the lead's ruling of 2026-12-21 03:43 (option c). `--small` was refused on every host in `HEAVY_RUN_HOSTS`, and the perturb
bar refuses a heavy perturb or mutant job on those same hosts. So a lane whose own host is a gate host (serialhub) could run its
mutant records nowhere on its own host. Round 2 follows the cross-model review of round 1 (MERGE-AFTER-FIXES): host lists must not
fail open, the boundary is written down, and more literal controls were added. Round 3 follows the review of round 2
(six findings): both lists are read before any class runs, host names are checked label by label, this host is found by
one identity, and a heavy run with no host name is refused.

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
- **Review round 2, fixed in round 3.**
  - Both lists, and an explicit `--host`, are read once, right after the options and before any class goes its way. A bad
    entry in either list is 22, with no job, no ssh and no unit, for every class: a heavy job here, `--host auto`,
    `--host NAME`, `--detach`, and `--probe` (heavy or small). Before, a heavy job never read `HEAVY_RUN_LANE_HOSTS`, and a
    heavy `--probe` read neither list: `HEAVY_RUN_LANE_HOSTS='bad/name'` with an ordinary heavy job ran it.
  - A host name is checked label by label: each label 1-63 of a-z, 0-9 and hyphens, no edge hyphen, none empty; one root
    dot allowed at the end; 253 at most without it. The same rule covers list entries and `--host`. Before, one pattern for
    the whole name refused a valid FQDN longer than 63, and let `gpu0-`, `gpu0..example` and `gpu0.-example` through.
  - This host is found by one identity everywhere: lowercased, the short name (what comes before the first dot, so the
    root dot goes with the domain). It is used for the `--small` refusal, the lane list, the perturb bar, `--host NAME` and
    `--host auto`. ssh still gets the name as written. Before, `--host LH` on host `lh`, `--host lh.example`, `--host lh.`,
    and an auto entry `lh.example.` went over ssh instead of running here.
  - A run that cannot read this host's name is 22 for a heavy job too (the same message as `--small`: "cannot read this
    host's name"). The check covers every run and `--probe --small`. A heavy `--probe` runs nothing and still answers.
  - `--host auto`: order, selection, the look and the wait are unchanged for lists of lowercase short names. What changed:
    how entries are read (separators and case, round 2), which names are accepted (labels, round 3), and how this host is
    found (identity, round 3). An entry `lh.example.` on host `lh` now runs here, where round 2 used ssh.
- **The boundary (round 2).** Under the default lists, gpu0 and gpu1 refuse `--small`, and every gate host refuses a heavy perturb or
  mutant run. Both lists are the caller's own environment, so a same-user caller who sets them decides the exception
  (`HEAVY_RUN_LANE_HOSTS=gpu0` lets `--small` run on gpu0). That is configuration authority, the same that already sets the lock
  paths, PATH and CMD. It is not a privilege boundary. The script header says so.
- No guard path, so the guard round cap does not apply.

**Suites:** `tests/test-heavy-run.sh`, new sections 18h, 18i and (round 3) 18j, plus 15m; 256 checks in all. Section 18 exports
`HEAVY_RUN_LANE_HOSTS=""`, so 18e's refusals, which use the real short name, do not change with the host that runs the suite. The
host name always comes from the stub `hostname` (`STUB_HOSTNAME`), never the machine's own.
- Round 1, red first: the new test against origin/main's script gave 157 passed and 7 failed; green was 165/0.
- Round 3, red first: the round-3 test against round 2's script (d9b47b6) gave 222 passed and 34 failed, all in the new
  section 18j (64 checks). By finding: lists read before every class 6 of 14 red (the rest are bad gate entries the heavy
  bar already read, `--probe --small`, and controls); host names by label 15 of 33; one identity 7 of 10; no host name 6
  of 7 (the heavy `--probe` control passes). Green: 256/0.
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
  - a gate or lane entry that is not a host name: 22, said, on any host. Round 2 covered `--small` (both lists) and heavy
    (the gate list only). Since round 3 it covers both lists for every class: a heavy job here, `--host auto`,
    `--host NAME`, `--detach` (no unit started), `--probe` and `--probe --small`;
  - host names (round 3): a name longer than 63, one of exactly 253, and the same with a root dot are accepted, in a list
    and as `--host` (reached over ssh as written); `gpu0-`, `gpu0..example`, `gpu0.-example`, `gpu0.example-`, `-gpu0`,
    `gpu0..`, `.`, a 64-char label, a 254-char name (with and without root dot) and `gpu_0` are 22, in a list and as
    `--host`, with no ssh;
  - one identity (round 3): on host `lh`, `--host LH`, `lh.example`, `lh.` and `LH.Example.` run here with no ssh; so do
    `--host LH` and `--host lh` on host `LH`, and `--host auto` with entries `lh.example.` or `Lh.Example.,go`. Control:
    `--host Go.Example.` goes over ssh, as written. A heavy perturb aimed at `--host LH.Example.` (gate `lh`) is barred;
  - no host name (round 3): a heavy job here, with `--host auto` or with `--host go` is 22 and said, with no ssh;
  - `--host auto`: an upper-case comma and newline list is read entry by entry, and host name `LH` matches entry `lh` and runs here,
    never over ssh;
  - a gate-only host beside a lane host: 22, said; a heavy perturb aimed at a lane+gate host (this host, `--host NAME`,
    `--host auto`): 22;
  - an empty lane list: 22 again, and an empty list is not read as the default; a lane host off the gate list behaves as before;
  - the defaults: lane list `serialhub`, a host on both lists runs `--small`, a default gate-only host refuses.
- Negative controls: a lane host off the gate list (small and heavy); serialhub running a mutant command under `--small`; a comma
  and semicolon lane list admitting its host.

**Mutants:** `tests/perturb-heavy-run.sh`, 112 in all.
- Round 1 added 7: lane list not read, every gate exempt, lane name not short, default changed, empty is default, lifts the heavy
  bar, refusal unsaid. At 1f4e593 the whole runner ran on another host under `heavy-run --small`: control green in 74 s, 88/88 RED,
  problems 0.
- Round 2 adds 11:
  - `lists: newline ends a list`, `lists: comma not a separator`, `lists: entry case kept`, `lists: bad entry dropped`;
  - `small: host case kept`, `bar: host case kept`;
  - `small: gates own reader`, `lane: own reader`, `bar: own reader`, `auto: own reader`;
  - `auto: this host by case`.

  `lane: every gate exempt` was repointed at the changed line.
- Round 3 adds 13, one per new branch:
  - `lists: a probe skips them`, `lists: heavy skips lanes`;
  - `name: whole-name rule`, `name: edge hyphen`, `name: empty label`, `name: label over 63`, `name: no length cap`,
    `name: no root dot`, `name: two root dots`;
  - `ident: not short`, `run: this host as written`;
  - `heavy: no name, no refusal`, `probe: no name refused`.

  Fifteen were repointed at the lines round 3 changed, each at the same rule. Thirteen keep their names: `this host over ssh`,
  `bad host name accepted` (now the explicit `--host` check), `this host recapped`, `small: gate refusal gone`,
  `small: gate name not short`, `small: no name, no refusal`, `lane: list not read`, `lane: every gate exempt`,
  `lane: name not short`, `lane: lifts the heavy bar`, `bar: own reader` (the bar's loop reading the raw list),
  `auto: own reader`, `auto: this host by case` (the look's identity). Two were renamed as they moved:
  `small: host case kept` is now `ident: case kept`, and `bar: host case kept` is now `bar: host as written`.
- All 112, and the 32 of `tests/perturb-heavy-run-capacity.sh`, were checked statically at the round-3 head. Each old text
  occurs exactly once, and each mutated copy passes `bash -n` and differs from the script. No mutant has been run at
  round 2 or round 3; the runner is a by-hand step on a lane host.

**The runner's control (a test fix, no script change):** the first mutant record at the round-3 head was void: its
positive control, the unmutated suite, failed one case. The cause was found by running that control with its output
kept: case 15m's second check passed `$T/w15m`, the output file the first 15m check had just written, as a CMD word.
The perturb bar reads a readable CMD word as a job script, and that file held a path under `$T`. The runner's temp dir is
named `perturb-heavy-run.d.*`, so under the runner (and only there) the bar refused the job, and the suite went 255/1.
The same suite with its temp dir under any other name passed 256/0 twice. The test now removes `$T/w15m` before the
second check. The bar itself is unchanged: reading a readable argument as a job script is its documented rule.

**Not covered:**
- a real gate host (the host name is stubbed);
- a host whose `hostname -s` differs from its entry other than by case or domain (an alias);
- a same-user caller who changes the lists on purpose: that is configuration, not something the script refuses;
- the round-2 and round-3 mutants' red, until the runner is run.
