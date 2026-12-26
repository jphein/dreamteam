#!/usr/bin/env bash
# probe-lane-mcp.sh (by hand, not under run.sh: it starts the REAL claude, which needs a login and the network):
# a lane launched through lane-launch.sh gets none of the excluded MCP servers in its tool list (Flow 47114ed6).
# How: lane-launch.sh runs against a temp registry with a tmux stub, so nothing is really started; the probe takes
# the exact --settings argument that launch would hand to claude, then starts the real claude -p with it and reads
# the stream-json "init" event (its tools and mcp_servers), cut right after that line. A POSITIVE CONTROL first: the
# same claude without the lane's settings must list at least one claude.ai connector tool, or the instrument cannot
# see what it is meant to find, and the probe says so (exit 3) instead of passing.
# Exit: 0 no excluded server in the lane's list · 1 an excluded server is there (or the launch passed no settings)
#       · 3 the control saw no connector (no conclusion) · 2 setup failed.
set -u
R=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/plmcp.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
mkdir -p "$T/bin" "$T/work" "$T/st" "$T/cwd"; mkdir -m 700 "$T/lanes"
printf '{"lanes": {}}\n' > "$T/lanes/lane-mcp.json"   # a host file with no entry for the probe lane: the fleet default (no file = the full set)
cat > "$T/bin/tmux" <<'EOS'
#!/usr/bin/env bash
[ "$1" = -L ] && shift 2
case "$1" in
  has-session) exit 1 ;;
  new-session) printf '%s\n' "$*" > "$TMUX_STUB/new-session"; echo "%41" ;;
  display) echo "probe-lane:0.0" ;;
  *) exit 1 ;;
esac
EOS
chmod +x "$T/bin/tmux"
env -u TMUX -u TMUX_PANE "PATH=$T/bin:$PATH" "TMUX_STUB=$T/st" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_CHECK_HOST=probehost" \
  "DREAMTEAM_CLAUDE_PROJECTS=$T/projects" "LANE_RELAUNCH_SCOPE=off" "DREAMTEAM_LANE_MCP=$T/lanes/lane-mcp.json" \
  bash "$R/scripts/lane-launch.sh" probe-lane --cwd "$T/work" > "$T/out" 2> "$T/err" || { echo "probe: lane-launch failed: $(cat "$T/err")"; exit 2; }
s=$(grep -o -- '--settings "[^"]*"' "$T/st/new-session" | head -n 1 | sed 's/^--settings "//; s/"$//')
init() {  # init <outfile> [claude args...]: the init event of a real claude -p run from an empty cwd
  local o=$1; shift
  (cd "$T/cwd" && timeout -k 5 120 claude -p "ok" --output-format stream-json --verbose --max-turns 1 "$@" 2>/dev/null \
    | grep -m1 -F '"subtype":"init"') > "$o"
}
excluded() { jq -r '[.tools[] | select(test("^mcp__(claude_ai_|plugin_claude-for-nonprofits_)"))] | length' "$1" 2>/dev/null; }
init "$T/control.json"
c=$(excluded "$T/control.json")
[ -n "$c" ] && [ "$c" -gt 0 ] || { echo "probe: CONTROL saw no claude.ai connector tool (got '${c:-no init}'): this account or binary cannot show the effect, no conclusion"; exit 3; }
[ -n "$s" ] || { echo "probe: RED: the launch passed no --settings to claude (control: $c excluded tools without settings)"; exit 1; }
init "$T/lane.json" --settings "$s"
n=$(excluded "$T/lane.json"); tools=$(jq -r '.tools | length' "$T/lane.json" 2>/dev/null)
servers=$(jq -r '[.mcp_servers[].name] | join(", ")' "$T/lane.json" 2>/dev/null)
[ "$n" = 0 ] || { echo "probe: RED: $n excluded tools still listed with the lane's settings (control: $c); servers: $servers"; exit 1; }
echo "probe: ok: the lane's tool list has 0 excluded tools (control without its settings: $c); $tools tools; servers: $servers"
