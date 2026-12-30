#!/usr/bin/env bash
# dreamteam tests — scripts/model-default-check.sh, CHECK model-default (friction row b64488d). Hermetic: a fixture
# home per host, a fake ssh (DREAMTEAM_MODEL_DEFAULT_SSH) that runs the probe with that host's fixture as HOME, a
# private checks dir, no network. The fixture tree is hashed around every run: the check only reads.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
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

# fixture: every host with a settings.json holding .model = claude-opus-5-6 (every host since 2026-12-28 13:09)
reset() { rm -rf "$F"; for h in $HOSTS; do mkdir -p "$F/$h/.claude"; printf '{"model":"claude-opus-5-6","effortLevel":"high"}\n' > "$F/$h/.claude/settings.json"; done; : > "$TMP/sshlog"; }
set_model() { printf '{"model":%s}\n' "$2" > "$F/$1/.claude/settings.json"; }
tree_hash() { { find "$1" -printf '%p %y %m %s %l\n' | sort; find "$1" -type f -print0 | sort -z | xargs -0 -r sha256sum; } | sha256sum; }
run() {   # run [extra env...]: prints the output and rc=<n>
  local b a o; chmod -R u+r "$F" 2>/dev/null; b=$(tree_hash "$F" 2>/dev/null)
  o=$(env DREAMTEAM_MODEL_DEFAULT_HOSTS="$HOSTS" DREAMTEAM_MODEL_DEFAULT_SSH="$TMP/fakessh" DREAMTEAM_MODEL_DEFAULT_LOCAL=familiar \
        DREAMTEAM_CLAUDE_HOME="$F/familiar/.claude" FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" DREAMTEAM_MODEL_DEFAULT_TIMEOUT=3 "$@" \
        bash "$S" 2>&1; echo "rc=$?")
  chmod -R u+r "$F" 2>/dev/null; a=$(tree_hash "$F" 2>/dev/null); [ "$b" = "$a" ] || echo "changed: $F" >> "$TMP/snapdiffs"
  printf '%s\n' "$o"
}
line() { cat "$DREAMTEAM_CHECKS_DIR/model-default.line" 2>/dev/null; }

# 1 all ok
reset; out=$(run)
# RED FIRST (ORD-W2-0818): the check judges the Opus family, not one id; a claude-opus-5-6 host reads ok, each host named with its model
[[ "$out" == *"CHECK model-default ok · 5 hosts on Opus: familiar claude-opus-5-6, katana claude-opus-5-6, serialhub claude-opus-5-6, gpu0 claude-opus-5-6, gpu1 claude-opus-5-6 · hourly, owner Sen"* && "$out" == *"rc=0"* ]] \
  && ok "all five hosts on claude-opus-5-6: ok, every host named with its model" || bad "all ok" "$out"
reset; set_model gpu0 '"claude-opus-5-5"'; set_model gpu1 '"claude-opus-5-5"'; out=$(run)
[[ "$out" == *"CHECK model-default ok · 5 hosts on Opus: familiar claude-opus-5-6, katana claude-opus-5-6, serialhub claude-opus-5-6, gpu0 claude-opus-5-5, gpu1 claude-opus-5-5 · hourly, owner Sen"* ]] \
  && ok "Opus 5.5 and 5.6 mixed: ok, each host's own id in the line" || bad "mixed opus" "$out"
reset; set_model katana '"claude-opus-12-34"'; out=$(run)
[[ "$out" == *"CHECK model-default ok · 5 hosts on Opus: familiar claude-opus-5-6, katana claude-opus-12-34,"* ]] && ok "a later Opus id of the same shape (claude-opus-12-34): ok" || bad "later opus" "$out"
[[ "$(line)" == "CHECK model-default ok ·"* ]] && ok "the line is published to the checks dir" || bad "published" "$(line)"
[ "$(sort "$TMP/sshlog" | tr '\n' ' ')" = "gpu0 gpu1 katana serialhub " ] && ok "the four remote hosts go over ssh, the local one does not" || bad "ssh hosts" "$(cat "$TMP/sshlog")"

# 2 RED FIRST: a wrong value on one host -> fail, naming that host and that value
reset; set_model katana '"claude-sonnet-5-5"'; out=$(run)
[[ "$out" == *"CHECK model-default fail · katana claude-sonnet-5-5; 4 ok, expected an Opus id (claude-opus-<n>-<n>) · hourly, owner Sen"* && "$out" == *"rc=0"* ]] \
  && ok "katana on claude-sonnet-5-5: fail, naming katana and the value" || bad "wrong value" "$out"
reset; set_model gpu1 '"claude-haiku-5-5"'; out=$(run)
[[ "$out" == *"CHECK model-default fail · gpu1 claude-haiku-5-5; 4 ok, expected an Opus id"* ]] && ok "gpu1 on claude-haiku-5-5: fail" || bad "haiku" "$out"
# 2b the local host wrong (read without ssh)
reset; set_model familiar '"claude-fable-5-2"'; out=$(run)
[[ "$out" == *"CHECK model-default fail · familiar claude-fable-5-2; 4 ok"* ]] && ok "the local host wrong: fail, named" || bad "local wrong" "$out"
# 2c a value that is not a string
reset; set_model gpu1 '42'; out=$(run)
[[ "$out" == *"CHECK model-default fail · gpu1 non-string 42;"* ]] && ok "a non-string .model: fail, named" || bad "non-string" "$out"
# 2d near misses are not Opus ids: case, whitespace, the bare alias, a suffix, a missing or extra part, another family
for v in '"Claude-Opus-5-5"' '"claude-opus-5-5 "' '" claude-opus-5-6"' '"opus"' '"claude-opus"' '"claude-opus-5"' '"claude-opus-5-6-evil"' \
         '"claude-opus-5-6-1"' '"claude-opus-5-6[1m]"' '"claude-opus-5-x"' '"claude-opus-5-6\nclaude-opus-5-6"' '"xclaude-opus-5-6"' \
         '"claude-opus-5.6"' '"claude-mythos-5-1"' '"claude-sonnet-5-6"' '""'; do
  reset; set_model serialhub "$v"; out=$(run)
  [[ "$out" == *"CHECK model-default fail · serialhub "* ]] && ok "serialhub .model=$v: fail" || bad "near miss $v" "$out"
done

# 3 an unset .model -> fail (the session then starts on the CLI's default, not the fleet's)
reset; printf '{"effortLevel":"high"}\n' > "$F/gpu0/.claude/settings.json"; out=$(run)
[[ "$out" == *"CHECK model-default fail · gpu0 unset; 4 ok"* ]] && ok "gpu0 with no .model: fail, 'gpu0 unset'" || bad "unset" "$out"

# 4 an unreachable host -> warn, never ok, naming the host
reset; touch "$F/serialhub/UNREACHABLE"; out=$(run)
[[ "$out" == *"CHECK model-default warn · serialhub unreachable (ssh rc 255); 4 ok, expected an Opus id (claude-opus-<n>-<n>) ·"* && "$out" != *" ok · "* ]] \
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
        DREAMTEAM_CLAUDE_HOME="$F/familiar/.claude" FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" DREAMTEAM_MODEL_DEFAULT_TIMEOUT=3 bash "$S" 2>&1)
  [[ "$out" == *"CHECK model-default warn · gpu0 unreadable (PermissionError); 4 ok"* ]] && ok "an unreadable remote file: warn 'unreadable'" || bad "unreadable remote" "$out"
  reset; chmod 000 "$F/familiar/.claude/settings.json"; out=$(env DREAMTEAM_MODEL_DEFAULT_HOSTS="$HOSTS" DREAMTEAM_MODEL_DEFAULT_SSH="$TMP/fakessh" DREAMTEAM_MODEL_DEFAULT_LOCAL=familiar \
        DREAMTEAM_CLAUDE_HOME="$F/familiar/.claude" FAKESSH_ROOT="$F" FAKESSH_LOG="$TMP/sshlog" DREAMTEAM_MODEL_DEFAULT_TIMEOUT=3 bash "$S" 2>&1)
  [[ "$out" == *"CHECK model-default warn · familiar unreadable (PermissionError); 4 ok"* ]] && ok "an unreadable local file: warn 'unreadable'" || bad "unreadable local" "$out"
fi

# 7 fail wins over warn, and every bad host is named
reset; set_model katana '"claude-haiku-5-5"'; touch "$F/gpu0/UNREACHABLE"; out=$(run)
[[ "$out" == *"CHECK model-default fail · katana claude-haiku-5-5; gpu0 unreachable (ssh rc 255); 3 ok"* ]] && ok "a wrong value and an unreachable host: fail, both named" || bad "fail+warn" "$out"

# 8 a hostile value stays on one line, three segments
reset; set_model gpu0 '"evil · next\nCHECK x ok · y · z"'; out=$(run)
l=$(line)
[ "$(printf '%s\n' "$l" | wc -l)" = 1 ] && [[ "$l" == "CHECK model-default fail · gpu0 evil \\xb7 next\\x0aCHECK x ok \\xb7 y \\xb7 z; 4 ok, expected an Opus id (claude-opus-<n>-<n>) · hourly, owner Sen" ]] \
  && ok "a hostile value: one line, escaped, no extra separator" || bad "hostile value" "$l"

# 9 the seams: the expected model, the host list
reset; for h in $HOSTS; do set_model "$h" '"claude-sonnet-5-5"'; done; out=$(run DREAMTEAM_MODEL_DEFAULT_FAMILY=sonnet)
[[ "$out" == *"CHECK model-default ok · 5 hosts on Sonnet: familiar claude-sonnet-5-5,"* ]] && ok "the family seam" || bad "family seam" "$out"
reset; out=$(run 'DREAMTEAM_MODEL_DEFAULT_FAMILY=opus|sonnet')
[[ "$out" == *"CHECK model-default ok · 5 hosts on Opus:"* ]] && ok "a family seam that is not one word falls back to opus" || bad "family seam fallback" "$out"
reset; out=$(run DREAMTEAM_MODEL_DEFAULT_HOSTS="familiar katana")
[[ "$out" == *"CHECK model-default ok · 2 hosts on Opus: familiar claude-opus-5-6, katana claude-opus-5-6 ·"* ]] && ok "the host-list seam" || bad "hosts seam" "$out"
reset; out=$(run DREAMTEAM_MODEL_DEFAULT_HOSTS="katana bad;host")
[[ "$out" == *"CHECK model-default warn · a host name that is not one"* ]] && ok "a bad host name is unjudged (warn), never passed to ssh" || bad "bad host name" "$out"
reset; out=$(run DREAMTEAM_MODEL_DEFAULT_HOSTS=" ")
[[ "$out" == *"CHECK model-default warn · no host to check"* ]] && ok "an empty host list: warn, not ok" || bad "empty list" "$out"

# 10 the constant and its source; the default ssh command
grep -qx 'EXPECTED_FAMILY="opus"   # docs/MODEL-POLICY.md "Fleet default": claude-opus-<n>-<n>' "$S" && ok "one constant, the opus family, citing MODEL-POLICY.md" || bad "constant"
! grep -q 'EXPECTED_DEFAULT' "$S" && ok "no single pinned id left in the check" || bad "EXPECTED_DEFAULT still there"
LDM=$(sed -n 's/^LANE_DEFAULT_MODEL="\([a-z0-9-]*\)".*/\1/p' "$ROOT/scripts/lib/lane-launch-lib.sh")
[[ "$LDM" =~ ^claude-opus-[0-9]+-[0-9]+$ ]] && ok "the lane launch's default ($LDM) is an id this check reads ok" || bad "LANE_DEFAULT_MODEL [$LDM] is not claude-opus-<n>-<n>"
grep -q '^## Fleet default' "$ROOT/docs/MODEL-POLICY.md" && grep -A6 '^## Fleet default' "$ROOT/docs/MODEL-POLICY.md" | grep -q '`claude-opus-<n>-<n>`' \
  && ok "MODEL-POLICY.md names the Opus family (claude-opus-<n>-<n>) as the fleet default" || bad "policy source"
grep -q '| Opus 5.6 | `claude-opus-5-6` |' "$ROOT/docs/MODEL-POLICY.md" && ok "MODEL-POLICY.md's price table has an Opus 5.6 row" || bad "no Opus 5.6 row"
grep -q 'ssh -o BatchMode=yes -o ConnectTimeout=5' "$S" && ok "the default ssh is BatchMode with a short ConnectTimeout" || bad "ssh default"

# 11 a bad argument
out=$(bash "$S" extra 2>&1; echo "rc=$?"); [[ "$out" == *"rc=22"* ]] && ok "an argument: exit 22" || bad "argument" "$out"

[ ! -s "$TMP/snapdiffs" ] && ok "no run changed the fixture (read-only)" || bad "a run changed the fixture" "$(cat "$TMP/snapdiffs")"
echo "model-default: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
