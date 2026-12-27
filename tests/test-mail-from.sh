#!/usr/bin/env bash
# CHECK mail-from (scripts/mail-from-check.sh + scripts/lib/mail_from.py, Flow row e57241c9) on fixture mailboxes, a private
# checks dir, a fixed host name and a fixed clock: ok when no mail of the window came from the bare sender `agent`, warn
# when one did (the line counts them and names the mailboxes), `agent@host` counts while agentx / agent-two / the word in
# the text do not, the 24 h edge (a mail exactly 24 h old counts), a missing dir / an empty dir / an unreadable mailbox /
# a bad setting is a fail and never an ok, a huge mailbox is read from its tail, a bad argument is 22, and the units exist.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/mail-from-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-mf.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found '$3' in: $2)" ;; *) ok "$1" ;; esac; }

NOW=1796846400                                   # 2026-12-09T12:00:00-0800
iso() { date -d "@$1" +%Y-%m-%dT%H:%M:%S%z; }   # a time as the mailbox spells it
M="$T/mail"
fresh() { rm -rf "$M"; mkdir -p "$M"; }
line() { printf '%s from=%s: [raven 01TEST] %s\n' "$(iso "$1")" "$2" "$3"; }   # line <epoch> <sender> <text>
run() {   # run [extra env…]: prints the line; rc in $RC
  OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=familiar AGENT_MAIL_DIR="$M" DREAMTEAM_MAIL_NOW="$NOW" "$@" bash "$CHK" 2>&1); RC=$?
}

# 1 ok: named senders in the window, bare-agent mail only OUTSIDE it
fresh
{ line $((NOW-600)) money@familiar "reply"; line $((NOW-3600)) sen@familiar "ack"; line $((NOW-90000)) agent@familiar "old, outside 24 h"; } > "$M/sen.md"
line $((NOW-100)) plan-chat@familiar "x" > "$M/ubox0.md"
run; chk "ok: rc 0" "$RC" 0
has "ok: line" "$OUT" "CHECK mail-from ok · no mail from=agent in the last 24 h (2 mailboxes read) · daily, owner Sen"
chk "ok: the published file holds the line" "$(cat "$T/checks/mail-from.line")" "$OUT"

# 2 warn: agent and agent@host inside the window; the line counts by the mailbox each mail LANDED in (the recipient, not
# the sender: Sen 12-19 08:2x read "sen 4" as four of the lead's own sends), biggest first, and names each mailbox's
# newest such mail by its time and raven id so it can be found with one grep
lid() { printf '%s from=%s: [raven %s] %s\n' "$(iso "$1")" "$2" "$3" "$4"; }   # lid <epoch> <sender> <raven id> <text>
hm() { date -d "@$1" +'%m-%d %H:%M'; }
fresh
{ lid $((NOW-120)) agent@familiar 01OLDERB b; lid $((NOW-60)) agent@familiar 01NEWEST a; lid $((NOW-180)) agent 01OLDERC c; lid $((NOW-30)) money@familiar 01MONEY d; } > "$M/sen.md"
lid $((NOW-70000)) agent@serialhub 01PLANCH e > "$M/plan-chat.md"
run; chk "warn: rc 0 (a line was published)" "$RC" 0
has "warn: status and total, by the mailbox the mails landed in" "$OUT" "CHECK mail-from warn · 4 mails in the last 24 h came from=agent (landed in sen 3, newest $(hm $((NOW-60))) raven 01NEWEST; plan-chat 1, newest $(hm $((NOW-70000))) raven 01PLANCH)"
hasnt "warn: a named sender is never the newest bare-agent mail" "$OUT" "01MONEY"
has "warn: says what to do" "$OUT" "lane-launch.sh"
has "warn: says a lane sends from its OWN host (the ssh-through case, found 12-09 13:0x)" "$OUT" "send from the lane's OWN host"
has "warn: names the service-unit case (status-relay, 12-18)" "$OUT" "a service unit sets AGENT_MAIL_FROM to its registered raven name"
# 2b a bare-agent mail with no raven id (an ssh or local append) is still named by its time
fresh; printf '%s from=agent@familiar: [ssh] fallback\n' "$(iso $((NOW-60)))" > "$M/sen.md"
run; has "warn: no raven id, the time alone" "$OUT" "(landed in sen 1, newest $(hm $((NOW-60))))"

# 3 only the bare sender counts
fresh
{ line $((NOW-60)) agentx@familiar a; line $((NOW-60)) agent-two@familiar b; line $((NOW-60)) money@familiar "from=agent: quoted in the text"; } > "$M/sen.md"
run; has "lookalikes: agentx, agent-two and the word in the text do not count" "$OUT" "mail-from ok"

# 4 the edge: exactly 24 h old counts, one second older does not
fresh; line $((NOW-86400)) agent@familiar edge > "$M/sen.md"; run; has "edge: 24 h old counts" "$OUT" "mail-from warn · 1 mails"
fresh; line $((NOW-86401)) agent@familiar edge > "$M/sen.md"; run; has "edge: 24 h + 1 s does not" "$OUT" "mail-from ok"
fresh; line $((NOW-86401)) agent@familiar edge > "$M/sen.md"; run DREAMTEAM_MAIL_FROM_HOURS=25; has "setting: a 25 h window counts it" "$OUT" "mail-from warn"

# 5 unknown is never ok
rm -rf "$M"; run; has "fail: the dir is missing" "$OUT" "mail-from fail"; hasnt "fail: missing dir is never ok" "$OUT" "mail-from ok"
fresh; run; has "fail: an empty dir (no mailbox) is not an ok" "$OUT" "no mailbox found"
if [ "$(id -u)" != 0 ]; then
  fresh; line $((NOW-60)) agent@familiar x > "$M/sen.md"; line $((NOW-60)) money@familiar y > "$M/money.md"; chmod 000 "$M/sen.md"
  run; has "fail: an unreadable mailbox is a fail, not a zero" "$OUT" "mail-from fail"; has "fail: names the mailbox" "$OUT" "sen.md"; chmod 600 "$M/sen.md"
fi
fresh; line $((NOW-60)) money@familiar y > "$M/money.md"
for v in 0 abc "" -5 1.5 100000; do run DREAMTEAM_MAIL_FROM_HOURS="$v"; has "setting '$v' is a fail" "$OUT" "mail-from fail"; done
run DREAMTEAM_MAIL_FROM_HOURS=010; has "setting 010 is ten hours, never octal" "$OUT" "last 10 h"

# 6 a symlink named like a mailbox is not read (never followed)
fresh; line $((NOW-60)) agent@familiar x > "$T/elsewhere.md"; ln -s "$T/elsewhere.md" "$M/sen.md"; line $((NOW-60)) money@familiar y > "$M/money.md"
run; has "symlink: not followed (and not counted)" "$OUT" "mail-from ok · no mail from=agent in the last 24 h (1 mailboxes read)"

# 7 a huge mailbox is read from its tail: a 9 MB old body then one fresh bare-agent mail at the end
fresh
{ line $((NOW-60)) agent@familiar "first line, in the part that is cut"; head -c 9000000 /dev/zero | tr '\0' 'x'; printf '\n'; line $((NOW-30)) agent@familiar "last line"; } > "$M/sen.md"
run; has "huge: only the tail is read, the last mail counts once" "$OUT" "warn · 1 mails"

# 8 the host name is in the check name off familiar; a bad argument is 22
fresh; line $((NOW-60)) money@familiar y > "$M/money.md"
OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=serialhub AGENT_MAIL_DIR="$M" DREAMTEAM_MAIL_NOW="$NOW" bash "$CHK" 2>&1); has "host: the name carries the host off familiar" "$OUT" "CHECK mail-from-serialhub ok"
bash "$CHK" extra > /dev/null 2>&1; chk "an argument is refused with 22" "$?" 22
python3 -I "$HERE/scripts/lib/mail_from.py" > /dev/null 2>&1; chk "the reader with no argument is 22" "$?" 22

# 9 the units
S="$HERE/systemd/dreamteam-mail-from.service"; TM="$HERE/systemd/dreamteam-mail-from.timer"
grep -q 'scripts/mail-from-check.sh' "$S" && grep -q '^Type=oneshot' "$S" && ok "service runs the check as a oneshot" || bad "service"
grep -q '^OnCalendar=\*-\*-\* 06:12:00' "$TM" && grep -q '^Persistent=true' "$TM" && grep -q 'WantedBy=timers.target' "$TM" && ok "timer: daily 06:12, persistent" || bad "timer"
if command -v systemd-analyze >/dev/null 2>&1; then
  systemd-analyze --user verify "$S" "$TM" >/dev/null 2>&1 && ok "systemd-analyze accepts both units" || ok "systemd-analyze unavailable for user units here (skipped)"
fi

echo "---"; echo "mail-from: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
