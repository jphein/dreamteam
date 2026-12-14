#!/usr/bin/env bash
# dreamteam — CHECK plugin-cache: is each installed directory-marketplace plugin's cache directory PRESENT and READABLE?
# (TOOLING-FRICTION 2026-11-11 "dreamteam plugin install".)  READ-ONLY: nothing is updated, fetched or written but the
# CHECK line.
#
# WHAT THIS CHECK CLAIMS, exactly: "cache present and readable for each installed plugin". Never "intact", never
# "matches". OUT OF SCOPE AND NOT CLAIMED: comparing the cache with its source (recorded sha against contents, file
# hashes, commits behind, staleness). A cache can be present, readable and months old and this check says ok; the
# staleness half of the friction row stays open (Sen's ruling on PR 400). This script does not call git at all, so no
# git config, hook, fsmonitor or lazy fetch can run from it.
#
#   plugin-cache-check.sh        judge every entry (ALL scopes, not the first) of every plugin in installed_plugins.json
#
# Per entry:
#   present     installPath is a real directory under <claude home>/plugins/cache (no symlink below that root, no
#               ".." component, no escape) that can be listed
#   missing     installPath is lexically inside the cache dir but does not exist
#               (also when <home>, <home>/plugins or the cache dir itself does not exist)
#   unreadable  it exists as a directory but cannot be listed
#   unknown     the reason: installPath absent, relative, outside the cache dir, containing a symlink or "..", not a
#               directory; an entry that is not an object; the marketplace not resolvable in known_marketplaces.json
#               or settings.json extraKnownMarketplaces, or its config unreadable
# A marketplace POSITIVELY identified as not a directory (source.source is a string other than "directory": github,
# git, url, ...) is skipped and counted. An unresolved marketplace is unknown, never skipped.
# The claude home, <home>/plugins and <home>/plugins/cache must themselves be real directories (lstat, no symlink);
# a symlink at any of them makes every entry unknown.
# KNOWN GAPS, out of scope on purpose (a read-only informational check run by the home's owner): a mount or bind-mount
# crossing under the cache dir is not detected; a check-to-use race (something replacing a path component during the run)
# is not defended; any actor of the same uid is trusted. The line claims only "present and readable at the time of the read".
# Marketplace config: <home>/plugins/known_marketplaces.json first, then <home>/settings.json.
#
# Line:  CHECK plugin-cache ok   · 2 plugins cache present and readable, 3 skipped (not a directory marketplace) · every 10 min, owner Sen
#        CHECK plugin-cache warn · p@m cache missing (1.0.0); q@m unknown (installPath contains a symlink) · …
#        warn covers missing, unreadable and unknown: an unjudged plugin is not an ok one.
# Every value taken from JSON is escaped (C0, DEL, C1, ESC, CR, LF, tab become \xNN) and cut to at most 100 characters including the "..." marker, so the
# result is ONE physical line.
# Seams: DREAMTEAM_PLUGINS_JSON (installed_plugins.json, default <home>/plugins/installed_plugins.json),
#        DREAMTEAM_CLAUDE_HOME (default ~/.claude).
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
[ "$#" -eq 0 ] || { echo "usage: plugin-cache-check.sh" >&2; exit 22; }

NAME="$(check_name plugin-cache)"
OWNER="every 10 min, owner Sen"
CH="${DREAMTEAM_CLAUDE_HOME:-$HOME/.claude}"
PJ="${DREAMTEAM_PLUGINS_JSON:-$CH/plugins/installed_plugins.json}"

res=$(timeout 30 python3 -I - "$PJ" "$CH" <<'PY'
import json, os, stat, sys

pj, ch = sys.argv[1], sys.argv[2]

def esc(v, n=100):
    s = str(v).encode("utf-8", "backslashreplace").decode("ascii", "backslashreplace")
    s = "".join(c if 0x20 <= ord(c) < 0x7f else "\\x%02x" % ord(c) for c in s)
    return s if len(s) <= n else s[:n - 3] + "..."

def load(p):
    try:
        with open(p, encoding="utf-8") as f:
            return json.load(f), None
    except Exception as e:   # RecursionError, MemoryError, bad encodings: unreadable, never a traceback
        return None, type(e).__name__

inst, err = load(pj)
if not isinstance(inst, dict) or not isinstance(inst.get("plugins"), dict):
    print("warn\tinstalled_plugins.json unknown (%s)" % esc(err or "no plugins object"))
    sys.exit(0)

mk, _ = load(os.path.join(ch, "plugins", "known_marketplaces.json"))
st, _ = load(os.path.join(ch, "settings.json"))
extra = st.get("extraKnownMarketplaces") if isinstance(st, dict) else None
root = os.path.join(os.path.abspath(ch), "plugins", "cache")

def market_source(m):
    for src in (mk, extra):
        if isinstance(src, dict) and isinstance(src.get(m), dict):
            s = src[m].get("source")
            if isinstance(s, dict) and isinstance(s.get("source"), str):
                return s["source"]
    return None

def judge(path):
    """-> (state, reason): present | missing | unreadable | unknown"""
    if not isinstance(path, str) or not path:
        return "unknown", "no installPath"
    if "\0" in path or not os.path.isabs(path):
        return "unknown", "installPath is not an absolute path"
    try:
        os.fsencode(path)
    except (UnicodeError, ValueError, OverflowError):
        return "unknown", "installPath cannot be encoded as a file name"
    if ".." in path.split("/"):
        return "unknown", "installPath has a .. component"
    p = os.path.normpath(path)
    if p == root or not p.startswith(root + "/"):
        return "unknown", "installPath is not under the plugins cache dir"
    for anc in (os.path.abspath(ch), os.path.join(os.path.abspath(ch), "plugins"), root):
        try:
            m = os.lstat(anc).st_mode
        except FileNotFoundError:
            return "missing", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat the plugins cache path"
        if stat.S_ISLNK(m):
            return "unknown", "the claude home, plugins or cache dir is a symlink"
        if not stat.S_ISDIR(m):
            return "unknown", "the claude home, plugins or cache dir is not a directory"
    cur = root
    for comp in p[len(root) + 1:].split("/"):
        cur = os.path.join(cur, comp)
        try:
            m = os.lstat(cur).st_mode
        except FileNotFoundError:
            return "missing", ""
        except (OSError, ValueError, OverflowError):
            return "unreadable", "cannot stat a path component"
        if stat.S_ISLNK(m):
            return "unknown", "installPath contains a symlink"
        if not stat.S_ISDIR(m):
            return "unknown", "installPath is not a directory"
    try:
        os.listdir(p)
    except (OSError, ValueError, OverflowError):
        return "unreadable", ""
    return "present", ""

ok_n = skipped = 0
bad = []
for key, entries in sorted(inst["plugins"].items()):
    k = esc(key)
    if not isinstance(entries, list) or not entries:
        bad.append("%s unknown (no install entries)" % k); continue
    _, _, m = str(key).partition("@")
    src = market_source(m)
    if src is None:
        bad.append("%s unknown (marketplace %s not resolved)" % (k, esc(m))); continue
    if src != "directory":
        skipped += len(entries); continue
    for i, e in enumerate(entries):
        label = k if len(entries) == 1 else "%s#%d" % (k, i + 1)
        if not isinstance(e, dict):
            bad.append("%s unknown (entry is not an object)" % label); continue
        state, why = judge(e.get("installPath"))
        ver = e.get("version")
        v = " %s" % esc(ver, 30) if isinstance(ver, str) and ver else ""
        if state == "present":
            ok_n += 1
        elif state == "missing":
            bad.append("%s cache missing%s" % (label, v))
        elif state == "unreadable":
            bad.append("%s cache unreadable%s%s" % (label, v, " (%s)" % why if why else ""))
        else:
            bad.append("%s unknown (%s)" % (label, esc(why)))

tail = ", %d skipped (not a directory marketplace)" % skipped if skipped else ""
if bad:
    print("warn\t" + "; ".join(bad) + ("; %d present and readable" % ok_n if ok_n else "") + tail)
elif ok_n == 0 and not skipped:
    print("ok\tno plugins installed from a directory marketplace")
else:
    print("ok\t%d cache dir%s present and readable%s" % (ok_n, "" if ok_n == 1 else "s", tail))
PY
) || res=$'warn\tthe check could not run (python failed)'
st="${res%%$'\t'*}"; fact="${res#*$'\t'}"
case "$st" in ok|warn) ;; *) st=warn; fact="the check printed nothing usable" ;; esac
check_line "$NAME" "$st" "$fact" "$OWNER"
