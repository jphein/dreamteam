# tests/lib/second-user.sh: sourced by a suite whose case needs a second local user (nobody, uid 65534).
#
#   second_user_pick                 0 and SECOND_USER=tool|sudo when a route reaches nobody; else 1, SECOND_USER="" and
#                                    SECOND_USER_WHY saying what each route answered (for the suite's skip line)
#   second_user_hold UUID SECONDS    a nobody process tagged "lw-other --resume=UUID" that sleeps SECONDS (run it with &)
#   second_user_release UUID         ends nobody's processes with that tag
#   second_user_chown PATH           gives this user's own file PATH to nobody
#   second_user_dir                  prints a fresh 0700 dir of this user's in ${XDG_RUNTIME_DIR:-/run/user/<uid>}; else 1
#                                    and the reason on stderr. A file for second_user_chown sits in one: the tool takes
#                                    only files in the caller's runtime dir, on its own filesystem (a link or rename the
#                                    caller makes for the given-away file then stays there)
#
# The routes, in order:
#   tool  the root tool test-foreign-uid (scripts/test-foreign-uid/, installed at /usr/local/sbin), run by `sudo -n`. It is
#         taken when `probe nobody` answers 65534. It is the shape a sudoers policy of exact, run-as-root lines allows.
#   sudo  plain `sudo -n -u nobody` and `sudo -n chown|pkill`, while the host still allows them. It is taken when `id -u`
#         run as nobody answers 65534.
# Never a `sudo -n true` canary: a host whose policy keeps `true` but refuses the rest passes that canary, and the
# cases it guards then fail instead of being skipped.
# SECOND_USER_TOOL names another path for the tool (tests/test-second-user.sh).
SECOND_USER_TOOL="${SECOND_USER_TOOL:-/usr/local/sbin/test-foreign-uid}"
SECOND_USER=""; SECOND_USER_WHY=""

second_user_pick() {
  local got
  SECOND_USER=""; SECOND_USER_WHY=""
  if [ -x "$SECOND_USER_TOOL" ]; then
    got=$(sudo -n "$SECOND_USER_TOOL" probe nobody 2>/dev/null)
    if [ "$got" = 65534 ]; then SECOND_USER=tool; return 0; fi
    SECOND_USER_WHY="sudo -n $SECOND_USER_TOOL probe nobody answered '${got:-nothing}'"
  else
    SECOND_USER_WHY="$SECOND_USER_TOOL is not installed"
  fi
  got=$(sudo -n -u nobody /usr/bin/id -u 2>/dev/null)
  if [ "$got" = 65534 ]; then SECOND_USER=sudo; SECOND_USER_WHY=""; return 0; fi
  SECOND_USER_WHY="$SECOND_USER_WHY; sudo -n -u nobody id -u answered '${got:-nothing}'"
  return 1
}

second_user_hold() {
  case "$2" in ''|*[!0-9]*) return 2 ;; esac
  case "$SECOND_USER" in
    tool) sudo -n "$SECOND_USER_TOOL" hold nobody "$1" "$2" ;;
    sudo) sudo -n -u nobody setsid bash -c "sleep $2; :" lw-other "--resume=$1" ;;
    *) return 1 ;;
  esac
}

second_user_release() {
  case "$SECOND_USER" in
    tool) sudo -n "$SECOND_USER_TOOL" release nobody "$1" ;;
    sudo) sudo -n pkill -u nobody -f -- "lw-other --resume=$1" ;;
    *) return 1 ;;
  esac
}

second_user_chown() {
  case "$SECOND_USER" in
    tool) sudo -n "$SECOND_USER_TOOL" chown-test nobody "$1" ;;
    sudo) sudo -n chown nobody "$1" ;;
    *) return 1 ;;
  esac
}

second_user_dir() {
  local rt="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  [ -d "$rt" ] && [ ! -L "$rt" ] || { echo "no runtime dir $rt (the tool takes files only there)" >&2; return 1; }
  [ -O "$rt" ] && [ "$(stat -c %a -- "$rt")" = 700 ] || { echo "the runtime dir $rt is not this user's private (0700) dir" >&2; return 1; }
  mktemp -d "$rt/second-user.XXXXXX" || { echo "no dir made in $rt" >&2; return 1; }
}
