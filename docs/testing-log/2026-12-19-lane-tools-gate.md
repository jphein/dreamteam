# tests/test-lane-tools-gate.sh (new): scripts/lane-tools-gate, scripts/lane-tools-wrapper, scripts/claude-pin.sh

Source: the lead's brief of 2026-12-19. Lanes on a lane host need gh, gmail-fetch and plan-chat, and those tools'
credentials stay on the lead host. They reach those tools through one forced-command ssh key (docs/LANE-TOOLS.md).
Security code: one cross-model review round follows the hand-back.

**What it pins (151 checks; stub tools record argv NUL-separated, the three who variables and stdin):**
- Allowed calls:
  - one call per tool, and every allowlisted verb;
  - argv arrives byte-identical, including `; id`, `$(id)`, backticks, quotes, a newline, unicode, an empty item, `--as`
    and `-`;
  - stdin passes through (a gmail-fetch body, gh `-F body=@-`, `--input -`), and gh `-f k=@x` (a raw value) passes;
  - the tool's exit code comes back;
  - `--as` sets ASK_WHO, GMAIL_FETCH_WHO and GH_PACED_WHO and is not passed on.
- Refused calls exit 126, print one stderr line, and the tool does not run. Refused:
  - gh: `auth token`, `auth status`, every verb outside the allowlist, and a global flag before the verb;
  - gmail-fetch: label, trash-draft, attachment-save, consent, draft-attach, draft-detach, draft-restore, send, and any
    unknown verb;
  - plan-chat: invite, devices, revoke, delivery, target, bridge, watch, redact, and any unknown verb;
  - an unknown tool, or a tool spelled as a path, and a tool with no verb;
  - the file-argument forms listed in the gate's docstring, in the space and `=` spellings (the stubs record argv, so
    this pins the gate's parser, not what the real tools would do with a form it misses);
  - a bad `--as`;
  - every bad wire format: none, empty, v2 even with good items, V1, plain shell text, a bad character, an unpadded item,
    a NUL, non-UTF-8, a tab, a leading space;
  - tools.conf with no entry (a stub of the same name on PATH is never found), a relative path, a missing file, or no
    tools.conf at all.
- Log:
  - one JSON line per call, allowed and refused (a bad wire format too);
  - the line holds time, who, client, verdict, reason and argv;
  - dir 0700, file 0600;
  - an item is cut at 2000 characters, while the tool still gets the whole item;
  - the line exists when the tool starts;
  - a log path that is a directory, or a symlink, refuses the call, and nothing is written through the link.
- Wrapper, through an ssh stub that runs the gate:
  - argv arrives byte-identical, stdin passes through, and the exit code comes back;
  - ssh gets `-i KEY`, BatchMode, IdentitiesOnly and the host;
  - ASK_WHO wins over GH_PACED_WHO, and GMAIL_FETCH_WHO alone travels too;
  - gh `-F k=@path` and `--input path`, and gmail-fetch `--attach` and `--body-file=`, were refused locally with no ssh
    (until r1: the gate alone decides them now, see below);
  - an unknown name is refused locally.
- claude-pin.sh, against a second directory as the target:
  - a live claude refuses, and nothing changes;
  - `--dry-run` changes nothing and names old and new;
  - the target comes from the argument;
  - the version follows the lead's symlink (9.9.7 after a relink);
  - a run copies, links and reads back, and leaves no temp file;
  - a non-version name, no lead symlink, or no target refuses.

**Red first:** 4ad6bbf with no code: 146 of 150 failed. The 4 that passed are claude-pin refusals, true while the script
is absent. One check, "the tool still got the whole item", passed on a missing file at first and was fixed to require
the file before the red commit. In the fix commit one case was added: v2 with good items. Without it, a mutant accepting
any wire version would survive.

**Addition, caller attribution (the lead, 12:0x):** red 835352d, 15 of 163 failing at 870564a. Pinned:
- `--key LABEL` is required in the forced command: none, a bare `--key`, a bad label, an extra argument, another option
  and a 33-character label each refuse, and the line is logged with key null;
- `--as` is required: without it the call refuses, logged with who null and key set;
- every line has `who`, `key` and the marks who=caller-claimed and key=key-bound;
- the wrapper refuses locally with no who variable set, and its call is logged with the key-bound label.
Three mutants were added for it.

**Mutants (tests/perturb-lane-tools-gate.sh, by hand, on a lane host): 21.** Each removes one rule:
- in the gate: `key` dropped from the log line; `--as` optional again; the `--key` check; the verb check; gh auth; `-F k=@path`; `--input path`; the gmail-fetch file flags; the log before exec;
  a log failure; the log followed through a symlink; a PATH lookup; the `--as` check; the wire version; a NUL item; a
  shell over the joined argv;
- in the wrapper: the local file-flag refusal; the who order;
- in claude-pin: a live claude; `--dry-run` writing; a literal version.
The first run (c41ad1f, a lane host): 19 of 21 red. "any wire version" and "a NUL item" survived because the wire
cases carried no `--as`: once `--as` was required they were refused for that, and proved nothing about the wire.
Each wire case now carries a valid `--as` and a valid call and must be refused for its own flaw (the stderr names no
`--as`), with a well-formed control that runs. Both mutants then went red (162 of 163, run on a copy).

## Cross-model review r1 (DO-NOT-MERGE, seven findings) and the rework

**Red first:** da675d5 adds the r1 cases with no code change: 78 of 241 failed at 59b50d6. The code commit after it
turns them green: 242 passed, 0 failed (one case was added with the code: a damaged copy in claude-pin).

| r1 finding | What changed | Pinned by |
|---|---|---|
| 1. gh shorthand parsing reads a lead-host file (`-F=k=@f`, `-iFk=@f`) | `gh api` arguments go through an allowlist of exact forms; nothing is split on `=` to guess gh's parse | `-F=`, `-iF`, `-iFbody=`, `-XGET`, `-X=GET`, each refused |
| 2. gh reaches any destination and can write (`--cache`, URL endpoints) | one endpoint, a GitHub API path only; methods, headers and flags from fixed lists | URL, `//host`, `../`, `repos//x`, `--cache`, `--verbose`, `-p`, `Host:` and `Authorization:` headers, a header with a line break |
| 3. the tool inherits the ssh session's environment | the environment is built (HOME, a fixed PATH, LANG, USER, LOGNAME, XDG_RUNTIME_DIR, the who variables) and passed to `execve` | a caller HOME, GH_HOST, GH_TOKEN, GH_CONFIG_DIR, XDG_CONFIG_HOME and LD_PRELOAD never reach the tool; PATH is the fixed list |
| 4. the log's directories can be swapped for symlinks | each directory opened from its parent with `O_NOFOLLOW`; the log dir must be ours; the log a regular file of ours, opened non-blocking | a symlinked state dir and log dir refuse, nothing written through them; a FIFO refuses with 126, not a timeout |
| 5. claude-pin trusts a file by name and does not exclude a second pin | version from the resolved link inside `versions/`; a lock; sha256 of the existing file and of the copy; an atomic link swap; the readback must name the version, else the old link is put back | a stale file replaced; a held lock refuses; a damaged copy removed; a wrong readback restores the old link; a link outside `versions/` refuses; a relative link inside works |
| 6. a refused call loses a valid `--as` | `who` is set before the call is judged | a refused verb and a missing tools.conf keep the who |
| 7. the tests claim more than they pin | the wrapper no longer checks arguments (the gate alone decides); gmail-fetch flag prefixes refused; `snap()` compares contents too; a non-executable file and a directory in tools.conf; the mutant harness counts a kill only at the check that pins the rule | see the mutants below |

**Mutants (tests/perturb-lane-tools-gate.sh): 41**, each required to fail its named check (a crash or a timeout is not
a kill). They cover the gh allowlist (endpoint, empty segments, unknown flags, a joined short flag, methods, headers,
a header as a prefix match), the built environment and PATH, the gmail-fetch prefix rule, the who on a refused call,
the log dir and file `O_NOFOLLOW`, the non-blocking open, and claude-pin's resolved link, sha checks, lock, lock
release, readback and restore. The run's result is in the PR body.

**Not pinned, and why:**
- the home taken from the password database rather than `$HOME`: every test passes `--home`, because the real lookup
  is the real account's home, which a hermetic test must not write to;
- the atomic link swap in claude-pin (`mv -T` over a temp link): the stub target cannot observe the window a plain
  `ln -sfn` leaves;
- a claude process that starts on the target after the `pgrep` check: the lock keeps two pins apart, not a pin and a
  new claude session;
- a full disk or a short write in the log: not simulated;
- what the real gh, gmail-fetch and plan-chat do with a form the gate passes: the stubs record argv only.

## Cross-model review r2 (DO-NOT-MERGE, six findings) and the rework

**Red first:** 98b867d adds the r2 cases with no code change: 34 of 280 failed at f2acbe1. The code commit after it
turns them green: 280 passed, 0 failed, also under `PYTHONUNBUFFERED=1`.

| r2 finding | What changed | Pinned by |
|---|---|---|
| 1. sshd can hand the gate itself a start-up variable (`LD_PRELOAD`, `PYTHONPATH`) | the gate runs as `python3 -I` and refuses, naming it, any `LD_*`, `PYTHON*`, `BASH_FUNC_*`, `MALLOC_*`, a fixed list of start-up names, or a locale value with a `/`; LANE-TOOLS.md adds an `sshd -T` provisioning check | 18 variables each refused and named; `LC_ALL=C.UTF-8` and `COLORTERM` run; a `sitecustomize.py` on `PYTHONPATH` never runs |
| 2. a dot segment reaches another endpoint (`../`, `%2e%2e`) | the endpoint is percent-decoded and any `.` or `..` segment refuses | six dot forms refused; an encoded slash inside a segment runs |
| 3. gmail-fetch: what its allowed verbs read, and short options | read the installed gmail-fetch: no `fromfile_prefix_chars`, no short option but `-h`, local files read only through the refused flags; every short option now refuses, judged as argparse does | `-o f`, `-a f`, `-h`, `-bx` refused; a `-in:spam …` query (dash and space) runs |
| 4. claude-pin read the old link before taking the lock | the link is read under the lock | another pin's link, made while this one waited for the lock, is the one put back |
| 5. claude-pin took a failed read for "no link", and its rollback was unchecked | `read_old` tells absent, not a symlink and a transport failure apart; an EXIT trap restores after any failure once the swap is sent (`swapped=1` is set first), also on INT, TERM and HUP; the restore is read back | an ssh failure on the read refuses; a swap whose report is lost, a TERM right after the swap, and a restore that fails (reported as COULD NOT restore) |
| 6. the mutant harness counted a timeout after a FAIL line as a kill | a kill needs exit 1, the suite's summary line and the FAIL line | the harness itself; mutants below |

**Mutants: 53** (41 from r1, two re-anchored to the new rollback code, and 12 new). The new ones cover: the start-up
check, the `PYTHON` prefix, the locale `/` rule, `-I` in the shebang, the dot-segment check, the percent-decoding,
the gmail-fetch short-option rule and its space exception, a failed link read taken for "no link", `swapped=1` set
after the swap, the restore not read back, and TERM not trapped. All 53 apply (`PERTURB_ANCHORS_ONLY=1`). The run's
count is in the PR.

**Not pinned, and why (r2):**
- the old link read before the lock: making the mutant takes two edits (a read moved above the `mkdir`), and the
  harness applies one. The suite's lock-snapshot case pins the behaviour (another pin's link is the one restored);
- the dynamic linker acting on `LD_*` before python starts: no test can run the gate under a real `LD_PRELOAD` without
  building a library. The refusal shows the misconfiguration; sshd's settings are what stop it.

