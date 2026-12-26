#!/usr/bin/env bash
# lane-launch.sh: each lane starts with an allowlist of MCP servers and plugins (Flow 47114ed6). The fleet default
# (config/lane-mcp.json) turns the claude.ai connectors off and the catalogued plugins that are not allowed off; a
# lane's own entry (the host-local lane-mcp.json beside the registry) may name connectors or plugins it keeps. The
# result is written into the lane's settings sidecar, which launch() passes as --settings (and the boot relaunch
# reuses), never into a running session. Hermetic: a temp registry, a tmux stub, the real registry script.
# Last line: "lane-launch-mcp: N passed, M failed"; exit 1 on any FAIL.
set -u
R=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/llmcp.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
P=0; F=0
ok() { P=$((P + 1)); echo "PASS: $1"; }
bad() { F=$((F + 1)); echo "FAIL: $1"; }
mkdir -p "$T/bin" "$T/work" "$T/st"
cat > "$T/bin/tmux" <<'EOS'
#!/usr/bin/env bash
# tmux stub: new-session records its arguments and prints a pane id; nothing else exists
ST="$TMUX_STUB"
for a in "$@"; do case "$a" in -L) ;; esac; done
[ "$1" = -L ] && shift 2
case "$1" in
  has-session) exit 1 ;;
  new-session) printf '%s\n' "$*" > "$ST/new-session"; [ ! -e "$ST/fail" ] || exit 1; echo "%41" ;;
  display) n=$(cat "$ST/name" 2>/dev/null); echo "$n:0.0" ;;
  *) exit 1 ;;
esac
EOS
chmod +x "$T/bin/tmux"
CAT='{"connectors_allowed": [], "connector_catalog": ["Canva", "Gmail", "Notion", "Google Calendar"],
"plugins_allowed": ["dreamteam@dreamteam", "mempalace@mempalace"],
"plugin_catalog": ["claude-for-nonprofits@synced", "small-business@synced"]}'
printf '%s\n' "$CAT" > "$T/default.json"
E=(env -u TMUX -u TMUX_PANE "PATH=$T/bin:$PATH" "TMUX_STUB=$T/st" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_CHECK_HOST=hosta"
   "DREAMTEAM_CLAUDE_PROJECTS=$T/projects" "LEAD_LAUNCH_ENV=/etc/lane-env.sh" "LANE_RELAUNCH_SCOPE=off"
   "DREAMTEAM_LANE_MCP_DEFAULT=$T/default.json" "DREAMTEAM_LANE_MCP=$T/lanes/lane-mcp.json")
mkdir -m 700 "$T/lanes"
launch_lane() {  # launch_lane <name> [env...]: a fresh launch of <name>; output in $T/out, $T/err
  local n=$1; shift
  rm -f "$T/st/new-session"; printf '%s' "$n" > "$T/st/name"
  "${E[@]}" "$@" bash "$R/scripts/lane-launch.sh" "$n" --cwd "$T/work" > "$T/out" 2> "$T/err"
}
side() { cat "$T/lanes/$1.settings" 2>/dev/null; }
jqs() { jq -r "$2" "$T/lanes/$1.settings" 2>/dev/null; }

# 1. the fleet default: connectors off, the catalogued plugins that are not allowed off, the sidecar passed to claude
launch_lane alpha; rc=$?
[ "$rc" = 0 ] && [ "$(jqs alpha .disableClaudeAiConnectors)" = true ] \
  && [ "$(jqs alpha '.enabledPlugins["claude-for-nonprofits@synced"]')" = false ] \
  && [ "$(jqs alpha '.enabledPlugins["small-business@synced"]')" = false ] \
  && [ "$(jqs alpha '.deniedMcpServers // "none"')" = none ] \
  && ok "default: claude.ai connectors off, the non-allowed catalogued plugins off, no deny list" \
  || bad "default sidecar [rc=$rc $(side alpha | tr -d '\n') :: $(cat "$T/err")]"
grep -q -- "--settings \"$T/lanes/alpha.settings\"" "$T/st/new-session" 2>/dev/null \
  && ok "default: the launch passes the sidecar to claude as --settings" || bad "no --settings on the launch: $(cat "$T/st/new-session" 2>/dev/null)"
[ "$(stat -c %a "$T/lanes/alpha.settings" 2>/dev/null)" = 600 ] && ok "the sidecar is written 0600" || bad "sidecar mode $(stat -c %a "$T/lanes/alpha.settings" 2>/dev/null)"
grep -q 'MCP allowlist' "$T/err" && grep -q 'claude.ai connectors off' "$T/err" \
  && ok "stderr says what was applied" || bad "no allowlist line on stderr: $(cat "$T/err")"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget alpha >/dev/null 2>&1

# 2. a sidecar that is already there keeps its other keys (a lane's Code Mode env, for one)
printf '{"env": {"CLAUDE_CODE_EXPERIMENTAL_CODE_MODE": "1"}, "enabledPlugins": {"other@x": true}}\n' > "$T/lanes/beta.settings"; chmod 600 "$T/lanes/beta.settings"
launch_lane beta; rc=$?
[ "$rc" = 0 ] && [ "$(jqs beta .env.CLAUDE_CODE_EXPERIMENTAL_CODE_MODE)" = 1 ] && [ "$(jqs beta '.enabledPlugins["other@x"]')" = true ] \
  && [ "$(jqs beta .disableClaudeAiConnectors)" = true ] && ok "an existing sidecar keeps its own keys; the allowlist keys are added" \
  || bad "existing sidecar [rc=$rc $(side beta | tr -d '\n')]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget beta >/dev/null 2>&1

# 3. a lane's entry that names connectors: connectors on, every OTHER catalogued connector denied by its server name
printf '{"lanes": {"gamma": {"connectors": ["Gmail", "Google Calendar"], "plugins": ["claude-for-nonprofits@synced"]}}}\n' > "$T/lanes/lane-mcp.json"
# an earlier default launch turned that plugin off in the sidecar: naming it now must clear the false entry
printf '{"enabledPlugins": {"claude-for-nonprofits@synced": false}}\n' > "$T/lanes/gamma.settings"; chmod 600 "$T/lanes/gamma.settings"
launch_lane gamma; rc=$?
den=$(jqs gamma '[.deniedMcpServers[].serverName] | join(",")')
[ "$rc" = 0 ] && [ "$(jqs gamma .disableClaudeAiConnectors)" = false ] && [ "$den" = "claude.ai Canva,claude.ai Notion" ] \
  && ok "named connectors: connectors on, the other catalogued ones denied ($den)" || bad "named connectors [rc=$rc den=$den $(cat "$T/err")]"
[ "$(jqs gamma '.enabledPlugins | has("claude-for-nonprofits@synced")')" = false ] && [ "$(jqs gamma '.enabledPlugins["small-business@synced"]')" = false ] \
  && ok "a plugin the lane names is left on (no false entry); the others stay off" || bad "named plugin [$(side gamma | tr -d '\n')]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget gamma >/dev/null 2>&1

# 4. "connectors": "all": connectors on, nothing denied; a relaunch through lane-launch drops an old deny list
printf '{"disableClaudeAiConnectors": false, "deniedMcpServers": [{"serverName": "claude.ai Gmail"}]}\n' > "$T/lanes/delta.settings"; chmod 600 "$T/lanes/delta.settings"
printf '{"lanes": {"delta": {"connectors": "all"}}}\n' > "$T/lanes/lane-mcp.json"
launch_lane delta; rc=$?
[ "$rc" = 0 ] && [ "$(jqs delta .disableClaudeAiConnectors)" = false ] && [ "$(jqs delta '.deniedMcpServers // "none"')" = none ] \
  && ok "connectors all: on, no deny list (an old one is dropped)" || bad "connectors all [rc=$rc $(side delta | tr -d '\n')]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget delta >/dev/null 2>&1

# 5. a per-lane file that is not JSON: nothing started, nothing registered
printf 'not json\n' > "$T/lanes/lane-mcp.json"
launch_lane eps; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/st/new-session" ] && [ ! -e "$T/lanes/eps.lane" ] && grep -q 'lane-mcp' "$T/err" \
  && ok "a broken per-lane file: refused, nothing started or registered" || bad "broken per-lane file [rc=$rc $(cat "$T/err")]"
rm -f "$T/lanes/lane-mcp.json"

# 6. a default that would turn dreamteam itself off (its hooks are the lane's guards): refused
printf '{"connectors_allowed": [], "connector_catalog": [], "plugins_allowed": [], "plugin_catalog": ["dreamteam@dreamteam"]}\n' > "$T/bad.json"
launch_lane zeta "DREAMTEAM_LANE_MCP_DEFAULT=$T/bad.json"; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/st/new-session" ] && grep -q 'dreamteam' "$T/err" \
  && ok "a default that turns dreamteam off is refused, nothing started" || bad "dreamteam off [rc=$rc $(cat "$T/err")]"

# 7. LANE_LAUNCH_MCP=off: the sidecar is left exactly as it is (none here), and said on stderr
launch_lane eta LANE_LAUNCH_MCP=off; rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/lanes/eta.settings" ] && grep -q 'allowlist skipped' "$T/err" \
  && ok "LANE_LAUNCH_MCP=off: no sidecar written, said" || bad "off [rc=$rc $(cat "$T/err")]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget eta >/dev/null 2>&1

# 8. tmux cannot start the lane: the sidecar is put back exactly (removed when the allowlist made it, old bytes when not)
: > "$T/st/fail"
launch_lane theta; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/lanes/theta.settings" ] && [ ! -e "$T/lanes/theta.lane" ] \
  && ok "a launch tmux refuses leaves no sidecar the allowlist made" || bad "undo, new sidecar [rc=$rc $(ls -A "$T/lanes")]"
printf '{"env": {"A": "1"}}' > "$T/lanes/iota.settings"; chmod 600 "$T/lanes/iota.settings"; before=$(od -c "$T/lanes/iota.settings")
launch_lane iota; rc=$?
[ "$rc" = 1 ] && [ "$(od -c "$T/lanes/iota.settings")" = "$before" ] && [ "$(stat -c %a "$T/lanes/iota.settings")" = 600 ] \
  && ok "a launch tmux refuses puts an existing sidecar back byte for byte, 0600" || bad "undo, old sidecar [rc=$rc $(cat "$T/lanes/iota.settings")]"
rm -f "$T/st/fail" "$T/lanes/iota.settings"

# 9. the shipped default parses and names no lane (lanes live only in the host-local file)
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if "lanes" not in d and isinstance(d.get("connector_catalog"), list) and "dreamteam@dreamteam" in d.get("plugins_allowed", []) and "dreamteam@dreamteam" not in d.get("plugin_catalog", []) else 1)' "$R/config/lane-mcp.json" 2>/dev/null \
  && ok "config/lane-mcp.json: parses, names no lane, keeps dreamteam allowed" || bad "config/lane-mcp.json missing or wrong"

echo "lane-launch-mcp: $P passed, $F failed"
[ "$F" = 0 ]
