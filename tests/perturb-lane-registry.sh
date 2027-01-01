#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/lane-registry.sh and scripts/lane-relaunch.sh, applied
# to a COPY of the tree in a scratch root; each must turn tests/test-lane-registry.sh (or, since Flow f6601a3e,
# tests/test-lane-relaunch-parked-unregistered.sh) red. A mutation whose text is
# not found prints NOT APPLIED and fails the harness. PERTURB_APPLY_ONLY=1 checks only that, in seconds and without a
# suite: tests/test-perturb-lane-registry-applies.sh runs it, so a mutation whose text has moved is seen at the change.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lanes.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0; to=0; ap=0
copy() { rm -rf "$T/root"; mkdir -p "$T/root" && cp -r "$R/scripts" "$R/tests" "$R/systemd" "$R/docs" "$R/hooks" "$R/skills" "$R/config.json" "$T/root/" || exit 2; }
# the suites a mutation must turn red: a record with no session id (friction 2026-12-30 16:46), the registry suite, and
# the --only reasons (Flow f6601a3e). PR 758 r2 row: each
# suite's timeout is three times the control's own time for it, never under its floor (300 s and 120 s, or
# PERTURB_SUITE_MIN_S for both), since at load ~60 the registry suite alone took 407 s. A suite that times out is no
# verdict: st=2 (TIMED OUT), counted apart, and the harness fails. st: 0 green, 1 red, 2 timed out.
T1=${PERTURB_CONTROL_MAX_S:-3600}; T2=$T1; T3=$T1
one() { timeout -k 5 "$1" bash "$T/root/tests/$2" >/dev/null 2>&1; }
suites() {
  local rc
  one "$T3" test-lane-relaunch-no-sid.sh; rc=$?      # the shortest first: a red one ends the mutant
  case $rc in 0) ;; 124|137) st=2; return ;; *) st=1; return ;; esac
  one "$T1" test-lane-registry.sh; rc=$?
  case $rc in 0) ;; 124|137) st=2; return ;; *) st=1; return ;; esac
  one "$T2" test-lane-relaunch-parked-unregistered.sh; rc=$?
  case $rc in 0) st=0 ;; 124|137) st=2 ;; *) st=1 ;; esac
}
m() {   # m <label> <file under the root> <old> <new>      (ONLY=<regex> runs just the labels that match)
  [ -z "${ONLY:-}" ] || [[ "$1" =~ $ONLY ]] || return 0
  if [ -n "${PERTURB_APPLY_ONLY:-}" ]; then       # only: is the text to change there, exactly once? No copy, no suite
    OLD="$3" python3 -I -c 'import os, sys; sys.exit(open(sys.argv[1], encoding="utf-8").read().count(os.environ["OLD"]) != 1)' "$R/$2" \
      && ap=$((ap+1)) || { echo "$1: NOT APPLIED"; na=$((na+1)); }
    return
  fi
  copy
  OLD="$3" NEW="$4" python3 -I - "$T/root/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  suites
  case $st in
    0) echo "$1: STILL GREEN"; notred=$((notred+1)) ;;
    2) echo "$1: TIMED OUT (no verdict; the limits are ${T1} s, ${T2} s and ${T3} s)"; to=$((to+1)) ;;
    *) echo "$1: red"; red=$((red+1)) ;;
  esac
}
if [ -z "${PERTURB_APPLY_ONLY:-}" ]; then
copy
s0=$SECONDS; one "$T1" test-lane-registry.sh; c1=$?; d1=$((SECONDS - s0))
s0=$SECONDS; one "$T2" test-lane-relaunch-parked-unregistered.sh; c2=$?; d2=$((SECONDS - s0))
s0=$SECONDS; one "$T3" test-lane-relaunch-no-sid.sh; c3=$?; d3=$((SECONDS - s0))
[ "$c1" -eq 0 ] && [ "$c2" -eq 0 ] && [ "$c3" -eq 0 ] || { echo "control: the suites are RED on the unmutated copy (rc $c1, $c2 and $c3)"; exit 2; }
T1=$((3 * d1)); [ "$T1" -ge "${PERTURB_SUITE_MIN_S:-300}" ] || T1=${PERTURB_SUITE_MIN_S:-300}
T2=$((3 * d2)); [ "$T2" -ge "${PERTURB_SUITE_MIN_S:-120}" ] || T2=${PERTURB_SUITE_MIN_S:-120}
T3=$((3 * d3)); [ "$T3" -ge "${PERTURB_SUITE_MIN_S:-120}" ] || T3=${PERTURB_SUITE_MIN_S:-120}
echo "control: the suites are green on the unmutated copy (${d1} s, ${d2} s and ${d3} s; each mutant gets ${T1} s, ${T2} s and ${T3} s)"
fi
G=scripts/lane-registry.sh; L=scripts/lane-relaunch.sh; LB=scripts/lib/lane-launch-lib.sh; LA=scripts/lane-launch.sh; TC=scripts/lib/transcript_cwd.py; P=scripts/lib/runlog_append.py
# the registry
m "the exe is never read (any pid is a Claude)"  $G '  x=$(readlink -- "$root/$1/exe" 2>/dev/null) || return 1' '  x=/a/claude'
m "an updated binary (exe ' (deleted)') is not a Claude" $G '  x=${x% (deleted)}' '  :'
m "a headless run holds the lane's pane"         $G '-p|--print) return 1 ;;' '-p|--print) return 0 ;;'
m "an npm install (node + cli.js) is not a Claude" $G '    while IFS= read -r -d '"'"''"'"' a; do [[ "$a" =~ /@anthropic-ai/claude-code/cli\.m?js$ ]] && { cli=1; break; }; done < "$root/$1/cmdline"' '    :'
m "options do not end at --"                     $G '--) return 0 ;; -p|--print) return 1 ;;' '-p|--print) return 1 ;;'
m "session_kind knows no Claude by its exe"      $G '    if cc_pid "$p"; then n=$((n + 1)); [ -n "$first" ] || first=$p' '    if [ "$p" = x ]; then n=$((n + 1)); [ -n "$first" ] || first=$p'
m "an empty outer command line is not Claude"     $G '      [ "$args" -gt 0 ] || { echo unknown; return; }   # an empty read is no' '      :   # an empty read is no'
m "session_kind takes the first Claude as the only one" $G '  [ "$n" -eq 1 ] || { echo child; return; }' '  :'
m "the walk starts from a literal \$, not \$\$"   $G 'SELF="${DREAMTEAM_LANE_HOOK_SELF:-$$}"' 'SELF="${DREAMTEAM_LANE_HOOK_SELF:-$}"'
m "an unreadable ancestor named Claude is not Claude" $G '|| [[ "$a" =~ /@anthropic-ai/claude-code/cli\.m?js$ ]] && { echo unknown; return; }' '|| [[ "$a" =~ /@anthropic-ai/claude-code/cli\.m?js$ ]] && :'
m "an empty command line reads as interactive"    $G '  [ "$args" -gt 0 ] || { echo unknown; return; }   # an empty read (it exited' '  :   # an empty read (it exited'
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
m "hook: its own directory is recorded"          $G '      R_pane=$pane; R_cwd=$SD_CWD; R_sid=$sid;' '      R_pane=$pane; R_cwd=$(pwd -P); R_sid=$sid;'
m "hook: the old record's directory is kept"     $G '      R_pane=$pane; R_cwd=$SD_CWD; R_sid=$sid;' '      R_pane=$pane; R_cwd=${R_cwd:-$SD_CWD}; R_sid=$sid;'
m "hook: writes although the directory is unknown" $G '|| { hooklog "$name" "session ${sid%%-*}: $SD_WHY: the record is left as it was"; exit 0; }' '|| { SD_CWD=$(pwd -P); }'
m "hook: says nothing when it writes nothing"    $G '|| { hooklog "$name" "session ${sid%%-*}: $SD_WHY: the record is left as it was"; exit 0; }' '|| { exit 0; }'
m "hook: the first of two transcripts is taken"  $G '    *) SD_WHY="${#f[@]} transcripts carry its id"; return 1 ;;' '    *) SD_CWD=$(python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "${f[0]}") ;;'
m "hook: a symlinked project dir is read through" $G '    1) [ ! -L "${f[0]%/*}" ] || {' '    1) true || {'
m "reader: a symlinked transcript is followed"   $TC 'os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)' 'os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)'
m "reader: the open can block on a FIFO"         $TC 'os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)' 'os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)'
m "reader: the descriptor is inherited"          $TC 'os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)' 'os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)'
m "reader: what was opened is not checked"       $TC '        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():' '        if False:'
m "reader: a file of another user is read"        $TC '        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():' '        if not stat.S_ISREG(st.st_mode):'
m "reader: a FIFO is read"                       $TC '        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():' '        if st.st_uid != os.geteuid():'
m "hook: who fired it is not asked"              $G '      [ "$kind" = interactive ] || { hooklog' '      true || { hooklog'
m "hook: says nothing when another kind fired it" $G '(${kind:-unknown}): the record is left as it was"; exit 0; }' '(${kind:-unknown}): the record is left as it was" 2>/dev/null >/dev/null </dev/null; exit 0; } ; hooklog() { :; }'
# retired (friction row 000a6e8): "hook: a run another session started counts" became the same edit as
# "session_kind takes the first Claude as the only one" above when session_kind began counting Claudes in $n
m "hook: -p and --print are not looked for"      $G '  while IFS= read -r -d '"''"' a; do args=$((args + 1)); case "$a" in --) break ;; -p|--print) echo headless; return ;; esac; done < "$f"' '  while IFS= read -r -d '"''"' a; do args=$((args + 1)); done < "$f"'
m "hook: --print is not looked for"              $G 'case "$a" in --) break ;; -p|--print) echo headless; return ;; esac' 'case "$a" in --) break ;; -p) echo headless; return ;; esac'
m "hook: an argument that contains -p is a -p"   $G 'case "$a" in --) break ;; -p|--print) echo headless; return ;; esac' 'case "$a" in --) break ;; *-p*) echo headless; return ;; esac'
m "hook: the entrypoint variable is not read"    $G '  [ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = cli ] || { echo headless; return; }' '  :'
# retired (friction row 000a6e8): "hook: a version number as comm is interactive" tested a rule that was inverted on
# 12-11 (since 2.1.334 every Claude Code process has a version number as comm); session_kind reads no comm now
m "hook: an unreadable command line is interactive" $G '  [ -r "$f" ] || { echo unknown; return; }' '  [ -r "$f" ] || { echo interactive; return; }'
m "hook: no Claude above the hook is interactive" $G '  [ "$n" -ge 1 ] || { echo unknown; return; }' '  [ "$n" -ge 1 ] || { echo interactive; return; }'
m "hook: a session in another pane always writes" $G '      if [ -n "$R_pane" ] && [ "$R_pane" != "$pane" ] && pane_live "$R_pane"; then' '      if false; then'
m "hook: a lane that moved panes is never taken" $G '      if [ -n "$R_pane" ] && [ "$R_pane" != "$pane" ] && pane_live "$R_pane"; then' '      if [ -n "$R_pane" ] && [ "$R_pane" != "$pane" ]; then'
m "hook: the recorded pane is asked by a prefix name" $G 'display -p -t "=$1" '"'"'#{session_name}' 'display -p -t "$1" '"'"'#{session_name}'
m "hook: a shell keeps the recorded pane"         $G '  under "${BASH_REMATCH[2]}" interactive' '  return 0'
m "hook: a headless run keeps the recorded pane" $G '  under "${BASH_REMATCH[2]}" interactive' '  under "${BASH_REMATCH[2]}"'
m "hook: the pane tmux answers is not the one asked" $G ' && [ "${BASH_REMATCH[1]}" = "$1" ] || return 1' ' || return 1'
m "hook: a resume without a transcript takes the payload" $G '    0) [ "$4" = startup ] || {' '    0) true || {'
m "hook: a new session's payload cwd is taken unchecked" $G '       [ -n "$2" ] && [ "$3" = "$PROJECTS/$key/$1.jsonl" ] || {' '       [ -n "$2" ] || {'
m "hook: a new session is never recorded"        $G '       SD_CWD=$2 ;;' '       SD_WHY="x"; return 1 ;;'
m "hook: the payload cwd beats the transcript"   $G '       SD_CWD=$(timeout --kill-after=1 3 python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "${f[0]}" 2>/dev/null) || {' '       SD_CWD=$2; false || {'
m "hook: runs outside tmux"                      $G '      [ -n "${TMUX_PANE:-}" ] || exit 0' '      :'
m "hook: the session id is not checked"          $G '      [[ "$sid" =~ $RX_SID ]] || exit 0' '      :'
m "hook: the model is not taken"                 $G 'R_pane=$pane; R_cwd=$SD_CWD; R_sid=$sid; [ -z "$model" ] || R_model=$model' 'R_pane=$pane; R_cwd=$SD_CWD; R_sid=$sid'
# alive and the check
m "alive: a session name is enough"              $G '  [ -n "${pids// /}" ] || return 1
  under "$pids"' '  [ -n "${pids// /}" ] || return 1
  return 0'
# alive by the record's session id (round 1 on PR 695)
m "alive: any interactive Claude in a pane is the lane" $G '    [ "$#" -lt 3 ] || { sid_of "$p" && [ "$SID_OF" = "$3" ]; } || continue' '    :'
m "alive: any session id counts"                 $G '{ sid_of "$p" && [ "$SID_OF" = "$3" ]; }' '{ sid_of "$p"; }'
m "alive: procStart is not compared"             $G '  [ "${fld[19]:-}" = "$pst" ] || return 1' '  :'
m "alive: a symlinked sessions file is read"     $G '  SID_OF=""
  [ -f "$f" ] && [ ! -L "$f" ] || return 1' '  SID_OF=""
  [ -f "$f" ] || return 1'
m "alive: a sessions file is read line by line"  $G 'timeout --kill-after=1 3 python3 -I "$ROOT/scripts/lib/session_meta.py" "$1" 2>/dev/null)' 'timeout --kill-after=1 3 python3 -I -c "import json,sys; d=json.loads(sys.stdin.readline()); print(d[\"pid\"],d[\"sessionId\"],d[\"cwd\"],d[\"procStart\"])" 2>/dev/null)'
m "alive: a headless run counts by its sessions file" $G '    under "$pids" interactive "$R_sid" && return 0' '    under "$pids" "" "$R_sid" && return 0'
m "alive: another host's record is answered"     $G ' && [ "$R_host" = "$HOST" ]; then     # another host' '; then     # another host'
m "alive: a refused record answers"              $G '  if [ "$LR_TRUSTED" = 1 ] && read_record "$1" 2>/dev/null && [' '  if [ "$LR_TRUSTED" = 1 ] && { read_record "$1" 2>/dev/null; true; } && ['
m "alive: the trust flag is not looked at"       $G '  if [ "$LR_TRUSTED" = 1 ] && read_record' '  if read_record'
m "alive: an untrusted dir is read"              $G '  alive) ! trust_dir 2>/dev/null || LR_TRUSTED=1 ;;' '  alive) LR_TRUSTED=1 ;;'
m "alive: the trust flag comes from the environment" $G 'LR_TRUSTED=0                     # set to 1' ': "${LR_TRUSTED:=0}"                     # set to 1'
m "alive: any claude on the host counts"         $G 'if (c in root) { print pid[i]; break } c = par[c] }' 'print pid[i]; break }'
m "alive: a name that starts with claude counts" $G '[[ "$x" =~ ^/.*/claude$ ]]' '[[ "$x" =~ ^/.*/claude ]]'
m "check: parked lanes count as down"            $G '      if is_parked "$n"; then parked=$((parked + 1)); continue; fi' ':'
m "check: a lane that is down is still ok"       $G '    if [ -n "$down" ]; then check_line "$NAME" fail' '    if false; then check_line "$NAME" fail'
m "check: refused records are not said"          $G '    elif [ "$bad" -gt 0 ]; then check_line "$NAME" warn' '    elif false; then check_line "$NAME" warn'
# the relaunch
m "relaunch: a parked lane is started"           $L '" = yes ]; then' '" = never ]; then'
m "relaunch: a running lane is started again"    $L '    if bash "$REG" alive "$name"; then say "lane $name: already running"; continue; fi' ':'
m "relaunch: a session without Claude is typed into" $L '    if tm has-session -t "=$ses" 2>/dev/null; then say "lane $name: session exists, no Claude in it: left alone"; rc=1; continue; fi' ':'
m "relaunch: another host's lane is started" $L '  [ "$(val host)" = "$HOST" ] || continue' ':'
m "relaunch: a stale session id is resumed"      $L '    1) say "lane $name: skipped: session ${sid%%-*} has no transcript on this host (a stale record)$now"; rc=1; continue ;;' '    1) ;;'
m "relaunch: a missing directory is used"        $L '  [ -d "$cwd" ] || { say "lane $name: skipped: its directory' '  true || { say "lane $name: skipped: its directory'
m "relaunch: a refused record is acted on"       $L 'rec=$(bash "$REG" get "$name" 2>/dev/null) || { n=$((n + 1)); say "lane $name: record refused, skipped (lane-registry.sh get $name says why)$(now_of "$name")"; rc=1; continue; }' 'rec=$(cat "$DIR/$name.lane" 2>/dev/null)'
m "relaunch: no pause before Enter"              $LB '  sleep "$PAUSE_S"                                      # the pause: without it the line does not submit' '  :'
m "relaunch: the box is not read back"           $LB '  left=$(typed "$1") || return 2
  [ -z "$left" ] && return 0
  sleep "$PAUSE_S"' '  return 0
  sleep "$PAUSE_S"'
m "relaunch: Enter is not tried again"           $LB '  sleep "$PAUSE_S"; tm send-keys -t "$1" Enter 2>/dev/null; sleep "$STEP_S"' '  :'
m "relaunch: typed before the prompt is there"   $LB '    [ "$waited" -lt "$READY_S" ] || return 1' '    [ "$waited" -lt "$READY_S" ] || break'
m "relaunch: no C-u before the text"             $LB '  tm send-keys -t "$1" C-u 2>/dev/null || return 1' ':'
m "relaunch: another permission mode"            $LB '--permission-mode bypassPermissions --model' '--permission-mode default --model'
m "relaunch: the env file is not sourced"        $LB "bash -lc '. \$ENVF; \${mf}claude" "bash -lc '\${mf}claude"
m "relaunch: the model is not passed"            $LB ' --model \"${4:-$LANE_DEFAULT_MODEL}\"' ''
m "relaunch: what it starts keeps the run's lock"  $LB '"$cmd" 2>/dev/null 9>&-' '"$cmd" 2>/dev/null'
m "nosid: a lane with no session id is skipped"  $L '  if [ -n "$sid" ]; then resumable "$cwd" "$sid"; else true; fi' '  if [ -n "$sid" ]; then resumable "$cwd" "$sid"; else false; fi'
m "nosid: an unresumable session id starts fresh" $L '  if [ -n "$sid" ]; then resumable "$cwd" "$sid"; else true; fi' '  resumable "$cwd" "$sid" || sid=""; true'
m "nosid: the line does not say it is fresh"     $L '[ -n "$sid" ] || { did="started fresh (no session id recorded)"; ' '[ -n "$sid" ] || { '
m "nosid: the brief does not say it is fresh"    $L ' BRIEF="$BRIEF0 $FRESH_NOTE"; }' ' :; }'
m "nosid: the note stays for the next lane"      $L ' BRIEF="$BRIEF0 $FRESH_NOTE"; }' ' BRIEF0="$BRIEF0 $FRESH_NOTE"; BRIEF=$BRIEF0; }'
m "nosid: --only drops the note"                 $L '    BRIEF="$BRIEF Re-arm' '    BRIEF="$BRIEF0 Re-arm'
m "nosid: a Claude in the directory is not asked for" $L 'if [ -z "$sid" ] && [ "$DOWN" = 0 ] && p=' 'if false && p='
m "nosid: as if down asks what runs"             $L '[ -z "$sid" ] && [ "$DOWN" = 0 ] && p=' '[ -z "$sid" ] && p='
m "nosid: a resumable lane is held too"          $L 'if [ -z "$sid" ] && [ "$DOWN" = 0 ] && p=' 'if [ "$DOWN" = 0 ] && p='
m "nosid: held, and exit 0"                      $L '(lane-registry.sh record $name --sid ...)"; rc=1; continue' '(lane-registry.sh record $name --sid ...)"; continue'
m "indir: the directory is not compared"         $G '[ "$(readlink -- "$root/$p/cwd" 2>/dev/null)" = "$dir" ] && cc_pid' 'cc_pid'
m "indir: the record's spelling of the directory" $G 'dir=$(cd -- "$R_cwd" 2>/dev/null && pwd -P) || return 1' 'dir=$R_cwd'
m "indir: a headless run counts"                 $G '= "$dir" ] && cc_pid "$p" interactive' '= "$dir" ] && cc_pid "$p"'
m "indir: any process there counts"              $G '= "$dir" ] && cc_pid "$p" interactive' '= "$dir" ]'
m "indir: another record's lane counts"          $G 'case "$sids" in *" $SID_OF "*) continue ;; esac' ':'
m "indir: any readable session is another lane's" $G 'case "$sids" in *" $SID_OF "*) continue ;; esac' 'continue'
m "nosid: a dry run calls it a resume"           $L '[ -n "$sid" ] || w="would start fresh' 'true || w="would start fresh'
m "relaunch: no lock"                            $L 'flock -n 9 || fail "another relaunch run holds the lock" 75' ':'
m "relaunch: --dry-run starts lanes"             $L '  if [ "$DRY" = 1 ]; then w=' '  if false; then w='
m "relaunch: failures still exit 0"              $L 'exit "$rc"' 'exit 0'
m "relaunch: a brief of two lines is typed"      $L 'case "$BRIEF" in *$'"'"'\n'"'"'*|*$'"'"'\r'"'"'*|"") fail "the brief must be one line" 22 ;; esac' ':'
# wiring
m "the hook is wired to every event"             hooks/hooks.json '"matcher": "startup|resume",' '"matcher": "startup|resume|clear",'
# round 1 of the review (PR 337)
TP=scripts/lib/trusted_path.py; U=systemd/dreamteam-lane-relaunch.service
m "trust: readers do not ask about the dir"      $G '  *) trust_dir || exit 1; LR_TRUSTED=1 ;;' '  *) LR_TRUSTED=1 ;;'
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
m "sid: a foreign session is resumed"            $L '    *) say "lane $name: skipped: session ${sid%%-*} was not made in this lane'"'"'s directory $cwd (a stale or foreign record)$now"; rc=1; continue ;;' '    *) ;;'
# not a mutant since PR 341: "sid: a symlinked transcript counts" (the lib's [ -L "$t" ] removed) is EQUIVALENT: the
# reader opens with O_NOFOLLOW and refuses the symlink by itself, with the same "foreign record" result; the reader's
# own mutant "reader: a symlinked transcript is followed" holds the rule now
m "sid: a symlinked project dir counts"          $LB '  if [ ! -f "$t" ] || [ -L "$t" ] || [ -L "$PROJECTS/$proj" ]; then' '  if [ ! -f "$t" ] || [ -L "$t" ]; then'
m "sid: only slashes become dashes"              $LB "LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')" "LC_ALL=C sed 's/\//-/g')"
# round 2 of the review
m "A: the transcript's own cwd is not compared"  $LB '  [ "$got" = "$1" ] || return 2' '  :'
m "A: a transcript without a cwd is resumed"     $LB 'transcript_cwd.py" "$t" 2>/dev/null) || return 2' 'transcript_cwd.py" "$t" 2>/dev/null) || return 0'
m "A: a cwd that is not a path is skipped over"  $TC '        return None                                   # a first cwd that is not a plain path' '        continue                                   # a first cwd that is not a plain path'
m "B: getent is not asked"                       $TP '        out = capped_output(["getent", "group", str(gid)])' '        out = (me.pw_name + ":x:" + str(gid) + ":" + chr(10)).encode()'
m "B: a failing getent is believed"              $TP '                ok = p.wait(timeout=max(0.0, end - time.monotonic())) == 0' '                ok = p.wait(timeout=max(0.0, end - time.monotonic())) is not None'
m "B: any group name is the private group"       $TP 'if len(f) != 4 or f[0] != me.pw_name or f[2] != str(gid):' 'if len(f) != 4 or f[2] != str(gid):'
m "B: another gid in the answer is accepted"     $TP 'if len(f) != 4 or f[0] != me.pw_name or f[2] != str(gid):' 'if len(f) != 4 or f[0] != me.pw_name:'
m "B: other members are accepted"                $TP '        if f[3] not in ("", me.pw_name):' '        if False:'
m "B: two answer lines are accepted"             $TP '        if len(lines) != 2 or lines[1] != "":' '        if len(lines) < 2:'
m "C: lane-launch does not record"               $LA 'bash "$REG" record "$@" >/dev/null || fail' 'true || fail'
m "C: lane-launch records no pane"               $LA ' [ -z "$where" ] || set -- "$@" --pane "$where"' ''
m "C: lane-launch records no session id"         $LA '[ -z "$sid" ] || set -- "$@" --sid "$sid";' ''
m "C: lane-launch records no model"              $LA '--model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not' '--model "" --parked no --session "$ses" >/dev/null || fail "$name could not'
m "C: lane-launch starts over an existing session" $LA 'if tm has-session -t "=$tses" 2>/dev/null; then fail' 'if false; then fail'
m "C: lane-launch resumes any session id"        $LA '  resumable "$cwd" "$sid"
  case "$?" in' '  true
  case "$?" in'
m "C: lane-launch takes no lock"                 $LA 'flock -w "$LOCK_WAIT_S" 9 || fail' 'true || fail'
m "C: lane-launch does not ask about the dir"    $LA 'why=$(bash "$REG" trust 2>&1) || fail "${why#lane-registry: }"' 'mkdir -p -- "$DIR"'
m "C: lane-launch starts beside another host's record" $LA '= "$HOST" ] || fail "$name is recorded for another host' '= "$HOST" ] || true "$name is recorded for another host'
# not a mutant: "lane-launch starts on a refused record" is EQUIVALENT (with the refusal gone the record's host reads
# empty, and the host comparison on the next line refuses the launch all the same); dropped, named on the PR
m "C: the lead can be launched as a lane"        $LA '[ "$name" != "$LEAD" ] && [ "$name" != spire ] || fail "the lead is not a lane: refused" 22' ':'
m "C: lane-launch types a brief nobody gave"     $LA '[ -n "$BRIEF" ] || exit 0' 'BRIEF=${BRIEF:-hello}'
m "C: lane-launch records a session whose pane it does not know" $LA '[[ "$pane" =~ ^%[0-9]+$ ]] || fail' 'true || fail'
# round 3 of the review
m "R3: an oversized transcript line is parsed"   $TC '        if len(raw) > MAX_LINE:' '        if False:'
m "R3: a transcript line is read without a bound" $TC 'raw = f.readline(MAX_LINE + 1)' 'raw = f.readline()'
m "R3: a null cwd is passed over"                $TC 'if not isinstance(d, dict) or "cwd" not in d:' 'if not isinstance(d, dict) or d.get("cwd") is None:'
m "R3: lane-launch registers after the launch"   $LA 'bash "$REG" record "$name" --cwd "$cwd" --sid "" --pane "" --model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not be registered: nothing started"' ':'
m "R3: an old session id survives a fresh launch" $LA '--cwd "$cwd" --sid "" --pane "" --model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not' '--cwd "$cwd" --pane "" --model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not'
m "R3: an old model survives a fresh launch"     $LA '--cwd "$cwd" --sid "" --pane "" --model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not' '--cwd "$cwd" --sid "" --pane "" ${model:+--model "$model"} --parked no --session "$ses" >/dev/null || fail "$name could not'
m "R3: an old pane survives a fresh launch"      $LA '--cwd "$cwd" --sid "" --pane "" --model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not' '--cwd "$cwd" --sid "" --model "$model" --parked no --session "$ses" >/dev/null || fail "$name could not'
m "R3: a failed launch leaves the new record"    $LA '|| { undo; fail "tmux could not start' '|| { fail "tmux could not start'
m "R3: an ACL on the chain is not looked for"    $TP '        if acl(cur):' '        if False:'
m "R3: an ACL that cannot be read is no ACL"     $TP '        return e.errno not in (errno.ENODATA, errno.ENOTSUP, errno.EOPNOTSUPP)' '        return False'
m "R3: the ACL of a symlink's target is asked"   $TP 'getxattr(path, "system.posix_acl_access", follow_symlinks=False)' 'getxattr(path, "system.posix_acl_access")'
# an ACL is read entry by entry: only the owner's entry may carry w
m "ACL: w on any entry is trusted"               $TP '        if tag != ACL_USER_OBJ and perm & ACL_WRITE:' '        if False:'
m "ACL: a mask with w is trusted"                $TP '        if tag != ACL_USER_OBJ and perm & ACL_WRITE:' '        if tag not in (ACL_USER_OBJ, ACL_MASK) and perm & ACL_WRITE:'
m "ACL: the owning group with w is trusted"      $TP '        if tag != ACL_USER_OBJ and perm & ACL_WRITE:' '        if tag not in (ACL_USER_OBJ, ACL_GROUP_OBJ) and perm & ACL_WRITE:'
m "ACL: an unknown tag is read as no grant"      $TP '        if tag not in (ACL_USER_OBJ, ACL_USER, ACL_GROUP_OBJ, ACL_GROUP, ACL_MASK, ACL_OTHER) or perm & ~0o7:' '        if perm & ~0o7:'
m "ACL: bits beyond rwx are ignored"             $TP '        if tag not in (ACL_USER_OBJ, ACL_USER, ACL_GROUP_OBJ, ACL_GROUP, ACL_MASK, ACL_OTHER) or perm & ~0o7:' '        if tag not in (ACL_USER_OBJ, ACL_USER, ACL_GROUP_OBJ, ACL_GROUP, ACL_MASK, ACL_OTHER):'
m "ACL: any version is read"                     $TP ' or struct.unpack_from("<I", raw, 0)[0] != ACL_VERSION:' ':'
m "ACL: the base entries are not counted"        $TP '    if any(tags.count(t) != 1 for t in ACL_BASE) or tags.count(ACL_MASK) > 1:' '    if tags.count(ACL_MASK) > 1:'
m "ACL: a second mask is taken"                  $TP '    if any(tags.count(t) != 1 for t in ACL_BASE) or tags.count(ACL_MASK) > 1:' '    if any(tags.count(t) != 1 for t in ACL_BASE):'
m "ACL: named entries need no mask"              $TP '    return ACL_MASK in tags or not any(t in (ACL_USER, ACL_GROUP) for t in tags)' '    return True'
m "ACL: an ACL that fails to parse is trusted"   $TP '    except Exception:
        return True' '    except Exception:
        return False'
m "ACL: any ACL is refused again"                $TP '        return not acl_nowrite(bytes(raw))' '        return True'
m "ACL: a mask is required for named users only" $TP '    return ACL_MASK in tags or not any(t in (ACL_USER, ACL_GROUP) for t in tags)' '    return ACL_MASK in tags or not any(t in (ACL_USER,) for t in tags)'
m "ACL: a sticky component skips the ACL check"  $TP '        if acl(cur):
            return "%s carries an extended ACL that lets someone besides its owner write (or one that cannot be read)" % cur
        if st.st_mode & stat.S_ISVTX:
            continue' '        if st.st_mode & stat.S_ISVTX:
            continue
        if acl(cur):
            return "%s carries an extended ACL that lets someone besides its owner write (or one that cannot be read)" % cur'
m "R3: the getent answer has no size cap"        $TP '            if len(buf) > limit:' '            if False:'
m "R3: the getent wait is ten times longer"      $TP 'GETENT_BYTES, GETENT_S = 4096, 3.0' 'GETENT_BYTES, GETENT_S = 4096, 30.0'
m "R3: only getent itself is killed"             $TP '                os.killpg(p.pid, signal.SIGKILL)' '                p.kill()'
m "R3: record does not wait for another writer"  $G '  flock -w 10 8' '  true'
m "R3: an empty --sid is refused"                $G '        --sid)    [ -z "$2" ] || [[ "$2" =~ $RX_SID ]]' '        --sid)    [[ "$2" =~ $RX_SID ]]'
m "C: the relaunch has a launch of its own"      $L '. "$ROOT/scripts/lib/lane-launch-lib.sh" || fail' 'launch() { :; }; . "$ROOT/scripts/lib/lane-launch-lib.sh" || fail'
m "C: the skill does not name lane-launch"       skills/dreamteam/SKILL.md 'scripts/lane-launch.sh <name> --cwd <dir>' 'tmux new-session -d -s <name> -c <dir>'
m "pane: the session's active pane is typed into" $L '  brief "$pane"' '  brief "=$name:"'
m "pane: any answer is taken as the pane id"     $L '  [[ "$pane" =~ ^%[0-9]+$ ]] || {' '  true || {'
# Flow 7fbc9806: --only needs a fresh cron dump, and the brief re-arms from it
m "crons: --only needs no dump"                 $L '    if ! dump=$(rearm_dump "$cwd"); then' '    if ! dump=$(rearm_dump "$cwd"; true); then'
m "crons: a stale dump is fresh"               $L '[ "$m" -le "$now" ] && [ $(( now - m )) -le "$REARM_MAX_S" ]' '[ "$m" -le "$now" ]'
m "crons: a future dump is fresh"              $L '[ "$m" -le "$now" ] && [ $(( now - m ))' '[ $(( now - m ))'
m "crons: yesterday's dump is not looked at"   $L '"$(date -d "$today -1 day" +%F)"; do' '; do'
m "crons: yesterday is now minus 86400 s"      $L '"$(date -d "$today -1 day" +%F)"; do' '"$(date -d "@$((now - 86400))" +%F)"; do'
m "crons: the brief is not re-checked"         $L '    case "$BRIEF" in *[[:cntrl:]]*) say' '    case "$BRIEF" in NEVER) say'
m "crons: boot reads the --only setting"       $L '[ -z "$ONLY" ] || [[ "$REARM_MAX_S"' '[[ "$REARM_MAX_S"'
m "crons: an empty dump is enough"             $L '[ -O "$f" ] && [ -s "$f" ] || continue' '[ -O "$f" ] || continue'
m "crons: a symlinked dump is read"            $L '[ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ]' '[ -f "$f" ] && [ -O "$f" ]'
m "crons: the brief does not re-arm"           $L '    BRIEF="$BRIEF Re-arm your session crons from $dump now, then CronList to confirm."' '    :'
m "crons: the boot path needs a dump too"      $L '  if [ -n "$ONLY" ]; then
    if ! dump=$(rearm_dump' '  if true; then
    if ! dump=$(rearm_dump'
m "crons: the max age is not checked"          $L '[ -z "$ONLY" ] || [[ "$REARM_MAX_S" =~ ^[0-9]+$ ]] ||' 'true ||'
m "pane: tmux is not asked for the pane id"      $LB "new-session -d -P -F '#{pane_id}' -s" "new-session -d -s"
m "brief: an unknown screen reads as taken"      $LB '  [ "$r" = 0 ] || return 3                              # no input box to read' '  :                              # no input box to read'
m "unit: the wait is not 120 s"                  $U '[ "$$n" -lt 120 ]' '[ "$$n" -lt 5 ]'
m "unit: a missing script fails the unit"        $U 'nothing relaunched"; exit 0; }' 'nothing relaunched"; exit 1; }'
m "unit: the wait says nothing"                  $U 'echo "lane-relaunch: $$f is not there after 120 s: nothing relaunched"; ' ''
m "unit: the run step does not look first"       $U '[ -f "$$1" ] || exit 0; exec' 'exec'
m "unit: orders itself on the mount again"       $U '[Service]' 'RequiresMountsFor=%h/Projects
[Service]'
m "unit: the wait line is gone"                  $U 'ExecStartPre=/usr/bin/bash' '#ExecStartPre=/usr/bin/bash\'
# --dry-run --as-if-down and the run log (Flow 86d17e27)
m "as-if-down: the flag is taken and ignored"     $L '    --as-if-down) DOWN=1; shift ;;' '    --as-if-down) shift ;;'
m "as-if-down: a live lane still stops the run"   $L '  if [ "$DOWN" = 0 ]; then' '  if true; then'
m "as-if-down: the now note is dropped"           $L 'crons from $dump})$now"; continue; fi' 'crons from $dump})"; continue; fi'
m "as-if-down: allowed without --dry-run"         $L '[ "$DOWN" = 0 ] || [ "$DRY" = 1 ] || fail "--as-if-down goes only with --dry-run" 22' ':'
m "run log: lane lines not logged"                $L 'say() { echo "$1"; logline "$1"; }' 'say() { echo "$1"; }'
m "run log: refusals not logged"                  $L 'logline "refused: $1 (exit ${2:-1})"; ' ''
m "run log: no start line"                        $L 'logline "run start (pid $$${ONLY:+, only $ONLY})"' ':'
m "run log: no end line"                          $L 'logline "run end (exit $rc, $n lane(s) of this host)"' ':'
m "run log: the mode is not named"                $L '${HOST:-?} $MODE $1"' '${HOST:-?} run $1"'
m "run log: written through a symlink"            $P 'os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW |' 'os.O_WRONLY | os.O_APPEND |'
m "run log: never rotated"                        $P '        if st.st_size > CAP:' '        if False:'
m "run log: the directory chain not checked"      $P '    why = trusted().refusal(d or "/", uid)' '    why = None'
m "run log: .prev not checked before rotation"    $P '            if prev is not None and not ours(prev, uid):' '            if False:'
m "run log: no lock around rotate and append"     $P '                fcntl.flock(lfd, fcntl.LOCK_EX | fcntl.LOCK_NB)' '                pass'
m "run log: appended in the relaunch shell"       $L '  timeout -k 1 3 python3 -I "$ROOT/scripts/lib/runlog_append.py" "$RUNLOG" "$(date '"'"'+%F %T%z'"'"') ${HOST:-?} $MODE $1" </dev/null >/dev/null 2>&1 || true; }' '  echo "$(date) ${HOST:-?} $MODE $1" >> "$RUNLOG" 2>/dev/null || true; }'
m "as-if-down: a parked line without the now note" $L 'say "lane $name: parked$now"' 'say "lane $name: parked"'
# Flow f6601a3e: --only says why a lane is not started (tests/test-lane-relaunch-parked-unregistered.sh)
m "only: a parked record gives no reason"        $L 'say "lane $name: not started: lane is parked$now"' 'say "lane $name: parked$now"'
m "only: the parked-lanes file is not asked"     $L 'if bash "$REG" parked "$ONLY" 2>/dev/null; then' 'if false; then'
m "only: no-record reason unsaid"                $L '    say "lane $ONLY: lane has no registry record"' '    :'
m "registry: parked ignores the parked file"     scripts/lane-registry.sh '    is_parked "$1" ;;' '    [ "${R_parked:-no}" = yes ] ;;'
m "as-if-down: the --only no-dump line without it" $L 'none: write none)$now"' 'none: write none)"'
m "as-if-down: a refused record without the note" $L 'says why)$(now_of "$name")"' 'says why)"'
m "run log: a short write is not taken back"      $P 'os.ftruncate(fd, before)' 'pass'
m "run log: a short write counts as written"      $P '            if n == len(data):' '            if True:'
m "run log: the cut may split a character"        $P 'b = b[:MAXLINE].decode("utf-8", "ignore").encode("utf-8")' 'b = b[:MAXLINE]'
m "run log: only ASCII controls are dropped"      $P 'if cat in ("Cc", "Zl", "Zp"):' 'if c < " " or c == "\x7f":'
m "run log: a non-UTF-8 byte is kept as it was"   $P 'out.append("\ufffd" if cat == "Cs" else c)' 'out.append(c)'
m "run log: a file others can write is ours"      $P ' and st.st_mode & 0o022 == 0' ''
m "run log: an extended ACL is not looked for"    $P '    if not ours(os.fstat(fd), uid) or fd_acl(fd):' '    if not ours(os.fstat(fd), uid):'
m "run log: an unreadable ACL reads as none"      $P '        return e.errno not in (errno.ENODATA, errno.ENOTSUP, errno.EOPNOTSUPP)' '        return False'
m "as-if-down: an unknown --only is no lane at all" $L 'if [ "$n" -eq 0 ] && [ -n "$ONLY" ]; then' 'if false; then'
m "the boot unit is not wanted at boot"          systemd/dreamteam-lane-relaunch.service 'WantedBy=default.target' 'WantedBy=timers.target'
# a tab in a cwd would split a `list` line, which srv-wt-stale reads as six tab-separated fields (xreview #602 r6)
m "a tab is a cwd character"                     $G "RX_CWD='^/[A-Za-z0-9_./ +@-]*\$'" "RX_CWD='^/[A-Za-z0-9_./ "$'\t'"+@-]*\$'"
# friction 207c3ea: AGENT_MAIL_FROM only for a name raven does not refuse (ONLY='^mail-from' runs these); #758 r1: only
# raven where --json's own "<name> is not a raven agent" answer drops it, never a bare exit 22
m "mail-from: an unknown name is still exported"  $LB '    mf=""' '    :'
m "mail-from: raven is never asked"               $LB '  if command -v "$r" >/dev/null 2>&1; then wout=$(timeout -k 2 10 "$r" where --json "$1" 2>/dev/null 9>&-) || wrc=$?; fi' '  :'
m "mail-from: raven is asked without --json"      $LB 'where --json "$1" 2>/dev/null' 'where "$1" 2>/dev/null'
m "mail-from: any exit 22 drops the name"         $LB '  if [ "$wrc" = 22 ] && [[ $wout' '  if [ "$wrc" = 22 ] || [[ $wout'
m "mail-from: an envelope naming any agent drops" $LB '"\"error\":\"$1 is not a raven agent\""' '"\"error\":\""*" is not a raven agent\""'
m "mail-from: the drop is not said"               $LB '    echo "lane-launch-lib: lane $1 is no raven agent: AGENT_MAIL_FROM left unset (send with raven --as <a registered agent>)" >&2' '    :'
m "mail-from: a kept exit 22 is not said"         $LB '    echo "lane-launch-lib: raven where $1 failed (exit $wrc:' '    : "lane-launch-lib: raven where $1 failed (exit $wrc:'
m "mail-from: exit 78 (a config failure) unsaid"  $LB ' || [ "$wrc" = 78 ]; then' ' || false; then'
m "mail-from: a kept exit 22 hides raven's cause" $LB '$(timeout -k 2 10 "$r" where "$1" 2>&1 >/dev/null 9>&- | head -1)' '?'
m "mail-from: the name is never exported"         $LB "local cmd=\"bash -lc '. \$ENVF; \${mf}claude" "local cmd=\"bash -lc '. \$ENVF; claude"
# R12 (Flow deeae0d0): a lane whose tmux session is not its name (lane squire in session ember). ONLY='^session' runs these
m "session: the record never writes session="    $G "|| printf 'session=%s\\n' \"\$R_session\"; }" "|| :; }"
m "session: a reader refuses session="           $G '      session) [[ "$v" =~ $RX_NAME ]]' '      sessionX) [[ "$v" =~ $RX_NAME ]]'
m "session: a record may name the lead's session" $G '      session) [[ "$v" =~ $RX_NAME ]] && [ "$v" != "$LEAD" ] && [ "$v" != spire ] ||' '      session) [[ "$v" =~ $RX_NAME ]] ||'
m "session: alive looks only for the name"       $G '    s=${R_session:-$R_name}                                   # the tmux' '    s=$R_name                                   # the tmux'
m "session: two lanes may share a session"       $G '    if other=$(session_owner "${R_session:-$R_name}" "$name"); then' '    if false; then'
m "session: the hook writes the session's name"  $G '      if owner=$(session_owner "$name" ""); then name=$owner; fi' '      :'
m "session: relaunch starts the name's session"  $L 'launch "$name" "$cwd" "$sid" "$model" "$ses"' 'launch "$name" "$cwd" "$sid" "$model" "$name"'
m "session: tmux is given the lane's name"       $LB '-s "$ts" -x 200' '-s "$1" -x 200'
m "session: launch looks for the name's session" $LA 'if tm has-session -t "=$tses" 2>/dev/null' 'if tm has-session -t "=$name" 2>/dev/null'
m "session: launch never records the session"    $LA ' --parked no --session "$ses" >/dev/null' ' --parked no >/dev/null'
m "session: the session verb prints the name"    $G "    printf '%s\\n' \"\${R_session:-\$R_name}\" ;;" "    printf '%s\\n' \"\$R_name\" ;;"
m "hookses: a session named for the lane takes a record of another session" $G '        [ -z "$R_session" ] || [ "$R_session" = "${pane%%:*}" ] || {' '        true || {'
[ -z "${PERTURB_APPLY_ONLY:-}" ] || { echo "perturb-lane-registry: $ap apply, $na not applied"; [ "$na" -eq 0 ] && [ "$ap" -gt 0 ]; exit; }
echo "perturb-lane-registry: $red red, $notred still green, $to timed out, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ] && [ "$to" -eq 0 ]
