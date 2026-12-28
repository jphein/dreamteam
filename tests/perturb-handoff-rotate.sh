#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the HANDOFF rotation (scripts/lib/handoff_rotate.py) and of
# its launch from scripts/compact-guard.sh, each applied to a COPY of the repo's scripts; each must turn
# tests/test-handoff-rotate.sh red. A mutation whose text is not found exactly once prints NOT APPLIED and fails
# the harness. The unmutated copy runs first and must be green (the control).
# Python: PYTHONDONTWRITEBYTECODE=1, a fresh PYTHONPYCACHEPREFIX per run, and every interpreter the suite starts
# runs with -B (friction row 537: a mutant must never run an earlier break's bytecode).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hrot.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
# test-perturb-bytecode.sh wants this exact line; suite() still gives each run its own fresh prefix
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
J="${PERTURB_JOBS:-3}"; [[ "$J" =~ ^[1-8]$ ]] || J=3   # mutants run J at a time (each in its own copy and temp dirs)
n=0
copy() {   # copy <dir>: what the suite reads (scripts, tests, the config)
  mkdir -p "$1" && cp -r "$R/scripts" "$R/tests" "$1/" && cp "$R/config.json" "$1/"
}
suite() {   # suite <n>: the suite on copy <n>; rc
  PYTHONPYCACHEPREFIX="$T/pyc-$1" CLAUDE_PLUGIN_ROOT="$T/r$1" timeout 300 nice -n 10 bash "$T/r$1/tests/test-handoff-rotate.sh" >"$T/out$1" 2>&1
}
m() {   # m <label> <file under scripts/> <old> <new>
  n=$((n + 1)); local k=$n
  copy "$T/r$k" || { printf '%s\tNOT APPLIED (copy failed)\n' "$1" > "$T/res$k"; return; }
  OLD="$3" NEW="$4" python3 -I -B - "$T/r$k/scripts/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then printf '%s\tNOT APPLIED\n' "$1" > "$T/res$k"; return; fi
  # a mutant that does not even parse would be red for the wrong reason: it tests nothing
  case "$2" in
    *.py) python3 -I -B -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$T/r$k/scripts/$2" 2>/dev/null ;;
    *) bash -n "$T/r$k/scripts/$2" 2>/dev/null ;;
  esac || { printf '%s\tNOT APPLIED (does not parse)\n' "$1" > "$T/res$k"; return; }
  while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do wait -n; done
  ( if suite "$k"; then printf '%s\tSTILL GREEN\n' "$1"; else printf '%s\tred (%s checks)\n' "$1" "$(grep -c '^FAIL' "$T/out$k")"; fi > "$T/res$k"; rm -rf -- "$T/r$k" ) &
}
copy "$T/r0"
if suite 0; then echo "control (no mutation): green"; else echo "control (no mutation): RED, harness void"; tail -n 5 "$T/out0"; exit 1; fi

P=lib/handoff_rotate.py
m "fenced ## counts as a heading"      $P '        if m:
            mark = m.group(1)' '        if False and m:
            mark = m.group(1)'
m "### ends the block"                 $P 'H2 = re.compile(rb"##(?!#)(?:[ \t]|\r?$)")' 'H2 = re.compile(rb"##+(?:[ \t]|\r?$)")'
m "RESUME need not be first"           $P '            if not RESUME.match(ln):' '            if False:'
m "no heading: whole file is the block" $P '        return b"", b"", "no RESUME heading (no ## heading at all)"' '        return data, b"", ""'
m "block runs to the end of the file"  $P '            end = i
            break' '            pass'
m "200 lines counts as over"           $P 'if kept > max_lines else ""' 'if kept >= max_lines else ""'
m "over the limit not on stderr"       $P 'f"({len(rest)} bytes) to {aname}{note}{over}{aside}"), bool(over)' 'f"({len(rest)} bytes) to {aname}{note}{over}{aside}"), False'
m "line limit default not 200"        $P 'DEFAULT_LINES = 200' 'DEFAULT_LINES = 201'
m "line limit not from the config"     $P '        msg, loud = rotate(p, max_lines, when)' '        msg, loud = rotate(p, 200, when)'
m "no dedupe after a stopped run"      $P '        dup = already_archived(rfd, size0, rest, sha)' '        dup = False'
m "dedupe ignores the sha"             $P ' and f"sha256 {sha} -->".encode() in last' ''
m "no marker line"                     $P '            payload = sep + marker + rest' '            payload = sep + rest'
m "no newline before a new marker"     $P '            sep = b"" if size0 == 0 or pread_all(rfd, 1, size0 - 1) == b"\n" else b"\n"' '            sep = b""'
m "archive not verified"               $P '            if os.fstat(rfd).st_size != size0 + len(payload) or pread_all(rfd, len(payload), size0) != payload:' '            if False:'
m "HANDOFF not re-read"                $P "or read_all(fd2) != data:" ":"
m "archive overwritten, not appended"  $P '                afd, ast = open_plain(aname, dfd, os.O_WRONLY | os.O_APPEND)' '                afd, ast = open_plain(aname, dfd, os.O_WRONLY)'
m "archive name without the day"       $P "aname = f\"{base[:-3]}-archive-{time.strftime('%Y%m%d'" "aname = f\"{base[:-3]}-archive-{time.strftime('%Y%m'"
m "whole file written back"            $P '        write_all(tfd, keep)' '        write_all(tfd, data)'
m "mode not kept"                      $P '        os.fchmod(tfd, stat.S_IMODE(st.st_mode))' '        pass'
m "lock not taken"                     $P '            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return f"{path}: locked' '            pass
        except OSError:
            return f"{path}: locked'
m "symlinks followed"                  $P '    fd = os.open(name, flags | os.O_NOFOLLOW |' '    fd = os.open(name, flags |'
m "not a regular file accepted"        $P '        if not stat.S_ISREG(st.st_mode):
            raise OSError(errno.EINVAL' '        if False:
            raise OSError(errno.EINVAL'
m "session id not matched"             $P '                  if len(f) >= 4 and f[3] == sid)   # records' '                  if len(f) >= 4)   # records'
m "ambiguous record picks one"         $P '    if len(hits) > 1:' '    if False:'
m "another lane's files rotated"       $P '    for p in lanes[lane]:' '    for p in [q for v in lanes.values() for q in v]:'
m "disabled ignored"                   $P '    if not enabled or not lanes:' '    if not lanes:'
m "overlay error ignored"              $P '    if err:
        raise ConfigError(err)' '    if False:
        raise ConfigError(err)'
m "path with .. accepted"              $P ' or os.path.normpath(p) != p:' ':'
m "relative path accepted"             $P '            if not os.path.isabs(p) or "\n" in p' '            if "\n" in p'
m "any file name accepted"             $P '            if not RX_BASE.fullmatch(base) or RX_ARCHIVE.search(base):
                raise' '            if False:
                raise'
m "hook not fail-open"                 $P '            log(f"failed ({type(e).__name__}: {clean(e, 160)}); nothing more rotated", True)
        return 0' '            log(f"failed ({type(e).__name__}: {clean(e, 160)}); nothing more rotated", True)
        return 1'
m "not-JSON payload raises"            $P '    except ValueError:
        log("the hook payload is not JSON; nothing rotated", True)
        return' '    except KeyError:
        pass'
# xreview #556 r1 items 1-3: the archive name, the atomic swap, a durable archive on the dedupe path
m "dedupe path not made durable"       $P '                durable(afd, "archive")   # proves' '                pass   # proves'
m "archive name not checked"           $P '        if not names(aname, dfd, ast):   # the archive NAME must still' '        if False:   # the archive NAME must still'
m "no recovery after the swap"         $P '        if not names(aname, dfd, ast):   # replaced between the check' '        if False:   # replaced between the check'
m "plain rename, no swap"              $P '        exchange(tmp, base, dfd)     # one atomic swap' '        os.rename(tmp, base, src_dir_fd=dfd, dst_dir_fd=dfd)     # one atomic swap'
m "swapped-out file not compared"      $P '            same = (ost.st_dev, ost.st_ino) == (st.st_dev, st.st_ino) and read_all(ofd) == data' '            same = True'
m "writer's file not put back"         $P '            exchange(prev, base, dfd)
            left, rolled = None, True' '            pass
            left, rolled = None, True'
m "old file not kept as .prev"         $P '                move_new(left, prev, dfd)   # the old file stays' '                os.unlink(left, dir_fd=dfd)   # the old file stays'
# xreview #556 r2 items 1, 2: an earlier .prev is always kept under a new name (never replaced or removed, whatever its
# timestamps), and what a swap back returns is kept, never unlinked
m "an earlier .prev is removed"        $P '        move_new(prev, name, dfd)
    except FileNotFoundError:' '        os.unlink(prev, dir_fd=dfd)
    except FileNotFoundError:'
m "the timestamp rule is back"         $P '    name = f"{prev}-{time.strftime' '    pst = os.stat(prev, dir_fd=dfd, follow_symlinks=False) if os.path.lexists(os.path.join(f"/proc/self/fd/{dfd}", prev)) else None
    if pst and stat.S_ISREG(pst.st_mode) and pst.st_mtime_ns < pst.st_ctime_ns:
        os.unlink(prev, dir_fd=dfd)
        return ""
    name = f"{prev}-{time.strftime'
m "the swap-back copy is unlinked"     $P '            move_new(prev, kept_as, dfd)' '            os.unlink(prev, dir_fd=dfd)'
# xreview #556 r3 item 1: the temp name is ours only once the exclusive create succeeded
m "a taken temp name is ours"          $P '        tname = f".{base}.rotate-{os.getpid()}-{secrets.token_hex(4)}"' '        tname = tmp = f".{base}.rotate-{os.getpid()}-{secrets.token_hex(4)}"'
# xreview #556 r1 item 4 (round 1 fixes): the registry is read whole and its records are counted
m "registry rc ignored"                $P '    if r.returncode != 0:   # a record it refused' '    if False:   # a record it refused'
m "records collapsed to lane names"    $P '    hits = sorted(f[0] for f in (ln.split("\t") for ln in r.stdout.decode("utf-8", "replace").splitlines())
                  if len(f) >= 4 and f[3] == sid)   # records' '    hits = sorted(set(f[0] for f in (ln.split("\t") for ln in r.stdout.decode("utf-8", "replace").splitlines())
                  if len(f) >= 4 and f[3] == sid))   # records'
G=compact-guard.sh
m "PreCompact does not rotate"         $G '    handoff_rotation >/dev/null || true
' ''
m "PostCompact rotates too"            $G '  PostCompact)
' '  PostCompact)
    handoff_rotation >/dev/null || true
'
m "rotation error not reported"        $G '  if [ -n "$err" ]; then case "$err" in "$p"*) ;; *) err="$p$err";; esac; printf '"'"'%s\n'"'"' "$err" >&2
  elif [ "$rc" != 0 ]; then echo "${p}didn'"'"'t finish (timed out or failed, rc $rc)" >&2; fi
  return 0
}

case "$EVENT" in' '  return 0
}

case "$EVENT" in'
wait
red=0; notred=0; na=0
for k in $(seq 1 "$n"); do
  IFS=$'\t' read -r label res < "$T/res$k" || { label="mutant $k"; res="NO RESULT"; }
  echo "$label: $res"
  case "$res" in red*) red=$((red+1));; "NOT APPLIED"*) na=$((na+1));; *) notred=$((notred+1));; esac
done
echo "perturb handoff-rotate: $red red, $notred still green or no result, $na not applied (of $n)"
[ "$notred" = 0 ] && [ "$na" = 0 ]
