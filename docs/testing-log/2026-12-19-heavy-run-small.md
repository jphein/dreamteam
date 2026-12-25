# heavy-run --small, a size class for short jobs (2026-12-19)

**Order:** Flow bf75f578, the lead's order of 2026-12-19 21:5x. A job that needed only seconds per mutant sat a day in a gate host's
heavy queue and gave up with 75 after 4 h; run on the caller's host under ionice, it finished in 9 min.

The spec:
- `--small` runs the job on this host, never on a gate host. It refuses `--host`, and it refuses (22, with the reason) when this host's
  short name is in `HEAVY_RUN_HOSTS` (default as in the script).
- The job always runs under `ionice -c3 nice -n 15`.
- Small jobs run one at a time on their own lock (`HEAVY_RUN_SMALL_LOCK`, default `~/.cache/heavy-small.lock`), through the same
  flock, queue and holder code as heavy jobs.
- `--detach`, `--wait` and `--who` behave as before.
- The class is named on the pick line, in the holder file and on a detached unit's first line; a heavy run is otherwise unchanged.
- No guard path, so the guard round cap does not apply.

**`--probe`:** `--probe --small` asks the small lock and says `heavy-run: free (class small)` or `busy: <holder>`. Nothing reads it
yet: `--host auto` probes gate hosts for heavy jobs only, and a small job never leaves this host, so no picker needs it. It costs one
branch and lets a person or a script ask before starting a small job. A heavy `--probe` prints exactly what it printed before.

**Suites:** `tests/test-heavy-run.sh`, section 18 (new); 140 checks in all.
- Red first: 119 passed, 20 failed against the unchanged script. Green: 139/0 at the fix, 140/0 with the empty-name check added with the
  mutants.
- Stub `ionice` and `nice` sit first on PATH, as 16c stubs `env`. They log their arguments and run the rest, so no check reads a
  real priority: a suite run under `ionice -c3` itself would hide a dropped `ionice`. A stub `hostname` plays a gate host for the
  default list. The checks pin:
  - a small job: CMD's own status and arguments, exactly; run as `ionice -c3 nice -n 15 -- CMD`; the pick line
    `heavy-run: on this host (NAME), class small`;
  - a heavy run: no ionice or nice added, nothing said;
  - the holder line says `class=small` or `class=heavy`;
  - its own lock:
    - with the heavy lock held, a small job runs and `--probe --small` is free;
    - with the small lock held, a second small job is 75 with `--wait 0` and names the holder, waits its turn otherwise
      (`one small job per host`), and a heavy job still runs;
    - the default path is `~/.cache/heavy-small.lock`, never the heavy one;
  - refusals (22, CMD never run, no unit started):
    - with `--host auto` or `--host NAME`;
    - this host in the list, by short name (a dotted entry included), with `--detach` as well;
    - this host in the default list;
    - no readable host name;
    - a host not in the default list runs (negative control);
  - the usage line names `--small`;
  - under the attached cap the inner run stays small (its lock, its class), and is capped once;
  - `--detach --small`:
    - the unit's run carries `--small`;
    - the caller's line says `class small`;
    - the log's first line is `heavy-run: unit UNIT, class small, started TIME`, and its last line is the job's status;
    - a heavy unit's first log line says `class heavy`.
  - The `--host` pick-line check (15a) now expects `, class heavy`.
- A live run by hand on a host not in the gate list, with a private small lock: the caller was at nice 10 and I/O class none, and the
  job was at nice 19 and I/O class idle. The holder said `class=small`, and `--probe --small` then said free.

**Mutants:** `tests/perturb-heavy-run.sh`, 16 new, 81 in all. Every one applies exactly once, checked with the test run stubbed (81,
problems=0). The 16 new ones ran for real on a copy of the tree, one at a time. They cover:
- the small class: ionice dropped, nice dropped, I/O class not idle, the small lock being the heavy lock, the small default path
  being the heavy one, the gate refusal removed, the gate name compared unshortened, no host name not refused, `--host` allowed, the
  unit's and the cap's run dropping `--small`, the probe line;
- the class word: wrong in the holder, the pick line or the unit line; missing from the `--host` pick line; the waiting line fixed
  at heavy.

The counts are on the PR.

**Not covered:**
- a real gate host refusing (the gate list is stubbed);
- `ionice` or `nice` missing on a host: the job then fails with env's 127; it is not refused up front;
- a small job on a host whose `hostname -s` differs from the name the gate list uses for it (an alias): the compare is by short name
  only;
- the 65 earlier mutants were checked for applying once, not run again.
