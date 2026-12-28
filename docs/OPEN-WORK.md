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
| `forks` | realmwatch's fork-drift CHECK output, `~/.realmwatch/fleetwatch/fork-drift.json` (`REALM_FLEETWATCH_DIR` first); the list of forks and each fork's state is the lexicon catalog's (`upstreaming`: active, fork-only, dormant; `upstream_owed`), read by fork-drift into `decision` and `owed`, so no second list | per fork, what it still OWES: nothing when the decision is fork-only or dormant or the fork is retired; the owner-confirmed `owed` when the catalog has one; else `ahead` (OUR commits whose patch is absent upstream, unconfirmed: a brand layer or a fix upstream took rewritten is not removed until the owner confirms a count). Fail closed: a file missing, unparsable, over 9 days old (the CHECK is weekly), a row without `decision` (fork-drift before realmwatch #666), a fork the CHECK could not measure, or a count that is not a plain integer is an error, never a zero |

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

## Freshness (why a count can move the wrong way)

On 2026-12-15 `tooling_friction` rose 290 to 319 on the day #428 closed 65 rows: familiar's `~/Projects/dreamteam`
had not fetched, so the run read a ledger from before #428 (the other 29 was a reader change, measured separately).
A working copy can lag its remote, so a ledger that lives in git is never read from the working copy:

- **TOOLING-FRICTION** (`OPEN_WORK_TF_REPO`, default `~/Projects/dreamteam`): `git fetch` then `git show origin/main:docs/TOOLING-FRICTION.md`
  (`OPEN_WORK_LEDGER_REF` to change the ref). A failed fetch is an **error**. The bytes read must hash to the blob the
  ref names (blob control). A tip older than `OPEN_WORK_LEDGER_MAX_AGE_H` (24) makes the count a lower bound (`warn`):
  a quiet repo, or a fetch that sees nothing new. A working copy that differs from the ref is said in `info`.
- **plan FRICTION** (`OPEN_WORK_PLAN_REPO`, default `~/srv/plan.realm.watch`, local-only, no remote to fetch): read from
  `git show HEAD:docs/FRICTION.md`, the gated state, never from the working file (a restored older version with a trivial
  edit and a fresh mtime defeats every mtime or history check, xreview round 3). The bytes must hash to HEAD's blob. When
  the working file differs from HEAD the count is a lower bound (`warn`): rows only in the working file are not counted.
- **Tooling-friction closed rule: the default is OPEN** (Sen, after xreview round 13: free-text cells kept reading closed
  by default, one more shape per round). A Fix cell counts closed only when it BEGINS with an explicit terminal marker
  (closed, fixed, `fix:`, done, merged, shipped, resolved, declined, moot, won't fix, a commit sha, or a GitHub PR link) AND
  names no unfinished word anywhere (pending, needed, todo, not yet, not verified, still open, follow-up, failed, remaining,
  blocked, waiting, partial, incomplete, in progress, investigating, in review, planned, `?`...). An empty cell, `Open...`,
  and anything unrecognised is open, so the count errs high, never low. There is no special case: a dated
  `CLOSED verified` cell that says "follow-up needed" or "failed" is open too. A row with extra cells keeps its last cell only
  when that cell is explicitly terminal and the cells folded in front of it say nothing open or unfinished.
  On the merged ledger (origin/main fce4579+, 568 rows) this reads 447 open: 175 start `Open`, 74 `STILL OPEN`, 71 NOT
  VERIFIABLE or DUP, 68 empty cells and about 183 free-text cells (mostly prose "Lesson..." rows) that carry no terminal
  marker. The cure for the high count is in the ledger, not the instrument: begin a closed row's Fix cell with `Fixed`,
  `Closed` or a sha, and it drops out.
- **DEFERRALS** (Syncthing'd, untracked, so nothing to fetch): a newest list last modified more than `OPEN_WORK_DEFERRALS_MAX_AGE_D` (14) days ago, a `.sync-conflict-` or partial `.syncthing.*.tmp` file in the
  folder, or an older-named list modified later than the newest-by-name one, makes the count a lower bound.
- `OPEN_WORK_TOOLING_FRICTION` / `OPEN_WORK_PLAN_FRICTION` (a file path) bypass these controls, so they are refused (an error) unless `OPEN_WORK_ALLOW_OVERRIDE=1`: for tests, never for the timer.

## Asks: JP and household

The `asks` count is still the CLI's (all of open, snoozed, handback). The line and the JSON also say how it splits, from
plan.realm.watch's own rule (plan-62, merged 3d57f37), read from `GET /api/asks?assignees=all` with the `X-Ask-Key` header:
each row carries booleans `on_now` and `household`; `household` is assignee `cassandra`, or `both-cassandra` in
`jpqueue.hers_quiet_ids`. The split is **jp** (assignee jp, not household, with how many are `on_now`), **household**
(the flag) and **other** (jackson, jessi, realmwatch, both, a both-cassandra that is not quiet). Example:
`asks 232 (jp 167 of which 120 on now, household 44, other 21)`.

- The key is read from `OPEN_WORK_ASK_KEY_FILE` (default `~/Projects/plan.realm.watch/data/ask.key`, familiar only) inside the
  process: never in argv, the output, the JSON or the snapshot.
- The API is a facet and a control, not the count of record. Its id set must equal the CLI's, with the same status per id
  and well-typed fields (`on_now`, `household` booleans). If the key is missing, the API is down, or anything does not
  reconcile, **no split is published** and the asks note says so: the line is `warn` (a lower bound: the count is complete,
  the split is not). A split is never guessed from the CLI's lines. An empty list is accepted only when the CLI also has none.
- The snapshot line carries `asks_split` so the burn-down can chart JP's own number.

## Tests

`tests/test-open-work.sh` (hermetic: stub `flow`, `ask`, `gh` on PATH; fixtures for the files),
`tests/test-open-work-fresh.sh` (a bare origin and a clone left behind: the fetched ref is counted, a failed fetch is an
error, an old tip warns, the plan file's age, Syncthing conflicts), `tests/test-open-work-units.sh` (the timer units) and
`tests/perturb-open-work.sh` (breaks the no-zero rule two ways and the freshness rule two ways in a copy; the tests must go red on each).

## Timer

`systemd/dreamteam-open-work.timer` (daily 07:55, `Persistent=true`) starts `dreamteam-open-work.service`, a oneshot that
runs `scripts/open-work.sh` from the familiar checkout at idle I/O priority. This PR vendors the units; it does not
install them (`scripts/timers-ctl.sh` manages only its own fixed list). Install on familiar with
`systemctl --user link ~/Projects/dreamteam/systemd/dreamteam-open-work.{service,timer}` then
`systemctl --user enable --now dreamteam-open-work.timer`. The run took ~12 minutes in
late December 2026, up from ~5 when it was written (`TimeoutStartSec=40min`; at 15 the 2026-12-27 run was stopped
before it had a count). A limit change needs `systemctl --user daemon-reload` once the checkout has it.
The CHECK line is published to the checks dir like every other CHECK.
