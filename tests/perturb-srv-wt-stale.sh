#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of CHECK srv-wt-stale (scripts/lib/srv_wt_stale.py and
# scripts/srv-wt-stale-check.sh), each applied to a COPY of the files the suite reads; each must turn
# tests/test-srv-wt-stale.sh red. A mutation whose text is not found once prints NOT APPLIED and fails the harness.
#   ONLY='<regex>' runs the mutants whose label matches.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-sws.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
L=scripts/lib/srv_wt_stale.py; S=scripts/srv-wt-stale-check.sh
fresh() {   # a copy of exactly what the suite reads, at $T/r
  rm -rf -- "$T/r"; mkdir -p "$T/r/scripts/lib" "$T/r/tests" "$T/r/systemd" "$T/r/docs"
  cp "$R/$L" "$R/scripts/lib/check-line.sh" "$T/r/scripts/lib/"; cp "$R/$S" "$T/r/scripts/"
  cp "$R/tests/test-srv-wt-stale.sh" "$T/r/tests/"; cp "$R"/systemd/dreamteam-srv-wt-stale.* "$T/r/systemd/"
  cp "$R/docs/CHECKS.md" "$T/r/docs/"
}
m() {   # m <label> <file> <old> <new> [<old2> <new2>]: a second pair, in the same file, makes ONE mutant of both
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  fresh
  OLD="$3" NEW="$4" OLD2="${5-}" NEW2="${6-}" python3 -I - "$T/r/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
for o, n in ((os.environ["OLD"], os.environ["NEW"]), (os.environ["OLD2"], os.environ["NEW2"])):
    if not o:
        continue
    if t.count(o) != 1: sys.exit(3)
    t = t.replace(o, n)
open(p, "w", encoding="utf-8").write(t)
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if CLAUDE_PLUGIN_ROOT="$T/r" timeout 300 bash "$T/r/tests/test-srv-wt-stale.sh" >/dev/null 2>&1; then
    echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
fresh; if CLAUDE_PLUGIN_ROOT="$T/r" bash "$T/r/tests/test-srv-wt-stale.sh" >/dev/null 2>&1; then echo "baseline: green"; else echo "baseline: RED (stop)"; exit 1; fi
m "dot dirs listed"                 $L '        if name.startswith("."):
            continue' '        if False:
            continue'
# no mutant for "a symlink is listed": dropping the islink rule alone is equivalent, since `du -skx <link>` measures the
# link itself (0 KiB) and the size floor keeps it out; the rule stays as the first, cheaper guard (2026-12-22, still green)
m "a lane cwd inside does not keep" $L '    return any(under(c, path) or under(path, c) for c in lane_cwds)' '    return any(under(path, c) for c in lane_cwds)'
m "a lane cwd around does not keep" $L '    return any(under(c, path) or under(path, c) for c in lane_cwds)' '    return any(under(c, path) for c in lane_cwds)'
m "the whole lane line is the cwd"  $L 'real = os.path.realpath(f[4], strict=True)' 'real = os.path.realpath("\t".join(f), strict=True)'   # repointed r7
m "recent dirs listed"              $L '            if now - newest(path) < quiet_h * 3600:' '            if False:'
m "a direct entry is not looked at" $L '    for n in names:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)' '    for n in []:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)'
m "no size floor"                   $L '        if kb < min_mb * 1024:' '        if False:'
m "origin repo not asked"           $L '    repo = origin_repo(path)
    if repo:' '    repo = None
    if repo:'
m "a prefix needs no boundary"      $L 'name.startswith(k) and name[len(k)] in "-_."' 'name.startswith(k)'
m "no lane list is ok"              $L 'return None, ("fail", "the lane registry could not be read' 'return None, ("ok", "the lane registry could not be read'
m "no lane list reads as empty"     $L '    if lanes is None:
        return None, ("fail"' '    if lanes is None:
        lanes = []
    if False:
        return None, ("fail"'
m "no proc table is ok"             $L '        os.listdir(proc)
    except OSError as e:
        return "fail"' '        os.listdir(proc)
    except OSError as e:
        return "ok"'
m "a bad setting is accepted"       $L 'if not re.fullmatch(r"[0-9]{1,9}", raw) or not lo <= int(raw) <= hi:' 'if not re.fullmatch(r"-?[0-9.]{1,9}", raw):'
m "no base leaves the old list"     $L '            write_list(out_path, [])
' '            pass
'   # repointed r6: r5 put the write in a try
m "owners not counted per owner"    $L '        per[o] = (n + 1, s + mb)' '        per[o] = (1, s + mb)'
m "a fail carries last list"        $S 'if [ "$st" = fail ]; then unset CHECK_LINE_ITEMS' 'if false; then unset CHECK_LINE_ITEMS'   # repointed #641 r3
m "no line from the measurer is ok" $S '*) st=fail; fact="the measurer failed (no status line)" ;;' '*) st=ok; fact="the measurer failed (no status line)" ;;'
m "name not per host"               $S 'NAME=$(check_name srv-wt-stale)' 'NAME=srv-wt-stale'
m "an argument is accepted"         $S '[ "$#" -eq 0 ] || {' 'true || {'
m "the timer is daily"              systemd/dreamteam-srv-wt-stale.timer 'OnCalendar=Mon *-*-* 06:40:00' 'OnCalendar=*-*-* 06:40:00'
m "a registry fail gives no reason" $L '+ WHY.get("DREAMTEAM_SRVWT_LANES", "unknown reason"))' '+ "unknown reason")'
m "a failing reader's output is used" $L '        if rc == 0 and broke is None:' '        if True:'
# xreview #602 r1: stderr private, only absence ok, unknown size never small, review-candidate wording
m "the reader's stderr is published" $L '            why += f" (its stderr is in {field(physical(err_path))})"' '            why += ": " + err.decode("utf-8", "replace")'
m "the reader's stderr is not kept"  $L '.encode() + data)' '.encode())'
m "the err file is readable by all"  $L '        os.replace(tmp, dest)
        return True' '        os.chmod(tmp, 0o644); os.replace(tmp, dest)
        return True'   # repointed #641 r3
m "a silent reader is not named so"  $L '        if not seen:' '        if False:'
m "the reader time is fixed"         $L '        rc = p.wait(timeout=secs)' '        rc = p.wait(timeout=60)'
m "a reader time of 0 is accepted"   $L 'setting("DREAMTEAM_SRVWT_LIST_SECS", 60, 1, 600)' 'setting("DREAMTEAM_SRVWT_LIST_SECS", 60, 0, 600)'
m "a seam fail publishes its path"   $L "f\"{env + ' file' if path else script}:" 'f"{path or script}:'
m "a reason is not cleared"          $L '    WHY.pop(env, None)' '    pass'
# "a stat error on the base is ok": retired at r5 as equivalent. The raw spelling is stat'ed first (xreview #631 r5),
# so a refused base fails there with the same message; the resolved stat's own error branch is kept as defense for a
# race between the two. "a refused raw spelling reads as absent" covers the rule.
m "a file base is ok"                $L 'return "fail", f"{fbase} is not a directory"' 'return "ok", f"{fbase} is not a directory"'
m "du's exit status is ignored"      $L '    if out.returncode != 0:
        return None
    field' '    field'
m "an unknown size is small"         $L '            if kb is None:
                by_du += 1
                continue' '            if kb is None:
                continue'
m "an incomplete run is not a fail"  $L '    if by_stat or by_du or by_proc:
        return "fail"' '    if False:
        return "fail"'
m "the wording says regenerable"     $L 'review candidates: the owner checks each for "' 'regenerable: each owner removes theirs "'
# xreview #602 r2: every refused stat is unknown, stderr kept on a timeout and drained with a bounded hold
m "a refused candidate stat skips"   $L '        except OSError:
            by_stat += 1
            continue
        if not stat.S_ISDIR(st0.st_mode):' '        except OSError:
            continue
        if not stat.S_ISDIR(st0.st_mode):'
m "a refused time skips"             $L '        except OSError:
            return "stat"' '        except OSError:
            return "busy"'
m "unreadable entries read as none"  $L '    names = os.listdir(path)   # unreadable' '    names = []   # unreadable'
m "a refused entry stat skips"       $L '        except FileNotFoundError:
            continue
    for rel in GIT_STATE:' '        except OSError:
            continue
    for rel in GIT_STATE:'
m "a refused git-state stat skips"   $L 'st_mtime)
        except (FileNotFoundError, NotADirectoryError):' 'st_mtime)
        except OSError:'
m "a .git file is unknown"           $L 'st_mtime)
        except (FileNotFoundError, NotADirectoryError):' 'st_mtime)
        except FileNotFoundError:'
m "a timeout drops the stderr"       $L '        if not seen:' '        if not seen or rc is None:'
m "stderr is held whole"             $L '                if room > 0:
                    kept.extend(b[:room])' '                kept.extend(b)'
m "a child holding the pipe is done" $L '    if rc is None or broke or any(t.is_alive() for t in threads):' '    if rc is None or broke:'
# no mutant for the group kill (os.killpg): without it the hung reader is waited out and the line is the same
# "took over"; the kill bounds the run's time, which the suite does not clock
# xreview #602 r3: a pipe read that breaks is a fail, never a list
m "a broken read is still a list"    $L '        if rc == 0 and broke is None:' '        if rc == 0:'
m "a drain error is swallowed"       $L 'never a list (xreview #602 r3)
            broke.append(type(e).__name__)' 'never a list (xreview #602 r3)
            pass'
# xreview #602 r4: lane cwds canonical and "/" holds all; dir names one escaped field
m "/ is not every path"              $L '    return top == "/" or path == top' '    return path == top'
m "lane cwds not canonical"          $L 'cwds.append(real)' 'cwds.append(f[4])'   # repointed r7
m "names are written raw"            $L 'field(name), f"quiet' 'name, f"quiet'
m "a backslash is not doubled"       $L '            out.append("\\\\")' '            out.append("\\")'
m "a control character is kept"      $L '        elif o < 0x20 or o == 0x7F:' '        elif False:'
m "a non-UTF-8 byte is kept"         $L '        elif 0xDC80 <= o <= 0xDCFF:' '        elif False:'
# xreview #602 r5: a malformed registry record is unknown, every TSV field escaped, stdout capped
m "a malformed record is ignored"    $L '    if bad:
        return None, ("fail", f"the lane registry has' '    if False:
        return None, ("fail", f"the lane registry has'
m "a long record passes"             $L '           if len(f) != 6 or not' '           if len(f) < 5 or not'
m "an empty line is a record"        $L '    recs = [l.split("\t") for l in lanes if l]' '    recs = [l.split("\t") for l in lanes]'
m "an owner is written raw"          $L 'kept.append((r[0], field(owner)) + r[2:])' 'kept.append((r[0], owner) + r[2:])'   # r4: the final pass writes the owner; the first pass's is replaced
m "stdout is not capped"             $L '                if size > OUT_CAP:' '                if False:'
# no mutant for the kill on an over-cap stdout: without it the stalled reader is waited out to the reader time and the
# line is the same; the kill bounds the run's time, which the suite does not clock
# xreview #602 r6: six fields is not enough; each record must have the registry's form
m "a record's name is not checked"   $L ' or not RX_LANE_NAME.fullmatch(f[0])' ''
m "a record's parked is not checked" $L ' or f[2] not in ("yes", "no")' ''
m "a record's cwd is not checked"    $L '           or not RX_LANE_CWD.fullmatch(f[4])]' '           or False]'
m "a cwd may hold any character"     $L 'RX_LANE_CWD = re.compile(r"/[A-Za-z0-9_./ +@-]*")' 'RX_LANE_CWD = re.compile(r"/.*", re.S)'
m "a cwd prefix is enough"           $L 'RX_LANE_CWD.fullmatch' 'RX_LANE_CWD.match'
# xreview #602 r7: records split on LF only, the seam file read without newline translation
m "the seam file split by splitlines" $L 'return lf_lines(data.decode("utf-8", "surrogateescape"))' 'return data.decode("utf-8", "surrogateescape").splitlines()'
m "the reader split by splitlines"   $L 'return lf_lines(out.decode("utf-8", "surrogateescape"))' 'return out.decode("utf-8", "surrogateescape").splitlines()'
m "the seam file translates newlines" $L 'return lf_lines(data.decode("utf-8", "surrogateescape"))' 'return lf_lines(data.decode("utf-8", "surrogateescape").replace("\r", "\n"))'
# the review's "//" finding did not reproduce (Python 3.12 realpath folds a leading //): no code, so no mutant; two
# suite cases pin the behaviour
# xreview #631 r1: the owner map fails like the lanes; seam files are held to the reader's limits; a process of this
# user that cannot be inspected is unknown; use is read again after du; every value in a fact is escaped
m "an unreadable owner map is a warn"  $L '    if owner_lines is None:   # a reader that failed is a fail, as for the lanes (xreview #631 r1)
        return "fail", (' '    if owner_lines is None:   # a reader that failed is a fail, as for the lanes (xreview #631 r1)
        owner_lines = []
    if False:
        return "fail", ('
m "a seam file may be a FIFO"          $L '                if not stat.S_ISREG(os.fstat(fh.fileno()).st_mode):' '                if False:'
m "a seam file has no size cap"        $L '            if len(data) > OUT_CAP:' '            if False:'
m "a seam open may block"              $L 'fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)' 'fd = os.open(path, os.O_RDONLY)'
# repointed (r4 added the refused_by_design skip to this except, so the old text no longer matched: NOT APPLIED)
m "an unlistable fd dir is no use"     $L '                fds = os.listdir(f"{v}/fd")
            except GONE:
                continue
            except OSError as e:
                if refused_by_design(v, me, e):
                    continue   # the kernel guards the fd dir as it guards the cwd: the same stated limit
                unknown += 1
                break' '                fds = os.listdir(f"{v}/fd")
            except GONE:
                continue
            except OSError as e:
                if refused_by_design(v, me, e):
                    continue   # the kernel guards the fd dir as it guards the cwd: the same stated limit
                break'
# "another user's process is read" is retired (#648): without the uid gate, another user's cwd is refused to this one
# and its entry is that user's, so refused_by_design skips it the same way; the gate stays as the cheaper first guard
m "a process that ended is unknown"    $L 'GONE = (FileNotFoundError, ProcessLookupError)' 'GONE = (ProcessLookupError,)'
# "no second look after du" (round 1) is retired: the final pass (round 2) re-reads every listed dir after all sizes,
# so the per-dir re-read was removed, and "no final busy re-read" below covers both uses
m "no second lane read after du"       $L '        if protected(path, lane_cwds):
            continue
        try:
            st1' '        if False:
            continue
        try:
            st1'
m "a path in a fact is raw"            $L '        fout = field(write_list(out_path, rows))' '        fout = write_list(out_path, rows)'   # repointed #641 r4, r5
m "the err path in a fact is raw"      $L '(its stderr is in {field(physical(err_path))})' '(its stderr is in {physical(err_path)})'   # repointed #641 r4
m "a · is not escaped"                 $L 'o >= 0x80 and (ch == "·" or unicodedata' 'o >= 0x80 and (unicodedata'
m "a C1 control is not escaped"        $L 'ch == "·" or unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Zl", "Zp")' 'ch == "·"'
# --- xreview #631 r2 ---
m "busy hides an unknown"              $L '        if unknown:   # before busy' '        if unknown and not pid:   # before busy'
m "a malformed owner record skipped"   $L '    if bad_owner:   # a record' '    if False:   # a record'
m "an owner record of 4 fields ok"     $L '        if len(f) not in (2, 3) or not f[0] or not f[1]:' '        if len(f) < 2 or not f[0] or not f[1]:'
m "an empty owner lane ok"             $L '        if len(f) not in (2, 3) or not f[0] or not f[1]:' '        if len(f) not in (2, 3) or not f[0]:'
m "a blank owner line malformed"       $L '        if not l:   # the end of the last line' '        if False:   # the end of the last line'
m "an unreadable git config no origin" $L '            try:   # an unreadable .git/config is unknown, never "no origin" (xreview #631 r2)
                owner = owner_of(path, name, owners)
            except OSError:' '            try:   # an unreadable .git/config is unknown, never "no origin" (xreview #631 r2)
                owner = owner_of(path, name, owners)
            except ValueError:'
m "no identity re-read"                $L 'or (st1.st_dev, st1.st_ino) != (dev, ino):' ':'
# no mutant for the final pass's type re-read: a dir replaced by anything gets a new inode, which the identity check
# already drops; the type check guards only inode reuse (a new symlink given the old dir's inode), which no hermetic
# case can force
m "an unresolvable lane cwd skipped"   $L '            st_raw = None
        except OSError as e:
            return None, ("fail", f"a lane' '            st_raw = None
        except OSError as e:
            continue
            return None, ("fail", f"a lane'   # repointed r7: the refusal now comes from the spelling's stat
m "a gone lane cwd a fail"             $L '                except (FileNotFoundError, NotADirectoryError):
                    continue' '                except (FileNotFoundError, NotADirectoryError):
                    return None, ("fail", "a lane cwd is gone")'   # repointed r7, again at #642's 3.14 fix
# #642 full run on Python 3.14: a strict realpath refusal is not "nothing there"; the text fold is looked at
m "a strict refusal holds nothing"     $L '                    os.lstat(os.path.realpath(f[4]))' '                    raise FileNotFoundError'
m "an unreadable fold holds nothing"   $L '                except OSError as e:
                    return None, ("fail", f"a lane' '                except OSError as e:
                    continue
                    return None, ("fail", f"a lane'
# no mutant for the realpath OSError after the spelling's stat: a refusal (a loop, a refused search) already stops the
# spelling's stat, so only a race between the two reaches it (kept as defense, like the base's)
# --- xreview #631 r3: repointed (views and users rewritten; the final pass gained the owner re-read) and new ---------
m "a process cwd does not keep"     $L '            if hit(cwd):' '            if False:'
m "an open file does not keep"      $L '                if hit(target):' '                if False:'
# "an uninspectable cwd is no use" is folded into "every refused cwd is skipped" (#648: the same mutation of the new text)
m "a live thread is not read"       $L '    return [base] + [f"{base}/task/{t}" for t in tids]' '    return [base]'
m "an unreadable task list is skipped" $L '    except GONE:
        tids = []' '    except OSError:
        tids = []'
m "the scan stops at a holder"      $L '            if hit(cwd):
                found = found or pid' '            if hit(cwd):
                return pid, unknown'
m "no final busy re-read"           $L '        why = free(path)
        if why == "stat":' '        why = None
        if why == "stat":'
m "a live leader hides its threads" $L '    base = f"{proc}/{pid}"
    try:
        tids' '    base = f"{proc}/{pid}"
    try:
        os.readlink(f"{base}/cwd")
        return [base]
    except GONE:
        pass
    try:
        tids'
m "a cwd hit skips the fds"         $L '            if hit(cwd):
                found = found or pid' '            if hit(cwd):
                found = found or pid
                continue'
m "a holder skips the other threads" $L '                if hit(target):
                    found = found or pid' '                if hit(target):
                    found = found or pid
                    bad = True
                    break'
m "a cwd holder skips the other threads" $L '            if hit(cwd):
                found = found or pid' '            if hit(cwd):
                found = found or pid
                break'
m "no table pass at the end"        $L '        _, unread = users(proc, None)' '        unread = 0'
m "an unreadable table at the end is ok" $L '    if unread < 0:
        return "fail"' '    if False:
        return "fail"'
m "a non-regular git config no origin" $L '        raise OSError(f"{cfg}: not a regular file")' '        return None'
m "no owner re-read in the final pass" $L '                owner = owner_of(path, os.path.basename(path), owners)
            except OSError:
                by_stat += 1
                continue
            kept.append((r[0], field(owner)) + r[2:])' '                pass
            except OSError:
                by_stat += 1
                continue
            kept.append(r)'
m "a moved base is not seen"        $L '    if moved:
        return "fail"' '    if False:
        return "fail"'
m "a base linked in place is not seen" $L 'moved = os.path.realpath(raw_base) != base or ' 'moved = '
# r4: the base's own identity; the raw spelling walked at the start and again in the final pass
m "a base replaced in place is not seen" $L ' or (stb.st_dev, stb.st_ino) != (st.st_dev, st.st_ino)' ''
m "the raw base is not walked"     $L '        st_raw = os.stat(raw_base)' '        st_raw = st'
m "the raw base is not walked again" $L '        os.stat(raw_base)   # the spelling' '        pass   # the spelling'
# r5: the raw spelling before absence; root; the final pass with no row
m "a refused raw spelling reads as absent" $L '    except FileNotFoundError:
        st_raw = None
    except OSError as e:' '    except OSError:
        st_raw = None
    except ValueError as e:'
m "an absent raw spelling is fine"  $L '    if st_raw is None or (st_raw.st_dev, st_raw.st_ino) != (st.st_dev, st.st_ino):
        return "fail", f"{field(raw_base)}' '    if st_raw is not None and (st_raw.st_dev, st_raw.st_ino) != (st.st_dev, st.st_ino):
        return "fail", f"{field(raw_base)}'   # repointed #641 r3: NOT APPLIED since #631 r7 copied the line for lane cwds
m "an absent raw lane cwd is fine"  $L '        if st_raw is None or (st_raw.st_dev' '        if st_raw is not None and (st_raw.st_dev'   # #641 r3: its twin
m "no root read"                    $L '            if root is not None and hit(root):' '            if False:'
# repointed (r4 added the refused_by_design skip to this except, so the old text no longer matched: NOT APPLIED)
m "an unreadable root is fine"      $L '            except OSError as e:
                if refused_by_design(v, me, e):
                    continue   # the cwd read, then the view turned unreadable by design (non-dumpable, a setuid exec)
                unknown += 1
                break
            if root is not None' '            except OSError:
                root = None
            if root is not None'
m "no lane re-read with no row"     $L '    lane_cwds, failed = lane_cwds_or_fail(list_secs, err_path)
    if failed:
        return failed
    # the base itself again' '    lane_cwds, failed = lane_cwds_or_fail(list_secs, err_path) if rows else (lane_cwds, None)
    if failed:
        return failed
    # the base itself again'
m "no base re-check with no row"    $L '    if moved:
        return "fail", f"{fbase} moved' '    if moved and rows:
        return "fail", f"{fbase} moved'
# r6: the base's readability in the final pass
m "an unreadable base at the end is fine" $L '        os.listdir(base)
    except OSError as e:
        return "fail", f"could not read {fbase}' '        pass
    except OSError as e:
        return "fail", f"could not read {fbase}'
# no mutant for the raw/resolved identity mismatch with both present: no input reaches it once the raw spelling walks
# (kept as defense)
# r7: a lane cwd is walked by the kernel as recorded, and must be the dir it resolves to
m "a lane cwd's spelling is not walked" $L '            st_raw = os.stat(f[4])' '            st_raw = os.stat(os.path.realpath(f[4]))'
m "a lane cwd refused counts as absent" $L '        except (FileNotFoundError, NotADirectoryError):
            st_raw = None
        except OSError as e:' '        except OSError:
            st_raw = None
        except ValueError as e:'
m "a lane cwd's identity is not compared" $L '        if st_raw is None or (st_raw.st_dev, st_raw.st_ino) != (st.st_dev, st.st_ino):
            return None' '        if False:
            return None'
# #640 r1: rules the suite did not pin (each case pins what the code already did; the mutant shows the case sees it)
m "no .git/HEAD in the git state"      $L 'GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/refs/heads")' 'GIT_STATE = (".git", ".git/index", ".git/logs/HEAD", ".git/refs/heads")'
m "no .git/index in the git state"     $L 'GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/refs/heads")' 'GIT_STATE = (".git", ".git/HEAD", ".git/logs/HEAD", ".git/refs/heads")'
m "no .git/logs/HEAD in the git state" $L 'GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/refs/heads")' 'GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/refs/heads")'
m "no .git/refs/heads in the git state" $L 'GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/refs/heads")' 'GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD")'
m "origin's owner/name not looked up"  $L 'for k in (repo[1], repo[0]):' 'for k in (repo[0],):'
m "the first owner prefix wins"        $L 'if len(k) > len(best) and' 'if not best and'
m "a thread's root is not read"        $L 'root = os.readlink(f"{v}/root")' 'root = os.readlink(f"{v}/root") if v == f"{proc}/{pid}" else None'
m "du counts other filesystems"        $L '"du", "-skx", "--", path' '"du", "-sk", "--", path'
m "the row hides the metadata limit"   docs/CHECKS.md 'a metadata-only change such as a chmod are not seen' 'a metadata-only change such as a chmod is seen'
m "the measurer hides the metadata limit" $L 'neither is a change of metadata only' 'so is a change of metadata only'
# #640 r2: the run's own files never under the base; stdout printed with printf
m "the run's files may go under the base" $L '        why = under_base(p)
        if why == UNDER:' '        why = ""
        if why == UNDER:'   # repointed r5: under_base(); #648
m "the stderr file may go under the base" $L 'for what, p in (("list file", out_path), ("stderr file", err_path)):' 'for what, p in (("list file", out_path),):'   # repointed r5
m "an alias of the base is not resolved" $L '    d = os.path.realpath(os.path.dirname(path) or ".")' '    d = os.path.dirname(path) or "."'   # repointed r5, #641 r2
m "a destination's .. is folded by text first" $L '    d = os.path.realpath(os.path.dirname(path) or ".")' '    d = os.path.realpath(os.path.dirname(os.path.abspath(path)))'   # #641 r2
m "the checks dir's .. is folded by text first" $S 'r=$(realpath -m -- "$2" && printf x)' 'r=$(realpath -m -L -- "$2" && printf x)'   # #641 r2
# #640 r3: the checks dir too, and the guard before the absent-base write
# #640 r4: the checks dir is the wrapper's, checked before the measurer runs (r3's measurer-side flag retired)
m "the wrapper does not check the checks dir" $S 'if [ "$sbase" = / ] || [ "$sdir" = "$sbase" ] || [[ "$sdir" == "$sbase"/* ]]; then' 'if false; then'
# "a checks dir under the base is still published" (the text check's return 1 dropped) is retired as equivalent
# (#648): the mount check right after it refuses every dir the text check refuses (same device, a place under the
# base's), so the run still prints the text check's reason and publishes nothing. The text check stays as the first,
# cheaper guard with its own message; dropping BOTH is the mutant below.
m "neither the text nor the mount check refuses a checks dir" $S '"$sbase" >&2
    return 1
  fi' '"$sbase" >&2
  fi' \
  '  why=$(python3 -I "$ROOT/scripts/lib/srv_wt_stale.py" --mount-check "$sbase" "$sdir" 2>/dev/null); rc=$?' '  why=; rc=0'
m "/ does not hold the checks dir"      $S '[ "$sbase" = / ] || [ "$sdir"' '[ "$sdir"'
m "a checks dir equal to the base is not caught" $S '[ "$sdir" = "$sbase" ] || [[' '[['
m "the checks dir is not resolved"       $S 'canon sdir "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}"' 'sdir=${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}'   # repointed r5
# #640 r5: every byte of a name kept; the guard again before publishing
m "a name's trailing newline is stripped" $S 'r=$(realpath -m -- "$2" && printf x) || return 1' 'r=$(realpath -m -- "$2") || return 1'
m "no re-check before publishing"       $S 'guard || exit 1
# and the destinations again' '# and the destinations again'   # repointed #641 r3, r5
# #641 r1: the publisher holds the base dir's identity and walks the checks dir's ancestors against it
m "the publisher holds no base identity" $S 'BID=$(stat -c '"'"'%d:%i'"'"' -- "$sbase" 2>/dev/null) || BID=; }' 'BID=; }'
m "the publisher takes the identity again" $S '[ -n "$BID_SET" ] || { BID_SET=1;' '{ BID_SET=1;'
m "the publisher does not walk up"       $S '    p=${p%/*}; p=${p:-/}' '    break'
m "the publisher's identity is not compared" $S '&& [ "$id" = "$BID" ]; then' '&& false; then'
m "the guard skips an absent base"     $L '        why = under_base(p)
        if why == UNDER:' '        why = under_base(p) if os.path.exists(base) else ""
        if why == UNDER:'   # repointed r5, #642 post-merge r1
# r5: each writer checks its dir against the base again
m "the list writer does not check again" $L '    why = under_base(dest)
    if why:
        raise OSError(1, why)
' ''   # repointed r6, #641 r3
m "the stderr writer does not check again" $L '    if under_base(dest):
        return False
' ''   # repointed #641 r3
# r6: a base moved, linked or renamed during the run is seen by each writer
m "the base as given is not resolved again" $L '        if os.path.realpath(r) not in BASE:' '        if False:'
m "the base's identity is not walked"   $L '    while BASE_ID:' '    while False:'
m "the base's identity is never recorded" $L '    BASE_ID[:] = [(st.st_dev, st.st_ino)]
' ''
m "an ancestor that cannot be read is skipped" $L '        except OSError:
            return "its dir could not be checked against the base"' '        except OSError:
            pass'
# #641 r3: every destination is created and written through its resolved dir, never its spelling
m "the list writer creates by its spelling" $L '    dest = physical(out_path)' '    dest = out_path'
m "the stderr writer creates by its spelling" $L '    dest = physical(err_path)' '    dest = err_path'
m "the checks dir is published by its spelling" $S 'export DREAMTEAM_CHECKS_DIR="$CDIR"' ':'
m "the items are read through the list's spelling" $S 'export CHECK_LINE_ITEMS=$od' 'export CHECK_LINE_ITEMS="$DREAMTEAM_SRVWT_OUT"'   # repointed #642 r1
# #641 r4: each pointer in a fact names where the file was written
m "the list is named by its spelling"   $L '    os.replace(tmp, dest)
    return dest' '    os.replace(tmp, dest)
    return out_path'   # repointed #641 r5: the writer returns what it wrote
m "the stderr is named by its spelling" $L '(its stderr is in {field(physical(err_path))})' '(its stderr is in {field(err_path)})'
# #641 r5: a destination that is the check's own published file, or both one file, is a fail before the measurer
m "the list clash is not caught"        $S '[ "$po" = "$cd/$NAME.$x" ] && clash=' 'false && clash='
m "the stderr clash is not caught"      $S '[ "$pe" = "$cd/$NAME.$x" ] && clash=' 'false && clash='
m "a checks dir of / keeps its slash"    $S 'local po pe x cd=${CDIR%/}' 'local po pe x cd=$CDIR'   # #641 r6
m "one file for both is fine"           $S '[ "$po" = "$pe" ] && clash=' 'false && clash='
m "a clash still runs the measurer"     $S 'if [ -n "$clash" ]; then
  st=fail; fact=$clash
else' 'if false; then
  st=fail; fact=$clash
else'
m "the clash is not checked again"     $S 'clash_check
if [ -n "$clash" ]; then st=fail; fact=$clash; unset CHECK_LINE_ITEMS; fi' ':'
m "a destination's dir is not resolved" $S '  canon d "$dd" || return 1' '  d=$dd'
m "the line is echoed to stdout"      scripts/lib/check-line.sh "  printf '%s\\n' \"\$line\"   # never echo" "  echo \"\$line\"   # never echo"
m "the list is not called a sample" docs/CHECKS.md 'listed per owner as a sample, never a lock' 'listed per owner, never a lock'
m "the sums are not called a summary" $L 'per-owner sums are a summary of it' 'per-owner sums are it'
# #642 post-merge r1 (2): the items path of a list file directly in / (its dir part is empty, which is /)
m "the items dir is realpath of its text"  $S '  if pdest od "$DREAMTEAM_SRVWT_OUT"; then export CHECK_LINE_ITEMS=$od; else unset CHECK_LINE_ITEMS; fi' '  o=$DREAMTEAM_SRVWT_OUT; case "$o" in */*) ;; *) o=./$o ;; esac
  if canon od "${o%/*}"; then export CHECK_LINE_ITEMS="${od%/}/${o##*/}"; else unset CHECK_LINE_ITEMS; fi'
# #642 post-merge r1 (1): the base through another mount, from the mount table, fail closed. The mapping itself (the
# device compared, the mount root joined, the longest mount point, the later line on a tie) is seen only by a real
# bind mount: those mutants are in tests/perturb-srv-wt-stale-bind.sh, run through the live probe
m "the writers do not ask the mount table" $L '    why = mount_alias(d)
    if why:
        return why
' ''
m "an unreadable mount table is fine"      $L '        table = mount_table()
        if table is None:
            return NO_TABLE' '        table = mount_table()
        if table is None:
            return ""'   # repointed #648 r1: the table is read only when none is passed in
m "a mount table line it cannot parse is skipped" $L '            return None
        rows.append' '            continue
        rows.append'
m "main's first check drops the mount reason" $L '        if why:
            return "fail", f"the {what} {field(p)}: {why}: the check never writes there"' '        if False:
            return "fail", f"the {what} {field(p)}: {why}: the check never writes there"'
m "the guard does not ask the mount table" $S '  why=$(python3 -I "$ROOT/scripts/lib/srv_wt_stale.py" --mount-check "$sbase" "$sdir" 2>/dev/null); rc=$?' '  why=; rc=0'
m "the guard passes a failed mount check"  $S '  if [ "$rc" -ne 0 ] || [ -n "$why" ]; then' '  if [ -n "$why" ]; then'
# #648 r2: no overlay is written through, and a base on one refuses every write
m "an overlay destination is allowed"   $L '    if md[5] == "overlay":' '    if False:'
m "a base on an overlay is allowed"     $L '    if mb[5] == "overlay":' '    if False:'
m "a loop device is written"            $L '    if dest and major == LOOP_MAJOR:
        return ON_LOOP, None' '    if False:
        return ON_LOOP, None'   # repointed r4 (the loop major, now in block_nodes)
# "the loop major is not asked" merged into the mutant above at r4: the major is the one loop test left; nbd/ublk
# name mutants retired at r4 (the PCI-bus rule replaced the name list)
m "a partition's parent device is not walked" $L '        rp = os.path.dirname(rp)
    try:' '        pass
    try:'
m "a stacked device's slaves are not walked" $L '    return all(walk_dev(os.path.join(rp, "slaves", n), nodes, bottoms, depth + 1) for n in names)' '    return True'
# "the mount's source is not asked" retired at r3: the source was asked only for anonymous-device filesystems (btrfs),
# which the type allowlist now refuses before any device is read
m "slaves that cannot be listed are fine" $L '    except OSError:
        return False
    if not names:' '    except OSError:
        names = []
    if not names:'
m "an unknown device is fine"           $L '    if not walk_dev(os.path.join(sb, m[2]), nodes, bottoms):
        return NO_DEV, None' '    if not walk_dev(os.path.join(sb, m[2]), nodes, bottoms) and False:
        return NO_DEV, None'
m "any bus is a disk's (r4)"            $L '            if not PCI_ROOT.fullmatch(rel[0]):' '            if False:'
m "an ext external journal is not asked (r4)" $L '    if md[5] in EXT_FS and any(' '    if False and any('
m "journal_path is not asked (r4)"     $L 'in ("journal_dev", "journal_path")' 'in ("journal_dev",)'
m "a tmpfs may swap (r4)"               $L '    if md[5] == "tmpfs" and "noswap" not in keys:' '    if False:'
m "shared storage is not asked (r4)"    $L '        if nb is not None and shares(nd, nb):' '        if False:'
m "a whole disk is not its partitions' storage (r4)" $L '    return bool(a & b) or any(os.path.dirname(x) in b for x in a) or any(os.path.dirname(x) in a for x in b)' '    return bool(a & b)'
m "the base's device may be unreadable (r4)" $L '        why, nb = block_nodes(mb, False)
        if why:' '        why, nb = block_nodes(mb, False)
        if False:'
# #648 r3: only types the table ties to one block device, for the destination and the base
m "btrfs is written"                    $L 'FS_OK = BLOCK_FS + ("tmpfs",)' 'FS_OK = BLOCK_FS + ("tmpfs", "btrfs")'
m "tmpfs is not written"                $L 'FS_OK = BLOCK_FS + ("tmpfs",)' 'FS_OK = BLOCK_FS'
m "any destination type is written"     $L '    if md[5] not in FS_OK:
        return ON_OTHER_FS' '    if False:
        return ON_OTHER_FS'
m "any base type is fine"               $L '    if mb[5] not in FS_OK:
        return BASE_OTHER_FS' '    if False:
        return BASE_OTHER_FS'
m "xfs log devices are not asked"       $L '    if md[5] == "xfs" and any(' '    if False and any('
m "an xfs realtime device is not asked" $L 'in ("logdev", "rtdev")' 'in ("logdev",)'
m "a device unknown to sysfs is fine"   $L '    if depth > 16 or not os.path.lexists(path):
        return False' '    if depth > 16:
        return False
    if not os.path.lexists(path):
        return True'   # repointed r4 (walk_dev)
m "an anonymous block device is fine"   $L '    if major == "0":
        return NO_DEV, None' '    if major == "0":
        return "", None'   # repointed r4
# no mutant for "an empty table is a table" alone: an empty read is also a read without a final newline, which is
# refused by the same parse; nor for the helper's exit 1 on a reason alone, since the guard refuses on the printed
# reason too (both kept as belts)
# 12-24 live run: a process the kernel refuses by design is the stated limit, anything else refused stays unknown
m "a non-dumpable process is unknown"    $L '        if os.lstat(f"{view}/cwd").st_uid != me:
            return True' '        if os.lstat(f"{view}/cwd").st_uid != me:
            return False'
m "a process with a capability is unknown" $L '    return theirs is not None and mine is not None and theirs & ~mine != 0' '    return False'
m "every refused cwd is skipped"         $L '                if refused_by_design(v, me, e):
                    continue   # this view only' '                if True:
                    continue   # this view only'   # repointed #648 r1, and again for the root and fd branches below
# 12-24 08:26 live run: a cwd read, then the root or the fds refused by design (a process turning non-dumpable between
# the reads). No "a refused root is never by design": no fixture makes readlink of root alone refuse (EACCES needs the
# view dir unsearchable, which refuses the cwd first); the root branch's control is the EINVAL case
m "every refused root is skipped"       $L '                if refused_by_design(v, me, e):
                    continue   # the cwd read, then' '                if True:
                    continue   # the cwd read, then'
m "every refused fd dir is skipped"     $L '                if refused_by_design(v, me, e):
                    continue   # the kernel guards' '                if True:
                    continue   # the kernel guards'
m "a refused fd dir is never by design" $L '                if refused_by_design(v, me, e):
                    continue   # the kernel guards' '                if False:
                    continue   # the kernel guards'
m "every refused fd entry is skipped"   $L '                    if refused_by_design(v, me, e):
                        break   # this view only, as above' '                    if True:
                        break   # this view only, as above'
m "a refused fd entry is never by design" $L '                    if refused_by_design(v, me, e):
                        break   # this view only, as above' '                    if False:
                        break   # this view only, as above'
# #648 r1 points 2, 4, 7 (point 6, the caller's effective set, has no mutant: the test runs with no capabilities, so
# permitted and effective are equal there)
m "a line with extra fields parses"     $L '        if (len(f) != sep + 4 or' '        if (len(f) < sep + 4 or'
m "the ids need not be numbers"         $L 'or not f[0].isdigit() or not f[1].isdigit() or' 'or'
m "a table cut short parses"            $L 'or len(data) > MOUNTINFO_CAP or not data.endswith(b"\n"):' 'or len(data) > MOUNTINFO_CAP:'
m "a base that cannot be stat'ed skips the mount check" $L '    if not BASE:
        return ""
    if table is None:' '    if not BASE:
        return ""
    try:
        os.stat(BASE[0])
    except OSError:
        return ""
    if table is None:'
m "any cwd error is by design"          $L '    if err.errno not in (errno.EACCES, errno.EPERM):
        return False
' ''
# transient unknown (Flow row e00d5dbf): a vanished view is gone, an unknown is read again, the unknowns are named
m "a vanished view is unknown"          $L '    except GONE:
        return True   # the process or view ended since the refusal: gone, which the caller skips (not unknown)' '    except GONE:
        return False'
m "an unknown is not read again"        $L 'hit2, bad = inspect(proc, pid, me, real)' 'hit2, bad = False, bad'
m "a process gone at the re-read counts" $L 'bad = None   # it ended between the two reads: gone' 'pass'
m "the re-read hit is dropped"          $L 'hit = hit or hit2' 'pass'
m "unknowns are never named"            $L '    if len(UNKNOWN_SEEN) >= SEEN_CAP or any(s[0] == pid for s in UNKNOWN_SEEN):
        return' '    return'
m "more than three are named"           $L 'SEEN_CAP = 3' 'SEEN_CAP = 99'
m "one process is named twice"          $L ' or any(s[0] == pid for s in UNKNOWN_SEEN):' ':'
m "a comm is printed raw"               $L 'SAFE_COMM.sub("_", name)[:15]' 'name[:15]'
# no mutant for the shallow recency limit: it is documented and pinned by a case, not a rule
echo "perturb srv-wt-stale: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
