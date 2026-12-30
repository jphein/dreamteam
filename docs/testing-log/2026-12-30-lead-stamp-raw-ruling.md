# A ruling can cite xreview's raw model/VERDICT block (2026-12-30)

**Suite:** `tests/test-lead-stamp.sh`, the ruling section. Flow a10cc09a.

**Fault:** `lead-stamp --ruling` read only a canonical `xreview: <OUTCOME> · <model> · rounds N · <sha>` line in the cited comment.
Round logs hold the raw block (`model:` and `VERDICT:` under a round header), which the stamp reads, so a ruling needed an edit first.

**Now** a cited comment with no canonical line is read as the stamp reads it: round and head from the round header, one `model:`
line, one `VERDICT: <OUTCOME>` line with nothing after it, any outcome. Refused: no header, two of either line, an unreadable
model or verdict, or a line that tries to be canonical and is malformed. Two canonical lines are refused as before.

**The gate still reads only the canonical line.** The signer prints it for the cited comment. It holds the same fields, so the
signature made before the edit stays valid after it.
`stamp-guard.sh` blocks that edit unless it is marked deliberate (`STAMP_GUARD_OK=1`, logged). A gate that reads the raw block
itself would make the edit unnecessary; these signatures would count there unchanged.

**What is counted is what a reader sees** (review r1; the stamp path shares it). The comment's `model:`, `VERDICT:` and canonical
lines are read as the gate reads them, and again with characters of no width dropped, compatibility forms, entities and escapes
folded, HTML comments taken out, and line separators read both ways. If the readings differ, or a line's first word only looks
like one of those words, it is refused. A dotless i in `VERDICT` is now a refusal (exit 3); it was a crash.
Over the 3,000 newest comments of three repos, the old and the new parse agree on every one (174 rulings, 149 raw blocks).

**Red first:** 15 checks, then 42 for the review. **Mutants:** `tests/perturb-lead-stamp-raw-ruling.sh`, 29, all red.

**Stub only:** no live round was run; the comments are written by the test.

**Not covered:** a word misspelled in plain ASCII (`VERDlCT`), and text after the round header's `)`, are not noticed; an older log whose header has another form (`· PR N · round N · head <sha>`), or that adds a second `VERDICT:`
line of its own, is refused; it needs the canonical line.
