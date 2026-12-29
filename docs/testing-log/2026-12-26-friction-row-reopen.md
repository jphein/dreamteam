# friction-row --reopen (PR #709)

**Why:** a row closed by mistake, or one whose problem came back, had no way back to open. A hand edit of the ledger is what the script exists to prevent.

**Change:** `friction-row.sh --reopen <row> '<reason>'` appends "; reopened: <reason> <today>" after the closed mark. A row is closed when its LAST closed/reopened mark is closed. A row never closed is refused with 22, and one already reopened with 4. `--count` and `--by-lane` follow the same rule, and a reopened row can be dated.

**Merge with main (12-29, drain-gpu1):** main had added scrub_check (the private deny-list scan, Flow 96f3a497) on a --closed reason, and dropped the filer's lane from every commit message (the repository is public). The conflict is resolved on main's side, with --reopen added where main handles --closed:
- a reopen reason is free text, so it is scanned like a closed reason;
- its commit message is "docs(friction): reopened one row";
- the branch's test of that message follows main's rule.

**Checks (gpu1):**
- test-friction-row 437/0 at the merged head.
- Two tests added: a --reopen reason with a deny-list hit (22, no call), and one with a failing scanner (3, no call).
- Mutants, each red: the scan kept on --closed only (main's line); no reopen commit message; reopen writes a closed mark; is_open ignoring a reopened mark; a never-closed row reopened; a double reopen allowed.

**Not covered:** a live PUT to the real ledger (the suite stubs the contents API).

## 12-29: the read (drain-gpu1)

An Oracle light read of 74cd6d5f gave MERGE-WITH-ROWS. No new leak or forge path through a --reopen reason: it runs --closed's checks, then public_check, then scrub_check. No new test is vacuous. The rows:
- **Fix cell only (low, a regression against main):** last_state split the whole row on "; ". A What cell holding "; closed: …", with a Fix cell ending in a date, read as closed: --count counted it, --closed refused it with 4, and --reopen took it. Now last_state reads only the Fix cell (fix_raw).
- **A shipped row could not be reopened (medium):** "open; fixed: <sha> <date>" had no closed mark, so --reopen said "never closed", though --by-lane already counts that row closed. --reopen now reads the row as --by-lane does (is_open on the Fix cell, through reopen_state). A row closed by a closed mark, "fixed:", "merged" or "done" after its last reopen can be reopened. One reopened, with nothing closing it since, is 4; one never closed is 22.
- After a reopen, a later "fixed:" mark closes the row again, so it can be reopened again.

**Checks:** 440/0 at the head; 437/3 before the fix (the What-cell row counted closed and refused, a shipped row refused twice). Mutants, each red: last_state reading the whole row; --reopen judged by last_state again; reopen_state ignoring is_open.

**Not changed:** --count's closed= still counts explicit closed marks only. A shipped row is closed= 0 there and closed in --by-lane, as on main.
