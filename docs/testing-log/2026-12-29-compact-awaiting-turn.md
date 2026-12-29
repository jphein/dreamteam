# 2026-12-29 compact awaiting turn

**Order:** Sen 10:26 via the teamclaude lead, ORD-W3-1040 (friction row dreamteam 30f23f2). After /compact a lane's statusline
read `ctx 0% (0k/1M)` until its first request, though the summary was in place (w2's transcript af194a94: the 10:03
compact_boundary went from 272554 to 17677 tokens). Two lanes were taken for empty and given hand-typed resume briefs.

**What changed:**
- `scripts/statusline.sh` (`compacted_post`): walks the transcript back from its end (`tac`, at most 4000 lines) and stops at the
  first compact_boundary or real assistant line. When the LAST boundary has no real assistant turn after it, the ctx segment reads
  `ctx compacted, awaiting turn (18k)` (postTokens), or without the figure when the record has none. A synthetic API-error line
  (`"model":"<synthetic>"`, `isApiErrorMessage`) is not a turn. Lines are parsed as JSON (`fromjson?`), so boundary text escaped
  inside a message is not a boundary and a half-written last line is skipped.
- `scripts/compact-guard.sh` (`checklist`): line 5, "In your first turn, before any other step, read the newest HANDOFF (below) and
  state your next step from it.", naming the session's OWN lane's newest HANDOFF only: from its `DREAMTEAM_LANE_SCRATCH` dirs, else
  the files `.handoffRotation.lanes` lists for the lane whose registry record holds the payload's session id
  (`scripts/lib/handoff_rotate.py own`), else the snapshot. Never the project's shared scratch: its newest HANDOFF can be another
  lane's (Oracle r1 F1, comment 8199812824; ORD-W3-1300, ORD-W3-1308). Line 4 still lists the newest HANDOFFs of all the dirs. The search
  covers `<top>/scratch` and each absolute existing dir in `DREAMTEAM_LANE_SCRATCH` (':'-separated); `find -H` follows a scratch
  dir that is a symlink (a lane host's NFS scratch); rotation archives (`*-archive-*`, written at PreCompact) are left out; each
  path is named once. SessionStart says "do these five".

**Suites:**
- `tests/test-statusline.sh` section 8: a boundary with no turn after it (awaiting, with 18k; never `ctx 0%` or `0k/`); a boundary
  without postTokens (no figure); a boundary then a turn (the payload's ctx); boundary then a synthetic line only (still
  awaiting); no boundary; an older boundary with turns after it; two boundaries, the last untouched; escaped boundary text in a
  message; a half-written last line; a missing transcript (exit 0, the payload's ctx).
- `tests/test-compaction-stamp.sh`: the line counts go from four to five everywhere (fences 4, numbered lines `[1-5]`, the hostile
  cwd and backtick rows, the hung git/roster/sort rows, the PostCompact message); `DREAMTEAM_LANE_SCRATCH` is unset at the top;
  section 12 holds line 5 rows: the project's newest HANDOFF; "do these five"; a lane scratch whose HANDOFF is newer comes first
  (line 5 and line 4 entry 2, the project's next); an archive written just now is never named; a lane scratch inside the
  project's scratch names each file once; relative, missing and empty entries skipped; a symlinked scratch is searched; no
  HANDOFF anywhere names the snapshot; the PostCompact message carries line 5 too.

- r1 rows (F1): lane B's newer HANDOFF in the shared scratch is never lane A's line 5; no lane known names the snapshot; the
  registry record and its listed HANDOFFs (a missing one skipped); a session on no record gets the snapshot; the lane scratch before
  the registry; PostCompact too. `tests/test-handoff-rotate.sh` is unchanged and green (143) with the new `own` verb.

**Red first:** at 30f23f29's scripts, test-statusline 6 of 36 FAIL, test-compaction-stamp 18 of 111 FAIL; green 36/36 and 111/111.
r1: at ec34f63f's scripts, test-compaction-stamp 8 of 118 FAIL (16472da3); green 118/118.

**Mutants** (`tests` by hand on familiar, a fresh copy per mutant): synthetic counted as a turn; awk stops at a synthetic line;
postTokens ignored; awaiting never shown; boundary matched by text; a half line fatal; turns never counted (awk stop and jq check
both); archive kept; symlink not followed; lane scratch ignored; no dedupe; no line 5; line 5 always the snapshot; "four"; oldest
first; the cut to 3 before the dedupe.

**Not covered:** `DREAMTEAM_LANE_SCRATCH` is read here but nothing sets it yet (lane-launch or the lane's settings, a follow-up);
the 4000-line window means a boundary further back than that is not seen (it would have turns after it anyway); a nested JSON
object holding `"type":"assistant"` textually could stop the walk early and leave the old `ctx 0%` reading (a false negative,
never a false "awaiting"). The live statusline render after a real /compact is not probed.
