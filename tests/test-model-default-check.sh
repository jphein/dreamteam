#!/usr/bin/env bash
# dreamteam tests — scripts/model-default-check.sh, CHECK model-default (friction row b64488d). Hermetic: a fixture
# home per host, a fake ssh (DREAMTEAM_MODEL_DEFAULT_SSH) that runs the probe with that host's fixture as HOME, a
# private checks dir, no network. The fixture tree is hashed around every run: the check only reads.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${MODELDEFAULT_SCRIPT:-$ROOT/scripts/model-default-check.sh}"
TMP="$(mktemp -d)"; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
export DREAMTEAM_CHECKS_DIR="$TMP/checks" DREAMTEAM_CHECK_HOST=familiar
HOSTS="familiar katana serialhub gpu0 gpu1"
F="$TMP/hosts"
# the fake ssh: <host> <remote command...>; a host with an UNREACHABLE marker is ssh rc 255, one with HANG never answers
cat > "$TMP/fakessh" <<'STUB'
#!/usr/bin/env bash
h="$1"; shift
echo "$h" >> "$FAKESSH_LOG"
d="$FAKESSH_ROOT/$h"
[ -e "$d/UNREACHABLE" ] && { echo "ssh: connect to host $h port 22: No route to host" >&2; exit 255; }
[ -e "$d/HANG" ] && exec sleep 60
[ -e "$d/GARBAGE" ] && { cat > /dev/null; echo "Welcome to $h"; exit 0; }
HOME="$d" exec bash -c "$*"
STUB
chmod +x "$TMP/fakessh"

# fixture: every host with a settings.json holding .model = claude-opus-5-5
reset() { rm -rf "$F"; for h in $HOSTS; do mkdir -p "$F/$h/.claude"; printf '{"model":"claude-opus-5-5","effortLevel":"high"}\n' > "$F/$h/.claude/settings.json"; done; : > "$TMP/sshlog"; }
set_model() { printf '{"model":%s}\n' "$2" > "$F/$1/.claude/settings.json"; }
tree_hash() { { find "$1" -printf '%p %y %m %s %l\n' | sort; find "$1" -type f -print0 | sort -z | xargs -0 -r sha256sum; } | sha256sum; }
run() {   # run [extra env...]: prints the output and rc=<n>
  local b a o; chmod -R u+r "$F" 2>/dev/null; b=$(tree_hash "$F" 2>/dev/null)
  o=$(env DREAMTEAM_MODEL_DEFAULT_HOSTS="$HOSTS" DREAMTEAM_MODEL_DEFAULT_SSH="$TMP/fakessh" DREAMTEAM_MODEL_DEFAULT_LOCAL=familiar \
        DREAMTEAM_CLAUDE_HOME="$F/familiar/.claude" FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" DREAMTEAM_MODEL_DEFAULT_TIMEOUT=3 \
        DREAMTEAM_LANE_REGISTRY="$TMP/lanes0" DREAMTEAM_PARKED_LANES="$TMP/parked" "$@" \
        bash "$S" 2>&1; echo "rc=$?")
  chmod -R u+r "$F" 2>/dev/null; a=$(tree_hash "$F" 2>/dev/null); [ "$b" = "$a" ] || echo "changed: $F" >> "$TMP/snapdiffs"
  printf '%s\n' "$o"
}
line() { cat "$DREAMTEAM_CHECKS_DIR/model-default.line" 2>/dev/null; }
mkdir -m 700 "$TMP/lanes0"; : > "$TMP/parked"    # the default fixture: a lane registry with no lanes (the host rows above)

# 1 all ok
reset; out=$(run)
[[ "$out" == *"CHECK model-default ok · 5 hosts on claude-opus-5-5 (familiar, katana, serialhub, gpu0, gpu1) · hourly, owner Sen"* && "$out" == *"rc=0"* ]] \
  && ok "all five hosts on the default: ok, every host named" || bad "all ok" "$out"
[[ "$(line)" == "CHECK model-default ok ·"* ]] && ok "the line is published to the checks dir" || bad "published" "$(line)"
[ "$(sort "$TMP/sshlog" | tr '\n' ' ')" = "gpu0 gpu1 katana serialhub " ] && ok "the four remote hosts go over ssh, the local one does not" || bad "ssh hosts" "$(cat "$TMP/sshlog")"

# 2 RED FIRST: a wrong value on one host -> fail, naming that host and that value
reset; set_model katana '"claude-sonnet-5-5"'; out=$(run)
[[ "$out" == *"CHECK model-default fail · katana claude-sonnet-5-5; 4 ok, expected claude-opus-5-5 · hourly, owner Sen"* && "$out" == *"rc=0"* ]] \
  && ok "katana on claude-sonnet-5-5: fail, naming katana and the value" || bad "wrong value" "$out"
# 2b the local host wrong (read without ssh)
reset; set_model familiar '"claude-fable-5-2"'; out=$(run)
[[ "$out" == *"CHECK model-default fail · familiar claude-fable-5-2; 4 ok"* ]] && ok "the local host wrong: fail, named" || bad "local wrong" "$out"
# 2c a value that is not a string
reset; set_model gpu1 '42'; out=$(run)
[[ "$out" == *"CHECK model-default fail · gpu1 non-string 42;"* ]] && ok "a non-string .model: fail, named" || bad "non-string" "$out"
# 2d near misses are not the default (case, whitespace, an alias)
for v in '"Claude-Opus-5-5"' '"claude-opus-5-5 "' '"opus"' '""'; do
  reset; set_model serialhub "$v"; out=$(run)
  [[ "$out" == *"CHECK model-default fail · serialhub "* ]] && ok "serialhub .model=$v: fail" || bad "near miss $v" "$out"
done

# 3 an unset .model -> fail (the session then starts on the CLI's default, not the fleet's)
reset; printf '{"effortLevel":"high"}\n' > "$F/gpu0/.claude/settings.json"; out=$(run)
[[ "$out" == *"CHECK model-default fail · gpu0 unset; 4 ok"* ]] && ok "gpu0 with no .model: fail, 'gpu0 unset'" || bad "unset" "$out"

# 4 an unreachable host -> warn, never ok, naming the host
reset; touch "$F/serialhub/UNREACHABLE"; out=$(run)
[[ "$out" == *"CHECK model-default warn · serialhub unreachable (ssh rc 255); 4 ok, expected claude-opus-5-5 ·"* && "$out" != *" ok · "* ]] \
  && ok "serialhub unreachable: warn, named, not ok" || bad "unreachable" "$out"
# 4b a host that never answers: bounded by the timeout, warn
reset; touch "$F/gpu1/HANG"; t0=$(date +%s); out=$(run); t1=$(date +%s)
[[ "$out" == *"CHECK model-default warn · gpu1 unreachable (no answer in 3s)"* ]] && [ $((t1 - t0)) -lt 20 ] && ok "a hung host: warn after the timeout" || bad "hang" "$out"
# 4c ssh answers but the probe prints something else
reset; touch "$F/katana/GARBAGE"; out=$(run)
[[ "$out" == *"CHECK model-default warn · katana unreachable (the probe printed nothing usable)"* ]] && ok "an unusable answer: warn" || bad "garbage" "$out"

# 5 invalid JSON -> warn, named
reset; printf '{"model": "claude-opus-5-5",\n' > "$F/gpu1/.claude/settings.json"; out=$(run)
[[ "$out" == *"CHECK model-default warn · gpu1 invalid (not valid JSON); 4 ok"* ]] && ok "gpu1 invalid JSON: warn, named" || bad "invalid json" "$out"
reset; printf '["claude-opus-5-5"]\n' > "$F/gpu1/.claude/settings.json"; out=$(run)
[[ "$out" == *"CHECK model-default warn · gpu1 invalid (not a JSON object)"* ]] && ok "a JSON array: warn, not an object" || bad "array" "$out"
# 6 missing and unreadable files -> warn, named (local and remote)
reset; rm -f "$F/katana/.claude/settings.json"; out=$(run)
[[ "$out" == *"CHECK model-default warn · katana missing; 4 ok"* ]] && ok "katana without settings.json: warn 'missing'" || bad "missing" "$out"
if [ "$(id -u)" != 0 ]; then
  reset; chmod 000 "$F/gpu0/.claude/settings.json"; out=$(env DREAMTEAM_MODEL_DEFAULT_HOSTS="$HOSTS" DREAMTEAM_MODEL_DEFAULT_SSH="$TMP/fakessh" DREAMTEAM_MODEL_DEFAULT_LOCAL=familiar \
        DREAMTEAM_CLAUDE_HOME="$F/familiar/.claude" FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" DREAMTEAM_MODEL_DEFAULT_TIMEOUT=3 \
        DREAMTEAM_LANE_REGISTRY="$TMP/lanes0" DREAMTEAM_PARKED_LANES="$TMP/parked" bash "$S" 2>&1)
  [[ "$out" == *"CHECK model-default warn · gpu0 unreadable (PermissionError); 4 ok"* ]] && ok "an unreadable remote file: warn 'unreadable'" || bad "unreadable remote" "$out"
  reset; chmod 000 "$F/familiar/.claude/settings.json"; out=$(env DREAMTEAM_MODEL_DEFAULT_HOSTS="$HOSTS" DREAMTEAM_MODEL_DEFAULT_SSH="$TMP/fakessh" DREAMTEAM_MODEL_DEFAULT_LOCAL=familiar \
        DREAMTEAM_CLAUDE_HOME="$F/familiar/.claude" FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" DREAMTEAM_MODEL_DEFAULT_TIMEOUT=3 \
        DREAMTEAM_LANE_REGISTRY="$TMP/lanes0" DREAMTEAM_PARKED_LANES="$TMP/parked" bash "$S" 2>&1)
  [[ "$out" == *"CHECK model-default warn · familiar unreadable (PermissionError); 4 ok"* ]] && ok "an unreadable local file: warn 'unreadable'" || bad "unreadable local" "$out"
fi

# 7 fail wins over warn, and every bad host is named
reset; set_model katana '"claude-haiku-5-5"'; touch "$F/gpu0/UNREACHABLE"; out=$(run)
[[ "$out" == *"CHECK model-default fail · katana claude-haiku-5-5; gpu0 unreachable (ssh rc 255); 3 ok"* ]] && ok "a wrong value and an unreachable host: fail, both named" || bad "fail+warn" "$out"

# 8 a hostile value stays on one line, three segments
reset; set_model gpu0 '"evil · next\nCHECK x ok · y · z"'; out=$(run)
l=$(line)
[ "$(printf '%s\n' "$l" | wc -l)" = 1 ] && [[ "$l" == "CHECK model-default fail · gpu0 evil \\xb7 next\\x0aCHECK x ok \\xb7 y \\xb7 z; 4 ok, expected claude-opus-5-5 · hourly, owner Sen" ]] \
  && ok "a hostile value: one line, escaped, no extra separator" || bad "hostile value" "$l"

# 9 the seams: the expected model, the host list
reset; for h in $HOSTS; do set_model "$h" '"claude-sonnet-5-5"'; done; out=$(run DREAMTEAM_MODEL_DEFAULT_EXPECT=claude-sonnet-5-5)
[[ "$out" == *"CHECK model-default ok · 5 hosts on claude-sonnet-5-5"* ]] && ok "the expected-model seam" || bad "expect seam" "$out"
reset; out=$(run DREAMTEAM_MODEL_DEFAULT_HOSTS="familiar katana")
[[ "$out" == *"CHECK model-default ok · 2 hosts on claude-opus-5-5 (familiar, katana)"* ]] && ok "the host-list seam" || bad "hosts seam" "$out"
reset; out=$(run DREAMTEAM_MODEL_DEFAULT_HOSTS="katana bad;host")
[[ "$out" == *"CHECK model-default warn · a host name that is not one"* ]] && ok "a bad host name is unjudged (warn), never passed to ssh" || bad "bad host name" "$out"
reset; out=$(run DREAMTEAM_MODEL_DEFAULT_HOSTS=" ")
[[ "$out" == *"CHECK model-default warn · no host to check"* ]] && ok "an empty host list: warn, not ok" || bad "empty list" "$out"

# 12 THE LANES (JP 2026-12-26 17:45 "agents are not sonnet anymore, just use sonnet for very discrete tasks"): every
#    registered, unparked lane of this host runs on the default; a lane on Sonnet or Haiku is a fail, named with its model
L="$TMP/lanes"
lanes() {   # lanes <name>=<model> ...: a fresh registry of this host's lanes ("-" = no model recorded)
  rm -rf "$L"; mkdir -m 700 "$L"; : > "$TMP/parked"; local a n m
  for a in "$@"; do n=${a%%=*}; m=${a#*=}; [ "$m" = - ] && m=""
    DREAMTEAM_LANE_REGISTRY="$L" DREAMTEAM_PARKED_LANES="$TMP/parked" DREAMTEAM_CHECK_HOST=familiar \
      bash "$ROOT/scripts/lane-registry.sh" record "$n" --cwd /srv/x --model "$m" >/dev/null 2>&1 || echo "fixture: $n not recorded" >&2
  done; }
reset; lanes ha=claude-opus-5-5 money=claude-opus-5-5; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default ok · 5 hosts on claude-opus-5-5 (familiar, katana, serialhub, gpu0, gpu1); 2 lanes on claude-opus-5-5 · hourly"* ]] \
  && ok "lanes: two lanes on the default: ok, counted" || bad "lanes ok" "$out"
reset; lanes ha=claude-opus-5-5 plan-62=claude-sonnet-5-6 techempower=claude-sonnet-5-5; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane plan-62 claude-sonnet-5-6; lane techempower claude-sonnet-5-5; 5 ok, expected claude-opus-5-5; 1 of 3 lanes ok · hourly"* ]] \
  && ok "lanes: Sonnet on two lanes: fail, each named with its model" || bad "lanes sonnet" "$out"
reset; lanes ha=claude-haiku-5-5; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane ha claude-haiku-5-5;"* ]] && ok "lanes: Haiku on a lane: fail" || bad "lanes haiku" "$out"
reset; lanes ha=claude-opus-5-5 money=claude-sonnet-5-5; echo money > "$TMP/parked"; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default ok ·"*"; 1 lanes on claude-opus-5-5 · hourly"* ]] && ok "lanes: a PARKED lane is not judged (it runs nothing)" || bad "lanes parked" "$out"
reset; lanes ha=claude-fable-5-2; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default warn · lane ha claude-fable-5-2 (above the default: a step up belongs on its row);"* ]] \
  && ok "lanes: a step UP (Fable): warn, not fail" || bad "lanes fable" "$out"
reset; lanes ha=-; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default warn · lane ha no model recorded;"* ]] && ok "lanes: no model recorded: warn (unjudged is not ok)" || bad "lanes unrecorded" "$out"
reset; lanes ha=claude-opus-5-5 far=claude-sonnet-5-5; sed -i 's/^host=familiar$/host=serialhub/' "$L/far.lane"; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default ok ·"*"; 1 lanes on claude-opus-5-5 · hourly"* ]] && ok "lanes: a record for another host is that host's to judge" || bad "lanes other host" "$out"
reset; lanes ha=claude-sonnet-5-5; set_model katana '"claude-sonnet-5-5"'; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · katana claude-sonnet-5-5; lane ha claude-sonnet-5-5; 4 ok, expected claude-opus-5-5; 0 of 1 lanes ok · hourly"* ]] \
  && ok "lanes: a host and a lane wrong: both named, hosts first" || bad "host+lane" "$out"
reset; rm -rf "$L"; mkdir -m 755 "$L"; out=$(run DREAMTEAM_LANE_REGISTRY="$L/missing")
[[ "$out" == *"CHECK model-default ok · 5 hosts on claude-opus-5-5 (familiar, katana, serialhub, gpu0, gpu1) · hourly"* ]] \
  && ok "lanes: no registry dir on this host: no lanes, the host line alone" || bad "lanes no registry" "$out"
#    a record the registry refuses: warn, and the lanes it CAN read are still judged (a junk file hides no Sonnet lane)
reset; lanes ha=claude-sonnet-5-5 money=claude-opus-5-5; printf 'junk\n' > "$L/odd.lane"; chmod 600 "$L/odd.lane"; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane ha claude-sonnet-5-5; a lane record the registry refuses (lane-registry.sh list);"*"1 of 2 lanes ok · hourly"* ]] \
  && ok "lanes: a refused record warns, and the readable lanes are still judged" || bad "lanes refused record" "$out"
#    the Sonnet/Haiku match ignores case (r1 row 1): a capitalised alias or id is still a fail, never a step-up warn
reset; lanes ha=Sonnet; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane ha Sonnet;"* ]] && ok "lanes: 'Sonnet' (capitalised alias): fail" || bad "lanes Sonnet" "$out"
reset; lanes ha=claude-SONNET-5-5 money=claude-Haiku-5-5; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane ha claude-SONNET-5-5; lane money claude-Haiku-5-5;"* && "$out" != *"above the default"* ]] \
  && ok "lanes: 'claude-SONNET-5-5' and 'claude-Haiku-5-5': fail, neither a step up" || bad "lanes SONNET/Haiku" "$out"
#    aliases (r1 row 2): opusplan (Sonnet outside plan mode) and default (not pinned) fail; opus and a dated default id
#    are the default unpinned: their own warn, never "above the default"
reset; lanes ha=opusplan; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane ha opusplan (Sonnet outside plan mode);"* ]] && ok "lanes: opusplan: fail" || bad "lanes opusplan" "$out"
reset; lanes ha=default; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default fail · lane ha default (not pinned: the CLI's own default);"* ]] && ok "lanes: default: fail" || bad "lanes default" "$out"
reset; lanes ha=opus; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default warn · lane ha opus (an alias of the default, not pinned);"* ]] && ok "lanes: opus: the alias warn" || bad "lanes opus" "$out"
reset; lanes ha=claude-opus-5-5-20261201; out=$(run DREAMTEAM_LANE_REGISTRY="$L")
[[ "$out" == *"CHECK model-default warn · lane ha claude-opus-5-5-20261201 (an alias of the default, not pinned);"* ]] \
  && ok "lanes: a dated default id: the alias warn" || bad "lanes dated opus" "$out"

# 10 the constant and its source; the default ssh command
grep -qx 'EXPECTED_DEFAULT="claude-opus-5-5"   # docs/MODEL-POLICY.md "Fleet default"' "$S" && ok "one constant, claude-opus-5-5, citing MODEL-POLICY.md" || bad "constant"
grep -q '^## Fleet default' "$ROOT/docs/MODEL-POLICY.md" && grep -A4 '^## Fleet default' "$ROOT/docs/MODEL-POLICY.md" | grep -q '`claude-opus-5-5`' \
  && ok "MODEL-POLICY.md names claude-opus-5-5 as the fleet default" || bad "policy source"
grep -qx 'LANE_MODEL_DEFAULT="claude-opus-5-5"   # docs/MODEL-POLICY.md "Lane default"' "$ROOT/scripts/lane-launch.sh" \
  && grep -q '^## Lane default' "$ROOT/docs/MODEL-POLICY.md" && grep -A6 '^## Lane default' "$ROOT/docs/MODEL-POLICY.md" | grep -q '`claude-opus-5-5`' \
  && ok "the lane default: lane-launch's constant, MODEL-POLICY.md's Lane default section, and this check's EXPECT agree" || bad "lane default source"
grep -q 'ssh -o BatchMode=yes -o ConnectTimeout=5' "$S" && ok "the default ssh is BatchMode with a short ConnectTimeout" || bad "ssh default"

# 11 a bad argument
out=$(bash "$S" extra 2>&1; echo "rc=$?"); [[ "$out" == *"rc=22"* ]] && ok "an argument: exit 22" || bad "argument" "$out"

[ ! -s "$TMP/snapdiffs" ] && ok "no run changed the fixture (read-only)" || bad "a run changed the fixture" "$(cat "$TMP/snapdiffs")"
echo "model-default: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
