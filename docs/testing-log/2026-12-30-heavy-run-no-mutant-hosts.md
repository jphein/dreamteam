# heavy-run: no-mutant hosts (Flow 8c7cfe5b)

- `tests/test-heavy-run-lead-host.sh`: a host in `HEAVY_RUN_NO_MUTANT_HOSTS` refuses a perturbation or mutant run in every
  class, one shard and `--detach` included, before a ticket; a case per name in `MUTNAMES`; a job it cannot open and a
  `--who` that names such a script; single suites still run; other hosts are unchanged. The host name is a stub's.
- `tests/perturb-heavy-run-lead-host.sh` with `tests/mutants-heavy-run-lead-host.py`: 22 mutants, by hand, on a lane host.
- `test-heavy-run.sh`, `test-heavy-run-capacity.sh` and `test-heavy-run-shard.sh` set the list empty: they run perturb
  fixtures under the machine's own name.
