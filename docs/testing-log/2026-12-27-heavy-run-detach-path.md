# heavy-run.sh --detach: no ~/.claude entry in the unit's PATH (2026-12-27)

**Order:** friction row 2026-12-20 12:31 (heavy-run.sh --detach). A Claude Code session puts its rm-guard shim,
`~/.claude/rm-guard/<hash>`, first on PATH, and a detached unit inherited it. A suite that forbids touching `~/.claude` then read 87
setup errors.

**Fix:** before the unit is made, `scripts/heavy-run.sh` drops `~/.claude` and everything under it from PATH. Every other entry stays,
in order. Attached, capped and `--small`/`--long` runs without `--detach` keep the caller's PATH.

**Suite:** `tests/test-heavy-run.sh`, section 17j, 4 new rows. On the old script the first 2 fail; the other 2 are controls.
- the PATH handed to systemd-run has no such entry, wherever it stood (first, middle, last, `~/.claude` itself), and keeps an entry with
  a space, `~/.claude-other/bin` and `~/x/.claude/bin`;
- the detached job itself sees none;
- controls: a PATH with no such entry is passed as it is; an attached run keeps the caller's PATH.

**Mutants** (`tests/perturb-heavy-run.sh`): five new ones, named "detach keeps ..." and "detach drops ...", and "detach stops at the first".

**Not covered:** an entry that reaches `~/.claude` by another spelling (a symlink, `..`, a doubled slash) is kept. An empty first entry (the current
directory) is lost. A PATH of nothing but
`~/.claude` entries becomes empty, and the unit does not start (75).
