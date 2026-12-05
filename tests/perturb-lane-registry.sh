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
m "relaunch: a stale session id is resumed"      $L '  if [ ! -f "$PROJECTS/$proj/$sid.jsonl" ] || [ -L "$PROJECTS/$proj/$sid.jsonl" ] || [ -L "$PROJECTS/$proj" ]; then' '  if false; then'
m "relaunch: a missing directory is used"        $L '  [ -d "$cwd" ] || { echo "lane $name: skipped: its directory' '  true || { echo "lane $name: skipped: its directory'
m "relaunch: a refused record is acted on"       $L 'rec=$(bash "$REG" get "$name" 2>/dev/null) || { n=$((n + 1)); echo "lane $name: record refused, skipped (lane-registry.sh get $name says why)"; rc=1; continue; }' 'rec=$(cat "$DIR/$name.lane" 2>/dev/null)'
m "relaunch: no pause before Enter"              $L '  sleep "$PAUSE_S"                                      # the pause: without it the line does not submit' '  :'
m "relaunch: the box is not read back"           $L '  left=$(typed "$1") || return 2
  [ -z "$left" ] && return 0
  sleep "$PAUSE_S"' '  return 0
  sleep "$PAUSE_S"'
m "relaunch: Enter is not tried again"           $L '  sleep "$PAUSE_S"; tm send-keys -t "$1" Enter 2>/dev/null; sleep "$STEP_S"' '  :'
m "relaunch: typed before the prompt is there"   $L '    [ "$waited" -lt "$READY_S" ] || return 1' '    [ "$waited" -lt "$READY_S" ] || break'
m "relaunch: no C-u before the text"             $L '  tm send-keys -t "$1" C-u 2>/dev/null || return 1' ':'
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
# round 1 of the review (PR 337)
TP=scripts/lib/trusted_path.py; U=systemd/dreamteam-lane-relaunch.service
m "trust: readers do not ask about the dir"      $G '  *) trust_dir || exit 1 ;;' '  *) : ;;'
# not a mutant: "record does not ask about the dir at its start" is EQUIVALENT (write_record asks again before it
# writes, and that second question is what the writable-ancestor and symlink tests reach); dropped, named on the PR
m "trust: the relaunch does not ask"             $L 'why=$(bash "$REG" trust 2>&1) || fail "${why#lane-registry: }"' 'mkdir -p -- "$DIR"'
m "trust: symlinks in the path are followed"     $TP 'why = refusal(rest[0], os.geteuid(), existing_only=existing)' 'why = refusal(rest[0], os.geteuid(), existing_only=existing, lstat=os.stat)'
m "trust: another user's directory passes"       $TP '        if st.st_uid not in (uid, 0):' '        if False:'
m "trust: an everyone-writable directory passes" $TP '        if st.st_mode & stat.S_IWOTH:' '        if False:'
m "trust: any group may write"                   $TP '        if st.st_mode & stat.S_IWGRP and not (' '        if False and not ('
m "trust: sticky is not an exception"            $TP '        if st.st_mode & stat.S_ISVTX:' '        if False:'
m "trust: our group on root's dir counts as private" $TP '(st.st_uid == uid and private(st.st_gid, uid))' '(private(st.st_gid, uid))'
m "trust: a missing part passes for readers"     $TP '            if existing_only:
                return None' '            return None'
m "trust: a writable record file is read"        $G '(( (8#${line##* } & 8#022) == 0 ))' 'true'
m "trust: a group-writable record file is read"  $G '(( (8#${line##* } & 8#022) == 0 ))' '(( (8#${line##* } & 8#002) == 0 ))'
m "a planted record of the lead is read"         $G '  [ "$R_name" != "$LEAD" ] && [ "$R_name" != spire ] || { echo "lane-registry: $f names the lead' '  true || { echo "lane-registry: $f names the lead'
m "sid: a transcript anywhere is enough"         $L '  if [ ! -f "$PROJECTS/$proj/$sid.jsonl" ] || [ -L "$PROJECTS/$proj/$sid.jsonl" ] || [ -L "$PROJECTS/$proj" ]; then' '  if ! compgen -G "$PROJECTS/*/$sid.jsonl" >/dev/null 2>&1; then'
m "sid: a symlinked transcript counts"           $L ' || [ -L "$PROJECTS/$proj/$sid.jsonl" ] || [ -L "$PROJECTS/$proj" ]; then' ' || [ -L "$PROJECTS/$proj" ]; then'
m "sid: a symlinked project dir counts"          $L ' || [ -L "$PROJECTS/$proj/$sid.jsonl" ] || [ -L "$PROJECTS/$proj" ]; then' ' || [ -L "$PROJECTS/$proj/$sid.jsonl" ]; then'
m "sid: only slashes become dashes"              $L "LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')       # the project dir name" "LC_ALL=C sed 's/\\//-/g')       # the project dir name"
m "pane: the session's active pane is typed into" $L '  brief "$pane"' '  brief "=$name:"'
m "pane: any answer is taken as the pane id"     $L '  [[ "$pane" =~ ^%[0-9]+$ ]] || {' '  true || {'
m "pane: tmux is not asked for the pane id"      $L "new-session -d -P -F '#{pane_id}' -s" "new-session -d -s"
m "brief: an unknown screen reads as taken"      $L '  ready "$1" || return 3                                # no input box to read' '  :                                # no input box to read'
m "unit: the wait is not 120 s"                  $U '[ "$$n" -lt 120 ]' '[ "$$n" -lt 5 ]'
m "unit: a missing script fails the unit"        $U 'nothing relaunched"; exit 0; }' 'nothing relaunched"; exit 1; }'
m "unit: the wait says nothing"                  $U 'echo "lane-relaunch: $$f is not there after 120 s: nothing relaunched"; ' ''
m "unit: the run step does not look first"       $U '[ -f "$$1" ] || exit 0; exec' 'exec'
m "unit: orders itself on the mount again"       $U '[Service]' 'RequiresMountsFor=%h/Projects
[Service]'
m "unit: the wait line is gone"                  $U 'ExecStartPre=/usr/bin/bash' '#ExecStartPre=/usr/bin/bash\'
m "the boot unit is not wanted at boot"          systemd/dreamteam-lane-relaunch.service 'WantedBy=default.target' 'WantedBy=timers.target'
echo "perturb-lane-registry: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
