#!/usr/bin/env bash
# dreamteam tests — scripts/config-pull.sh and scripts/transcripts-push.sh (sync replacement, phase 2).
# Everything lives in one temp dir: a fake HOME, a local bare "origin", local destinations. No network, no real ~/.claude.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CP="$ROOT/scripts/config-pull.sh"; TP="$ROOT/scripts/transcripts-push.sh"
TMP="$(mktemp -d)"; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf -- "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_RUNTIME_DIR="$TMP/xrd" DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=familiar \
       CLAUDE_PLUGIN_ROOT="$ROOT" CLONE_STATE="$TMP/clonestate" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
       GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
mkdir -p "$HOME"
q() { git -c init.defaultBranch=main "$@" >/dev/null 2>&1; }

# ================= config-pull (deploy from a pristine clone) ===================================================
q init "$TMP/w"; mkdir -p "$TMP/w/hooks" "$TMP/w/projects/p/memory"
echo v1 > "$TMP/w/hooks/a.sh"; chmod +x "$TMP/w/hooks/a.sh"; echo keep > "$TMP/w/settings.json"; echo mem1 > "$TMP/w/projects/p/memory/m.md"
q -C "$TMP/w" add hooks/a.sh settings.json projects/p/memory/m.md; q -C "$TMP/w" commit -m one
q clone --bare "$TMP/w" "$TMP/origin.git"; q -C "$TMP/w" remote add origin "$TMP/origin.git"
C="$HOME/.claude"; mkdir -p "$C/hooks" "$C/projects/p/memory"            # a live dir that is NOT a clone
echo v1 > "$C/hooks/a.sh"; echo keep > "$C/settings.json"
echo "live memory" > "$C/projects/p/memory/m.md"; echo t > "$C/projects/p/sess.jsonl"; echo mine > "$C/untracked.txt"
LINE="$TMP/checks/config-pull.line"
psum() { (cd "$C" && find projects untracked.txt -type f -exec sha256sum {} + | sort | sha256sum); }
before=$(psum)

out=$(bash "$CP"); case "$out" in "CHECK config-pull fail · not initialised (run config-pull.sh --init <url> once) · "*) ok "before --init: fail" ;; *) bad "no init: '$out'" ;; esac
bash "$CP" --init "$TMP/nowhere.git" >/dev/null 2>&1; [ $? = 2 ] && ok "--init with an unreachable url: exit 2" || bad "init bad url"
bash "$CP" --init "-x" >/dev/null 2>&1; [ $? = 22 ] && ok "--init refuses a url that starts like an option" || bad "init option url"
bash "$CP" --init "$TMP/origin.git" "bad;branch" >/dev/null 2>&1; [ $? = 22 ] && ok "--init refuses an odd branch name" || bad "init odd branch"
out=$(bash "$CP" --init "$TMP/origin.git"); rc=$?
[ "$rc" = 0 ] && grep -q "nothing was written into" <<< "$out" && [ ! -e "$C/.git" ] && ok "--init makes the pristine clone outside the live dir (no .git in it)" || bad "init: rc=$rc '$out'"
bash "$CP" --init "$TMP/origin.git" >/dev/null 2>&1; [ $? = 2 ] && ok "a second --init is refused" || bad "second init"

out=$(bash "$CP"); rc=$?
[ "$rc" = 0 ] && [[ "$out" =~ ^CHECK\ config-pull\ ok\ ·\ main\ at\ [0-9a-f]+,\ 0\ files\ updated,\ all\ 2\ current\ ·\ every\ 10\ min,\ owner\ Sen$ ]] && ok "nothing to do: ok line, exact shape (2 files tracked outside projects/)" || bad "nothing new: rc=$rc '$out'"
[ "$(cat "$LINE")" = "$out" ] && ok "line published" || bad "line not published"
[ -x "$C/hooks/a.sh" ] && ok "the executable bit follows the repo" || bad "exec bit"

# origin moves
echo v2 > "$TMP/w/hooks/a.sh"; echo new > "$TMP/w/hooks/b.sh"; echo mem2 > "$TMP/w/projects/p/memory/m.md"
q -C "$TMP/w" add hooks/a.sh hooks/b.sh projects/p/memory/m.md; q -C "$TMP/w" commit -m two; q -C "$TMP/w" push origin main
out=$(bash "$CP")
case "$out" in "CHECK config-pull ok · main at "*", 2 files updated, all 3 current · "*) ok "origin moved: a changed file and a new file are deployed" ;; *) bad "origin moved: '$out'" ;; esac
[ "$(cat "$C/hooks/a.sh")" = v2 ] && [ "$(cat "$C/hooks/b.sh")" = new ] && ok "both hooks are live" || bad "hooks not updated"
[ "$(psum)" = "$before" ] && ok "nothing under projects/ and no untracked file was touched" || bad "projects/ or an untracked file changed"
bk=$(find "$XDG_STATE_HOME/dreamteam/config-pull" -path '*/backup/*' -name a.sh | head -1)
[ -n "$bk" ] && [ "$(cat "$bk")" = v1 ] && ok "the replaced file's previous bytes are in the backup dir" || bad "no backup of the replaced file"
[ "$(awk -F' · ' '{print NF}' <<< "$out")" = 3 ] && ok "the line is three segments" || bad "segments"

# a real local edit is never replaced; other files still deploy
echo "my edit" > "$C/hooks/a.sh"
echo v3 > "$TMP/w/hooks/a.sh"; echo new3 > "$TMP/w/hooks/b.sh"; q -C "$TMP/w" commit -am three; q -C "$TMP/w" push origin main
out=$(bash "$CP")
case "$out" in "CHECK config-pull warn · main at "*", 1 files updated, 1 local edits left alone · "*) ok "a local edit: warn; the other changed file still deploys" ;; *) bad "local edit: '$out'" ;; esac
[ "$(cat "$C/hooks/a.sh")" = "my edit" ] && [ "$(cat "$C/hooks/b.sh")" = new3 ] && ok "the edit is kept byte for byte" || bad "edit overwritten"
out=$(bash "$CP"); case "$out" in "CHECK config-pull warn · "*", 0 files updated, 1 local edits left alone · "*) ok "it stays a warn on every pass until someone deals with it" ;; *) bad "second pass: '$out'" ;; esac
# bytes equal to ANOTHER path's version are not "an older version of this path"
cp "$C/settings.json" "$C/hooks/a.sh"
bash "$CP" >/dev/null; [ "$(cat "$C/hooks/a.sh")" = keep ] && ok "content matching another path's blob is a local edit, never replaced" || bad "cross-path bytes replaced"
# an OLDER committed version of the same path is replaced (nothing can be lost: git has it)
echo v1 > "$C/hooks/a.sh"
out=$(bash "$CP"); [ "$(cat "$C/hooks/a.sh")" = v3 ] && case "$out" in "CHECK config-pull ok · "*) true ;; *) false ;; esac && ok "a stale file (an older committed version of that path) is brought to the head" || bad "stale file: '$out'"
# an owner's file where the repo starts tracking a path: kept unless its bytes are a committed version of that path
echo "owner's own" > "$C/hooks/c.sh"; echo upstream-c > "$TMP/w/hooks/c.sh"; q -C "$TMP/w" add hooks/c.sh; q -C "$TMP/w" commit -m four; q -C "$TMP/w" push origin main
out=$(bash "$CP")
[ "$(cat "$C/hooks/c.sh")" = "owner's own" ] && case "$out" in "CHECK config-pull warn · "*"1 local edits left alone"*) true ;; *) false ;; esac && ok "an existing file at a newly tracked path is kept" || bad "owner file at a new path: '$out' $(cat "$C/hooks/c.sh")"
rm -f "$C/hooks/c.sh"; bash "$CP" >/dev/null; [ "$(cat "$C/hooks/c.sh")" = upstream-c ] && ok "an absent tracked file is created" || bad "absent file not created"
# symlinks and odd types are never written through
rm -f "$C/hooks/b.sh"; echo target > "$TMP/elsewhere.txt"; ln -s "$TMP/elsewhere.txt" "$C/hooks/b.sh"
out=$(bash "$CP"); [ "$(cat "$TMP/elsewhere.txt")" = target ] && [ -L "$C/hooks/b.sh" ] && case "$out" in *"1 local edits left alone"*) true ;; *) false ;; esac && ok "a symlink at a tracked path is left alone and not written through" || bad "symlink path: '$out'"
rm -f "$C/hooks/b.sh"; mv "$C/hooks" "$C/hooks.real"; mkdir -p "$TMP/linkedhooks"; ln -s "$TMP/linkedhooks" "$C/hooks"
out=$(bash "$CP"); [ -z "$(ls -A "$TMP/linkedhooks")" ] && case "$out" in *"3 local edits left alone"*) true ;; *) false ;; esac && ok "nothing is written behind a symlinked directory" || bad "linked dir: '$out' $(ls -A "$TMP/linkedhooks")"
rm -f "$C/hooks"; mv "$C/hooks.real" "$C/hooks"; bash "$CP" >/dev/null
# ---- races, driven through the Python core with one system call wrapped (the core has no test hooks of its own) ----
stdir=$(dirname "$(find "$XDG_STATE_HOME/dreamteam/config-pull" -maxdepth 2 -name repo.git)")
HEADSHA=$(git --git-dir="$stdir/repo.git" rev-parse refs/remotes/origin/main)
cat > "$TMP/drv.py" <<'PY'
"""Run config_deploy.main with ONE os function wrapped, so a test can make something happen at an exact moment.
   drv.py <lib dir> <what> <arg> -- <config_deploy args...>"""
import os, sys
lib, what, arg = sys.argv[1:4]
rest = sys.argv[sys.argv.index("--") + 1:]
sys.path.insert(0, lib)
import config_deploy as cd
live = rest[2]
real_rename, real_link = os.rename, os.link
state = {"done": False}
def rename(src, dst, **kw):
    if not state["done"] and dst == "a.sh" and str(src).startswith(".config-pull."):
        state["done"] = True
        if what == "inplace":            # an editor writes INTO the old file just before it is displaced
            with open(os.path.join(live, "hooks", "a.sh"), "w") as f: f.write(arg + "\n")
        elif what == "swap-parent":      # the parent directory is replaced by a symlink to another directory
            os.rename(os.path.join(live, "hooks"), os.path.join(live, "hooks.moved"))
            os.symlink(arg, os.path.join(live, "hooks"))
    return real_rename(src, dst, **kw)
def link(src, dst, **kw):
    if what == "appear" and dst == "c.sh" and not state["done"]:
        state["done"] = True             # the owner creates the file just before we would publish ours
        with open(os.path.join(live, "hooks", "c.sh"), "w") as f: f.write(arg + "\n")
    if what == "no-witness" and str(dst).endswith("/hooks/a.sh"):
        raise OSError(18, "Invalid cross-device link")     # the backup dir is on another filesystem
    return real_link(src, dst, **kw)
os.rename, os.link = rename, link
BIG = 32 << 20                           # exec-big / exec-grow: a sparse replacement, 32 MiB of holes
if what in ("exec-swap", "exec-swap-file", "exec-big", "exec-grow", "exec-same", "exec-grow-match"):   # after the bytes were read as current, the leaf is replaced
    real_read = cd.Deployer.read_at
    def read_at(dfd, name):
        data = real_read(dfd, name)
        if name == "a.sh" and not state["done"] and isinstance(data, bytes):
            state["done"] = True
            state["want"] = len(data)
            os.rename(os.path.join(live, "hooks", "a.sh"), os.path.join(live, "hooks", "a.sh.aside"))
            if what == "exec-swap":            # ...by a symlink
                os.symlink(arg, os.path.join(live, "hooks", "a.sh"))
            elif what == "exec-swap-file":     # ...by ANOTHER regular file, mode 644 (#267: its bytes were never judged)
                with open(os.path.join(live, "hooks", "a.sh"), "w") as f: f.write(arg + "\n")
                os.chmod(os.path.join(live, "hooks", "a.sh"), 0o644)
            elif what == "exec-grow-match":    # ...by the SAME bytes plus one, mode 644; fstat will report the judged size
                with open(os.path.join(live, "hooks", "a.sh"), "wb") as f: f.write(data + b"X")   # (xreview 507 r2 #1)
                os.chmod(os.path.join(live, "hooks", "a.sh"), 0o644)
                state["ino"] = os.stat(os.path.join(live, "hooks", "a.sh")).st_ino
            elif what == "exec-same":          # ...by another regular file of the SAME size, other bytes, mode 644:
                other = bytes(b ^ 0x01 for b in data)   # every byte differs, the length does not (507: the hash compare)
                with open(os.path.join(live, "hooks", "a.sh"), "wb") as f: f.write(other)
                os.chmod(os.path.join(live, "hooks", "a.sh"), 0o644)
            else:                              # ...by a LARGE regular file, mode 644 (xreview 507 r1 #1)
                with open(os.path.join(live, "hooks", "a.sh"), "w") as f: f.truncate(BIG)
                os.chmod(os.path.join(live, "hooks", "a.sh"), 0o644)
        return data
    cd.Deployer.read_at = staticmethod(read_at)
if what in ("exec-big", "exec-grow", "exec-grow-match"):    # count every byte read after the swap; arg is the file the count goes to
    real_pread, real_fstat = os.pread, os.fstat
    def pread(fd, n, off):
        b = real_pread(fd, n, off)
        if state["done"]:
            state["read"] = state.get("read", 0) + len(b)
        return b
    def fstat(fd):
        st = real_fstat(fd)
        if what == "exec-grow" and state["done"] and st.st_size == BIG:   # it had the expected size when looked at,
            t = list(st); t[6] = state["want"]                              # and grew after (st_size is field 6)
            return os.stat_result(t)
        if what == "exec-grow-match" and st.st_ino == state.get("ino"):    # the judged bytes plus one, seen at the judged size
            t = list(st); t[6] = state["want"]
            return os.stat_result(t)
        return st
    os.pread, os.fstat = pread, fstat
    import atexit
    atexit.register(lambda: open(arg, "w").write("%d\n" % state.get("read", 0)))
if what == "exec-append":                # a.sh is current, not executable: a byte is appended right after the
    real_pread3, real_fstat3 = os.pread, os.fstat                        # verification read hit EOF, before the mode is set
    ino3 = os.stat(os.path.join(live, "hooks", "a.sh")).st_ino
    def pread(fd, n, off):
        b = real_pread3(fd, n, off)
        if not state["done"] and not b and real_fstat3(fd).st_ino == ino3:
            state["done"] = True
            with open(os.path.join(live, "hooks", "a.sh"), "ab") as f: f.write(b"X")
        return b
    os.pread = pread
if what == "exec-lose":                  # xreview 507 r2 #4: a.sh is current AND executable; during ensure_exec's
    real_pread2, real_fstat2 = os.pread, os.fstat                        # verification read it loses its exec bit
    ino = os.stat(os.path.join(live, "hooks", "a.sh")).st_ino
    def pread(fd, n, off):
        if not state["done"] and real_fstat2(fd).st_ino == ino:
            state["done"] = True
            os.chmod(os.path.join(live, "hooks", "a.sh"), 0o644)
        return real_pread2(fd, n, off)
    os.pread = pread
sys.exit(cd.main(rest))
PY
core() { python3 -I "$TMP/drv.py" "$ROOT/scripts/lib" "$1" "$2" -- "$stdir/repo.git" "$HEADSHA" "$C" "$TMP/bk-$1" "projects/"; }

# an editor writing INTO the file while it is being replaced gets its bytes back; no fixed recovery name is used
echo v1 > "$C/hooks/a.sh"; echo sentinel > "$C/hooks/a.sh.config-pull-edit"; echo outside > "$TMP/outside.txt"; ln -s "$TMP/outside.txt" "$C/hooks/a.sh.recover"
out=$(core inplace "written in place mid-replace")
grep -q "displaced=1" <<< "$out" && [ "$(cat "$TMP/bk-inplace/hooks/a.sh")" = "written in place mid-replace" ] && ok "an in-place write landing during the replace is detected; its bytes are kept in the backup dir" || bad "in-place race: $out / $(cat "$TMP/bk-inplace/hooks/a.sh" 2>&1)"
[ "$(cat "$C/hooks/a.sh")" = v3 ] && ok "nothing is put back automatically (a second rename could displace something newer)" || bad "live after displacement: $(cat "$C/hooks/a.sh")"
[ "$(cat "$C/hooks/a.sh.config-pull-edit")" = sentinel ] && [ "$(cat "$TMP/outside.txt")" = outside ] && ok "neighbour files and symlinks with fixed-looking names are untouched" || bad "a neighbour was clobbered"
rm -f "$C/hooks/a.sh.config-pull-edit" "$C/hooks/a.sh.recover"
# no hard-link witness (backup dir on another filesystem): the file is NOT replaced, even though its bytes are an old version
echo v1 > "$C/hooks/a.sh"
out=$(core no-witness x)
[ "$(cat "$C/hooks/a.sh")" = v1 ] && grep -q "updated=0 edits=1" <<< "$out" && ok "no witness link possible: the file is left alone and counted (never a copy as stand-in)" || bad "no-witness: '$(cat "$C/hooks/a.sh")' / $out"
# the parent directory swapped for a symlink just before the rename: nothing lands in the other directory
mkdir -p "$TMP/otherdir"; echo "other dir's own a.sh" > "$TMP/otherdir/a.sh"; echo v1 > "$C/hooks/a.sh"
out=$(core swap-parent "$TMP/otherdir")
[ "$(cat "$TMP/otherdir/a.sh")" = "other dir's own a.sh" ] && [ -z "$(find "$TMP/otherdir" -name '.config-pull.*')" ] && ok "a parent swapped for a symlink mid-pass cannot redirect the write: the other directory is untouched" || bad "parent swap wrote outside: $(cat "$TMP/otherdir/a.sh")"
[ "$(cat "$C/hooks.moved/a.sh")" = v3 ] && ok "the write went to the directory that was pinned (now renamed aside)" || bad "pinned dir content: $(cat "$C/hooks.moved/a.sh" 2>&1)"
rm -f "$C/hooks"; mv "$C/hooks.moved" "$C/hooks"
# a file that appears where an absent one is being created is not replaced
rm -f "$C/hooks/c.sh"
out=$(core appear "appeared just now"); [ "$(cat "$C/hooks/c.sh")" = "appeared just now" ] && ok "a file appearing at an absent path during the pass is kept (no-replace publish)" || bad "appearing file replaced: $out"
# the exec bit is set through a no-follow descriptor: a symlink swapped in at the leaf is not chmod-ed through
echo target > "$TMP/chmod-target.txt"; chmod 600 "$TMP/chmod-target.txt"; mv "$C/hooks/a.sh" "$C/hooks/a.sh.real"; ln -s "$TMP/chmod-target.txt" "$C/hooks/a.sh"
bash "$CP" >/dev/null; [ "$(stat -c %a "$TMP/chmod-target.txt")" = 600 ] && ok "a symlink at an executable tracked path: its target's mode is never changed" || bad "chmod followed a symlink: $(stat -c %a "$TMP/chmod-target.txt")"
rm -f "$C/hooks/a.sh"; mv "$C/hooks/a.sh.real" "$C/hooks/a.sh"; chmod 644 "$C/hooks/a.sh"; bash "$CP" >/dev/null
[ -x "$C/hooks/a.sh" ] && ok "a current file that lost its exec bit gets it back" || bad "exec bit not restored"
# the RACE: the file is read as current but not executable, then the leaf is swapped for a symlink before the mode is set.
# The count is EXACT (#267): the edits a plain pass finds in this tree right now (c.sh from the `appear` case among
# them), plus the swapped leaf. A pass with no race measures the baseline first; it also sets a.sh's exec bit, so the
# bit is taken off again before the race.
HEADSHA=$(git --git-dir="$stdir/repo.git" rev-parse refs/remotes/origin/main)
edits_of() { sed -n 's/.* edits=\([0-9]*\) .*/\1/p' <<< "$1"; }
chmod 644 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 644 "$C/hooks/a.sh"
[[ "$e0" =~ ^[0-9]+$ ]] && ok "race baseline: a pass with no race reads $e0 local edits" || bad "race baseline unreadable: '$e0'"
echo t > "$TMP/chmod-race.txt"; chmod 600 "$TMP/chmod-race.txt"
out=$(core exec-swap "$TMP/chmod-race.txt")
[ "$(stat -c %a "$TMP/chmod-race.txt")" = 600 ] && [ "$(edits_of "$out")" = $((e0 + 1)) ] && ok "a leaf swapped for a symlink between the read and the mode change: the target's mode is untouched and it is counted" || bad "exec race: mode $(stat -c %a "$TMP/chmod-race.txt") / $out"
rm -f "$C/hooks/a.sh"; mv "$C/hooks/a.sh.aside" "$C/hooks/a.sh"; bash "$CP" >/dev/null
# #267: the leaf swapped for ANOTHER REGULAR FILE between the read and the mode change: its bytes were never judged,
# so it is not made executable, it keeps its bytes, and it is counted (exactly one more edit than the baseline)
chmod 644 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 644 "$C/hooks/a.sh"
out=$(core exec-swap-file "not the repo's bytes")
[ "$(stat -c %a "$C/hooks/a.sh")" = 644 ] && [ "$(cat "$C/hooks/a.sh")" = "not the repo's bytes" ] && [ "$(edits_of "$out")" = $((e0 + 1)) ] \
  && ok "#267: a leaf swapped for another regular file between the read and the mode change is NOT made executable, keeps its bytes, and is counted ($e0 + 1)" \
  || bad "#267 regular-file swap: mode $(stat -c %a "$C/hooks/a.sh") bytes '$(cat "$C/hooks/a.sh")' edits $(edits_of "$out") (baseline $e0) / $out"
rm -f "$C/hooks/a.sh"; mv "$C/hooks/a.sh.aside" "$C/hooks/a.sh"; bash "$CP" >/dev/null
# xreview 507 r1 #1: the verification read is bounded by the size of the bytes judged current (3 here). A LARGE
# replacement (32 MiB sparse) is refused on its size, and one that grows after fstat (faked: fstat reports the expected
# size) is refused after at most size + 1 bytes; neither is made executable, both are counted
for w in exec-big exec-grow; do
  chmod 644 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 644 "$C/hooks/a.sh"
  out=$(core "$w" "$TMP/read-$w")
  cap=4; [ "$w" = exec-big ] && cap=0     # a size other than the judged one is refused on fstat, before any read
  [ "$(stat -c %a "$C/hooks/a.sh")" = 644 ] && [ "$(edits_of "$out")" = $((e0 + 1)) ] && [ "$(cat "$TMP/read-$w")" -le "$cap" ] \
    && ok "507 r1 #1 $w: the large replacement is NOT made executable, is counted, and at most $cap bytes of it are read ($(cat "$TMP/read-$w"))" \
    || bad "507 r1 #1 $w: mode $(stat -c %a "$C/hooks/a.sh") edits $(edits_of "$out") (baseline $e0) bytes read $(cat "$TMP/read-$w" 2>&1) / $out"
  rm -f "$C/hooks/a.sh"; mv "$C/hooks/a.sh.aside" "$C/hooks/a.sh"; bash "$CP" >/dev/null
done
# xreview 507 mutants: a replacement of the SAME size as the judged bytes passes the fstat size check and the read cap;
# only the hash compare refuses it. It is not made executable, keeps its bytes, and is counted (exactly baseline + 1).
# (The mutant "the loop reads to EOF", `while off <= size` -> `while True`, is equivalent for the bytes read and the
# verdict, apart from one extra zero-length pread (xreview 507 r2 #3), and has no case: each pread
# asks for min(1 MiB, size + 1 - off) bytes, so at off == size + 1 the next call asks for 0 bytes, gets b"" and
# breaks; the bytes read are the same and only one zero-length call is added.)
chmod 644 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 644 "$C/hooks/a.sh"; before=$(od -An -tx1 "$C/hooks/a.sh")
out=$(core exec-same x)
[ "$(stat -c %a "$C/hooks/a.sh")" = 644 ] && [ "$(stat -c %s "$C/hooks/a.sh.aside")" = "$(stat -c %s "$C/hooks/a.sh")" ] \
  && [ "$(od -An -tx1 "$C/hooks/a.sh")" != "$before" ] && [ "$(edits_of "$out")" = $((e0 + 1)) ] \
  && ok "507 same size: a leaf swapped for other bytes of the judged size is NOT made executable, keeps its bytes, and is counted ($e0 + 1)" \
  || bad "507 same size: mode $(stat -c %a "$C/hooks/a.sh") sizes $(stat -c %s "$C/hooks/a.sh.aside" "$C/hooks/a.sh" 2>&1 | tr '\n' ' ')edits $(edits_of "$out") (baseline $e0) / $out"
rm -f "$C/hooks/a.sh"; mv "$C/hooks/a.sh.aside" "$C/hooks/a.sh"; bash "$CP" >/dev/null
# xreview 507 r2 #1: the judged bytes followed by ONE extra byte, seen by fstat at the judged size: only the size + 1 read
# refuses it (reading exactly size bytes would match the blob). Not made executable, keeps its bytes, counted.
chmod 644 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 644 "$C/hooks/a.sh"
out=$(core exec-grow-match "$TMP/read-grow-match")
gsz=$(stat -c %s "$C/hooks/a.sh.aside"); gsz=$((gsz + 1))
[ "$(stat -c %a "$C/hooks/a.sh")" = 644 ] && [ "$(stat -c %s "$C/hooks/a.sh")" = "$gsz" ] \
  && [ "$(edits_of "$out")" = $((e0 + 1)) ] && [ "$(cat "$TMP/read-grow-match")" = "$gsz" ] \
  && ok "507 r2 #1: the judged bytes plus one, at the judged size by fstat, are NOT made executable and are counted ($e0 + 1; $gsz bytes read)" \
  || bad "507 r2 #1 grow-match: mode $(stat -c %a "$C/hooks/a.sh") edits $(edits_of "$out") (baseline $e0) read $(cat "$TMP/read-grow-match" 2>&1) / $out"
rm -f "$C/hooks/a.sh"; mv "$C/hooks/a.sh.aside" "$C/hooks/a.sh"; bash "$CP" >/dev/null
# xreview 507 r2 #4: a current, executable file that loses its exec bit DURING the verification read is executable
# afterwards (the mode is read again after the read, not taken from the fstat before it), and nothing is counted
chmod 755 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 755 "$C/hooks/a.sh"
out=$(core exec-lose x)
[ "$(stat -c %a "$C/hooks/a.sh")" = 755 ] && [ "$(edits_of "$out")" = "$e0" ] \
  && ok "507 r2 #4: an executable file that loses its exec bit during the verification read is executable afterwards, not counted" \
  || bad "507 r2 #4 exec-lose: mode $(stat -c %a "$C/hooks/a.sh") edits $(edits_of "$out") (baseline $e0) / $out"
bash "$CP" >/dev/null
# the second fstat also refuses a file whose size changed after the verification read (a write into the same inode
# between the read and the mode change, landing as growth): not made executable, keeps its bytes, counted
chmod 644 "$C/hooks/a.sh"; e0=$(edits_of "$(core none x)"); chmod 644 "$C/hooks/a.sh"; asz=$(stat -c %s "$C/hooks/a.sh")
out=$(core exec-append x)
[ "$(stat -c %a "$C/hooks/a.sh")" = 644 ] && [ "$(stat -c %s "$C/hooks/a.sh")" = $((asz + 1)) ] && [ "$(edits_of "$out")" = $((e0 + 1)) ] \
  && ok "507 r2 #4: a file that grows after the verification read, before the mode change, is NOT made executable and is counted ($e0 + 1)" \
  || bad "507 r2 #4 exec-append: mode $(stat -c %a "$C/hooks/a.sh") size $(stat -c %s "$C/hooks/a.sh") (was $asz) edits $(edits_of "$out") (baseline $e0) / $out"
git -C "$TMP/w" show HEAD:hooks/a.sh > "$C/hooks/a.sh"; bash "$CP" >/dev/null
# xreview 507 r2 #5: ensure_exec on its own descriptor, a matching file over 1 MiB: positive short reads still pass it;
# a truncation mid-read and an InterruptedError that escapes pread both refuse it (False, mode unchanged)
cat > "$TMP/unit.py" <<'PY'
import os, sys, stat
lib, d = sys.argv[1:3]
sys.path.insert(0, lib)
import config_deploy as cd
data = bytes((i * 131 + 7) & 0xff for i in range((5 << 19) + 123))   # 2.5 MiB + 123, not a multiple of the 1 MiB chunk
blob, real_pread = cd.blob_id(data), os.pread
def fresh(name):
    p = os.path.join(d, name)
    with open(p, "wb") as f: f.write(data)
    os.chmod(p, 0o644)
    return p
dfd = os.open(d, os.O_RDONLY | os.O_DIRECTORY)
def run(name, pread):
    p = fresh(name); os.pread = pread
    try:
        r = cd.Deployer.ensure_exec(dfd, name, blob, len(data))
    except BaseException as e:
        r = "raised-%s" % type(e).__name__
    finally:
        os.pread = real_pread
    return r, oct(stat.S_IMODE(os.stat(p).st_mode))
calls = {"n": 0}
def short(fd, n, off):                    # every read returns fewer bytes than asked (positive, never 0 before EOF)
    calls["n"] += 1
    return real_pread(fd, min(n, 7001), off)
def trunc(fd, n, off):                    # the file is cut to half after the first read
    b = real_pread(fd, n, off)
    if off == 0:
        os.truncate(os.path.join(d, "t"), len(data) // 2)
    return b
def eintr(fd, n, off):                    # the second read raises InterruptedError
    if off > 0:
        raise InterruptedError(4, "Interrupted system call")
    return real_pread(fd, n, off)
r = run("s", short); print("short %s %s calls=%d" % (r[0], r[1], calls["n"]))
r = run("t", trunc); print("trunc %s %s" % r)
r = run("e", eintr); print("eintr %s %s" % r)
PY
mkdir -p "$TMP/unit"; u=$(python3 -I "$TMP/unit.py" "$ROOT/scripts/lib" "$TMP/unit" 2>&1)
grep -qE '^short True 0o755 calls=[0-9]{3,}$' <<< "$u" && ok "507 r2 #5: a matching 2.5 MiB file read in short pieces (7001 bytes each) is made executable" || bad "507 r2 #5 short reads: $(grep '^short' <<< "$u")"
grep -qx 'trunc False 0o644' <<< "$u" && ok "507 r2 #5: a file truncated mid-read is refused and not made executable" || bad "507 r2 #5 truncation: $(grep '^trunc' <<< "$u")"
grep -qx 'eintr False 0o644' <<< "$u" && ok "507 r2 #5: an InterruptedError escaping pread refuses (False), never raises, never makes executable" || bad "507 r2 #5 eintr: $(grep '^eintr' <<< "$u") $u"
# tracked entries the job does not handle are never hidden behind an ok
ln -s a.sh "$TMP/w/hooks/link.sh"; q -C "$TMP/w" add hooks/link.sh; q -C "$TMP/w" commit -m symlink; q -C "$TMP/w" push origin main
out=$(bash "$CP"); case "$out" in "CHECK config-pull warn · "*" local edits left alone, 1 tracked entries not handled (symlinks or odd names) · "*) ok "a tracked symlink: warn naming the unhandled entry, never 'all current'" ;; *) bad "tracked symlink: '$out'" ;; esac
[ ! -e "$C/hooks/link.sh" ] && [ ! -L "$C/hooks/link.sh" ] && ok "and the symlink is not created in the live dir" || bad "tracked symlink was written"
# a tracked symlink already in place with exactly the recorded target is current (read only: nothing is written)
ln -s a.sh "$C/hooks/link.sh"; ino=$(stat -c %i "$C/hooks/link.sh"); asum=$(sha256sum < "$C/hooks/a.sh")
out=$(bash "$CP"); case "$out" in *"not handled"*) bad "symlink in place: '$out'" ;; "CHECK config-pull "*", 0 files updated"*) ok "a tracked symlink in place as recorded: counted current, no entry left unhandled" ;; *) bad "symlink in place: '$out'" ;; esac
# exact counts from the core: with the link in place it is one more 'total' and one fewer 'skipped' than without it
lhead=$(git --git-dir="$stdir/repo.git" rev-parse refs/remotes/origin/main)
res() { python3 -I "$ROOT/scripts/lib/config_deploy.py" "$stdir/repo.git" "$lhead" "$C" "$TMP/bk-count-$1" "projects/"; }
with=$(res with); mv "$C/hooks/link.sh" "$TMP/link.aside"; without=$(res without); mv "$TMP/link.aside" "$C/hooks/link.sh"
tw=$(sed -n 's/.*total=\([0-9]*\).*/\1/p' <<< "$with"); sw=$(sed -n 's/.*skipped=\([0-9]*\).*/\1/p' <<< "$with")
to=$(sed -n 's/.*total=\([0-9]*\).*/\1/p' <<< "$without"); so=$(sed -n 's/.*skipped=\([0-9]*\).*/\1/p' <<< "$without")
[ -n "$tw" ] && [ -n "$to" ] && [ "$tw" -eq $((to + 1)) ] && [ "$sw" -eq $((so - 1)) ] && [ "$sw" -eq 0 ] && ok "the link in place adds exactly one to total and removes it from skipped ($with)" || bad "counts: with='$with' without='$without'"
[ "$(readlink "$C/hooks/link.sh")" = a.sh ] && [ "$(stat -c %i "$C/hooks/link.sh")" = "$ino" ] && [ "$(sha256sum < "$C/hooks/a.sh")" = "$asum" ] && ok "and neither the link nor its target was rewritten" || bad "symlink in place was rewritten"
# a different target, or a regular file at that path: still not handled, and left exactly as it is
rm "$C/hooks/link.sh"; ln -s b.sh "$C/hooks/link.sh"
out=$(bash "$CP"); case "$out" in "CHECK config-pull warn · "*"1 tracked entries not handled"*) [ "$(readlink "$C/hooks/link.sh")" = b.sh ] && ok "a symlink with another target: not handled, left pointing where it did" || bad "other target retargeted" ;; *) bad "other target: '$out'" ;; esac
rm "$C/hooks/link.sh"; echo "a file, not a link" > "$C/hooks/link.sh"
out=$(bash "$CP"); case "$out" in "CHECK config-pull warn · "*"1 tracked entries not handled"*) [ "$(cat "$C/hooks/link.sh")" = "a file, not a link" ] && [ ! -L "$C/hooks/link.sh" ] && ok "a regular file where a link is tracked: not handled, the file is kept" || bad "file at link path changed" ;; *) bad "file at link path: '$out'" ;; esac
rm "$C/hooks/link.sh"; ln -s a.sh "$C/hooks/link.sh"
# the right link behind a symlinked directory is not current: no component on the way is followed or created
mkdir -p "$TMP/w/deep"; ln -s ../hooks/a.sh "$TMP/w/deep/l.sh"; q -C "$TMP/w" add deep/l.sh; q -C "$TMP/w" commit -m deeplink; q -C "$TMP/w" push origin main
mkdir -p "$TMP/deepreal"; ln -s ../hooks/a.sh "$TMP/deepreal/l.sh"; ln -s "$TMP/deepreal" "$C/deep"
out=$(bash "$CP"); case "$out" in "CHECK config-pull warn · "*"1 tracked entries not handled"*) ok "the recorded link behind a symlinked directory: not handled" ;; *) bad "link behind a linked dir: '$out'" ;; esac
rm "$C/deep"; out=$(bash "$CP"); case "$out" in "CHECK config-pull warn · "*"1 tracked entries not handled"*) [ ! -e "$C/deep" ] && [ ! -L "$C/deep" ] && ok "an absent directory on the way is not created for a link" || bad "deep/ was created" ;; *) bad "absent deep dir: '$out'" ;; esac
q -C "$TMP/w" rm -q deep/l.sh; q -C "$TMP/w" commit -m nodeeplink; q -C "$TMP/w" push origin main
rm -f "$C/hooks/link.sh"
q -C "$TMP/w" rm -q hooks/link.sh; q -C "$TMP/w" commit -m nosymlink; q -C "$TMP/w" push origin main; bash "$CP" >/dev/null
# a displaced edit turns the whole line to fail, naming where the bytes are
mkdir -p "$TMP/fakeroot/scripts/lib"; cp "$ROOT/scripts/lib/check-line.sh" "$TMP/fakeroot/scripts/lib/"; cp "$CP" "$TMP/fakeroot/scripts/"
printf 'print("RESULT total=4 updated=1 edits=0 skipped=0 displaced=1")\n' > "$TMP/fakeroot/scripts/lib/config_deploy.py"
out=$(CLAUDE_PLUGIN_ROOT="$TMP/fakeroot" bash "$TMP/fakeroot/scripts/config-pull.sh")
case "$out" in "CHECK config-pull fail · 1 edits displaced during the update: their bytes are kept in "*"/backup/"*) ok "a displaced edit: fail, with the backup dir in the line" ;; *) bad "displaced line: '$out'" ;; esac
printf 'print("nothing useful")\n' > "$TMP/fakeroot/scripts/lib/config_deploy.py"
out=$(CLAUDE_PLUGIN_ROOT="$TMP/fakeroot" bash "$TMP/fakeroot/scripts/config-pull.sh")
case "$out" in "CHECK config-pull fail · the deploy pass gave no result line · "*) ok "no RESULT line from the core: fail, never a count" ;; *) bad "missing RESULT: '$out'" ;; esac
# lexicon-fresh runs after the line went out (Flow 65d4a886): a TERM that reaches config-pull while it runs (the unit's
# 5 min cap, a shutdown) must not rewrite that line to fail (review r1 on #742: the stop trap was still armed)
printf 'print("RESULT total=4 updated=0 edits=0 skipped=0 displaced=0")\n' > "$TMP/fakeroot/scripts/lib/config_deploy.py"
printf '#!/usr/bin/env bash\ncp=$(ps -o ppid= -p "$PPID" | tr -d " "); kill -TERM "$cp"; sleep 3\n' > "$TMP/fakeroot/scripts/lexicon-fresh.sh"
CLAUDE_PLUGIN_ROOT="$TMP/fakeroot" bash "$TMP/fakeroot/scripts/config-pull.sh" >/dev/null 2>&1
case "$(cat "$DREAMTEAM_CHECKS_DIR/config-pull.line")" in "CHECK config-pull ok · "*) ok "a TERM during lexicon-fresh leaves config-pull's ok line as it was" ;; *) bad "TERM during lexicon-fresh: '$(cat "$DREAMTEAM_CHECKS_DIR/config-pull.line")'" ;; esac
grep -q 'left=$((270 - SECONDS))' "$CP" && grep -q 'timeout "$left" bash "$ROOT/scripts/lexicon-fresh.sh"' "$CP" && ok "lexicon-fresh is capped at what is left of the unit's 5 min (270 s less config-pull's own time)" || bad "no budget cap on lexicon-fresh"
rm -f "$TMP/fakeroot/scripts/lexicon-fresh.sh"

# a long history: the matching old version is found although it is far from the end of git's output
for i in $(seq 1 60); do echo "rev $i" > "$TMP/w/hooks/long.sh"; q -C "$TMP/w" add hooks/long.sh; q -C "$TMP/w" commit -m "long $i"; done; q -C "$TMP/w" push origin main
echo "rev 2" > "$C/hooks/long.sh"; out=$(bash "$CP")
[ "$(cat "$C/hooks/long.sh")" = "rev 60" ] && ok "an old version deep in a 60-commit history is recognised and replaced" || bad "long history: $(cat "$C/hooks/long.sh") / $out"
[ -z "$(find "$C" -name '.config-pull.*')" ] && ok "no temp file is left in the live dir" || bad "temp files left: $(find "$C" -name '.config-pull.*' | head -2)"
rm -f "$C/hooks/c.sh"; bash "$CP" >/dev/null

# unknown is never ok
stdir=$(dirname "$(find "$XDG_STATE_HOME/dreamteam/config-pull" -maxdepth 2 -name repo.git)")
git --git-dir="$stdir/repo.git" remote set-url origin "$TMP/nowhere.git"
out=$(bash "$CP"); case "$out" in "CHECK config-pull fail · fetch did not work · "*) ok "origin unreachable: fail" ;; *) bad "unreachable origin: '$out'" ;; esac
git --git-dir="$stdir/repo.git" remote set-url origin "$TMP/origin.git"
printf 'no;such\n' > "$stdir/branch"
out=$(bash "$CP"); case "$out" in "CHECK config-pull fail · the recorded branch name is not valid · "*) ok "a tampered branch file: fail" ;; *) bad "bad branch file: '$out'" ;; esac
printf 'main\n' > "$stdir/branch"
out=$(CONFIG_PULL_DIR="$TMP/absentdir" bash "$CP"); case "$out" in "CHECK config-pull fail · "*"is not a directory · "*) ok "live dir absent: fail" ;; *) bad "absent live dir: '$out'" ;; esac
out=$(CONFIG_PULL_DIR="relative" bash "$CP"); case "$out" in "CHECK config-pull fail · CONFIG_PULL_DIR is not absolute · "*) ok "relative dir: fail" ;; *) bad "relative dir: '$out'" ;; esac
( exec 9>> "$stdir/lock"; flock -n 9 || exit 9; cp "$LINE" "$TMP/l.before"; bash "$CP" 9>&- >/dev/null 2>&1; echo $? > "$TMP/rc" )
[ "$(cat "$TMP/rc")" = 75 ] && cmp -s "$LINE" "$TMP/l.before" && ok "lock held elsewhere: exit 75, line untouched" || bad "lock: rc=$(cat "$TMP/rc")"
rm -f "$stdir/lock"; ln -s "$TMP/locktarget" "$stdir/lock"
out=$(bash "$CP"); case "$out" in "CHECK config-pull fail · lock file is a symlink"*) [ ! -e "$TMP/locktarget" ] && ok "a symlinked lock is refused and its target never created" || bad "lock target created" ;; *) bad "symlink lock: '$out'" ;; esac
rm -f "$stdir/lock"
bash "$CP" extra >/dev/null 2>&1; [ $? = 22 ] && ok "an unknown argument: exit 22" || bad "argument rc"
out=$(DREAMTEAM_CHECK_HOST=Katana bash "$CP"); case "$out" in "CHECK config-pull-katana ok · "*) ok "off familiar the name carries the host" ;; *) bad "host suffix: '$out'" ;; esac

# ================= transcripts-push ============================================================================
SRC="$TMP/src"; SHARE="$TMP/share"; DEST="$SHARE/transcripts/hostA"; mkdir -p "$SRC/projA/sess1/subagents" "$SRC/projA/memory" "$SRC/projB" "$SHARE"
printf '#!/bin/sh\n[ -e "%s/unmounted" ] && exit 1\nexit 0\n' "$TMP" > "$TMP/mp"; chmod +x "$TMP/mp"
export TRANSCRIPTS_SRC="$SRC" TRANSCRIPTS_MOUNT="$SHARE" TRANSCRIPTS_MOUNTPOINT_CMD="$TMP/mp"
# the quiet period (a transcript changed in the last 120 s is left for the next pass) is off for the cases that
# write a file and push it at once; it has its own cases in the ruling block
export TRANSCRIPTS_QUIET_S=0
# the free-space floor is off (0) for every case that is not about it: the fixture share lives under the suite's temp
# dir, so with the shipped default (15 GB) the result depended on the HOST's temp filesystem (issue #311: familiar's
# /tmp is a 512 MB tmpfs, seven unrelated cases failed there). The floor's own cases set it themselves, and the shipped
# default is pinned below against a stub df, never against the host's real free space.
export TRANSCRIPTS_MIN_FREE_GB=0
ST="$XDG_STATE_HOME/dreamteam"
echo old > "$SRC/projA/old.jsonl"; touch -d '2 hours ago' "$SRC/projA/old.jsonl"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · not initialised (run --init <dest> once) · "*) ok "before --init: fail, nothing sent" ;; *) bad "uninitialised: '$out'" ;; esac
for bad_dest in "relative/dir" "/a b" "-x:/abs" "host:relative" "/srv/../etc" "host:/a/../b" "/a//b" "/a/./b"; do
  bash "$TP" --init "$bad_dest" >/dev/null 2>&1; [ $? = 22 ] && ok "--init refuses '$bad_dest'" || bad "--init accepted '$bad_dest'"
done
# state paths are never followed or replaced
ln -s "$TMP/cut-target" "$ST/transcripts-push.cut"
bash "$TP" --init "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$TMP/cut-target" ] && [ ! -e "$ST/transcripts-push.dest" ] && ok "a dangling symlink at the cut path: --init refuses, creates neither its target nor the dest file" || bad "cut symlink: rc=$rc"
rm -f "$ST/transcripts-push.cut"; echo sentinel > "$TMP/dest-target"; ln -s "$TMP/dest-target" "$ST/transcripts-push.dest"
bash "$TP" --init "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" = 22 ] && [ "$(cat "$TMP/dest-target")" = sentinel ] && ok "a symlink at the dest path: --init refuses and its target is untouched" || bad "dest symlink: rc=$rc"
rm -f "$ST/transcripts-push.dest"
( exec 9>> "$ST/transcripts-push.lock"; flock -n 9 || exit 9; bash "$TP" --init "$DEST" 9>&- >/dev/null 2>&1; echo $? > "$TMP/rc" )
[ "$(cat "$TMP/rc")" = 75 ] && [ ! -e "$ST/transcripts-push.cut" ] && ok "--init takes the same lock as a pass (held elsewhere: exit 75, nothing written)" || bad "init lock rc=$(cat "$TMP/rc")"
# a file that APPEARS at the dest path after the check is neither replaced nor removed
mkdir -p "$TMP/racebin"; REALMKTEMP="$(command -v mktemp)"
printf '#!/bin/sh\ncase "$*" in *transcripts-push.new*) [ -e "%s/transcripts-push.dest" ] || echo foreign > "%s/transcripts-push.dest" ;; esac\nexec "%s" "$@"\n' "$ST" "$ST" "$REALMKTEMP" > "$TMP/racebin/mktemp"; chmod +x "$TMP/racebin/mktemp"
PATH="$TMP/racebin:$PATH" bash "$TP" --init "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$ST/transcripts-push.dest")" = foreign ] && [ ! -e "$ST/transcripts-push.cut" ] && ok "a dest file appearing mid-init survives untouched; no cut is set" || bad "mid-init file: rc=$rc dest=$(cat "$ST/transcripts-push.dest" 2>&1)"
rm -f "$ST/transcripts-push.dest"
# a cut that cannot be created: the dest file (possibly someone else's by now) is NOT removed
printf '#!/bin/sh\ncase "$*" in *transcripts-push.new*) if [ -e "%s/transcripts-push.dest" ]; then echo "replaced by another" > "%s/transcripts-push.dest"; mkdir -p "%s/transcripts-push.cut"; fi ;; esac\nexec "%s" "$@"\n' "$ST" "$ST" "$ST" "$REALMKTEMP" > "$TMP/racebin/mktemp"
PATH="$TMP/racebin:$PATH" bash "$TP" --init "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$ST/transcripts-push.dest")" = "replaced by another" ] && [ -d "$ST/transcripts-push.cut" ] && ok "cut blocked after the dest was published and replaced: both foreign paths survive" || bad "rollback: rc=$rc dest=$(cat "$ST/transcripts-push.dest" 2>&1)"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · not initialised"*) ok "a destination without a cut is 'not initialised' to a pass" ;; *) bad "partial init: '$out'" ;; esac
rm -f "$ST/transcripts-push.dest"; rmdir "$ST/transcripts-push.cut"
# the two settings that reach rsync are absolute plain paths
mkdir -p "$TMP/host:"; ( cd "$TMP" && TRANSCRIPTS_SRC="host:/data" bash "$TP" --init "$DEST" >/dev/null 2>&1 ); [ $? = 22 ] && ok "a relative source that rsync would read as remote (host:/data) is refused" || bad "colon source"
out=$(TRANSCRIPTS_SRC="relative/src" bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_SRC or TRANSCRIPTS_SSH is not an absolute plain path · "*) ok "a relative source: fail on a pass" ;; *) bad "relative source: '$out'" ;; esac
mkdir -p "$TMP/bin with space"; printf '#!/bin/sh\nexit 0\n' > "$TMP/bin with space/ssh"; chmod +x "$TMP/bin with space/ssh"
out=$(TRANSCRIPTS_SSH="$TMP/bin with space/ssh" bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_SRC or TRANSCRIPTS_SSH is not an absolute plain path · "*) ok "an ssh path with a space (rsync would split it) is refused" ;; *) bad "spaced ssh: '$out'" ;; esac
TRANSCRIPTS_SSH="ssh -oProxyCommand=x" bash "$TP" --init "$DEST" >/dev/null 2>&1; [ $? = 22 ] && ok "an ssh setting carrying options is refused" || bad "ssh with options"

bash "$TP" --init "$DEST" >/dev/null; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$ST/transcripts-push.dest")" = "$DEST" ] && [ -f "$ST/transcripts-push.cut" ] && ok "--init records the destination and sets the cut" || bad "--init rc=$rc"
bash "$TP" --init "$DEST" >/dev/null 2>&1; [ $? = 22 ] && ok "a second --init is refused (the cut is not moved by accident)" || bad "second init"
sleep 1.1
echo new1 > "$SRC/projA/s1.jsonl"; echo sub > "$SRC/projA/sess1/subagents/agent.jsonl"; echo new2 > "$SRC/projB/s2.jsonl"
echo memory > "$SRC/projA/memory/MEMORY.md"; echo notes > "$SRC/projB/notes.txt"
out=$(bash "$TP"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "CHECK transcripts-push ok · 3 transcripts changed since the cut, all at $DEST (3 copied this pass) · every 10 min, owner Sen" ] && ok "3 new transcripts sent: ok line, exact shape" || bad "first pass: rc=$rc '$out'"
[ "$(cat "$DEST/projA/s1.jsonl")" = new1 ] && [ "$(cat "$DEST/projA/sess1/subagents/agent.jsonl")" = sub ] && [ "$(cat "$DEST/projB/s2.jsonl")" = new2 ] && ok "paths below the source are kept (a subagent file too)" || bad "copied files"
[ ! -e "$DEST/projA/old.jsonl" ] && ok "a transcript older than the cut is not sent" || bad "old transcript sent"
[ ! -e "$DEST/projA/memory" ] && [ ! -e "$DEST/projB/notes.txt" ] && ok "memory and non-jsonl files are not sent" || bad "non-transcript sent"
echo more >> "$SRC/projA/s1.jsonl"; bash "$TP" >/dev/null
[ "$(cat "$DEST/projA/s1.jsonl")" = "$(printf 'new1\nmore')" ] && ok "a transcript that grew is updated on the next pass" || bad "growth not copied"
echo extra > "$DEST/projB/only-at-dest.jsonl"; rm "$SRC/projB/s2.jsonl"; bash "$TP" >/dev/null
[ -f "$DEST/projB/only-at-dest.jsonl" ] && [ -f "$DEST/projB/s2.jsonl" ] && ok "nothing is ever removed at the destination" || bad "a destination file was removed"
# the share must really be the share
touch "$TMP/unmounted"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · $SHARE is not mounted · "*) ok "share not mounted: fail (files never land in a plain local dir)" ;; *) bad "unmounted share: '$out'" ;; esac
rm -f "$TMP/unmounted"
out=$(TRANSCRIPTS_MOUNT="$SHARE/" bash "$TP"); case "$out" in "CHECK transcripts-push ok · "*) ok "a trailing slash on the mount setting is the same mount" ;; *) bad "trailing-slash mount: '$out'" ;; esac
out=$(TRANSCRIPTS_MOUNT="" bash "$TP"); case "$out" in "CHECK transcripts-push fail · no share mount point configured for a local destination · "*) ok "no mount configured: a local destination is refused, not trusted" ;; *) bad "empty mount: '$out'" ;; esac
mkdir -p "$TMP/elsewhere"; printf '%s\n' "$TMP/elsewhere/t" > "$ST/transcripts-push.dest"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · destination $TMP/elsewhere/t is not under the share $SHARE · "*) [ ! -e "$TMP/elsewhere/t" ] && ok "a local destination outside the share: fail, nothing created there" || bad "outside dir created" ;; *) bad "outside share: '$out'" ;; esac
ln -s "$TMP/elsewhere" "$SHARE/escape"; printf '%s\n' "$SHARE/escape/t" > "$ST/transcripts-push.dest"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · destination $SHARE/escape/t is not under the share $SHARE · "*) [ ! -e "$TMP/elsewhere/t" ] && ok "a symlink inside the share that leads out of it: fail" || bad "escape dir created" ;; *) bad "symlink escape: '$out'" ;; esac
rm -f "$SHARE/escape"; printf '%s\n' "$DEST" > "$ST/transcripts-push.dest"
mv "$DEST" "$TMP/hostA.away"; chmod 555 "$SHARE/transcripts"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · destination $DEST unreachable or not writable · "*) ok "destination unreachable: fail, not ok" ;; *) [ "$(id -u)" = 0 ] && ok "unreachable destination: skipped as root" || bad "unreachable: '$out'" ;; esac
chmod 755 "$SHARE/transcripts"; mv "$TMP/hostA.away" "$DEST"
out=$(TRANSCRIPTS_SRC="$TMP/absent" bash "$TP"); case "$out" in "CHECK transcripts-push fail · source "*" unreadable or absent · "*) ok "source absent: fail" ;; *) bad "absent source: '$out'" ;; esac
mkdir -p "$TMP/bin"; printf '#!/bin/sh\nexit 12\n' > "$TMP/bin/rsync"; chmod +x "$TMP/bin/rsync"; echo z > "$SRC/projA/z.jsonl"
out=$(PATH="$TMP/bin:$PATH" bash "$TP"); case "$out" in "CHECK transcripts-push fail · FAILED: rsync exit 12 to $DEST: "*) ok "an rsync that does not work: fail with its exit code" ;; *) bad "rsync failure: '$out'" ;; esac
printf '#!/bin/sh\nexit 24\n' > "$TMP/bin/rsync"
out=$(PATH="$TMP/bin:$PATH" bash "$TP"); case "$out" in "CHECK transcripts-push warn · "*" listed for $DEST, some vanished mid-pass (next pass retries) · "*) ok "rsync 24 (a file vanished mid-pass) is a warn that says so, never 'all sent'" ;; *) bad "rsync 24: '$out'" ;; esac
printf 'bad dest\n' > "$ST/transcripts-push.dest"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · the recorded destination is not valid · "*) ok "a tampered destination file: fail" ;; *) bad "bad recorded dest: '$out'" ;; esac
# a remote destination is probed on every pass, also with nothing to send
printf 'far:/data/t\n' > "$ST/transcripts-push.dest"
printf '#!/bin/sh\necho "$*" >> "%s/ssh.log"\n[ -e "%s/remote.down" ] && exit 255\ncase "$*" in *" df -Pk "*) echo "Filesystem 1024-blocks Used Available Capacity Mounted"; echo "x 100 1 99999999 1%% /data" ;; esac\nexit 0\n' "$TMP" "$TMP" > "$TMP/bin/fakessh"; chmod +x "$TMP/bin/fakessh"
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +                 # nothing newer than the cut now
touch "$TMP/remote.down"
out=$(TRANSCRIPTS_SSH="$TMP/bin/fakessh" bash "$TP"); case "$out" in "CHECK transcripts-push fail · destination far:/data/t unreachable or not a writable directory · "*) ok "remote down with nothing to send: fail, not 'all sent'" ;; *) bad "remote down, empty list: '$out'" ;; esac
rm -f "$TMP/remote.down"
out=$(TRANSCRIPTS_SSH="$TMP/bin/fakessh" bash "$TP"); case "$out" in "CHECK transcripts-push ok · 0 transcripts changed since the cut, all at far:/data/t (0 copied this pass) · "*) ok "remote up with nothing to send: ok after a real probe" ;; *) bad "remote up, empty list: '$out'" ;; esac
grep -q -- "-- far test -d /data/t -a -w /data/t" "$TMP/ssh.log" && ok "the probe asks the remote for a writable directory" || bad "probe args: $(tail -1 "$TMP/ssh.log")"
# a pass stopped while the ssh probe hangs replaces the earlier ok with fail (the trap is set before any probe)
grep -q "^CHECK transcripts-push ok" "$TMP/checks/transcripts-push.line" || bad "precondition: an earlier ok line"
printf '#!/bin/sh\nsleep 60 & echo $! > "%s/probe.pid"; wait\n' "$TMP" > "$TMP/bin/hangssh"; chmod +x "$TMP/bin/hangssh"
TRANSCRIPTS_SSH="$TMP/bin/hangssh" bash "$TP" >/dev/null 2>&1 & tpid=$!
for i in 1 2 3 4 5 6 7 8 9 10; do [ -f "$TMP/probe.pid" ] && break; sleep 0.3; done
kill -TERM "$tpid" 2>/dev/null; wait "$tpid"
case "$(cat "$TMP/checks/transcripts-push.line")" in "CHECK transcripts-push fail · stopped before it finished (timeout or signal) · "*) ok "a pass stopped during a hanging ssh probe: the earlier ok is replaced by fail" ;; *) bad "TERM during probe: $(cat "$TMP/checks/transcripts-push.line")" ;; esac
[ -f "$TMP/probe.pid" ] && kill "$(cat "$TMP/probe.pid")" 2>/dev/null
printf '%s\n' "$DEST" > "$ST/transcripts-push.dest"
( exec 9>> "$ST/transcripts-push.lock"; flock -n 9 || exit 9; bash "$TP" 9>&- >/dev/null 2>&1; echo $? > "$TMP/rc" )
[ "$(cat "$TMP/rc")" = 75 ] && ok "lock held elsewhere: exit 75" || bad "transcripts lock rc=$(cat "$TMP/rc")"
rm -f "$ST/transcripts-push.lock"; ln -s "$TMP/tlock-target" "$ST/transcripts-push.lock"
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push fail · cannot take the lock"*) [ ! -e "$TMP/tlock-target" ] && ok "a symlinked lock is refused and its target never created" || bad "lock target created" ;; *) bad "symlink lock: '$out'" ;; esac
rm -f "$ST/transcripts-push.lock"
bash "$TP" nope >/dev/null 2>&1; [ $? = 22 ] && ok "unknown argument: exit 22" || bad "argument rc"

# ================= xreview r3 on #262: relative state root; a stopped run publishes fail ======================
for job in "$CP" "$TP"; do
  XDG_STATE_HOME="rel/state" bash "$job" >/dev/null 2>&1; [ $? = 22 ] && ok "$(basename "$job"): a relative XDG_STATE_HOME is refused" || bad "$(basename "$job") relative state"
  XDG_STATE_HOME="-x" bash "$job" >/dev/null 2>&1; [ $? = 22 ] && ok "$(basename "$job"): a dash-led XDG_STATE_HOME is refused" || bad "$(basename "$job") dash state"
done
bash "$CP" >/dev/null 2>&1; grep -q "^CHECK config-pull ok" "$LINE" || bash "$CP" >/dev/null 2>&1
mkdir -p "$TMP/slowbin"; REALGIT3="$(command -v git)"
printf '#!/bin/sh\ncase " $* " in *" fetch "*) sleep 60 & echo $! > "%s/slow.pid"; wait ;; esac\nexec "%s" "$@"\n' "$TMP" "$REALGIT3" > "$TMP/slowbin/git"; chmod +x "$TMP/slowbin/git"
PATH="$TMP/slowbin:$PATH" bash "$CP" >/dev/null 2>&1 & pid=$!
sleep 1.5; kill -TERM "$pid" 2>/dev/null; wait "$pid"; rc=$?
case "$(cat "$LINE")" in "CHECK config-pull fail · stopped before it finished (timeout or signal) · "*) ok "config-pull stopped by TERM: the earlier ok is replaced by fail" ;; *) bad "TERM left: $(cat "$LINE") rc=$rc" ;; esac
[ -f "$TMP/slow.pid" ] && kill "$(cat "$TMP/slow.pid")" 2>/dev/null; true

# ================= transcripts-push hardening (Flow row 1de527eb; ubox0 root 100 % on 2026-11-25 03:40) ==========
# 43 rsync temp files (32.5 GiB) were left under the share: an 844 MB transcript re-copied whole every pass, each
# pass failing once the disk was full and leaving its temp behind. Four rules, each tested on its own:
#   1. a copy that is stopped is kept in .rsync-partial beside its destination and CONTINUED by the next pass
#      (--partial-dir; round 3 of #295: --inplace cannot be combined with it and is gone);
#   2. a transcript over TRANSCRIPTS_MAX_MB (300) is not copied: named in the line as a token item;
#   3. the destination's free space is measured before anything is sent: under TRANSCRIPTS_MIN_FREE_GB (15) the
#      pass sends nothing and warns;
#   4. rsync temp files older than 10 minutes at the destination are swept, and only those.
printf '%s\n' "$DEST" > "$ST/transcripts-push.dest"; rm -f "$ST/transcripts-push.cut"; : > "$ST/transcripts-push.cut"; touch -d '1 hour ago' "$ST/transcripts-push.cut"
H="$SRC/projH"; HD="$DEST/projH"; mkdir -p "$H"
# 1. a grown transcript is updated at the destination (the interrupted-copy case is in the round-3 block below)
echo one > "$H/grow.jsonl"; out=$(bash "$TP"); echo two >> "$H/grow.jsonl"; out=$(bash "$TP")
[ "$(cat "$HD/grow.jsonl")" = "$(printf 'one\ntwo')" ] && ok "a grown transcript is updated at the destination" || bad "grown transcript: $(cat "$HD/grow.jsonl" 2>&1)"
mkdir -p "$TMP/spy"; REALRSYNC="$(command -v rsync)"
printf '#!/bin/sh\necho "$*" > "%s/rsync.args"\nexec "%s" "$@"\n' "$TMP" "$REALRSYNC" > "$TMP/spy/rsync"; chmod +x "$TMP/spy/rsync"
echo three >> "$H/grow.jsonl"; PATH="$TMP/spy:$PATH" bash "$TP" >/dev/null
for f in --partial-dir=/ --max-size= --timeout=; do grep -q -- "$f" "$TMP/rsync.args" && ok "rsync is run with $f" || bad "rsync args lack $f: $(cat "$TMP/rsync.args")"; done
# 2. too large: not copied, named as a token item, the rest still sent
head -c 2200000 /dev/zero | tr '\0' 'x' > "$H/huge.jsonl"; echo small > "$H/small.jsonl"
out=$(TRANSCRIPTS_MAX_MB=1 bash "$TP"); rc=$?
[ ! -e "$HD/huge.jsonl" ] && [ "$(cat "$HD/small.jsonl")" = small ] && ok "a transcript over the size limit is NOT copied; the others are" || bad "size limit: huge copied? $(ls "$HD")"
case "$out" in "CHECK transcripts-push warn · "*"1 over 1 MB not copied (token item): projH/huge.jsonl (2 MB)"*) ok "…and the line names it as a token item, with its size: warn, not ok" ;; *) bad "size limit line: '$out'" ;; esac
grep -q -- "--max-size=1M" "$TMP/rsync.args" 2>/dev/null || true
PATH="$TMP/spy:$PATH" TRANSCRIPTS_MAX_MB=1 bash "$TP" >/dev/null; grep -q -- "--max-size=1M" "$TMP/rsync.args" && ok "rsync's own --max-size follows the same limit (a file that grows past it mid-pass is not copied either)" || bad "max-size arg: $(cat "$TMP/rsync.args")"
for badv in 0 abc -5 99999999; do out=$(TRANSCRIPTS_MAX_MB=$badv bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_MAX_MB "*) ok "TRANSCRIPTS_MAX_MB=$badv is refused" ;; *) bad "max mb $badv: '$out'" ;; esac; done
rm -f "$H/huge.jsonl"
# 3. free space: measured on the destination before anything is sent
echo after-low > "$H/low.jsonl"; out=$(TRANSCRIPTS_MIN_FREE_GB=999999 bash "$TP"); rc=$?
[ "$rc" = 0 ] && [ ! -e "$HD/low.jsonl" ] && case "$out" in "CHECK transcripts-push warn · $DEST has "*" GB free, under 999999 GB: nothing sent this pass"*) true ;; *) false ;; esac && ok "under the free-space floor: NOTHING is sent, warn naming the free space" || bad "low space: rc=$rc '$out' $(ls "$HD")"
out=$(TRANSCRIPTS_MIN_FREE_GB=0 bash "$TP"); [ -e "$HD/low.jsonl" ] && case "$out" in "CHECK transcripts-push ok · "*) true ;; *) false ;; esac && ok "above it the pass runs (ok)" || bad "space ok: '$out'"
# the SHIPPED default floor (15 GB), with the suite's own setting removed and df answered by a stub: 14 GB free is
# under it, 16 GB is not. This is the only place the default is read, and it reads no real filesystem (#311).
mkdir -p "$TMP/df14" "$TMP/df16"
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "x 99999999 1 14680064 1%% /"\n' > "$TMP/df14/df"
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "x 99999999 1 16777216 1%% /"\n' > "$TMP/df16/df"; chmod +x "$TMP/df14/df" "$TMP/df16/df"
echo d14 > "$H/def14.jsonl"; out=$(env -u TRANSCRIPTS_MIN_FREE_GB PATH="$TMP/df14:$PATH" bash "$TP")
[ ! -e "$HD/def14.jsonl" ] && case "$out" in "CHECK transcripts-push warn · $DEST has 14 GB free, under 15 GB: nothing sent this pass"*) true ;; *) false ;; esac && ok "the shipped default floor is 15 GB: 14 GB free sends nothing (stub df)" || bad "default floor at 14 GB: '$out'"
out=$(env -u TRANSCRIPTS_MIN_FREE_GB PATH="$TMP/df16:$PATH" bash "$TP"); [ -e "$HD/def14.jsonl" ] && case "$out" in "CHECK transcripts-push ok · "*) true ;; *) false ;; esac && ok "…and 16 GB free passes it" || bad "default floor at 16 GB: '$out'"
mkdir -p "$TMP/nodf"; printf '#!/bin/sh\nexit 1\n' > "$TMP/nodf/df"; chmod +x "$TMP/nodf/df"; echo x > "$H/nodf.jsonl"
out=$(PATH="$TMP/nodf:$PATH" bash "$TP"); [ ! -e "$HD/nodf.jsonl" ] && case "$out" in "CHECK transcripts-push warn · free space at $DEST unknown (df exit 1): nothing sent this pass"*) true ;; *) false ;; esac && ok "free space that cannot be measured: unknown, warn, nothing sent (never read as plenty)" || bad "no df: '$out'"
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "x 100 100 garbage 100%% /"\n' > "$TMP/nodf/df"
out=$(PATH="$TMP/nodf:$PATH" bash "$TP"); [ ! -e "$HD/nodf.jsonl" ] && case "$out" in "CHECK transcripts-push warn · free space at $DEST unknown (unreadable answer): nothing sent this pass"*) true ;; *) false ;; esac && ok "a df answer that is not a number: unknown, warn, nothing sent" || bad "garbage df: '$out'"
for badv in abc -1; do out=$(TRANSCRIPTS_MIN_FREE_GB=$badv bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_MIN_FREE_GB "*) ok "TRANSCRIPTS_MIN_FREE_GB=$badv is refused" ;; *) bad "min free $badv: '$out'" ;; esac; done
# 4. the sweep: rsync temp files (.<name>.jsonl.XXXXXX) older than 10 minutes, under the destination only
mkdir -p "$HD/sub" "$TMP/outside"
for f in "$HD/.a.jsonl.Ab12Cd" "$HD/sub/.b.jsonl.zZ9yY8" "$TMP/outside/.c.jsonl.Qw3Er4"; do echo junk > "$f"; touch -d '20 minutes ago' "$f"; done
echo fresh > "$HD/.d.jsonl.Fr3sh1"                                            # a temp of a pass that is running now
for f in "$HD/.keep.jsonl" "$HD/e.jsonl.Ab12Cd" "$HD/.f.jsonl.toolongname" "$HD/.g.txt.Ab12Cd"; do echo real > "$f"; touch -d '20 minutes ago' "$f"; done
ln -s "$TMP/outside/.c.jsonl.Qw3Er4" "$HD/.h.jsonl.Sy3mL1"; touch -h -d '20 minutes ago' "$HD/.h.jsonl.Sy3mL1"
mkdir -p "$HD/.i.jsonl.D1rect"; touch -d '20 minutes ago' "$HD/.i.jsonl.D1rect"
out=$(bash "$TP")
[ ! -e "$HD/.a.jsonl.Ab12Cd" ] && [ ! -e "$HD/sub/.b.jsonl.zZ9yY8" ] && ok "stale rsync temp files at the destination are swept (also in a subdirectory)" || bad "stale temps left: $(find "$HD" -name '.*' | tr '\n' ' ')"
[ -e "$HD/.d.jsonl.Fr3sh1" ] && ok "a temp file younger than 10 minutes is left (a pass may be writing it)" || bad "fresh temp swept"
[ -e "$HD/.keep.jsonl" ] && [ -e "$HD/e.jsonl.Ab12Cd" ] && [ -e "$HD/.f.jsonl.toolongname" ] && [ -e "$HD/.g.txt.Ab12Cd" ] && ok "files that only look alike are kept (no dot, a suffix not of 6, not .jsonl)" || bad "lookalike swept"
[ -L "$HD/.h.jsonl.Sy3mL1" ] && [ -e "$TMP/outside/.c.jsonl.Qw3Er4" ] && [ -d "$HD/.i.jsonl.D1rect" ] && ok "a symlink and a directory of that name are kept, and nothing outside the destination is touched" || bad "symlink/dir/outside touched"
case "$out" in "CHECK transcripts-push ok · "*"swept 2 stale rsync temp file(s)"*) ok "the line counts what was swept" ;; *) bad "sweep line: '$out'" ;; esac
echo junk > "$HD/.j.jsonl.Lo0w5p"; touch -d '20 minutes ago' "$HD/.j.jsonl.Lo0w5p"
out=$(TRANSCRIPTS_MIN_FREE_GB=999999 bash "$TP"); [ ! -e "$HD/.j.jsonl.Lo0w5p" ] && ok "the sweep runs BEFORE the free-space check (it is what frees the space)" || bad "sweep after the space check"
# remote destination: the same three steps go through ssh
printf 'far:/data/t\n' > "$ST/transcripts-push.dest"; : > "$TMP/ssh.log"
printf '#!/bin/sh\necho "$*" >> "%s/ssh.log"\ncase "$*" in *" df -Pk "*) echo "Filesystem 1024-blocks Used Available Capacity Mounted"; echo "x 100 1 %s 1%% /data" ;; esac\nexit 0\n' "$TMP" 4194304 > "$TMP/bin/fakessh2"; chmod +x "$TMP/bin/fakessh2"
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +
out=$(TRANSCRIPTS_SSH="$TMP/bin/fakessh2" TRANSCRIPTS_MIN_FREE_GB=15 bash "$TP")
grep -qF -- '-- far find /data/t -type f -name .\*.jsonl.\?\?\?\?\?\? -mmin +10 -delete' "$TMP/ssh.log" && ok "remote: the sweep runs there, with the same pattern" || bad "remote sweep: $(cat "$TMP/ssh.log")"
grep -q -- "-- far df -Pk /data/t" "$TMP/ssh.log" && case "$out" in "CHECK transcripts-push warn · far:/data/t has 4 GB free, under 15 GB: nothing sent this pass"*) true ;; *) false ;; esac && ok "remote: free space measured there (4 GB < 15: nothing sent, warn)" || bad "remote df: '$out' $(cat "$TMP/ssh.log")"
printf '%s\n' "$DEST" > "$ST/transcripts-push.dest"
grep -q '^TimeoutStartSec=' "$ROOT/systemd/dreamteam-transcripts-push.service" && ok "the unit keeps its start timeout" || bad "unit timeout"

# ----- round 2 (review comment 7224737892 on #295) --------------------------------------------------------------
#   a. what reaches the remote shell is quoted: sshd joins the arguments into ONE string and a shell parses it, so
#      the fake ssh below does exactly that, in a login directory holding a file the sweep's pattern would match;
#   b. every command at the destination is bounded (TRANSCRIPTS_DEST_TIMEOUT), local and remote;
#   c. a free space that is not KNOWN (df failed, timed out, or answered garbage) is: nothing sent, warn;
#   d. every transcript over the limit is named, whole, also with a space in its path;
#   e. "copied this pass" is counted from what rsync says it transferred;
#   f. a transcript that grows past the limit between the walk and the transfer is named too, never counted as sent.
R="$TMP/r2"; mkdir -p "$R/login" "$R/remote/t" "$R/bin"; REALFIND="$(command -v find)"
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +
printf '#!/bin/sh\nwhile [ "$1" = -o ]; do shift 2; done\n[ "$1" = -- ] && shift\nshift\nPATH=/usr/bin:/bin; export PATH\ncd "%s/login" && exec sh -c "$*"\n' "$R" > "$R/bin/shssh"; chmod +x "$R/bin/shssh"
echo trap > "$R/login/.zz.jsonl.AAAAAA"; touch -d '20 minutes ago' "$R/login/.zz.jsonl.AAAAAA"
echo junk > "$R/remote/t/.s.jsonl.Ab12Cd"; touch -d '20 minutes ago' "$R/remote/t/.s.jsonl.Ab12Cd"
printf 'far:%s/remote/t\n' "$R" > "$ST/transcripts-push.dest"; echo r2a > "$H/r2a.jsonl"
out=$(TRANSCRIPTS_SSH="$R/bin/shssh" TRANSCRIPTS_MIN_FREE_GB=0 bash "$TP")
[ ! -e "$R/remote/t/.s.jsonl.Ab12Cd" ] && [ -e "$R/login/.zz.jsonl.AAAAAA" ] && ok "remote, through a real shell: the sweep's pattern is not expanded by the remote shell (the stale temp is swept, the look-alike in the login directory is not what find was given)" || bad "remote quoting: stale temp $(ls -A "$R/remote/t" | tr '\n' ' ') login $(ls -A "$R/login" | tr '\n' ' ')"
[ "$(cat "$R/remote/t/projH/r2a.jsonl" 2>/dev/null)" = r2a ] && case "$out" in "CHECK transcripts-push ok · 1 transcripts changed since the cut, all at far:$R/remote/t (1 copied this pass); swept 1 stale rsync temp file(s) · "*) true ;; *) false ;; esac && ok "…and the transfer itself goes through that shell: 1 copied, counted from rsync" || bad "remote transfer: '$out'"
# b. bounded commands at the destination
printf '#!/bin/sh\necho "$*" >> "%s/ssh.log"\ncase "$*" in *" df -Pk "*) exec sleep 20 ;; esac\nexit 0\n' "$TMP" > "$R/bin/slowssh"; chmod +x "$R/bin/slowssh"
printf 'far:/data/t\n' > "$ST/transcripts-push.dest"; t0=$(date +%s)
out=$(TRANSCRIPTS_SSH="$R/bin/slowssh" TRANSCRIPTS_DEST_TIMEOUT=1 bash "$TP"); el=$(( $(date +%s) - t0 ))
[ "$el" -le 12 ] && case "$out" in "CHECK transcripts-push warn · free space at far:/data/t unknown (no answer in 1 s): nothing sent this pass"*) true ;; *) false ;; esac && ok "remote: a df that never answers is cut off after TRANSCRIPTS_DEST_TIMEOUT: warn, nothing sent" || bad "remote df hang: ${el}s '$out'"
#    The stand-in must answer to the df COMMAND only, never to "df" anywhere in its arguments: the mux's control path
#    holds 24 hex of a hash of the runtime dir (random here), and about one run in 12 that hex held "df", so the
#    stand-in also slept on the master's open (20 s) and on its -O check and -O exit (cut off at 10 s each): ~41 s, red
#    (12-21 and 12-22, alone and in full runs). Pinned with a runtime dir chosen so that hash holds "df".
xb=""; for i in $(seq 1 400); do case "$(printf '%s' "$TMP/xrd$i/dreamteam-transcripts-push-mux" | sha256sum | cut -c1-24)" in *df*) xb="$TMP/xrd$i"; break ;; esac; done
: > "$TMP/ssh.log"; t0=$(date +%s)
out=$(XDG_RUNTIME_DIR="$xb" TRANSCRIPTS_SSH="$R/bin/slowssh" TRANSCRIPTS_DEST_TIMEOUT=1 bash "$TP"); el=$(( $(date +%s) - t0 ))
#    The pin needs a master to open. ssh-mux refuses a base with a group- or other-writable dir above it, which
#    run.sh's padded TMPDIR had on 12-23 (#554, mkdir -p under umask 002): then no ControlPath exists to test, the
#    bound and the line are still checked, and a SKIP line says the control path was not.
if [ -n "$xb" ] && ! grep -q 'ControlMaster=yes' "$TMP/ssh.log"; then
  echo "SKIP: the control path holding \"df\" was not tested: no master opened (a dir above '$xb' is not trusted by ssh-mux)"
  [ "$el" -le 12 ] && case "$out" in "CHECK transcripts-push warn · free space at far:/data/t unknown (no answer in 1 s): nothing sent this pass"*) true ;; *) false ;; esac && ok "…with no master: the remote df bound and line hold" || bad "remote df hang, no master: ${el}s, '$out'"
else
[ -n "$xb" ] && grep -q 'ControlPath=[^ ]*df' "$TMP/ssh.log" && [ "$el" -le 12 ] && case "$out" in "CHECK transcripts-push warn · free space at far:/data/t unknown (no answer in 1 s): nothing sent this pass"*) true ;; *) false ;; esac && ok "…also when the mux's control path holds \"df\" (the stand-in sleeps on the df command alone)" || bad "remote df hang, \"df\" in the control path: ${el}s, base '$xb', '$out'"
fi
printf '%s\n' "$DEST" > "$ST/transcripts-push.dest"
mkdir -p "$R/slowdf"; printf '#!/bin/sh\nexec sleep 20\n' > "$R/slowdf/df"; chmod +x "$R/slowdf/df"; echo x > "$H/r2b.jsonl"; t0=$(date +%s)
out=$(PATH="$R/slowdf:$PATH" TRANSCRIPTS_DEST_TIMEOUT=1 bash "$TP"); el=$(( $(date +%s) - t0 ))
[ "$el" -le 12 ] && [ ! -e "$HD/r2b.jsonl" ] && case "$out" in "CHECK transcripts-push warn · free space at $DEST unknown (no answer in 1 s): nothing sent this pass"*) true ;; *) false ;; esac && ok "local: the same bound on the share's df" || bad "local df hang: ${el}s '$out'"
for badv in 0 abc -3; do out=$(TRANSCRIPTS_DEST_TIMEOUT=$badv bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_DEST_TIMEOUT "*) ok "TRANSCRIPTS_DEST_TIMEOUT=$badv is refused" ;; *) bad "dest timeout $badv: '$out'" ;; esac; done
# c. a df that prints a believable number and then FAILS is not a measurement
mkdir -p "$R/liardf"; printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "x 100 1 99999999 1%% /"\nexit 1\n' > "$R/liardf/df"; chmod +x "$R/liardf/df"
out=$(PATH="$R/liardf:$PATH" bash "$TP"); [ ! -e "$HD/r2b.jsonl" ] && case "$out" in "CHECK transcripts-push warn · free space at $DEST unknown (df exit 1): nothing sent this pass"*) true ;; *) false ;; esac && ok "a df that prints a number and exits non-zero: unknown, warn, nothing sent" || bad "liar df: '$out'"
# d. every transcript over the limit is named, whole
mkdir -p "$H/sp ace"; for f in "sp ace/big 1" b2 b3 b4; do head -c 2200000 /dev/zero | tr '\0' 'x' > "$H/$f.jsonl"; done
out=$(TRANSCRIPTS_MAX_MB=1 bash "$TP")
case "$out" in *"4 over 1 MB not copied (token item): "*) n4=1 ;; *) n4=0 ;; esac
for want in 'projH/sp\ ace/big\ 1.jsonl (2 MB)' 'projH/b2.jsonl (2 MB)' 'projH/b3.jsonl (2 MB)' 'projH/b4.jsonl (2 MB)'; do case "$out" in *"$want"*) ;; *) n4=0 ;; esac; done
[ "$n4" = 1 ] && case "$out" in *" more"*) false ;; *) true ;; esac && [ ! -e "$HD/sp ace/big 1.jsonl" ] && ok "four transcripts over the limit: ALL four named with their sizes, a path with a space whole and quoted" || bad "oversize names: '$out'"
rm -rf "$H/sp ace" "$H/b2.jsonl" "$H/b3.jsonl" "$H/b4.jsonl"
# e. the count of copied files is rsync's, not the list's
out=$(bash "$TP"); case "$out" in "CHECK transcripts-push ok · 2 transcripts changed since the cut, all at $DEST (0 copied this pass) · "*) ok "a pass with nothing new to copy says 0 copied (the list still holds 2)" ;; *) bad "count, nothing new: '$out'" ;; esac
echo more >> "$H/r2a.jsonl"; out=$(bash "$TP"); case "$out" in "CHECK transcripts-push ok · 2 transcripts changed since the cut, all at $DEST (1 copied this pass) · "*) ok "…and 1 copied after one of them grew" ;; *) bad "count, one grew: '$out'" ;; esac
# f. growth between the walk and the transfer: the stand-in rsync makes two files large, then runs the real one.
#    They are named from this script's OWN second walk (find), not from rsync's text: rsync escapes a name it
#    prints (a tab becomes \#011), so the name with a tab below can only come out whole from find.
TABN="$(printf 'la\tte.jsonl')"
printf '#!/bin/sh\necho "$*" > "%s/rsync.args"\nhead -c 2200000 /dev/zero >> "%s/late.jsonl"\nhead -c 2200000 /dev/zero >> "%s/%s"\nexec "%s" "$@"\n' "$TMP" "$H" "$H" "$TABN" "$REALRSYNC" > "$R/bin/rsync"; chmod +x "$R/bin/rsync"
echo late > "$H/late.jsonl"; echo tab > "$H/$TABN"; out=$(PATH="$R/bin:$PATH" TRANSCRIPTS_MAX_MB=1 bash "$TP")
want_tab="\$'projH/la\\tte.jsonl' (2 MB)"
[ ! -e "$HD/late.jsonl" ] && [ ! -e "$HD/$TABN" ] && case "$out" in "CHECK transcripts-push warn · 4 transcripts changed since the cut, 0 copied this pass to $DEST; 2 grew past 1 MB during the pass, not copied in full: "*) true ;; *) false ;; esac \
  && case "$out" in *"projH/late.jsonl (2 MB)"*) true ;; *) false ;; esac && case "$out" in *"$want_tab"*) true ;; *) false ;; esac \
  && ok "transcripts that grow past the limit after the walk are NAMED whole (a tab in a name too) as 'not copied in full', and are not counted as copied" || bad "late growth: '$out' $(ls "$HD")"
grep -q -- '--no-whole-file' "$TMP/rsync.args" && grep -qF -- '--out-format=%i %b %n' "$TMP/rsync.args" && ok "rsync is run with --no-whole-file and an out-format that holds the bytes sent (%b: the line is written when a file is FINISHED)" || bad "rsync args: $(cat "$TMP/rsync.args")"
! grep -q -- '--inplace' "$TMP/rsync.args" && ok "…and without --inplace (rsync refuses it beside --partial-dir)" || bad "--inplace still there"
rm -f "$H/late.jsonl" "$H/$TABN"
# h. a copy that is stopped: the stand-in runs the real rsync slowly and ends it with TERM after 2 s.
#    THE PARTIAL IS OUTSIDE THE DESTINATION (the lead's ruling on #295, 7231604456): under the share's own
#    .transcripts-push-partial/, so no walk of the destination for transcripts can list a half-copied one.
mkdir -p "$R/cut" "$R/e23" "$R/stats"; head -c 4000000 /dev/urandom | base64 > "$H/slow.jsonl"; SLOWSZ=$(stat -c %s "$H/slow.jsonl")
printf '#!/bin/sh\n"%s" --bwlimit=500 "$@" &\np=$!\nsleep 2\nkill -TERM $p\nwait $p\nexit $?\n' "$REALRSYNC" > "$R/cut/rsync"; chmod +x "$R/cut/rsync"
out=$(PATH="$R/cut:$PATH" TRANSCRIPTS_MAX_MB=50 bash "$TP")
PART=$(find "$SHARE/.transcripts-push-partial" -type f -name slow.jsonl 2>/dev/null | head -n 1)
[ -n "$PART" ] && [ -s "$PART" ] && ok "a stopped copy: what arrived is kept, in the share's .transcripts-push-partial/ (outside the destination)" || bad "stopped copy: no partial under $SHARE/.transcripts-push-partial: $(ls -A "$SHARE")"
[ -z "$(find "$DEST" -name '*slow.jsonl*' 2>/dev/null)" ] && [ -z "$(find "$DEST" -type d -name '.rsync-partial' 2>/dev/null)" ] && ok "…and a recursive walk of the DESTINATION for transcripts (the miner's walk) does not list it: nothing of that name is anywhere under the destination" || bad "a partial is under the destination: $(find "$DEST" -name '*slow.jsonl*' | tr '\n' ' ')"
case "$out" in "CHECK transcripts-push fail · FAILED: rsync exit 20 to $DEST: 0 transfers finished before it, not counted as copied (3 listed)"*) ok "…and the line says FAILED first, the exit code, and that no file is counted as copied" ;; *) bad "stopped copy line: '$out'" ;; esac
# the stopped rsync's own children hold the run lock until they are gone (they inherited it: a pass never overlaps them)
flock -w 20 "$ST/transcripts-push.lock" true 2>/dev/null
psz=$(stat -c %s "$PART" 2>/dev/null || echo 0)
#    the retry REUSES the partial: rsync's own statistics. "Literal data" is what had to be sent, "Matched data"
#    what was taken from the partial. ("Total transferred file size" is the size of the transferred FILE whatever
#    was reused, so it cannot show this; measured on rsync 3.2.7.)
#    rsync matches WHOLE blocks of the basis (here the partial): its block is the square root of the partial's size
#    with the low 3 bits cleared, at least 700 (generator.c sum_sizes_sqroot, protocol 30+). A partial cut by a signal
#    is rarely a whole number of blocks, so its tail (less than one block) is sent again: "reused" means every whole
#    block was matched, never "matched >= the partial's size" (that failed alone on a loaded host on 12-22: 786432
#    held, block 880, 785840 = 893 whole blocks matched, the 592-byte tail resent).
reused() {  # reused <partial bytes> <matched bytes>
  local p=$1 m=$2 b
  [ "${p:-0}" -gt 0 ] && [ -n "$m" ] || return 1
  b=$(python3 -I -c 'import math, sys; print(max(math.isqrt(int(sys.argv[1])) & ~7, 700))' "$p") || return 1
  [ "$m" -ge $(( p - p % b )) ]
}
reused 786432 785840 && ok "reuse rule: a 786432-byte partial (rsync block 880) with 785840 matched (893 whole blocks, the 592-byte tail resent) counts as reused" || bad "reuse rule: every whole block matched is not accepted"
! reused 786432 0 && ! reused 786432 784960 && ! reused 0 0 && ok "…and nothing matched, one whole block unmatched (784960), or no partial at all does not" || bad "reuse rule accepts a retry that did not reuse the partial"
printf '#!/usr/bin/env bash\nset -o pipefail\n"%s" --stats "$@" | tee "%s/rsync.stats"\n' "$REALRSYNC" "$TMP" > "$R/stats/rsync"; chmod +x "$R/stats/rsync"
out=$(PATH="$R/stats:$PATH" TRANSCRIPTS_MAX_MB=50 bash "$TP")
lit=$(sed -n 's/^Literal data: \([0-9,]*\) bytes.*/\1/p' "$TMP/rsync.stats" | tr -d ,); mat=$(sed -n 's/^Matched data: \([0-9,]*\) bytes.*/\1/p' "$TMP/rsync.stats" | tr -d ,)
[ "$psz" -gt 0 ] && [ -n "$lit" ] && [ -n "$mat" ] && [ "$lit" -lt "$SLOWSZ" ] && reused "$psz" "$mat" && ok "the retry REUSES the partial: literal data sent $lit of $SLOWSZ bytes, $mat matched (the partial held $psz)" || bad "no reuse: literal=${lit:-?} matched=${mat:-?} size=$SLOWSZ partial=$psz"
cmp -s "$H/slow.jsonl" "$HD/slow.jsonl" && [ ! -e "$PART" ] && [ -z "$(find "$HD" -maxdepth 1 -name '.slow.jsonl.*')" ] && case "$out" in "CHECK transcripts-push ok · 3 transcripts changed since the cut, all at $DEST (1 copied this pass) · "*) true ;; *) false ;; esac \
  && ok "…and ends with the transcript whole and identical, the partial used up and gone, 1 copied" || bad "retry: '$out' $(ls -A "$HD" | tr '\n' ' ')"
# i. rsync's exit decides: a pass whose rsync fails AFTER finishing a file says FAILED, and never "copied this pass"
printf '#!/bin/sh\n"%s" "$@"\nexit 23\n' "$REALRSYNC" > "$R/e23/rsync"; chmod +x "$R/e23/rsync"; echo again >> "$H/r2b.jsonl"
out=$(PATH="$R/e23:$PATH" TRANSCRIPTS_MAX_MB=50 bash "$TP")
case "$out" in "CHECK transcripts-push fail · FAILED: rsync exit 23 to $DEST: 1 transfers finished before it, not counted as copied (3 listed)"*) ok "an rsync that fails after one file: FAILED, its exit code, '1 transfers finished before it, not counted as copied'" ;; *) bad "exit 23 line: '$out'" ;; esac
rm -f "$H/slow.jsonl"
# j. a transcript STILL BEING WRITTEN (changed within TRANSCRIPTS_QUIET_S, 120 s) is not sent this pass: it is
#    named, the line stays ok, and the next pass takes it once it has been quiet
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +
echo quiet > "$H/quiet.jsonl"; touch -d '5 minutes ago' "$H/quiet.jsonl"; echo half-a-rec > "$H/act.jsonl"
out=$(TRANSCRIPTS_QUIET_S=120 bash "$TP")
[ ! -e "$HD/act.jsonl" ] && [ "$(cat "$HD/quiet.jsonl" 2>/dev/null)" = quiet ] && ok "a transcript changed in the last 120 s is NOT sent; one that has been quiet is" || bad "quiet period: $(ls "$HD" | tr '\n' ' ')"
case "$out" in "CHECK transcripts-push ok · 1 transcripts changed since the cut, all at $DEST (1 copied this pass); 1 still being written, left for the next pass: projH/act.jsonl · "*) ok "…and it is named in the line as still being written; the line is ok (this is every pass's normal state)" ;; *) bad "quiet period line: '$out'" ;; esac
touch -d '3 minutes ago' "$H/act.jsonl"; out=$(TRANSCRIPTS_QUIET_S=120 bash "$TP")
[ "$(cat "$HD/act.jsonl" 2>/dev/null)" = half-a-rec ] && case "$out" in *"still being written"*) false ;; "CHECK transcripts-push ok · 2 transcripts changed since the cut, all at $DEST (1 copied this pass) · "*) true ;; *) false ;; esac && ok "the next pass, once it has been quiet, copies it" || bad "after the quiet period: '$out'"
for badv in abc -1 999999; do out=$(TRANSCRIPTS_QUIET_S=$badv bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_QUIET_S "*) ok "TRANSCRIPTS_QUIET_S=$badv is refused" ;; *) bad "quiet $badv: '$out'" ;; esac; done
echo r2a-again >> "$H/r2a.jsonl"; touch "$H/r2b.jsonl"
# g. a sweep that did not finish is said, and is a warn
mkdir -p "$R/badfind"; printf '#!/bin/sh\ncase " $* " in *" -delete "*) "%s" "$@"; exit 1 ;; esac\nexec "%s" "$@"\n' "$REALFIND" "$REALFIND" > "$R/badfind/find"; chmod +x "$R/badfind/find"
out=$(PATH="$R/badfind:$PATH" bash "$TP"); case "$out" in "CHECK transcripts-push warn · "*"the sweep of stale temp files did not finish (find exit 1)"*) ok "a sweep whose find fails is named in the line: warn, not a silent ok" ;; *) bad "sweep failure: '$out'" ;; esac
grep -qE '^TimeoutStartSec=[0-9]+(s|min)$' "$ROOT/systemd/dreamteam-transcripts-push.service" && ok "the unit's start timeout is a finite number" || bad "unit timeout not finite"
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +
printf '%s\n' "$DEST" > "$ST/transcripts-push.dest"

# ----- the lead's ruling of 2026-11-27 20:15 (row 1de527eb): the share's NFS wrote at 1.1 MB/s with most writes timing
#   out, and four real passes on serialhub ended at the unit's limit or in rsync's I/O timeout. Until the share is
#   fixed the push goes over ssh to the host that exports it. Three things, each red first:
#   k1. --set-dest moves the destination and KEEPS the cut (a second --init is refused, by design);
#   k2. over ssh a stopped copy is kept on the destination HOST, outside the destination, and reused;
#   k3. a pass budget: once it is spent no further file is STARTED; nothing that runs is killed.
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +
cutid=$(stat -c '%i %Y' "$ST/transcripts-push.cut")
bash "$TP" --set-dest "far:$R/remote/t" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$ST/transcripts-push.dest")" = "far:$R/remote/t" ] && [ "$(stat -c '%i %Y' "$ST/transcripts-push.cut")" = "$cutid" ] && ok "--set-dest records the new destination and leaves the cut as it is (same file, same time)" || bad "--set-dest rc=$rc dest=$(cat "$ST/transcripts-push.dest") cut $cutid -> $(stat -c '%i %Y' "$ST/transcripts-push.cut")"
for badd in "relative/x" "far:rel" "/a/../b" "--x"; do bash "$TP" --set-dest "$badd" >/dev/null 2>&1; [ $? = 22 ] && [ "$(cat "$ST/transcripts-push.dest")" = "far:$R/remote/t" ] && ok "--set-dest refuses '$badd' and changes nothing" || bad "--set-dest '$badd'"; done
mkdir -p "$R/st2"; XDG_STATE_HOME="$R/st2" bash "$TP" --set-dest "far:/data/t" >/dev/null 2>&1; [ $? = 22 ] && [ ! -e "$R/st2/dreamteam/transcripts-push.dest" ] && ok "--set-dest before --init is refused (there is no cut to keep)" || bad "--set-dest uninitialised"
# k2. a stopped copy over ssh (the fake ssh runs the remote side through a real shell)
head -c 4000000 /dev/urandom | base64 > "$H/rslow.jsonl"; RSZ=$(stat -c %s "$H/rslow.jsonl")
out=$(PATH="$R/cut:$PATH" TRANSCRIPTS_SSH="$R/bin/shssh" TRANSCRIPTS_MIN_FREE_GB=0 TRANSCRIPTS_MAX_MB=50 bash "$TP")
RPART=$(find "$R/remote/.transcripts-push-partial" -type f -name rslow.jsonl 2>/dev/null | head -n 1)
[ -n "$RPART" ] && [ -s "$RPART" ] && [ -z "$(find "$R/remote/t" -name '*rslow.jsonl*' 2>/dev/null)" ] && ok "over ssh a stopped copy is kept on the destination host, beside the destination and not under it" || bad "ssh stopped copy: partial '${RPART:-none}', under dest: $(find "$R/remote/t" -name '*rslow.jsonl*' | tr '\n' ' ')"
case "$out" in "CHECK transcripts-push fail · FAILED: rsync exit 20 to far:$R/remote/t: 0 transfers finished before it, not counted as copied (1 listed)"*) ok "…and the line says FAILED with the exit code" ;; *) bad "ssh stopped copy line: '$out'" ;; esac
flock -w 20 "$ST/transcripts-push.lock" true 2>/dev/null; rpsz=$(stat -c %s "$RPART" 2>/dev/null || echo 0)
out=$(PATH="$R/stats:$PATH" TRANSCRIPTS_SSH="$R/bin/shssh" TRANSCRIPTS_MIN_FREE_GB=0 TRANSCRIPTS_MAX_MB=50 bash "$TP")
lit=$(sed -n 's/^Literal data: \([0-9,]*\) bytes.*/\1/p' "$TMP/rsync.stats" | tr -d ,); mat=$(sed -n 's/^Matched data: \([0-9,]*\) bytes.*/\1/p' "$TMP/rsync.stats" | tr -d ,)
[ "$rpsz" -gt 0 ] && [ -n "$lit" ] && [ "$lit" -lt "$RSZ" ] && reused "$rpsz" "${mat:-0}" && cmp -s "$H/rslow.jsonl" "$R/remote/t/projH/rslow.jsonl" && [ ! -e "$RPART" ] && ok "…and the retry over ssh reuses it: literal $lit of $RSZ bytes, $mat matched; the transcript whole, the partial gone" || bad "ssh retry: literal=${lit:-?} matched=${mat:-?} size=$RSZ partial=$rpsz '$out'"
rm -f "$H/rslow.jsonl"; bash "$TP" --set-dest "$DEST" >/dev/null 2>&1
# k3. the pass budget
mkdir -p "$R/slowr" "$R/count"; rm -f "$TMP/rsync.calls"
printf '#!/bin/sh\necho x >> "%s/rsync.calls"\nsleep 2\nexec "%s" "$@"\n' "$TMP" "$REALRSYNC" > "$R/slowr/rsync"; chmod +x "$R/slowr/rsync"
printf '#!/bin/sh\necho x >> "%s/rsync.calls"\nexec "%s" "$@"\n' "$TMP" "$REALRSYNC" > "$R/count/rsync"; chmod +x "$R/count/rsync"
for f in a1 a2 a3; do echo "$f" > "$H/$f.jsonl"; done
out=$(PATH="$R/slowr:$PATH" TRANSCRIPTS_PASS_BUDGET_S=1 TRANSCRIPTS_BATCH_MB=0 bash "$TP"); there=$(ls "$HD"/a[123].jsonl 2>/dev/null | wc -l)
[ "$(grep -c x "$TMP/rsync.calls")" = 1 ] && [ "$there" = 1 ] && case "$out" in "CHECK transcripts-push warn · 3 transcripts changed since the cut, 1 copied this pass to $DEST; 2 not started, left for the next pass (the pass budget of 1 s was spent) · "*) true ;; *) false ;; esac \
  && ok "the pass budget: once it is spent no further file is started (one rsync ran, to its end; 2 left and said so: warn)" || bad "pass budget: calls=$(grep -c x "$TMP/rsync.calls" 2>/dev/null) at dest=$there '$out'"
rm -f "$TMP/rsync.calls"; out=$(PATH="$R/count:$PATH" bash "$TP")
[ "$(grep -c x "$TMP/rsync.calls")" = 1 ] && [ "$(ls "$HD"/a[123].jsonl | wc -l)" = 3 ] && case "$out" in "CHECK transcripts-push ok · 3 transcripts changed since the cut, all at $DEST (2 copied this pass) · "*) true ;; *) false ;; esac && ok "the next pass takes the rest, small files in ONE rsync (one connection)" || bad "after the budget: calls=$(grep -c x "$TMP/rsync.calls") '$out'"
for badv in 0 abc -5; do out=$(TRANSCRIPTS_PASS_BUDGET_S=$badv bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_PASS_BUDGET_S "*) ok "TRANSCRIPTS_PASS_BUDGET_S=$badv is refused" ;; *) bad "budget $badv: '$out'" ;; esac; done
out=$(TRANSCRIPTS_BATCH_MB=abc bash "$TP"); case "$out" in "CHECK transcripts-push fail · TRANSCRIPTS_BATCH_MB "*) ok "TRANSCRIPTS_BATCH_MB=abc is refused" ;; *) bad "batch abc: '$out'" ;; esac
t=$(sed -n 's/^TimeoutStartSec=\([0-9]*\)min$/\1/p' "$ROOT/systemd/dreamteam-transcripts-push.service")
[ -n "$t" ] && [ "$t" -ge 30 ] && ok "the unit's limit ($t min) is far above the pass budget: the unit is the last resort, not what ends a normal pass" || bad "unit limit '${t:-?}' min"
find "$SRC" -name '*.jsonl' -exec touch -d '3 hours ago' {} +

# ================= units =======================================================================================
if command -v systemd-analyze >/dev/null 2>&1; then
  for u in dreamteam-config-pull dreamteam-transcripts-push; do
    v=$(SYSTEMD_UNIT_PATH="$ROOT/systemd:/usr/lib/systemd/user:/usr/lib/systemd/system" systemd-analyze --user verify "$ROOT/systemd/$u.timer" 2>&1 | grep "$u" | grep -v "is not executable\|No such file" || true)
    [ -z "$v" ] && ok "systemd-analyze has no complaint about $u" || bad "$u: $(head -2 <<< "$v")"
  done
fi
grep -q '^OnCalendar=\*:0/10$' "$ROOT/systemd/dreamteam-config-pull.timer" && grep -q '^OnCalendar=\*:5/10$' "$ROOT/systemd/dreamteam-transcripts-push.timer" && ok "both timers run every 10 minutes, five minutes apart" || bad "timer schedules"

echo "----"; echo "sync-phase2: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
