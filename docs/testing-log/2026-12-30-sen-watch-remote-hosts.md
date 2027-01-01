# sen-watch.sh follows the CHECK fails of other hosts (2026-12-30)

**Suite:** `tests/test-sen-watch-remote-hosts.sh` (29 checks). Flow 9799c442.

**Change:** `~/.config/dreamteam/check-fail-hosts` lists hosts, one per line. For each, sen-watch.sh starts one more
`check-fail-follow.sh` with an ssh source and a state dir of its own (`hosts/<host>`: lock, fifo, state file). Its lines end in
" (on <host>)". A host that has been unreadable for 10 minutes is said once per outage. Without the file nothing changes.

**Pins:** the same fail on three hosts is three lines; no repeat after a restart; a repeat in the list, a comment, this host and
a bad name start no follower; a host name can never be an ssh option or a path; an outage is said once, also over a restart,
and the next one again; a TERM leaves no process and no held lock when the cleanup returns; a KILL leaves no process.

**Red first:** 19 of the first 27 checks failed on the old scripts. `tests/perturb-sen-watch-remote-hosts.sh`: 22 mutants, all red.

**Also:** two mutants of `tests/perturb-sen-watch-check-fail.sh` no longer applied on main (`state-not-persisted`,
`corrupt-state-crashes`); their patterns match again and both are red.

**Not covered:** a real ssh or journal in the suite (a stand-in prints a file per host). A `journalctl -f` whose connection
dropped stays on the other host until the journal's next line.
