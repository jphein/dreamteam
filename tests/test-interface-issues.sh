#!/usr/bin/env bash
# CHECK interface-issues (scripts/interface-issues-check.sh) against a STUB gh that answers the issue search from
# fixture files, a stub mail command, a fixed clock, and its own state and checks dirs. No network.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${IFACE_SCRIPT:-$ROOT/scripts/interface-issues-check.sh}"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/test-iface.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
mkdir -p "$T/bin" "$T/state" "$T/checks" "$T/cfg" "$T/fx"
NOW=1800000000; DAY=86400
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
OLD=$(iso $((NOW - 16 * DAY))); EDGE=$(iso $((NOW - 7 * DAY))); NEW=$(iso $((NOW - 2 * DAY)))

# the stub: the query's qualifier picks the fixture file $FX/<user|org>-<name>.json; GH_FAIL=<qualifier> fails it
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$FX/calls"
q=""; prev=""; for a in "$@"; do [ "$prev" = -f ] && case "$a" in q=*) q=${a#q=} ;; esac; prev=$a; done
qual=${q%% *}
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

item() { printf '{"repository_url":"https://api.github.com/repos/%s","number":%s,"updated_at":"%s","title":"interfaces: x"}' "$1" "$2" "$3"; }
page() { local n=$#; local IFS=,; printf '{"total_count":%s,"incomplete_results":false,"items":[%s]}\n' "$n" "$*"; }
fixtures() {
  page "$(item jphein/ha 185 "$OLD")" "$(item jphein/sconce 127 "$OLD")" "$(item jphein/realmwatch 465 "$OLD")" \
       "$(item jphein/fresh 9 "$NEW")" "$(item jphein/edge 3 "$EDGE")" "$(item jphein/nobody 1 "$OLD")" > "$T/fx/user-jphein.json"
  page "$(item techempower-org/mempalace 617 "$OLD")" > "$T/fx/org-techempower-org.json"
  printf 'ha\tha\nsconce\tha\nrealmwatch\trealmwatch\nedge\trealmwatch\ntechempower-org/mempalace\tpalace-nemotron\nmempalace\twrong-lane\n' > "$T/cfg/owners.tsv"
  rm -f "$T/mail.log" "$T/mail.fail" "$T/fx/calls" "$T"/checks/*.line
}
run() { env -i HOME="$T" PATH="$T/bin:/usr/bin:/bin" FX="$T/fx" GH_FAIL="${GH_FAIL:-}" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" \
          DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead \
          DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar ${EXTRA:-} \
          bash "$S" "$@" > "$T/out" 2> "$T/err"; }
line() { cat "$T/checks/interface-issues.line" 2>/dev/null; }
mails() { [ -e "$T/mail.log" ] && wc -l < "$T/mail.log" || echo 0; }
mailto() { awk -F '\t' -v l="$1" '$1 == l { print $2 }' "$T/mail.log" 2>/dev/null; }

# 1. stale issues counted per lane; the edge (exactly 7 d) is stale; a fresh one is not
fixtures; run; rc=$?
[ "$rc" = 0 ] && [ "$(line)" = "CHECK interface-issues warn · 6 of 7 open interface issues untouched 7 d or more: ha 2, realmwatch 2, lead 1, palace-nemotron 1 · list: ~/state/dreamteam/interface-issues.list" ] \
  && ok "the line: stale of open, per lane, the busiest first, the list named" || bad "line: rc=$rc [$(line)] err=[$(cat "$T/err")]"
grep -q 'jphein/edge#3' "$T/state/dreamteam/interface-issues.list" && ! grep -q 'jphein/fresh#9' "$T/state/dreamteam/interface-issues.list" \
  && ok "exactly ${DAY}x7 s old is stale; two days old is not" || bad "edge/fresh: $(cat "$T/state/dreamteam/interface-issues.list")"
# 2. owners: by owner/repo first, then by the repo's name, else the lead
grep -qP '^palace-nemotron\ttechempower-org/mempalace#617' "$T/state/dreamteam/interface-issues.list" && ok "a full owner/repo key wins over the repo name's key" || bad "full-name owner"
grep -qP '^lead\tjphein/nobody#1' "$T/state/dreamteam/interface-issues.list" && ok "a repo in no map line goes to the lead" || bad "lead fallback"
# 3. one message per lane, naming its issues
[ "$(mails)" = 4 ] && [ "$(mailto ha | grep -c .)" = 1 ] && mailto ha | grep -q 'jphein/ha#185 (untouched 16 d); jphein/sconce#127 (untouched 16 d)' \
  && mailto ha | grep -q '^CHECK interface-issues (weekly' && ok "one message per lane with its issues and their age" || bad "mails: $(cat "$T/mail.log" 2>/dev/null)"
! mailto ha | grep -q realmwatch && ok "a lane's message names only its own issues" || bad "foreign issue in ha's message"
# 4. both qualifiers asked, each with the label and the open state
grep -q 'q=user:jphein label:interface state:open' "$T/fx/calls" && grep -q 'q=org:techempower-org label:interface state:open' "$T/fx/calls" \
  && ok "both owners are searched for open interface issues" || bad "calls: $(cat "$T/fx/calls")"
# 5. nothing stale → ok, nobody told
fixtures; page "$(item jphein/fresh 9 "$NEW")" > "$T/fx/user-jphein.json"; page > "$T/fx/org-techempower-org.json"; run; rc=$?
[ "$rc" = 0 ] && [ "$(line)" = "CHECK interface-issues ok · 0 of 1 open interface issues untouched 7 d or more · weekly, owner Sen" ] && [ "$(mails)" = 0 ] \
  && ok "nothing stale: ok, nobody told" || bad "ok case: [$(line)] mails=$(mails)"
# 6. a search that fails, is incomplete, is not the search shape, or holds more than one page: fail, nobody told
fixtures; GH_FAIL=org:techempower-org run; rc=$?
[ "$rc" = 0 ] && line | grep -q '^CHECK interface-issues fail · the issue search for org:techempower-org did not answer' && [ "$(mails)" = 0 ] \
  && ok "a search that does not answer: fail, nothing sent" || bad "gh fail: [$(line)] mails=$(mails)"
fixtures; sed -i 's/"incomplete_results":false/"incomplete_results":true/' "$T/fx/user-jphein.json"; run
line | grep -q 'fail · the issue search for user:jphein answered an incomplete' && [ "$(mails)" = 0 ] && ok "incomplete_results: fail, nothing sent" || bad "incomplete: [$(line)]"
fixtures; sed -i 's/"total_count":6/"total_count":160/' "$T/fx/user-jphein.json"; run
line | grep -q 'fail · the issue search for user:jphein answered an incomplete' && ok "more results than one page holds: fail (never a partial count)" || bad "paged: [$(line)]"
fixtures; echo '[]' > "$T/fx/user-jphein.json"; run
line | grep -q 'fail · the issue search for user:jphein answered an incomplete or unexpected' && ok "an answer that is not the search shape: fail" || bad "shape: [$(line)]"
fixtures; page "$(item jphein/ha 185 "not a date")" > "$T/fx/user-jphein.json"; run
line | grep -q "fail · an issue's update time could not be read (jphein/ha#185)" && [ "$(mails)" = 0 ] && ok "an unreadable update time: fail, nothing sent" || bad "bad date: [$(line)]"
# 7. a message that cannot be sent: said on stderr, the line still published
fixtures; touch "$T/mail.fail"; run; rc=$?
[ "$rc" = 0 ] && line | grep -q '^CHECK interface-issues warn' && grep -q 'message to ha not sent' "$T/err" && ok "an unsent message is said on stderr; the line stands" || bad "mail fail: rc=$rc err=[$(cat "$T/err")]"
# 8. the tell can be switched off
fixtures; EXTRA="DREAMTEAM_IFACE_TELL=0" run; [ "$(mails)" = 0 ] && line | grep -q warn && ok "DREAMTEAM_IFACE_TELL=0: the line, no messages" || bad "tell off: mails=$(mails)"
# 9. --list prints the stale issues after the line; a symlinked owner map is not read
fixtures; run --list; [ "$(grep -c '#' "$T/out")" = 6 ] && head -n 1 "$T/out" | grep -q '^CHECK interface-issues warn · ' && ok "--list: the line, then the six stale issues" || bad "--list: $(cat "$T/out")"
fixtures; mv "$T/cfg/owners.tsv" "$T/cfg/real.tsv"; ln -s "$T/cfg/real.tsv" "$T/cfg/owners.tsv"; run
line | grep -q 'lead 6' && ok "a symlinked owner map is not read: everything goes to the lead" || bad "symlink map: [$(line)]"
rm -f "$T/cfg/owners.tsv"; mv "$T/cfg/real.tsv" "$T/cfg/owners.tsv"
# 10. arguments and settings
fixtures; run --frobnicate; [ "$?" = 22 ] && [ ! -e "$T/fx/calls" ] && ok "an unknown argument: 22, no call" || bad "bad arg"
EXTRA="DREAMTEAM_IFACE_STALE_DAYS=x" run; [ "$?" = 22 ] && ok "a stale period that is not a number: 22" || bad "bad days"
EXTRA="DREAMTEAM_IFACE_QUALIFIERS=repo:x/y" run; [ "$?" = 22 ] && ok "a qualifier other than user:/org: is refused (22)" || bad "bad qualifier"
EXTRA="DREAMTEAM_IFACE_STALE_DAYS=30" run; line | grep -q 'ok · 0 of 7 open interface issues untouched 30 d' && ok "the stale period is a setting (30 d: none stale)" || bad "days 30: [$(line)]"
# 11. the timer and its service
U="$ROOT/systemd"
grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/interface-issues-check.sh' "$U/dreamteam-interface-issues.service" \
  && grep -qx 'OnCalendar=Mon \*-\*-\* 07:20:00' "$U/dreamteam-interface-issues.timer" && grep -qx 'Persistent=true' "$U/dreamteam-interface-issues.timer" \
  && ok "units: the service runs this script; the timer is weekly, Monday 07:20, persistent" || bad "units"
grep -q '^| interface-issues | familiar | dreamteam-interface-issues.timer' "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md has the row" || bad "CHECKS.md row"
if command -v systemd-analyze >/dev/null 2>&1; then
  V=$(mktemp -d "$T/units.XXXXXX"); cp "$U/dreamteam-interface-issues.service" "$U/dreamteam-interface-issues.timer" "$V/"
  sed -i "s|^ExecStart=.*|ExecStart=/bin/true|; s|^WorkingDirectory=.*|WorkingDirectory=/|" "$V/dreamteam-interface-issues.service"
  systemd-analyze --user verify "$V/dreamteam-interface-issues.timer" "$V/dreamteam-interface-issues.service" >/dev/null 2>&1 \
    && ok "systemd-analyze verify: both units" || bad "verify: $(systemd-analyze --user verify "$V"/* 2>&1 | head -3)"
fi

echo "interface-issues: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
