# `--json` for the interface verbs

Issue 199 and Flow 2194b16b. The lexicon's interface entry lists dreamteam's verbs, and three of them lacked `--json`: `pr-gate`, `pr-merge` and `cascade`. Each now takes `--json` as its **first** argument and prints one JSON object for the run. `scripts/verb-json.sh` builds that object, and each verb hands itself to it in one line after its shebang.

```
scripts/pr-gate.sh  --json <owner/repo> <pr>
scripts/pr-merge.sh --json [--dry-run] [pr-merge's other options] <owner/repo> <pr>
scripts/cascade.sh  --json [--dry-run] [cascade's other options] <owner/repo> <pr>[:<lane>] …
```

## The object (`dreamteam.verb/v1`)

```json
{"schema": "dreamteam.verb/v1", "verb": "pr-gate", "args": ["o/r", "12"], "exit": 1, "result": "not_green",
 "ok": false, "dry_run": false, "stdout": ["NOT GREEN: …"], "stderr": ["NOT GREEN: …"]}
```

| key | meaning |
|---|---|
| `schema` | always `dreamteam.verb/v1` |
| `verb` | `pr-gate`, `pr-merge` or `cascade` |
| `args` | the arguments the verb ran with (without the leading `--json`) |
| `exit` | the verb's exit code, which is also the process's exit status |
| `result` | that code as a word (below); `exit_<N>` for an undocumented code |
| `ok` | `exit == 0` |
| `dry_run` | `--dry-run` was among the arguments |
| `stdout`, `stderr` | the verb's own lines, unchanged (one trailing newline dropped) |

`result` comes from each verb's EXIT CODES section:

| verb | 0 | 1 | 2 | 3 | 4 | 22 |
|---|---|---|---|---|---|---|
| pr-gate | `green` | `not_green` | `usage` | `unreadable` | `no_checks` | |
| pr-merge | `merged` (`would_merge` on a dry run) | `gate_refused` | `usage` | `unreadable_or_rejected` | `no_stamp` | `base_refused` |
| cascade | `merged_all` | `needs_rebase` | `usage` | `stopped` | | |

## Rules

- **The exit status is the verb's own.** A caller that reads only `$?` gets the same verdict with or without `--json`.
- **stdout is exactly one object.** The wrapper writes to stderr only when it fails itself: exit 3 when jq is missing, no temp dir can be made, or the verb is unknown. In those cases the verb did not run, except when jq cannot build the object, and the line says so.
- **`--json` only as the first argument.** A second `--json` reaches the verb as an ordinary argument, which is a usage error. The inner run carries `DREAMTEAM_VERB_JSON=1`, so it never wraps twice.
- Lines are not parsed for the verdict; `exit` and `result` are the verdict.
- Tests: the `--json` block of `tests/test-pr-tools.sh`.
