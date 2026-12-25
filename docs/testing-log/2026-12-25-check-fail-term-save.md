# check-fail-dedupe.py: a TERM between print and save waits for the save; dead writers' temp files are swept (2026-12-25)

**Suite:** `tests/test-sen-watch-check-fail.sh`, sections (8), (8b), (8c), (8d), (9), (9b)-(9g) new.

**Why:** watch-once TERMs the check-fail follower right after its first line. A TERM between the deduper's print and its
save lost the save (the next watch re-announced the fail) and left `STATE_FILE.tmp.<pid>` behind (51 in a real state dir,
2026-12-25). Friction row 2026-12-18 21:16. PR 675; round-1 review findings F1, F3, F6, F7, round-2 findings 1-3 and
round-3 findings 1-6 and round-4 findings 1-3 and round-5 findings 1-3
folded in.

**What it pins:**
- (8) a TERM while the deduper is held between print and save (`CHECK_FAIL_HOLD_AFTER_PRINT=<file>`: it waits until the
  file exists, so the window stays open on any load): line printed, state saved, no temp file, exit 143, next run silent;
- (8b) TERM then HUP in the window: ends by the first recorded (143), state saved;
- every hold seam writes `<file>.entered` before it waits; (8c), (8d) and (9b) wait for that ack and FAIL on a
  timeout, and that section stops there (the held process killed and reaped, its later asserts skipped): saved state
  alone proves the rename, not that a hold was entered;
- (8c) a TERM while held inside the save (temp written, not renamed): the save completes, no temp left, 143;
- (8d) the shutdown window (`CHECK_FAIL_HOLD_BEFORE_DIE=<file>`, after the save, a TERM pending): a HUP sent there does
  not replace the TERM (143, not 129); TERM and HUP are blocked from the end of the save through `_die`;
- (9) the sweep at start removes this host's `<state>.tmp.<host id>.<pid>` files of a gone writer that are at least 10
  min old; kept: another host's file, a younger file, a live pid's file, a non-pid name, and every old-format
  `<state>.tmp.<pid>` file (its writer may be live on another host: age is no proof of death), counted in one stderr line;
- (9c) the host id (`--host-id`): 16 hex of HMAC-SHA256 keyed by an app-specific constant over /etc/machine-id, else
  over the full host name; not a plain SHA-256 of the machine id; two machine ids, `worker.example-a`/`-b`, and
  `a_b`/`a-b` each give two ids (64 bits: a collision is possible, so this is not a uniqueness proof);
- (9b) a real writer held inside its save (`CHECK_FAIL_HOLD_IN_SAVE=<file>`) keeps its temp file through another
  deduper's start (age floor 0 via `CHECK_FAIL_SWEEP_MIN_AGE`, test mode) and then finishes its save;
- (9d) the sweep runs only under the state lock every LOCKED save holds: with the lock held elsewhere (`flock`), a
  dead writer's old file stays; with it free, the next start sweeps it (a reused pid cannot be mid-save in a LOCKED save
  meanwhile);
- (9e) an UNLOCKED save (the lock call fails, `CHECK_FAIL_FAULT_LOCK=1`) is not fenced by that lock, so its temp file is
  `<state>.nolock.<host id>.<pid>.<random>`, a name no sweep matches: held mid-save, it survives a locked sweeper (age
  floor 0) and then finishes, leaving no temp file. Chosen over refusing to save without the lock: a state dir on a file
  system without flock still saves. Unlocked saves are atomic but last-writer-wins: they can lose a concurrent update
  or step a recorded timestamp back (the module docstring says so);
- (9f) the unlocked temp file comes from `tempfile.mkstemp` (O_CREAT|O_EXCL, no symlink follow, 0600): a regular file
  or a symlink already at the very name it picks (pinned by patching `os.urandom` and tempfile's candidate names) is
  left untouched, and the save succeeds under the next name; `tries=2` proves the colliding name was really tried;
- (9g) leftover `.nolock.` files are counted in the same stderr line as old-format files and never removed. By hand,
  once no deduper runs on any host sharing the dir (dots in the state name escaped in the regex):
  `find DIR -maxdepth 1 -regextype posix-extended -regex '.*/check-fail-state\.json\.tmp\.[0-9]+' -delete` and
  `rm -f DIR/check-fail-state.json.nolock.*` (never `.tmp.[0-9]*`: a host id may start with a digit; the find was
  checked against a legacy name, two host-id names, one starting with a digit, and a `.nolock.` name).

**Red on the old code for the right reason:** main's deduper plus only the 4-line hold seam fails (8) on the lost save
itself ("the TERM lost the save"), not only on the exit code.

**Red on the round-1 head (d7d5444, seam only):** 7 FAIL: (8d) 129, (9) x3, (9c) x3. (8c) passed there: coverage, not a
regression test.

**Red on the round-2 head (73bead1, tests only):** 6 FAIL: four missing `.entered` acks ((8c), (8d) twice, (9b)), (9c) a generic hash, (9d) the sweep ran without the lock.

**Red on the round-3 head (b3a81f9, tests only):** 1 FAIL: (9e) the unlocked writer's temp file was
`<state>.tmp.<host id>.<pid>`, sweep-eligible.

**Red on the round-4 head (a890e92, tests only):** 3 FAIL: (9f) file and symlink clobbered, (9g) no `.nolock.` count.

**Mutants (all red):** round 1: deferral off (3), first signal wins off (1), age floor off (1), any host swept (1), pid
probe off (3), sweep off (2). Round 2: old-format files swept (1), host name cut at the first dot (1), a
sanitizer for the id (3), no block after the save (1), the count line dropped (1). One survived, judged equivalent on CPython/Linux:
`_die` unblocking both signals instead of its own. There, the pending own signal at SIG_DFL ends the process before the
Python handler for the other one runs. This is an observation about CPython on Linux, not a general signal-order
guarantee. Round 3: the sweep without the state lock (1), no ack from the hold seams (4), no block
after the save (1, now with the ack, so the HUP lands in the window), a generic machine-id hash (1). Survived, as
expected: no mask while the handler records. The nested-handler window it closes cannot be hit deterministically from
a test; it is named under Not covered and the contract is "first recorded". Round 4: an unlocked save using the sweepable name (1), the .nolock.
name without its random part (1), no hold ack (4 FAIL, each section stopped at its ack, no later assert run). Round 5: the unlocked temp opened
without exclusive creation (2), the `.nolock.` count removed (1).

**Not covered:** KILL between print and save (one lost save, by design; in an unlocked save it also leaves its
`.nolock.` temp file, for removal by hand); a second signal landing in the first
instructions of `_on_signal`, before its mask call returns (the contract is "first RECORDED signal wins"); hosts that share a machine-id (a cloned image) or,
without one, a full host name: the host id requires each writer of a shared state dir to have its own; a pid namespace
on one host; removing old-format temp files (by hand, once no old writer runs anywhere); a real watch-once run end to end.
