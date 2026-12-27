#!/usr/bin/env bash
# dreamteam — perturb-lane-workdir.sh (by hand, not under run.sh): each mutant of scripts/lib/lane_workdir.py must turn
# tests/test-lane-workdir.sh red. A mutant that does not apply is reported as NOT APPLIED (it tests nothing).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
status=0

mutant() { # name, python-literal old, python-literal new: on a copy of scripts/
  local name="$1" old="$2" new="$3" d="$TMP/m"
  rm -rf "$d"; mkdir -p "$d"; cp -r "$ROOT/scripts" "$d/scripts"
  if ! python3 -I -c 'import sys; p,o,n=sys.argv[1:4]; s=open(p).read(); assert s.count(o)==1; open(p,"w").write(s.replace(o,n))' "$d/scripts/lib/lane_workdir.py" "$old" "$new" 2>/dev/null; then
    echo "NOT APPLIED  $name"; status=1; return
  fi
  if LANE_WORKDIR_SH="$d/scripts/lane-workdir.sh" bash "$ROOT/tests/test-lane-workdir.sh" >"$TMP/out" 2>&1; then
    echo "SURVIVED     $name"; status=1
  else
    echo "red (killed) $name: $(grep -c '  FAIL' "$TMP/out") failing checks"
  fi
}

mutant "a synced result is made anyway" 'r = under(want, roots)' 'r = None'
mutant "the config's folders are not read" '        out.append(p)' '        pass'
mutant "names are not checked" 'if not NAME.fullmatch(n):' 'if False:'
mutant "'..' applied before symlinks (abspath first)" 'cur = p if os.path.isabs(p) else os.path.join(os.getcwd(), p)' 'cur = os.path.abspath(p)'
mutant "symlinks followed in the walk" 'os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd' 'os.O_RDONLY | os.O_DIRECTORY, dir_fd=fd'
mutant "an existing wide dir is accepted" 'if stat.S_IMODE(st.st_mode) & 0o077:' 'if False:'
mutant "an unparseable config is skipped" '        raise Refuse(f"the Syncthing config {c} cannot be read' '        return []
        raise Refuse(f"the Syncthing config {c} cannot be read'
mutant "an unexpected XML root is accepted" 'if root.tag != "configuration":' 'if False:'
mutant "the no-config warning dropped" '        if not found:' '        if False:'
mutant "the state dir is not checked" 'if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) & 0o022:' 'if False:'
mutant "dir identity not compared after the walk" 'if (now.st_dev, now.st_ino) != walked:' 'if False:'
mutant "an uninterpretable folder is dropped" '        if not os.path.isabs(p):' '        if not os.path.isabs(p) and False:'
mutant "a stat error on a config counts as absent" '            return False                        # truly absent (everything before it resolved)
        except OSError as e:' '            return False                        # truly absent (everything before it resolved)
        except PermissionError:
            return False
        except OSError as e:'
mutant "an empty override counts as unset" 'if "LANE_WORKDIR_SYNCTHING_CONFIG" in os.environ:' 'if os.environ.get("LANE_WORKDIR_SYNCTHING_CONFIG"):'
mutant "resolution not strict" 'r = os.path.realpath(cur, strict=True)' 'r = os.path.realpath(cur)'
mutant "a relative XDG value falls back silently" 'raise Refuse(f"{var}={v!r} is not an absolute path")' 'return os.path.join(home(), default)'
mutant "a dangling symlink on the way accepted" 'raise Refuse(f"cannot resolve {p}: {cur} is or holds a dangling symlink")' 'pass'
mutant "a '..' after a missing name accepted" 'if ".." in tail:' 'if False:'
mutant "an old Python not refused" 'if ver < (3, 10):' 'if False:'
mutant "XDG_CONFIG_HOME not validated under an override" '        xdg("XDG_CONFIG_HOME", ".config")       # validated' '        pass       # validated'
mutant "--check does not resolve the state dir" '        resolve(state_home)                     # as strict' '        pass                     # as strict'
mutant "a dangling link on the way to the default config read as absent" 'raise Refuse(f"the Syncthing config {c} is behind' 'return False; (f"the Syncthing config {c} is behind'
mutant "the config walk follows links (stat, not lstat)" '            st = os.lstat(nxt)' '            st = os.stat(nxt)'
# the shell wrapper's own version check (round 5): on a copy of scripts/, the probe made always true
d="$TMP/m"; rm -rf "$d"; mkdir -p "$d"; cp -r "$ROOT/scripts" "$d/scripts"
if python3 -I -c 'import sys; p,o,n=sys.argv[1:4]; s=open(p).read(); assert s.count(o)==1; open(p,"w").write(s.replace(o,n))' "$d/scripts/lane-workdir.sh" \
    "python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null ||" 'true ||' 2>/dev/null; then
  if LANE_WORKDIR_SH="$d/scripts/lane-workdir.sh" bash "$ROOT/tests/test-lane-workdir.sh" >"$TMP/out" 2>&1; then
    echo "SURVIVED     the wrapper's version check dropped"; status=1
  else
    echo "red (killed) the wrapper's version check dropped: $(grep -c '  FAIL' "$TMP/out") failing checks"
  fi
else
  echo "NOT APPLIED  the wrapper's version check dropped"; status=1
fi
exit "$status"
