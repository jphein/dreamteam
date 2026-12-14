#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/plugin-cache-check.sh, applied to a COPY of the script
# in a scratch dir; each must turn tests/test-plugin-cache-check.sh red. A mutation whose text is not found exactly
# once prints NOT APPLIED and fails the harness (a mutant that is not applied tests nothing).
set -uo pipefail
# The readability mutant needs a normal user: as root the unreadable-directory case is skipped by the suite, so this runner refuses to run as root.
[ "$(id -u)" != 0 ] || { echo "perturb-plugin-cache-check: refusing to run as root (the unreadable-directory mutant cannot go red)"; exit 2; }
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-plugcache.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
red=0; notred=0; na=0
m() {   # m <label> <old> <new>      (ONLY=<regex> runs just the labels that match)
  [ -z "${ONLY:-}" ] || [[ "$1" =~ $ONLY ]] || return 0
  rm -rf -- "${T:?}/root"; mkdir -p "$T/root/scripts/lib" || exit 2
  cp "$R/scripts/plugin-cache-check.sh" "$T/root/scripts/" && cp "$R/scripts/lib/check-line.sh" "$T/root/scripts/lib/" || exit 2
  OLD="$2" NEW="$3" python3 -I - "$T/root/scripts/plugin-cache-check.sh" <<'PY'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
PY
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if bash -n "$T/root/scripts/plugin-cache-check.sh" 2>/dev/null \
     && ! CLAUDE_PLUGIN_ROOT="$T/root" PLUGCACHE_SCRIPT="$T/root/scripts/plugin-cache-check.sh" timeout 300 bash "$R/tests/test-plugin-cache-check.sh" >/dev/null 2>&1; then
    echo "$1: red"; red=$((red+1))
  else echo "$1: STILL GREEN (or not built)"; notred=$((notred+1)); fi
}
m "a missing cache is present"                 '        except FileNotFoundError:
            return "missing", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat a path component"' '        except FileNotFoundError:
            return "present", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat a path component"'
m "an unreadable dir is present"               '        os.listdir(p)' '        pass'
m "a symlink component is followed"            '        if stat.S_ISLNK(m):
            return "unknown", "installPath contains a symlink"' '        if False:
            pass'
m "a path outside the cache dir is judged"     'if p == root or not p.startswith(root + "/"):' 'if False:'
m "a .. component is accepted and paths not normalised" '    if ".." in path.split("/"):
        return "unknown", "installPath has a .. component"
    p = os.path.normpath(path)' '    p = path'
m "no path-shape or containment check at all" '    if "\0" in path or not os.path.isabs(path):
        return "unknown", "installPath is not an absolute path"
    try:
        os.fsencode(path)
    except (UnicodeError, ValueError, OverflowError):
        return "unknown", "installPath cannot be encoded as a file name"
    if ".." in path.split("/"):
        return "unknown", "installPath has a .. component"
    p = os.path.normpath(path)
    if p == root or not p.startswith(root + "/"):
        return "unknown", "installPath is not under the plugins cache dir"' '    p = path'
m "only the first entry is examined"           'for i, e in enumerate(entries):' 'for i, e in enumerate(entries[:1]):'
m "an unresolved marketplace is skipped"       'bad.append("%s unknown (marketplace %s not resolved)" % (k, esc(m))); continue' 'skipped += len(entries); continue'
m "everything is skipped as not a directory"   'if src != "directory":' 'if src != "directory" or True:'
m "control characters are not escaped"         's = "".join(c if 0x20 <= ord(c) < 0x7f else "\\x%02x" % ord(c) for c in s)' 's = s'
m "DEL passes unescaped" '0x20 <= ord(c) < 0x7f' '0x20 <= ord(c) < 0x80'
m "unreadable json is not caught"              'except Exception as e:' 'except OSError as e:'
m "problems are published ok"                  'print("warn\t" + "; ".join(bad)' 'print("ok\t" + "; ".join(bad)'
m "usage argument accepted"                    '[ "$#" -eq 0 ] ||' 'true ||'
m "the script starts calling git"              'pj, ch = sys.argv[1], sys.argv[2]' 'pj, ch = sys.argv[1], sys.argv[2]; os.system("git --version >/dev/null 2>&1")'
m "settings.json marketplaces not read"        'for src in (mk, extra):' 'for src in (mk,):'
m "a non-object entry is ignored"              'bad.append("%s unknown (entry is not an object)" % label); continue' 'continue'
m "the truncation marker is not counted"       's[:n - 3] + "..."' 's[:n] + "..."'
m "the home, plugins and cache dirs may be symlinks" '        if stat.S_ISLNK(m):
            return "unknown", "the claude home, plugins or cache dir is a symlink"' '        if False:
            pass'
m "only the cache dir itself is lstat-checked"  'for anc in (os.path.abspath(ch), os.path.join(os.path.abspath(ch), "plugins"), root):' 'for anc in (root,):'
m "the cache dir itself may be a symlink"       'for anc in (os.path.abspath(ch), os.path.join(os.path.abspath(ch), "plugins"), root):' 'for anc in (os.path.abspath(ch), os.path.join(os.path.abspath(ch), "plugins")):'
m "a fixture file is truncated"                '        os.listdir(p)' '        os.listdir(p)
        for d, _, fs in os.walk(p):
            for f in fs: open(os.path.join(d, f), "w").close()'
m "a surrogate path is not caught"             '    try:
        os.fsencode(path)
    except (UnicodeError, ValueError, OverflowError):
        return "unknown", "installPath cannot be encoded as a file name"' '    pass'
m "the registry file is truncated"             'inst, err = load(pj)' 'inst, err = load(pj); open(pj, "w").close()'
m "a file is created next to the registry"     'inst, err = load(pj)' 'inst, err = load(pj); open(pj + ".x", "w").close()'
m "the marketplaces json is truncated"         'st, _ = load(os.path.join(ch, "settings.json"))' 'st, _ = load(os.path.join(ch, "settings.json")); open(os.path.join(ch, "plugins", "known_marketplaces.json"), "w").close()'
m "a deeply nested json file is not caught"    'except Exception as e:' 'except (OSError, ValueError) as e:'
m "a missing ancestor is present"              '        except FileNotFoundError:
            return "missing", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat the plugins cache path"' '        except FileNotFoundError:
            return "present", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat the plugins cache path"'
m "a missing ancestor is unknown, not missing" '        except FileNotFoundError:
            return "missing", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat the plugins cache path"' '        except FileNotFoundError:
            return "unknown", "x"
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat the plugins cache path"'
m "an absent cache warns again"                '            absent += 1   # a directory marketplace loads from its source dir; an absent cache is no defect' '            bad.append("%s cache missing%s" % (label, v))'
m "an absent cache is not counted"             '            absent += 1   # a directory' '            pass   # a directory'
m "an absent cache is reported as present"     '            absent += 1   # a directory' '            ok_n += 1   # a directory'
m "an existing cache keeps the old wording"    'parts.append("%d present, unused (source loads)" % ok_n)' 'parts.append("%d present and readable" % ok_n)'
m "an existing cache is not counted in the detail" 'if ok_n:
    parts.append' 'if False:
    parts.append'
m "the absent count is left out of the detail" 'if absent:
    parts.append' 'if False:
    parts.append'
echo "----"; echo "perturb-plugin-cache-check: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
