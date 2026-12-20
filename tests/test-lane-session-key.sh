#!/usr/bin/env bash
# launch() (scripts/lib/lane-launch-lib.sh) copies the env file's PLACEHOLDER ANTHROPIC_API_KEY into the new lane's
# tmux SESSION env, so a pane teammate split later in that session starts with it (on a no-login host it otherwise
# starts "Not logged in": the env file is sourced only inside the lane's own pane). A value shaped like a real API
# credential (sk-ant-) is never copied: one stderr note naming the variable, never the value. A set-environment that
# fails never fails the launch; a new-session that fails calls nothing; the launcher's own inherited variable is never
# used; whatever the env file prints never reaches the value or launch's stdout. tmux is a stub on PATH that logs argv.
# Every value here is an obviously fake string.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB=${LANE_LAUNCH_LIB:-$ROOT/scripts/lib/lane-launch-lib.sh}
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-lsk.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }

PH="placeholder-for-a-no-login-host"     # a placeholder: not a credential
REALISH="sk-ant-FAKE-test-only-not-a-key"  # shaped like a real credential (fake)
mkdir -p "$T/bin" "$T/lanes" "$T/projects" "$T/work"
cat > "$T/bin/tmux" <<EOS
#!/usr/bin/env bash
# stub tmux: one log line per call, argv joined by |; new-session prints a pane id unless new.fail exists;
# set-environment fails when setenv.fail exists
(IFS='|'; echo "\$*") >> "$T/log"
case "\$1" in
  new-session) [ -e "$T/new.fail" ] && exit 1; echo "%41" ;;
  set-environment) [ -e "$T/setenv.fail" ] && exit 1 ;;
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
# go [extra env…]: launch lane "alpha" in $T/work; rc in RC, stdout in OUT, stderr in $T/err, tmux calls in $T/log
go() {
  : > "$T/log"
  OUT=$(env -u ANTHROPIC_API_KEY PATH="$T/bin:$PATH" LANE_RELAUNCH_SCOPE=off "$@" bash -c '
    ROOT=$1 ENVF=$2 PROJECTS=$3 DIR=$4 PANE_PLAIN=/nonexistent READY_S=0 PAUSE_S=0 STEP_S=0
    unset DREAMTEAM_TMUX_SOCKET
    . "$5"
    launch alpha "$6" "" ""' _ "$ROOT" "$T/env.sh" "$T/projects" "$T/lanes" "$LIB" "$T/work" 2>"$T/err")
  RC=$?
}
setenv_lines() { grep -c '^set-environment' "$T/log"; }

# 1 a placeholder: set-environment on the exact session (-t =alpha), the variable named, the value passed as is
envfile "export ANTHROPIC_API_KEY=$PH"
go
[ "$RC" = 0 ] && ok "placeholder: launch rc 0" || bad "placeholder: rc=$RC err=$(cat "$T/err")"
[ "$OUT" = "%41" ] && ok "placeholder: stdout is the pane id and nothing else" || bad "placeholder: stdout [$OUT]"
[ "$(setenv_lines)" = 1 ] && grep -qx "set-environment|-t|=alpha|ANTHROPIC_API_KEY|$PH" "$T/log" \
  && ok "placeholder: set-environment -t =alpha ANTHROPIC_API_KEY <the value>" || bad "placeholder: calls [$(cat "$T/log")]"
[ "$(sed -n 1p "$T/log" | cut -d'|' -f1)" = new-session ] && [ "$(sed -n 2p "$T/log" | cut -d'|' -f1)" = set-environment ] \
  && ok "placeholder: set-environment comes AFTER new-session" || bad "order: [$(cat "$T/log")]"
[ ! -s "$T/err" ] && ok "placeholder: nothing on stderr" || bad "placeholder: stderr [$(cat "$T/err")]"

# 2 a value shaped like a real API credential: never copied, one note naming the variable and not the value
envfile "export ANTHROPIC_API_KEY=$REALISH"
go
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && ok "credential-shaped: launch rc 0, the pane id" || bad "credential-shaped: rc=$RC out=[$OUT]"
[ "$(setenv_lines)" = 0 ] && ok "credential-shaped: no set-environment call" || bad "credential-shaped: calls [$(cat "$T/log")]"
[ "$(wc -l < "$T/err")" = 1 ] && grep -q 'ANTHROPIC_API_KEY' "$T/err" && ok "credential-shaped: one stderr note naming the variable" || bad "credential-shaped: stderr [$(cat "$T/err")]"
! grep -q 'sk-ant-FAKE' "$T/err" "$T/log" && ok "credential-shaped: the value is in neither the note nor any tmux call" || bad "credential-shaped: the value leaked"

# 3 the variable unset in the env file: no call, no note; the launcher's OWN inherited variable is never used
envfile "export SOME_OTHER=1"
go
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && [ ! -s "$T/err" ] && ok "unset: no call, no note" || bad "unset: rc=$RC calls [$(cat "$T/log")] err [$(cat "$T/err")]"
go ANTHROPIC_API_KEY="inherited-placeholder"
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && ok "unset in the env file, set in the launcher's env: still no call" || bad "inherited: calls [$(cat "$T/log")]"
envfile "export ANTHROPIC_API_KEY="
go
[ "$RC" = 0 ] && [ "$(setenv_lines)" = 0 ] && [ ! -s "$T/err" ] && ok "empty in the env file: no call, no note" || bad "empty: calls [$(cat "$T/log")] err [$(cat "$T/err")]"

# 4 set-environment fails: the launch keeps its own rc (0) and its stdout, one note
envfile "export ANTHROPIC_API_KEY=$PH"
touch "$T/setenv.fail"; go; rm -f "$T/setenv.fail"
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && ok "set-environment fails: launch rc still 0, the pane id" || bad "setenv fail: rc=$RC out=[$OUT]"
[ "$(wc -l < "$T/err")" = 1 ] && grep -q 'ANTHROPIC_API_KEY' "$T/err" && ! grep -qF "$PH" "$T/err" \
  && ok "set-environment fails: one note naming the variable, not the value" || bad "setenv fail: stderr [$(cat "$T/err")]"

# 5 new-session fails: no set-environment call, launch's rc is tmux's
touch "$T/new.fail"; go; rm -f "$T/new.fail"
[ "$RC" = 1 ] && [ "$(setenv_lines)" = 0 ] && ok "new-session fails: rc 1, no set-environment call" || bad "new fail: rc=$RC calls [$(cat "$T/log")]"

# 6 whatever the env file prints reaches neither the value nor launch's stdout
envfile "echo chatter-from-the-env-file; echo more >&2; export ANTHROPIC_API_KEY=$PH"
go
[ "$OUT" = "%41" ] && grep -qx "set-environment|-t|=alpha|ANTHROPIC_API_KEY|$PH" "$T/log" && ! grep -q chatter "$T/err" \
  && ok "an env file that prints: the value is exact, stdout is the pane id" || bad "chatty env: out=[$OUT] calls [$(cat "$T/log")] err [$(cat "$T/err")]"

echo "test-lane-session-key: $pass passed, $fail failed"
[ "$fail" = 0 ]
