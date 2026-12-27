# 2026-12-23 · transcripts-push-mux: a grep cut short by head under pipefail

**Suite:** `tests/test-transcripts-push-mux.sh`. **Order:** Flow row 6f636d30, under row 4ea25294 (owner Sen).

## The red

In the full `tests/run.sh` run at #617's head, one case failed (56/1): "the rsync -e string carries the ControlPath and stays free of spaces in paths". The line just above it in the run log was `grep: write error: Broken pipe`.

Run alone, the suite passed 57/0 on current main, even under a 149-character 0700 TMPDIR. So path length alone does not make it red.

## The cause

The check was `grep "rsync --server" calls | head -1 | grep -q …`, and the suite runs under `set -o pipefail`. When `head -1` exits before `grep` has finished writing, `grep`'s next write fails.

heavy-run starts jobs as systemd units, and systemd ignores SIGPIPE by default. So `grep` is not killed: it exits 2 with "write error: Broken pipe", and pipefail turns that into a red. It is a race:
- the calls log grows with the path length, so long TMPDIRs mean more of `grep`'s output;
- a loaded host makes `head` more likely to exit between writes.

A deterministic demonstration (by hand): SIGPIPE ignored, pipefail on, a 304 kB calls file.
- `grep | head -1 | grep -q` → `grep: write error: Broken pipe`, rc=2;
- `grep -m1 | grep -q` → rc=0.

**Signature to grep for in a run log:** `grep: write error: Broken pipe` printed just above a red case. Wherever that line appears, the red may be this race and not the code under test.

## The change

- That check now uses `grep -m1`, which stops reading by itself.
- A new case: no pipeline in this suite may cut a `grep` short with `head -1` or `head -n 1`. Comment lines and the check's own line are excluded.

## Checks

- At main, the new case is red (57/1): it finds line 112. This also serves as the mutant: putting the old form back turns the suite red.
- At the head: 58/0.
- The run.sh read is this PR's full run.

## Not covered

- A deterministic reproduction of the race inside the suite. The calls log here stays under a pipe's 64 KiB, so the race depends on timing. The static case stands in for it.
- Other suites with the same shape: not swept.
