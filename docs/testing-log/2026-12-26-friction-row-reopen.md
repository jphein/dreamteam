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
