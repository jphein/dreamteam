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

## Not covered

- A live remote sweep: every lane registered on the lead host is local to it, so this path has no live lane today.
