# 2026-12-27: test-hearth-feed.sh, the hung raven

`tests/test-hearth-feed.sh` checked the collector's 1 s limit on `raven flights` by timing the whole collector with
bash's whole-second `SECONDS` and wanting under 3. On a loaded host the rest of the collector alone took it to 3, twice
in full suites, with the code correct.

- The stub raven now marks itself when it is still alive after 3 s; the check wants no mark. Slow work elsewhere in the
  collector no longer counts.
- The whole run must end within 10 s of a 20 s hang, so a collector that waits on the stopped raven's pipe is still red.
- Mutants, all red: limit 4 s, limit 60 s, wait on the pipe after the kill.
- Control: 2.5 s of delay added to the collector outside the raven call. The old check is red, the new one green.
