#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/poke.sh's typing path and of the reader's faint-hint
# box (issue 339), applied to a COPY of the tree in a scratch root; each must turn tests/test-poke-path.sh,
# tests/test-poke.sh or tests/test-pane-plain.sh red. A mutation
# whose text is not found exactly once prints NOT APPLIED and fails the harness.
set -uo pipefail
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-poke.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
red=0; notred=0; na=0; P=scripts/poke.sh
copy() { rm -rf -- "${T:?}/root"; mkdir -p "$T/root" && cp -r "$R/scripts" "$R/tests" "$T/root/" || exit 2; }
suites() { bash "$T/root/tests/test-poke-path.sh" >/dev/null 2>&1 && bash "$T/root/tests/test-poke.sh" >/dev/null 2>&1 && bash "$T/root/tests/test-pane-plain.sh" >/dev/null 2>&1; }
m() {   # m <label> <old> <new>      (ONLY=<regex> runs just the labels that match)
  [ -z "${ONLY:-}" ] || [[ "$1" =~ $ONLY ]] || return 0
  copy
  OLD="$2" NEW="$3" python3 -I - "$T/root/$P" <<'PY'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
PY
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 300 bash -c "$(declare -f suites); T='$T'; suites"; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
copy; suites || { echo "control: the suites are RED on the unmutated copy"; exit 2; }
echo "control: the three suites are green on the unmutated copy"
m "no pause before Enter"                        'sleep "$PAUSE"   ' ':   '
m "the pause is 0.3 s"                           'PAUSE="${POKE_PAUSE:-2}"' 'PAUSE="${POKE_PAUSE:-0.3}"'
m "Enter goes in the text's command"             'tmux_s send-keys -t "$pane" -l -- "$msg" ||' 'tmux_s send-keys -t "$pane" -l -- "$msg" \; send-keys -t "$pane" Enter ||'
m "the box is not read before typing"            'if [ "$st" = none ]; then' 'if false; then'
m "typed text in the box is not cleared"         'if [ "$st" = typed ]; then' 'if false; then'
m "the cleared text is not printed"              'held typed text, cleared first: $(typed_on_input | head -c 300)' 'held typed text, cleared first'
m "an empty box gets a C-u too"                  'if [ "$st" = typed ]; then' 'if true; then'
m "one look after Enter"                         'for _ in $(seq 1 "$POLLS"); do' 'for _ in 1; do'
m "the read-back is 4 s"                         'POLLS="${POKE_READBACK_POLLS:-16}"' 'POLLS="${POKE_READBACK_POLLS:-8}"'
m "no box after Enter counts as taken"           'empty|ghost|queued) ok=1; break ;;' 'empty|ghost|queued|none) ok=1; break ;;'
m "the queued hint is not taken"                 'empty|ghost|queued) ok=1; break ;;' 'empty|ghost) ok=1; break ;;'
m "a blind second Enter after no box"            '[ "$last" = typed ] || break ' ':  '
m "unknown is reported as not submitted"         'if [ "$ok" != 1 ] && [ "$last" != typed ]; then' 'if false; then'
m "a line never taken is reported as poked"      'check it (pane-peek ${agent})." >&2
  exit 4' 'check it (pane-peek ${agent})." >&2'
m "one Enter only, no retry"                     'for _ in $(seq 1 "$RETRIES"); do' 'for _ in 1; do'
m "typing goes on after tmux failed to type"     'pane-peek ${agent})" >&2; exit 3; }' 'pane-peek ${agent})" >&2; }'
m "the poll goes on after Enter failed"          '(pane-peek ${agent})" >&2; exit 4; }' '(pane-peek ${agent})" >&2; }'
m "no box before typing exits as a failed submit" 'pane-peek ${agent})." >&2
  exit 5
fi
if [ "$st" = typed ]' 'pane-peek ${agent})." >&2
  exit 4
fi
if [ "$st" = typed ]'
m "remote: this host's own lane goes over ssh"   ' && [ "$rh" != "$HOST" ]; then' '; then'
m "remote: any host name is taken"               'if [[ "$rh" =~ ^[a-z0-9][a-z0-9.-]*$ ]] &&' 'if [ -n "$rh" ] &&'
m "remote: the first of several panes is taken"  'if [ "${#rp[@]}" = 1 ] &&' 'if [ "${#rp[@]}" -ge 1 ] &&'
m "remote: the pane id is not checked"           'if [ "${#rp[@]}" = 1 ] && [[ "${rp[0]}" =~ ^%[0-9]+$ ]]; then' 'if [ "${#rp[@]}" = 1 ]; then'
m "remote: the session name is a prefix match"   'shq "=$agent:"' 'shq "$agent:"'
m "remote: the session name loses its colon"     'shq "=$agent:"' 'shq "=$agent"'
m "remote: only the current window is counted"   '"tmux list-panes -s -t $(shq' '"tmux list-panes -t $(shq'
m "remote: the presence name is a prefix match"  '$1 == n && !seen { print $2; seen = 1 }' 'index($1, n) == 1 && !seen { print $2; seen = 1 }'
m "remote: awk leaves the presence pipe early"   '$1 == n && !seen { print $2; seen = 1 }' '$1 == n { print $2; exit }'
m "remote: the last row for a name counts"       '$1 == n && !seen { print $2; seen = 1 }' '$1 == n { h = $2 } END { print h }'
m "remote: the command is not quoted for ssh"    'for a in "$@"; do line+=$(shq "$a")" "; done' 'for a in "$@"; do line+="$a "; done'
m "remote: the words are quoted with bash's %q"  'for a in "$@"; do line+=$(shq "$a")" "; done' 'for a in "$@"; do line+=$(printf "%q" "$a")" "; done'
m "a control character is typed"                 'one plain line only, nothing typed" >&2; exit 22 ;; esac' 'one plain line only, nothing typed" >&2 ;; esac'
m "the text can be read as an option"            'tmux_s send-keys -t "$pane" -l -- "$msg" ||' 'tmux_s send-keys -t "$pane" -l "$msg" ||'
m "remote: the presence is asked although a local pane was found" 'if [ -z "$pane" ] && [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  raven="${POKE_RAVEN:-}"' 'if [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  raven="${POKE_RAVEN:-}"'
m "remote: the success line does not name the host" 'disp="${remote:+${remote}:}${socket' 'disp="${socket'
m "local: a session of the lane's name here is not looked for" '  mapfile -t lp < <(tmux list-panes -s -t "=$agent:" -F '"'"'#{pane_id}'"'"' 2>/dev/null)' '  lp=()'
m "local: only the current window is counted"    '  mapfile -t lp < <(tmux list-panes -s -t "=$agent:"' '  mapfile -t lp < <(tmux list-panes -t "=$agent:"'
m "local: the session name loses its colon"      '  mapfile -t lp < <(tmux list-panes -s -t "=$agent:"' '  mapfile -t lp < <(tmux list-panes -s -t "=$agent"'
m "local: the session name is a prefix match"    '  mapfile -t lp < <(tmux list-panes -s -t "=$agent:"' '  mapfile -t lp < <(tmux list-panes -s -t "$agent:"'
m "local: the first of several panes is taken"   '  if [ "${#lp[@]}" = 1 ] && [[ "${lp[0]}" =~ ^%[0-9]+$ ]]; then socket=""' '  if [ "${#lp[@]}" -ge 1 ] && [[ "${lp[0]}" =~ ^%[0-9]+$ ]]; then socket=""'
m "local: the pane id is not checked"            '  if [ "${#lp[@]}" = 1 ] && [[ "${lp[0]}" =~ ^%[0-9]+$ ]]; then socket=""' '  if [ "${#lp[@]}" = 1 ]; then socket=""'
m "local: several panes fall through to the presence" '  elif [ "${#lp[@]}" -gt 1 ]; then' '  elif false; then'
m "local: the session is asked although the roster found a pane" 'if [ -z "$pane" ] && [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  mapfile -t lp' 'if [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  mapfile -t lp'
P=scripts/lib/pane_plain.py
m "reader: a box with only the faint hint is not recognised" 'hint = hint_box(raws, wholes) if box is None else None' 'hint = None'
m "reader: the hint in normal weight is taken for the box's hint" 'if QUEUED.match(faint.strip()):                # the hint, faint' 'if True:                # the hint, faint'
m "reader: the faint hint stays in the plain text"           'out[hint] = split_line(raws[hint])[0].rstrip()' 'pass'
m "reader: a faint-hint frame is asked before a real prompt's frame" 'hint = hint_box(raws, wholes) if box is None else None' 'hint = hint_box(raws, wholes)'
echo "perturb-poke: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
