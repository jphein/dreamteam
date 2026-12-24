# No grep piped into head -1 in scripts/ or tests/; the lint is an allowlist (2026-12-23)

**Suites:**
- `tests/test-grep-first-match.sh` (from #622). It now scans every file under `scripts/` as well as `tests/*.sh`, and
  reads no grep option: the only excuse is a `# grep-head-ok: <reason>` marker.
- `tests/test-current-team.sh` (new). It pins `dreamteam_current_team` in `scripts/lib.sh`.

This replaces #628 (closed): the same `scripts/` changes, and a lint with no option reading. The `scripts/` lines were
named out of scope on #622. Why the shape fails is in `2026-12-23-tests-grep-first-match.md`:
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


**The other lines.** The lint below is line-level, so it also finds a grep and a `head -1` that sit in two pipelines on
one line. Eight more lines are rewritten to `| sed -n 1p`, the same first line: `scripts/friction-row.sh` (the
malformed-row check, `|| true` kept), `scripts/unpushed-commits-check.sh` (after `sort`, in a process substitution
whose status is not read), and in tests/ `test-prune-nights.sh` and `test-lane-session-key.sh` (a grep into head:
the hazard itself), `test-overnight-guarded.sh` (`ls -d`), `test-local-jobs.sh` (`printf`),
`test-transcripts-push-mux.sh` (`sed -n s///p`, joined to a grep by a continuation) and
`probe-unpushed-bundle-unit.sh` (a remote `bash -c`).

## The lint: an allowlist, no option parsing

This replaces #628, closed at its round 7. Rounds 1 to 7 there, and the rounds on the PR before it, each found one
more way a grep that looks bounded is not: `-o`, a larger count, context options, `-z`, files, globs and braces,
quoting, `$'…'`, redirections of every kind, `|&`, and at round 7 a pattern that is itself the word `grep`. Each was a
fault in reading grep's options to EXCUSE a line. This lint excuses nothing by reading options.

**The rule.** In every file under `scripts/` and every `tests/*.sh`, a line (backslash continuations joined; reported
at its first line) where a `grep` word is followed anywhere later by a pipe into `head -1`, `head -n 1` or `head -n1`
(`|&` too) is a hit. The one excuse is a marker naming why: `# grep-head-ok: <reason>` (a marker with no reason does not
count). A line whose first non-blank character is `#` is a comment. `pgrep`, `zgrep` and other `*grep` names do not
count. A grep bounded by `-m1` is a hit too: the fix is `| sed -n 1p`, which never depends on the bound.

**Not covered (lexical):** a grep and a head joined only through a heredoc, a variable or a function are not seen; a
`head -1` reached through an alias or `$cmd` is not seen. (Until round 1 a marker anywhere on the line, even in a
string, excused it; see below.)

**The fixture** has 97 lines. Lines 1 to 89 are #628's fixture as it stood at round 7, so every shape a review round
named is a line here; 84 of them are found and five are not (pgrep, a comment, `head -12`, a line marked with a reason,
`sed -n 1p`). Lines 90 on are new: round 7's finding (`grep -o grep -m1 "$f" | head -1`), a quoted `|` in a pattern
(`grep 'a|b' "$f" | head -1`, a gap the segment regex of #622 had), a continuation found at its first line, a grep
bounded by `-m1` (found), and three controls not found: `sed -n 1p`, `ls | head -1`, a marker with a reason. A
control checks the fixture has its 97 lines.

The suite keeps the fact behind the rule: `grep -m1 -o x` over one 400 kB line into `head -n 1` fails under pipefail
with exactly 2 (SIGPIPE ignored, as in a systemd unit) and 141 (default); into `sed -n 1p` it gives 0 both ways.

## Red first

On main's tree the new lint finds 30 lines (21 in tests/, 9 in scripts/: #628's 22 and the eight above, the
perturb harness's own mutant line among them); at the head, none. Suite 5/0.

**Mutants** (`tests/perturb-grep-first-match.sh`, rewritten for the new rule; the tree, tests/ and scripts/, is
copied, so a mutant can put a real line back): pgrep counts as grep · comments are not skipped · a marker needs no
reason · continuations are not joined · head -12 counts as head -1 · `|&` is not a pipe into head · `head -n1` with no
space is missed · a grep bounded by -m1 is excused (the old rule) · one real line back in tests/ · one real line back
in scripts/ (which also shows scripts/ is scanned). 10 red, 0 still green, 0 not applied.

## Cross-model round 1 (#630, MERGE-AFTER-FIXES, six points)

1. **A pipeline carried on by a trailing `|` or `|&`** (no backslash) escaped. A command line now joins the next
   physical line when its code ends in an odd backslash or in `|`, `|&`, `||` or `&&`; comment and blank lines between
   join as nothing.
2. **A comment ending in a backslash** was joined to the next line and the whole skipped as a comment, though bash runs
   that next line. Comments are now cut per physical line, before any joining: a `#` that begins a word outside quotes
   starts one (`$#` and a quoted `#` do not), and it carries nothing on.
3. **A marker inside quoted text** excused a real pipeline after it. The marker now counts only in a comment.
4. **Symlinks** under `scripts/` and in `tests/` were left out (`find -type f`). The listing now follows them
   (`find -L`): a symlinked file, or a file in a symlinked dir, is read where it points.
5. **The scan failed open:** `mapfile < <(…)` dropped the lint's status, so a crash read as no hits. The scan is now
   one function, `verdict`, whose status separates clean (0), hits (1), a failed listing (3), a failed lint (4) and a
   tree under the floor (5); only 0 passes.
6. **Exit status of the lane-style `sed` rewrites:** the final `sed` returns 0 on no match where `grep | head` under
   pipefail returned 1. The review found it safe for this caller (no `-e`, the values are checked by regex after), as
   the table above says; no change.

**Fixture** 111 lines: 14 new (lines 98 to 111): found are a `|` carry, a `|&` carry, a carry past a comment line, the
line after a backslash-ended comment, a quoted marker before a real pipeline, `$#` unquoted before a pipeline, and a
quoted ` #` in a pattern; not found are the carried lines themselves (reported at the first line), the comment lines, and a
`||` carry with no head. Against round 1's lint the new lines 98, 100, 102, 106 and 107 are not found (the suite red, 6/2).
**Scan controls** (new): a temporary tree with a symlinked file in `scripts/`, one in `tests/`, and a symlinked dir;
all three are reported. A lint that exits 2 gives status 4, and a listing of a missing tree gives 3; neither passes.
Suite 8/0.

**Mutants** (ten new, three repointed at the new code): a pipe at the end does not carry · `|&` at the end does not
carry · a comment's backslash carries · a marker in quoted text counts · `$#` starts a comment · a quoted `#` starts a
comment · symlinks in scripts/ not followed · symlinks in tests/ not followed · a failed lint is a pass · a failed
listing is a pass. 20 red, 0 still green, 0 not applied.

## Cross-model round 2 (#630, CHANGES, four points)

Each point was a lexer that read a line at a time missing shell's own rules: (2) a `#` after a quoted part
(`'x'#suffix`) or an escaped space (`x\ #suffix`) was read as a comment; (3) backslash-newline was joined with a space,
so `gre\`+`p` or `head -\`+`1` was missed; (4) quote state reset at every line, so a quote running over lines with a
marker-like line inside excused a real pipeline; (5) the self-skip matched the suite's basename anywhere.

**The lexer is now one pass over the whole file**, keeping word and quote state across lines: `'…'`, `$'…'`, `"…"` and
`$( … )` nest (inside double quotes too, with `(` and `)` counted); a `#` that begins an unquoted word starts a comment
that ends at its line; backslash-newline is removed with nothing in its place; a newline outside every context ends the
command unless a pipe, `|&`, `||` or `&&` carries it; a heredoc's body is linted as text of its own, so a quote in it
reaches no further. Two guards keep it honest: **a shell file that ends inside a quote is reported** (status 1, with the
line the quote opened on), so a misread can never pass silently; and **a Python file is read one line at a time**, since
its quoting is not shell's. The self-skip is by the suite's own path. On this tree no file ends inside a quote and none
is hit; on main's tree it finds the same 30 lines as round 1's lint, line for line.

**Fixture** 138 lines, 27 new (112 to 138). Found: `'x'#suffix`, `x\ #suffix`, `gre\`+`p`, `head -\`+`1`, a quote over
three lines holding a marker-like line, the line after a heredoc whose body has an apostrophe, a heredoc body holding
the shape, `"$(… | head -1)"`, the line after `"$(…)" # it's`, `$'it\'s'`, and a top-level pipe and `|&` carried over a
newline and over comment lines. Against round 1's lint, 112, 113, 114, 116 and 118 are not found (suite 5/3).
**Scan controls** (new in the tree control): a file named like this suite under `scripts/` is scanned; this suite's own
path is skipped; a shell file ending inside a quote is reported; a Python file with `'it\'s'` on line 1 is hit at line 2.
Suite 8/0.

**Mutants** rewritten for the lexer: 29 red, 0 still green, 0 not applied. New: comments not cut · backslash-newline
leaves a space · a pipe or `|&` at the end does not carry · a comment's backslash carries · a marker in quoted text
counts · `$#` starts a comment · a `#` after a closing quote is a comment · an escaped space ends a word · a quote ends
at its line · heredoc bodies not split off · heredoc bodies not linted · `"$( … )"` does not nest · `$'…'` is a plain
quote · the self skip is by basename · an open quote at the end passes · Python lexed as shell. The two pipe-carry
mutants were green until top-level carries were added to the fixture: every earlier carry sat inside `$( … )`, where a
newline goes on anyway.

## Cross-model round 3 (#630, CHANGES, two points)

The review confirmed round 2's four points closed, each with a fixture line or control and a mutant. Two more:
(2) the `)` that ends a `$( … )` was read as an operator, so a `#` right after it (`grep "$(printf x)"#suffix …`,
or unquoted `$(printf x)#suffix`) began a comment and hid the pipe; it now ends a substitution as part of a word, and
only a subshell's `)` (still an operator) lets a `#` start a comment. (3) The listing passed names newline-delimited,
so a file named `scripts/new<newline>line.sh` became two names, and if both halves existed and were clean the real file
was never read; names now go NUL-delimited from `find -print0 | sort -z` to `mapfile -d ''`, and the lint prints a
name's backslash and newline escaped, so one hit is one report line.

**Fixture** 141 lines (three new: the two `$( … )#` lines, found; `(true)#…` after a subshell, not found); round 2's
lint misses 139 and 140. **Scan control:** a file named with a newline, beside clean files named after both halves, is
reported once, as `scripts/new\nline.sh:1`. Suite 8/0. **Mutants:** three new (the end of `$( … )` starts a word,
names newline-delimited, a newline in a name reported raw), one repointed (a failed listing); 32 red, 0 still green,
0 not applied.

## Cross-model round 4 (#630, CHANGES, two points)

The review confirmed round 3's two points closed, with their checks. Two more: (2) backtick substitutions were not a
context, so a grep whose backtick substitution ran over a newline, piped into `head -1` after it, was cut at the newline
into two harmless lines; a backtick now
opens a code context (inside double quotes too) that only the next backtick closes, and a `)` closes only a `$(` or a
`(` inside one, never a backtick. (3) The self-skip compared real paths, so a symlink to the suite was skipped too; it
now compares the given path only.

**Fixture** 146 lines (five new): the backtick substitution over a newline (found, its second line not), a pipe inside
backticks inside double quotes, a quoted ` #` inside backticks inside double quotes, a `case … x)` inside backticks; round 3's lint misses 142
and 145. **Scan control:** `scripts/self-link.sh`, a link to the suite's own path, is read and reported. On main's tree
the lint still finds the same 30 lines. Suite 8/0. **Mutants:** four new (backticks not tracked, backticks in double
quotes not tracked, a `)` closes a backtick, a link to the suite is skipped), one repointed (the basename skip); 36 red,
0 still green, 0 not applied.

## Cross-model round 5 (#630, CHANGES) and the claim

Round 5 listed about forty more spellings, in five groups: quoted or escaped command names (`gr''ep`, `\head`,
`$'gr\x65p'`), words before `head` (`command`, `env`, `!`, a redirection, a `{ … }` or `( … )` group) and options
between `head` and its count (`-q`, a redirection), groups held open over newlines, a `#` inside `${ … }` read as a
comment, and a Bash script read as Python (by a `.py` name, or by an `env -S bash # python` shebang). It also
confirmed round 4's two points closed and that every listed file is read.

A regex lint over shell is never a parser, so the class of spellings has no end. The ruling: fix the accidental
spellings, and in the same head narrow the claim to the shapes a person writes in this repo, listing the excluded
spellings. Round 6 is the last. The suite's header now states **the claim**: a grep word followed later on its command
line by a pipe (`|` or `|&`) into `head` taking its first line. Before `head`, it allows `command [-p]`, `env`, `!`,
`{`, `(` and redirections; after it, `-q`/`-v`/`-z` (with their long forms) and redirections. The count may be `-1`,
`-01`, `-n1`, `-n 1`, `-n 01`, `-n +1`, `--lines=1` or `--lines 1`. **Not covered:** a quoted or escaped command name,
a path (`/usr/bin/head`), a variable, a function or alias, and a loop or `if` block piped into `head`.

**The fixes:** `${ … }` is a context (inside double quotes too), so a `#` there is content. A `{ … }` group (not a
function body) and a `( … )` group hold a command over newlines. The prefix, options and counts above are read. A
file is Python by its shebang's interpreter (through `env` and its options), else by a `.py` name, so a Bash shebang
beats the extension. A hit is now reported at the line of its grep word, not the line its command started on.

**Fixture** 189 lines (43 new). The covered spellings from round 5 are found, along with every group and `${ … }`
line. The controls are not found: `-n 10`, `--lines=12`, `-n +12` and a function body. The boundary lines are not
found either: `gr''ep`, `\head`, `/usr/bin/head`, `$'gr\x65p'` and `'head'`. This pins the claim both ways, and a
mutant that widens or narrows it goes red. **Scan controls:** `scripts/sh.py` (a Bash shebang, hit at line 2),
`scripts/envs` (`env -S bash # python`, line 2), `scripts/envpy` (`env -S python3 -u`, read as Python, line 3). On
main's tree the lint finds the same 30 lines as before. One is now reported one line lower (`transcripts-push-mux`,
104 to 105), the grep's own line inside a continued command. Suite 8/0. **Mutants:** sixteen new (one per fix), one
that widens the boundary to `/usr/bin/head` and `\head`, five SHAPE mutants repointed; 53 red, 0 still green, 0 not
applied.

## Cross-model round 6 (#630, CHANGES, three covered misses) and the fresh PR

Round 6 found shapes inside the claim that the lint missed, so #630 closed and this PR carries every round's finding:

- (1, 2) **Redirections.** The old pattern wanted whitespace after `head` and knew only `N>`, `N>>`, `N<` with an
  unquoted target. Missed: `head</dev/stdin -1`, `head>/dev/null -1`, `head -q</dev/stdin -1`, a quoted target with a
  space (`>"out file"`), `>|`, `&>` and `&>>`, and `{fd}>`, before or after `head`. Now every redirection is blanked
  (replaced by spaces of the same length, so a hit keeps its line) before the shape is matched, wherever it stands
  and however it is attached: `N>`, `N>>`, `>|`, `&>`, `&>>`, `N>&M`, `N<`, `<>`, `N<&M`, `{fd}>`, with a plain,
  quoted or concatenated target. A heredoc (`<<`) and a process substitution (`<(`, `>(`) are not redirections to
  a file and stay. Every spelling above is a fixture line.
- (3) **`env` operands.** The shebang reader dropped `env`'s options but not their operands, so `env -u python3 bash`
  read as Python. `env_command()` now skips `-u NAME`, `-C DIR` (attached or as the next word, also inside a short
  cluster), `NAME=VALUE` and long options, and reads `-S` / `--split-string` as the start of the command line.
  Scan controls: `scripts/envu` (`env -u python3 bash`, read as shell, hit at line 2) and `scripts/envc`
  (`env -C /tmp python3`, read as Python, hit at line 3).
- (4) The claim keeps its named exclusions; these were not among them.

Red first: the new fixture and scan controls against the round-6 lint (its REDIR, PREFIX, OPTS and shebang lines put
back) give 6 passed, 2 failed (the fixture case and the scan control, with `scripts/envc` misread as shell). Suite
8/0. **Mutants:** four repointed to the blanking and to `env_command()` (one, "a grep bounded by -m1 is excused",
had gone stale by the same change). Seven new: blanking cut instead of same-length; `&>`, `{fd}>`, `>|`, a
double-quoted target; `env -u/-C` take no operand; the old `env` filter put back. 58 in all, every one applies once.

## Cross-model round 1 of #638 (CHANGES, six points)

- (1) `&>>` had no fixture line: two added (before and after `head`, with a quoted target).
- (2) **A redirection target holding `$( … )` was blanked whole**, pipeline and all
  (`printf '%s\n' x >"$(grep x "$f" | head -1)"` was not found). A target now blanks only when it holds no command
  substitution: a double-quoted target is plain characters, escapes and `$NAME` / `${NAME}`; a `$(`, a `$((` or a
  backtick ends the match, so the line is read as code.
- (3) **An escaped target** (`>out\ file`, `>"out\" file"`) ended at the escape. A backslash and the character after
  it are now one unit, unquoted and inside double quotes.
- (4) **Excluded grep names were reported** (`\grep`, `'grep'`, `/usr/bin/grep`). The grep word now needs no `\`, `/`
  or word character before it, and is not a name quoted on both sides. A Python string such as
  `cmd = "grep x f | head -1"` is still found (a quote before it, a space after).
- (5) **A count ran on** (`head -1x`, `head -n 1x`): the count must now end at whitespace, the end, `|`, `;`, `&`,
  `)`, `}`, a backtick or a quote.
- (6) **A wrapper glued to `head`** (`envhead -1`, `commandhead -1`) read as `env head`: `command [-p]` and `env` now
  need whitespace after them.

Fixture 214 lines (12 new: five found, seven not). Red first against the round-1 head: 205–207 missed and 208–214
reported, matching the review line for line. Suite 8/0. **Mutants:** six new (one per rule; the two grep-name rules
apart), four repointed ("pgrep counts as grep", "head -12 counts as head -1", "command/env before head missed",
"a double-quoted target is cut"). 64 in all, every one applies once.

## Cross-model round 2 of #638 (CHANGES, one miss and two pins)

- (1) **A descriptor digit glued to a word was taken as a descriptor**: in `head -1>out` the `1` and the `>` were
  blanked together, so the count lost its `1` and the line was not found (`head -n1>out` likewise). A digit or
  `{NAME}` now opens a redirection only at a word start (after whitespace, `|`, `;`, `&`, `(` or `)`); elsewhere the
  `>` alone is blanked and the count stays.
- (2) A target holding `$(( … ))` or a backtick is not blanked: two fixture lines pin it (both found).
- (3) `command -phead -1` is not a wrapper before `head`: one fixture line pins it (not found).

Fixture 219 lines (five new: four found, one not), 157 found. Red first against the round-1 head: 215–216 missed,
the rest as before. Suite 8/0. **Mutants:** two new ("a descriptor inside a word": the word-start lookbehind
dropped; "command -p needs no space": the whitespace check moved before `-p`). 66 in all, every one applies once.

## The whole harness at the round-3 head (25599fdd): one green, two not applied, closed

The line above ("every one applies once") was wrong: the whole harness at 25599fdd gave 63 red, 1 still green and 2
not applied. Round 2's word-start lookbehind rewrote the head of `REDIR`, so "&> and &>> are not redirections" and
"{fd}> is not a redirection" no longer found their text: both repointed at the new pattern. "A redirection is cut, not
blanked" was a test gap: the hit's line is read from its offset in the blanked text, so a cut shifts it left, and no
case put a grep on a line after redirections. New case: `cat 2>>e1 3>>e2 4>>e3 "$f" |` then `grep x | head -1` on
line 2 must be reported at line 2 (the cut gives line 1; checked on both before the case went in). Suite 9/0; the
three mutants red, run alone.

## Cross-model round 4 of #638 (CHANGES, three points), fixed

- (1) The case above pins the **shortening** of a blanked redirection only: a padding substitution shifts the offset
  forward and still mapped to line 2. New case: twelve redirections before `| grep x |` near the end of line 1, `head -1`
  on line 2, must be reported at line 1 (a substitution that lengthens pushes the offset onto line 2). Mutant "a
  redirection is padded, not blanked" (one space more per redirection).
- (2) The mutant "{fd}> is not a redirection" removes brace descriptors for every operator: renamed "brace descriptors
  are not recognized".
- (3) Each option the rule promises after `head` is pinned: fixture lines `head -v -1`, `-z`, `--quiet`, `--silent`,
  `--verbose`, `--zero-terminated` (all found), one mutant per option (seven: -q, -v, -z and the four long forms).

Fixture 225 lines, 163 found. Suite 10/0. The harness takes `ONLY='<regex>'` to run a part. The round-4 part at this
head: 10 red, 0 still green, 0 not applied. Red first, the same part against the tests at e81ec8b7: 2 red ("options
after head missed", "-q after head missed", already pinned by `head -q`), 7 still green (the five new options and the
padding): the new cases are what kill them. 74 mutants in all.

## Cross-model round 5 of #638 (CHANGES, one point; round 4's three confirmed closed)

- A bare zero-padded count (`head -01`) was promised and unpinned: the `0*` of the bare form could be dropped with the
  suite green. Fixture line `grep x "$f" | head -01` (found); mutant "bare -01 missed" (`0*1` → `1` in the bare form).
  Fixture 226 lines, 164 found. Suite 10/0. 75 mutants in all.

## Cross-model round 6 of #638 (CHANGES, three points; round 5's confirmed closed) — the last round #638 may have

- (1) The `&&` newline carry the header promises was unpinned (the multiline `||` case holds no head): fixture lines
  `grep x "$f" &&` / `printf '%s\n' x | head -1`, found at line 1 (its second line not). Mutant "&& does not carry a
  line" (`&&` dropped from CARRY).
- (2) A double-quoted `"head"` is an exclusion the header names (a quoted command name) but only `'head'` and `\head`
  were pinned: fixture line `grep x "$f" | "head" -1`, not found. Mutant "a double-quoted head counts".
- (3) env's long options with an operand (`--unset NAME`, `--chdir DIR`) in a shebang were unpinned (the short `-u`
  and `-C` were): `#!/usr/bin/env --unset python3 bash` is bash (its split pipeline found at line 2) and
  `#!/usr/bin/env --chdir /tmp python3` is Python (line 3). Mutant "env's long options take no operand".

Fixture 229 lines, 165 found. Suite 10/0. 78 mutants. Under the round cap (six), a last round that is not MERGE closes
the PR: these fixes are carried by the fresh PR that replaces #638, every finding listed with its red test.

## #643 cross-model round 1, on the merged head (CHANGES; evidence after the merge) — this follow-up

The three points carried from #638 round 6 were confirmed closed. Two promised rules had no case:

- (1) `N<&M` is in the `REDIR` comment's list but no fixture line used it: `grep x "$f" | head 0<&3 -1`, found.
  Mutant "N<&M is not a redirection" (`<&` dropped from REDIR).
- (2) The header excludes a quoted command name, but only `'grep'` was pinned: `"grep" x "$f" | head -1`, not
  found. Mutant "a double-quoted grep counts" (the quote guard narrowed to single quotes).
- (3) The review asked for the whole harness at the final head, reported as red / still green / not applied: the gate
  line carries it.

Red first: both mutants still green against main's test file, red against this one. Fixture 231 lines, 166 found.
Suite 10/0. 80 mutants.

## #647 cross-model round 1 (CHANGES)

Both #643 r1 points confirmed closed. Two more promised rules had no case:

- (1) `<>` is in the `REDIR` promise but unused: `grep x "$f" | head <>file -1`, found. Mutant "<> is not a
  redirection".
- (2) `env_command()` promises an attached `-SSTRING`; only the separated `-S python3` was pinned (dropping the
  branch still skips the `-S` word and reaches the interpreter). Synthetic file `scripts/envsa` with
  `#!/usr/bin/env -Spython3` is Python: line 3 only. Mutant "an attached env -S is not split".

Red first: both mutants still green against the previous test file, red here. Fixture 232 lines, 167 found. Suite
10/0. 82 mutants.

## #647 cross-model round 2 (CHANGES)

Both round-1 points confirmed closed. Three more spellings `env_command()`'s docstring promises had no case:

- (1) `--split-string=STRING`: synthetic `scripts/envss1`, `#!/usr/bin/env --split-string=python3`, Python, line 3
  only. Mutant "--split-string= is not split".
- (2) `--split-string STRING`: synthetic `scripts/envss2`, Python, line 3 only. No mutant: dropping that branch is
  equivalent (the generic `--` skip steps over the same word and scanning goes on as after the branch's restart).
- (3) A short cluster with `u` after another option, `-iu NAME`: synthetic `scripts/enviu`,
  `#!/usr/bin/env -iu python3 bash`, bash, line 2. Mutant "u or C only first in a cluster".

Red first: both mutants still green against the previous test file, red here. Fixture 232 lines, 167 found. Suite
10/0. 84 mutants.

## #647 cross-model round 3 (CHANGES)

Round 2's three points confirmed closed, and the `--split-string WORD` equivalence confirmed. Four more gaps:

- (3) env's attached operand: synthetic `scripts/envca`, `#!/usr/bin/env -C/tmp python3`, Python, line 3. Mutant
  "an attached -C operand skips a word" (`step = 2`).
- (4) `NAME=VALUE` skipped: synthetic `scripts/envnv`, `#!/usr/bin/env TEST=value python3`, Python, line 3. Mutant
  "NAME=VALUE is the program".
- (5) A `#` inside a nested `${ … ${ … } … }`: fixture line `: ${v:-${w:-x} #}; grep x f | head -1`, found. Mutant
  "a nested ${ is not held".
- (6) The listing floor: a clean tree with one `.sh` in `scripts/` at a floor of 2 is a failed scan (5); the same tree
  at a floor of 1 is clean (0). Mutant "no listing floor".

On the way: the first draft of the fixture message held an unescaped `${ … }`, which bash ran as an expansion. The
check then printed neither PASS nor FAIL, and the suite still said 0 failed. The text is now escaped (`\${`), and the
count was read: 11 PASS lines for 11 checks.

Red first: the four mutants still green against the previous test file, red here. Fixture 233 lines, 168 found.
Suite 11/0. 88 mutants.

## #647 cross-model round 4 (CHANGES): the two defects; the rounds stop here (lead's ruling)

Round 3's four points confirmed closed. Round 4 listed about forty more unpinned docstring promises and two real
defects. By the lead's ruling (a test-only PR owes no review round; a reviewer that finds forty unpinned promises per
round on a lint's docstrings is not a path to MERGE) the rounds stop: the two defects are fixed red first, and the
docstrings are trimmed to what the tests pin (next commit), every unpinned form named as a limit.

- **Over-reporting**: `grep\b` let `grep-helper`, `grep''` and `grep""` through as a grep word. The claim excludes
  another name and a quoted spelling of the name. A grep word now needs whitespace after it (`grep(?=\s)`). Fixture
  lines 234–236, each not found. Mutant "grep ends at any word boundary".
- **`env -S "python3"`**: the shebang's words keep their quotes, so the interpreter read as `"python3"` and the file
  as shell. The word's quotes are now stripped. Synthetic `scripts/envsq`, `#!/usr/bin/env -S "python3" -u`: Python,
  line 3 only. Mutant "env -S keeps a quoted word".

Red first: 9/2 against the previous lint (the fixture and the scan control), 11/0 after. Fixture 236 lines, 168 found.
90 mutants.

### The docstrings trimmed to what is pinned (lead's ruling)

The header's claim, the lint's REDIR comment and the `commands()` / `env_command()` docstrings now name only what a
case pins; every other form the code reads is named under LIMITS (a limit named is not a promise broken). Named as
limits, from round 4's list: repeated prefixes and repeated or clustered options after head; head-side N>>, N>&M, '…',
concatenated or $var targets; a newline inside "…" or $'…'; a quoted nested "${ … ${ … } … }"; a $( … ) inside
${ … }; a backtick ending a word; a top-level || carry; `function name {`; heredocs <<-, <<"EOF", <<\EOF, two bodies
on one line, one inside a code context; a direct interpreter and env's other options (-i, --ignore-environment,
-uNAME, C or S after another option in a cluster); an unreadable file's report, a backslash in a file name, the open
quote's line, an open ", $' or ` at the end, the test-file floor, the default floors, the scan's count line.

None of these is a shape the lint misses today by the reviewer's own reading: the code handles each, and only the
pin is missing. So none is a gap in what the lint must catch, and no row is filed for them. Two mutants moved by the
defect fixes were repointed ("|& is not a pipe into head", "env options are not skipped"). An apply-only pass shows
all 90 apply.

### The whole harness at 46081380: two still green, the dead quote guard

The whole harness at 46081380 gave 88 red, 2 still green, 0 not applied. Both green mutants weakened the old quote
guard on the grep word (`(?!(?<=['"])grep['"])`). Once a grep word needs whitespace after it, `'grep'` and `"grep"`
can never match, so the guard is dead code: removed, along with its two mutants. The mutant "grep ends at any word
boundary" now sees both quoted fixture lines too (red). 88 mutants, all apply.
