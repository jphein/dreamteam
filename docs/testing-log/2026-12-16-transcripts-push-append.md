# transcripts-push append mode (2026-12-16)

**Order:** Sen 2026-12-16 07:48, NVMe endurance step 2 ("transcripts out of Syncthing plus an rsync --append-verify shipper"),
approved as design; deploy after the palace freeze ends (09:45). Lane nebula-management.

**Why:** measured on familiar 2026-12-16, Syncthing wrote 442 of 501 MB per 60 s of the NVMe's writes. Syncthing (like the
shipper's default mode) writes a whole new copy of a file and renames it over the old one on every update. One 435 MB
transcript was rewritten 7 times in 10 min (3.05 GB).

**Suite:** `tests/test-transcripts-push-append.sh` (new; 23 checks at round 1, 43 at round 2). It is hermetic: a temp share with a stub mountpoint, and
a logging shim in front of the real rsync. It pins:
- **Control (default mode):**
  - a grown transcript is replaced by a new copy (its inode changes);
  - rsync gets `--partial-dir` and `--no-whole-file`, the 300 MB cap reaches it, and the partial directory exists;
  - the 120 s quiet period holds a fresh file back.
- **Append mode (`TRANSCRIPTS_APPEND=1`):**
  - the same grown file is updated in place: same inode, content equal, and the old part unchanged;
  - rsync gets `--append-verify` and neither of the default mode's two flags;
  - no partial directory is created;
  - `--max-size=999999M` (the cap is lifted), and a file changed just now is sent (no quiet period);
  - a given `TRANSCRIPTS_MAX_MB` or `TRANSCRIPTS_QUIET_S` still wins;
  - a destination copy whose start differs is resent whole by rsync's verify and ends equal;
  - a destination copy that is longer is left as it is (rsync's `--append` rule, stated as a limit);
  - `yes`, `2`, `true`, ` 1` and `-1` are each a fail line, and `0` is the default mode.

**Mutants:** `tests/perturb-transcripts-push-append.sh` A1 to A19, all red (A1 to A9 at round 1). An unchanged copy runs first as the control and
stays green.
- A1: whole-file flags in append mode. Red on the inode check, and also on the longer-copy check.
- A9: `--append` without the verify. Red on the flags check, and also on the different-start resend.
- The others: cap not lifted, quiet period not lifted, any mode value accepted, partial directory made in append mode, a
  given cap ignored, a given quiet period ignored, append mode on by default.

**Round 2 (xreview #474 r1 HOLD):**
- **The finding:** an append pass never looks again at a destination copy that is the same size or longer, so a rewrite, a cut, or
  a repair stopped halfway would stay wrong.
- **Evidence on the source side:** Claude Code appends. This session's transcript was past 40 compactions on 2026-12-16 and still
  began with its 2026-11-18 records.
- **Fix, a verify pass:** every 24 h (`TRANSCRIPTS_VERIFY_H`, 0 = never) the pass copies with `--checksum` and the partial
  directory. Each copy that differs is replaced by a new file renamed over it (atomic for a reader). The stamp is renewed only
  when the pass covered every file (rsync exit 0, nothing left unstarted, none over the cap); a symlinked stamp is replaced,
  never followed.
- **New checks:**
  - an append pass leaves a same-size wrong copy and a longer copy alone (the control);
  - the verify pass repairs both, with a new inode;
  - the line says "verify pass";
  - the stamp is renewed, after which the pass appends again;
  - with no stamp the pass verifies;
  - a failed verify keeps the old stamp, and the next pass verifies again;
  - a file over the cap keeps the old stamp;
  - `VERIFY_H=0` never verifies;
  - a symlinked stamp's target is untouched;
  - the default mode never verifies;
  - an empty `TRANSCRIPTS_APPEND`, and bad `TRANSCRIPTS_VERIFY_H` values, are fail lines.
- **Tail-only writes are measured now, not inferred from the inode.** The rsync shim records its child's total `write()` bytes
  (`/proc/<pid>/io` wchar, which counts reaped children). Positive control: the default mode wrote 446,614 bytes for a
  439,113-byte file. Append mode wrote 896 bytes for the same file grown by 211.

**Also green at this change:**
- `tests/test-sync-phase2.sh`: 178 passed.
- `tests/test-transcripts-push-mux.sh`: 46 passed.

**Not covered:**
- Append mode over ssh to a real familiar. The suite uses a local share. The live probe is the first deploy on one host,
  with familiar's NVMe write counter read before and after.
- A reader that keeps a byte offset per file, when rsync's in-place resend rewrites earlier bytes. That happens only when the destination copy was already not a prefix of its source, and the daily verify pass replaces such a copy by rename. Stated in the script, not tested.
- A reader meeting a half-appended last record. Palace's readers skip a line that does not parse (`json.JSONDecodeError`
  in `clients/hook.py`), as they already do for a live session's own transcript. That was read in the code, not tested here.
- The `.stignore` change that takes transcripts out of Syncthing. That is host configuration, done at deploy, after
  append mode is proven on one host.
