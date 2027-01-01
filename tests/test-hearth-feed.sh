#!/usr/bin/env bash
# scripts/hearth/: the hearth/1 feed (Flow 0e097724; contract ~/.local/state/hearth/CONTRACT.md on familiar).
# hearth_collect.py reads one host (tmux panes, mailboxes, heavy-run units) and redacts BEFORE anything leaves it;
# hearth_feed.py joins the hosts, the plan's Flow rows and the broker's per-subject counts into fleet.json.
# Hermetic: stub tmux and systemctl, fixture panes/mailboxes/holder files/proc, a fixture registry and Flow list.
# The redaction cases run the REAL gitleaks 8.30.1 (its rules are the contract's); a missing gitleaks is a FAIL with
# its reason, never a skip.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H="$ROOT/scripts/hearth"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
is() { [ "$2" = "$3" ] && ok || bad "$1: got '$2', want '$3'"; }
ms() { local u=${EPOCHREALTIME/[.,]/}; echo $((u / 1000)); }   # wall clock in ms: $SECONDS counts whole seconds (2.87 s read as 3)
T=$(mktemp -d -p "${TMPDIR:-/tmp}" hearth.XXXXXX) || { echo "FAIL: no temp dir"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
REALHOME=${DREAMTEAM_REAL_HOME:-$HOME}
# the pinned gitleaks through the collector's own resolver (hearth_collect.gitleaks_cmd), from the REAL home: run.sh points
# HOME at a private dir. None here is a FAIL with its reason; the redaction rows below then fail with it (lines dropped).
GLWHY=$(env -u HEARTH_GITLEAKS python3 -I -c 'import shlex, sys; sys.path.insert(0, sys.argv[1]); import hearth_collect as h
c, why = h.gitleaks_cmd(home=sys.argv[2]); print(shlex.join(c) if c else "NONE: " + why)' "$ROOT/scripts/hearth" "$REALHOME" 2>&1 | tail -n 1)
case "$GLWHY" in
  NONE:*|'') GL=false; bad "no gitleaks 8.30.1 on $(hostname -s): ${GLWHY#NONE: } (install mise, or gitleaks 8.30.1 on PATH)" ;;
  *) GL=$GLWHY ;;
esac
# The timed cases (the whole tick: the local host's collector gets 4 s; the hung raven: under 3 s) test the feed's tick and
# raven's timeout, not redaction, so they run GL_FAST: an instant stand-in that reports the fixture token wherever it
# appears, in gitleaks' report shape. The real gitleaks start is slow on a loaded host (4.2 s a call at load 22,
# 1.4-7.7 s at load 45) and would be timed with them. The redaction cases keep the REAL gitleaks (GL).
GL_FAST="$T/bin/gitleaks-fast"
E=$'\033'
TOKEN="ghp_""aB3dEfGh1JkLmN0pQrStUvWxYz0123456789"     # a fake token in gitleaks' github-pat shape

mkdir -p "$T/bin" "$T/panes" "$T/mail" "$T/cache" "$T/proc/4242" "$T/proc/5151"
# stub tmux: list-panes prints $T/panes.list; capture-pane -t %N prints $T/panes/N
cat > "$T/bin/tmux" <<EOF
#!/bin/bash
case "\$1" in
  list-panes) cat "$T/panes.list" ;;
  capture-pane) p="\${@: -1}"; cat "$T/panes/\${p#%}" 2>/dev/null || exit 1 ;;
  *) exit 2 ;;
esac
EOF
# stub systemctl: list-units prints $T/units.list; show prints $T/show.<unit>
cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
[ "\$2" = list-units ] && { cat "$T/units.list"; exit 0; }
[ "\$2" = show ] && { cat "$T/show.\$3"; exit 0; }
exit 2
EOF
# stub raven: `raven flights` answers as a bridge with no flights verb (raven's own exit 22 envelope) unless
# $T/flights.ans names an answer file and $T/flights.rc an exit; every call is logged to $T/raven.calls. The host's
# real raven never answers in this suite.
cat > "$T/bin/raven" <<EOF
#!/bin/bash
echo "\$*" >> "$T/raven.calls"
[ -e "$T/flights.sleep" ] && sleep "\$(cat "$T/flights.sleep")"
[ -e "$T/flights.ans" ] && { cat "$T/flights.ans"; exit "\$(cat "$T/flights.rc" 2>/dev/null || echo 0)"; }
echo '{"code":22,"error":"unknown command \"flights\" (raven help)","ok":false}'; echo 'raven: unknown command "flights" (raven help)' >&2; exit 22
EOF
cat > "$T/bin/gitleaks-fast" <<EOF
#!/bin/bash
exec awk -v t="$TOKEN" 'BEGIN { printf "[" } index(\$0, t) { printf "%s{\"Secret\": \"%s\", \"Match\": \"%s\", \"StartLine\": %d, \"EndLine\": %d}", (n++ ? ", " : ""), t, t, NR, NR } END { print "]" }'
EOF
chmod +x "$T/bin/"*
export HEARTH_TMUX="$T/bin/tmux" HEARTH_SYSTEMCTL="$T/bin/systemctl" HEARTH_MAILDIR="$T/mail" \
       HEARTH_CACHE="$T/cache" HEARTH_PROC="$T/proc" HEARTH_GITLEAKS="$GL" HEARTH_RAVEN="$T/bin/raven"

frame() { printf '%s\n%s\n%s\n%s\n' "────────────" "❯ $1" "────────────" "  Opus 5.5 · effort:high · ctx 42% (84k/200k)"; }
printf 'lane-a\t0\t0\t%%1\tclaude\nlane-a\t0\t1\t%%2\tbash\nlane-b\t0\t0\t%%3\t2.1.355\nshell\t0\t0\t%%4\tbash\nplan-62\t1\t0\t%%5\tclaude\nlane-c\t0\t0\t%%6\tclaude\n' > "$T/panes.list"
{ echo "  ran: export GH_TOKEN=$TOKEN"; echo "  done"; frame ""; echo "  ⏵⏵ bypass permissions on · esc to interrupt"; } > "$T/panes/1"
{ echo "  all quiet"; frame ""; } > "$T/panes/3"
{ echo "  Do you want to proceed?"; echo " ❯ 1. Yes"; echo "   2. No"; } > "$T/panes/5"
{ echo "  work"; frame ""; echo "  You've hit your usage limit · resets 3pm"; } > "$T/panes/6"
printf '%s\n' "2026-12-22T13:09:13-0800 from=sen@familiar: [raven 01ABC] Sen 13:1x: token $TOKEN rotated" > "$T/mail/lane-a.md"
printf '%s\n' "2026-12-22T12:00:00-0800 from=ha@familiar: [raven 01DEF] MAILBODY-7f3e plain line" > "$T/mail/plan-chat.md"

collect() { python3 -I "$H/hearth_collect.py" --host testhost --map plan-62=plan-chat:plan-chat "$@"; }
printf '' > "$T/units.list"
OUT=$(collect) || bad "collect exits 0"
q() { printf '%s' "$OUT" | python3 -I -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }

# --- redaction (red first: the token must not leave the host)
case "$OUT" in *"$TOKEN"*) bad "a gitleaks-shaped token left the host in the collector's output" ;; *) ok ;; esac
is "the pane line keeps its words around [redacted]" "$(q '[l for l in d["lanes"][0]["lines"] if "GH_TOKEN" in l][0]')" "  ran: export GH_TOKEN=[redacted]"
# Sen 12-26 18:3x: "sender and time only, no raven text on a page without a login; redaction is not a login."
case "$OUT" in *MAILBODY-7f3e*) bad "a mail body's words left the host in the collector's output" ;; *) ok ;; esac
is "raven_last is the sender and the time, no words" "$(q '[sorted(l["raven_last"]) for l in d["lanes"] if l["raven_last"]]')" "[['at', 'from'], ['at', 'from']]"
is "redactions counts the pane's substitution on lane-a (mail is not read)" "$(q 'd["lanes"][0]["redactions"]')" "1"
is "no redaction error with a working pass" "$(q 'd["errors"]')" "[]"
# --- lanes: one per Claude Code session, its first pane; bash-only sessions skipped; --map names
is "lane names (map applied, bash session skipped)" "$(q '[l["name"] for l in d["lanes"]]')" "['lane-a', 'lane-b', 'lane-c', 'plan-chat']"
is "first claude pane of the session" "$(q 'd["lanes"][0]["pane"]')" "%1"
is "a version-named pane counts as Claude Code" "$(q 'd["lanes"][1]["pane"]')" "%3"
is "the mailbox comes from the map" "$(q 'd["lanes"][3]["raven_last"]["from"]')" "ha@familiar"
is "raven_last.at is RFC 3339 with a colon offset" "$(q 'd["lanes"][0]["raven_last"]["at"]')" "2026-12-22T13:09:13-08:00"
is "at most 8 lines" "$(q 'max(len(l["lines"]) for l in d["lanes"]) <= 8')" "True"
# --- state classes (lane-survey.sh) and the status line
is "busy" "$(q 'd["lanes"][0]["state"]')" "busy"
is "idle" "$(q 'd["lanes"][1]["state"]')" "idle"
is "walled (a wall phrase in the last 3 lines, not busy)" "$(q 'd["lanes"][2]["state"]')" "walled"
# e059705e (JP 12-26 "why unread?"): with an agent team the last lines are the teammate list, so a wall under the frame
# was never in the last 3: classify must read the wall under the frame (its phrases only: the status line's numbers
# can hold "429"). And the captured idle pane (tests/fixtures/idle-after-turn-pane.txt) classifies idle, not unknown.
cls() { python3 -I -c 'import sys; sys.path[:0] = [sys.argv[1] + "/scripts/hearth", sys.argv[1] + "/scripts/lib"]
import hearth_collect as h, pane_plain as pp
cap = sys.stdin.read(); print(h.classify(cap, pp.process(cap)[0]))' "$ROOT"; }
TEAMWALL="$(printf '%s\n' "  work done" "────────────" "❯ " "────────────" "  ⚠ Usage limit reached · limit resets 8:30pm" \
  "    Continuing automatically at 8:30pm · esc to cancel" "  Opus 5.5 · effort:high · ctx 75% (299k/1M) · 8429MiB free" \
  "  ⏵⏵ bypass permissions on · 55 background tasks · ← 6 agents · ↓ to manage" "  ● main" "  ◯ lane-x  Fix a thing" \
  "  ◯ lane-y  Fix another" "  ◯ lane-z  And one more")"
is "e059705e: a wall under the frame, above the teammate list, is walled" "$(printf '%s' "$TEAMWALL" | cls)" "walled"
is "e059705e control: the same footer without the wall lines is idle (and 8429MiB is no 429 wall)" \
  "$(printf '%s' "$TEAMWALL" | grep -v -e 'Usage limit' -e 'Continuing automatically' | cls)" "idle"
is "e059705e: the captured idle pane classifies idle" "$(cls < "$ROOT/tests/fixtures/idle-after-turn-pane.txt")" "idle"
is "dialog" "$(q 'd["lanes"][3]["state"]')" "dialog"
is "model from the status line" "$(q 'd["lanes"][1]["model"]')" "claude-opus-5-5"
is "ctx_pct from the status line" "$(q 'd["lanes"][1]["ctx_pct"]')" "42"
is "no status line: nulls, not guesses" "$(q '(d["lanes"][3]["model"], d["lanes"][3]["ctx_pct"])')" "(None, None)"

# --- a redaction pass that cannot run drops every line and says so
OUT=$(HEARTH_GITLEAKS=false collect)
case "$OUT" in *"$TOKEN"*) bad "a failed pass let the token through" ;; *) ok ;; esac
is "failed pass: no lines" "$(q 'sum(len(l["lines"]) for l in d["lanes"])')" "0"
is "failed pass: still no raven words" "$(q '[sorted(l["raven_last"] or []) for l in d["lanes"]]')" "[['at', 'from'], [], [], ['at', 'from']]"
is "failed pass: named in errors" "$(q 'd["errors"][0].startswith("redaction pass failed")')" "True"
OUT=$(HEARTH_GITLEAKS="echo not-json" collect)
is "an unreadable report drops the lines" "$(q 'sum(len(l["lines"]) for l in d["lanes"])')" "0"
# The pass writes its report to stdout and prints "[]" when it finds nothing, so an exit 0 with NO output (a wrong
# binary, a wrapper that swallowed it) is a pass that did not report: fail closed, never "no findings".
OUT=$(HEARTH_GITLEAKS=true collect)
case "$OUT" in *"$TOKEN"*) bad "an empty report let the token through" ;; *) ok ;; esac
is "empty report: no lines" "$(q 'sum(len(l["lines"]) for l in d["lanes"])')" "0"
is "empty report: named in errors" "$(q '"empty report" in (d["errors"] or [""])[0]')" "True"
# A finding whose secret is not on its stated StartLine..EndLine (gitleaks numbers stdin lines from 1, as the
# collector joins them) cannot be redacted where it says: fail closed, never skip it. The stand-in reports the token one
# line below where it is (past the last line, too).
cat > "$T/bin/gitleaks-offline" <<EOF
#!/bin/bash
exec awk -v t="$TOKEN" 'BEGIN { printf "[" } index(\$0, t) { printf "%s{\"Secret\": \"%s\", \"Match\": \"%s\", \"StartLine\": %d, \"EndLine\": %d}", (n++ ? ", " : ""), t, t, NR + 1, NR + 1 } END { print "]" }'
EOF
chmod +x "$T/bin/gitleaks-offline"
OUT=$(HEARTH_GITLEAKS="$T/bin/gitleaks-offline" collect)
case "$OUT" in *"$TOKEN"*) bad "a finding off its stated line let the token through" ;; *) ok ;; esac
is "finding off its line: no lines" "$(q 'sum(len(l["lines"]) for l in d["lanes"])')" "0"
is "finding off its line: named in errors" "$(q '"not on its stated line" in (d["errors"] or [""])[0]')" "True"
# Two findings on one secret (two rules): the second is judged against the line as read, not after the first redacted
# it, so a working pass is not taken for an off-line one.
cat > "$T/bin/gitleaks-twice" <<EOF
#!/bin/bash
exec awk -v t="$TOKEN" 'BEGIN { printf "[" } index(\$0, t) { for (k = 0; k < 2; k++) printf "%s{\"Secret\": \"%s\", \"Match\": \"%s\", \"StartLine\": %d, \"EndLine\": %d}", (n++ ? ", " : ""), t, t, NR, NR } END { print "]" }'
EOF
chmod +x "$T/bin/gitleaks-twice"
OUT=$(HEARTH_GITLEAKS="$T/bin/gitleaks-twice" collect)
is "two findings on one secret: no error" "$(q 'd["errors"]')" "[]"
is "two findings on one secret: the line keeps its words around [redacted]" "$(q '[l for l in d["lanes"][0]["lines"] if "GH_TOKEN" in l][0]')" "  ran: export GH_TOKEN=[redacted]"

# --- gate: unit names, class from ExecStart, holding = the holder's pid is in that unit's cgroup
U1=heavy-run-lane-a-1797973459-1187009.service; U2=heavy-run-lane-a-1797973500-1190000.service
printf '%s loaded active running x\n%s loaded active running x\nnot-a-unit loaded active running\n' "$U1" "$U2" > "$T/units.list"
printf 'ActiveEnterTimestamp=Tue 2026-12-22 13:04:19 PST\nExecStart={ path=/usr/bin/bash ; argv[]=/usr/bin/bash -c x heavy-run %s small /x/heavy-run.sh }\nControlGroup=/user.slice/app.slice/%s\n' "$U1" "$U1" > "$T/show.$U1"
printf 'ActiveEnterTimestamp=Tue 2026-12-22 13:05:00 PST\nExecStart={ argv[]=/usr/bin/bash -c x heavy-run %s heavy /x/heavy-run.sh }\nControlGroup=/user.slice/app.slice/%s\n' "$U2" "$U2" > "$T/show.$U2"
echo "who=lane-a host=h class=heavy pid=4242 start=x slot=1/1" > "$T/cache/heavy-job.lock.holder"
echo "0::/user.slice/user-1000.slice/user@1000.service/app.slice/$U2" > "$T/proc/4242/cgroup"
echo "who=lane-a host=h class=small pid=5151 start=x slot=1/1" > "$T/cache/heavy-small.lock.holder"
echo "0::/user.slice/user-1000.slice/user@1000.service/app.slice/some-other.service" > "$T/proc/5151/cgroup"
OUT=$(collect --no-lanes)
is "two heavy-run units, junk skipped" "$(q 'len(d["gate"])')" "2"
is "--no-lanes reads no pane" "$(q 'd["lanes"]')" "[]"
is "class small from ExecStart" "$(q 'd["gate"][0]["class"]')" "small"
is "a holder whose pid is elsewhere does not hold" "$(q 'd["gate"][0]["holding"]')" "False"
is "the holder pid inside the unit's cgroup holds" "$(q 'd["gate"][1]["holding"]')" "True"
is "lane from the unit name" "$(q 'd["gate"][1]["lane"]')" "lane-a"
is "since is RFC 3339" "$(q 'd["gate"][0]["since"][:19]')" "2026-12-22T13:04:19"

# --- builder pieces
cat > "$T/agents.yaml" <<'EOF'
agents:
  sen:        {host: familiar, teams: [fleet]}
  plan-chat:  {host: familiar, teams: [fleet], aliases: [plan-62]}
  lane-a:     {host: serialhub, teams: [fleet]}
  lane-b:     {host: serialhub}
EOF
export HEARTH_REGISTRY="$T/agents.yaml"
py() { python3 -I -c "import sys; sys.path.insert(0, '$H'); import hearth_feed as F; print($1)"; }
is "registry: alias resolves to the id" "$(py 'F.registry()[1]["plan-62"]')" "plan-chat"
is "registry: spire is sen" "$(py 'F.registry()[1]["spire"]')" "sen"
INFO='F.registry()[0]'
is "first sample makes no edge" "$(py "F.edge_deltas({'raven.inbox.sen.from.lane-a': 5}, {'raven.inbox.sen.from.lane-a': 5}, $INFO)")" "([], [])"
is "an inbox rise is an edge and a host edge" "$(py "F.edge_deltas({'raven.inbox.sen.from.lane-a': 5}, {'raven.inbox.sen.from.lane-a': 7}, $INFO)")" \
   "([{'from': 'lane-a', 'to': 'sen', 'count': 2}], [{'from': 'serialhub', 'to': 'familiar', 'count': 2}])"
is "a fall (expiry) is no edge" "$(py "F.edge_deltas({'raven.inbox.sen.from.lane-a': 9}, {'raven.inbox.sen.from.lane-a': 7}, $INFO)")" "([], [])"
is "a new subject is no edge on its first sight" "$(py "F.edge_deltas({}, {'raven.inbox.sen.from.lane-a': 3}, $INFO)")" "([], [])"
is "a team send: once on team:, once per member host" "$(py "F.edge_deltas({'raven.team.fleet.from.sen': 1}, {'raven.team.fleet.from.sen': 2}, $INFO)")" \
   "([{'from': 'sen', 'to': 'team:fleet', 'count': 1}], [{'from': 'familiar', 'to': 'familiar', 'count': 1}, {'from': 'familiar', 'to': 'serialhub', 'count': 1}])"
ROWS='[{"id":"a1","lane":"sen","what":"old","state":"ordered","updated_at":9},{"id":"b2","lane":"sen","what":"w","state":"blocked","state_at":1797973895,"updated_at":5,"last_checkpoint_at":1797973800,"last_line":"x"},{"id":"c3","lane":"sen","what":"done","state":"done","updated_at":99}]'
is "flow: blocked outranks ordered, done is not current" "$(py "F.flow_for($ROWS, 'sen')['row']")" "b2"
is "flow: blocked_since from state_at" "$(py "F.flow_for($ROWS, 'sen')['blocked_since'] is not None")" "True"
is "flow: blocked_since null when not blocked" "$(py "F.flow_for([{'id':'a','lane':'x','state':'in-progress','state_at':5}], 'x')['blocked_since']")" "None"
is "flow: none open is null" "$(py "F.flow_for($ROWS, 'nobody')")" "None"
G='[{"host":"serialhub","unit":"u1","since":"2026-12-22T13:00:00-08:00","class":"small","holding":False},{"host":"gpu0","unit":"u2","since":"2026-12-22T13:05:00-08:00","class":"heavy","holding":True}]'
is "gate: the holding unit beats an older queued one" "$(py "F.pick_gate($G)['unit']")" "u2"
is "gate: queued counts the others" "$(py "F.pick_gate($G)['queued']")" "1"
is "gate: none is null" "$(py "F.pick_gate([])")" "None"

# --- a whole tick: familiar local, an unreachable serialhub, edges and flow from fixtures; fleet.json 0640
printf '{"rows": %s}' "$ROWS" > "$T/flow.json"
cat > "$T/bin/edges" <<'EOF'
#!/bin/bash
echo '{"ok": true, "subjects": {"raven.inbox.sen.from.lane-a": 4}}'
EOF
chmod +x "$T/bin/edges"
printf 'spire\t0\t0\t%%1\tclaude\n' > "$T/panes.list"; printf '' > "$T/units.list"
HEARTH_GITLEAKS="$GL_FAST" HEARTH_HOSTS=familiar,serialhub HEARTH_SSH=false HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" \
  python3 -I "$H/hearth_feed.py" --once --out "$T/state/fleet.json" || bad "feed --once exits 0"
F="$T/state/fleet.json"
is "fleet.json mode 0640" "$(stat -c %a "$F" 2>/dev/null)" "640"
is "state dir mode 0750" "$(stat -c %a "$T/state" 2>/dev/null)" "750"
is "no temp file left" "$(ls -A "$T/state" | grep -c '^\.fleet\.')" "0"
fq() { python3 -I -c "import json,sys; d=json.load(open(sys.argv[2])); print(eval(sys.argv[1]))" "$1" "$F"; }
is "schema" "$(fq 'd["schema"]')" "hearth/1"
is "unreachable host says so" "$(fq '[(h["name"], h["reachable"]) for h in d["hosts"]]')" "[('familiar', True), ('serialhub', False)]"
is "spire's lane is sen with its flow row" "$(fq '(d["lanes"][0]["name"], d["lanes"][0]["flow"]["row"])')" "('sen', 'b2')"
is "first tick: no edges" "$(fq 'd["edges"]')" "[]"
case "$(cat "$F")" in *"$TOKEN"*) bad "the token reached fleet.json" ;; *) ok ;; esac
# an older collector (a host not yet updated) still sends raven text: the feed serves the sender and the time only
cat > "$T/bin/oldcollect" <<'EOF3'
#!/bin/bash
echo '{"host": "familiar", "sampled_at": "2026-12-26T18:40:00-08:00", "gate": [], "errors": [], "redactions": 0, "lanes": [{"name": "sen", "host": "familiar", "pane": "%1", "state": "idle", "lines": [], "redactions": 0, "raven_last": {"at": "2026-12-26T18:39:00-08:00", "from": "ha@familiar", "text": "[raven 01X] MAILBODY-7f3e", "subject": "MAILBODY-7f3e"}, "error": null}]}'
EOF3
chmod +x "$T/bin/oldcollect"
HEARTH_HOSTS=familiar HEARTH_COLLECT="$T/bin/oldcollect" HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" \
  python3 -I "$H/hearth_feed.py" --once --out "$T/state/old.json" || bad "feed --once (old collector) exits 0"
case "$(cat "$T/state/old.json")" in *MAILBODY-7f3e*) bad "an older collector's mail words reached fleet.json" ;; *) ok ;; esac
is "an older collector's raven is the sender and the time" \
  "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["lanes"][0]["raven_last"])' "$T/state/old.json")" \
  "{'at': '2026-12-26T18:39:00-08:00', 'from': 'ha@familiar'}"
# a host read once and then unreachable: its lanes stay, unknown, no lines
cat > "$T/bin/ssh" <<EOF2
#!/bin/bash
[ -e "$T/down" ] && exit 255
shift 4; host=\$1; shift; HEARTH_TMUX="$T/bin/tmux" HEARTH_SYSTEMCTL="$T/bin/systemctl" HEARTH_MAILDIR="$T/mail" HEARTH_CACHE="$T/cache" HEARTH_PROC="$T/proc" bash -c "\$*"
EOF2
chmod +x "$T/bin/ssh"
R=$(HEARTH_HOSTS=serialhub HEARTH_SSH="$T/bin/ssh -o BatchMode=yes -o ConnectTimeout=4" HEARTH_REMOTE_COLLECT="$H/hearth_collect.py" \
    HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" python3 -I -c "
import sys, os; sys.path.insert(0, '$H'); import hearth_feed as F
f = F.Feed(); a = f.tick(); open('$T/down', 'w').close(); b = f.tick()
print([(l['name'], l['state'], len(l['lines'])) for l in a['lanes']], [(l['name'], l['state'], l['lines'], l['pane'], l['error'][:16]) for l in b['lanes']], b['hosts'][0]['reachable'])")
is "an unreachable host keeps its last lanes as unknown" "$R" "[('sen', 'busy', 7)] [('sen', 'unknown', [], '%1', 'host unreachable')] False"

# --- ravens in flight (raven Flow 6bfed096 / a842ef11; realmwatch b90d4487): the collector asks `raven flights --json
# --since 60s` on a lane host and keeps {id, at, from, to} only; the feed merges the hosts into fleet.json "messages"
# (one per (id, to), by time). A bridge with no flights verb is an empty list and no error (Sen 03:1x: fail-soft);
# any other failure is an empty list plus messages_error. Never a body, never a key the contract does not name.
I1=01JZ0000000000000000000001; I2=01JZ0000000000000000000002; I3=01JZ0000000000000000000003
cat > "$T/fl.good" <<EOF
{"ok": true, "host": "testhost", "at": "2026-12-27T03:10:00-08:00", "since": "2026-12-27T03:09:00-08:00", "partial": false, "unreadable": [],
 "messages": [
  {"id": "$I2", "at": "2026-12-27T03:09:40-08:00", "from": "sen@familiar", "to": "lane-a@testhost", "body": "MAILBODY-9c1d"},
  {"id": "not-a-ulid", "at": "2026-12-27T03:09:41-08:00", "from": "sen@familiar", "to": "lane-a@testhost"},
  {"id": "$I3", "at": "2026-12-27T03:09:42-08:00", "from": "a b@familiar", "to": "lane-a@testhost"},
  {"id": "$I1", "at": "2026-12-27T03:09:30-08:00", "from": "ha@familiar", "to": "plan-chat@testhost"}]}
EOF
fl() { rm -f "$T/flights.ans" "$T/flights.rc" "$T/raven.calls"; [ -n "${1:-}" ] && cp "$1" "$T/flights.ans"; [ -n "${2:-}" ] && echo "$2" > "$T/flights.rc"; return 0; }
fl "$T/fl.good"; OUT=$(collect) || bad "collect (flights) exits 0"
is "flights: asked as raven flights --json --since 60s" "$(cat "$T/raven.calls" 2>/dev/null)" "flights --json --since 60s"
is "flights: the valid messages, their four keys only, in raven's order" "$(q 'd.get("messages")')" \
   "[{'at': '2026-12-27T03:09:40-08:00', 'from': 'sen@familiar', 'id': '$I2', 'to': 'lane-a@testhost'}, {'at': '2026-12-27T03:09:30-08:00', 'from': 'ha@familiar', 'id': '$I1', 'to': 'plan-chat@testhost'}]"
is "flights: no messages_error on a good answer" "$(q '"messages_error" in d')" "False"
case "$OUT" in *MAILBODY-9c1d*) bad "a body key in raven's answer left the host" ;; *) ok ;; esac
fl; OUT=$(collect) || bad "collect (no verb) exits 0"
is "flights: no flights verb is an empty list" "$(q 'd.get("messages")')" "[]"
is "flights: no flights verb is no error" "$(q '"messages_error" in d')" "False"
printf 'raven: boom\n' > "$T/fl.bad"; fl "$T/fl.bad" 1; OUT=$(collect) || bad "collect (raven fails) exits 0"
is "flights: a failing raven is an empty list" "$(q 'd.get("messages")')" "[]"
is "flights: a failing raven says so" "$(q 'd.get("messages_error")')" "flights: exit 1"
is "flights: a failing raven is not a lane error" "$(q '[l["error"] for l in d["lanes"]][:1]')" "[None]"
sed 's/"partial": false, "unreadable": \[\]/"partial": true, "unreadable": [{"agent": "x@testhost", "error": "unreadable"}]/' "$T/fl.good" > "$T/fl.part"
fl "$T/fl.part"; OUT=$(collect) || bad "collect (partial) exits 0"
is "flights: a partial answer keeps its messages" "$(q 'len(d.get("messages") or [])')" "2"
is "flights: a partial answer names it" "$(q 'd.get("messages_error")')" "flights: partial (1 mailbox unreadable)"
printf '{"ok": true, "messages": "nope"}\n' > "$T/fl.odd"; fl "$T/fl.odd"; OUT=$(collect) || bad "collect (odd answer) exits 0"
is "flights: an answer without a messages list is an error" "$(q '(d.get("messages"), d.get("messages_error"))')" "([], 'flights: unreadable answer')"
fl "$T/fl.good"; OUT=$(collect --no-lanes) || bad "collect --no-lanes exits 0"
is "flights: a gate-only host does not ask raven" "$([ -e "$T/raven.calls" ] && echo asked || echo not)" "not"
is "flights: a gate-only host has an empty list" "$(q 'd.get("messages")')" "[]"
OUT=$(HEARTH_RAVEN="$T/bin/no-such-raven" collect) || bad "collect (no raven) exits 0"
is "flights: no raven binary is an empty list and an error" "$(q '(d.get("messages"), d.get("messages_error"))')" "([], 'flights: FileNotFoundError')"
# (787 r1 M1) odd raven output never costs the host's doc: the collector still prints its lanes
sed 's/"partial": false, "unreadable": \[\]/"partial": true, "unreadable": 3/' "$T/fl.good" > "$T/fl.intu"
fl "$T/fl.intu"; OUT=$(collect) || bad "collect (int unreadable) exits 0"
is "flights: an int unreadable keeps the doc and the messages" "$(q '(len(d["lanes"]) > 0, len(d.get("messages") or []), d.get("messages_error"))')" "(True, 2, 'flights: partial (some mailboxes unreadable)')"
python3 -I -c 'print("[" * 200000 + "]" * 200000)' > "$T/fl.deep"; fl "$T/fl.deep"; OUT=$(collect) || bad "collect (deep answer) exits 0"
is "flights: an answer past the parser's depth is an error, the doc stays" "$(q '(len(d["lanes"]) > 0, d.get("messages"), d.get("messages_error"))')" "(True, [], 'flights: RecursionError')"
# (787 r1 M2) a hung raven costs at most 1 s and says so: never the familiar doc's 4 s bound
fl "$T/fl.good"; echo 5 > "$T/flights.sleep"; t0=$(ms); OUT=$(HEARTH_GITLEAKS="$GL_FAST" collect) || bad "collect (hung raven) exits 0"; rm -f "$T/flights.sleep"
is "flights: a hung raven is an empty list and TimeoutExpired" "$(q '(d.get("messages"), d.get("messages_error"))')" "([], 'flights: TimeoutExpired')"
is "flights: a hung raven costs under 3 s of the collector" "$(d=$(( $(ms) - t0 )); [ "$d" -lt 3000 ] && echo yes || echo "no ($d ms)")" "yes"
# (787 r1 L1) the shapes are whole and ASCII: a trailing newline or a non-ASCII digit is not a raven in flight
cat > "$T/fl.shape" <<EOF
{"ok": true, "partial": false, "unreadable": [], "messages": [
  {"id": "$I1\n", "at": "2026-12-27T03:09:30-08:00", "from": "ha@familiar", "to": "sen@familiar"},
  {"id": "$I2", "at": "2026-12-27T03:09:30-08:00", "from": "ha@familiar\n", "to": "sen@familiar"},
  {"id": "$I3", "at": "٢٠٢٦-12-27T03:09:30-08:00", "from": "ha@familiar", "to": "sen@familiar"},
  {"id": "$I3", "at": "2026-12-27T03:09:31-08:00", "from": "ha@familiar", "to": "sen@familiar"}]}
EOF
fl "$T/fl.shape"; OUT=$(collect) || bad "collect (shapes) exits 0"
is "flights: a trailing newline or a non-ASCII digit is dropped" "$(q '[(m["id"][-1], m["at"][-14:-6]) for m in d.get("messages", [])]')" "[('3', '03:09:31')]"

# the feed: two lane hosts, one message seen by both (the same id and receiver), out of order; a key outside the four
# (an older or odd collector) never reaches fleet.json; a host's messages_error is named in the feed's
cat > "$T/bin/fcollect" <<EOF
#!/bin/bash
# a collector per host: --host familiar or serialhub picks its canned answer
case " \$* " in
  *" familiar "*) echo '{"host": "familiar", "sampled_at": "2026-12-27T03:10:00-08:00", "gate": [], "errors": [], "redactions": 0, "lanes": [], "messages": [{"id": "$I2", "at": "2026-12-27T03:09:40-08:00", "from": "sen@familiar", "to": "lane-a@serialhub", "body": "MAILBODY-4b2a"}, {"id": "$I1", "at": "2026-12-27T03:09:30-08:00", "from": "ha@familiar", "to": "sen@familiar"}]}' ;;
  *) echo '{"host": "serialhub", "sampled_at": "2026-12-27T03:10:00-08:00", "gate": [], "errors": [], "redactions": 0, "lanes": [], "messages": [{"id": "$I2", "at": "2026-12-27T03:09:40-08:00", "from": "sen@familiar", "to": "lane-a@serialhub"}, {"id": "$I3", "at": "2026-12-27T03:09:35-08:00", "from": "sen@familiar", "to": "lane-b@serialhub"}], "messages_error": "flights: partial (1 mailbox unreadable)"}' ;;
esac
EOF
chmod +x "$T/bin/fcollect"
cat > "$T/bin/fssh" <<EOF
#!/bin/bash
shift 4; host=\$1; shift; exec "$T/bin/fcollect" --host "\$host"
EOF
chmod +x "$T/bin/fssh"
HEARTH_HOSTS=familiar,serialhub HEARTH_COLLECT="$T/bin/fcollect --host familiar" HEARTH_SSH="$T/bin/fssh -o BatchMode=yes -o ConnectTimeout=4" \
  HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" python3 -I "$H/hearth_feed.py" --once --out "$T/state/fl.json" \
  || bad "feed --once (flights) exits 0"
F="$T/state/fl.json"
is "feed: messages merged, one per (id, to), by time" "$(fq '[(m["id"][-1], m["to"]) for m in d.get("messages", [])]')" \
   "[('1', 'sen@familiar'), ('3', 'lane-b@serialhub'), ('2', 'lane-a@serialhub')]"
is "feed: each message carries the four keys only" "$(fq 'sorted({k for m in d.get("messages", []) for k in m})')" "['at', 'from', 'id', 'to']"
case "$(cat "$F")" in *MAILBODY-4b2a*) bad "a collector's body key reached fleet.json" ;; *) ok ;; esac
is "feed: a host's messages_error is named" "$(fq 'd.get("messages_error")')" "serialhub: flights: partial (1 mailbox unreadable)"
is "feed: an older collector (no messages) is an empty list, no error" "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print((d.get("messages"), "messages_error" in d))' "$T/state/old.json")" "([], False)"
# (787 r1 M1 feed side, Info) an odd collector doc: messages not a list, an error that is not the collector's own
# vocabulary. The tick still writes fleet.json, with an empty list and a fixed error line.
cat > "$T/bin/oddcollect" <<'EOF4'
#!/bin/bash
echo '{"host": "familiar", "sampled_at": "2026-12-27T03:10:00-08:00", "gate": [], "errors": [], "redactions": 0, "lanes": [], "messages": 5, "messages_error": "MAILBODY-e81f: <b>hi</b>"}'
EOF4
chmod +x "$T/bin/oddcollect"
HEARTH_HOSTS=familiar HEARTH_COLLECT="$T/bin/oddcollect" HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" \
  python3 -I "$H/hearth_feed.py" --once --out "$T/state/odd.json" || bad "feed --once (odd collector) exits 0"
is "feed: an int messages is an empty list; an odd error is a fixed line" \
   "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print((d.get("messages"), d.get("messages_error")))' "$T/state/odd.json" 2>&1)" \
   "([], 'familiar: flights: unreadable error')"
case "$(cat "$T/state/odd.json" 2>/dev/null)" in *MAILBODY-e81f*) bad "an odd messages_error reached fleet.json" ;; *) ok ;; esac
# (787 r1 L2, Sen 03:3x) the host half of from and to is kept only for a host in the feed's host list; any other host
# renders as the bare agent name, and the message still counts, so a stray name never reaches a page and a count never
# goes missing
cat > "$T/bin/straycollect" <<EOF
#!/bin/bash
echo '{"host": "familiar", "sampled_at": "2026-12-27T03:10:00-08:00", "gate": [], "errors": [], "redactions": 0, "lanes": [], "messages": [{"id": "$I1", "at": "2026-12-27T03:09:30-08:00", "from": "ha@STRAYHOST-5d1e", "to": "sen@familiar"}, {"id": "$I2", "at": "2026-12-27T03:09:40-08:00", "from": "sen@familiar", "to": "lane-x@STRAYHOST-5d1e"}]}'
EOF
chmod +x "$T/bin/straycollect"
HEARTH_HOSTS=familiar HEARTH_COLLECT="$T/bin/straycollect" HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" \
  python3 -I "$H/hearth_feed.py" --once --out "$T/state/stray.json" || bad "feed --once (stray host) exits 0"
is "feed: a known host keeps its half; an unknown host is the bare agent name; both messages count" \
   "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print([(m["from"], m["to"]) for m in d.get("messages", [])])' "$T/state/stray.json" 2>&1)" \
   "[('ha', 'sen@familiar'), ('sen@familiar', 'lane-x')]"
case "$(cat "$T/state/stray.json" 2>/dev/null)" in *STRAYHOST-5d1e*) bad "a host outside the feed's list reached fleet.json" ;; *) ok ;; esac

# agents work on the gate hosts gpu0 and gpu1 too (Flow d57dbe69: three on gpu1, none in the feed): the feed's own ssh
# call must ask every host it reads for its lanes, by default, and a gate host keeps its gate beside them
rm -f "$T/down"; printf 'lane-g\t0\t0\t%%1\tclaude\n' > "$T/panes.list"; printf '%s loaded active running x\n' "$U2" > "$T/units.list"
for h in serialhub gpu0 gpu1; do
  HEARTH_GITLEAKS="$GL_FAST" HEARTH_HOSTS=$h HEARTH_SSH="$T/bin/ssh -o BatchMode=yes -o ConnectTimeout=4" HEARTH_REMOTE_COLLECT="$H/hearth_collect.py" \
    HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" python3 -I -c "
import sys; sys.path.insert(0, '$H'); import hearth_feed as F
info, names = F.registry(); got, _ = F.run_json(F.collect_cmd('$h', info, names), 6)
print([(l['name'], l['host']) for l in F.Feed().tick()['lanes']], [u['lane'] for u in got['gate']])" > "$T/lanes.$h" 2>&1
  is "$h: its lanes are in the feed, its gate is read" "$(tail -n 1 "$T/lanes.$h")" "[('lane-g', '$h')] ['lane-a']"
done

# Squire (Flow d57dbe69) runs on katana in the tmux session `ember`, whose pane command is the launcher's bash with claude
# below it. katana is JP's desktop and the feed is served without a login: registered sessions only, and no pane line.
mkdir -p "$T/proc/700/task/700" "$T/proc/701/task/701" "$T/proc/702" "$T/proc/800/task/800" "$T/proc/801"
echo "701 " > "$T/proc/700/task/700/children"; echo bash > "$T/proc/700/comm"          # bash -> timeout -> claude
echo "702 " > "$T/proc/701/task/701/children"; echo timeout > "$T/proc/701/comm"; echo 2.1.355 > "$T/proc/702/comm"
echo "801 " > "$T/proc/800/task/800/children"; echo bash > "$T/proc/800/comm"; echo vim > "$T/proc/801/comm"
printf 'registry: x\nagents:\n  squire: {host: katana}\n  sen: {host: familiar}\n' > "$T/kreg.yaml"
{ echo "  PRIVATE-9c1d a page JP has open"; frame ""; echo "  esc to interrupt"; } > "$T/panes/7"
cp "$T/panes/7" "$T/panes/8"
printf 'ember\t0\t0\t%%7\tbash\t700\njp-own\t0\t0\t%%8\tclaude\t900\n' > "$T/panes.list"
ktick() { HEARTH_REGISTRY="$T/kreg.yaml" HEARTH_GITLEAKS="$GL_FAST" HEARTH_HOSTS=katana HEARTH_SSH="$T/bin/ssh -o BatchMode=yes -o ConnectTimeout=4" \
  HEARTH_REMOTE_COLLECT="$H/hearth_collect.py" HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" python3 -I "$H/hearth_feed.py" --once --out "$T/state/k.json"; }
kq() { python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))" "$T/state/k.json" "$1" 2>&1 | tail -n 1; }
ktick
is "katana: Squire is in the feed by name, and nobody's own session is" "$(kq '[(l["name"], l["host"]) for l in d["lanes"]]')" "[('squire', 'katana')]"
is "katana: Squire's state is read" "$(kq '[l["state"] for l in d["lanes"]]')" "['busy']"
is "katana: no pane line is sent, and that is no error" "$(kq '[(l["lines"], l["error"]) for l in d["lanes"]]')" "[([], None)]"
case "$(cat "$T/state/k.json")" in *PRIVATE-9c1d*|*jp-own*) bad "a desktop's pane text or own session reached fleet.json" ;; *) ok ;; esac
# the desktop's own collector holds it before anything leaves the host, and the feed asks it to
KD=$(python3 -I "$H/hearth_collect.py" --host katana --registered-only --map ember=squire:squire)
case "$KD" in *PRIVATE-9c1d*|*jp-own*) bad "pane text or another session left the desktop" ;; *'"name": "squire"'*) ok ;; *) bad "the desktop's collector lists no Squire: ${KD:0:120}" ;; esac
is "the feed asks a desktop, and only a desktop, for registered sessions only" "$(py '[h for h in F.HOSTS if "--registered-only" in " ".join(F.collect_cmd(h, {}, {}))]')" "['katana']"
printf 'ember\t0\t0\t%%7\tbash\t800\n' > "$T/panes.list"; ktick
is "katana: a shell with no claude below it is no lane" "$(kq 'd["lanes"]')" "[]"
printf 'ember\t0\t0\t%%7\tbash\t999\n' > "$T/panes.list"; ktick
is "katana: a process that is gone is no lane, and the host was read" "$(kq '(d["lanes"], d["hosts"][0]["reachable"])')" "([], True)"
# an odd collector on katana (an edit in a synced tree): the feed itself lets only a registered agent's own values through
cat > "$T/bin/oddkatana" <<'EOF'
#!/bin/bash
echo '{"host":"katana","sampled_at":"NOW","gate":[],"errors":["ODD-77aa err"],
 "messages_error":"flights: ODD 77aa words","messages":[
 {"id":"01ARZ3NDEKTSV4RRFFQ69G5FAV","at":"NOW","from":"sen@familiar","to":"squire@katana"},
 {"id":"01ARZ3NDEKTSV4RRFFQ69G5FAW","at":"NOW","from":"sen@familiar","to":"ODD-77aa@katana"},
 {"id":"01ARZ3NDEKTSV4RRFFQ69G5FAX","at":"NOW","from":"ODD-77aa@familiar","to":"squire@katana"},
 {"id":"01ARZ3NDEKTSV4RRFFQ69G5FAY","at":"NOW","from":"squire@katana","to":"sen@familiar"}, 7, {"to":["ODD-77aa"]}],
 "lanes":[
 {"name":"squire","host":"elsewhere","pane":"ODD-77aa","model":"ODD-77aa","ctx_pct":"ODD-77aa","state":"ODD-77aa","lines":["ODD-77aa"],"redactions":"ODD-77aa","raven_last":{"at":"ODD-77aa x","from":"ODD-77aa x"},"error":"ODD-77aa"},
 {"name":"jp-own","host":"katana","pane":"%1","state":"busy","lines":[]}, "ODD-77aa", {"name":["ODD-77aa"]}]}'
EOF
sed -i "s/\"NOW\"/\"$(date +%FT%T%:z)\"/g" "$T/bin/oddkatana"      # the feed takes a recent time only
chmod +x "$T/bin/oddkatana"
HEARTH_REGISTRY="$T/kreg.yaml" HEARTH_HOSTS=katana HEARTH_SSH="$T/bin/oddkatana" HEARTH_FLOW_JSON="$T/flow.json" HEARTH_EDGES="$T/bin/edges" \
  python3 -I "$H/hearth_feed.py" --once --out "$T/state/k.json"
is "an odd collector on katana: Squire alone, on katana, unknown" "$(kq '[(l["name"], l["host"], l["state"], l["lines"], l["pane"], l["raven_last"]) for l in d["lanes"]]')" "[('squire', 'katana', 'unknown', [], None, None)]"
is "and it is said to be in error" "$(kq '[l["error"] for l in d["lanes"]]')" "['collector error']"
is "and only mail between registered agents, to one on that host" "$(kq '[(m["from"], m["to"]) for m in d["messages"]]')" "[('sen', 'squire@katana')]"
is "and its mail error is a fixed word" "$(kq 'd["messages_error"]')" "katana: flights: error"
case "$(cat "$T/state/k.json")" in *ODD-77aa*|*'ODD 77aa'*|*jp-own*|*elsewhere*) bad "an odd collector's text from a desktop reached fleet.json" ;; *) ok ;; esac
is "a desktop's mail: from an agent, an alias or a lane read elsewhere this tick; nobody else, and no lane it claims itself" "$(cd "$ROOT/scripts/hearth" && python3 -c '
import hearth_feed as F
info, names = {"squire": {"host": "katana"}, "sen": {"host": "familiar"}}, {"squire": "squire", "sen": "sen", "spire": "sen"}
m = [{"id": "01ARZ3NDEKTSV4RRFFQ69G5FA" + c, "at": F.now_iso(), "from": f, "to": "squire@katana"} for c, f in
     zip("ABCDE", ("sen@familiar", "spire@familiar", "realm-atlas@gpu1", "jp-chat@katana", "own@katana"))]
last = lambda f: [{"name": "squire", "raven_last": {"at": F.now_iso(), "from": f}}, {"name": "own"}]
got = {"katana": ({"lanes": last("jp-chat@katana"), "messages": m}, None), "gpu1": ({"lanes": [{"name": "realm-atlas"}, 7, {"name": []}]}, None),
       "gpu0": (None, "down"), "serialhub": ({"lanes": 5}, None)}
s = F.senders(got, names)
d = F.desktop_doc("katana", got["katana"][0], info, s)
e = F.desktop_doc("katana", {"lanes": last("realm-atlas@gpu1")}, info, s)
print([x["from"] for x in d["messages"]], d["lanes"][0]["raven_last"], e["lanes"][0]["raven_last"]["from"])')" "['sen@familiar', 'spire@familiar', 'realm-atlas@gpu1'] None realm-atlas@gpu1"
is "the last raven's host is one the feed reads, or it is left out" "$(cd "$ROOT/scripts/hearth" && python3 -c '
import hearth_feed as F
def frm(f):
    d = F.desktop_doc("katana", {"lanes": [{"name": "squire", "raven_last": {"at": F.now_iso(), "from": f}}]}, {"squire": {"host": "katana"}}, {"sen"})
    return (d["lanes"][0]["raven_last"] or {}).get("from")
print([frm(f) for f in ("sen@familiar", "sen", "sen@ODD-77aa.now", "sen@familiar@ODD-77aa", "@familiar", "ODD-77aa@familiar")])')" "['sen@familiar', 'sen', 'sen', 'sen', None, None]"
is "no number, model, id or time of a desktop's can spell a word; an agent has one lane; mail is capped" "$(cd "$ROOT/scripts/hearth" && python3 -c '
import datetime as dt, hearth_feed as F
word, now, old = "JPREADSDXVRCEPAPERSTQNXGHT", F.now_iso(), "1234567890123456789012345678T:"
def doc(at=now, n=1, mid=word, **lane):
    return F.desktop_doc("katana", {"sampled_at": at, "lanes": [dict({"name": "squire", "raven_last": {"at": at, "from": "sen"}}, **lane)] * 2,
        "messages": [{"id": mid, "at": at, "from": "sen@familiar", "to": "squire@katana"}] * n}, {"squire": {"host": "katana"}}, {"sen"})
lane = lambda **k: doc(**k)["lanes"][0]
print(len(doc()["lanes"]), [lane(ctx_pct=c)["ctx_pct"] for c in (0, 42, 100, 101, -1, True, int.from_bytes(b"JP reads"))])
print([lane(model=m)["model"] for m in ("claude-opus-5-6", "claude-fable-5", "claude-jpdivorcepap-4-2", "claude-opus-5-6-7", "claude-opus-123456")])
ids = [doc(mid=i)["messages"][0]["id"] for i in (word, word, word[::-1])]
print(ids[0] == ids[1] != ids[2], word in ids, all(F.flight(m) for m in doc()["messages"]), len(doc(n=500)["messages"]))
far = [(dt.datetime.now().astimezone() + dt.timedelta(days=x)).isoformat(timespec="seconds") for x in (-40, 3)]
print([(d["sampled_at"], d["lanes"][0]["raven_last"], d["messages"]) for d in map(doc, far + [old, "9999-99-99T99:99:99+99:99", "0001-01-01T00:00:00+14:00"])] == [(None, None, [])] * 5,
      doc()["sampled_at"] == now, lane()["raven_last"]["at"] == now, doc()["messages"][0]["at"] == now,
      F.recent(dt.datetime.fromisoformat(now).astimezone(dt.timezone(dt.timedelta(hours=5, minutes=17))).isoformat().replace("+05:17", ".123456+05:17")) == now)')" "1 [0, 42, 100, None, None, None, None]
['claude-opus-5-6', 'claude-fable-5', None, None, None]
True False True 20
True True True True True"
is "the feed asks katana by default" "$(python3 -I -c "import sys; sys.path.insert(0, '$H'); import hearth_feed as F; print('katana' in F.HOSTS, 'katana' in F.GATE_HOSTS)" 2>&1 | tail -n 1)" "True False"
# on every host a shell over claude is a lane only when the registry names the session; panes.list is put back after it
printf 'plan-62\t0\t0\t%%3\tbash\t700\nother\t0\t0\t%%3\tbash\t700\n' > "$T/panes.list"
is "a shell over claude counts for a mapped session only" "$(collect | python3 -I -c 'import json,sys; print([l["name"] for l in json.load(sys.stdin)["lanes"]])')" "['plan-chat']"
# a real claude pane wins over a shell above one, wherever it stands; and claude four levels down is somebody else's
printf 'plan-62\t0\t0\t%%4\tbash\t700\nplan-62\t0\t1\t%%3\tclaude\t9\n' > "$T/panes.list"
is "a mapped session's own claude pane wins over a shell pane before it" "$(collect | python3 -I -c 'import json,sys; print([l["pane"] for l in json.load(sys.stdin)["lanes"]])')" "['%3']"
for i in 900 901 902 903; do mkdir -p "$T/proc/$i/task/$i"; echo "$((i+1))" > "$T/proc/$i/task/$i/children"; echo bash > "$T/proc/$i/comm"; done
mkdir -p "$T/proc/904"; echo claude > "$T/proc/904/comm"
printf 'plan-62\t0\t0\t%%3\tbash\t900\n' > "$T/panes.list"
is "claude four levels below a shell is no lane" "$(collect | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["lanes"])')" "[]"
printf 'plan-62\t0\t0\t%%3\tbash\t901\n' > "$T/panes.list"
is "claude three levels below it is" "$(collect | python3 -I -c 'import json,sys; print([l["name"] for l in json.load(sys.stdin)["lanes"]])')" "['plan-chat']"
printf 'lane-g\t0\t0\t%%1\tclaude\n' > "$T/panes.list"

# the user unit: one ExecStart, python3 -I on the feed script this repo ships (the synced checkout path), nothing else
U="$ROOT/systemd/hearth-feed.service"
is "the unit has one ExecStart" "$(grep -cE '^[[:space:]]*ExecStart[[:space:]]*=' "$U")" "1"
EX=$(grep -E '^[[:space:]]*ExecStart[[:space:]]*=' "$U" | cut -d= -f2-)
is "the unit runs python3 -I on the feed" "$EX" "/usr/bin/python3 -I %h/Projects/dreamteam/scripts/hearth/hearth_feed.py"
is "the script the unit names exists in this repo" "$([ -f "$ROOT/scripts/hearth/hearth_feed.py" ] && echo yes)" "yes"

# --- which gitleaks 8.30.1 (Flow 4e34f033: on exchange, no mise and a source-built gitleaks that prints no version, the
# redaction rows failed as an IndexError, a 0 count and a FileNotFoundError, and a dropped-lines cascade 30 rows later).
# ONE resolver, hearth_collect.gitleaks_cmd(home, path), serves the collector and this test: HEARTH_GITLEAKS (a seam),
# else mise on PATH, else <home>/.local/bin/mise (each as `mise exec gitleaks@8.30.1 -- gitleaks`), else a gitleaks on
# PATH whose `version` prints 8.30.1; else none, with the reason. Stubs only, on a PATH and a home made here.
G="$T/gl"; mkdir -p "$G/pm" "$G/pg" "$G/pbad" "$G/empty" "$G/home/.local/bin" "$G/nohome"
printf '#!/bin/bash\nwhile read -r _; do :; done\nprintf "%%s\\n" "$*" >> "%s/mise.calls"\necho "[]"\n' "$G" > "$G/pm/mise"
cp "$G/pm/mise" "$G/home/.local/bin/mise"
printf '#!/bin/bash\n[ "$1" = version ] && { echo v8.30.1; exit 0; }\nexit 9\n' > "$G/pg/gitleaks"
printf '#!/bin/bash\n[ "$1" = version ] && { echo "version is set by build process"; exit 0; }\nexit 9\n' > "$G/pbad/gitleaks"
chmod +x "$G/pm/mise" "$G/home/.local/bin/mise" "$G/pg/gitleaks" "$G/pbad/gitleaks"
gc() { env -u HEARTH_GITLEAKS python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import hearth_collect as h
c, why = h.gitleaks_cmd(home=sys.argv[2], path=sys.argv[3]); print(" ".join(c) if c else "NONE: " + why)' "$H" "$1" "$2" 2>&1 | tail -n 1; }
is "gitleaks: mise on PATH first" "$(gc "$G/home" "$G/pm:$G/pg")" "$G/pm/mise exec gitleaks@8.30.1 -- gitleaks"
is "gitleaks: else <home>/.local/bin/mise" "$(gc "$G/home" "$G/empty:$G/pg")" "$G/home/.local/bin/mise exec gitleaks@8.30.1 -- gitleaks"
is "gitleaks: else a gitleaks on PATH that prints 8.30.1" "$(gc "$G/nohome" "$G/empty:$G/pg")" "$G/pg/gitleaks"
is "gitleaks: a gitleaks without that version is no gitleaks 8.30.1, and the reason says so" \
  "$(gc "$G/nohome" "$G/pbad" | grep -c "NONE: .*$G/pbad/gitleaks.*version is set by build process")" "1"
is "gitleaks: nothing at all is none, with a reason" "$(gc "$G/nohome" "$G/empty" | grep -c '^NONE: .*no mise')" "1"
is "gitleaks: HEARTH_GITLEAKS wins (the test seam)" \
  "$(HEARTH_GITLEAKS="/x/gl --flag" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import hearth_collect as h
print(" ".join(h.gitleaks_cmd(home="/nowhere", path="")[0]))' "$H" 2>&1 | tail -n 1)" "/x/gl --flag"
# the collector itself goes through the resolver: no seam, a home without mise, mise on PATH -> that mise runs the pass
OUTG=$(env -u HEARTH_GITLEAKS HOME="$G/nohome" PATH="$G/pm:/usr/bin:/bin" python3 -I "$H/hearth_collect.py" --host testhost 2>&1)
is "the collector with mise only on PATH: no redaction error" "$(printf '%s' "$OUTG" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["errors"])' 2>&1 | tail -n 1)" "[]"
is "the collector ran the pinned pass through the PATH mise" "$(grep -c '^exec gitleaks@8.30.1 -- gitleaks stdin' "$G/mise.calls" 2>/dev/null)" "1"

echo "test-hearth-feed: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
