# tests/test-claude-mem.sh (new): scripts/claude-mem.py and docs/MEMORY-BUDGET.md

Source: the lead's memory order of 2026-12-19 10:2x (available memory had fallen to 452 MB with 15 GB of swap in use),
item 2: re-derive the memory budget from measured sizes. The spawn gate's `perAgentMB` default (300) dated from
2026-07-01 and nothing in the repo could measure what a session or a sub-agent holds now.

**What it pins (16 checks, on a fake process table through `DREAMTEAM_PROC_ROOT`; one check reads the real table):**
- Which processes count:
  - the Claude Code binary, by its executable path, under `versions/` or as `.../claude`;
  - a resumed session and a fresh one are both `session`;
  - `--agent-id` makes a `teammate`;
  - not counted: the binary running as ugrep, the browser bridge (`--chrome-native-host`), another binary whose argv
    says claude, a process that vanished between the listing and the read.
- Sizes: RSS plus swap in MiB; n, total, integer mean, lower-median p50, max.
- Output: two lines without `--list`; `--list` puts the largest first with age in hours; `--json` carries kinds and procs.
- An empty table: rc 0 and dashes (zero is a measurement); in JSON an empty kind has a null mean.
- An unlistable table gives exit 1 with the reason; a bad argument gives exit 22.

**Mutants (on a copy, one at a time): 6/6 red.** Each removes one rule:
- swap not counted: 3 checks red;
- helpers counted: 4 red;
- upper median: 1 red;
- no teammate kind: 3 red;
- an unlistable table returns 0: 1 red;
- the browser bridge counted: 4 red.

**Live (the fleet host, 2026-12-19):** `claude-mem.py` at 10:30 read sessions n=10 total=10213 mean=1021 p50=820
max=1614 and teammates n=4 total=2044 mean=511 p50=494 max=711. An independent shell read of `/proc/<pid>/status`
at 10:29 gave 10183 and 2191 for the same two kinds. The differences are within 5 %; one teammate shrank 75 MiB
between the reads.

**Not verified:** a host where the binary lives somewhere other than `versions/` or `.../claude`; how fast a session
grows per day of age (two age groups measured).
