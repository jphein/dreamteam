#!/usr/bin/env bash
# dreamteam — CHECK plugin-cache: does each directory-marketplace plugin's cache copy match its source repo?
# (TOOLING-FRICTION 2026-11-11 "dreamteam plugin install": the cache sat at a July commit while the repo moved on,
# so teammates loaded stale skills and hooks.)  READ-ONLY: nothing is updated, fetched or written but the CHECK line.
#
#   plugin-cache-check.sh        judge every plugin in installed_plugins.json whose marketplace is a DIRECTORY
#
# For each such plugin, against the repo's LOCAL ref origin/main (else main; no network):
#   ok        the cache's recorded gitCommitSha is origin/main, or, when none is recorded, every tracked file of the
#             plugin hashes (git blob hash) the same in the cache as on origin/main
#   stale     N commits behind, and the files that differ. With a recorded sha N is rev-list sha..origin/main. Without
#             one N is found by content: the newest of the last 300 commits at which the cache's differing files
#             match; none found says "more than 300 commits behind or diverged"
#   cache missing   the installPath is not a directory
#   unknown   the reason: unreadable json, marketplace file unreadable, repo without origin/main, a sha the repo
#             does not know, a plugin source path that is not in the repo
# A marketplace that is not a directory (github, git, url) is SKIPPED and counted, never judged.
#
# Line:  CHECK plugin-cache ok   · 2 plugins match origin/main, 3 skipped (not a directory marketplace) · every 10 min, owner Sen
#        CHECK plugin-cache warn · dreamteam@dreamteam stale (12 commits behind, 5 files differ: a, b, …); … · …
#        warn covers stale, cache missing and unknown: an unjudged plugin is not an ok one.
# Seams: DREAMTEAM_PLUGINS_JSON (installed_plugins.json, default <home>/plugins/installed_plugins.json),
#        DREAMTEAM_CLAUDE_HOME (default ~/.claude; known_marketplaces.json under plugins/, settings.json).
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

res=$(timeout 60 python3 -I - "$PJ" "$CH" <<'PY'
import hashlib, json, os, subprocess, sys

pj, ch = sys.argv[1], sys.argv[2]
LIMIT = 300

def load(p):
    try:
        with open(p, encoding="utf-8") as f:
            return json.load(f), None
    except (OSError, ValueError) as e:
        return None, type(e).__name__

def git(repo, *a, inp=None):
    r = subprocess.run(["git", "-C", repo, *a], capture_output=True, input=inp, timeout=30)
    return r.returncode, r.stdout

def blob_hash(path):
    try:
        if os.path.islink(path):
            data = os.readlink(path).encode()
        else:
            with open(path, "rb") as f:
                data = f.read()
    except OSError:
        return None
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()

inst, err = load(pj)
if not isinstance(inst, dict) or not isinstance(inst.get("plugins"), dict):
    print("warn\tinstalled_plugins.json unknown (%s)" % (err or "no plugins object"))
    sys.exit(0)

mk, _ = load(os.path.join(ch, "plugins", "known_marketplaces.json"))
mk_bad = mk is None or not isinstance(mk, dict)
st, _ = load(os.path.join(ch, "settings.json"))
extra = st.get("extraKnownMarketplaces") if isinstance(st, dict) else None

def market_source(m):
    for src in (mk if not mk_bad else None, extra):
        if isinstance(src, dict) and isinstance(src.get(m), dict):
            s = src[m].get("source")
            if isinstance(s, dict):
                return s
    return None

ok_n = skipped = 0
bad = []
for key, entries in sorted(inst["plugins"].items()):
    pname, _, m = key.partition("@")
    if not isinstance(entries, list) or not entries or not isinstance(entries[0], dict):
        bad.append("%s unknown (no install entry)" % key); continue
    e = entries[0]
    s = market_source(m)
    if s is None:
        if mk_bad and not extra:
            bad.append("%s unknown (marketplaces file unreadable)" % key)
        else:
            skipped += 1   # no directory source on record: not ours to judge
        continue
    if s.get("source") != "directory":
        skipped += 1; continue
    repo = s.get("path")
    cache = e.get("installPath")
    if not isinstance(repo, str) or not os.path.isdir(repo) or not isinstance(cache, str):
        bad.append("%s unknown (repo path or installPath missing)" % key); continue
    if not os.path.isdir(cache):
        bad.append("%s cache missing (%s)" % (key, os.path.basename(cache.rstrip("/")) or cache)); continue
    ref = None
    for cand in ("refs/remotes/origin/main", "refs/heads/main"):
        rc, out = git(repo, "rev-parse", "--verify", "-q", cand + "^{commit}")
        if rc == 0:
            ref = out.decode().strip(); break
    if ref is None:
        bad.append("%s unknown (repo has no origin/main)" % key); continue
    # plugin subdirectory inside the repo: marketplace.json plugins[].source, default the root
    sub = ""
    mj, _ = load(os.path.join(repo, ".claude-plugin", "marketplace.json"))
    if isinstance(mj, dict):
        for p in mj.get("plugins") or []:
            if isinstance(p, dict) and p.get("name") == pname and isinstance(p.get("source"), str):
                sub = os.path.normpath(p["source"]).strip("./") if p["source"] not in (".", "./") else ""
    if sub.startswith("..") or os.path.isabs(sub):
        bad.append("%s unknown (plugin source path leaves the repo)" % key); continue
    sha = e.get("gitCommitSha")
    if isinstance(sha, str) and sha:
        if sha == ref:
            ok_n += 1; continue
        rc, _ = git(repo, "cat-file", "-e", sha + "^{commit}")
        if rc != 0:
            bad.append("%s unknown (recorded sha %s is not in the repo)" % (key, sha[:8])); continue
        rc, out = git(repo, "rev-list", "--count", "%s..%s" % (sha, ref))
        n = int(out.decode().strip() or 0) if rc == 0 else None
        if n == 0:
            ok_n += 1; continue
        rc, out = git(repo, "diff", "--name-only", "-z", sha, ref, "--", sub or ".")
        files = [f for f in out.decode(errors="replace").split("\0") if f] if rc == 0 else []
        shown = ", ".join(files[:3]) + (", ..." if len(files) > 3 else "")
        bad.append("%s stale (%s commits behind, %d files differ: %s)" % (key, n, len(files), shown)); continue
    # no recorded sha: compare tracked files by blob hash
    rc, out = git(repo, "ls-tree", "-r", "-z", ref, "--", sub or ".")
    if rc != 0:
        bad.append("%s unknown (cannot list origin/main)" % key); continue
    tracked = {}
    for rec in out.split(b"\0"):
        if not rec: continue
        meta, _, path = rec.partition(b"\t")
        mode, typ, h = meta.decode().split()
        if typ != "blob": continue
        p = path.decode(errors="replace")
        rel = os.path.relpath(p, sub) if sub else p
        tracked[rel] = h
    if not tracked:
        bad.append("%s unknown (plugin source path is not in the repo)" % key); continue
    diff = {}
    for rel, h in tracked.items():
        ch_h = blob_hash(os.path.join(cache, rel))
        if ch_h != h:
            diff[rel] = ch_h   # None = missing from the cache
    if not diff:
        ok_n += 1; continue
    files = sorted(diff)
    # find the commit the cache matches: the differing files must hash as the cache has them
    rc, out = git(repo, "rev-list", "-n", str(LIMIT), ref)
    commits = out.decode().split() if rc == 0 else []
    n = None
    if commits:
        q = "".join("%s:%s\n" % (c, (sub + "/" if sub else "") + f) for c in commits for f in files)
        rc, out = git(repo, "cat-file", "--batch-check", inp=q.encode())
        lines = out.decode(errors="replace").split("\n")
        if rc == 0 and len(lines) >= len(commits) * len(files):
            for i, c in enumerate(commits):
                match = True
                for j, f in enumerate(files):
                    ln = lines[i * len(files) + j].split()
                    have = ln[0] if len(ln) >= 3 and ln[1] == "blob" else None
                    if have != diff[f]:
                        match = False; break
                if match:
                    n = i; break
    shown = ", ".join(files[:3]) + (", ..." if len(files) > 3 else "")
    behind = ("%d commits behind" % n) if n is not None else "more than %d commits behind or diverged" % LIMIT
    bad.append("%s stale (%s, %d files differ: %s)" % (key, behind, len(files), shown))

if bad:
    tail = " ; %d ok" % ok_n if ok_n else ""
    print("warn\t" + "; ".join(bad) + tail + (", %d skipped" % skipped if skipped else ""))
else:
    msg = "%d plugin%s match origin/main" % (ok_n, "" if ok_n == 1 else "s")
    if skipped: msg += ", %d skipped (not a directory marketplace)" % skipped
    if ok_n == 0 and not skipped: msg = "no plugins installed from a directory marketplace"
    print("ok\t" + msg)
PY
) || res=$'warn\tthe comparison could not run (python or git failed)'
st="${res%%$'\t'*}"; fact="${res#*$'\t'}"
case "$st" in ok|warn) ;; *) st=warn; fact="the comparison printed nothing usable" ;; esac
check_line "$NAME" "$st" "$fact" "$OWNER"
