#!/usr/bin/env bash
# CHECK interface-issues (scripts/interface-issues-check.sh) against a STUB gh that answers the issue search from
# fixture files, a stub mail command, a fixed clock, and its own state and checks dirs. No network.
# The check FAILS CLOSED: every case that cannot produce a judged line must publish a fail line and send nothing.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${IFACE_SCRIPT:-$ROOT/scripts/interface-issues-check.sh}"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/test-iface.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
mkdir -p "$T/bin" "$T/state" "$T/checks" "$T/cfg" "$T/fx"
NOW=1800000000; DAY=86400
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
OLD=$(iso $((NOW - 16 * DAY))); EDGE=$(iso $((NOW - 7 * DAY))); NEW=$(iso $((NOW - 2 * DAY)))

# the stub: the query's qualifier picks $FX/<user|org>-<name>.json; GH_FAIL=<qualifier> fails it; GH_HANG hangs
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$FX/calls"
q=""; prev=""; for a in "$@"; do [ "$prev" = -f ] && case "$a" in q=*) q=${a#q=} ;; esac; prev=$a; done
qual=${q%% *}
[ -n "${GH_HANG:-}" ] && { touch "$FX/hanging"; sleep 30; }
[ -n "${GH_FAIL:-}" ] && [ "$GH_FAIL" = "$qual" ] && { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
f="$FX/${qual/:/-}.json"
[ -f "$f" ] && cat "$f" || echo '{"total_count":0,"incomplete_results":false,"items":[]}'
STUB
chmod +x "$T/bin/gh"
cat > "$T/bin/mail" <<EOS
#!/usr/bin/env bash
[ -e "$T/mail.fail" ] && exit 1
printf '%s\t%s\n' "\$1" "\$2" >> "$T/mail.log"
EOS
chmod +x "$T/bin/mail"

item() { printf '{"repository_url":"https://api.github.com/repos/%s","number":%s,"updated_at":"%s","title":"%s"}' "$1" "$2" "$3" "${4:-interfaces: gap $2}"; }
page() { local n=$#; local IFS=,; printf '{"total_count":%s,"incomplete_results":false,"items":[%s]}\n' "$n" "$*"; }
fixtures() {
  page "$(item jphein/ha 185 "$OLD" 'interfaces: ha has no --json')" "$(item jphein/sconce 127 "$OLD")" "$(item jphein/realmwatch 465 "$OLD")" \
       "$(item jphein/fresh 9 "$NEW")" "$(item jphein/edge 3 "$EDGE")" "$(item jphein/nobody 1 "$OLD")" > "$T/fx/user-jphein.json"
  page "$(item techempower-org/mempalace 617 "$OLD")" > "$T/fx/org-techempower-org.json"
  rm -rf "$T/cfg/owners.tsv"
  printf 'ha\tha\nsconce\tha\nrealmwatch\trealmwatch\nedge\trealmwatch\ntechempower-org/mempalace\tpalace-nemotron\nmempalace\twrong-lane\n' > "$T/cfg/owners.tsv"
  rm -rf "$T/mail.log" "$T/mail.fail" "$T/fx/calls" "$T/fx/hanging" "$T"/checks/*.line "$T/state/dreamteam/interface-issues.list"
}
run() { env -i HOME="$T" PATH="$T/bin:/usr/bin:/bin" FX="$T/fx" GH_FAIL="${GH_FAIL:-}" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" \
          DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead \
          DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar ${EXTRA:-} \
          bash "$S" "$@" > "$T/out" 2> "$T/err"; }
line() { cat "$T/checks/interface-issues.line" 2>/dev/null; }
golden() {  # golden <check> <line>: the line with --json off is, byte for byte, the line main's scripts gave on this fixture
  local f="$ROOT/tests/golden/$1.line"; [ -z "${GOLDEN_WRITE:-}" ] || { mkdir -p "$ROOT/tests/golden"; printf '%s\n' "$2" > "$f"; }
  cmp -s "$f" <(printf '%s\n' "$2") && ok "golden: $1's line without --json is byte-identical to the line before the sidecar change" || bad "golden $1: [$2] is not [$(cat "$f" 2>&1)]"
}
mails() { [ -e "$T/mail.log" ] && wc -l < "$T/mail.log" || echo 0; }
mailto() { awk -F '\t' -v l="$1" '$1 == l { print $2 }' "$T/mail.log" 2>/dev/null; }
L="$T/state/dreamteam/interface-issues.list"
# a fail case: the line is "fail · <why>", nothing is sent. $1 = the case, $2 = a fragment of the reason
failed() { if line | grep -q "^CHECK interface-issues fail · .*$2" && [ "$(mails)" = 0 ]; then ok "$1: fail line, nothing sent"; else bad "$1: [$(line)] mails=$(mails) err=[$(cat "$T/err")]"; fi; }
# a warn line from an earlier run must not survive a run that fails
seed_old() { printf 'CHECK interface-issues warn · an old line · list: x\n' > "$T/checks/interface-issues.line"; }

# 1. stale issues counted per lane; the edge (exactly 7 d) is stale; a fresh one is not
fixtures; run; rc=$?
[ "$rc" = 0 ] && [ "$(line)" = "CHECK interface-issues warn · 6 of 7 open interface issues untouched 7 d or more: ha 2, realmwatch 2, lead 1, palace-nemotron 1 · list: ~/state/dreamteam/interface-issues.list" ] \
  && ok "the line: stale of open, per lane, the busiest first, the list named" || bad "line: rc=$rc [$(line)] err=[$(cat "$T/err")]"
golden interface-issues "$(line)"
[ ! -e "$T/checks/interface-issues.json" ] && ok "no sidecar without --json" || bad "a sidecar without --json"
grep -q 'jphein/edge#3' "$L" && ! grep -q 'jphein/fresh#9' "$L" && ok "exactly 7 days old is stale; two days old is not" || bad "edge/fresh: $(cat "$L")"
# 2. owners: by owner/repo first, then by the repo's name, else the lead
grep -qP '^palace-nemotron\ttechempower-org/mempalace#617' "$L" && ok "a full owner/repo key wins over the repo name's key" || bad "full-name owner"
grep -qP '^lead\tjphein/nobody#1' "$L" && ok "a repo the map does not name goes to the lead" || bad "lead fallback"
# 3. one message per lane, naming its issues WITH their titles
[ "$(mails)" = 4 ] && [ "$(mailto ha | grep -c .)" = 1 ] \
  && mailto ha | grep -qF 'jphein/ha#185 "interfaces: ha has no --json" (untouched 16 d); jphein/sconce#127 "interfaces: gap 127" (untouched 16 d)' \
  && mailto ha | grep -q '^CHECK interface-issues (weekly' && ok "one message per lane: its issues, their titles and age" || bad "mails: $(cat "$T/mail.log" 2>/dev/null)"
! mailto ha | grep -q realmwatch && ok "a lane's message names only its own issues" || bad "foreign issue in ha's message"
grep -q 'q=user:jphein label:interface state:open' "$T/fx/calls" && grep -q 'q=org:techempower-org label:interface state:open' "$T/fx/calls" \
  && ok "both owners are searched for open interface issues" || bad "calls: $(cat "$T/fx/calls")"
# 4. a hostile title: control characters stripped, cut to 80 characters, never a second line
fixtures; page "$(item jphein/ha 185 "$OLD" 'evil\u001b[31m\ttab\nnewline ')" > "$T/fx/user-jphein.json"; page > "$T/fx/org-techempower-org.json"; run
m=$(mailto ha); [ "$(mails)" = 1 ] && ! printf '%s' "$m" | grep -qP '[\x00-\x1f\x7f]' && printf '%s' "$m" | grep -qF 'evil [31m tab newline' \
  && ok "control characters in a title are stripped (escape, tab, newline): one line per lane" || bad "hostile title: [$(cat -A "$T/mail.log")]"
fixtures; long=$(printf 'x%.0s' $(seq 1 200)); page "$(item jphein/ha 185 "$OLD" "$long")" > "$T/fx/user-jphein.json"; page > "$T/fx/org-techempower-org.json"; run
mailto ha | grep -qF "\"$(printf 'x%.0s' $(seq 1 80))\"" && ok "a title is cut to 80 characters" || bad "long title: $(mailto ha | cut -c1-200)"
# 5. nothing stale → ok, nobody told, and an earlier run's list is not mailed
fixtures; run; page "$(item jphein/fresh 9 "$NEW")" > "$T/fx/user-jphein.json"; page > "$T/fx/org-techempower-org.json"; rm -f "$T/mail.log"; run; rc=$?
[ "$rc" = 0 ] && [ "$(line)" = "CHECK interface-issues ok · 0 of 1 open interface issues untouched 7 d or more · weekly, owner Sen" ] && [ "$(mails)" = 0 ] && [ ! -s "$L" ] \
  && ok "nothing stale: ok, nobody told (the last run's list is neither mailed nor kept)" || bad "ok case: [$(line)] mails=$(mails)"
# 6. the search: no answer, incomplete, more than a page, not the shape
fixtures; seed_old; GH_FAIL=org:techempower-org run; failed "a search that does not answer" "did not answer"
fixtures; sed -i 's/"incomplete_results":false/"incomplete_results":true/' "$T/fx/user-jphein.json"; run; failed "incomplete_results" "incomplete"
fixtures; sed -i 's/"total_count":6/"total_count":160/' "$T/fx/user-jphein.json"; run; failed "more results than one page holds" "incomplete"
fixtures; echo '[]' > "$T/fx/user-jphein.json"; run; failed "an answer that is not the search shape" "unexpected"
# 7. every item is validated: a misshapen one is a fail, never skipped into an ok
bad_item() { fixtures; seed_old; printf '{"total_count":1,"incomplete_results":false,"items":[%s]}\n' "$2" > "$T/fx/user-jphein.json"; page > "$T/fx/org-techempower-org.json"; run; failed "$1" "without a well-formed"; }
bad_item "an empty repository URL"      '{"repository_url":"","number":1,"updated_at":"'"$OLD"'","title":"t"}'
bad_item "a URL naming no repo"         '{"repository_url":"https://api.github.com/repos/jphein","number":1,"updated_at":"'"$OLD"'","title":"t"}'
bad_item "a missing number"             '{"repository_url":"https://api.github.com/repos/a/b","updated_at":"'"$OLD"'","title":"t"}'
bad_item "a number as a string"         '{"repository_url":"https://api.github.com/repos/a/b","number":"3","updated_at":"'"$OLD"'","title":"t"}'
bad_item "number zero"                  '{"repository_url":"https://api.github.com/repos/a/b","number":0,"updated_at":"'"$OLD"'","title":"t"}'
bad_item "a null update time"           '{"repository_url":"https://api.github.com/repos/a/b","number":1,"updated_at":null,"title":"t"}'
bad_item "an empty update time"         '{"repository_url":"https://api.github.com/repos/a/b","number":1,"updated_at":"","title":"t"}'
bad_item "a relative update time"       '{"repository_url":"https://api.github.com/repos/a/b","number":1,"updated_at":"yesterday","title":"t"}'
bad_item "a time without a zone"        '{"repository_url":"https://api.github.com/repos/a/b","number":1,"updated_at":"2026-01-01T00:00:00","title":"t"}'
bad_item "a missing title"              '{"repository_url":"https://api.github.com/repos/a/b","number":1,"updated_at":"'"$OLD"'"}'
fixtures; seed_old; page "$(item a/b 1 2026-02-30T00:00:00Z)" > "$T/fx/user-jphein.json"; run; failed "a calendar time that does not exist (Feb 30)" "not a real UTC time"
# 8. the owner map: missing, symlinked, unreadable → fail (never everything to the lead)
fixtures; seed_old; rm "$T/cfg/owners.tsv"; run; failed "a missing owner map" "owner map is missing"
fixtures; seed_old; mv "$T/cfg/owners.tsv" "$T/cfg/real.tsv"; ln -s "$T/cfg/real.tsv" "$T/cfg/owners.tsv"; run; failed "a symlinked owner map" "owner map is a symlink"; rm -f "$T/cfg/owners.tsv" "$T/cfg/real.tsv"
fixtures; seed_old; chmod 000 "$T/cfg/owners.tsv"; run; chmod 600 "$T/cfg/owners.tsv"
if [ "$(id -u)" = 0 ]; then ok "an unreadable owner map (skipped: root reads anything)"; else failed "an unreadable owner map" "owner map could not be read"; fi
fixtures; printf 'jphein/ha\tha' > "$T/cfg/owners.tsv"; run; grep -qP '^ha\tjphein/ha#185' "$L" && ok "a map whose last record has no newline: that record is read" || bad "unterminated map: $(head -2 "$L")"
fixtures; : > "$T/cfg/owners.tsv"; run; line | grep -q 'warn · 6 of 7 .*: lead 6' && ok "an EMPTY map is a map: every repo to the lead" || bad "empty map: [$(line)]"
# 9. the list: a failure to publish it is a fail, and nothing is sent
fixtures; seed_old; mkdir -p "$L"; run; failed "a list that cannot be published" "could not be published"; rm -rf "$L"
# 10. every other way out publishes a fail line too (no old line stands)
fixtures; seed_old; run --frobnicate; rc=$?; [ "$rc" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "an unknown argument: 22, no call" || bad "bad arg rc=$rc"; failed "an unknown argument" "bad arguments"
fixtures; seed_old; EXTRA="DREAMTEAM_IFACE_STALE_DAYS=x" run; [ "$?" = 22 ] && failed "a stale period that is not a number (22)" "not a whole number"
fixtures; seed_old; EXTRA="DREAMTEAM_IFACE_QUALIFIERS=repo:x/y" run; [ "$?" = 22 ] && failed "a qualifier other than user:/org: (22)" "qualifier"
fixtures; seed_old; EXTRA="DREAMTEAM_NOW=soon" run; [ "$?" = 22 ] && failed "a clock that is not epoch seconds (22)" "epoch"
fixtures; seed_old; EXTRA="DREAMTEAM_LEAD_MAIL=Bad;name" run; [ "$?" = 22 ] && failed "a lead name that is not a plain lane name (22)" "LEAD_MAIL"
fixtures; seed_old
( env -i HOME="$T" PATH="$T/bin:/usr/bin:/bin" FX="$T/fx" GH_HANG=1 DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" \
    DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar bash "$S" > /dev/null 2>&1 & echo $! > "$T/pid"; wait ) &
for _ in $(seq 1 100); do [ -e "$T/fx/hanging" ] && break; sleep 0.05; done
kill -TERM "$(cat "$T/pid")" 2>/dev/null; wait 2>/dev/null
for _ in $(seq 1 60); do line | grep -q 'stopped by a signal' && break; sleep 0.05; done
failed "TERM during the search (the unit's timeout)" "stopped by a signal"
# the unit's ExecStopPost: a failed run publishes fail; a successful one leaves its own line
fixtures; seed_old; run --unit-result timeout signal; failed "--unit-result timeout" "unit failed (result timeout, status signal)"
fixtures; seed_old; run --unit-result exit-code; failed "--unit-result with no status word" "unit failed (result exit-code, status none)"
fixtures; run; before=$(line); run --unit-result success 0; [ "$(line)" = "$before" ] && ok "--unit-result success: the run's own line stands" || bad "unit success changed the line: [$(line)]"
# a line that cannot be PUBLISHED: exit 1, and nobody is mailed
fixtures; rm -rf "$T/checks"; : > "$T/checks"; run; rc=$?; rm -f "$T/checks"; mkdir -p "$T/checks"
[ "$rc" = 1 ] && [ "$(mails)" = 0 ] && ok "the line cannot be published: exit 1, nothing sent" || bad "unpublishable: rc=$rc mails=$(mails)"
# a day setting with a leading zero is decimal: 010 is ten days (an issue 8 days old is fresh), never octal eight
fixtures; page "$(item jphein/ha 185 "$(iso $((NOW - 8 * DAY)))")" > "$T/fx/user-jphein.json"; page > "$T/fx/org-techempower-org.json"
EXTRA="DREAMTEAM_IFACE_STALE_DAYS=010" run; line | grep -q 'ok · 0 of 1 open interface issues untouched 10 d' && ok "STALE_DAYS=010 is ten days, not octal eight" || bad "octal: [$(line)]"
# 11. a message that cannot be sent; the tell switched off; --list
fixtures; touch "$T/mail.fail"; run; rc=$?
[ "$rc" = 0 ] && line | grep -q '^CHECK interface-issues warn' && grep -q 'message to ha not sent' "$T/err" && ok "an unsent message is said on stderr; the line stands" || bad "mail fail: rc=$rc err=[$(cat "$T/err")]"
fixtures; EXTRA="DREAMTEAM_IFACE_TELL=0" run; [ "$(mails)" = 0 ] && line | grep -q warn && ok "DREAMTEAM_IFACE_TELL=0: the line, no messages" || bad "tell off: mails=$(mails)"
JS="$T/checks/interface-issues.json"
fixtures; run; [ ! -e "$JS" ] && ok "no --json: no sidecar" || bad "a sidecar without --json"; plain=$(cat "$T/out")
fixtures; run --json; [ "$(cat "$T/out")" = "$plain" ] && [ "$(line)" = "$plain" ] && jq -e --arg l "$plain" '.schema == 1 and .name == "interface-issues" and .status == "warn" and .line == $l and (.items | length) == 6 and (.items | all(length == 4)) and (.items | all(.[1] | test("^[^/]+/[^#]+#[0-9]+$")))' "$JS" >/dev/null && ok "--json: the same line, and a sidecar with the line and the six stale rows" || bad "--json: $(cat "$T/out") $(cat "$JS" 2>&1)"
fixtures; GH_FAIL=org:techempower-org run --json; jq -e --arg l "$(line)" '.status == "fail" and .items == [] and .line == $l' "$JS" >/dev/null && [ ! -s "$T/out" ] && ok "--json on a failed search: a fail sidecar with no rows; stdout as silent as without it" || bad "--json fail: $(cat "$JS" 2>&1)"
rm -f "$JS"; fixtures; EXTRA="CHECK_LINE_JSON=1" run; [ ! -e "$JS" ] && ok "an inherited CHECK_LINE_JSON writes no sidecar" || bad "inherited switch wrote a sidecar"
fixtures; run --json extra; [ "$?" = 22 ] && ok "--json with an extra argument: 22" || bad "--json extra"
fixtures; run --list; [ "$(grep -c '#' "$T/out")" = 6 ] && head -n 1 "$T/out" | grep -q '^CHECK interface-issues warn · ' && ok "--list: the line, then the six stale issues" || bad "--list: $(cat "$T/out")"
fixtures; EXTRA="DREAMTEAM_IFACE_STALE_DAYS=30" run; line | grep -q 'ok · 0 of 7 open interface issues untouched 30 d' && ok "the stale period is a setting (30 d: none stale)" || bad "days 30: [$(line)]"
# 12. the timer and its service; the CHECKS.md row with a cadence the Watch reads (stale after 1.5 weeks)
U="$ROOT/systemd"
grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/interface-issues-check.sh' "$U/dreamteam-interface-issues.service" \
  && grep -qx 'ExecStopPost=/usr/bin/bash %h/Projects/dreamteam/scripts/interface-issues-check.sh --unit-result ${SERVICE_RESULT} ${EXIT_STATUS}' "$U/dreamteam-interface-issues.service" \
  && grep -qx 'OnCalendar=Mon \*-\*-\* 07:20:00' "$U/dreamteam-interface-issues.timer" && grep -qx 'Persistent=true' "$U/dreamteam-interface-issues.timer" \
  && ok "units: the service runs this script and publishes a unit failure; the timer is weekly, Monday 07:20, persistent" || bad "units"
grep -q '^| interface-issues | familiar | dreamteam-interface-issues.timer → `scripts/interface-issues-check.sh` | weekly Mon 07:20 |' "$ROOT/docs/CHECKS.md" \
  && ok "docs/CHECKS.md has the row, cadence in the Watch's words" || bad "CHECKS.md row"
if command -v systemd-analyze >/dev/null 2>&1; then
  V=$(mktemp -d "$T/units.XXXXXX"); cp "$U/dreamteam-interface-issues.service" "$U/dreamteam-interface-issues.timer" "$V/"
  sed -i "s|^ExecStart=.*|ExecStart=/bin/true|; s|^ExecStopPost=.*|ExecStopPost=/bin/true|; s|^WorkingDirectory=.*|WorkingDirectory=/|" "$V/dreamteam-interface-issues.service"
  systemd-analyze --user verify "$V/dreamteam-interface-issues.timer" "$V/dreamteam-interface-issues.service" >/dev/null 2>&1 \
    && ok "systemd-analyze verify: both units" || bad "verify: $(systemd-analyze --user verify "$V"/* 2>&1 | head -3)"
fi

echo "interface-issues: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
