# scripts/: no grep piped into head -1; the lint covers scripts/ and bounds -m1 properly (2026-12-23)

**Suites:**
- `tests/test-grep-first-match.sh` (from #622). It now scans every file under `scripts/` as well as `tests/*.sh`, and
  exempts only a grep bounded to one line.
- `tests/test-current-team.sh` (new). It pins `dreamteam_current_team` in `scripts/lib.sh`.

The `scripts/` lines were named out of scope on #622. Why the shape fails is in `2026-12-23-tests-grep-first-match.md`:
an early `head` breaks grep's write (rc 2, or 141), so a pipeline under pipefail goes red at random. Flow 76d7fdfa.

## The scripts/ lines

There are seven lines in five files. Each became a form with no early reader:

| file | line | form now |
|---|---|---|
| `scripts/friction-row.sh` | `http_status` | `grep -m1 -oE …`, then the first match by `${s%%$'\n'*}` (`-o` can give two on one line) |
| `scripts/gh-paced.sh` | `retry_after` | `grep -m1 -ihE … \| tr -cd '0-9'` (tr reads everything) |
| `scripts/lane-style-hook.sh` | the lead record's `session=` and `pane=` | `sed -n '/^session=/{s/^session=//p;q}'` (sed stops by itself) |
| `scripts/lib.sh` | `dreamteam_current_team` | `grep -rl … \|\| :` whole, then the first file by `${hit%%$'\n'*}` |
| `scripts/gpu/callwatch.sh` | the docker id, twice | `grep -m1 -o …`, then the first match |

The two lane-style lines are `sed | head`. The lint finds them because the `grep -c` earlier on the line reaches across
`$(`, which #622 kept on purpose. They are rewritten anyway: the hazard is the same one.

**Values.** Each old and new form was compared on 16 inputs with zero, one and several matches. They include two statuses
on one line, two `session=` lines, an empty first `session=`, two team configs naming one id, and two docker ids. All 16
agreed. That comparison was a one-off script, not a suite.

**Exit status (xreview r1 #2, #3).** The new forms are not status-equivalent in every shell. With no pipefail, the old
pipelines took their status from `head` or `tr`, and the new substitutions fail on no match. No caller reads it:

| file | options | how the result is used |
|---|---|---|
| `friction-row.sh` | `set -uo pipefail` | `$(http_status)` inside `die` messages; the function returns printf's status |
| `gh-paced.sh` | `set -u` | the pipe still ends in `tr`, so its status is unchanged |
| `callwatch.sh` | `set -u` | the next assignment (`id=${id#docker-}`) replaces the status |
| `lane-style-hook.sh` | `set -uo pipefail` | the strings are validated by regex; the status is not read |

None of them sets `-e`, and that is the contract these lines rely on.

**lib.sh (xreview r1 #4).** At r1 the lookup ran `grep -rl` whole with `|| hit=""` after it. grep exits 2 when a later
file cannot be read, so that cleared a match it had already printed. Main loses it too whenever its caller runs under
pipefail. It is now `$(grep … || :)`: what grep printed is kept, and a no-match still does not fail a caller's `set -e`.
`tests/test-current-team.sh` pins this with eight cases:
- the session-<8> convention;
- one config naming the id;
- the first of two, in glob order;
- no match;
- no session id;
- a control showing that grep over a matched file and a dangling symlink exits 2 (a directory there is no error, because
  grep -r recurses into it);
- the match surviving that;
- a no-match under `set -e`.

The suite is 7/1 against main's lib.sh and against r1's.

## The lint

**Segments.** A segment may no longer run over a later grep. In `$(grep -m1 a f):$(grep b f | head -1)` the match used to
begin at the first grep, its `-m1` excused the pair, and the unbounded second grep was never seen. #622's own harness had
one such line hidden this way. It and the new mutant to-texts carry `# grep-head-ok:`.

**What counts as bounded (xreview r1 #1, #5; r2 #1, #4; r3 #1, #2).** `-m1` stops after one matching LINE, and that
bounds the output only when nothing else adds lines. A grep piped into `head -1` is exempt only with a count of exactly 1
(`-m1`, `-m 1`, `--max-count=1`, `--max=1`; the last count given wins) and none of these:
- `-o`: one long line can hold any number of matches;
- `-A`, `-B`, `-C`, `-NUM` and the long context names: lines around the match (r2: `-m1 -A200000` writes 200,001 lines);
- `-z`: a "line" is a NUL record, as big as the file;
- `-r`, `-R`, `-h`, `-l`, `-L`, and `-d`/`--directories` with recurse (r4): one line per file. grep takes any unique
  prefix of the action (`rec` is recurse; `r` and `re` are refused as ambiguous, checked on GNU grep 3.11), so only
  `rea`/`read` and `s` to `skip` are excused;
- `-V`, `--help`: several lines, no match needed.

From r3 the words are read the way grep's getopt reads them, not matched as text with a regex:
- A short cluster is read left to right. A digit in it is a context count, so `-1A200000` and `-n5` are context (checked
  against GNU grep 3.11: both print 4 lines of a 4-line file). `m`, `A`, `B`, `C`, `D`, `d`, `e`, `f` and `X` take the rest
  of the cluster, or the next word, as their value, so `-e -o` is the pattern `-o`, not `-o`.
- A long name counts exactly or as any prefix that names one option (GNU grep 3.11's list): `--after=` is
  `--after-context` and `--only` is `--only-matching`. An ambiguous prefix (`--c=3`; grep refuses it with rc 2) or an
  unknown name is never excused.
- `--` ends the options.

The options are read from the grep's own words only, not from the `| head -1` it feeds, so head's `-1` is never taken for
a context count. The words are the shell's words with the quotes removed and what they hold kept (r4: an earlier form
replaced quoted text with a placeholder, which hid `'-o'` and `"-m5"`; quoting keeps a word whole, it does not make it
an operand). So `grep 'x -m1' f | head -1` is a hit (one pattern word, no count), `grep -m1 'a -o b' f | head -1` is not,
and `grep -m1 '-o' x f`, `grep -m1 "-m5" x f` and `grep -m1 \-o x f` into `head -1` are hits. An expansion stays as
written (`$f`), so a variable that holds an option is outside the lint.

From r5:
- `$'…'` and `$"…"` quoting is not read, and a segment holding it is never excused (`$'-o'` is `-o`).
- A redirection and its target are not words, so `grep -m5 x f 2> -m1` has the count 5, not 1. The fd number before
  `>` goes with it.
- More than one file operand is not bounded (one line per file): the first operand is the pattern unless `-e`, `-f`,
  `--regexp` or `--file` gave one. An unquoted glob or brace (`"$d"/*.log`, `{a,b}.log`) can make several words, so an
  operand holding one is not bounded either. This closes the old "several plain file operands are not seen" gap.

From r6:
- A glob or brace blocks the exemption in any word, not only a file operand: `-e {x,-o}` is `-e x -o`, and
  `-e{x,-o}` the same.
- A number before `<`/`>` is an fd only when no quote or escape made part of it: `'2'</dev/null` is the file `2`
  and then a redirection, so `grep -m1 x '2'</dev/null b` has two files.

From #628 (the restart). grep writes diagnostics to stderr, and a bad option prints a usage text of several lines, so
where fd 2 goes matters. Rounds 1 to 5 each found one more way a redirection could put lines into the pipe (`2>/dev/stdout`,
`02>`, `x&>f`, `2>&1>/dev/null`, `>|`, `<( )`). Each was fixed, and then redirections became an ALLOWLIST, which closes
that class rather than the next instance of it:
- An input redirection (`<f`, `<<<w`, `<<EOF`) on fd 0 is excused.
- An output redirection of any fd, `&>` included, is excused only to `/dev/null` (unquoted).
- Everything else is never excused: any dup (`2>&1`, `>&2`, `>&f`, `<&`), any other output target, an input
  redirection on another fd (`2</dev/null`), and an unquoted `(`, `)` or backtick (a subshell, a command or process
  substitution). Some of these are safe (`>&2`, `2</dev/null`); they are refused because the walker does not prove them,
  and `| sed -n 1p` is the fix for such a line.
- A number before `<`/`>` is its fd only when bare and unquoted: `'2'>/dev/null b` is the file `2` and then a
  redirection, so two files.
- The shape keeps a `&` that is part of a redirection (`>&`, `<&`, `&>`) and the `|` of `>|` in the segment; before,
  `grep -o x f 2>&1 | head -1` was never matched. `&>` is an operator even glued to a word (`x&>f`).
- The pipe into head may be `|&`, which sends stderr into the pipe after every redirection the grep names, so
  `|& head -1` is never excused, `2>/dev/null` or not.

Round 6: a quoted pattern holding `grep` moved the shape's start inside the quotes (`grep -m1 -o 'grep -m1 x' f`
matched from the inner `grep`), and the words read from there were not the grep's. A quote still open at the end of a
segment now means it is never excused.

The fd-number normalization (`02>`), the pending-target rule (`2>&1>f`) and the process-substitution check from rounds 2,
3 and 5 were dropped once the allowlist made them redundant: their mutants stayed green, which showed no fixture could tell
them from the allowlist.

The rewrite, as of #628 round 1, finds the same 22 lines on main's tree as the regex form did (15 in `tests/`, 7 in `scripts/`),
and none at the head.

The suite shows the fact behind the rule: `grep -m1 -o x` over one 400 kB line into `head -n 1` fails under pipefail. It
asserts the exact status: 2 with SIGPIPE ignored (the child keeps it ignored, as in a systemd unit) and 141 with it
default. The same grep into `sed -n 1p` gives 0 both ways.

This finds 14 lines in `tests/` that #622 had passed: `-m1 -o | head -1` and one `grep -h -m1` over three files. The 14 are
in 7 files (json-contract, local-model, roster ×7, sweep-remote-compact, unpushed-bundle ×2, unpushed-commits, and
perturb-unpushed-allowlist). Their `| head -1` became `| sed -n 1p`, which prints the first line and reads to the end.
The first line is the same, and so is the status of a grep that finds nothing or fails. The one status that changes is
the one this PR is for: a grep that matched but met the closed pipe (2 or 141) now gives 0. So the forms are not
status-equivalent in every case, and the per-caller contract above is what they rely on.

**The fixture** has 89 lines: 65 must be found and 24 must not. Beyond #622's, the found ones are `-m1 -o`, `-m5`, `-m10`,
a quoted `'x -m1'`, `-h` over files, `--max-count=1 -o`, `-m1` with `-A200000`, `-C2`, `-B 3`, `--context=5`, `-5`, `-z`,
`-l` over files, a clustered `-nA3`, and from r3 `-1A200000`, `--after=200000`, `-n5`, `-e'x' -o`, `--only`, the
ambiguous `--c=3`, `-V` and `-m1 -m5`, and from r4 a quoted `'-o'` and `"-m5"`, an escaped `\-o`, `-d recurse`,
`--directories=recurse`, `-drec` and `--dir=rec`, and from r5 `$'-o'`, `-m5 … 2> -m1`, two files, a glob, a brace,
`-e x` over two files and `-A 5` over stdin, and from r6 `-e {x,-o}`, `-e{x,-o}` and a quoted `'2'` before `<`, and from #628 r1 `-J x 2>/dev/stdout`,
`--text=bad … 2>&1`, `-o … 2>&1`, `>&/dev/stdout` and `&>/dev/stdout`, and from #628 r2 `02>/dev/stdout` and
`x&>/dev/stdout`, and from r3 `2>&1>/dev/null`, and from r4 `2>|/dev/stdout`, `-o` into `>|/dev/stdout`, `|& head -1`
and `2>/dev/null |& head -1`, and from r5 `<(echo) <(echo)` and `2> >(cat)`; with the allowlist also `2</dev/null`, `2>/dev/null >&2`,
`'2'>/dev/null b` and a backtick, and from r6 `-o 'grep -m1 x'`. The quoted, escaped and `$'…'` option lines read stdin, so a file count
cannot catch them for another reason and hide a broken quote rule. Among the ones not found are a bounded grep into
`sed -n 1p`, `-m1 -n -i` into `head -n 1`, `--max=1 --null -H`, `-e -o` and `-- -o` (the pattern is `-o`),
`-m 1 -ni --regexp x`, a quoted `'a -o b'`, `-d skip`, `--directories=read`, `2>/dev/null`, `-e x -e y` over one file,
`"${f}"`, `<"$f"`, `-- -x "$f"`, `&>/dev/null`, `2>|/dev/null` and `2>/dev/null </dev/null`.

## Red first

- The new lint over main's `tests/` and `scripts/` finds the seven `scripts/` lines, the hidden harness line and the 14
  `-o`/`-h` lines. At the head it is 5/0, with 114 `.sh` files of 158 under `scripts/` scanned. The scan fails if it sees
  fewer than 20 `.sh` files.
- The suites that reach the changed lines all pass at the head:

| suite | result |
|---|---|
| grep-first-match | 5/0 |
| current-team | 8/0 |
| friction-row | 199/0 |
| gh-paced | 49/0 |
| lane-style | 99/0 |
| gpu | 404/0 |
| gates | 164/0 |
| roster | 54/0 |
| roster-live | 50/0 |
| lessons | 56/0 |
| json-contract | 50/0 |
| local-model | 45/0 |
| sweep-remote-compact | 54/0 |
| unpushed-bundle | 188/0 |
| unpushed-commits | 477/0 |

  lane-style is 98 with the hook uncommitted. Its committed-mode check SKIPs when the tree's git does not hold the hook.
- `tests/perturb-grep-first-match.sh` (by hand): baseline green, then 57 red, 0 still green, 0 not applied, 0 harness
  errors.
  - It copies `scripts/` and `config.json` with `tests/`. A mutant counts as red only when the suite exits non-zero with
    FAIL lines its own summary counts; a crash is a harness error.
  - The mutants:
    - `-m1` not exempt;
    - pgrep counts;
    - comments not skipped;
    - a marker needs no reason;
    - a `$( )` argument missed;
    - `-o`/`-r`/`-h` no longer disqualify;
    - any count exempt;
    - quoted text read as options;
    - a bounded earlier grep excuses a later one;
    - the scan no longer reaches `scripts/`;
    - one real tests/ line back (self-audit);
    - a tests/ `-m1 -o` line back with head;
    - each of the seven `scripts/` lines back as on main;
    - the lib.sh `|| hit=""` back (against test-current-team);
    - r2: `-A`/`-B`/`-C` not disqualifying;
    - a digit (`-NUM`, `-1A2`, `-n5`) not read as context;
    - the long context names not disqualifying;
    - `-z`/`-l` not disqualifying;
    - head's own `-1` read as a grep option;
    - the ignored-SIGPIPE control not ignoring it;
    - r3: `-V` not disqualifying;
    - a long-name prefix not read as its option;
    - an ambiguous or unknown long name excused;
    - a later count not replacing an earlier one;
    - the value of `-e` read as an option;
    - `--` not ending the options;
    - r4: what single quotes hold dropped;
    - what double quotes hold dropped;
    - a backslash-escaped option read as text;
    - the value of `-d` not read;
    - the value of `--directories` not read;
    - `rec` (a prefix of recurse) excused;
    - r5: `$'…'` excused;
    - a redirection target read as a word;
    - the fd number of `2>` read as a word;
    - two file operands excused;
    - an unquoted glob excused;
    - an unquoted brace excused;
    - `-e` not supplying the pattern;
    - r6: a glob or brace checked in operands only (as in r5), not in an option or its value;
    - a quoted number before `<` taken as an fd;
    - #628, the allowlist: an output redirection allowed anywhere;
    - a dup excused;
    - an input redirection on any fd excused;
    - `(`, `)` and backticks excused;
    - the shape stopping at the `&` of `2>&1`;
    - `&>` glued to a word not an operator;
    - the shape stopping at the `|` of `>|`;
    - the tokenizer leaving that `|` in the target;
    - the shape not seeing `|& head`;
    - `|&` excused when the grep sends stderr to `/dev/null`;
    - #628 r6: a quote still open at the end excused.
  - With the allowlist in, the mutants of the round 2, 3 and 5 rules (`02>`, `2>&1>f`, `<( )`) and of the first `&>`
    rule stayed green: the allowlist already refused what they refused. That code was removed rather than kept as
    rules no fixture can tell apart.
  - In the first r5 run five mutants stayed green: the three quote mutants, `$'…'` and `-A`/`-B`/`-C`. The new file
    count caught those fixture lines for a second reason (the broken word became an extra operand), so the rule under
    test was never alone. Those lines now read stdin, `-A 5` over stdin was added, and all five go red.
  - The quoted-text mutant now stops quotes from opening (so `'a -o b'` splits into words). The r1 and r2 mutants that
    named the regex text were repointed to the walker's code.
  - A first try at that last mutant removed the explicit `SIG_IGN` and stayed green. Python ignores SIGPIPE itself at
    startup, so the child's disposition is set by `restore_signals`, and that is the mutant now.
  - A gh-paced mutant that only dropped `-m1`, and another that only added the head back, stayed green, and the lint was
    right: neither is the shape. Main's line has both changes at once, and that is the mutant now.

## Not covered

- The comparison of old and new forms is by hand, not a suite.
- The lint is lexical. The option list is GNU grep 3.11's; a newer grep's new long option that is a prefix match for a
  listed name could be read as that name. An expansion is taken as the one word it is written as, so a variable that
  holds an option, or an unquoted `$f` that splits into several files, is not seen. A quote nested in `$( )` inside
  double quotes is not followed. A pattern with a `|` inside quotes
  ends the segment early, so that pipeline is not judged.
- `printf … | grep -q`, `| sed 1q` and other early readers are still not linted.
- `perturb-unpushed-allowlist.sh:30` runs only when that harness reports a red, so no green run executes it.
