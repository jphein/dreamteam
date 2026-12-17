# CHECK hook-load: a live session running an old hook set (TOOLING-FRICTION 8b026f9; Sen 10:11 on 2026-12-16)

**The finding:** friction 5285228 from realmwatch. The stamp-guard did not fire on two stamp-shaped calls in its session,
though the same payload piped to the script logs WOULD-BLOCK.

**Cause, by a controlled test on serialhub:**
- A throwaway session (`--plugin-dir`) had a plugin hook that logs every Bash call:
  1. hook A fired;
  2. hook B was added to hooks.json mid-session: A fired, B did not;
  3. after `/reload-plugins`, both fired.
- realmwatch had compacted five times since #430 and still had no stamp-guard, so a compaction does not reload either.
- Every familiar session had started before #430 reached that tree (12-15 15:45).
- The missing plugin cache path was not the cause: the throwaway session loaded dreamteam without it.

**Suite:** `tests/test-hook-load-check.sh`, 32 checks. It uses fixture session records and transcripts, and real stand-in
processes: a copy of `sleep` named `claude`, so comm and start time are real.
- A session started after the change is ok.
- A change after its start makes it stale: a warn naming it with its load time and saying what to do; three segments.
- A reload line from before the change does not count, and neither does a user text containing "Reloaded:". A reload after
  the change does.
- The scan window: a reload pushed back past 1 MB of later lines is not seen with `SCAN_MB=1`, and the line names the window.
  The default window sees it (control).
- Not counted:
  - a pid whose comm is `sleep`;
  - a headless record;
  - a record whose procStart differs (a reused pid);
  - a dead pid.
- A stale session with no transcript is named "(no transcript)".
- ctime, not mtime: a file given an old mtime but changed now still makes older sessions stale.
- Fails:
  - hooks.json missing or a symlink;
  - the sessions dir missing;
  - scan settings 0, x, 012 and empty.
- The host suffix, a bad argument (22), and the units: they exist, run the check, are hourly and verify.

**Timing:** a process start is btime plus ticks, accurate to about ±1 s. The first draft's 1.1 s gaps failed once, so the
suite waits 2.1 s, and the check counts a start within 1 s of the change as stale (it leans to warn).

**Mutants** (`tests/perturb-hook-load-check.sh`): H1-H12 all red, and the unchanged copy is green.
- H1: a stale session passes.
- H2: any "Reloaded" text counts.
- H3: no scan window.
- H4, H5 and H6: comm, kind and procStart not checked.
- H7: no transcript passes.
- H8: a symlinked hooks.json is read.
- H9: the scan setting is not checked.
- H10: mtime instead of ctime.
- H11: a reload before the change counts.
- H12: the sessions dir is not checked.

**Live read (familiar, 11:08 on 2026-12-16, a temp checks dir, 2 s):** `warn · 2 of 9 live sessions loaded before hooks.json
changed (12-15 15:45): spire (12-10 23:49), plan-62 (12-14 07:38)`. That matches the hand survey: plan-62's reload was still
queued behind its running turn, and spire had not reloaded.

**Not covered:**
- The timer is not enabled by this PR: it is deployed infra, enabled by hand per host.
- Whether a reload that Claude Code reports but that failed part-way is complete is not read; the check trusts the "Reloaded"
  line.
- A session whose transcript file is somewhere other than `<projects>/<cwd with non-alphanumerics as ->/<session>.jsonl` reads
  as "(no transcript)".

## Review round 1 (xreview HOLD, 7 findings; all taken)

The judgement moved to `scripts/lib/hook_load.py`, which parses JSON as JSON. The shell wrapper validates settings and
publishes; any failure of the reader is a fail line.
1. **Unknown is never ok:**
   - an unreadable or malformed record, a pid that cannot be read, a missing pid, procStart or kind: the line warns and
     names it ("could not be judged");
   - only CONFIRMED facts drop a record: gone, not Claude's comm, procStart differs, not interactive.
2. **No positional TSV:** fields come from the parsed object. A missing procStart is unknown, not a pass. An empty tmux
   shifts nothing.
3. **The margin applies however the session is judged:** a start within the margin is stale with or without a readable
   transcript; only a verified reload after the change clears it. The margin is a validated setting
   (`DREAMTEAM_HOOK_LOAD_MARGIN`, default 1 s), so the test can prove it deterministically (margin 3600).
4. **A reload is an event:** top-level `type` system, `subtype` local_command, `content` starting with
   `<local-command-stdout>Reloaded: `. Spaced JSON counts. A user line carrying the subtype does not, and neither does the
   command echo.
5. **A transcript read is whole or said:** short read, unreadable, not a plain file. A window-cut first line is dropped.
6. **A reload stamped more than 60 s in the future is no evidence.**
7. **New checks** for each of the above, plus the reader's own failures: a crash, no fact, two lines, a good line then
   exit 3, an empty fact.

55 checks. Mutants H1-H24 (H13-H24 new: unknowns skipped, a missing procStart or kind passing, unknowns not stopping
ok, no margin, future reloads, any local_command text, an unreadable transcript passing, the reader's failure and line
shape accepted, the margin setting unchecked).

## Review round 2 (xreview HOLD, 3 findings; all taken)

1. **The last reload EVENT in transcript order decides, never the greatest stamp.** If that last event's stamp is unreadable
   or more than 60 s in the future, the session is stale and the line says "last reload stamp unreadable or in the
   future". An earlier good reload is never used in its place.
2. **ENOENT from `/proc/<pid>` means gone only when signal 0 says no such process** (`hidepid` hides live processes of other
   users). EPERM, or any sign that the process exists, makes the record unknown: "alive but hidden from /proc". New seam
   `DREAMTEAM_HOOK_LOAD_PROC` (default `/proc`).
3. **New checks:**
   - two reloads where the later one in the file is stamped before the change;
   - a good reload followed by a future stamp, and by an unreadable stamp;
   - the control;
   - a live pid hidden from a /proc that holds only `stat`, plus the dead-pid control;
   - a short read: `last_reload` called with `os.fstat` made to report 100 bytes more, which must say "transcript read short".
     H20 had pinned only the OSError branch.

62 checks. Mutants H25-H28 are new: a short read read as whole; the greatest stamp deciding; ENOENT trusted as gone; an
untrusted last stamp passed over.

How the round-2 count was taken: the full run gave 27 of 28 red, with H18 NOT APPLIED (its line had moved into
`last_reload` with new indentation). H18 was re-pointed, and the short-read helper was given the real clock (with
`now=0` H25 went red on the stamp, not on the read). Then `ONLY='^H(18|25) '` gave both red for the right reason. The
runner takes `ONLY=<regex>`.

## Round 3 fixes (xreview r3 HOLD, 1 finding; log comment 7808609465)

`last_reload` skipped a line that carried `Reloaded: ` but would not parse (`except ValueError: continue`). An earlier
good reload then decided the verdict, so a truncated last reload could give ok. Now an unparseable reload candidate is
an unknown barrier: a later readable reload supersedes it, and an earlier one is never used in its place. When the
barrier is last, the session is stale and the line says "last reload record unreadable".

New checks:
- a good reload followed by a truncated reload record;
- a good reload followed by a malformed record with bad UTF-8;
- a truncated record followed by a good reload (the control: ok).

65 checks. Mutants H29 (an unparseable candidate is skipped) and H30 (a barrier last reads as no reload) are new. The
full run gave 30 of 30 red, none NOT APPLIED (`~/work/lp/p475-r3.out`).
