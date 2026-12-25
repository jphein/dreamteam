# sweep-remote-compact: the overlapping-pass held-line check reads its files with grep itself

**Source:** a lane-host full suite at an unrelated PR head (lead-launch `--fresh`) failed 1/131, in `tests/test-sweep-remote-compact.sh`
case 12: `FAIL: no held line: pane a@…: ctx 50% → /compact held (another pass holds this lane)`. The failure message contains the
line the check looks for.

**Cause:** the check was `cat "$TMP/o1" "$TMP/o2" | grep -qE …` in a suite that runs `set -uo pipefail`. When the match is in o1,
`grep -q` exits before `cat` writes o2; `cat` dies of SIGPIPE (141) and pipefail turns a match into a false red. Same class as #619.
Demonstration: `set -o pipefail; (printf 'x\n'; sleep 0.3; printf 'y\n') | grep -q x` gives rc 141.

**Change:** `grep -qhE … "$TMP/o1" "$TMP/o2"`, with no pipe. What it pins is unchanged: one of the two overlapping passes prints the
held line.

**Checked:** the suite 54/0 twice at the fix; at main it passed 3/3 alone, since the race needs load to show.

**Not covered:** no deterministic red for the race itself. The demonstration above stands in for it.
