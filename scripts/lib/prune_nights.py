#!/usr/bin/env python3
"""dreamteam — move the nightly's OLD per-night clones into a quarantine, then delete them from there by age (#250).

    prune_nights.py [--dry-run] --quarantine <dir> [--quarantine <dir> ...] [--keep-days 14] [--min-free-pct 10]
                    <wt_base> <tonight YYYY-MM-DD>

The nightly clones each repo into <wt_base>/<night>/<name> and never removed them (1.8 GB a night on a small root).
The design is MOVE-THEN-DELETE, RENAME ONLY (the lead, 2026-11-20, after four review rounds):
  1. In every quarantine dir, entries older than --keep-days are deleted (by the date in their name, never mtime).
  2. A quarantine dir whose filesystem has less than --min-free-pct free takes nothing; the result says so and the
     nightly puts it in its CHECK line. The reading is taken again before every single move.
  3. Each old clone the SELECTOR passes is moved, by ONE rename, to <quarantine>/<night>__<name>__q<YYYYMMDD> in
     the quarantine dir that lies on the SAME FILESYSTEM as the clone. There it stays whole for --keep-days.
     A clone whose filesystem has no quarantine dir is not moved at all: it stays, and is named in the result.
Nothing is ever copied, and nothing is deleted on the night it is selected: a rename is atomic, so a clone is in
its night or in the quarantine, never half in both, and a wrong selection can be undone by hand for two weeks.
What that costs, stated plainly: a quarantine on the clone's own filesystem frees no space on the night of the
move. The space comes back when the entry expires.
The selector below is therefore a SELECTOR, not a proof. It is kept as strict as the reviews made it, because the
stricter it is, the less often a clone someone still needs is moved at all.

Which nights. A night is a directory directly under <wt_base> whose name is a real calendar date earlier than
<tonight>. Tonight is never touched, nor is the newest earlier night (the previous night's clones are the ones a
person still reads in the morning). Names that are not a date, impossible dates (2026-00-99), dates that are not
earlier than tonight, symlinks and plain files are not nights: left alone and listed under "ignored".

Which clones. Inside a prunable night EVERY entry is judged the same way, whatever its name (a `.pruning-…` name
left by an interrupted run earns nothing; its set-aside record, a PLAIN FILE `<that name>.home`, is not an entry,
while a directory or anything else with a record-shaped name is judged like any other entry; a record whose directory
is gone, left by a run that died between writing it and the rename aside, is removed and listed under
"records_removed"). It is selected (moved to quarantine) only when ALL of this holds:
  1. It is a real directory (a symlink is never followed and never removed) with a plain `.git` directory whose
     storage is its own: `objects` and `refs` are real directories, `HEAD` and `config` are plain files, and there
     is no `commondir`, `objects/info/alternates` or `modules`. Linked worktrees (`.git/worktrees`) are allowed
     only as rule 5b says.
  2. Its config is one this tool can trust WITHOUT running anything from it. An agent worked in these clones, so
     the local config is read as data first (`git config --local --no-includes --list`) and every key must be on a
     short list: the keys a fresh clone has, branch tracking, user.name/email. Anything else (a filter, an ssh
     command, a helper, an include, a second remote, a partial-clone setting) keeps the clone. The one remote is
     `origin` and its URL is `https://github.com/<owner>/<name>[.git]`, nothing else.
  3. Nothing in it changed in the last DREAMTEAM_PRUNE_QUIET_HOURS hours (default 6), and no process has its
     working directory or an open file inside it.
  4. git answers FOR THAT DIRECTORY (its parent is the discovery ceiling) and every git call exits 0 within the
     timeout. Every call forbids all transports and lazy fetching: this tool never fetches, so nothing in the clone
     is changed by judging it and no local ref can be moved before it is compared.
  5. Its index holds no submodule (gitlink): a populated submodule has its own config, which nothing here has
     read, and `status` would recurse into it. HEAD is on a branch; `git status --untracked-files=all` prints nothing; no index entry is marked
     assume-unchanged or skip-worktree (status cannot see changes to those); there is no stash.
  5b. Every linked worktree (an entry of `.git/worktrees`, #250 B) lives INSIDE the clone, so the one rename moves
     it with the clone: its `gitdir` link names `<clone>/<rel>/.git` (the clone's path in its night, the one the
     link was written against: its own name, or for a directory this tool set aside, the name its set-aside
     record `<.pruning-name>.home` holds; a set-aside directory with no record is judged by its own name, so
     links written against an earlier name keep it), `<rel>` has no `..` and no symlink on the way, and that
     `.git` file names the entry back. The entry's `commondir` is exactly `../..` (the held clone's own `.git`),
     read as data BEFORE any git call names the entry: git started on an entry whose commondir names another
     repository would read that repository's config, and could run a filter defined there. It is not locked (no
     `locked` file: `git worktree lock`), its directory exists, and it passes rule 5 on its own (no gitlink,
     `status` prints nothing, no hidden index entry) AND has no ignored file (`status --ignored`): an agent's
     worktree is not a fresh clone, and an ignored file or nested repository there may be the only copy of its
     work. Git is pointed at the entry relative to the held clone (`--git-dir=.git/worktrees/<id>`) and at the
     work tree through the descriptor the no-follow walk opened (`--work-tree=/proc/<pid>/fd/<n>`), so it reads
     the directory that was verified; the walk is done again after the check, and a path that no longer leads to
     that directory keeps the clone. Its HEAD is on a branch, or detached on a commit
     a remote-tracking branch holds. A worktree outside the clone, locked, gone, dirty or detached on a commit no
     remote branch holds keeps the clone. Rules 6 and 7 then cover every worktree's HEAD and reflog too (`rev-list
     --all --reflog` reads every worktree by default). Restoring a clone with worktrees from the quarantine: rename
     it back to its path in the night (the links name that path), or run `git worktree repair` where it lands.
  6. Every commit reachable from any ref or reflog is reachable from its remote-tracking branches (`rev-list
     --all --reflog --not --remotes` is empty), AND every COMMIT and TAG OBJECT in the object store, referenced or
     not (a commit left dangling by a reset and an expired reflog is still in the store), is reachable from the
     remote-tracking branches or from a tag the forge has. History is read as it is: no grafts file, no shallow
     file, no replace refs, replacement processing off.
  7. And those remote-tracking branches are true NOW: for each tip, the forge is asked, from outside the clone
     (`gh api …/compare/<tip>...<branch>`, run in `/`), whether that commit is still on the default branch or on
     the branch of the same name; and every local tag must be a tag the forge lists with the same object. A tip or
     tag the forge does not confirm (deleted, rewritten, pointed at a local commit, or the forge unreachable)
     keeps the clone.
  6 and 7 together are the proof: every commit is under a tracking tip or a remote tag, and each of those is on
  the remote now.
  NOT covered, by decision: blobs and trees that no commit holds (content that was staged and then dropped). They
  are in no commit, `status` does not show them, and nothing short of keeping every clone would preserve them.
What this keeps on purpose: a clone whose fix branch was squash-merged and deleted on the remote (its commits are
not on the remote any more); a clone whose history was amended or rebased (the reflog holds the old commits).
Ignored files (build output) in the clone's own tree are not looked at: these are the nightly's own fresh clones.
In a linked worktree any ignored file keeps the clone (5b), except one under a tool-cache directory (REGENERABLE:
__pycache__, .pytest_cache, .ruff_cache, .mypy_cache, .hypothesis, .venv, node_modules), which the next run rebuilds.
Such a cache counts only as a DIRECTORY (an ignored regular file named `.venv` is somebody's file), and only when it
holds no `.git` anywhere below it (pip -e checks a repository out under .venv/src, perhaps with unpushed commits) and
nothing at its top that its tool does not write there (CACHE_LAYOUT: a hand-made .venv/NOTES.md keeps the clone).
One level further down, a top directory of node_modules must be a package (a package.json), a scope of packages, or
.bin/.pnpm/.cache, and a .venv's lib holds only interpreter directories (a hand-made node_modules/mylib keeps it).
Deeper than that only a `.git` is looked for: a hand edit inside a real package is not seen. Some directories pass
by NAME alone, so what is inside them is pruned whatever it is: node_modules/.bin, node_modules/.cache and
node_modules/.pnpm, a .venv's bin, share and other top dirs it writes, and each python<N> (or pypy<N>, site-packages)
dir of its lib. A hand-written file in one of them (a script dropped into .venv/bin) goes with its clone.
A limit of rule 5b, stated plainly: it judges the worktrees as they are during the second judgment. Between that
judgment and the rename into the quarantine nothing is locked (nothing in the fleet locks a clone or its worktrees),
so a file a short-lived writer creates in an internal worktree there, or a `git worktree add` that links a new
worktree OUTSIDE the clone there, is not seen: the clone is moved with that file in it (whole, in the quarantine,
for --keep-days), or with that outside worktree's links broken until `git worktree repair`. Another judgment would
only move the window; closing it needs a lock that worktree creators and writers take.
The trust boundary of rule 5b: the night tree is written only by this user's own processes (the nightly, its agents,
this tool). A same-user process that swaps a worktree directory while git reads it (git canonicalizes the
`/proc/<pid>/fd/<n>` work tree to a path, so a swap DURING the second judgment and a swap back before the re-walk is
not seen), or that writes a set-aside record naming another clone, is not defended against: that process can delete
the clone outright, so a defence here would buy nothing. The record and descriptor checks guard against the
ordinary accidents (an interrupted run, a moved or replaced directory, a stale link), not against such a writer.

How a selected clone is moved.
  - Every directory is opened O_NOFOLLOW ONCE and held: the base, each night, each clone, each quarantine. What a
    held descriptor is (st_dev, st_ino) is recorded when it is opened. From then on nothing is done by path:
    git is started in the clone's descriptor (`/proc/<pid>/fd/<n>`), every rename is renameat2 relative to two
    held descriptors, expiry walks the held quarantine descriptor. Before each rename the descriptors involved
    must still be what was recorded AND still be reachable at their configured path; after it they are compared
    again. A path that is moved or replaced during an operation therefore cannot redirect a write: the operation
    acts on the directories that were opened, and a directory that is no longer where it was is refused.
  - After the first judgment the clone is RENAMED inside its night to `.pruning-<name>-<random>`, after its
    set-aside record `.pruning-<name>-<random>.home` (its name, created new, never replacing anything) is written
    beside it; the record goes when the directory is renamed back or moved into the quarantine. The renamed
    directory must be the inode that was judged; the process table is scanned for a working directory, an open
    file or a mapped file inside it; it is JUDGED AGAIN in full; scanned once more; and the name is re-checked
    without following symlinks (still that directory, still inside the night that was opened).
  - The quarantine's free share is read again, and then ONE rename, relative to the two opened directories, takes
    it to its final name in the quarantine. If the kernel says the two are not on one filesystem after all, it is
    not moved. There is no other way a clone leaves its night.
  - All three renames (aside, back, into the quarantine) are renameat2(RENAME_NOREPLACE): none can replace
    anything, not even an empty directory. Without that system call nothing is moved.
  - The quarantine dir is re-checked before every move and every expiry (still the directory at its configured
    path); moved or replaced, it takes and loses nothing more this run. The night is re-checked the same way
    before each of its two renames (aside, back): a night moved out of the base has nothing renamed in it.
  - Expiry removes an entry file by file through descriptors and, before EVERY unlink and rmdir, asks where that
    directory lives now: a subtree moved out of the quarantine mid-removal is left alone from the next check on.
    The one window that remains anywhere in this tool: a move landing between a check and the single system call
    that follows it. Closing it needs a lock nothing else here takes.
  - Whenever a step says no, the directory is renamed back if its name is free; otherwise it stays under the
    `.pruning-…` name and the next run judges it like any other entry.
  This is not a lock (nothing else in the fleet locks a clone). A process of another user, or one of the owner's
  own that hides its state (non-dumpable: measured 2026-11-20, 15 of 284 on the server, among them the systemd
  user manager and ssh-agent), is invisible to the scans, and a process could open the set-aside directory
  between the last scan and the rename. The cost of that is a clone found whole in the quarantine instead of in
  its night, for 14 days; a process that had it open keeps working in it there.
  A quarantine dir: absolute, no symlink anywhere in its path, outside <wt_base>. Its path is checked BEFORE
  anything is created, and missing components are created one by one inside directories already opened without
  following links. Only entries named `<YYYY-MM-DD>__<name>__q<YYYYMMDD>` that are real directories are ever
  deleted from it, when the q-date is --keep-days or more before <tonight>. Anything else in it is left alone,
  and so is an old entry with something MOUNTED inside it (the delete would walk into the mount): it is named in
  the result. A clone with a mount inside is not selected either.
  A night directory is removed only when it has become empty.

Output: one JSON object on stdout:
    {"tonight": "...", "protected": [...], "moved": ["<night>/<name>", ...], "expired": ["<quarantine entry>", ...],
     "kept": [{"clone": "<night>/<name>", "why": "..."}], "ignored": ["<name>", ...], "dry_run": false,
     "no_quarantine": ["<night>/<name>", ...],        (clones on a filesystem that has no quarantine dir)
     "quarantine": [{"dir": "...", "free_pct": 37, "min_free_pct": 10, "keep_days": 14, "refused": false,
                     "relocated": true,              (only when the dir was moved or replaced during the run)
                     "not_expired": ["<entry>", ...] (only when an old entry has something mounted inside)}, ...]}
With --dry-run nothing is renamed, moved or removed (the forge is still asked: that reads only); "moved" and
"expired" then list what would be.
Exit: 0 the object was printed · 2 <wt_base> or a quarantine is not a plain directory we can use · 22 bad arguments.
"""
import ctypes
import datetime
import errno
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import sys
import time
import urllib.parse

DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
NOFOLLOW_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
# Git reads ONLY the clone's own config, which the selector has checked key by key. Its environment is BUILT, not
# inherited: a variable this tool does not name is not there. (Scrubbing the caller's environment missed
# GIT_CONFIG_PARAMETERS, through which a filter can be defined that a clone's .gitattributes switches on.)
ENV = {"PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/"),
       "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1",
       "GIT_NO_REPLACE_OBJECTS": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
       "GIT_ATTR_NOSYSTEM": "1"}
GIT = ["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "gc.auto=0",
       "-c", "protocol.allow=never", "-c", "core.useReplaceRefs=false", "-c", "core.attributesFile=/dev/null"]
GH_ENV = dict(os.environ)                              # the forge is asked with the runner's own environment and login
# The local config keys a clone may have. Everything else keeps it (rule 2).
CONFIG_OK = re.compile(r"^(core\.(repositoryformatversion|filemode|bare|logallrefupdates|ignorecase|precomposeunicode|symlinks)"
                       r"|remote\.origin\.(url|fetch)|branch\..+\.(remote|merge)|user\.(name|email))$")
REMOTE_URL = re.compile(r"^https://github\.com/([A-Za-z0-9][A-Za-z0-9._-]{0,99})/([A-Za-z0-9._-]{1,100}?)(?:\.git)?$")
FETCH_DEFAULT = "+refs/heads/*:refs/remotes/origin/*"
SHA = re.compile(r"^[0-9a-f]{40}([0-9a-f]{24})?$")
QNAME = re.compile(r"^(\d{4}-\d{2}-\d{2})__(.+)__q(\d{4})(\d{2})(\d{2})(?:-\d+)?$")
RECORD = re.compile(r"^\.pruning-.+-[0-9a-f]{12}\.home$")       # a set-aside record (rule 5b), never an entry


def number(name, default, lo, hi):
    try:
        v = float(os.environ.get(name, default))
        return v if lo <= v <= hi else float(default)
    except ValueError:
        return float(default)


TIMEOUT = number("DREAMTEAM_PRUNE_GIT_TIMEOUT", "120", 1, 3600)
QUIET = number("DREAMTEAM_PRUNE_QUIET_HOURS", "6", 0, 24 * 365) * 3600
READS = [0]                                            # how often the free share was read (test seam)
FORGE = {}                                             # (owner/name, tip, branch) → True/False/None, for this run


def real_date(name):
    if not DATE.match(name):
        return False
    try:
        datetime.date.fromisoformat(name)
        return True
    except ValueError:
        return False


HELD = {}                                              # real path → the descriptor opened for it (this run)


def git(path, *args):
    """(exit status, stdout) of one git call that may only answer for the directory itself; (None, "") when it did
    not finish. When this tool holds a descriptor for `path`, git is started IN that descriptor's directory
    (`/proc/<pid>/fd/<n>`), so it reads the directory that was opened even if the name has since been pointed
    elsewhere; the ceiling is that directory's present parent."""
    fd = HELD.get(path)
    where = path
    if fd is not None:
        try:
            where = f"/proc/{os.getpid()}/fd/{fd}"
            path = os.readlink(f"/proc/self/fd/{fd}")
        except OSError:
            return None, ""
    env = dict(ENV, GIT_CEILING_DIRECTORIES=os.path.dirname(path))
    try:
        p = subprocess.run(GIT + ["-C", where] + list(args), env=env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return None, ""
    return p.returncode, p.stdout.decode("utf-8", "surrogateescape")


def forge_has(repo, tip, branch):
    """True when the forge says commit `tip` is on `branch` of `repo` now; False when it says no; None when it could
    not be asked. Run in `/` with this process's own gh login: nothing from any clone is involved."""
    key = (repo, tip, branch)
    if key in FORGE:
        return FORGE[key]
    url = f"repos/{repo}/compare/{tip}...{urllib.parse.quote(branch, safe='')}"
    try:
        p = subprocess.run(["gh", "api", url, "--jq", ".status"], cwd="/", env=GH_ENV, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        FORGE[key] = None
        return None
    out = p.stdout.decode("utf-8", "replace").strip()
    if p.returncode == 0 and out in ("ahead", "identical"):
        ans = True                                     # the branch is at or ahead of the tip: the tip is on it
    elif p.returncode == 0 and out in ("behind", "diverged"):
        ans = False
    elif p.returncode != 0 and b"HTTP 404" in p.stderr:
        ans = False                                    # the branch (or the commit) is not there any more
    else:
        ans = None
    FORGE[key] = ans
    return ans


def forge_tags(repo):
    """{tag name: object id} as the forge lists them now, or None when it could not be asked."""
    key = (repo, "tags", "")
    if key not in FORGE:
        ans = None
        try:
            p = subprocess.run(["gh", "api", "--paginate", f"repos/{repo}/git/matching-refs/tags/",
                                "--jq", '.[] | "\\(.ref) \\(.object.sha)"'], cwd="/", env=GH_ENV, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=TIMEOUT)
            if p.returncode == 0:
                ans = {}
                for line in p.stdout.decode("utf-8", "surrogateescape").split("\n"):
                    if not line:
                        continue
                    ref, _, sha = line.rpartition(" ")
                    if not ref.startswith("refs/tags/") or not SHA.match(sha):
                        ans = None
                        break
                    ans[ref[len("refs/tags/"):]] = sha
        except (OSError, subprocess.TimeoutExpired):
            ans = None
        FORGE[key] = ans
    return FORGE[key]


def default_branch(repo):
    key = (repo, "", "")
    if key not in FORGE:
        try:
            p = subprocess.run(["gh", "api", f"repos/{repo}", "--jq", ".default_branch"], cwd="/", env=GH_ENV,
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=TIMEOUT)
            out = p.stdout.decode("utf-8", "replace").strip()
            FORGE[key] = out if p.returncode == 0 and re.match(r"^[A-Za-z0-9._/-]{1,200}$", out) and not out.startswith("-") else None
        except (OSError, subprocess.TimeoutExpired):
            FORGE[key] = None
    return FORGE[key]


def users_of(real, skip_pid):
    """A short text naming a process that has its working directory, an open file or a mapped file at or below
    `real`, else None. A process whose entries cannot be read (another user's, or one of ours that hides its state)
    is skipped: the header states that limit and why "keep on any such process" is not an option."""
    prefix = real + "/"
    try:
        pids = [e for e in os.listdir("/proc") if e.isdigit() and int(e) != skip_pid]
    except OSError:
        return "the process table could not be read"
    for pid in pids:
        try:
            cwd = os.readlink(f"/proc/{pid}/cwd")
        except OSError:
            continue
        if cwd == real or cwd.startswith(prefix):
            return f"a process is working in it (pid {pid})"
        try:
            fds = os.listdir(f"/proc/{pid}/fd")
        except OSError:
            continue
        for fd in fds:
            try:
                target = os.readlink(f"/proc/{pid}/fd/{fd}")
            except OSError:
                continue
            if target == real or target.startswith(prefix):
                return f"a process has a file open in it (pid {pid})"
        try:
            with open(f"/proc/{pid}/maps", encoding="utf-8", errors="surrogateescape") as mf:
                for line in mf:
                    at = line.find("/")
                    if at != -1 and line[at:].rstrip("\n").startswith(prefix):
                        return f"a process has a file of it mapped (pid {pid})"
        except OSError:
            continue
    return None


def newest_change(clone_fd):
    newest = os.fstat(clone_fd).st_mtime
    rels = [".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/config", ".git/refs", ".git/refs/heads"]
    for i in worktree_ids(clone_fd):                   # a linked worktree's own state (#250 B)
        rels += [f".git/worktrees/{i}", f".git/worktrees/{i}/HEAD", f".git/worktrees/{i}/index",
                 f".git/worktrees/{i}/logs/HEAD"]
    for rel in rels:
        try:
            newest = max(newest, os.stat(rel, dir_fd=clone_fd, follow_symlinks=False).st_mtime)
        except FileNotFoundError:
            continue
    return newest


def worktree_ids(clone_fd):
    """The entry names under .git/worktrees ([] when there is none), read through a no-follow descriptor."""
    try:
        fd = os.open(".git/worktrees", NOFOLLOW_DIR, dir_fd=clone_fd)
    except FileNotFoundError:
        return []
    try:
        return sorted(os.listdir(fd))
    finally:
        os.close(fd)


def read_small(rel, dir_fd):
    """The text of a small REGULAR file, opened without following a symlink, or None."""
    try:
        fd = os.open(rel, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None
        return os.read(fd, 4097).decode("utf-8", "surrogateescape")
    finally:
        os.close(fd)


def set_aside_record(night_fd, rec):
    """The name a set-aside directory had in its night, from its record `rec` (written by this tool when it set the
    directory aside): None when there is no record, False when there is one this tool cannot read as one plain
    name, else that name. The record names where the worktree links point; it is never trusted to name anything
    outside the held clone (every worktree is still walked from the clone's own descriptor)."""
    try:
        os.stat(rec, dir_fd=night_fd, follow_symlinks=False)
    except FileNotFoundError:
        return None
    except OSError:
        return False
    text = read_small(rec, night_fd)
    if text is None or not text.endswith("\n"):
        return False
    name = text[:-1]
    if not name or len(name) > 255 or name in (".", "..") or "/" in name or "\n" in name or "\0" in name:
        return False
    return name


def write_record(night_fd, rec, name):
    """Create the set-aside record `rec` holding `name`, new (never replacing, never through a link)."""
    fd = os.open(rec, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=night_fd)
    try:
        os.write(fd, (name + "\n").encode("utf-8", "surrogateescape"))
    finally:
        os.close(fd)


def drop_record(night_fd, rec):
    """Remove the set-aside record `rec` when it is a plain file; anything else there is left alone."""
    try:
        if stat.S_ISREG(os.stat(rec, dir_fd=night_fd, follow_symlinks=False).st_mode):
            os.unlink(rec, dir_fd=night_fd)
    except OSError:
        pass


def record_kind(night_fd, name):
    """For a record-shaped `name`: "record" when it is a plain file (only that is a set-aside record), "gone" when
    nothing has that name any more (its directory was moved or put back earlier this run, and the record went with
    it), else "entry": a directory, a symlink or anything else with that name is judged like any other entry
    (review round 2, #4)."""
    try:
        st = os.stat(name, dir_fd=night_fd, follow_symlinks=False)
    except FileNotFoundError:
        return "gone"
    except OSError:
        return "entry"                                 # judged, so it is kept as "it could not be looked at"
    return "record" if stat.S_ISREG(st.st_mode) else "entry"


def orphan_record(night_fd, night, rec, dry, res):
    """A set-aside record whose directory (`rec` without `.home`) is gone: a run died between writing it and the
    rename aside, or the directory left by hand. It is removed (not in a dry run) and listed, so it neither holds
    an emptied night nor waits for a later directory of that name (review round 2, #3). A record whose directory
    is there, or cannot be looked at, stays."""
    try:
        os.stat(rec[:-len(".home")], dir_fd=night_fd, follow_symlinks=False)
        return
    except FileNotFoundError:
        pass
    except OSError:
        return
    if not dry:
        drop_record(night_fd, rec)
    res["records_removed"].append(f"{night}/{rec}")


def open_below(clone_fd, rel):
    """The directory at <rel> under the held clone, every component opened without following a link:
    (descriptor, None), or (None, why not)."""
    cur = os.dup(clone_fd)
    try:
        for comp in rel.split("/"):
            try:
                nxt = os.open(comp, NOFOLLOW_DIR, dir_fd=cur)
            except FileNotFoundError:
                return None, "a worktree whose directory is gone"
            except OSError:
                return None, "a worktree reached through a symlink or a non-directory"
            os.close(cur)
            cur = nxt
        fd, cur = cur, None
        return fd, None
    finally:
        if cur is not None:
            os.close(cur)


# Ignored entries that are only ever tool caches, rebuilt by the next run (#250 C): a linked worktree whose ignored
# files all sit under one of these directory names does not keep its clone. Matched as a WHOLE path component, so
# `.venv-notes/` is not one; an entry below such a directory (`.venv/bin/x`) is.
REGENERABLE = frozenset({"__pycache__", ".pytest_cache", ".ruff_cache", ".mypy_cache", ".hypothesis", ".venv",
                         "node_modules"})


def cache_dir(entry):
    """The tool-cache directory an ignored status entry is in (its path in the work tree), or None. A component
    counts only as a DIRECTORY (#762 r1 row 1): git ends a directory's entry with "/", and every component before
    the last is one; a last component without "/" is a file, which may be the only copy of someone's notes."""
    parts = entry.rstrip("/").split("/")
    for i in range(len(parts) if entry.endswith("/") else len(parts) - 1):
        if parts[i] in REGENERABLE:
            return "/".join(parts[:i + 1])
    return None


VERSION_DIR = re.compile(r"^[0-9]+(\.[0-9]+)*$").match
# What each tool writes at the top of its cache directory (#762 r1 row 2): (names allowed for a file or symlink there,
# test for a directory's name there). None: only *.pyc / *.pyo files. Any other name keeps the clone.
CACHE_LAYOUT = {
    "__pycache__": (None, lambda n: False),
    ".pytest_cache": ({"README.md", "CACHEDIR.TAG", ".gitignore"}, {"v"}.__contains__),
    ".ruff_cache": ({"CACHEDIR.TAG", ".gitignore"}, VERSION_DIR),
    ".mypy_cache": ({"CACHEDIR.TAG", ".gitignore", "missing_stubs"}, VERSION_DIR),
    ".hypothesis": ({".gitignore"}, lambda n: True),
    ".venv": ({"pyvenv.cfg", ".gitignore", "CACHEDIR.TAG", ".lock", "lib64"},
              {"bin", "Scripts", "lib", "lib64", "Lib", "include", "Include", "share", "etc"}.__contains__),
    "node_modules": ({".package-lock.json", ".modules.yaml", ".yarn-integrity", ".yarn-state.yml"}, lambda n: True),
}
CACHE_WALK_MAX = 500000   # entries looked at below one cache before it counts as too large to check (it keeps)
# One level further down (#762 r2 row 3): a top directory of node_modules counts as npm's only when it is a package
# (holds a package.json), a scope (@x, every entry of it a package) or one of NM_TOOL_DIRS; a lib directory of a
# .venv holds only the interpreters' directories (VENV_LIB_DIR: python3.12, python3.13t of a free-threaded build,
# pypy3.10, site-packages). Anything else may be a hand edit's only copy.
NM_TOOL_DIRS = frozenset({".bin", ".pnpm", ".cache"})
VENV_LIBS = frozenset({"lib", "lib64", "Lib"})
VENV_LIB_DIR = re.compile(r"^((python|pypy)[0-9]+(\.[0-9]+)*t?|site-packages)$").match


def sub_ok(fd, name, test):
    """True when the directory <name> under fd (not followed if a link) passes test(its fd); False on any error."""
    try:
        sub = os.open(name, NOFOLLOW_DIR, dir_fd=fd)
    except OSError:
        return False
    try:
        return test(sub)
    finally:
        os.close(sub)


def is_package(fd):
    try:
        return stat.S_ISREG(os.stat("package.json", dir_fd=fd, follow_symlinks=False).st_mode)
    except OSError:
        return False


def is_scope(fd):
    names = os.listdir(fd)
    return bool(names) and all(sub_ok(fd, n, is_package) for n in names)


def is_venv_lib(fd):
    return all(VENV_LIB_DIR(n) and sub_ok(fd, n, lambda _f: True) for n in os.listdir(fd))


def below_ok(kind, fd, n):
    """The second-level test for the top directory <n> of a cache of <kind> (#762 r2 row 3)."""
    if kind == "node_modules":
        if n in NM_TOOL_DIRS:
            return True
        return sub_ok(fd, n, is_scope if n.startswith("@") else is_package)
    if kind == ".venv" and n in VENV_LIBS:
        return sub_ok(fd, n, is_venv_lib)
    return True


def cache_alien(wt_fd, rel):
    """None when the tool-cache directory <rel> under the held work tree holds only its tool's output, else why the
    clone stays (#762 r1 row 2). Every component is opened without following a link; nothing is followed below."""
    fd, why = open_below(wt_fd, rel)
    if why:
        return "a cache directory that could not be opened"
    try:
        errors, seen = [], 0
        for _top, dirs, fls, _dfd in os.fwalk(".", dir_fd=fd, follow_symlinks=False, onerror=errors.append):
            if ".git" in dirs or ".git" in fls:
                return "a git repository inside a cache directory (it may hold unpushed commits)"
            seen += len(dirs) + len(fls)
            if seen > CACHE_WALK_MAX:
                return "a cache directory too large to check"
        if errors:
            return "a cache directory that could not be read whole"
        kind = rel.rsplit("/", 1)[-1]
        files, dir_ok = CACHE_LAYOUT[kind]
        names = os.listdir(fd)
        if kind == ".venv" and "pyvenv.cfg" not in names:
            return "a cache directory holding what its tool does not write (a .venv without pyvenv.cfg)"
        for n in names:
            m = os.stat(n, dir_fd=fd, follow_symlinks=False).st_mode
            if stat.S_ISDIR(m):
                good = dir_ok(n) and below_ok(kind, fd, n)
            elif stat.S_ISREG(m) or stat.S_ISLNK(m):
                good = n.endswith((".pyc", ".pyo")) if files is None else n in files
            else:
                good = False
            if not good:
                return "a cache directory holding what its tool does not write (it may be the only copy)"
        return None
    except OSError:
        return "a cache directory that could not be read whole"
    finally:
        os.close(fd)


def tree_clean(path, *pre, ignored=False, wt_fd=None):
    """Rule 5's tree checks for one work tree, None or why not. `pre`: git options naming a linked worktree.
    `ignored`: an ignored file counts too (a linked worktree, rule 5b), unless it is in a tool cache that `wt_fd`
    (the held work tree) shows holds only its tool's output."""
    # BEFORE status: the index, read without touching the work tree. A gitlink (mode 160000) is a submodule; a
    # populated one has its OWN .git and config, which this tool has not read, and `status` would recurse into it
    # and could run a filter defined there. So a clone with any gitlink is not selected, and status never sees one.
    rc, out = git(path, *pre, "ls-files", "-s", "-z")
    if rc != 0:
        return "git could not list the index"
    for entry in out.split("\0"):
        if entry.startswith("160000 "):
            return "a submodule (gitlink) in its index"
    rc, out = git(path, *pre, "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignore-submodules=none",
                  *(["--ignored=matching"] if ignored else []))
    if rc != 0:
        return "git status did not finish"
    entries = [e for e in out.split("\0") if e]
    if any(not e.startswith("!! ") for e in entries):
        return "uncommitted or untracked files"
    caches = {cache_dir(e[3:]) for e in entries}
    if None in caches or (caches and wt_fd is None):
        return "ignored files (in a worktree they may be the only copy of its work)"
    for c in sorted(caches):
        why = cache_alien(wt_fd, c)
        if why:
            return f"ignored files: {why}"
    rc, out = git(path, *pre, "ls-files", "-v", "-z")
    if rc != 0:
        return "git could not list the index"
    for entry in out.split("\0"):
        if entry and (entry[0].islower() or entry[0] == "S"):
            return "index entries hidden from status (assume-unchanged or skip-worktree)"
    return None


def worktrees(path, clone_fd, home):
    """Rule 5b: None when every linked worktree may move with the clone, else why the clone stays. `home`: the path
    the worktree links were written against (the clone's name in its night, or its set-aside record's)."""
    try:
        ids = worktree_ids(clone_fd)
    except OSError:
        return "its .git/worktrees could not be read"
    for i in ids:
        ent = f".git/worktrees/{i}"
        try:
            m = os.stat(ent, dir_fd=clone_fd, follow_symlinks=False).st_mode
        except OSError:
            return "a worktree entry could not be read"
        if not stat.S_ISDIR(m):
            return "a worktree entry that is not a directory"
        try:
            os.stat(f"{ent}/locked", dir_fd=clone_fd, follow_symlinks=False)
            return "a locked worktree (git worktree lock)"
        except FileNotFoundError:
            pass
        except OSError:
            return "a worktree entry could not be read"
        # BEFORE any git call names this entry: its common directory must be the held clone's own .git
        common = read_small(f"{ent}/commondir", clone_fd)
        if common is None or common.rstrip("\n") != "../..":
            return "a worktree entry whose commondir is not this clone's .git"
        link = read_small(f"{ent}/gitdir", clone_fd)
        link = link[:-1] if link and link.endswith("\n") else link
        if not link or "\n" in link or not link.endswith("/.git"):
            return "a worktree link this tool cannot read"
        if not link.startswith(home + "/"):
            return "a worktree outside the clone"
        rel = link[len(home) + 1:-len("/.git")]
        if not rel or os.path.normpath(rel) != rel or rel.startswith("/") or ".." in rel.split("/"):
            return "a worktree outside the clone"
        # every component of <rel>, from the clone down, a real directory (never a symlink); the directory reached
        # is HELD, and git reads it through that descriptor
        wt_fd, why = open_below(clone_fd, rel)
        if why:
            return why
        try:
            why = worktree_clean(path, clone_fd, home, i, ent, rel, wt_fd)
        finally:
            os.close(wt_fd)
        if why:
            return why
    return None


def worktree_clean(path, clone_fd, home, i, ent, rel, wt_fd):
    """Rule 5b for one worktree whose directory `wt_fd` holds: None when it may move with the clone, else why not."""
    back = read_small(".git", wt_fd)
    if back is None or back.rstrip("\n") != f"gitdir: {home}/.git/worktrees/{i}":
        return "a worktree whose .git does not name this clone"
    head = (read_small(f"{ent}/HEAD", clone_fd) or "").rstrip("\n")
    if not head.startswith("ref: refs/heads/"):
        if not SHA.match(head):
            return "a worktree HEAD this tool cannot read"
        rc, out = git(path, "rev-list", "--count", head, "--not", "--remotes")
        if rc != 0 or not out.strip().isdigit():
            return "git could not compare a worktree's HEAD with the remote"
        if int(out.strip()) != 0:
            return "a worktree detached on a commit no remote branch holds"
    why = tree_clean(path, f"--git-dir={ent}", f"--work-tree=/proc/{os.getpid()}/fd/{wt_fd}", ignored=True,
                     wt_fd=wt_fd)
    if why:
        return f"a worktree ({rel[:80]}): {why}" if re.match(r"^[A-Za-z0-9._/-]+$", rel[:80]) else f"a worktree: {why}"
    # the path walked again: it must still lead, without a link, to the directory that was read
    again, why = open_below(clone_fd, rel)
    if why:
        return "a worktree that was moved or replaced while it was judged"
    try:
        if not os.path.samestat(os.fstat(again), os.fstat(wt_fd)):
            return "a worktree that was moved or replaced while it was judged"
    finally:
        os.close(again)
    return None


def layout(clone_fd):
    """None when `.git` is a plain directory holding its own storage, else why not."""
    def kind(rel):
        try:
            return os.stat(rel, dir_fd=clone_fd, follow_symlinks=False).st_mode
        except FileNotFoundError:
            return None
    m = kind(".git")
    if m is None:
        return "not a git clone (no .git)"
    if not stat.S_ISDIR(m):
        return "its .git is not a directory (a worktree or submodule checkout, not a plain clone)"
    for rel in (".git/objects", ".git/refs"):
        m = kind(rel)
        if m is None or not stat.S_ISDIR(m):
            return f"its {rel} is not a plain directory"
    for rel in (".git/HEAD", ".git/config"):
        m = kind(rel)
        if m is None or not stat.S_ISREG(m):
            return f"its {rel} is not a plain file"
    for rel in (".git/commondir", ".git/objects/info/alternates", ".git/modules"):
        if kind(rel) is not None:
            return f"its storage is not its own ({rel} exists)"
    m = kind(".git/worktrees")
    if m is not None and not stat.S_ISDIR(m):
        return "its .git/worktrees is not a plain directory"
    # files that change what "parent" means: a graft can hang a local-only commit under a genuine remote tip
    for rel in (".git/info/grafts", ".git/shallow", ".git/refs/replace"):
        if kind(rel) is not None:
            return f"its history is not read as it is ({rel} exists)"
    return None


def judge(path, clone_fd, now, dry, home=None):
    """None when the clone may go, else the reason it stays. `path` is the real path of the directory behind clone_fd;
    `home` the path its worktree links were written against (rule 5b; default `path`)."""
    try:
        why = layout(clone_fd)
    except OSError:
        return "its .git could not be read"
    if why:
        return why
    try:
        # the clock is read at each judgment (the second one runs later than `now`), and a change stamped after
        # that reading is "just now", never a negative age
        age = max(0.0, max(now, time.time()) - newest_change(clone_fd))
    except OSError:
        return "its times could not be read"
    if age < QUIET:
        return f"changed {int(age // 60)} min ago (quiet period {QUIET / 3600:g} h)"
    busy = users_of(path, os.getpid())
    if busy:
        return busy
    if mount_inside(path):
        return "something is mounted inside it"

    # rule 2: the config, read as data, before any command that would act on it
    rc, out = git(path, "config", "--local", "--no-includes", "--null", "--list")
    if rc != 0:
        return "its config could not be read"
    conf = {}
    for item in out.split("\0"):
        if not item:
            continue
        k, _, v = item.partition("\n")
        if not CONFIG_OK.match(k):
            return f"a config key this tool does not trust ({k[:60]})" if re.match(r"^[A-Za-z0-9._-]+$", k[:60]) \
                else "a config key this tool does not trust"
        conf.setdefault(k, []).append(v)
    urls = conf.get("remote.origin.url", [])
    if not urls:
        return "no remote"
    m = REMOTE_URL.match(urls[0]) if len(urls) == 1 else None
    if not m or m.group(2) in (".", ".."):
        return "its remote is not one plain https://github.com/<owner>/<name> URL"
    if conf.get("remote.origin.fetch", []) != [FETCH_DEFAULT]:
        return "its fetch refspec is not the default one"
    repo = f"{m.group(1)}/{m.group(2)}"

    rc, top = git(path, "rev-parse", "--show-toplevel")
    if rc != 0:
        return "git could not answer for this directory"
    top = top[:-1] if top.endswith("\n") else top
    try:
        same = os.path.samestat(os.stat(top), os.fstat(clone_fd))
    except OSError:
        same = False
    if not same:
        return "git answered for a different directory"
    rc, _ = git(path, "symbolic-ref", "-q", "HEAD")
    if rc == 1:
        return "a detached HEAD"
    if rc != 0:
        return "git could not say what HEAD is"
    why = tree_clean(path)
    if why:
        return why
    why = worktrees(path, clone_fd, home or path)      # rule 5b (#250 B)
    if why:
        return why
    rc, _ = git(path, "rev-parse", "--verify", "-q", "refs/stash")
    if rc == 0:
        return "a stash"
    if rc != 1:
        return "git could not say whether there is a stash"
    rc, out = git(path, "rev-list", "--count", "--all", "--reflog", "--not", "--remotes")
    if rc != 0 or not out.strip().isdigit():
        return "git could not compare with the remote"
    if int(out.strip()) != 0:
        return f"{int(out.strip())} commit(s) its remote-tracking branches do not hold"
    # rule 7: the tracking branches themselves, against the forge as it is now
    rc, out = git(path, "for-each-ref", "--format=%(objectname) %(symref) %(refname)", "refs/remotes/")
    if rc != 0:
        return "git could not list the remote-tracking branches"
    tips = []
    for line in out.split("\n"):
        if not line:
            continue
        parts = line.split(" ")
        if len(parts) != 3 or not SHA.match(parts[0]) or not parts[2].startswith("refs/remotes/origin/"):
            return "a remote-tracking ref this tool cannot read"
        if parts[1]:                                   # origin/HEAD is a pointer to another tracking ref
            continue
        tips.append((parts[0], parts[2][len("refs/remotes/origin/"):]))
    if not tips:
        return "no remote-tracking branch"
    # local tags: each must be a tag the forge lists, with the same object
    rc, out = git(path, "for-each-ref", "--format=%(objectname) %(refname)", "refs/tags/")
    if rc != 0:
        return "git could not list the tags"
    tag_ids = []
    if out.strip():
        there = forge_tags(repo)
        if there is None:
            return "the forge could not be asked"
        for line in out.split("\n"):
            if not line:
                continue
            sha, _, ref = line.partition(" ")
            if not SHA.match(sha) or not ref.startswith("refs/tags/"):
                return "a tag this tool cannot read"
            if there.get(ref[len("refs/tags/"):]) != sha:
                return "a tag the remote does not have"
            tag_ids.append(sha)
    # every commit and tag OBJECT in the store, referenced or not, must be under a tracking tip or a remote tag
    rc, out = git(path, "rev-list", "--remotes", *tag_ids)
    if rc != 0:
        return "git could not walk the remote's history"
    on_remote = set(out.split())
    on_remote.update(tag_ids)
    rc, out = git(path, "cat-file", "--batch-all-objects", "--unordered", "--batch-check=%(objecttype) %(objectname)")
    if rc != 0:
        return "git could not list the object store"
    loose = 0
    for line in out.split("\n"):
        if line.startswith("commit ") or line.startswith("tag "):
            if line.partition(" ")[2] not in on_remote:
                loose += 1
    if loose:
        return f"{loose} commit or tag object(s) in its store that the remote does not hold"
    main = default_branch(repo)
    if main is None:
        return "the forge could not be asked"
    for tip, branch in tips:
        on_main = forge_has(repo, tip, main)
        if on_main is True:
            continue
        on_own = forge_has(repo, tip, branch) if branch != main else on_main
        if on_own is True:
            continue
        if on_main is None or on_own is None:
            return "the forge could not be asked"
        return f"origin/{branch[:60]} is not on the remote any more" if re.match(r"^[A-Za-z0-9._/-]+$", branch[:60]) \
            else "a remote-tracking branch is not on the remote any more"
    return None


_LIBC = ctypes.CDLL(None, use_errno=True)


def rename_new(src_fd, src, dst_fd, dst):
    """Rename that NEVER replaces: renameat2(..., RENAME_NOREPLACE). os.rename would silently destroy an empty
    directory at the destination, and a check beforehand can go stale. No such call on this system = OSError."""
    fn = getattr(_LIBC, "renameat2", None)
    if fn is None:
        raise OSError(errno.ENOSYS, "renameat2 is not available")
    if fn(ctypes.c_int(src_fd), os.fsencode(src), ctypes.c_int(dst_fd), os.fsencode(dst), ctypes.c_uint(1)) != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e))


def mount_inside(real):
    """True when something is mounted at or below `real`, or the mount table cannot be read. A recursive delete
    does not follow symlinks but it does walk into a mount, and what is mounted there is not ours to remove."""
    src = os.environ.get("DREAMTEAM_PRUNE_MOUNTINFO", "/proc/self/mountinfo")   # test seam: a table from a file
    prefix = real + "/"
    lines = 0
    try:
        with open(src, encoding="utf-8", errors="surrogateescape") as fh:
            for line in fh:
                lines += 1
                parts = line.rstrip("\n").split(" ")
                # a mountinfo line: id, parent, major:minor, root, mount point, options, [tags...], "-", type, source, options
                if (len(parts) < 10 or "-" not in parts[6:] or not parts[0].isdigit() or not parts[1].isdigit()
                        or not parts[4].startswith("/")):
                    return True                        # not a mount table we can read: nothing is expired or moved
                mp = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), parts[4])
                if mp == real or mp.startswith(prefix):
                    return True
    except OSError:
        return True
    return lines == 0                                  # an empty table is not "no mounts": it was not read


IDENT = {}                                             # descriptor → (st_dev, st_ino) recorded when it was opened


def hold(fd):
    """Record what `fd` is, once, when it is opened. Every later check compares against this."""
    st = os.fstat(fd)
    IDENT[fd] = (st.st_dev, st.st_ino)
    return fd


def same_dir(fd, path):
    """True while descriptor `fd` is still the directory it was when held (same st_dev and st_ino), still lives at
    `path`, and `path`, not followed, still names it. Any of the three failing = that directory was moved or
    replaced, and nothing is renamed into, out of or within it."""
    try:
        st = os.fstat(fd)
        if IDENT.get(fd) != (st.st_dev, st.st_ino):
            return False
        if os.readlink(f"/proc/self/fd/{fd}") != path:
            return False
        at = os.stat(path, follow_symlinks=False)
        return (at.st_dev, at.st_ino) == IDENT[fd]
    except OSError:
        return False


def night_intact(night_fd, night_path):
    """True while the opened night is still the directory at its path inside the base. Moved away or replaced =
    False: nothing in it is renamed (a rename through the descriptor would land wherever it was moved to)."""
    return same_dir(night_fd, night_path)


def remove_entry(q, name):
    """Remove the quarantine entry `name`, re-checking before EVERY removal that the directory being emptied still
    lives inside that entry and that the quarantine is still where it was. A subtree moved out of the quarantine
    while it is being removed is left alone from the next check on. What is not excluded, and cannot be without a
    lock: a move landing between one check and the single unlink or rmdir that follows it.
    Raises OSError when it stops; what was not yet removed stays."""
    root = os.path.join(q["path"], name)

    def here(fd):
        p = os.readlink(f"/proc/self/fd/{fd}")
        if not (p == root or p.startswith(root + "/")) or not q_intact(q):
            raise OSError(errno.EXDEV, "moved while being removed")

    def walk(parent_fd, nm, top):
        fd = os.open(nm, NOFOLLOW_DIR, dir_fd=parent_fd)
        try:
            here(fd)
            for e in os.listdir(fd):
                st = os.stat(e, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISDIR(st.st_mode):
                    walk(fd, e, False)
                else:
                    here(fd)
                    os.unlink(e, dir_fd=fd)
            here(fd)
        finally:
            os.close(fd)
        if top:
            if not q_intact(q):
                raise OSError(errno.EXDEV, "the quarantine moved")
        else:
            here(parent_fd)
        os.rmdir(nm, dir_fd=parent_fd)

    walk(q["fd"], name, True)


def q_intact(q):
    """True while the opened quarantine dir is still the directory at its configured path. Moved away, replaced or
    unreadable = False: nothing more is expired from it or moved into it this run."""
    return same_dir(q["fd"], q["path"])


MOVED_AFTER_SET_ASIDE = "it was moved or replaced after being set aside (left as it is)"
Q_RELOCATED = "its quarantine dir was moved or replaced during the run"


def to_quarantine(night_fd, night_path, tomb, tomb_fd, judged, q, label_night, name):
    """ONE rename from the night into the quarantine on the same filesystem. None when it is there; else why not
    (and then nothing has changed: a rename either happens whole or not at all). A taken name is tried again under
    a numbered one, and EVERY attempt is preceded by the identity checks (#275): the rename runs through the two
    descriptors, so if the owner moved the night, the set-aside directory or the quarantine between two attempts,
    the later one would land wherever the moved directory is. MOVED_AFTER_SET_ASIDE means nothing is put back (the
    directory is no longer where it was); Q_RELOCATED marks the quarantine as taking nothing more this run."""
    clean = name[len(".pruning-"):] if name.startswith(".pruning-") else name
    for n in range(1, 51):
        final = f"{label_night}__{clean}__q{q['stamp']}" + ("" if n == 1 else f"-{n}")
        if not still_there(night_fd, night_path, tomb, tomb_fd, judged):
            return MOVED_AFTER_SET_ASIDE
        if not q_intact(q):
            q["report"]["relocated"] = True
            q["report"]["refused"] = True
            q["full"] = True
            return Q_RELOCATED
        try:
            rename_new(night_fd, tomb, q["fd"], final)     # never replaces: a taken name is EEXIST, tried again
            return None
        except OSError as e:
            if e.errno in (errno.EEXIST, errno.ENOTEMPTY):
                continue
            if e.errno == errno.EXDEV:
                return "its quarantine is not on its filesystem after all (nothing is ever copied)"
            return "it could not be moved to the quarantine"
    return "the quarantine already holds 50 entries under its name"


def expire(q, tonight, keep_days, dry):
    """Quarantine entries of OUR name shape whose q-date is keep_days or more before tonight: removed, and named."""
    gone = []
    today = datetime.date.fromisoformat(tonight)
    for name in sorted(os.listdir(q["fd"])):
        m = QNAME.match(name)
        if not m or not real_date(m.group(1)):
            continue
        try:
            qd = datetime.date(int(m.group(3)), int(m.group(4)), int(m.group(5)))
            st = os.stat(name, dir_fd=q["fd"], follow_symlinks=False)
        except (ValueError, OSError):
            continue
        if not stat.S_ISDIR(st.st_mode) or (today - qd).days < keep_days:
            continue
        # re-checked before EVERY removal: the quarantine is still the directory at its path, and nothing is
        # mounted inside the entry (a recursive delete would walk into the mount)
        if not q_intact(q):
            q["report"]["relocated"] = True
            break
        if mount_inside(os.path.join(q["path"], name)):
            q["report"].setdefault("not_expired", []).append(name)
            continue
        if not dry:
            try:
                remove_entry(q, name)
            except OSError:
                q["report"].setdefault("not_expired", []).append(name)   # stopped part-way or never begun: said
                if not q_intact(q):
                    q["report"]["relocated"] = True
                    break
                continue
        gone.append(name)
    return gone


def free_pct(q):
    """Whole percent of the quarantine's filesystem that an ordinary user can still write, or None."""
    seq = os.environ.get("DREAMTEAM_PRUNE_FREE_PCT_SEQ", "")
    if seq:                                            # test seam: one reading per call, the last one repeats
        vals = seq.split(",")
        i = min(READS[0], len(vals) - 1)
        READS[0] += 1
        return int(vals[i]) if vals[i].isdigit() else None
    forced = os.environ.get("DREAMTEAM_PRUNE_FREE_PCT", "")
    if forced == "unreadable":
        return None                                    # test seam: a statvfs that does not answer
    if forced.isdigit() and int(forced) <= 100:
        return int(forced)                             # test seam: a disk cannot be filled in a test
    try:
        v = os.statvfs(q["fd"])
        return int(v.f_bavail * 100 // v.f_blocks) if v.f_blocks else None
    except OSError:
        return None


def still_there(night_fd, night_path, tomb, tomb_fd, judged):
    """True when the set-aside NAME is still the judged directory (not followed), inside the night that was opened,
    and both descriptors still live where they were opened. A move outside the night, or a symlink put at the
    name, makes this False."""
    try:
        st = os.stat(tomb, dir_fd=night_fd, follow_symlinks=False)
        if not stat.S_ISDIR(st.st_mode) or not os.path.samestat(st, judged):
            return False
        if not os.path.samestat(os.fstat(tomb_fd), judged):
            return False
        if os.readlink(f"/proc/self/fd/{tomb_fd}") != os.path.join(night_path, tomb):
            return False
        if os.readlink(f"/proc/self/fd/{night_fd}") != night_path:
            return False
        return os.path.samestat(os.stat(night_path, follow_symlinks=False), os.fstat(night_fd))
    except OSError:
        return False


def put_back(night_fd, night_path, tomb, name):
    """After a refusal: the directory gets its name back when that name is free. Returns words for the report."""
    if tomb == name:
        return ""
    if not night_intact(night_fd, night_path):
        return f"; it stays as {tomb}: its night was moved or replaced during the run"
    try:
        rename_new(night_fd, tomb, night_fd, name)         # never replaces whatever took the name meanwhile
        drop_record(night_fd, f"{tomb}.home")              # back under its name: the set-aside record goes
        return ""
    except OSError as e:
        if e.errno in (errno.EEXIST, errno.ENOTEMPTY):
            return f"; it stays as {tomb}: its name was taken meanwhile"
        return f"; it stays as {tomb}"


def consider(night_fd, night_path, night, name, now, dry, res, qs):
    label = f"{night}/{name}"
    keep = lambda why: res["kept"].append({"clone": label, "why": why})   # noqa: E731
    try:
        st = os.stat(name, dir_fd=night_fd, follow_symlinks=False)
    except OSError:
        return keep("it could not be looked at")
    if stat.S_ISLNK(st.st_mode):
        return keep("a symlink (never followed, never removed)")
    if not stat.S_ISDIR(st.st_mode):
        return keep("not a directory")
    try:
        clone_fd = os.open(name, NOFOLLOW_DIR, dir_fd=night_fd)
    except OSError:
        return keep("it could not be opened")
    try:
        # its quarantine is the one on ITS filesystem (a rename cannot cross one, and nothing is ever copied)
        dev = os.fstat(clone_fd).st_dev
        q = next((x for x in qs if x["dev"] == dev), None)
        if q is None:
            res["no_quarantine"].append(label)
            return keep("no quarantine dir on its filesystem: not moved")
        if q["full"]:
            return keep("not looked at: its quarantine takes nothing more this run"
                        + (" (moved or replaced)" if q["report"].get("relocated") else " (under the free-space floor)"))
        path = os.path.join(night_path, name)
        try:
            if not os.path.samestat(os.stat(path, follow_symlinks=False), os.fstat(clone_fd)):
                raise OSError("moved")
        except OSError:
            return keep("its path does not lead to it")
        # the name its worktree links were written against: its own, or for a directory set aside by an earlier run,
        # the one its record holds (rule 5b). A record this tool cannot read keeps it.
        home = path
        if name.startswith(".pruning-"):
            was = set_aside_record(night_fd, f"{name}.home")
            if was is False:
                return keep("its set-aside record could not be read")
            if was is not None:
                home = os.path.join(night_path, was)
        HELD[path] = clone_fd
        try:
            why = judge(path, clone_fd, now, dry, home)
        finally:
            HELD.pop(path, None)
        if why is not None:
            return keep(why)
        if dry:
            res["moved"].append(label)
            return None
        judged = os.fstat(clone_fd)
        if name.startswith(".pruning-"):
            tomb = name                                # already set aside by an earlier run; judged afresh above
        else:
            tomb = f".pruning-{name}-{secrets.token_hex(6)}"
            if not night_intact(night_fd, night_path):
                return keep("its night was moved or replaced during the run (nothing was renamed)")
            try:
                write_record(night_fd, f"{tomb}.home", name)
            except OSError:
                return keep("its set-aside could not be recorded (nothing was renamed)")
            try:
                rename_new(night_fd, name, night_fd, tomb)
            except OSError:
                drop_record(night_fd, f"{tomb}.home")
                return keep("it could not be set aside")
            if not night_intact(night_fd, night_path):
                # the night left the base between the check and the rename: say exactly where things are
                return keep(f"its night was moved or replaced during the run; it is set aside as {tomb} in the moved directory")
        tomb_path = os.path.join(night_path, tomb)
        try:
            tomb_fd = os.open(tomb, NOFOLLOW_DIR, dir_fd=night_fd)
        except OSError:
            return keep("it was replaced while being judged" + put_back(night_fd, night_path, tomb, name))
        try:
            if not os.path.samestat(os.fstat(tomb_fd), judged):
                return keep("it was replaced while being judged" + put_back(night_fd, night_path, tomb, name))
            moved = MOVED_AFTER_SET_ASIDE
            if not still_there(night_fd, night_path, tomb, tomb_fd, judged):
                return keep(moved)
            # set aside: scan, judge again in full, scan again; any "no" puts it back
            HELD[tomb_path] = tomb_fd
            try:
                why = (users_of(tomb_path, os.getpid()) or judge(tomb_path, tomb_fd, now, dry, home)
                       or users_of(tomb_path, os.getpid()))
            finally:
                HELD.pop(tomb_path, None)
            if not still_there(night_fd, night_path, tomb, tomb_fd, judged):
                return keep(moved)                     # the judgment above may have followed a symlink: it counts for nothing
            if why is not None:
                return keep(why + " (found after it was set aside)" + put_back(night_fd, night_path, tomb, name))
            # the floor, read again before EVERY move: the moves before this one, or anything else, may have used
            # the room. Under it (or unreadable): this clone goes back, and no later one is even judged.
            pct = free_pct(q)
            q["report"]["free_pct"] = pct
            if pct is None or pct < q["min_free"]:
                q["report"]["refused"] = True
                q["full"] = True
                return keep("its quarantine went under the free-space floor" + put_back(night_fd, night_path, tomb, name))
            # the identity checks (the set-aside directory still in its night, the quarantine still at its path) run
            # inside to_quarantine, immediately before EVERY rename attempt (#275), never only before the first
            why = to_quarantine(night_fd, night_path, tomb, tomb_fd, judged, q, night, name)
            if why == MOVED_AFTER_SET_ASIDE:
                return keep(why)                       # not where it was: nothing to put back
            if why is not None:
                return keep(why + put_back(night_fd, night_path, tomb, name))
            res["moved"].append(label)
            drop_record(night_fd, f"{tomb}.home")         # in the quarantine now: its set-aside record goes
            # after the rename: the two directories it ran between must still be the ones held. It cannot be undone
            # here, so it is SAID: this quarantine takes nothing more, and the line reports it.
            if not (night_intact(night_fd, night_path) and q_intact(q)):
                q["report"]["relocated"] = True
                q["report"]["refused"] = True
                q["full"] = True
        finally:
            os.close(tomb_fd)
    finally:
        os.close(clone_fd)
    return None


def main(argv):
    usage = ("usage: prune_nights.py [--dry-run] --quarantine <absolute dir> [--quarantine ...] [--keep-days N] [--min-free-pct N] "
             "<absolute wt_base> <tonight YYYY-MM-DD>")
    args, dry, qdirs, keep_days, min_free = argv[1:], False, [], 14, 10
    try:
        while args and args[0].startswith("--"):
            opt = args.pop(0)
            if opt == "--dry-run":
                dry = True
            elif opt == "--quarantine":
                qdirs.append(args.pop(0))
            elif opt == "--keep-days":
                keep_days = int(args.pop(0))
            elif opt == "--min-free-pct":
                min_free = int(args.pop(0))
            else:
                raise ValueError(opt)
        if (len(args) != 2 or not os.path.isabs(args[0]) or not real_date(args[1]) or not qdirs
                or not all(os.path.isabs(d) for d in qdirs) or not 1 <= keep_days <= 3650 or not 0 <= min_free <= 99):
            raise ValueError("arguments")
    except (ValueError, IndexError):
        print(usage, file=sys.stderr)
        return 22
    base, tonight = args
    if not getattr(shutil.rmtree, "avoids_symlink_attacks", False):
        print("prune_nights: no symlink-safe rmtree on this platform; nothing is removed", file=sys.stderr)
        return 2
    try:
        base_fd = hold(os.open(base, NOFOLLOW_DIR))
        base_real = os.path.realpath(base)
        if not os.path.samestat(os.stat(base_real), os.fstat(base_fd)):
            raise OSError("moved")
    except OSError:
        print(f"prune_nights: {base} is not a plain directory that can be opened", file=sys.stderr)
        return 2
    # the quarantines: each validated BEFORE anything is created, one per filesystem
    qs, seen_dev = [], set()
    inside = lambda a, b: a == b or a.startswith(b + "/")   # noqa: E731
    for qdir in qdirs:
        qnorm = os.path.normpath(qdir)
        try:
            # containment first, on the names alone: a refused path must not have been created on the way to refusal
            if inside(qnorm, base_real) or inside(base_real, qnorm) or inside(qnorm, os.path.normpath(base)):
                raise OSError("inside the base")
            # then component by component from the root, never through a symlink; a missing component is created
            # (not in a dry run) inside the directory already opened, so nothing can be made behind a link
            qfd = os.open("/", NOFOLLOW_DIR)
            for comp in [c for c in qnorm.split("/") if c]:
                try:
                    nxt = os.open(comp, NOFOLLOW_DIR, dir_fd=qfd)
                except FileNotFoundError:
                    if dry:
                        raise OSError("absent, and a dry run creates nothing") from None
                    os.mkdir(comp, mode=0o700, dir_fd=qfd)
                    nxt = os.open(comp, NOFOLLOW_DIR, dir_fd=qfd)
                os.close(qfd)
                qfd = nxt
            if os.path.realpath(qnorm) != qnorm or not os.path.samestat(os.stat(qnorm), os.fstat(qfd)):
                raise OSError("its path does not lead to it")
            dev = os.fstat(qfd).st_dev
            if dev in seen_dev:
                raise OSError("a second quarantine on one filesystem")
            seen_dev.add(dev)
        except OSError as e:
            print(f"prune_nights: the quarantine {qdir} cannot be used ({e}); nothing was moved", file=sys.stderr)
            return 2
        hold(qfd)
        qs.append({"fd": qfd, "path": qnorm, "dev": dev, "stamp": tonight.replace("-", ""), "min_free": min_free, "full": False,
                   "report": {"dir": qnorm, "free_pct": None, "min_free_pct": min_free, "keep_days": keep_days, "refused": False}})

    res = {"tonight": tonight, "protected": [tonight], "moved": [], "expired": [], "kept": [], "ignored": [], "dry_run": dry,
           "no_quarantine": [], "records_removed": [], "quarantine": [q["report"] for q in qs]}
    for q in qs:
        res["expired"] += expire(q, tonight, keep_days, dry)   # first: it frees the space the floor is about
        pct = free_pct(q)
        q["report"]["free_pct"] = pct
        if pct is None or pct < min_free:
            q["report"]["refused"] = True                      # this quarantine takes nothing tonight
            q["full"] = True
    nights = []
    for name in sorted(os.listdir(base_fd)):
        try:
            st = os.stat(name, dir_fd=base_fd, follow_symlinks=False)
        except OSError:
            res["ignored"].append(name)
            continue
        if name == tonight and stat.S_ISDIR(st.st_mode):
            continue
        if real_date(name) and name < tonight and stat.S_ISDIR(st.st_mode):
            nights.append(name)
        else:
            res["ignored"].append(name)
    if nights:
        res["protected"].append(nights[-1])            # the newest earlier night stays whole
    now = time.time()
    for night in nights[:-1]:
        try:
            night_fd = hold(os.open(night, NOFOLLOW_DIR, dir_fd=base_fd))
        except OSError:
            res["kept"].append({"clone": night, "why": "the night directory could not be opened"})
            continue
        try:
            for name in sorted(os.listdir(night_fd)):
                kind = record_kind(night_fd, name) if RECORD.match(name) else "entry"
                if kind == "record":
                    orphan_record(night_fd, night, name, dry, res)   # a set-aside record: never an entry
                if kind != "entry":
                    continue                           # a record, or one dropped earlier this run with its directory
                consider(night_fd, os.path.join(base_real, night), night, name, now, dry, res, qs)
            if not dry:
                try:
                    # only an emptied night goes, and only while the base is still the directory at its path and
                    # the name still is the night that was opened
                    if (same_dir(base_fd, base_real) and night_intact(night_fd, os.path.join(base_real, night))
                            and os.path.samestat(os.stat(night, dir_fd=base_fd, follow_symlinks=False), os.fstat(night_fd))):
                        os.rmdir(night, dir_fd=base_fd)
                except OSError:
                    pass
        finally:
            os.close(night_fd)
    for q in qs:
        os.close(q["fd"])
    os.close(base_fd)
    print(json.dumps(res, ensure_ascii=True))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
