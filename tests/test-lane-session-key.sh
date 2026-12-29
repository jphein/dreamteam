#!/usr/bin/env bash
# launch() (scripts/lib/lane-launch-lib.sh) copies the env file's PLACEHOLDER ANTHROPIC_API_KEY into the new lane's
# tmux SESSION env, so a pane teammate split later in that session starts with it (on a no-login host it otherwise
# starts "Not logged in": the env file is sourced only inside the lane's own pane). Only a value on the host's
# placeholder allowlist (sha256 lines, LANE_PLACEHOLDER_LIST) is copied; anything else, a value that spans lines,
# or a read that failed, is not: one stderr note naming the variable, never the value. A set-environment that fails
# or hangs never fails or holds the launch; a new-session that fails calls nothing; the launcher's own inherited
# variable is never used; whatever the env file prints never reaches the value or launch's stdout; the lock
# descriptor (9) reaches neither the reader nor tmux. Every launch runs in a child with set -e and set -u.
# tmux is a stub on PATH that logs argv; one section runs a real tmux server on a private socket when tmux exists.
# Every value here is an obviously fake string.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB=${LANE_LAUNCH_LIB:-$ROOT/scripts/lib/lane-launch-lib.sh}
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-lsk.XXXXXX") || exit 1
RS="lsk$$"
# the socket dir sits under a short root: a unix socket path is capped at 108 bytes, and TMPDIR can be any length
TX=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/lsk.XXXXXX") || { rm -rf "${T:?}"; exit 1; }
rtm() { env -u TMUX -u ANTHROPIC_API_KEY TMUX_TMPDIR="$TX" tmux -L "$RS" -f /dev/null "$@"; }
trap 'rtm kill-server >/dev/null 2>&1; rm -rf "${T:?}" "${TX:?}"' EXIT
# launch() asks raven whether the lane is a raven agent (#758); this suite is about the key, not that lookup, so the
# host's raven never answers here: with it on PATH, "alpha is no raven agent" landed on stderr (758 gate, gpu0).
# A missing LANE_RAVEN keeps the export and says nothing; test-lane-registry covers the lookup itself.
export LANE_RAVEN="$T/no-raven"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }

PH="placeholder-for-a-no-login-host"       # a placeholder: not a credential
REALISH="sk-ant-FAKE-test-only-not-a-key"    # shaped like a real credential (fake)
mkdir -p "$T/bin" "$T/lanes" "$T/projects" "$T/work"
printf '%s' "$PH" | sha256sum | cut -d' ' -f1 > "$T/ph.sha256"; chmod 600 "$T/ph.sha256"
cat > "$T/bin/tmux" <<EOS
#!/usr/bin/env bash
# stub tmux: one log line per call, argv joined by |; new-session prints a pane id unless new.fail exists;
# set-environment fails when setenv.fail exists and hangs when setenv.hang exists; a call that holds fd 9 leaves a mark
(IFS='|'; echo "\$*") >> "$T/log"
[ -e /proc/\$\$/fd/9 ] && : > "$T/fd9.tmux.\$1"
case "\$1" in
  new-session) [ -e "$T/new.fail" ] && exit 1; echo "%41" ;;
  set-environment) [ -e "$T/setenv.hang" ] && sleep 30; [ -e "$T/setenv.fail" ] && exit 1 ;;
esac
exit 0
EOS
chmod +x "$T/bin/tmux"
cat > "$T/bin/systemd-run" <<'EOS'
#!/usr/bin/env bash
exit 99
EOS
chmod +x "$T/bin/systemd-run"

envfile() {   # envfile <content>: the env file the lane's shell sources
  printf '%s\n' "$1" > "$T/env.sh"
}
# go [extra env…]: launch lane "alpha" in $T/work, in a child with set -e and set -u and fd 9 open (a held lock);
# rc in RC, stdout in OUT, stderr in $T/err, tmux calls in $T/log, $T/after when the line after launch ran, wall
# seconds in SECS. The child is bounded (60 s) so a hang fails a case instead of the suite.
go() {
  : > "$T/log"; rm -f "$T/after" "$T"/fd9.*
  local t0=$SECONDS
  OUT=$(env -u ANTHROPIC_API_KEY PATH="$T/bin:$PATH" LANE_RELAUNCH_SCOPE=off LANE_PLACEHOLDER_LIST="$T/ph.sha256" "$@" \
    timeout --kill-after=5 60 bash -c '
    set -eu
    ROOT=$1 ENVF=$2 PROJECTS=$3 DIR=$4 PANE_PLAIN=/nonexistent READY_S=0 PAUSE_S=0 STEP_S=0
    unset DREAMTEAM_TMUX_SOCKET
    . "$5"
    launch alpha "$6" "" "" 9>"$7"
    : > "$8"' _ "$ROOT" "$T/env.sh" "$T/projects" "$T/lanes" "$LIB" "$T/work" "$T/lock" "$T/after" 2>"$T/err")
  RC=$?; SECS=$((SECONDS - t0))
}
setenv_lines() { grep -c '^set-environment' "$T/log"; }
one_note() { [ "$(wc -l < "$T/err")" = 1 ] && grep -q 'ANTHROPIC_API_KEY' "$T/err"; }
not_copied() {   # not_copied <label> [text the note must hold]: no set-environment call, one note naming the variable,
  # no FAKE text in the note or any tmux call, the launch's rc 0 and pane id, and the line after launch ran
  if [ "$RC" = 0 ] && [ "$OUT" = "%41" ] && [ -e "$T/after" ] && [ "$(setenv_lines)" = 0 ] && one_note \
     && ! grep -q 'FAKE' "$T/err" "$T/log" && { [ -z "${2-}" ] || grep -qF -- "$2" "$T/err"; }; then
    ok "$1: not copied, one note, no value shown"
  else bad "$1: rc=$RC out=[$OUT] after=$([ -e "$T/after" ] && echo y || echo n) calls [$(tr '\n' ' ' < "$T/log")] err [$(cat "$T/err")]"; fi
}
copied() {   # copied <label>: exactly one set-environment of the placeholder on =alpha:, nothing on stderr
  if [ "$RC" = 0 ] && [ "$OUT" = "%41" ] && [ -e "$T/after" ] && [ "$(setenv_lines)" = 1 ] \
     && grep -qx "set-environment|-t|=alpha:|ANTHROPIC_API_KEY|$PH" "$T/log" && [ ! -s "$T/err" ]; then
    ok "$1: copied as is"
  else bad "$1: rc=$RC out=[$OUT] calls [$(tr '\n' ' ' < "$T/log")] err [$(cat "$T/err")]"; fi
}

# 1 a listed placeholder: set-environment on the exact session (-t =alpha:, the colon: a dotted name is never read as session.pane), the variable named, the value passed as is
envfile "export ANTHROPIC_API_KEY=$PH"
go
[ "$RC" = 0 ] && ok "placeholder: launch rc 0" || bad "placeholder: rc=$RC err=$(cat "$T/err")"
[ "$OUT" = "%41" ] && ok "placeholder: stdout is the pane id and nothing else" || bad "placeholder: stdout [$OUT]"
[ "$(setenv_lines)" = 1 ] && grep -qx "set-environment|-t|=alpha:|ANTHROPIC_API_KEY|$PH" "$T/log" \
  && ok "placeholder: set-environment -t =alpha: ANTHROPIC_API_KEY <the value>" || bad "placeholder: calls [$(cat "$T/log")]"
[ "$(sed -n 1p "$T/log" | cut -d'|' -f1)" = new-session ] && [ "$(sed -n 2p "$T/log" | cut -d'|' -f1)" = set-environment ] \
  && ok "placeholder: set-environment comes AFTER new-session" || bad "order: [$(cat "$T/log")]"
[ ! -s "$T/err" ] && ok "placeholder: nothing on stderr" || bad "placeholder: stderr [$(cat "$T/err")]"
[ -e "$T/after" ] && ok "placeholder: the caller's next line runs (set -e)" || bad "placeholder: the caller stopped"

# 2 anything not on the allowlist is never copied (xreview r1 on dt#545, finding 1: a prefix test let ' sk-ant-…',
#   '"sk-ant-…"' and a leading newline through)
envfile "export ANTHROPIC_API_KEY=$REALISH";              go; not_copied "credential-shaped"
envfile "export ANTHROPIC_API_KEY=not-on-the-list-FAKE";  go; not_copied "a value not on the list"
envfile "export ANTHROPIC_API_KEY=' $REALISH'";           go; not_copied "a leading space"
envfile "export ANTHROPIC_API_KEY='\"$REALISH\"'";        go; not_copied "literal quotes"
envfile "export ANTHROPIC_API_KEY=\$'\\n$REALISH'";       go; not_copied "a leading newline"
envfile "S=' '; export ANTHROPIC_API_KEY=\"\${S}$REALISH\""; go; not_copied "built from variables, with a space"
envfile "P=placeholder; export ANTHROPIC_API_KEY=\"\$P-for-a-no-login-host\""; go; copied "built from variables, the listed value"
# finding 2: a value that spans lines is refused (command substitution would strip a trailing newline and match)
envfile "export ANTHROPIC_API_KEY=\$'$PH\\n'";            go; not_copied "the listed value plus a trailing newline" "more than one line"
envfile "export ANTHROPIC_API_KEY=\$'$PH\\nFAKE-more'";   go; not_copied "the listed value plus a second line" "more than one line"
# the allowlist file itself: missing, a symlink, or writable by others means nothing is listed
envfile "export ANTHROPIC_API_KEY=$PH"
go LANE_PLACEHOLDER_LIST="$T/none.sha256"; not_copied "no allowlist file"
ln -s "$T/ph.sha256" "$T/link.sha256"; go LANE_PLACEHOLDER_LIST="$T/link.sha256"; not_copied "an allowlist that is a symlink"
cp "$T/ph.sha256" "$T/open.sha256"; chmod 666 "$T/open.sha256"; go LANE_PLACEHOLDER_LIST="$T/open.sha256"; not_copied "an allowlist writable by others"
# (xreview r2 on dt#545, finding 3) a FIFO allowlist: refused at once (never waited on), and refused even when a writer
# holds the listed hash in it (only a regular file counts)
mkfifo -m 600 "$T/fifo.sha256"
go LANE_PLACEHOLDER_LIST="$T/fifo.sha256"; not_copied "an allowlist that is a FIFO with no writer"
[ "$SECS" -le 5 ] && ok "an allowlist that is a FIFO with no writer: no wait (${SECS}s <= 5)" || bad "FIFO allowlist: waited ${SECS}s"
exec {fw}<>"$T/fifo.sha256"; cat "$T/ph.sha256" >&"$fw"
go LANE_PLACEHOLDER_LIST="$T/fifo.sha256"; not_copied "an allowlist that is a FIFO holding the listed hash"
exec {fw}>&-
# (finding 3) a CR is refused like a LF, even for a value whose own hash IS listed
{ printf '%s\r' "$PH" | sha256sum | cut -d' ' -f1; printf '\r%s' "$PH" | sha256sum | cut -d' ' -f1; } > "$T/cr.sha256"; chmod 600 "$T/cr.sha256"
envfile "export ANTHROPIC_API_KEY=\$'$PH\\r'"; go LANE_PLACEHOLDER_LIST="$T/cr.sha256"; not_copied "the value plus a CR (that value's hash listed)" "more than one line"
envfile "export ANTHROPIC_API_KEY=\$'\\r$PH'"; go LANE_PLACEHOLDER_LIST="$T/cr.sha256"; not_copied "a CR plus the value (that value's hash listed)" "more than one line"
# (finding 3) an allowlist that is not this user's. A real foreign-owned file needs a privilege this test does not take
# (an unprivileged user namespace gets no CAP_CHOWN where AppArmor restricts them), so the CURRENT user is moved
# instead: a python3 shim makes the allowlist's judge see geteuid/getuid = EUID_AS; the file stays this user's, 600,
# listing the value. The shim execs its own interpreter (sys.executable) and the marker is written by the JUDGE's
# program after that exec, so euid.fired proves the judge ran under the shim, not only that the shim started. A
# shim that fails exits non-zero, which the judge's caller reads as "not listed": a broken shim refuses everything
# and hides a dropped uid test (perturbation M6 survived that way: the shim was generated with printf %r, which bash
# has no format for, its exec raised and every value was refused). So the same shim at the real uid must copy first
# (the positive control), then at 4242 it must not, with the allowlist's note.
mkdir -p "$T/euid"
{ printf '#!%s -I\n' "$(command -v python3)"
  cat <<'EOS'
import os, sys
a = sys.argv[1:]
if len(a) >= 3 and a[0] == "-I" and a[1] == "-c":
    pre = ('import os\nopen(os.environ["EUID_FIRED"], "w").close()\n'
           'os.geteuid = (lambda u: lambda: u)(int(os.environ["EUID_AS"]))\n'
           'os.getuid = (lambda u: lambda: u)(int(os.environ.get("UID_AS") or os.environ["EUID_AS"]))\n'
           'if os.environ.get("FIFO_FEED"):\n'
           '    def _feed(p, f, *a, _o=os.open, _d=open(os.environ["FIFO_FEED"], "rb").read()):\n'
           '        fd = _o(p, f, *a)\n'
           '        w = _o(p, os.O_WRONLY | os.O_NONBLOCK)\n'
           '        os.write(w, _d)\n'
           '        os.close(w)\n'
           '        open(os.environ["FIFO_FED"], "w").close()\n'
           '        return fd\n'
           '    os.open = _feed\n'
           'if os.environ.get("SHORT_READ"):\n'
           '    os.read = (lambda r, k: lambda fd, n: r(fd, min(n, k)))(os.read, int(os.environ["SHORT_READ"]))\n')
    os.execv(sys.executable, [sys.executable, "-I", "-c", pre + a[2]] + a[3:])
os.execv(sys.executable, [sys.executable] + a)
EOS
} > "$T/euid/python3"
chmod +x "$T/euid/python3"
envfile "export ANTHROPIC_API_KEY=$PH"
rm -f "$T/euid.fired"; go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS="$(id -u)"
[ -e "$T/euid.fired" ] || bad "control: the judge never ran under the euid shim"
copied "control: the same euid shim at this user's own uid"
rm -f "$T/euid.fired"; go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS=4242
[ -e "$T/euid.fired" ] || bad "not this user's: the judge never ran under the euid shim"
not_copied "an allowlist that is not this user's (the judge's euid moved to 4242)" "not a listed placeholder"
# (xreview r3 on dt#545, finding 3) the owner is judged against the EFFECTIVE uid: the shim gives the judge different
# real and effective ids, so a check made on getuid() instead goes red one way or the other
rm -f "$T/euid.fired"; go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS="$(id -u)" UID_AS=4242
[ -e "$T/euid.fired" ] || bad "euid this user's, uid 4242: the judge never ran under the euid shim"
copied "the judge's euid is this user's, its real uid 4242"
rm -f "$T/euid.fired"; go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS=4242 UID_AS="$(id -u)"
[ -e "$T/euid.fired" ] || bad "euid 4242, uid this user's: the judge never ran under the euid shim"
not_copied "the judge's euid 4242, its real uid this user's" "not a listed placeholder"
# (xreview r3 on dt#545, findings 1 and 2) the allowlist is read whole: os.read may return less than asked, so the
# judge reads to EOF or past 1 MiB. The same shim forces short reads (SHORT_READ bytes per call); first the control.
rm -f "$T/euid.fired"; go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS="$(id -u)" SHORT_READ=7
[ -e "$T/euid.fired" ] || bad "short reads: the judge never ran under the shim"
copied "control: short reads of 7 bytes still find the listed hash"
{ printf '%s' "$(cat "$T/ph.sha256")"; printf 'X\n'; } > "$T/trunc.sha256"; chmod 600 "$T/trunc.sha256"
go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS="$(id -u)" SHORT_READ=64 LANE_PLACEHOLDER_LIST="$T/trunc.sha256"
not_copied "a first field of the listed hash plus X, read 64 bytes at a time" "not a listed placeholder"
# (perturbation M7 survived 39f324b) a FIFO whose writer left the listed hash and CLOSED reads as data then EOF, so
# only the regular-file check refuses it. The shim opens the writer right after the judge's own open (so the data
# outlives the writer), writes the hash, closes it, and leaves fifo.fed: proof the feed happened.
mkfifo -m 600 "$T/fifo2.sha256"; rm -f "$T/fifo.fed"
go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS="$(id -u)" FIFO_FEED="$T/ph.sha256" FIFO_FED="$T/fifo.fed" \
   LANE_PLACEHOLDER_LIST="$T/fifo2.sha256"
[ -e "$T/fifo.fed" ] || bad "FIFO feed: the shim never fed the FIFO"
not_copied "an allowlist that is a FIFO whose writer left the listed hash and closed"
PHSZ=$(stat -c %s "$T/ph.sha256")
{ cat "$T/ph.sha256"; head -c $((1048576 - PHSZ)) /dev/zero | tr '\0' '#'; } > "$T/mib.sha256"; chmod 600 "$T/mib.sha256"
{ cat "$T/mib.sha256"; printf '#'; } > "$T/mib1.sha256"; chmod 600 "$T/mib1.sha256"
[ "$(stat -c %s "$T/mib.sha256")" = 1048576 ] && [ "$(stat -c %s "$T/mib1.sha256")" = 1048577 ] \
  || bad "fixture: the 1 MiB allowlists are $(stat -c %s "$T/mib.sha256") and $(stat -c %s "$T/mib1.sha256") bytes"
go LANE_PLACEHOLDER_LIST="$T/mib.sha256"; copied "an allowlist of exactly 1 MiB, the listed hash first"
go LANE_PLACEHOLDER_LIST="$T/mib1.sha256"; not_copied "an allowlist of 1 MiB + 1, the listed hash first" "not a listed placeholder"
go PATH="$T/euid:$T/bin:$PATH" EUID_FIRED="$T/euid.fired" EUID_AS="$(id -u)" SHORT_READ=4096 LANE_PLACEHOLDER_LIST="$T/mib1.sha256"
not_copied "an allowlist of 1 MiB + 1 read 4096 bytes at a time" "not a listed placeholder"
# (finding 1) the allowlist is opened ONCE and judged on that open file: a file swapped in after any check, here one
# writable by others that lists the credential-shaped value, is never read; one swapped for a FIFO never hangs the
# launch. Seam: shims for stat (after its mode read: the last check the r1 code made by path) and python3 (before it
# starts: the one open this code makes) swap the allowlist the first time either is given its path; sw.done says it fired.
RSTAT=$(command -v stat); RPY=$(command -v python3)
mkdir -p "$T/swshim" "$T/swap"
{ printf '#!/usr/bin/env bash\n'
  printf 'hit=0; for a in "$@"; do [ "$a" = "${SW_T:-}" ] && hit=1; done\n'
  printf 'swap() { rm -f "$SW_ARM"; if [ "$SW_KIND" = fifo ]; then rm -f "$SW_T"; mkfifo -m 600 "$SW_T"; else mv -f "$SW_SRC" "$SW_T"; fi; : > "$SW_DONE"; }\n'
  printf 'case "${0##*/}" in\n'
  printf '  stat) if [ "$hit" = 1 ] && [ -e "${SW_ARM:-/nonexistent}" ] && [[ " $* " == *" %%a "* ]]; then o=$(%q "$@"); r=$?; swap; printf "%%s\\n" "$o"; exit $r; fi; exec %q "$@" ;;\n' "$RSTAT" "$RSTAT"
  printf '  python3) if [ "$hit" = 1 ] && [ -e "${SW_ARM:-/nonexistent}" ]; then swap; fi; exec %q "$@" ;;\n' "$RPY"
  printf 'esac\nexit 127\n'
} > "$T/swshim/sw"
chmod +x "$T/swshim/sw"; ln -s sw "$T/swshim/stat"; ln -s sw "$T/swshim/python3"
swapcase() {   # swapcase file|fifo: the allowlist $T/swap/list.sha256 (this user's, 600, the placeholder's hash only),
  # swapped as it is checked or opened, for a mode-666 list that adds the credential-shaped value's hash, or a FIFO
  rm -f "$T/swap/"* "$T/sw.arm" "$T/sw.done"
  cp "$T/ph.sha256" "$T/swap/list.sha256"; chmod 600 "$T/swap/list.sha256"
  { cat "$T/ph.sha256"; printf '%s' "$REALISH" | sha256sum | cut -d' ' -f1; } > "$T/swap/evil.sha256"; chmod 666 "$T/swap/evil.sha256"
  : > "$T/sw.arm"
  go PATH="$T/swshim:$T/bin:$PATH" LANE_PLACEHOLDER_LIST="$T/swap/list.sha256" SW_T="$T/swap/list.sha256" \
     SW_ARM="$T/sw.arm" SW_DONE="$T/sw.done" SW_KIND="$1" SW_SRC="$T/swap/evil.sha256"
}
envfile "export ANTHROPIC_API_KEY=$REALISH"
swapcase file
[ -e "$T/sw.done" ] || bad "swapped allowlist: the swap never fired"
not_copied "an allowlist swapped after its checks for one writable by others that lists the value"
envfile "export ANTHROPIC_API_KEY=$PH"
swapcase fifo
[ -e "$T/sw.done" ] || bad "allowlist swapped for a FIFO: the swap never fired"
not_copied "an allowlist swapped for a FIFO after its checks"
[ "$SECS" -le 5 ] && ok "an allowlist swapped for a FIFO: no hang (${SECS}s <= 5)" || bad "allowlist swapped for a FIFO: ${SECS}s (60 = the test's own bound)"

# 3 the variable unset in the env file: no call, no note; the launcher's OWN inherited variable is never used
envfile "export SOME_OTHER=1"
go
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && [ ! -s "$T/err" ] && ok "unset: no call, no note" || bad "unset: rc=$RC calls [$(cat "$T/log")] err [$(cat "$T/err")]"
go ANTHROPIC_API_KEY="$PH"
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && ok "unset in the env file, set in the launcher's env: still no call" || bad "inherited: calls [$(cat "$T/log")]"
envfile "export ANTHROPIC_API_KEY="
go
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && [ ! -s "$T/err" ] && ok "empty in the env file: no call, no note" || bad "empty: calls [$(cat "$T/log")] err [$(cat "$T/err")]"

# 4 set-environment fails: the launch keeps its own rc (0) and its stdout, one note, and under set -e the caller goes on
#   (finding 3)
envfile "export ANTHROPIC_API_KEY=$PH"
touch "$T/setenv.fail"; go; rm -f "$T/setenv.fail"
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && ok "set-environment fails: launch rc still 0, the pane id" || bad "setenv fail: rc=$RC out=[$OUT]"
one_note && ! grep -qF "$PH" "$T/err" && ok "set-environment fails: one note naming the variable, not the value" || bad "setenv fail: stderr [$(cat "$T/err")]"
[ -e "$T/after" ] && ok "set-environment fails: under set -e the caller's next line still runs" || bad "setenv fail: set -e stopped the caller"
# a hanging tmux: bounded (LANE_TMUX_SECS=1, the stub sleeps 30); the launch returns with its rc, one note.
# Slack: 1 s + 1 s kill-after + 6 s for process start-up on a loaded host
touch "$T/setenv.hang"; go LANE_TMUX_SECS=1; rm -f "$T/setenv.hang"
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && [ -e "$T/after" ] && [ "$SECS" -le 8 ] && one_note \
  && ok "set-environment hangs: launch returns in ${SECS}s (<= 8), rc 0, one note" || bad "setenv hang: rc=$RC ${SECS}s err [$(cat "$T/err")]"

# 5 new-session fails: no set-environment call, launch's rc is tmux's
touch "$T/new.fail"; go; rm -f "$T/new.fail"
[ "$RC" = 1 ] && [ "$(setenv_lines)" = 0 ] && ok "new-session fails: rc 1, no set-environment call" || bad "new fail: rc=$RC calls [$(cat "$T/log")]"

# 6 whatever the env file prints reaches neither the value nor launch's stdout
envfile "echo chatter-from-the-env-file; echo more >&2; export ANTHROPIC_API_KEY=$PH"
go
[ "$OUT" = "%41" ] && grep -qx "set-environment|-t|=alpha:|ANTHROPIC_API_KEY|$PH" "$T/log" && ! grep -q chatter "$T/err" \
  && ok "an env file that prints: the value is exact, stdout is the pane id" || bad "chatty env: out=[$OUT] calls [$(cat "$T/log")] err [$(cat "$T/err")]"

# 7 the read failed (finding 2): a source that returns nonzero, a child that exits nonzero after printing, a read that
#   times out (also with LANE_ENV_READ_SECS=0, which would disable timeout(1)): nothing copied, no note
envfile "export ANTHROPIC_API_KEY=$PH; return 1"
go
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && ok "a source that fails: nothing copied" || bad "failed source: calls [$(tr '\n' ' ' < "$T/log")]"
envfile "export ANTHROPIC_API_KEY=$PH; trap 'exit 7' EXIT"
go
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && ok "a reader that exits 7 after printing: nothing copied" || bad "nonzero child: calls [$(tr '\n' ' ' < "$T/log")]"
envfile "sleep 30; export ANTHROPIC_API_KEY=$PH"
go LANE_ENV_READ_SECS=1
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && [ -e "$T/after" ] && [ "$SECS" -le 8 ] \
  && ok "a reader that hangs: stopped in ${SECS}s (<= 8), nothing copied" || bad "read hang: rc=$RC ${SECS}s calls [$(tr '\n' ' ' < "$T/log")]"
go LANE_ENV_READ_SECS=0
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && [ "$SECS" -le 17 ] \
  && ok "LANE_ENV_READ_SECS=0 does not disable the bound: ${SECS}s (<= 17), nothing copied" || bad "secs 0: rc=$RC ${SECS}s calls [$(tr '\n' ' ' < "$T/log")]"

# 8 the lock descriptor (fd 9, open in the caller) reaches neither the env-file reader nor set-environment
envfile "[ -e /proc/\$\$/fd/9 ] && : > '$T/fd9.reader'; export ANTHROPIC_API_KEY=$PH"
go
[ "$(setenv_lines)" = 1 ] && [ ! -e "$T/fd9.reader" ] && ok "fd 9 is closed in the env-file reader" || bad "fd 9 reached the reader (calls $(setenv_lines))"
[ ! -e "$T/fd9.tmux.set-environment" ] && ok "fd 9 is closed in set-environment" || bad "fd 9 reached set-environment"
[ ! -e "$T/fd9.tmux.new-session" ] && ok "fd 9 is closed in new-session" || bad "fd 9 reached new-session"
# (xreview r2 on dt#545, finding 2) fd 9 is closed for the WHOLE helper: a probe in front of stat, id, sha256sum, awk,
# python3 and timeout marks any of them started with fd 9 open (ran.* says which ran at all); the probe for timeout also
# logs its argv to TARGS, so the seconds each bound was given can be read back
mkdir -p "$T/probe"
for c in stat id sha256sum awk python3 timeout; do
  { printf '#!/usr/bin/env bash\n'
    printf ': > %q\n' "$T/ran.$c"
    printf '[ -e /proc/$$/fd/9 ] && : > %q\n' "$T/fd9.helper.$c"
    [ "$c" = timeout ] && printf '[ -z "${TARGS:-}" ] || (IFS="|"; echo "$*") >> "$TARGS"\n'
    printf 'exec %q "$@"\n' "$(command -v "$c")"
  } > "$T/probe/$c"
  chmod +x "$T/probe/$c"
done
envfile "export ANTHROPIC_API_KEY=$PH"
rm -f "$T"/ran.*; go PATH="$T/probe:$T/bin:$PATH"
copied "every helper command probed"
ran=$(cd "$T" && ls ran.* 2>/dev/null | tr '\n' ' '); leak=$(cd "$T" && ls fd9.helper.* 2>/dev/null | tr '\n' ' ')
[ -n "$ran" ] && [ -z "$leak" ] && ok "fd 9 is closed in every command the helper starts (ran: $ran)" || bad "fd 9 reached: [$leak] (ran: [$ran])"
# (finding 3) the seconds each bound is given: 1-9999 as is, anything else 10 (0 would disable timeout(1))
targ() {   # targ VAR VALUE PROG: the seconds the helper gave timeout(1) in front of PROG
  rm -f "$T/targs"; go PATH="$T/probe:$T/bin:$PATH" TARGS="$T/targs" "$1=$2"
  grep "^--kill-after=1|[^|]*|$3|" "$T/targs" 2>/dev/null | sed -n 1p | cut -d'|' -f2
}
for pr in "LANE_TMUX_SECS tmux" "LANE_ENV_READ_SECS bash"; do
  set -- $pr
  for vw in 0:10 10000:10 -5:10 abc:10 010:10 1:1 9999:9999; do
    got=$(targ "$1" "${vw%%:*}" "$2")
    [ "$got" = "${vw#*:}" ] && ok "$1=${vw%%:*}: timeout(1) in front of $2 gets ${vw#*:}" || bad "$1=${vw%%:*}: $2 got [$got], want ${vw#*:}"
  done
done
set --

# 9 a real tmux server on a private socket (TMUX_TMPDIR under this test's dir): the exact target, and a pane split
#   later in the session inherits the key while a session whose name only starts with the lane's does not
if command -v tmux >/dev/null 2>&1; then
  mkdir -p -m 700 "$TX"
  rk() { env -u TMUX -u ANTHROPIC_API_KEY TMUX_TMPDIR="$TX" DREAMTEAM_TMUX_SOCKET="$RS" LANE_PLACEHOLDER_LIST="$T/ph.sha256" \
           timeout --kill-after=5 30 bash -c 'set -eu; ENVF=$1; . "$2"; lane_session_key alpha' _ "$T/env.sh" "$LIB" 2>"$T/err"; }
  envfile "export ANTHROPIC_API_KEY=$PH"
  rtm new-session -d -s alphabet 'sleep 120'
  rk; r=$?
  [ "$r" = 1 ] && ! rtm show-environment -t =alphabet ANTHROPIC_API_KEY >/dev/null 2>&1 \
    && ok "real tmux: =alpha does not reach the session alphabet (rc 1, nothing set)" || bad "real tmux: prefix match: rc=$r [$(rtm show-environment -t =alphabet 2>&1 | grep -c ANTHROPIC)]"
  rtm new-session -d -s alpha 'sleep 120'
  rk; r=$?
  [ "$r" = 0 ] && [ "$(rtm show-environment -t =alpha ANTHROPIC_API_KEY 2>/dev/null)" = "ANTHROPIC_API_KEY=$PH" ] \
    && ok "real tmux: the session env of =alpha holds the placeholder" || bad "real tmux: set: rc=$r err [$(cat "$T/err")]"
  rtm split-window -t =alpha: "printf '%s' \"\${ANTHROPIC_API_KEY-unset}\" > '$T/pane.out'; sleep 5" 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/pane.out" ] && break; sleep 0.5; done
  [ "$(cat "$T/pane.out" 2>/dev/null)" = "$PH" ] && ok "real tmux: a pane split later in =alpha inherits the placeholder" \
    || bad "real tmux: later pane got [$(head -c 40 "$T/pane.out" 2>/dev/null)]"
  rtm split-window -t =alphabet: "printf '%s' \"\${ANTHROPIC_API_KEY-unset}\" > '$T/pane2.out'; sleep 5" 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/pane2.out" ] && break; sleep 0.5; done
  [ "$(cat "$T/pane2.out" 2>/dev/null)" = unset ] && ok "real tmux: a pane of alphabet does not get it" \
    || bad "real tmux: alphabet pane got [$(head -c 40 "$T/pane2.out" 2>/dev/null)]"
  # (relaunch r2) a dotted lane name: tmux reads '=beta.0' as session beta, pane 0, and set-environment there writes into
  # beta with exit 0; '=beta.0:' names only a session called exactly that, and tmux never names one with a dot
  rkn() { env -u TMUX -u ANTHROPIC_API_KEY TMUX_TMPDIR="$TX" DREAMTEAM_TMUX_SOCKET="$RS" LANE_PLACEHOLDER_LIST="$T/ph.sha256" \
            timeout --kill-after=5 30 bash -c 'set -eu; ENVF=$1; . "$2"; LANE_SESSION_KEY_READBACK=${4:-} lane_session_key "$3" || r=$?; echo "${LANE_SESSION_KEY_RESULT-}"; exit "${r:-0}"' \
            _ "$T/env.sh" "$LIB" "$@" 2>"$T/err"; }
  rtm new-session -d -s beta 'sleep 120'
  out=$(rkn beta.0); r=$?
  [ "$r" = 1 ] && ! rtm show-environment -t =beta: ANTHROPIC_API_KEY >/dev/null 2>&1 \
    && ok "real tmux: the lane name beta.0 never writes into the session beta (rc 1, $out)" \
    || bad "real tmux: dotted: rc=$r result [$out] beta holds it: $(rtm show-environment -t =beta: 2>&1 | grep -c ANTHROPIC)"
  # (relaunch r2) the read-back on a real server: the exact form show-environment prints matches the value just set
  out=$(rkn alpha 1); r=$?
  [ "$r" = 0 ] && [ "$out" = verified ] && ok "real tmux: the read-back of =alpha: verifies the value just set" \
    || bad "real tmux: read-back: rc=$r result [$out] err [$(cat "$T/err")]"
  rtm kill-server >/dev/null 2>&1
else
  echo "SKIP: no tmux on this host: the real-server section did not run"
fi

echo "test-lane-session-key: $pass passed, $fail failed"
[ "$fail" = 0 ]
