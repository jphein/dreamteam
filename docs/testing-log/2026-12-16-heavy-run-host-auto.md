# heavy-run --host auto|HOST [--dir DIR] (2026-12-16)

**Order:** flow 2c575e47 (by spire): gpu0 and gpu1 as extra heavy-run hosts, then a `heavy-run --host auto` PR. The serialhub queue
starved lanes on 2026-12-15. Lane ubox0. PR 478. Sen 2026-12-16 18:45: lane tooling, so no xreview round; self-merge on the gate.

**Suite:** `tests/test-heavy-run.sh`, section 15 (15a to 15o, new), 88 checks in all. A stub `ssh` plays the hosts: each host is a HOME
under the test's temp dir with its own lock and queue, and `HEAVY_RUN_HOSTS`, `HEAVY_RUN_SSH` and `HEAVY_RUN_REMOTE_SCRIPT` are the
seams. It pins:
- the pick:
  - with every host free, the first one runs, CMD's own status comes back, and the choice is said;
  - a busy first host makes it take the next free one, never the busy one;
  - a host that does not answer is skipped and said;
  - with all hosts busy it waits on the first busy host, and `--wait 0` there gives 75 with CMD never run;
  - with no host answering it gives 75, CMD never runs, and each host is said;
- `--dir`: the job runs there, and a DIR that no host has is skipped everywhere (75);
- a host with no copy of the script is skipped;
- an explicit host is used as given;
- arguments reach the host exactly (spaces, quotes, `$`, globs);
- on the host the job takes THAT host's lock, with `~/.local/bin` and the mise shims first on PATH;
- this host in the list runs here, without ssh, under this host's lock;
- usage errors are 22: a bad host name, an empty list, `--dir` without `--host`, and `--probe` with `--host`. That last one is also
  said, and no host is asked;
- the look is the host's own `--probe`, so a live run QUEUED there with the lock free counts as busy, never as a free pick;
- a copy older than the queue (no `--probe`, so usage 22) is skipped and said, never taken as free.

**Mutants:** `tests/perturb-heavy-run.sh`, 15 new (44 in all). They cover:
- the pick: auto takes a busy host; an old copy counted free; an unreachable host counted free; no usable host runs anyway;
- the remote side: the probe skipped remotely; args not quoted; this host reached over ssh; the remote wait dropped; the remote DIR
  ignored; no mise PATH on the remote; the probe ignoring DIR or the script;
- usage: `--probe` with `--host`, a bad host name accepted, `--dir` alone accepted.

On the first full run (familiar, ionice -c3) 43 of 44 went red. "--probe with --host" survived, because 15o checked only the rc and the
mutated path also ended at a 22. 15o now also checks the message and that no host was asked; that mutant alone then went red. The
second full run had 44 of 44 red, but "args not quoted" left a one-byte file named `bash` in the checkout on both runs, so the suite now
runs from its own temp directory (`$T/cwd`); that mutant stays red and leaves nothing behind.

**Not covered:** a live `--host auto` run against the real serialhub, gpu0 and gpu1 (every host case uses the stub); a remote login
shell other than bash (the `%q` quoting assumes bash, as the header says); ssh's own 255 is not told apart from a job's 255.
