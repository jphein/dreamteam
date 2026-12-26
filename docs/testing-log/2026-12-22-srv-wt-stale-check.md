# 2026-12-22 — CHECK srv-wt-stale (Flow row f68b1730, Sen 13:3x)

**Suite:** `tests/test-srv-wt-stale.sh` (new) for `scripts/srv-wt-stale-check.sh` and `scripts/lib/srv_wt_stale.py`;
mutants in `tests/perturb-srv-wt-stale.sh` (by hand).

**Why:** a lane host's root reached 96 % with 76 GB of gate clones and bundle extracts under `~/srv/wt`. prune-nights
may not touch most of them (no remote, no `.git`), and they belong to the lanes that made them. The CHECK lists the
big, quiet ones per owner each week as review candidates (the owner checks for uncommitted, unpushed or untracked work
before removing any); it never deletes.

**What it pins** (a fixture base, a made-up `/proc`, a fixture lane list and owner map, a private checks dir):
- listed: a dir over the floor, quiet for the period, no process in it, no lane cwd in or around it, with its owner
  from the origin repo first (even when a name prefix names another lane), then the longest owner-map key at a word
  boundary (`site-…` yes, `sitex-…` no), else `unresolved`; the count per owner is in the line;
- not listed: under the floor, a recent change of the dir or of a direct entry, a process cwd in it, an open file in
  it, a lane cwd inside it, a lane cwd that holds the whole base, a dot dir, a symlink;
- the lane cwd is the record's FIFTH column, never the whole line (the bug of the 12-22 dry-run script);
- unknown is never ok: no lane list and no process table are fails, a bad setting is a fail, and a measurer that prints
  nothing is a fail; no owner map still lists (everything unresolved, said in the line); no base is ok with an empty list;
- nothing under the base changes across every run (a listing of names, types, sizes, times and link targets);
- the line has three segments and the host's name (none on familiar); the JSON sidecar carries this run's list as
  items, and none on a fail (not last week's);
- the units verify and the timer is weekly; `docs/CHECKS.md` has the row.

**Red first:** without the scripts the suite is red (no script). Mutants: 22, every one red, 0 not applied. One
mutant was retired as equivalent: dropping the symlink rule alone stays green because `du -skx <link>` measures the link
(0 KiB) and the size floor keeps it out; the note is in the perturb file.

**On the lane host (12-22 15:5x):** suite 43/0 and the 22 mutants red through the queue. Live and read-only against
the real tree (831 entries, list to a scratch path, no check line): `warn`, 5 dirs, 5.6 G, in 5 s. Owners from the
real map: a site clone by its origin's owner-map row, a prefix match, and two "unresolved" (one dir with no origin, one
worktree whose `.git` pointer leads into a tree that does not sync `.git`).

**A fail says why (12-23, Flow 57001bd7).** On 12-22 19:59 a live run published `fail · the lane registry could not
be read` and nothing more: the reader's stderr went to /dev/null and its exit status was dropped, so on 12-23 the
cause could not be traced (perms, ACLs, `getent`, `getpwall`, a bare environment and `lane-registry.sh list`'s own
exit all read clean, and a new run gave `warn`). The fact now ends with the reader's exit status and the first line
of its stderr (`lane-registry.sh list exit 3: …`), a timeout, or the seam file's error. New cases: a failing reader
with two stderr lines (only the first shows), a silent one (`no message`), a seam file that is not there, and a
working reader as the control, on a copy of the tree with a stub `lane-registry.sh`. Suite 48/0 (45/3 against the
previous head); perturb 26 red, 0 still green, 0 not applied (four new: no reason, stderr dropped, every stderr line,
a failing reader's output used).

**Cross-model round 1 (12-23, CHANGES), fixed red-first.** (1) The stderr line was bounded, not safe: a secret, an
ESC sequence or the line's ` · ` delimiter in it reached the published fact. The fact now names only the reader, its
integer exit status and where its stderr went (`lane-registry.sh list exit 3 (its stderr is in …srv-wt-stale.err)`,
or `…, no stderr`); the stderr's first 4 KiB go to `DREAMTEAM_SRVWT_ERR` (0600, a temp file renamed over); a seam
file's error names the seam, not its path. (2) `isdir()` gave `ok` on a base that could not be stat'ed: only ENOENT is
ok now; EACCES and a base that is a file are fails. (3) du's exit status was ignored and an unknown size read as
"small": a non-zero exit, no total, a timeout or no du, and a candidate whose times or entries cannot be read now make
the run `fail · incomplete: N dir(s) … could not be measured`. (4) "regenerable: each owner removes theirs" became
"review candidates: the owner checks each for uncommitted, unpushed or untracked work before removing it", in the
header too. New cases: a stderr with a secret, ESC, ` · ` and a second line (none in the fact, all in the err file,
mode 600, still three segments); a 9000-byte stderr (4096 kept); a silent reader; a reader that hangs past
`DREAMTEAM_SRVWT_LIST_SECS=1`, and 0 refused; a fail then a success on one key in one process (the reason is
cleared); a base under a 000 dir and a base that is a file; a stub du with a partial total and exit 1, with no total,
and a working one as the control; a candidate dir at mode 000 and the same dir readable as the control. Suite 69/0
(49/20 against 14ac1152); perturb 40 red, 0 still green, 0 not applied (16 new mutants, one per change; two old ones
retired with the stderr line they mutated). No mutant for newest()'s listdir: a dir whose entries cannot be listed
also makes du exit non-zero, so the run fails either way (noted in the perturb file). Live and read-only on the lane
host (12-23 09:2x): `warn`, 5 dirs, 5.6 G; du exits 0 on every real candidate, so the new rule raises no false fail.

**Cross-model round 2 (12-23, CHANGES), fixed red-first.** (1) A candidate was classified with `isdir()`, which reads
a refused stat as "not a dir": a base that lists but whose children cannot be stat'ed gave `ok` (shown on the r1
head). Candidates are classified by `lstat()` now; only ENOENT skips. (2) `newest()` still skipped a refused stat of an
entry or of the git state: only absence skips now (an entry gone since the listing; no `.git`, or `.git` a file, a
worktree pointer). The fail fact splits the count (`N by stat …; M by du …`), so a refused stat is told apart from du
failing on the same dir. (3) A timeout dropped the reader's stderr: it is kept and pointed at on a timeout too. (4)
`subprocess.run` buffered all of stderr before the cap: the reader now runs under `run_reader`, which drains stderr
as it comes and holds only its first 4 KiB, runs the reader in its own session and kills the group on a timeout; a
reader that exits 0 while a child still holds its output is a timeout, not a list. `keep_stderr`'s own slice went (the
drain already caps; a redundant cap would leave its mutant green). New cases: a base at 0644 (lists, children not
stat'able) and its control; a dir whose entries cannot be stat'ed; a dir whose `.git/HEAD` cannot be stat'ed and its
control; a `.git` file (warn, not unknown); a reader that writes stderr and hangs; a reader whose background child
holds the pipe; 64 MiB of stderr (max RSS of the measurer under 48 MiB, 4 KiB kept); an EIO on one entry, in process
(a dir without search permission fails the git state too, so only a per-inode error tells the entry rule apart: the
first perturb run left that mutant green). Suite 82/0 (72/10 against the r1 head ed06c12d); perturb 47 red, 0 still
green, 0 not applied (one per r2 change; no mutant for the group kill, which bounds the run's time and the suite does
not clock it; noted in the perturb file).

**Cross-model round 3 (12-23, CHANGES, one finding), fixed red-first.** A pipe read that raised inside a drain thread
ended the thread quietly; the reader could still exit 0 and a partial lane list pass as the whole one. Each drain now
catches its error, the group is cleaned up, and `read_list` fails with the error's class name only (`lane-registry.sh
list: its output could not be read (OSError)`). New case, in process: a stdout whose first read is real and every later
read raises EIO, behind a reader that prints one valid lane line and exits 0. Suite 83/0 (82/1 against the r2 head
7b883e87); perturb 49 red, 0 still green, 0 not applied (two new; three r2 mutants repointed after the drains moved
into try blocks, each re-run red).

**Cross-model round 4 (12-23, CHANGES, two findings), fixed red-first.** (1) A lane cwd of `/` protected nothing
(`under()` looked for a `//` prefix), and a lane cwd spelled through a symlink or with `..` did not match the
canonical candidate path: lane cwds are made canonical with `realpath` like the base, and `/` holds every path. (2) A
dir name with a tab or a newline added fields or rows to the list (and items to the sidecar), and a name that is not
UTF-8 stopped the write (`UnicodeEncodeError`, so the line said only "the measurer failed"): the name is one field,
escaped reversibly (a backslash doubled, a control character and a non-UTF-8 byte as `\xNN`). New cases: a lane cwd
of `/`; a lane cwd through a symlink alias of the base, with its control (the other four still listed); a `..`
spelling; a base holding a tab name, a newline name, a backslash name and a `\xff` name (four rows of four fields,
each escape, four sidecar items). Suite 95/0 (84/11 against the r3 head 024fcaea; there the odd names made the
measurer fail); perturb 55 red, 0 still green, 0 not applied (six new; the lane-line mutant repointed at the realpath
line and re-run red).

**Cross-model round 5 (12-23, CHANGES, three findings), fixed red-first.** (1) A lane cwd holding a tab or a newline
split its record, so the dir it named was not protected: `lane-registry.sh list` prints exactly six tab-separated
fields, and a record with any other count now fails the run (an empty line is no record). The fixture's old
"short record protects nothing, breaks nothing" line became a fail case. (2) Only the name was escaped: a non-UTF-8
owner value stopped the write. The owner goes through the same escape. (3) A reader's stdout was unbounded: past
16 MiB the reader's group is killed and the run fails (`… its output could not be read (over 16 MiB of output)`). New
cases: a cwd with a tab, one with a newline, a short record, an empty line (control), a `\xff` owner (list and line),
17 MiB of stdout. Suite 103/0 (96/7 against the r4 head 19595401); perturb 60 red, 0 still green, 0 not applied (five
new; the over-16-MiB kill has no mutant, as the group kill before it; the lane-line and drain-error mutants repointed
after their lines changed and re-run red).

**Cross-model round 6 (12-23, CHANGES, one finding, in round 5's own code), fixed red-first.** A cwd holding tabs AND
a newline splits one registry line into two records of six fields each, so the count alone passes them and the real
dir is not protected. Two sides now hold the form: the reader requires each record to be in the registry's own form
(a lane name, parked `yes` or `no`, an absolute cwd of the registry's `RX_CWD` characters, matched whole), and the
registry refuses any record whose cwd has another character (its `RX_CWD` already did; `tests/test-lane-registry.sh`
section 3 now pins a tab, and tabs with a newline, in a cwd: refused by get, list and the relaunch). New cases here:
the reviewer's split record, a name that is not a lane name, parked `maybe`, a relative cwd, a cwd with `\x01`, and the
control (a parked lane whose cwd holds a space, `+` and `@` is in the form). Suite 109/0 (102/7 against d1b48803: five
behaviour reds and two for the fail line's new wording); lane-registry 198/0. Perturb: five new mutants here, one in
`tests/perturb-lane-registry.sh` (a tab as a cwd character), all red; "a long record passes" repointed at the new line.
Whole harness: 65 red, 0 still green, 0 not applied.

**Cross-model round 7 (12-23, one round over the cap by the lead's ruling, CHANGES, two findings).** The PR it was
asked on (#602) was closed and this branch reopened as a fresh PR, per the rule. (1) `str.splitlines()` broke a record
at `\x1c`-`\x1e`, `\x85`, `\u2028` and `\r` (and the seam file was read with universal newlines), so a control at the
front of a name was cut off before the form check: both branches of `read_list` now split on LF only (`lf_lines`) and
the seam file is opened with `newline=""`. New cases: a record led by `\x1c` (seam file and a stub reader) and a cwd
holding a CR, each a fail; 3 red against the round-6 head 4d8054b2 (112/3), 115/0 here. (2) "realpath keeps exactly
two leading slashes, so a lane cwd spelled `//…` never matches": not reproduced. Python 3.12.3's realpath folds a
leading `//` (checked: `//tmp/x` gives `/tmp/x`), so no code changed; two cases pin it (a `//` lane cwd keeps its dir,
a `//` base still sees the lane inside it), green on 4d8054b2 too. Mutants: three new, all red (the seam file split by
splitlines, the reader split by splitlines, the seam file translates newlines). Whole harness: 68 red, 0 still green,
0 not applied.

**Cross-model round 1 of #631 (12-23, CHANGES, six points), all closed red-first.**
- (1) A process of this user whose cwd or fd table could not be read counted as "not using the dir"; `users()` now
  returns `(pid, unknown)`. Only a process gone since the listing, or one of another user (by the uid of its `/proc`
  entry), is skipped; anything else unknown fails the run ("… by the process table").
- (2) Recency reads the direct entries only: kept as the stated limit (below) and pinned by a case, W8.
- (3) The observations could go stale while `du` ran: `free()` runs again after the size pass, and the lane registry
  is read again before the list is written. New cases cover a touch, a process entering, a lane registering, and the
  registry going bad during du; each is held or fails.
- (4) An owner map that could not be read gave ok or warn; it is now a fail.
- (5) Seam files were read with no cap or deadline: they are opened `O_NONBLOCK`, must be regular files (a FIFO
  fails at once), and are capped at 16 MiB.
- (6) Raw paths in facts: every path in a fact (base, list file, stderr file) is escaped like a name, and `field()`
  also escapes `·` and non-ASCII control, format and separator characters as `\uNNNN`.

Red first against 4eb2ca58: 19 of the new cases fail. Suite 141/0.

**Mutants:** fourteen new, one per point. Twelve older ones were repointed to the rewritten `main()`. The lane-cwd
rule moved into one helper, `protected()`, used before and after `du`, so its two mutants cover both uses. The whole
harness gave 70 red, 1 still green and 11 not applied. Those 12, with the other lane-cwd mutant, were repointed and
rerun: 13 red. That makes 82 of 82 red, though the whole harness has not been run again in one pass.

**Not covered:** a change deeper than the direct entries of a dir is not seen as recent (no full walk for times; the
size pass already walks every tree with `du`); a process of another user is not seen (its `/proc` entries cannot be
read); a lane registered only on another host is not seen as a lane here (registries are per host).

**Cross-model round 2 of #631 (12-23, CHANGES, seven points), closed red-first or narrowed.**
- (1) Not every case was pinned: each point below has its own case and control, and a mutant.
- (2) A candidate could turn busy after its last check, during another candidate's `du`. Now, after every size is
  read, a final pass reads the lane registry again and, for each listed dir, its type and identity, its times and
  its users. Cases: a later dir's du touches an earlier one (W13), and a dir is replaced by another dir or by a
  symlink after its du (W14). What changes after that pass is the stated residual race: the list is a sample.
- (3) Process detection: `users()` now reads the whole table every time, so an unknown process after a holder still
  counts. A process whose leader exited is read through `<proc>/<pid>/task/*` (ENOENT on the leader is no proof it
  ended). Other users, other mount namespaces, bind-mount aliases and mmap-only files are stated as not seen.
- (4) Lane cwds are resolved with `realpath(strict=True)`. One that cannot be resolved is a fail; one that no longer
  exists protects nothing. Bind-mount aliases are stated as not seen.
- (5) The mtime sample is stated as a sample, not proof, and type and identity are read again before publication.
- (6) An unknown was discarded when "busy" was also found: `free()` now says unknown first. An unreadable
  `.git/config` was "no origin": only absence is (`lstat` ENOENT/ENOTDIR), and anything else counts by stat. An
  owner-map record that is not a key, a lane and an optional note is a fail (blank lines are skipped).
- (7) The published line's per-owner sums are stated as a summary of the TSV list, which is the record.

Red first against 6d46cf07 (the round-1 measurer, the new suite): 14 failed, 145 passed, every control green. Two
older expectations changed on purpose: the uninspectable-process cases now count 7 dirs, not 5, because the two dirs
another process holds count too (point 6). Suite 159/0, then 160/0 with the thread-list case added below.

**Mutants:** fourteen new, one per rule. Eleven older ones were repointed (the `users()` rewrite, the strict lane cwd,
the `st0` stat and the owner variable). Three that a block edit had dropped were restored, and checked against the
git copy by label. A first run of the 28 new, repointed or restored ones gave 25 red and 3 still green, each read:
- "no second look after du" (round 1): the final pass now re-reads every listed dir after all sizes, so round 1's
  re-read after each dir's own du was redundant. It was removed and that mutant retired; "no final busy re-read"
  covers both uses.
- "an exited leader is unknown" was mislabelled. It turns an unreadable thread list into "skipped", which no case
  pinned. Added: `task` as a file (ENOTDIR) is a fail. Relabelled "an unreadable task list is skipped".
- "no type re-read": a dir replaced by anything gets a new inode, which the identity check already drops. The type
  check guards only inode reuse, which no hermetic case can force; it stays as stated defense, with no mutant.
Suite 160/0. The whole harness then ran in one pass at this head: 94 red, 0 still green, 0 not applied.

### Round 3 of this PR (xreview CHANGES, six points)

- (1) The two stated points (5, 7) are pinned: the suite reads the CHECKS.md row for "listed per owner as a sample,
  never a lock" and the measurer for "per-owner sums are a summary of it", each with a mutant.
- (2) A live leader hid its threads: `views()` read only `<pid>` while the leader's cwd was readable. A thread that
  unshared its fs or fd table can work where its leader is not. Now the leader and every `task/<tid>` are read.
  Cases: a live leader's thread with its cwd in a dir, and with a file of it open; control: the thread outside.
- (3) Short circuits hid unknowns: a recent dir returned before `users()`, a run with no candidate never read the
  table, a cwd match skipped the fd list, and a holding thread skipped the rest. `users()` now reads every view, cwd
  and fd even after a hit, and the whole table is read once more at the end of every run (`users(proc, None)`): an
  uninspectable process of this user is a fail whatever the candidates. Cases: a recent dir with an unreadable
  process; an empty base with one; a cwd in the dir with an unreadable fd list; a holding thread with an unreadable
  one. Controls: the same with every process readable.
- (4) A `.git/config` that is not a regular file (a symlink, a dir) was "no origin"; it now raises and counts by stat.
  Cases: the symlink and the dir; control: the regular file names its owner.
- (5) The owner was read only before the final pass: a config made unreadable by a later dir's du was missed. The
  final pass reads it again. Case and control with a du that chmods the first dir's config.
- (6) A base renamed during the run with a symlink left in its place kept every candidate's identity while processes
  and lanes named the new spelling. The final pass reads the base again (its realpath and identity); a change is a
  fail. Case: du renames the base and links it; control: left in place. A per-candidate realpath check was written,
  then removed: candidates are direct children of the base, so the base check covers it and no case could tell them
  apart.

Red first against 7369434f (the round-2 measurer, the new suite): 10 failed, 169 passed, every control green.
Suite 179/0. **Mutants:** seven repointed (the `views()` and `users()` rewrites, the final pass's owner re-read) and
twelve new, one per rule: 106 in all, every one applies once (checked by a run with the suite stubbed out).
- The "units verify" case counted every line `systemd-analyze` printed, so a host with an unrelated warning (one host:
  spice-vdagent's `StandardError` in `[Install]`) failed it, and the harness baseline with it. It now counts only lines
  naming `dreamteam-srv-wt-stale`. Positive control, by hand: a relative `ExecStart` in a unit of that name still prints
  three lines through the filter.

## The round-3 harness: three mutants still green, closed

The whole harness at f0d37c22: 103 red, 3 still green, 0 not applied. Each green one was a gap in the tests or the
harness, not in the code:
- **"an owner is written raw"** was equivalent: it dropped `field()` from the first pass's owner, which the final pass
  (round 3) replaces with its own re-read. Repointed to the final pass's `field(owner)`.
- **"a holder skips the other threads"** (an fd hit ends the process): the run still failed, through the end-of-run
  table pass, as a process count. The new case holds the dir through an fd in one thread with another thread that
  cannot be read, and asserts the per-dir "1 by the process table"; control: both threads readable, ok.
- **"an unreadable table at the end is ok"**: the run still failed, as "-1 process(es)". A table unreadable from the
  start is caught at the start, so the new case has du remove its own dir and put a file where the table was, leaving
  the end-of-run pass as the only reader; it asserts "could not read the process table".

Suite 182/0. The three mutants: red (run alone, `ONLY`). 106 mutants in all.

## Cross-model round 4 (CHANGES, four points)

- (1) **The base's own identity had no case of its own** (the round-3 case also changes its realpath). New case: du
  moves the base aside, makes a new dir of the same spelling and moves the candidate back in (its identity kept); a
  fail. Control: the new base left alone lists its dir.
- (2) **realpath folds a spelling the kernel refuses** (`file/../wt`, a dir it cannot search then `..`). The base as
  given is now stat'ed too: a refusal is a fail, and it must name the same dir as its realpath. The final pass stats it
  again. Cases: a base spelled through a file (a fail; control: through a dir, read); a component of that spelling
  turned into a file during the run (a fail). The raw/resolved identity mismatch has no case and no mutant: once the
  raw spelling walks, no input reaches it (kept as defense).
- (3) **A file held open through a hard link outside the dir is not seen**: stated as a limit (module docstring and
  the CHECKS row) and pinned by a case (the dir is listed). Matching every open file by inode is not done.
- (4) **The unreadable-config rule holds only for a dir that would otherwise be listed**: a recent, small or
  lane-protected dir is dropped before its owner is read. Stated in the docstring, pinned by a case (a recent dir with
  a non-regular config: ok).

Red first against 2a114e3b: 187/2 (the two raw-base cases; the identity case and the two limits pass there, as they
pin what was already so). Suite 189/0. **Mutants:** three new (the base identity compare, the raw stat at the start,
the raw stat in the final pass), each red, run alone. 109 in all.

## Cross-model round 5 (CHANGES, four points)

- (2, reopened) **An absent base still skipped the raw spelling**: `file/../absent` read as "no base", ok. The raw
  spelling is now stat'ed first; only absence of both is ok. Cases: `file/../absent` (a fail), `dir/../absent` (ok, no
  base: control), `absent/../present` (a fail: the raw names no dir the kernel reaches).
- (3, 4) **Uses that the cwd/fd-path test does not see.** A process's root is now read too (each view): a process
  chrooted into the dir holds it; a root that cannot be read is unknown. Cases: chrooted (kept out), rooted at /
  (listed: control), root unreadable (by the process table). Pathless kernel references (a bound UNIX socket,
  inotify, io_uring fixed files, an fd in flight over SCM_RIGHTS) are a stated limit in the docstring and the CHECKS
  row, pinned by a case (a `socket:` and an `anon_inode:` fd: listed), and the warn line now says what it checked: "no
  process cwd, root or open path".
- (5) **With no row, the final pass did not run.** It now runs whatever the rows: the lane list and the base (resolved
  and raw) are read again. Cases: a lane list gone bad while a dir under the floor was measured (a fail); a base
  spelling that stopped walking then (a fail); the same with nothing changed (ok: control).

Red first against b7af60af: 192/7 (the six cases and the warn wording). Suite 199/0. **Mutants:** six new, each red
(run alone); the final pass lost one indent, so five were repointed (red), and "a stat error on the base is ok" was
retired as equivalent (the raw stat comes first with the same message). 114 in all, every one applies once.

## Cross-model round 6 (CHANGES, one point)

- **A base made searchable but unreadable while sizes were read passed the final pass** (it checks identity and
  walking, not reading), with no row listed: ok. The final pass now lists the base again; a refusal is a fail ("could
  not read <base>"), rows or none. Case (where the mode bites; skipped as root): du sets the base to 0111 while a dir
  under the floor is measured; control: the base left readable, ok.

Red first against 57fa46a9: 200/1. Suite 201/0. **Mutant:** "an unreadable base at the end is fine": red. 115 in all.

## Cross-model round 7 (over the cap, run with the reason on the Flow row; CHANGES, one point, pre-existing)

- **A lane cwd was resolved by realpath alone**, which folds `<dir it cannot search>/..` and `file/..` by text: a
  record spelled `locked/../elsewhere` protected `elsewhere` although the kernel refuses that path. A lane cwd is now
  walked like the base: the recorded spelling is stat'ed first (absent: protects nothing; any other refusal: fail), and
  when both the spelling and its resolved path exist they must be one dir (device and inode), else a fail. Cases: a
  cwd through a mode-000 dir and `..` (skipped where the mode does not bite, as root), a fail; the same through a
  searchable dir, a warn (control); `file/..` over a dir that exists, a fail; `file/..` over nothing, protects nothing
  (control).

Red first against e801c9c8: 203/2 (the two new fail cases). Suite 205/0. **Mutants:** "a lane cwd's spelling is not
walked", "a lane cwd refused counts as absent", "a lane cwd's identity is not compared"; four lane-cwd mutants repointed
to the new lines ("the whole lane line is the cwd", "lane cwds not canonical", "an unresolvable lane cwd skipped", "a
gone lane cwd a fail"). No mutant for realpath's own refusal after the spelling's stat: only a race between the two
reaches it (kept as defense, like the base's).

## Fresh PR #640, cross-model round 1 (CHANGES, five points; the sixth found no unescaped path)

#631 was closed after eight rounds (two past the cap) and its last head opened as #640, whose body lists every finding
with its red case (today's suite against #631's first head 4eb2ca58: 143 passed, 62 failed). Round 1 there:
- (1) **A metadata-only change** (a chmod: the ctime moves, the mtime does not) left a dir "quiet" while rule 3 said
  nothing changed. The rule is narrowed and stated: recency is by mtime; ctime is not read (no fixture or restore can
  set it back, so every dir would read as recent after any copy). Pinned by a case (an aged dir with its blob chmodded
  is listed) and by the docstring and CHECKS row wording, each with a mutant.
- (2) **Each git-state path alone was not pinned**: four dirs, each with only one of `.git/HEAD`, `.git/index`,
  `.git/logs/HEAD`, `.git/refs/heads` touched (its parent left old), are kept out; a fifth with all old is listed.
- (3) **A thread's root was not pinned**: a thread whose root is the dir, its leader and cwd at `/`, holds it;
  control: the same thread rooted at `/`.
- (4) **Owner precedence was not pinned**: origin `team/repo` with map keys `repo` and `team/repo` names `team/repo`'s
  lane; a name `site-assistant-build` with keys `site` (first) and `site-assistant` names the longer one's.
- (5) **`du -x` was not pinned**: a stub du records its first argument; it must be `-skx`.

Red first against 248b67b9: 218/2 (the two wording checks; the other cases pin what the code already did, and their
mutants show they see it). Suite 220/0. **Mutants:** ten new (four git-state paths, the qualified owner lookup, the
first prefix instead of the longest, a thread's root, `-sk` for `-skx`, the two wording pins), all red, run alone.
128 in all.

## Fresh PR #640, cross-model round 2 (CHANGES, two points; round 1's five confirmed closed)

- (1) **"Never writes under the base" was not enforced**: a list file or stderr file set under the base (directly or
  through an alias) was written there. Before any reader runs, each one's dir is resolved and a file under the base is
  a fail ("the list file … is under …: the check never writes there"). Cases: the list file under the base, the
  stderr file under it, the list file under a symlink alias of it, each a fail, and the tree snapshot unchanged across
  the three; control: a list file beside the base whose name shares its prefix.
- (2) **stdout could decode the escapes again**: `check_line` printed with `echo`, which under bash's `xpg_echo`
  turns a fact's literal `\x1b` or `\x0a` back into raw bytes (the `.line` file and the sidecar were already written
  with printf). Both prints (published and refused) are `printf '%s\n'` now. Cases: here, under `BASHOPTS=xpg_echo`, a
  base holding ESC still shows `\x1b` on stdout and no raw ESC; in `tests/test-check-line.sh`, under `shopt -s
  xpg_echo`, stdout equals the published line and keeps `\x1b` and `\x0a`, and a refused name's stdout keeps them too.

Red first against 5c96c055: srv-wt-stale 221/6 (the old code wrote under the base: the snapshot moved), check-line
50/2. Suites 227/0 and 52/0. **Mutants:** four here (the check removed, the stderr file not checked, the alias not
resolved, the line echoed), and two in `tests/perturb-check-json.sh` against test-check-line (each print echoed).
132 here in all.
`tests/perturb-check-json.sh`'s "the switch changes stdout" targeted the old `echo "$line"` and no longer applied:
repointed at the printf line (found by applying every mutant of that harness with its suites stubbed out).

## Fresh PR #640, cross-model round 3 (CHANGES, two points; round 2's regressions confirmed pinned)

- (1) **The publisher still wrote under the base**: a checks dir (`DREAMTEAM_CHECKS_DIR`) under the base, or under an
  alias of it, got the `.line` and `.json`. The measurer now checks the checks dir (the publisher's own default) with
  the list and stderr files; one under the base makes the run unpublishable: exit 3, and the wrapper prints the reason
  on stderr and publishes nothing (exit 1, "line not published"). Cases: the checks dir under the base and under an
  alias of it, rc 1 with the reason, the snapshot unchanged, no checks dir made.
- (2) **An absent base bypassed the guard**: the empty list was written first and created the base. The guard is now
  the first thing after the settings, before the base is stat'ed. Case: an absent base with the list file under it is
  a fail and the base stays absent; control: the same base with the list elsewhere is ok ("no … on this host").

Red first against 0fdd93eb: 227/8 (the seven cases, and the control: there the case before it had created the base).
Suite 235/0. **Mutants:** four new (the checks dir not checked, the flag not set, the wrapper publishing anyway, the
guard skipping an absent base); round 2's three repointed at the one moved guard. 136 in all.

## Fresh PR #640, cross-model round 4 (CHANGES, two points: the checks-dir guard could still be skipped)

- (1) **Another destination failing first skipped it**: with the list or stderr file also under the base, the
  measurer returned before reaching the checks dir, the flag stayed unset, and the wrapper published there.
- (2) **A bad setting skipped it**: the setting's fail returned before any guard, and was published under the base.

Both were the measurer-side flag's ordering, so the flag is retired: the wrapper now resolves the base and the checks
dir itself (`realpath -m`, the same defaults) BEFORE the measurer runs, and a checks dir at, under, or (with a base of
`/`) anywhere below the base stops the run: nothing runs, nothing is published, exit 1 with the reason on stderr. The
measurer keeps its own list/stderr guard, first. Cases: the checks dir with the list file, with the stderr file and
with a bad setting under the base (each rc 1, snapshot unchanged, no checks dir made); a base of `/`; a checks dir
that is the base; control: a bad setting with the checks dir elsewhere is published as a fail.

Red first against 411335ea: 237/7. Suite 246/0. **Mutants:** five on the wrapper's guard (not checked, no exit, `/`
not holding, equal not caught, not resolved); round 3's three measurer-side ones retired with the flag; round 2's
stderr one repointed. 138 in all.

## Fresh PR #640, cross-model round 5 (CHANGES, one point)

- **A base named with a trailing newline slipped the wrapper's guard**: `$( )` strips every trailing newline, so the
  wrapper compared `…/wt` while the measurer and `check_line` used `…/wt<LF>`, and a checks dir under the real base was
  published there. `canon` now keeps every byte (realpath's output carries a sentinel; exactly its own newline is
  removed). Case: a base `wtnl<LF>` with the checks dir under it (rc 1, nothing made); control: the same base with the
  checks dir elsewhere is published and reads as empty.
- Found while re-reading the wrapper for this round: the guard ran only before the measurer, so a link put in place of
  a missing part of the checks dir during the run went unseen. The guard is now a function, run again just before
  `check_line`. Case: du makes `cklink -> <base>` while the checks dir is `cklink/checks` (rc 1, nothing made under the
  base); control: no link made, published. What changes after that second check is the residual race.

Red first against 72c26e72: 249/4. Suite 253/0. **Mutants:** two new (the sentinel dropped, the second guard
dropped); two wrapper ones repointed at the function. 140 in all.
- The same race on the measurer's own writers: the list and stderr destinations were checked once, at the start. Each
  writer now checks its dir against the base again right before writing (`under_base`, the same resolution as the
  first guard): the list refuses ("the list could not be written (its dir is now under the base)"), the stderr file
  is not kept (the fact then names no file). Cases: du links the list file's missing dir into the base (fail, snapshot
  unchanged; control: no link, the list written); a reader that fails after du linked the stderr file's dir into the
  base (no pointer, snapshot unchanged; control: no link, the stderr kept). Red first against 8512429b: 257/4. Suite
  261/0. Two more mutants (each writer's re-check dropped); four repointed at `under_base`. 142 in all.

## Fresh PR #640, cross-model round 6 (CHANGES, one point; round 5's confirmed closed) — the last round #640 may have

- **A base moved during the run slipped the writers' re-check**: each writer resolved its own dir again but compared it
  with the base as first resolved. A reader that renames the base to `wt.moved`, links `wt` to it and fails leaves a
  stderr destination `wt.moved/err` outside `…/wt` by text, and the err file was written into the base's own dir (this
  is a move before the check, not the stated check-to-write race). Each writer now also resolves the base as given
  again (a base that no longer resolves where it did refuses the write: "the base moved during the run") and walks
  its dir and that dir's ancestors comparing each one's identity with the base dir's (device, inode), recorded once
  the base is stat'ed, so the base's own dir is never written in wherever it has gone; an ancestor that cannot be
  stat'ed for a reason other than absence is unknown and refused. Cases: the move and link with a failing reader (a
  fail, no stderr pointer, nothing written into the moved dir); the rename with no link left (caught by identity
  alone); control: a dir of that name that never was the base keeps the stderr; a list dir whose ancestor cannot be
  searched is refused ("its dir could not be checked against the base").

Red first against a41af79c: 263/4 (the four move cases; the control passes). Suite 268/0. **Mutants:** four new (the
base not resolved again, the identity walk dropped, the identity never recorded, an unreadable ancestor skipped); the
list writer's repointed at the new text. The whole harness at a41af79c showed "no base leaves the old list" NOT APPLIED: round 5 put the absent base's empty-list write in a try, so its text moved; repointed at the write alone. 146 in all. Under the round cap (six), a last round that is not MERGE closes
the PR: this fix is carried by the fresh PR that replaces #640, its findings each listed with its red test.

## Fresh PR #641 (replaces #640), cross-model round 1 (CHANGES, one point; round 6's writer fix confirmed closed)

- **The publisher had the same hole as the writers**: the wrapper's second guard compared spellings only, so a base
  renamed while the measurer ran (no link left) with the checks dir in the moved dir was published there, inside the
  base's own dir. The guard now takes the base dir's identity (device:inode) on its first call, when the base exists,
  and walks the checks dir and each of its ancestors against it on every call; a part that cannot be stat'ed is passed
  over (nothing can be published through it). Case: the rename with the checks dir in `<base>.moved` (rc 1, the
  moved dir unchanged); control: an unrelated dir of that name is published. Holding the first resolution as well was
  tried and dropped: a checks dir under it at the start is the first guard's refusal already.
- The identity walk also refuses every checks dir under an existing base, so the textual checks are pinned by their
  own reason: the alias, `/` and equal-to-the-base cases now assert "is under …", and a checks dir under an absent
  base (no identity to compare) is refused by its spelling alone, the base not made.

Red first against ef3bf5d0: 269/2; the whole new suite against a41af79c: 264/7 (every case of round 6 and this one).
Suite 277/0, check-line 52/0. **Mutants:** four new on the publisher (no identity held, the identity taken again at
the second call, no walk up, no comparison). 150 in all.

## Fresh PR #641, cross-model round 2 (CHANGES, one point, pre-existing; round 1's confirmed closed)

- **A destination spelled through a link and `..` was written under the base, with no race**: `under_base()` ran
  `abspath()` before `realpath()`, and `abspath()` folds `..` by text, so `<link into the base>/../list.tsv` read as
  outside the base while the kernel, following the link first, wrote in it (the stderr file likewise). The dir is now
  resolved by `realpath()` alone, which follows each link before applying `..`, as the kernel does. The wrapper's
  `realpath -m` already resolves physically; its checks dir gets the same case as a pin. Cases: the list file, the
  stderr file and the checks dir each spelled `<link into the base>/../x` (refused, nothing made in the base);
  control: the same spelling through a link to a dir outside the base is written there.

Red first against ef410bde: 280/3 (the two writers and the base snapshot; the checks-dir case passes there). Suite
283/0. **Mutants:** two new ("a destination's .. is folded by text first": abspath put back; "the checks dir's .. is
folded by text first": `realpath -m -L`); "an alias of the base is not resolved" repointed. 152 in all.

## Fresh PR #641, cross-model round 3 (CHANGES, one point; round 2's confirmed closed)

- **A destination was created by its spelling**: a destination spelled `<base>/new/../../out/list.tsv` resolves
  outside the base and passed the check, but `os.makedirs()` of that spelling made `<base>/new` on the way (the stderr
  file likewise, and the publisher's `mkdir -p` of a checks dir so spelled). Each writer now resolves its dir once
  (`physical()`: the dir by `realpath()`, the name kept), checks that, and creates and writes through it; the wrapper
  publishes through the checks dir as its guard resolved it and hands check-line the list where it was written.
  Cases: the list file, the checks dir and the stderr file each so spelled are written where they resolve and make
  nothing in the base (one check per writer); a warn run whose list is so spelled under the real base carries its five
  items in the sidecar.
- An apply-only pass of the harness (each mutant applied with the suite stubbed out) found five mutants NOT APPLIED:
  four of this round's edits (repointed) and "an absent raw spelling is fine", NOT APPLIED since #631 r7 copied its
  line for the lane cwds (the target matched twice); repointed at the base's line, with a twin for the lane cwd's.

Red first against a0f17d50: 291/4 (the four no-make checks; the items case passes there only because the old code
made the dir its spelling goes through). Suite 295/0, check-line 52/0. **Mutants:** five new (the list writer, the
stderr writer, the checks dir and the items each by spelling; the lane-cwd twin); five repointed. 157 in all, every
one applies once.

## Fresh PR #641, cross-model round 4 (CHANGES, one point; round 3's confirmed closed)

- **The fact named a destination by its spelling**: with round 3's fix a list spelled `<base>/new/../../out/list.tsv`
  is written in `out/`, but the warn line said `list <base>/new/../../out/list.tsv`, which does not open (`<base>/new`
  is never made); the stderr pointer likewise. Both now name the path the writer used (`physical()`, escaped).
  Cases: the stderr pointer names `…/wnout/err`; the warn line names `…/wnout2/list.tsv` and that path opens.

Red first against 36c4620b: 294/3. Suite 297/0. **Mutants:** two new (each pointer by its spelling); three repointed
at the new lines (found by the apply-only pass). 159 in all, every one applies once.

## Fresh PR #641, cross-model round 5 (CHANGES, two points; round 4's confirmed closed)

- (1) **The list was named before it was written**: the fact's list path was resolved at the start, the writer's at
  the write, so a link in the list's dir repointed while du ran (both places outside the base) gave a line naming the
  old place. `write_list()` returns the path it wrote and the fact names that. Case: du repoints `olk` from `oa` to
  `ob`; the line says `list …/ob/list.tsv`, the list is there and not in `oa`.
- (2) **A destination could be one of the check's own published files**: a list or stderr file that is the check's
  `.line` or `.json` (directly or through an alias of the checks dir) was overwritten by the publisher and named
  anyway. The wrapper compares both destinations, as the writers write them (dir resolved, name kept), with
  `<checks dir>/<name>.line` and `.json` and with each other: a clash is a published fail and the measurer is not run.
  The comparison runs again after the measurer, against the checks dir as the second guard resolved it, so a link
  repointed while du ran is caught too (the line is that fail, naming no list). Cases: the list as `.line`, as
  `.json` through an alias, the stderr file as `.line`, both one file, each a fail; a list dir repointed onto the
  checks dir while du ran is the same fail with no list named; control: another file in the checks dir is a list.

Red first against 7ba0a9f1: 300/7; the re-check alone, against the wrapper without it: 305/2. Suite 307/0, check-line
52/0. **Mutants:** six new (each clash not caught, the measurer run anyway, the re-check dropped, a destination's dir
not resolved); four repointed (the writer returns its spelling; a path in a fact is raw; two moved by this round's own edits). 165 in all, every one applies.

## Fresh PR #641, cross-model round 6 (CHANGES, one point; round 5's first point confirmed closed) — the last round #641 may have

- **A checks dir of `/` slipped the clash check**: the guard keeps the checks dir as resolved (`/`), and the clash
  check compared each destination with `$CDIR/<name>.line`, which is `//<name>.line`, while a destination resolves to
  `/<name>.line`: the same file the publisher writes. The checks dir's trailing slash is now dropped before the
  comparison. Cases (run only where this user cannot write in `/`; the line is on stdout before the publisher writes,
  and nothing is written): a list file `/srv-wt-stale-<host>.line` and a stderr file `/srv-wt-stale-<host>.json` with a
  checks dir of `/`, each the clash fail.

Red first against b2c13156: 307/2. Suite 309/0. **Mutants:** one new (the slash kept); two repointed. 166 in all, every
one applies. Under the round cap (six), this fix is carried by the fresh PR that replaces #641.

## Fresh PR #642, the full run on Python 3.14 (before any review round)

- **A strict realpath refusal was taken for "nothing there"**: the full run on a lane host with Python 3.14 failed
  "a lane cwd spelled file/.. over a dir that exists is a fail (r7)" (308/1; 309/0 on 3.12). 3.14's
  `os.path.realpath(strict=True)` raises `NotADirectoryError` on `file/../dir`, where 3.12 folds it by text, so the
  lane cwd fell through to "holds nothing" and the dir its text folds to was not reported. The same gap is open on every
  version for a dangling link before `..` (the kernel stops at the link, strict realpath raises, the text fold names a
  dir that exists). Now, when nothing is at the spelling and the strict resolution refuses, the text fold is looked
  at: something there is the "not the same dir" fail, nothing there holds nothing, and a fold that cannot be looked at
  is "could not be resolved". Cases (each on any Python): `dangling/../<dir that exists>` is a fail;
  `dangling/../<nothing>` holds nothing (control); a link whose text fold lands in an unsearchable dir while the kernel
  stops before it is "could not be resolved" (run only where the mode bites).

Red first against 87846fdc: 310/2 (the r7 case is green on 3.12 either way; red on 3.14 in the full run). Suite 312/0.
**Mutants:** two new (the strict refusal holds nothing; an unreadable fold holds nothing); one repointed (a gone lane
cwd a fail, whose anchor this fix moved). 168 in all, every one applies.

## Fresh PR #642, the whole harness at e13083f2: three mutants still green

The whole harness at e13083f2 gave 165 red, 3 still green, 0 not applied. The three were green at 87846fdc too (the
apply-only pass had shown only that they apply). Each now has a case that sees it; the code is unchanged.

- **"a clash still runs the measurer"**: the clash re-check after the measurer published the same fail, so only the
  measurer's own writes showed it. Case: with the list and the stderr file one file, nothing is written to that file.
- **"a path in a fact is raw"**: no list path held a character `field()` escapes. Case: a list dir with a backslash
  in its name is named with the backslash doubled.
- **"the base as given is not resolved again"**: a base given as a link and repointed during the run onto a
  destination's dir is neither under the base as first resolved nor under its identity. Repointed while du ran, the
  base check after du fails the run before a list is written (pinned: a fail, no list there). Repointed by a failing
  lane-registry reader, the stderr writer's own re-check of the base as given is the only thing that refuses it. Case:
  the reader repoints the link and fails; its stderr is not kept, and nothing is written in the dir the link now
  names. Control: the same failing reader with the link left alone keeps its stderr there.

Suite 322/0. The three mutants: red. 168 in all.
