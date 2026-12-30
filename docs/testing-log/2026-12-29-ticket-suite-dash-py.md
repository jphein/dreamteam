# 2026-12-29: ticket-suite.sh runs test-*.py (Flow 62ba6375)

`scripts/ticket-suite.sh` listed `test-*.sh` and `test_*.py`. A `test-*.py` was only named on stderr as "not run". Three
claude-config hook tests have that name and ran in no gate ticket: `test-hook-launchers.py`, `test-hookify-home.py`,
`test-hookify-tmp-rules.py`. Found by the gate positive control (Flow f3300ab3): a failing `test-*.py` left no red line.

- **Why the pattern alone is not enough:** the three are scripts that end in a module-level `sys.exit(...)`. pytest cannot
  collect that shape: with pytest 9.2.0 a passing one reads rc 3 (`INTERNALERROR> SystemExit: 0`). So a file whose last
  statement is `sys.exit(...)` and that shows no sign of a test runs itself; with any sign of one it goes to pytest, red.
- **Changed for `test_*.py` too:** a plain script of that shape now gets its own verdict on a host with no pytest, where it
  read REFUSED (`tests/test_plain_fail.py` in the suite: 3 instead of REFUSED).
- **Red first:** the new rows against the old script: 24 FAILED. After: all ok, with and without pytest.
- **Mutants**, each on its own copy, 8 of 8 red (control green): no dash in the loop; dash only under hooks/tests; no exit
  shape; the exit shape without its test check; without the star/def/binding part; without the foreign-import part; without
  the unittest-word part; the exit anywhere in the file instead of last.
- **Review round 1 (nebula):** a ninth mutant survived, and failed open: the FIRST top-level `sys.exit` trusted instead of the
  last. The eighth mutant and its row only had an exit nested under an `if`. New row `tests/test-exitearly_fail.py` (an early
  top-level `sys.exit(0)`, then a failing statement): that mutant reads it 0 and is red now, 9 of 9 red, control green.
- **Real files:** claude-config ad880a46, its three `test-*.py` through the new script with pytest off: 0, 0, 0, exit 0.
- **Known limit:** a script that swallows its own failures and exits 0 reads 0, as a `test-*.sh` does.
- **PR:** #852; ordered by Sen 12-29 13:32.
