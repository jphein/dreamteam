# open-work: the one instrument for open work

JP 2026-12-15 10:43: "close out all open work". A tracker nobody can count is not closable, so there is one instrument:
`scripts/open-work.sh` (the readers are in `scripts/lib/open_work.py`; the rules are in its header). Phase 0 of
`scratch/open-work/STRATEGY.md`; Phase 1 (triage) and 2 (burn-down) read this file's output.

## Sources

| Source | Read by | Closed means |
|---|---|---|
| `flow` | `flow list --open --json` (the default list is capped at 500 recent rows; `--open` is the source of truth) | not in `--open` |
| `asks` | `ask list --status open`, `snoozed`, `handback` (text; no timestamps, so age and last touch are null); each filtered read is checked against `--status all` (an open/snoozed/handback item the filters missed, or a filtered item of another status, is an error) | not listed |
| `gh_prs`, `gh_issues` | GitHub REST search `user:jphein`, `org:techempower-org`, `is:open archived:false` (cap 1000 per query, past it is an error) | not open |
| `tooling_friction` | `docs/TOOLING-FRICTION.md` rows; columns found by header word | open = Fix cell starts with "Open" (the ledger's own word; 257 of 562 on 12-15, the number STRATEGY counted), is empty, or its first 40 characters say needed/failed/pending/todo/not yet/still/but…; every other Fix cell names what was done |
| `plan_friction` | the plan's `docs/FRICTION.md` (familiar: `~/srv/plan.realm.watch/docs/`) | Status starts with shipped or declined |
| `deferrals` | the newest `DEFERRALS-<date>.md` (familiar) | row id listed in `scratch/open-work/deferrals-triage.md` as CLOSE-DONE, CLOSE-MOOT, DUP or WONTDO |
| `branches` | `scripts/lib/unpushed_commits.py` (ahead of every remote, or no remote) under `~/Projects:~/srv`, `ionice -c3`, read-only | pushed |
| `handoffs` | `HANDOFF*.md` not modified for 7 d under `~/Projects:~/srv:~/.claude/projects` (find -maxdepth 8, published as the source's `scope`; .git, node_modules, venvs, vendor and caches pruned; directories it may not enter are counted in the source note and make the count a lower bound) | newer than 7 d or removed |

The plan, DEFERRALS and the Flow ledger live on familiar: run the timer there. On another host those sources read
as errors (the line fails), never as zero.

## Rules

- **An unreadable source is an error, never a zero.** A command that fails, JSON that does not parse, an ask line that
  does not parse, a search past the cap or marked incomplete, a missing file: the source is `error`, the line fails.
- **Positive control.** An empty open list is believed only if a second read that must be non-empty when the reader
  works (all states, any age) returns something. Friction ledgers must show at least one closed row, or the closed-rule
  or the file shape is wrong. Branches: zero repositories looked at is an error. Handoffs: no HANDOFF file of any age is an error.
- **Status:** `fail` when a source is unreadable; `warn` while any item is untouched 14 d or more or has no owner
  (sources that cannot say when they were touched are not counted stale); `ok` otherwise. The STRATEGY "done" state.
- **Snapshot:** `snapshots.jsonl` in `~/.local/state/dreamteam/open-work/`, one line per day (counts per source, total,
  stale, unowned). The first run of a day stands; a failed run adds nothing.
- Owners of GitHub items come from `~/.config/dreamteam/repo-owners.tsv` (`owner/repo` or repo name, else `sen`).

## Tests

`tests/test-open-work.sh` (hermetic: stub `flow`, `ask`, `gh` on PATH; fixtures for the files) and
`tests/perturb-open-work.sh` (breaks the no-zero rule in a copy two ways; the test must go red on both).

The systemd timer (daily) comes after this lands.
