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
printf '{"lanes": {}}\n' > "$T/lanes/lane-mcp.json"   # a host file with no entry: the lane gets the fleet default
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
printf '{"lanes": {}}\n' > "$T/lanes/lane-mcp.json"   # a host file with no entry: the lane gets the fleet default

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

# 10. a local server a lane names (claude-in-chrome: not a claude.ai connector) is kept without turning connectors on;
#     a name that is neither a catalogued connector nor a known local server is refused, never a silent widening
printf '{"connectors_allowed": [], "connector_catalog": ["Canva", "Gmail", "Slack"], "local_servers": ["claude-in-chrome"],
"plugins_allowed": ["dreamteam@dreamteam"], "plugin_catalog": []}\n' > "$T/default2.json"
printf '{"lanes": {"kappa": {"connectors": ["claude-in-chrome"]}, "lam": {"connectors": ["Gmial"]}}}\n' > "$T/lanes/lane-mcp.json"
launch_lane kappa "DREAMTEAM_LANE_MCP_DEFAULT=$T/default2.json"; rc=$?
[ "$rc" = 0 ] && [ "$(jqs kappa .disableClaudeAiConnectors)" = true ] && [ "$(jqs kappa '.deniedMcpServers // "none"')" = none ] \
  && ok "a named local server: kept, connectors stay off" || bad "local server [rc=$rc $(side kappa | tr -d '\n') $(cat "$T/err")]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget kappa >/dev/null 2>&1
launch_lane lam "DREAMTEAM_LANE_MCP_DEFAULT=$T/default2.json"; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/st/new-session" ] && grep -q 'Gmial' "$T/err" \
  && ok "an unknown connector name is refused, nothing started" || bad "unknown name [rc=$rc $(cat "$T/err")]"
printf '{"lanes": {}}\n' > "$T/lanes/lane-mcp.json"   # a host file with no entry: the lane gets the fleet default

# 11. a sidecar that is a symlink or group-writable is refused by the lib itself (the lead has no lane_settings check)
chmod 600 "$T/default.json"   # a target the checks would accept on its own: only the link itself may be refused
ln -s "$T/default.json" "$T/lanes/mu.settings"
python3 -I "$R/scripts/lib/lane_mcp.py" mu "$T/lanes/mu.settings" "$T/default.json" "" > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 1 ] && [ -L "$T/lanes/mu.settings" ] && cmp -s "$T/default.json" <(printf '%s\n' "$CAT") \
  && ok "lib: a symlinked sidecar is refused and its target untouched" || bad "symlink sidecar [rc=$rc $(cat "$T/err")]"
rm -f "$T/lanes/mu.settings"; printf '{}\n' > "$T/lanes/nu.settings"; chmod 664 "$T/lanes/nu.settings"
python3 -I "$R/scripts/lib/lane_mcp.py" nu "$T/lanes/nu.settings" "$T/default.json" "" > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/lanes/nu.settings")" = "{}" ] && ok "lib: a group-writable sidecar is refused, unchanged" || bad "g+w sidecar [rc=$rc $(cat "$T/err")]"
rm -f "$T/lanes/nu.settings"

# ── the lead: lead-launch.sh writes the same allowlist into $STATE/lead.settings (entry "lead" in the per-lane file) ──
# A stub scope runner logs its call and exits; a per-run session id, so no live process can hold it.
mkdir -p "$T/state" "$T/leadcwd"; : > "$T/env.sh"
printf '#!/bin/bash\necho "$*" > "%s/scope-run.log"\nexit 0\n' "$T" > "$T/bin/scope-run"; chmod +x "$T/bin/scope-run"
LSID=$(printf '%08x' $(( ($$ * 65537 + RANDOM) & 0xffffffff )))-2222-3333-4444-555555555555
printf 'session=%s\npane=lmtest:0.0\ncwd=%s\n' "$LSID" "$(cd "$T/leadcwd" && pwd -P)" > "$T/state/lead.session"; chmod 600 "$T/state/lead.session"; chmod 700 "$T/state"
LE=(env -u TMUX -u TMUX_PANE "PATH=$T/bin:$PATH" "LEAD_WATCHDOG_STATE=$T/state" "LEAD_LAUNCH_ENV=$T/env.sh" "LEAD_SCOPE_RUN=$T/bin/scope-run"
    "LEAD_SCOPE_UNIT=lead-lmtest$$" "DREAMTEAM_LANE_MCP_DEFAULT=$T/default2.json" "DREAMTEAM_LANE_MCP=$T/lanes/lane-mcp.json")
lead() { rm -f "$T/scope-run.log"; ( cd "$T" && "${LE[@]}" "$@" timeout 20 bash "$R/scripts/lead-launch.sh" ) > "$T/out" 2> "$T/err"; }
lj() { jq -r "$1" "$T/state/lead.settings" 2>/dev/null; }

# 12. the lead's entry: Slack kept (others denied), claude-in-chrome kept, --settings passed before the brief
printf '{"lanes": {"lead": {"connectors": ["Slack", "claude-in-chrome"]}}}\n' > "$T/lanes/lane-mcp.json"
lead; rc=$?
[ "$rc" = 0 ] && [ "$(lj .disableClaudeAiConnectors)" = false ] && [ "$(lj '[.deniedMcpServers[].serverName] | join(",")')" = "claude.ai Canva,claude.ai Gmail" ] \
  && ok "lead: its entry keeps Slack (Canva, Gmail denied) and claude-in-chrome" || bad "lead sidecar [rc=$rc $(cat "$T/state/lead.settings" 2>/dev/null | tr -d '\n') :: $(cat "$T/err")]"
grep -q -- "--model claude-mythos-5-1 --settings $T/state/lead.settings relaunched by lead-watchdog at " "$T/scope-run.log" 2>/dev/null \
  && ok "lead: the launch passes --settings <state>/lead.settings, after the model and before the brief" || bad "lead argv: $(cat "$T/scope-run.log" 2>/dev/null)"
[ "$(stat -c %a "$T/state/lead.settings" 2>/dev/null)" = 600 ] && ok "lead: the sidecar is 0600" || bad "lead sidecar mode"

# 13. the env file the launch sources cannot move the allowlist files (they are fixed before it is read)
printf 'export DREAMTEAM_LANE_MCP=%s/evil.json\n' "$T" > "$T/env.sh"
printf '{"lanes": {"lead": {"connectors": "all"}}}\n' > "$T/evil.json"
rm -f "$T/state/lead.settings"   # the case must write it again, not pass on the last case's file
lead; rc=$?
[ "$rc" = 0 ] && grep -q -- '--settings' "$T/scope-run.log" && [ ! -e "$T/state/lead-launch.mcp" ] \
  && [ "$(lj '[.deniedMcpServers[].serverName] | join(",")')" = "claude.ai Canva,claude.ai Gmail" ] \
  && ok "lead: the env file cannot repoint the allowlist" || bad "env repoint [rc=$rc $(cat "$T/state/lead.settings" 2>/dev/null | tr -d '\n')]"
: > "$T/env.sh"

# 14. an allowlist that cannot be applied: the lead still starts (its emergency paths must stay reachable), WITHOUT
#     --settings, loudly: stderr and $STATE/lead-launch.mcp say so; a later good launch clears the marker
printf 'not json\n' > "$T/lanes/lane-mcp.json"
lead; rc=$?
[ "$rc" = 0 ] && [ -s "$T/scope-run.log" ] && ! grep -q -- '--settings' "$T/scope-run.log" && grep -q 'WITHOUT' "$T/err" && [ -s "$T/state/lead-launch.mcp" ] \
  && ok "lead: a broken allowlist starts the lead without it, said on stderr and in lead-launch.mcp" || bad "lead fail-open [rc=$rc $(cat "$T/err") :: $(cat "$T/scope-run.log" 2>/dev/null)]"
printf '{"lanes": {}}\n' > "$T/lanes/lane-mcp.json"
lead; rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/state/lead-launch.mcp" ] && [ "$(lj .disableClaudeAiConnectors)" = true ] \
  && ok "lead: no entry gives the fleet default, and the failure marker is cleared" || bad "lead default [rc=$rc $(ls "$T/state")]"

# 15. LEAD_LAUNCH_MCP=off: no --settings, said
lead LEAD_LAUNCH_MCP=off; rc=$?
[ "$rc" = 0 ] && ! grep -q -- '--settings' "$T/scope-run.log" && grep -q 'allowlist skipped' "$T/err" \
  && ok "lead: LEAD_LAUNCH_MCP=off passes no --settings, said" || bad "lead off [rc=$rc $(cat "$T/err")]"

# 16. a host with NO lane-mcp file (Sen 2026-12-25 20:24): the lane gets the full set and a log line, never a refusal;
#     the allowlist keys an earlier launch wrote are taken out of the sidecar, every other key stays
rm -f "$T/lanes/lane-mcp.json"
printf '{"env": {"A": "1"}, "disableClaudeAiConnectors": true, "deniedMcpServers": [{"serverName": "claude.ai Gmail"}], "enabledPlugins": {"claude-for-nonprofits@synced": false, "other@x": false}}\n' > "$T/lanes/xi.settings"; chmod 600 "$T/lanes/xi.settings"
launch_lane xi; rc=$?
[ "$rc" = 0 ] && [ "$(jqs xi '.disableClaudeAiConnectors // "unset"')" = unset ] && [ "$(jqs xi '.deniedMcpServers // "none"')" = none ] \
  && [ "$(jqs xi '.enabledPlugins | has("claude-for-nonprofits@synced")')" = false ] && [ "$(jqs xi '.enabledPlugins["other@x"]')" = false ] \
  && [ "$(jqs xi .env.A)" = 1 ] && grep -q 'no lane-mcp file' "$T/err" && [ -s "$T/st/new-session" ] \
  && ok "no host file: the lane starts with the full set (old allowlist keys out, others kept), said on stderr" \
  || bad "no host file, lane [rc=$rc $(side xi | tr -d '\n') :: $(cat "$T/err")]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget xi >/dev/null 2>&1

# 17. the same for the lead: full set, said, --settings still passed (the sidecar holds no allowlist key), no failure marker
lead; rc=$?
[ "$rc" = 0 ] && [ "$(lj '.disableClaudeAiConnectors // "unset"')" = unset ] && [ "$(lj '.deniedMcpServers // "none"')" = none ] \
  && grep -q 'no lane-mcp file' "$T/err" && [ ! -e "$T/state/lead-launch.mcp" ] && grep -q -- '--settings' "$T/scope-run.log" \
  && ok "no host file: the lead starts with the full set, said" || bad "no host file, lead [rc=$rc $(cat "$T/state/lead.settings" 2>/dev/null | tr -d '\n') :: $(cat "$T/err")]"

# 18. the plugins the default requires (plugins_allowed: dreamteam, whose hooks are the lane's guards) are forced ON,
#     whatever an existing sidecar says: a stale false never leaves the guard plugin off. With no host file too.
guard_on() {   # guard_on <sidecar file>: every required plugin is true there
  [ "$(jq -r '.enabledPlugins["dreamteam@dreamteam"]' "$1" 2>/dev/null)" = true ] \
    && [ "$(jq -r '.enabledPlugins["mempalace@mempalace"]' "$1" 2>/dev/null)" = true ]
}
STALE='{"env": {"A": "1"}, "enabledPlugins": {"dreamteam@dreamteam": false, "mempalace@mempalace": false, "other@x": false}}'
printf '%s\n' "$STALE" > "$T/lanes/omicron.settings"; chmod 600 "$T/lanes/omicron.settings"
launch_lane omicron; rc=$?
[ "$rc" = 0 ] && guard_on "$T/lanes/omicron.settings" && [ "$(jqs omicron '.enabledPlugins["other@x"]')" = false ] && [ "$(jqs omicron .env.A)" = 1 ] \
  && ok "no host file: a stale false on a required plugin (the guard plugin) is forced on; other keys kept" \
  || bad "no host file, stale guard false [rc=$rc $(side omicron | tr -d '\n') :: $(cat "$T/err")]"
"${E[@]}" bash "$R/scripts/lane-registry.sh" forget omicron >/dev/null 2>&1
printf '{"lanes": {"pi": {"plugins": ["small-business@synced"]}}}\n' > "$T/lanes/lane-mcp.json"
for n in rho pi; do
  printf '%s\n' "$STALE" > "$T/lanes/$n.settings"; chmod 600 "$T/lanes/$n.settings"
  launch_lane "$n"; rc=$?
  [ "$rc" = 0 ] && guard_on "$T/lanes/$n.settings" && [ "$(jqs "$n" .disableClaudeAiConnectors)" = true ] \
    && ok "$n: a stale false on a required plugin is forced on (the default$([ "$n" = pi ] && echo ', and a lane entry naming plugins'))" \
    || bad "$n: stale guard false [rc=$rc $(side "$n" | tr -d '\n') :: $(cat "$T/err")]"
  "${E[@]}" bash "$R/scripts/lane-registry.sh" forget "$n" >/dev/null 2>&1
done
printf '{"lanes": {}}\n' > "$T/lanes/lane-mcp.json"
printf '%s\n' "$STALE" > "$T/state/lead.settings"; chmod 600 "$T/state/lead.settings"
lead; rc=$?
[ "$rc" = 0 ] && [ "$(lj '.enabledPlugins["dreamteam@dreamteam"]')" = true ] && [ "$(lj '.enabledPlugins["mempalace@mempalace"]')" = false ] && grep -q -- '--settings' "$T/scope-run.log" \
  && ok "lead: a stale false on a required plugin is forced on (its default requires dreamteam only: mempalace keeps its false)" || bad "lead stale guard false [rc=$rc $(cat "$T/state/lead.settings" 2>/dev/null | tr -d '\n') :: $(cat "$T/err")]"

echo "lane-launch-mcp: $P passed, $F failed"
[ "$F" = 0 ]
