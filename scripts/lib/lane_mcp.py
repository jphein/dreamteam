#!/usr/bin/env python3
"""lane_mcp.py: write a lane's MCP and plugin allowlist into its settings sidecar (Flow 47114ed6).

    lane_mcp.py <lane> <sidecar> <default.json> <per-lane.json, or "" for none>

Called by scripts/lane-launch.sh before the launch; launch() passes the sidecar to claude as --settings, and the
boot relaunch reuses it, so a running session is never edited.

What it writes (proved on Claude Code 2.1.358 with a throwaway `claude -p --settings ... --output-format
stream-json --verbose` start, reading the init event's tools and mcp_servers):
  disableClaudeAiConnectors  true when the lane keeps no claude.ai connector (340 -> 54 tools in that start)
  deniedMcpServers           when the lane names connectors, connectors stay on and every OTHER catalogued one is
                             denied by its server name "claude.ai <Name>" (a deny by the tool-prefix form
                             claude_ai_<Name> did nothing in the same test; allowedMcpServers from --settings
                             refused every server, whatever names it held, so it is not used)
  enabledPlugins             false for each catalogued plugin that is not allowed (54 -> 29 tools, 43 -> 1 server),
                             and true for every plugin in the default's plugins_allowed, in every mode (a host with no
                             per-lane file too): a stale false an earlier writer left never keeps a required plugin
                             (dreamteam, whose hooks are the lane's guards) off
Every other key of an existing sidecar is kept. A catalogued plugin the lane allows loses any false entry. A
connector added to the account later and missing from the catalog is still off for every lane that names no
connector (disableClaudeAiConnectors), but is not denied for a lane that names some: keep the catalog current.

A per-lane entry: {"lanes": {"<lane>": {"connectors": ["Gmail", ...] | "all", "plugins": ["x@y", ...]}}}. A name in
the default's local_servers (claude-in-chrome: a local MCP server, not a claude.ai connector; neither setting above
touches it, proved the same way) is kept as it is and does not turn connectors on. Any other name that is not in
connector_catalog is refused: a lane gains a connector only by a line naming it, never by a typo or a guess.
The lead's entry is "lead" (scripts/lead-launch.sh).
A host with NO per-lane file (the path is missing, or given as "") gets the FULL set, never a refusal (Sen 2026-12-25
20:24): the allowlist keys an earlier launch wrote (disableClaudeAiConnectors, deniedMcpServers, a catalogued plugin's
false) are taken out of the sidecar, every other key stays, and the summary line says "no lane-mcp file".
Refused (exit 1, one line on stderr, the sidecar untouched): a file that is not the JSON this expects, a
default whose plugin_catalog holds dreamteam@... (its hooks are the lane's guards) or whose plugins_allowed lacks
it, an existing sidecar that is not a JSON object, or one that is a symlink, not a regular file, not this user's,
or writable by group or others. Exit 0 prints one summary line on stdout.
"""
import json
import os
import stat
import sys
import tempfile


def die(msg):
    print("lane_mcp: " + msg, file=sys.stderr)
    sys.exit(1)


def strs(v, what):
    if not isinstance(v, list) or not all(isinstance(x, str) and x for x in v):
        die("%s must be a list of names" % what)
    return v


def load(path, what):
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except (OSError, ValueError) as e:
        die("%s %s could not be read as JSON (%s)" % (what, path, e.__class__.__name__))
    if not isinstance(d, dict):
        die("%s %s is not a JSON object" % (what, path))
    return d


def main(argv):
    if len(argv) != 4:
        die("usage: lane_mcp.py <lane> <sidecar> <default.json> <per-lane.json or ''>")
    lane, sidecar, dpath, lpath = argv
    d = load(dpath, "the default")
    c_allowed = strs(d.get("connectors_allowed", []), "connectors_allowed")
    c_catalog = strs(d.get("connector_catalog", []), "connector_catalog")
    local = strs(d.get("local_servers", []), "local_servers")
    p_allowed = strs(d.get("plugins_allowed", []), "plugins_allowed")
    p_catalog = strs(d.get("plugin_catalog", []), "plugin_catalog")
    if any(p.split("@")[0] == "dreamteam" for p in p_catalog) or not any(p.split("@")[0] == "dreamteam" for p in p_allowed):
        die("the default would turn the dreamteam plugin off (its hooks are the lane's guards): refused")
    entry = {}
    full = not lpath or not os.path.lexists(lpath)
    if not full:
        loc = load(lpath, "the per-lane lane-mcp file")
        lanes = loc.get("lanes", {})
        if not isinstance(lanes, dict):
            die("the per-lane lane-mcp file: lanes must be an object")
        entry = lanes.get(lane, {})
        if not isinstance(entry, dict):
            die("the per-lane lane-mcp file: the entry for %s must be an object" % lane)
    conns = entry.get("connectors", [])
    if full:
        conns = "full"
    elif conns != "all":
        conns = [c for c in c_allowed + strs(conns, "connectors of " + lane) if c not in local]
        unknown = [c for c in conns if c not in c_catalog]
        if unknown:
            die("connectors of %s: %s is not in connector_catalog (add it there, or fix the name): refused"
                % (lane, ", ".join(unknown)))
    plugs = set(p_allowed) | set(strs(entry.get("plugins", []), "plugins of " + lane))

    s = {}
    if os.path.lexists(sidecar):
        st = os.lstat(sidecar)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o022:
            die("the sidecar %s is a symlink, not a regular file, not this user's, or writable by others: refused" % sidecar)
        s = load(sidecar, "the sidecar")
    if conns == "full":
        s.pop("disableClaudeAiConnectors", None)
        s.pop("deniedMcpServers", None)
        csay = "no lane-mcp file on this host (%s): the full set" % (lpath or "none given")
    elif conns == "all":
        s["disableClaudeAiConnectors"] = False
        s.pop("deniedMcpServers", None)
        csay = "claude.ai connectors all on"
    elif not conns:
        s["disableClaudeAiConnectors"] = True
        s.pop("deniedMcpServers", None)
        csay = "claude.ai connectors off"
    else:
        s["disableClaudeAiConnectors"] = False
        s["deniedMcpServers"] = [{"serverName": "claude.ai " + c} for c in c_catalog if c not in conns]
        csay = "claude.ai connectors kept: %s (%d others denied)" % (", ".join(conns), len(s["deniedMcpServers"]))
    ep = s.get("enabledPlugins", {})
    if not isinstance(ep, dict):
        die("the sidecar's enabledPlugins is not an object")
    off = []
    for p in p_catalog:
        if full or p in plugs:
            if ep.get(p) is False:
                del ep[p]
        else:
            ep[p] = False
            off.append(p)
    for p in p_allowed:   # required plugins (dreamteam's hooks are the lane's guards) are forced on, whatever was there
        ep[p] = True
    s["enabledPlugins"] = ep

    dirn = os.path.dirname(os.path.abspath(sidecar))
    fd, tmp = tempfile.mkstemp(prefix=".settings.", dir=dirn)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(s, indent=2) + "\n")
        os.replace(tmp, sidecar)
    except OSError as e:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        die("the sidecar %s could not be written (%s)" % (sidecar, e.__class__.__name__))
    print("MCP allowlist: %s; plugins off: %s" % (csay, ", ".join(off) or "none"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
