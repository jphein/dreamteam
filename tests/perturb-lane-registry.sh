#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/lane-registry.sh and scripts/lane-relaunch.sh, applied
# to a COPY of the tree in a scratch root; each must turn tests/test-lane-registry.sh red. A mutation whose text is
# not found prints NOT APPLIED and fails the harness.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lanes.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
copy() { rm -rf "$T/root"; mkdir -p "$T/root" && cp -r "$R/scripts" "$R/tests" "$R/systemd" "$R/docs" "$R/hooks" "$R/config.json" "$T/root/" || exit 2; }
m() {   # m <label> <file under the root> <old> <new>
  copy
  OLD="$3" NEW="$4" python3 -I - "$T/root/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 300 bash "$T/root/tests/test-lane-registry.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
copy; timeout 300 bash "$T/root/tests/test-lane-registry.sh" >/dev/null 2>&1 || { echo "control: the suite is RED on the unmutated copy"; exit 2; }
echo "control: the suite is green on the unmutated copy"
G=scripts/lane-registry.sh; L=scripts/lane-relaunch.sh
# the registry
m "an unknown key is accepted"                   $G '      *)       echo "lane-registry: $f: unknown key '"'"'$k'"'"': refused" >&2; return 1 ;;' '      *)       : ;;'
m "a doubled key is accepted"                    $G '    case "$seen" in *" $k "*) echo "lane-registry: $f holds $k twice: refused" >&2; return 1 ;; esac' ':'
m "a record may name another lane"               $G '  [ "$R_name" = "$1" ] || { echo' '  true || { echo'
m "a record without its host is accepted"        $G '  [ -n "$R_host" ] && [ -n "$R_cwd" ] && [ -n "$R_parked" ] || {' '  true || {'
m "any cwd is accepted in a record"              $G '      cwd)     [[ "$v" =~ $RX_CWD ]] && [[ "$v" != *..* ]] || {' '      cwd)     true || {'
m "any session id is accepted in a record"       $G '      sid)     [ -z "$v" ] || [[ "$v" =~ $RX_SID ]] || {' '      sid)     true || {'
m "any model is accepted in a record"            $G '      model)   [ -z "$v" ] || [[ "$v" =~ $RX_MODEL ]] || {' '      model)   true || {'
m "a symlinked record is read"                   $G '  [ ! -L "$f" ] && [ -f "$f" ] && [ -r "$f" ] || {' '  [ -f "$f" ] && [ -r "$f" ] || {'
m "the lead can be recorded"                     $G '    [ "$name" != "$LEAD" ] && [ "$name" != spire ] || fail "the lead is not a lane: refused" 22' ':'
m "record changes another host's lane"       $G '      [ "$R_host" = "$HOST" ] || fail "$name is recorded for host $R_host, not $HOST: refused (forget it here first)"' ':'
m "list shows other hosts' lanes"            $G '      [ "$all" = 1 ] || [ "$R_host" = "$HOST" ] || continue' ':'
m "the parked-lanes file is not read"            $G '  [ "${R_parked:-no}" = yes ] && return 0
  [ -f "$PARKED_FILE" ]' '  [ "${R_parked:-no}" = yes ] && return 0
  false && [ -f "$PARKED_FILE" ]'
m "the record's parked field is not read"    $G '  [ "${R_parked:-no}" = yes ] && return 0' '  :'
# the hook
m "hook: any session gets a record"              $G '        listed "$name" || exit 0' '        :'
m "hook: the lead gets a record"                 $G '      [[ "$name" =~ $RX_NAME ]] && [ "$name" != "$LEAD" ] && [ "$name" != spire ] || exit 0' '      [[ "$name" =~ $RX_NAME ]] || exit 0'
m "hook: another host's record is rewritten" $G '        [ "$R_host" = "$HOST" ] || exit 0                      # another host' '        :                      # another host'
m "hook: a bad record is overwritten"            $G '        read_record "$name" || exit 0                          # a bad record' '        read_record "$name" || { R_name=$name; R_host=$HOST; R_parked=no; R_model=""; }   # a bad record'
m "hook: runs outside tmux"                      $G '      [ -n "${TMUX_PANE:-}" ] || exit 0' '      :'
m "hook: the session id is not checked"          $G '      [[ "$sid" =~ $RX_SID ]] || exit 0' '      :'
m "hook: the model is not taken"                 $G 'R_pane=$pane; R_cwd=$cwd; R_sid=$sid; [ -z "$model" ] || R_model=$model' 'R_pane=$pane; R_cwd=$cwd; R_sid=$sid'
# alive and the check
m "alive: a session name is enough"              $G '          exit found ? 0 : 1 }'"'"'' '          exit 0 }'"'"''
m "alive: any claude on the host counts"         $G 'if (c in root) { found = 1; break } c = par[c] }' 'found = 1; break }'
m "alive: a name that starts with claude counts" $G 'if (comm[c] != "claude") continue' 'if (comm[c] !~ /^claude/) continue'
m "check: parked lanes count as down"            $G '      if is_parked "$n"; then parked=$((parked + 1)); continue; fi' ':'
m "check: a lane that is down is still ok"       $G '    if [ -n "$down" ]; then check_line "$NAME" fail' '    if false; then check_line "$NAME" fail'
m "check: refused records are not said"          $G '    elif [ "$bad" -gt 0 ]; then check_line "$NAME" warn' '    elif false; then check_line "$NAME" warn'
# the relaunch
m "relaunch: a parked lane is started"           $L '= yes ]; then echo "lane $name: parked"; continue; fi' '= never ]; then echo "lane $name: parked"; continue; fi'
m "relaunch: a running lane is started again"    $L '  if bash "$REG" alive "$name"; then echo "lane $name: already running"; continue; fi' ':'
m "relaunch: a session without Claude is typed into" $L '  if tm has-session -t "=$name" 2>/dev/null; then echo "lane $name: session exists, no Claude in it: left alone"; rc=1; continue; fi' ':'
m "relaunch: another host's lane is started" $L '  [ "$(val host)" = "$HOST" ] || continue' ':'
m "relaunch: a stale session id is resumed"      $L '  compgen -G "$PROJECTS/*/$sid.jsonl" >/dev/null 2>&1 || {' '  true || {'
m "relaunch: a missing directory is used"        $L '  [ -d "$cwd" ] || { echo "lane $name: skipped: its directory' '  true || { echo "lane $name: skipped: its directory'
m "relaunch: a refused record is acted on"       $L 'rec=$(bash "$REG" get "$name" 2>/dev/null) || { echo "lane $name: record refused, skipped (lane-registry.sh get $name says why)"; rc=1; continue; }' 'rec=$(cat "$DIR/$name.lane" 2>/dev/null)'
m "relaunch: no pause before Enter"              $L '  sleep "$PAUSE_S"                                      # the pause: without it the line does not submit' '  :'
m "relaunch: the box is not read back"           $L '  left=$(typed "$1") || return 2
  [ -z "$left" ] && return 0
  sleep "$PAUSE_S"' '  return 0
  sleep "$PAUSE_S"'
m "relaunch: Enter is not tried again"           $L '  sleep "$PAUSE_S"; tm send-keys -t "=$1:" Enter 2>/dev/null; sleep "$STEP_S"' '  :'
m "relaunch: typed before the prompt is there"   $L '    [ "$waited" -lt "$READY_S" ] || return 1' '    [ "$waited" -lt "$READY_S" ] || break'
m "relaunch: no C-u before the text"             $L '  tm send-keys -t "=$1:" C-u 2>/dev/null || return 1' ':'
m "relaunch: another permission mode"            $L '--permission-mode bypassPermissions${4' '--permission-mode default${4'
m "relaunch: the env file is not sourced"        $L "bash -lc '. \$ENVF; claude --resume" "bash -lc 'claude --resume"
m "relaunch: the model is not passed"            $L '${4:+ --model \"$4\"}' ''
m "relaunch: what it starts keeps the run's lock"  $L '"$cmd" 2>/dev/null 9>&-' '"$cmd" 2>/dev/null'
m "relaunch: no lock"                            $L 'flock -n 9 || fail "another relaunch run holds the lock" 75' ':'
m "relaunch: --dry-run starts lanes"             $L '  if [ "$DRY" = 1 ]; then echo "lane $name: would relaunch (resume ${sid%%-*} in $cwd${model:+, model $model})"; continue; fi' ':'
m "relaunch: failures still exit 0"              $L 'exit "$rc"' 'exit 0'
m "relaunch: a brief of two lines is typed"      $L 'case "$BRIEF" in *$'"'"'\n'"'"'*|*$'"'"'\r'"'"'*|"") fail "the brief must be one line" 22 ;; esac' ':'
# wiring
m "the hook is wired to every event"             hooks/hooks.json '"matcher": "startup|resume",' '"matcher": "startup|resume|clear",'
m "the boot unit does not wait for the mount"    systemd/dreamteam-lane-relaunch.service 'RequiresMountsFor=%h/Projects' '# no mount requirement'
m "the boot unit is not wanted at boot"          systemd/dreamteam-lane-relaunch.service 'WantedBy=default.target' 'WantedBy=timers.target'
echo "perturb-lane-registry: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
