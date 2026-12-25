# 2026-12-23 · sweep-remote-compact: a failed --busy read holds and says why

**Suite:** `tests/test-sweep-remote-compact.sh`, case 15. **Order:** Flow row 93b17b4f (owner Sen, 2026-12-23 02:06; scope ruled 02:2x). The earlier entry for this suite is `2026-12-18-sweep-remote-compact-busy.md`.

## The gap

Line 87 read the pane with `pane_plain.py --busy 2>/dev/null || turn=""`. A reader that failed lost both its exit code and its stderr, and the pane was held as plain `busy`.

The intermittent line the owner saw came from the lead's own sweep. That sweep has the same flaw and is fixed in its own repo. This PR closes the same gap in the remote sweep.

## What it pins

The read keeps its exit code, and the first 160 printable characters of its stderr. Stderr goes to a `mktemp` file in the state dir, which is removed at once. Each failure still HOLDS, and the line says which one:

| Reader result | Line printed |
|---|---|
| non-zero exit | `busy state unread: pane_plain.py --busy exit N: <stderr>` |
| prints `idle` but exits non-zero | not taken as idle: the exit line |
| exit 0, more than one word (the reader's own whole-screen fallback on an exception) | `printed N words, not one answer` |
| exit 0, nothing printed | `printed nothing` |

**Hostile stderr** (quotes, `$(…)`, backticks, ESC, BEL):
- nothing runs;
- ESC and BEL are dropped;
- the rest is printed as text.

**Control:** the real reader on the same pane: poked.

The `--busy` read now runs only for a lane at or over the threshold. It runs after the ctx read, so a lane under the threshold no longer pays for it.

**Unchanged:** `unknown` still holds as `busy state unknown` here (case 13). The stillness rule applies to the lead's own sweep only.

## Checks

| Check | Result |
|---|---|
| The final suite against main's script | 5 FAIL |
| The suite at the head | 42 passed, 0 failed |
| `tests/perturb-sweep-remote-compact.sh` (new, by hand) | 6 red, 0 still green, 0 not applied |

One mutant per rule:
- exit code and stderr dropped;
- screen not told apart;
- empty answer not told apart;
- stderr file kept;
- control bytes kept;
- a failed `idle` taken as idle.

It first ran 5 red and 1 still green. The `idle` + exit 1 test was added for the green one.

## Cross-model round 1 (gpt-6.1-sol, at 7aded15): CHANGES; fixed (case 16)

| # | Finding | Fix | Red |
|---|---|---|---|
| 1 | Bash's command substitution drops NUL bytes, so `i<NUL>dle` read as `idle` and could reach a send. | A NUL becomes `\001` before the substitution, and the line says `printed a NUL byte`. | its mutant |
| 2 | A pass ended by a signal could leave its stderr file. | An EXIT trap removes it, and runs at once on an untrapped TERM. A TERM trap was tried and dropped: bash defers it until the reader ends, and its mutant stayed green. | test: TERM during a 2 s reader, exit 143, no file left (control: the file exists while the reader runs) |
| 2 (KILL) | A KILLed pass runs no trap at all. | Each pass removes `busy-err.*` files older than 15 min. | a 20-min-old file removed; control: a fresh one kept |
| 3 | The fallback path, per-lane reset and overlapping readers were untested. | `mktemp` stubbed to fail: a failing reader says `its stderr not kept`, and an idle one is still poked. Two lanes in one pass (failing, then idle): held, then poked. Two overlapping passes with a barrier that fails on timeout: each line carries its own stderr only, and no file is left. | — |

The first version of the stale-file test passed for the wrong reason. Case 14 redefines `run()` to clear the state dir first. The control "a fresh one is kept" went red and showed it; the test now calls the sweep directly.

Suite: 54 passed, 0 failed, 3 runs in a row.

Mutants: 11 red, 0 still green, 0 not applied. The ones added in this round:
- NUL dropped;
- no EXIT trap;
- no sweep of stale files;
- the sweep takes fresh files too;
- the fallback says nothing.

## Not covered

- A live remote sweep: every lane registered on the lead host is local to it, so this path has no live lane today.
