# lane-launch-lib.sh — how a lane is started and briefed: ONE implementation, sourced by scripts/lane-launch.sh (the
# lead starts a lane) and scripts/lane-relaunch.sh (a boot brings the registered ones back). Sourced, never run.
#
# The caller sets: ROOT, ENVF (the env file a lane's shell sources: a plain absolute path, checked by the caller),
# PROJECTS (Claude Code's projects dir), PANE_PLAIN, READY_S, PAUSE_S, STEP_S, and BRIEF before calling brief().
#
# What this is NOT: an authorization boundary. Every process of this user can run `claude --resume <any session id>`
# by itself; nothing here grants anything the user id does not already have, and nothing here can stop one lane of
# this user from resuming another's session. The checks below exist so that a STALE or MISTAKEN record does not
# start the wrong session in the wrong place: they are correctness, not security.
# Same-uid tmux interference is outside the claim: a pane id pins where the brief is typed, but any process of
# this user can kill, rename or type into that pane meanwhile, and nothing here detects or prevents it.

tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }
LANE_SLICE_SH="${DREAMTEAM_LANE_SLICE:-${BASH_SOURCE[0]%/*}/../lane-slice.sh}"   # beside this lib's dir (seam: tests)

# The ONE reader of the box is scripts/lib/pane_plain.py, which ships beside this lib: a missing parser is a broken
# install, not a mode (#340 round 3: the no-parser grep/awk fallbacks misread the hint and multibyte borders and are
# gone). Without it typed() and ready() answer unknown (exit 4) with one log line naming the missing file.
parser() {
  [ -f "$PANE_PLAIN" ] && return 0
  echo "lane-launch-lib: no parser at $PANE_PLAIN (scripts/lib/pane_plain.py ships beside this lib)" >&2
  return 4
}
# the box as a person sees it: what is really typed on the input line (nothing when it is empty or only a suggestion)
typed() {
  local raw
  parser || return 4
  raw=$(tm capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  printf '%s' "$raw" | python3 -I "$PANE_PLAIN" --typed 2>/dev/null
}
ready() {   # the input box is on the screen: only a box state the parser recognises is a yes (#340 round 2); a ❯ line in
  local raw st  # conversation text, a failed interpreter or an empty answer is not; no parser is 4
  parser || return 4
  raw=$(tm capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  st=$(printf '%s' "$raw" | python3 -I "$PANE_PLAIN" --state 2>/dev/null) || return 1
  case "$st" in typed|queued|ghost|empty) return 0;; *) return 1;; esac
}

# resumable <cwd> <sid>: may this session id be resumed in this directory?
#   0 yes: its transcript is a plain file under the project dir Claude Code derives from <cwd> (every character
#     that is not a letter or a digit becomes -), AND the transcript's own first recorded cwd equals <cwd> byte for
#     byte (the dir name is a lossy key: /x/a_b and /x/a-b share one project dir)
#   1 no transcript of that id anywhere on this host (a stale record)
#   2 a transcript exists, but not of a session started in <cwd> (a stale or foreign record)
resumable() {
  local proj t got
  proj=$(printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
  t="$PROJECTS/$proj/$2.jsonl"
  if [ ! -f "$t" ] || [ -L "$t" ] || [ -L "$PROJECTS/$proj" ]; then
    compgen -G "$PROJECTS/*/$2.jsonl" >/dev/null 2>&1 && return 2
    return 1
  fi
  got=$(timeout --kill-after=1 10 python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "$t" 2>/dev/null) || return 2
  [ "$got" = "$1" ] || return 2
}

# lane_settings <name>: the lane's own settings file, if it has one: the sidecar $DIR/<name>.settings beside its
# record. Why (Flow 66ef3aa9, 2026-12-08): some Claude Code settings are read ONCE at startup and ONLY from
# --settings or ~/.claude/settings.json (Code Mode on 2.1.336 refuses a project's own settings, why=own_settings),
# so a per-lane setting must ride on the launch command, and must survive a boot relaunch. A sidecar, not a record
# key: every reader refuses a record with an unknown key, and older copies glob only *.lane and never see this file.
# Prints the path when there is one to pass; prints nothing when there is none.
#   0 none, or a usable one (printed) · 1 refused, with one line on stderr: a symlink, not a regular file, not this
#   user's, writable by group or others, a path that is not plain, or not a JSON object. A refused sidecar starts
#   NOTHING: a lane started without the settings it was given would be a silent change of what it runs as.
lane_settings() {
  local f="$DIR/$1.settings" m
  [ -e "$f" ] || [ -L "$f" ] || return 0
  if [ -L "$f" ] || [ ! -f "$f" ]; then echo "lane-launch-lib: $f is not a plain file: refused" >&2; return 1; fi
  [[ "$f" =~ ^/[A-Za-z0-9_./-]+$ ]] || { echo "lane-launch-lib: the path $f is not plain: refused" >&2; return 1; }
  [ "$(stat -c %u -- "$f" 2>/dev/null)" = "$(id -u)" ] || { echo "lane-launch-lib: $f is not this user's: refused" >&2; return 1; }
  m=$(stat -c %a -- "$f" 2>/dev/null) || { echo "lane-launch-lib: $f could not be read: refused" >&2; return 1; }
  (( (8#$m & 8#022) == 0 )) || { echo "lane-launch-lib: $f is writable by others: refused" >&2; return 1; }
  python3 -I -c 'import json, sys; sys.exit(0 if isinstance(json.load(open(sys.argv[1])), dict) else 1)' "$f" 2>/dev/null \
    || { echo "lane-launch-lib: $f is not a JSON object: refused" >&2; return 1; }
  printf '%s' "$f"
}

# launch <name> <cwd> <sid or ""> <model or "">: a detached tmux session of that name in that directory running
# Claude Code (resuming <sid> when one is given, with --settings <its sidecar> when lane_settings names one);
# prints the new pane's id (%N). Exit: tmux's, or 3 when the sidecar is refused (nothing is started).
launch() {
  local s; s=$(lane_settings "$1") || return 3
  # AGENT_MAIL_FROM=<lane>: every mail the lane sends by agent-mail carries its own name (Flow row e57241c9: with it unset
  # 2273 of sen.md's mails read from=agent, and a lane's reply could not be told from any other's). The lane name is the
  # tmux session name and already matches RX_NAME (letters, digits . _ -), so it is safe inside the single quotes.
  local cmd="bash -lc '. $ENVF; export AGENT_MAIL_FROM=$1; claude${3:+ --resume $3} --permission-mode bypassPermissions${4:+ --model \"$4\"}${s:+ --settings \"$s\"}'"
  local -a run=()
  if [ "${LANE_RELAUNCH_SCOPE:-auto}" != off ] && command -v systemd-run >/dev/null 2>&1; then
    run=(systemd-run --user --scope --quiet --collect "--unit=lane-tmux-$1-$(date +%s)")
  fi
  "${run[@]}" tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} new-session -d -P -F '#{pane_id}' -s "$1" -x 200 -y 50 -c "$2" "$cmd" 2>/dev/null 9>&-
  local rc=$?
  # 9>&-: a tmux SERVER started here lives on after this run and would otherwise keep the run's lock descriptor
  # open for ever; every later run would then be refused as "another run holds the lock" (found on a real tmux)
  # The lane's OWN processes get their name, lane-<name>.scope, when the branch below runs: tmux started the lane,
  # LANE_RELAUNCH_SCOPE is not off and systemd-run is on PATH (Flow cfcc5233, Sen 2026-12-11 20:40). The script run
  # is lane-slice.sh beside this lib, or DREAMTEAM_LANE_SLICE when set; it names nothing where lanes are enabled
  # (attach places the lane there). tmux 3.6 puts
  # every pane in an anonymous tmux-spawn-<uuid>.scope, so the scope around the server above never reaches the lane.
  # lane-slice.sh is the ONE creator of that scope (xreview #389 r1 item 1: a scope started here carried no record,
  # so a pane split later could never be named into it). Time-boxed, silent, and never the launch's result: a lane
  # that could not be named still runs, in tmux's scope, until the next `lane-slice.sh name`.
  if [ "$rc" = 0 ] && [ "${#run[@]}" -gt 0 ]; then
    timeout --kill-after=1 "${LANE_NAME_SECS:-10}" bash "$LANE_SLICE_SH" name "$1" > /dev/null 2>&1 9>&- \
      || echo "lane-launch-lib: lane $1 is not named yet (lane-slice.sh name did not finish); it runs in tmux's own scope" >&2
  fi
  # lexicon's validate pre-commit hook in this host's lexicon clones (Flow 6ea8e0bf): never the launch's result
  if [ "$rc" = 0 ]; then lane_lexicon_hooks "$2" 3>&2 > /dev/null 2>&1 9>&- || true; fi
  return "$rc"
}

# brief <pane id>: type $BRIEF into THAT pane and see it taken.
#   0 taken · 1 Claude never showed its prompt (nothing typed) · 2 the line is still in the box
#   3 no input box on the screen afterwards (an empty read there proves nothing) · 4 no parser (nothing typed)
brief() {
  local waited=0 left r
  until ready "$1"; do
    r=$?; [ "$r" = 4 ] && return 4
    [ "$waited" -lt "$READY_S" ] || return 1
    sleep "$STEP_S"; waited=$((waited + 1))
  done
  tm send-keys -t "$1" C-u 2>/dev/null || return 1
  tm send-keys -t "$1" -l "$BRIEF" 2>/dev/null || return 1
  sleep "$PAUSE_S"                                      # the pause: without it the line does not submit
  tm send-keys -t "$1" Enter 2>/dev/null || return 1
  sleep "$STEP_S"
  ready "$1"; r=$?; [ "$r" = 4 ] && return 4
  [ "$r" = 0 ] || return 3                              # no input box to read: "empty" would not mean "taken"
  left=$(typed "$1") || return 2
  [ -z "$left" ] && return 0
  sleep "$PAUSE_S"; tm send-keys -t "$1" Enter 2>/dev/null; sleep "$STEP_S"
  ready "$1"; r=$?; [ "$r" = 4 ] && return 4
  [ "$r" = 0 ] || return 3
  left=$(typed "$1") || return 2
  [ -z "$left" ]  && return 0
  return 2
}

# lane_lexicon_hooks <start dir>: install lexicon's own `lexicon validate` pre-commit hook in this host's lexicon clones
# (Flow 6ea8e0bf, Sen 2026-12-19). A lane usually starts in its own project dir and works in lexicon clones elsewhere,
# so the start dir alone would rarely reach one. The candidates are the start dir plus every git work tree one or two
# levels under each root in LANE_LEXICON_ROOTS (a space-separated list; default $HOME/work and $HOME/Projects; a host
# that keeps clones elsewhere sets its own list). Each is taken at its work-tree top, which must hold
# hooks/lexicon-validate-precommit.sh and catalog/projects.yaml.
# The install is lexicon's hooks/README.md "Install: git pre-commit": <git dir>/hooks/pre-commit ->
# ../../hooks/lexicon-validate-precommit.sh. A worktree shares its main clone's COMMON git dir (git runs hooks from
# there), so the link goes there, and only when that dir is <a checkout>/.git with the script beside it (a bare or
# separate git dir: left out, reported). Never overwritten: an existing pre-commit (anything but that exact link) is
# kept and reported; a set core.hooksPath (local or global) means git never reads .git/hooks: nothing written,
# reported. Idempotent: the link already there is silent. Notes go to fd 3 (launch points it at its stderr); nothing
# reaches stdout. Always 0: launch() never takes its status (none of its callers sets errexit).
_llh_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"; }
lane_lexicon_hooks() {
  local want=../../hooks/lexicon-validate-precommit.sh d top common hk hp r f seen=" "
  local roots="$HOME/work $HOME/Projects"
  local -a cands=("$1")
  [ -n "${LANE_LEXICON_ROOTS+x}" ] && roots=$LANE_LEXICON_ROOTS
  for r in $roots; do   # split on blanks (the quoted default inside ${…-"…"} would be one word)
    for f in "$r"/*/hooks/lexicon-validate-precommit.sh "$r"/*/*/hooks/lexicon-validate-precommit.sh; do
      [ -f "$f" ] && cands+=("${f%/hooks/lexicon-validate-precommit.sh}")
    done
  done
  for d in "${cands[@]}"; do
    [ -d "$d" ] || continue
    top=$(_llh_git -C "$d" rev-parse --show-toplevel 2>/dev/null) || continue
    [ -f "$top/hooks/lexicon-validate-precommit.sh" ] && [ -f "$top/catalog/projects.yaml" ] || continue
    common=$(_llh_git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue
    case "$seen" in *" $common "*) continue ;; esac
    seen="$seen$common "
    hp=$(_llh_git -C "$top" config --get core.hooksPath 2>/dev/null)
    if [ -n "$hp" ]; then
      echo "lane-launch-lib: core.hooksPath is set in $top ($hp): git reads no .git/hooks there; the lexicon validate hook was left out" >&3
      continue
    fi
    if [ "${common##*/}" != .git ] || [ ! -f "${common%/.git}/hooks/lexicon-validate-precommit.sh" ]; then
      echo "lane-launch-lib: the git dir of $top ($common) is not a checkout's .git with the hook script; the lexicon validate hook was left out" >&3
      continue
    fi
    hk=$common/hooks/pre-commit
    if [ -L "$hk" ] && [ "$(readlink -- "$hk")" = "$want" ]; then continue; fi
    if [ -e "$hk" ] || [ -L "$hk" ]; then
      echo "lane-launch-lib: kept the existing pre-commit of $top ($hk); the lexicon validate hook was left out" >&3
      continue
    fi
    if mkdir -p -- "$common/hooks" && ln -sT -- "$want" "$hk"; then
      echo "lane-launch-lib: lexicon validate pre-commit installed for $top ($hk -> $want)" >&3
    else
      echo "lane-launch-lib: could not install the lexicon validate pre-commit for $top ($hk)" >&3
    fi
  done
  return 0
}
