# 2026-12-28 · ticket-suite: a Python test file is never read green unless its tests ran

PR #828, fleet row d313214f. Suite: `tests/test-ticket-suite.sh`, for `scripts/ticket-suite.sh` (the per-file suite loop of a
merge-result gate ticket).

**What it pins.** One fixture per file shape, run in two modes: with pytest when the host has it, and with
`TICKET_SUITE_NO_PYTEST=1`. A failing file must read a non-zero rc, or REFUSED with no pytest (and then the loop exits 3, so
two listings that both say REFUSED never compare equal). Shapes: pytest-style files (camelCase, odd spacing, a star import, a
guard in a docstring); guards that are not proof (`pass`, one call of two, `pytest.main` without exit, `exit=False`); the
trusted shape (TestCase tests and a guard that is only `unittest.main()`, a factory attaching tests with setattr, an
inherited base); plain scripts; files outside the loop's patterns (named on stderr); an unwritable TMPDIR (3); no tests dir
(22).

**Round 2 review (13 probe shapes, red at a59bc2ef, all read 0):** an imported test function, an imported TestCase, an empty
subclass of an imported TestCase, `type(...)`, setattr on an empty TestCase, an assigned factory product, an assigned lambda,
a runTest-only TestCase (no guard); and with one passing TestCase and an exact `unittest.main()` guard: a failing TestCase
after the guard, an imported test, an assigned test, a plain class factory, a `load_tests` that returns only the passing
class. Plus one shape of our own: a plain `Test*` class whose test comes from an imported plain base. The import probes put
their own directory on `sys.path`, because `python3 -I` drops the script's directory (and PYTHONPATH): a bare import would
die of ImportError and read red for the wrong reason. A probe check pins that each import probe exits 0 as a plain script,
and that every probe is red (1) under a direct pytest.

**The cost, on the safe side:** a plain script with no tests (`test_plain_pass.py`, `test_plain_fail.py`) reads REFUSED with
no pytest; with pytest, rc 5 hands the verdict to its run as a script (0 and 3).

**Counts at the head:** 50 ok with no pytest; 107 ok with pytest 9.0.2 and with 8.3.5.

**Mutants (on a copy, never on a gate host), each red:** the early "script" exit back (18 FAIL); the guard need not be last
(2); `load_tests` allowed (2); module-level imports and assignments of test* names allowed (6); a plain Test* class allowed
(2); pytest's rc 5 not handed to the script run (1). Counting `runTest` as a test was tried and changes nothing (that mutant
stayed green), so the code does not carry it.

**Not covered:** a file that cannot parse (now goes to pytest: red, or REFUSED) has no fixture; module-level `globals()`,
`exec` or `setattr` on the module object binding a test* name are not detected (claude-config's trusted files use
`globals()` and `__import__`, so a ban would refuse them); the five claude-config files were classified (all trusted), not
run through the loop.
