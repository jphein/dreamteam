# heavy-run perturb bar: the job script, read whole (2026-12-24)

**Order:** Flow 6c4676a8 and 80c91003 (one change, one PR). `perturbish()` decides whether a heavy run is a perturbation or
mutant job, which never runs on a gate host. Two faults:
- 6c4676a8: `grep -v … | grep -qiE` under `pipefail` exits 141 when the match comes early in a long script (the first grep dies of
  SIGPIPE), so a mutant job read as "no match" and ran on a gate host.
- 80c91003: every readable CMD word was read as a script, so a job whose data file mentions a mutant was refused.

**Fix:** the name rule stays for every word. The file rule reads only the script in execution position: past wrappers (env,
timeout, nice, ionice, nohup, setsid, stdbuf, chrt, taskset, time) with their options and numeric values and any `VAR=val`, then
CMD's program, or an interpreter's first operand after its options (`-o`, `-O`, `-W`, `-X` take a value). Inline code
(`bash -c`, `python3 -c`/`-m`, `perl -e`/`-E`, `node -e`/`-p`, `ruby -e`) has no script file; its words were already read by name.
The file is read whole: `grep -c` reads all its input, so the count never dies of SIGPIPE.

**Suite:** `tests/test-heavy-run.sh`, cases 22a to 22h (red commit 052d423: 22a and 22c failed on main, the six controls passed):
- 22a a long script whose FIRST line runs a perturbation is refused;
- 22b a long benign script runs;
- 22c a data file naming a mutant, read by the job, does not refuse it;
- 22d, 22e the script behind `timeout` and behind `env VAR=val` is read;
- 22f a program run directly (`./x.sh`) is read;
- 22g a python job's script is read;
- 22h `bash -e script` reads the script (an option, not inline code).
Full suite with the fix: 383 passed, 0 failed.

**Perturbation** (7 mutants on copies, a control first, each a full suite run): control 383/0; all 7 caught:
- grep -q back in the pipe (22a);
- every argument read again (22c);
- no wrapper skip (22d, 22e);
- interpreter options stop the scan (22g, 22h, and a record-waiter case);
- `bash -e` taken as inline code (22h);
- the program not read (22f);
- no `VAR=val` skip (22e).
