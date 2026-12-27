# test-heavy-run: --queue [--json], the read behind a gate-hosts card

**Suite:** `tests/test-heavy-run.sh`, sections 20 (new, was 19 before the rebase onto `--long`), 20b and 20c.

**Why:** a gate-hosts card asks each gate host "are we working?": who holds the slot, who waits, how much disk is free and
how the last heavy run ended (Flow dc09d9ff, Sen 2026-12-22 18:0x). `heavy-run.sh --queue [--json] [--small | --long]`
answers it as a read: no ticket taken, nothing removed, nothing run.

**What it pins:**
- 20: a free host (text and JSON); the holder, then the live waiters in arrival order with who, class and since; an empty
  ticket from an older copy is who null; a dead waiter's ticket is not listed and not removed; no working directory or
  command in the output; `--queue` with a command, with `--host`, or `--json` alone is 22; `--small` reads the small
  lock. On an N-slot host every slot's holder is named.
- 20b: `disk` is the free space of the filesystem `--queue` runs in (df through `HEAVY_RUN_DF`), its mount point and the
  floor; df is asked even at floor 0; under the floor, or with df giving no number, the read still exits 0 (`free_gb`
  null), while a run under the same floor is 75 (control). `last` is null before any run, then names who, class, exit
  status (6) and end; it is per class (heavy and small locks each keep their own); no temp file is left.
- 20c: a waiter under the memory floor is listed by who with `memory: true`; when memory returns its ticket names who
  again (`memory: false`). Before this change the floor's mark emptied the ticket and the waiter read as who unknown.

**Red first:** the new 20b/20c checks against the script before this change: 7 failed (no disk, no last, a low-disk or
df-less `--queue` exited 75, the memory waiter unnamed). With the change: 360 passed, 0 failed; `test-heavy-run-disk.sh`
21/21 and `test-heavy-run-capacity.sh` 73/73 (gpu1, bash 5.3). Mutants on a copy: the memory mark empties the ticket
again, and the last file is never renamed into place: 3 red (20b last, 20b per class, 20c back).

**Not covered:** a run killed by SIGKILL writes no last line (by design, said in the header); the card's own reading of
this JSON is the consumer's test; `--long` under `--queue` is read through the same lock selection as a `--long` run,
with no case of its own here.

PR #559.
