# pr-merge.sh temp files under a signal (Flow 2740076c)

**Order:** Sen 03:35 on 12-29 (smol on dt#810, 8184099550), with Sen's 04:32 addendum (teamclaude 04:26): the merge-answer file merr_f has no trap either. One fix, one PR, after cb12.

**Suite:** `tests/test-pr-merge-signal.sh` (new). Stubs are put first on PATH: `gh`, plus `ssh-keygen` for the signature window. Each stub marks that it is inside its window, then sleeps. The suite starts `pr-merge.sh` in its own session with SIGINT set back to default, because a background job of a non-interactive shell starts with INT ignored and bash cannot trap a signal ignored at entry. It waits for the mark, sends the signal to the whole process group, and lists what is left in a private TMPDIR.

- Windows: the file-list read (lerr_f), the stamp's signature check (sig_ok's `mktemp -d`) and the merge call (merr_f).
- Signals: HUP 20 times per window (smol measured 59/189 leftovers with the EXIT trap alone, so 20 runs miss a leak about once in 1,700); TERM and INT 6 times each.
- In every row the stub must have been reached, so a row whose window was never entered cannot pass.
- Control: with no signal, the same harness merges and leaves nothing behind.

**Red at 5c853508** (heavy-run, serialhub, 12-30 17:15): the file-list window leaked under HUP in 6/20 runs (7/20 in an earlier run at 16:12); the signature and merge windows in every HUP and TERM run, and the merge window in every INT run. The control passed.

**Green** (same ticket, the fixed `pr-merge.sh`): all nine signal rows left nothing in TMPDIR (HUP x20, TERM x6, INT x6 in each window), and the control merged clean.

**Why only HUP gets its own trap:** in that red run, the file-list window, which already had the EXIT trap, passed TERM and INT. bash runs its EXIT trap when one of those ends it, and a non-interactive bash waiting on a child that survives an INT keeps going. Only a group HUP beats the rm. An INT or TERM trap would have been code no mutant could turn red.

**Mutants** (`tests/perturb-pr-merge.sh`, which now also runs this suite):
- M69 (the EXIT rm dropped from `hold_traps`).
- M70 (no HUP trap).
- M73, M74, M75 (lerr_f, the signature dir or merr_f never held).
- M10 was re-pointed at the new `drop_held` line.

**Not covered:** a signal between `mktemp` returning and `held=` being set. That gap is a few instructions, and these stubs cannot land a signal there, so a mutant that sets the traps after `mktemp` was left out rather than kept as a survivor. The signature window's `ssh-keygen` runs under `timeout`, which puts itself in its own process group, so a group signal lands on bash alone, and bash runs its trap once the stub returns (stub: 2 s). SIGKILL is out of reach of any trap. Other temp files in other scripts are not covered either.
