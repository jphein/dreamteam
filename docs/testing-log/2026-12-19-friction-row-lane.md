# friction-row.sh: a Lane column, --count --by-lane, --migrate-lane (Flow 630329cd), 2026-12-19

The plan's burn-down shows each lane's open registers. Its tooling column read nothing per lane: the ledger had no
lane. This change gives every row one and writes the per-lane count the plan reads.

## Shape
- `| Date | Tool | What happened | Lane | Fix |`: the Lane cell sits BEFORE Fix because every reader takes the LAST
  cell as the fix: the plan's `tooling_unmarked` (`cells[-1]`), `open_work.py` (Fix/Status in the last column), and this
  script's own marks (`${old% |}`). The incident key stays date, tool, what happened; the lane is not part of it.
- Open = the Fix cell names none of closed, shipped, fixed, merged, done (whole word, any case). That is the plan's
  own fleet rule (asked for by the plan lane), so the lanes sum to the plan's fleet total.
- A row's lane in the count: its due mark's owner (who owes the fix), else its Lane cell, else `fleet`.

## Red first
- 14 cases committed before the code: 128 passed, 14 failed (ffaa4de). Two more were found by running the move on a
  copy of the real ledger, each red before its fix:
  - dated rows after a blank line inside the ledger (the real one has three, at lines 176, 195 and 199) were left
    without a lane;
  - a damaged row with three cells, once given a lane, looked like a row written by an old copy of the script, and
    the next run gave it a second lane.

## Fix
- tests/test-friction-row.sh: 144 passed, 0 failed (gawk on the lead host).
- The real ledger on a stub (main at c7cd686, 755 dated rows, lanes from `flow list --json`):
  - the move changes 731 lines: the header, the separator and 729 rows (684 of four cells, 45 with a stray pipe,
    which get the lane before their last cell). The 26 rows with fewer than four cells are left as they are.
  - A second run is 4 (nothing to do).
  - `--count --by-lane` sums to 321, the same number the plan's own rule gives on that file.
  - mawk (one lane host's awk) and gawk give byte-identical results.

## Perturbations (tests/perturb-friction-row.sh, on a copy)
20 new mutants, one per rule of the new code. Results are in the PR's gate line.

## Round 1 (xreview, DO-NOT-MERGE), 2026-12-25
- **The header first.** A compact header (`|Date|Tool|What happened|Fix|`) or one with trailing blanks matched the
  header test but was not rewritten, while its rows were; the next run gave every row a second lane. Now the header and
  its separator are checked and converted BEFORE any row (spaced, compact or mixed delimiters, trailing blanks; an
  unknown header or a separator whose cells do not match: 22, no PUT). A second run is byte-identical, 4, no PUT.
- **The scope.** The ledger table is its header, the separator, then dated rows and blank lines up to the first line
  that is neither; everything outside it is kept byte for byte (a second table after prose is untouched). A dated row
  before the header or after the table ended is ambiguous: 22, no PUT. Undated rows inside the table: refused (they
  are named, the migration does not run), never skipped silently.
- **Rows that do not fit.** A row with more or fewer cells than the header (an unescaped ` | ` in Fix, a damaged
  row), a compact row or an undated row refuses the WHOLE migration, and every such line is named in one message, so
  the repair is one pass. Lane is never put before the last fragment of a Fix. The old rule (a short row left as it
  is, a long row given its lane before its last cell) is gone.
- **The real ledger today** (main, 1049 dated rows): 978 rows of four cells, 71 that do not fit (1 of two cells, 25 of
  three, 39 of five, 6 of six). So the migration will refuse on main, naming those lines, until they are repaired
  (escape the stray pipe as `\|`, or fill the missing cell); that repair is a separate, reviewed step.
- **The 409.** A test now refuses the first PUT once after a foreign four-cell row landed on the remote: the second PUT
  holds that row, migrated with the rest (it passed on the old code too: the structure was right; it is now pinned).
- **The reader of `--out`** (usage header): valid for at most 3 hours after its `at`; a missing, unparsable or older
  file is unknown, never zero. The reader enforces it, not this script.
- Red: 7f69570 (10 FAIL on 7d42815). The compact-header case in that commit split its label on the header's first
  pipe and tested a header with none; corrected in the fix commit, and the corrected case is red on 7d42815 too (run
  on a copy with the old script: 10 FAIL, the compact case among them). Green after the fix: 250 passed, 0 failed.
- **Mutants** (the 20 migrate mutants of tests/perturb-friction-row.sh, on a copy, one at a time): 9 existing (4
  re-anchored to the new code) and 11 new. 19 red at first; "an unknown header passes" stayed green, because its rows
  then refused as "a dated row before the ledger header" and the test only looked for "header". The test now requires
  the unknown-header message on line 3; that mutant is red. 20 of 20 red.
- **The real ledger, dry run** (main's file through the suite's stub gh, 2026-12-25): 22, no PUT, "71 row(s) do not
  fit the ledger, the whole migration refused", the first 40 line numbers listed and the first three explained.

## Round 2 (xreview, DO-NOT-MERGE), 2026-12-25
- **Red** (b3f7cc7, on 8e765d4): 7 of 258 fail. `open|follow-up` and an unescaped | in a code span (five cells on
  GitHub) were migrated as four; mixed spacing (|t|) refused only by accident (as "2 cells"); row mode put a new row
  into a second table after the ledger, before and after the migration; the refusal named at most 40 lines. Pins that
  held: an escaped \| (bare and in a code span) is literal; three 409s in a row on the migration give 5.
- **Fix:** ucells() counts every unescaped | and flags a break without a space on each side; ledger_hdr(),
  ledger_sep() and table_line() define the ledger table once, for the migration and for row mode's insertion point;
  the refusal prints every offending line, one per line. Green: 258 passed, 0 failed.
- **Two of my new tests were wrong first** (they expected today's date and the lane "fleet"; the suite pins
  2026-12-01 10:00 PST and the filer example-lane). Corrected before the red commit; the red run above is with them.
- **Mutants** (the migrate and row-scope mutants, on a copy, one at a time): 27 run, 25 red, 2 survivors, both
  unreachable code. "A short row given a lane" (c <= 4 at the c == 4 branch) is equivalent now that the cell-count
  guard runs first; it is re-anchored on that guard and is red. "A row ending in text passed" survived because the
  compact check already refuses any row not ending in " |": that check was dead code and is removed, with its mutant.
  26 of 26 red.
- **The real ledger, dry run** (main's file through the stub gh): 22, no PUT, 83 rows named (1 of two cells, 23 of
  three, 41 of five, 13 of six, 3 of eight, 2 mixed spacing): up from 71, because unspaced pipes now count.

## Round 3 (xreview, DO-NOT-MERGE), 2026-12-25
- **The cause:** row mode, the migration and --by-lane each had their own idea of the ledger. Now ONE parser in the
  shared awk library (lp) reads the whole file for all three: exactly one ledger header, a separator with as many
  cells, then rows and blank lines; a second header anywhere (even empty, even after prose), a dated row outside the
  table, a separator, header or undated line inside it are structural problems (ambiguity); a dated row inside it
  that is not a ledger row (lp_rowcheck: spaced, the cell count GitHub sees, no mixed spacing) is a row problem (a
  misfit). Every line is
  trimmed of trailing blanks and tabs first. Every problem is collected.
- **Row mode** (the lead's option b: it tolerates misfits, not ambiguity) refuses (22, every problem listed) on any
  structural problem; existing misfit rows are filed past, with one stderr line naming the count and the first three
  line numbers, exit 0. It inserts after the parsed last table line and checks each row it writes with lp_rowcheck
  (four cells, five after the Lane cell): a row file's open|follow-up, five-cell or undated row is refused. cell() escapes a | after an even run of backslashes (a\\|b becomes a\\\|b);
  the --cmd encoder does the same, reversibly (k backslashes and a | become 2k+1 and the |). A file with no ledger is
  22 now (was 3).
- **The migration** uses the parse and prints EVERY problem, row and structural, one per line (a structural refusal no
  longer drops the row list); an empty second ledger after prose refuses.
- **--by-lane** reads rows with the same parser (trailing blanks and tabs no longer turn a closed row open);
  "unparsed" counts the dated rows it refuses; a structural problem counts nothing (3).
- **Red** (1126ce0, on 91868b7): 17 of 275 fail. Second red (881dd62: option b, the --cmd round trip for k = 0..3
  backslashes before a pipe, each checked to stay in one cell by parity and to decode back): 25 of 282 fail on the
  same scripts (k = 0 already passed: a bare pipe was escaped before too). Green: 285 passed, 0 failed.
- **Mutants:** 47 on the changed code (45 of the parser, row mode, the migration and --by-lane, 2 of the --cmd
  encoder), each on a copy: 43 red, 4 survived. "a separator inside the table swallowed", "a dated row before the
  header taken" and "an undated line in the table read as a misfit" were caught by no test (the line still refused
  under another name, or nothing tested it): three tests added, each naming the line and its problem; re-run, 3 red. "three cells pass as a row" was equivalent: the row check
  lp_rowcheck(t, 0) already requires four cells, so the extra cell count after it was dead; it is removed, with its
  mutant.
- **The real ledger** (main's file through the stub gh): the migration dry run, 22, no PUT, 83 problems, all row
  problems, none structural; --by-lane: unparsed 83. Row mode files on it, warning about the 83.

## Round 4 (xreview, DO-NOT-MERGE at 149b4ef), 2026-12-25
Fixed by structure, not by case (two rounds left):
- **Ambiguity found leniently, the ledger matched strictly.** lstrip (leading blanks gone, tabs as blanks) and lower case
  feed hdr_like and dated_like, which only REFUSE: an indented, lower-case or tab-spaced header, or an indented dated
  row, anywhere outside the table; an indented table line right under it. ledger_hdr, ledger_sep and lp_rowcheck stay
  strict.
- **Fenced code blocks** (``` or ~~~, up to 3 blanks; closed by the same char, at least as long, nothing after): lp
  skips them whole. A fence ends the table; a fence right under the header is a missing separator; a fenced example as
  the only ledger means no ledger (22); a header inside a fence is ignored.
- **One structural check for every writing mode, on every read.** It sits at the top of the write loop, so row mode
  and the marks (--shipped, --dated, --closed) are checked on the first read and on each read after a 409. A mark finds
  only lines of the ledger table (the parser lists them), and the marked row must pass lp_rowcheck.
- **The incident key** is the first three cells as the shared parser splits them, trimmed, over every line of the
  table (a misfit too). A row file's rows are trimmed once at input, so the checks, the key and the bytes written agree.
- **No control character** in anything written (CR, a tab inside a cell, other C0 bytes, DEL), whatever the entry path
  (the arguments, the stamp, a row file, a mark): 22.
- **--by-lane** reads every pipeline status at once: a failed or partial sort is 3 and the last --out file stays.
- **Nit:** the migration keeps a last line that had no newline, byte for byte.
- **Red** 92949ff: 24 of 310 fail on 149b4ef (the 25th, row mode after a 409, already held: the variant). Fix 8df6755,
  with six more tests that name parser branches found while choosing mutants (an indented line under the table, a
  fence's char and length, a fence under the header, a fence ending the table, a misfit row as the same incident). Two
  checks that could never fire alone were dropped (a mark target's class, a mark text's control bytes: the marked row is
  checked). Green: 316 passed, 0 failed.
- **Mutants:** 28 on the changed lines (19 new for this round, 9 re-anchored on the moved or rewritten code), each on a copy, under ionice: 28 red, 0 survived.
- **The real ledger** (main's file through the stub gh): unchanged by this round. The migration dry run gives 22 with 83
  row problems, none structural; --by-lane: unparsed 83; row mode files with the warning; no PUT.

## Round 5 (xreview, DO-NOT-MERGE at 2a146f2), 2026-12-25
The last round (6 of 6). Every item fixed, the note too, then a self-review of the five write paths:
- **HTML comments:** a `<!--` anywhere before or inside the ledger table is structural (22): what a comment hides
  cannot be read safely. After the table, a ledger-shaped line inside one refuses like any other. No row written (a new
  row, a mark, a migrated row) may hold `<!--`, because every later run would refuse the ledger on it.
- **An empty Fix cell:** Lane is placed, Fix read (infer) and the marks' Fix cell found by the parsed cell boundaries
  (UPOS), never by " | " text. `| d | t | w | |` gets `| d | t | w | lane | |`, and a mark there is `; <mark>`.
- **The migration checks every row it rewrites:** lp_rowcheck refuses control bytes, so a row with a CR, a tab inside
  a cell, another C0 byte or DEL refuses the whole run, on a read after a 409 too.
- **A batch with the same incident twice** (date, tool, what happened, trimmed cells) is refused (22) before any write.
- **--out:** the time is read and checked first (date's status and an ISO match; else 3, the last file kept). A
  directory, or a link to one, is refused (22). The rename is mv -T, so a directory appearing after the check makes mv
  fail (3) rather than receive the file.
- **Prefixed tables, pinned:** a quoted (> ) or listed (- , * , 1. ) table is never the ledger and never ambiguity (GitHub
  renders it inside the quote or item); a four-blank-indented header (a code block) refuses.
- **Self-review findings, fixed red first:** a new row or mark text holding `<!--` was written; the three marks
  refused any row whose Fix cell was empty (the mark was appended by text position: refused as mixed delimiters, never
  misplaced). Two pins for defences no test reached: date printing a valid time but failing, and a directory racing the
  --out check (a stub mv that makes it).
- **Red** 82f681c: 16 of 339 fail on 2a146f2; the rest pin the nearest variants and the prefix policy. Self-review red
  573386f: 2 of 341 (`<!--` written), then 4 of 345 (marks on an empty Fix). Fix 5562e59. Green: 347 passed, 0 failed.
- **Mutants:** 28 on this round's code (15 new: comments, the written-row comment check, Lane and Fix by cells, the row check's control bytes, the batch repeat, date status and shape, the directory and mv -T, the marks' split and an empty Fix; 4 re-anchored; 9 existing ones on rewritten code), each on a copy under ionice: 28 red, 0 survived. All 157 mutants of the file apply (anchor check).
- **The real ledger** (main's file, read through gh, dry runs only): migration 22 with 83 row problems, none
  structural; --by-lane: unparsed 83, 11 lanes; row mode files with the misfit warning; --count shipped=371 rows=1060;
  no PUT.

## Round 6 (xreview, DO-NOT-MERGE at f8e08da), 2026-12-25
The cap (6 of 6) for a non-guard PR. The three blockers are in this PR's own code, so they are fixed here, red first,
with no seventh round:
- **Raw HTML** (`<` then a letter or `/`, up to 3 blanks first) before or inside the table is structural (22; --by-lane
  3). The block types are not modelled. Pinned as accepted: a `< ` line that is no tag; HTML after prose has ended the
  table.
- **NUL** anywhere in main's file: 22, counted on the raw bytes in read_main (every mode, every read after a 409).
- **--out's time:** the whole date -Iseconds shape, anchored, and it must read back equal through date -d (month 99
  does not).
- **Red** 04230bc: 15 of 364 fail on f8e08da. Fix e3a5911. Green: 364 passed, 0 failed.
- **Mutants:** 12 on the changed lines and their neighbours (7 new: HTML not refused, HTML inside the table, indented HTML, closing tags, any < as HTML, NUL not counted, the time not read back; the r5 time mutant re-anchored to drop both time checks; r5 date status, both comment mutants, the blob-sha check), each on a copy under ionice: 12 red, 0 survived. The shape check alone (unanchored or gone) is equivalent while the read-back stands: a value that reads back equal to date -d ... -Iseconds has that shape. All 164 mutants of the file apply.
- **Real ledger:** unchanged (migration 22 with 83 row problems, none structural; --by-lane unparsed 83; row mode files
  with the warning; no PUT).

## Not verified
- The move has not run on main yet; it runs once after the merge, by hand, with `--dry-run` first.
- A row written by an old copy of the script (a host whose tree is not yet aligned) after the move has four cells. The
  plan and the count read it correctly (fix last; lane `fleet`). open_work.py pads it, so it reads its Fix as empty
  (open) until `--migrate-lane` is run again.
- The timer is in systemd/; installing it on the lead host is a step after the merge.
