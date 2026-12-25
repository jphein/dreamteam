# shellcheck shell=bash
# shellcheck disable=SC2034  # TS_* are read by the callers
# dreamteam — the byte length of ONE Claude Code session's transcript, found by its session id (sourced, never run).
#
#   transcript_measure <projects dir> <session cwd> <session id>
#     rc 0: TS_PATH (the file measured) and TS_BYTES (its length) are set
#     rc 1: TS_CODE says why, and TS_N is set for "many":
#       none      no <id>.jsonl under the projects dir
#       many      TS_N files of that id in different project dirs (which one Claude Code reads is not known here)
#       link      the name or its project dir is a symlink, or it cannot be opened
#       baddir    the project dir is not this user's, or anyone can write it
#       notreg    what was opened is not a regular file
#       notmine   what was opened is not this user's
#       nomeasure its length could not be read
#
# WHICH FILE: <projects>/<key>/<id>.jsonl, where <key> is the session's directory with every character that is not a
# letter or a digit turned into - (the key Claude Code derives; lane-launch-lib.sh's resumable() does the same). When
# that file is not there (a session resumed in another directory), the ONE file <projects>/*/<id>.jsonl is measured;
# two or more are refused. Never "the newest or biggest file in a directory".
#
# HOW: the length of the OPENED file (fstat of the descriptor, never a stat of a name and never a read of its bytes:
# reading 500 MB to measure it would be the very load the checks that call this exist to prevent). The open itself
# refuses a symlink (O_NOFOLLOW) and never waits on a FIFO (O_NONBLOCK).
# DIRECTORIES: the projects dir is the configured root and is taken as given, symlinks and all. The project dir below
# it is opened O_NOFOLLOW, must be this user's and not writable by others, and the file is opened from that descriptor.
# Nothing above the projects dir is judged.
#
# Callers: scripts/lead-transcript-size-check.sh (the lead, by the lead record), scripts/lane-transcript-size-check.sh
# (every registered lane, by its registry record). Each words the reasons itself.
transcript_measure() {
  local projects="$1" cwd="$2" sid="$3" key t x opened bytes found=()
  TS_PATH=""; TS_BYTES=""; TS_CODE=""; TS_N=0
  key=$(printf '%s' "$cwd" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
  t="$projects/$key/$sid.jsonl"
  if [ ! -e "$t" ] && [ ! -L "$t" ]; then
    for x in "$projects"/*/"$sid.jsonl"; do [ -e "$x" ] || [ -L "$x" ] || continue; found+=("$x"); done
    [ "${#found[@]}" -gt 0 ] || { TS_CODE='none'; return 1; }
    [ "${#found[@]}" -eq 1 ] || { TS_CODE='many'; TS_N=${#found[@]}; return 1; }
    t=${found[0]}
  fi
  # the open refuses, not a test made before it: whatever is at the name at that instant is what is judged
  opened=$(python3 -I -c 'import os, stat, sys
root, sub, name = sys.argv[1:]
try:
    r = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    d = os.open(sub, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=r)
    s = os.fstat(d)
    if s.st_uid != os.getuid() or s.st_mode & 0o002:
        print("baddir"); sys.exit()
    s = os.fstat(os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=d))
except OSError:
    print("link"); sys.exit()
if not stat.S_ISREG(s.st_mode):
    print("notreg")
elif s.st_uid != os.getuid():
    print("notmine")
else:
    print("ok", s.st_size)' "$projects" "$(basename -- "$(dirname -- "$t")")" "$sid.jsonl" 2>/dev/null)
  case "$opened" in
    "ok "*) bytes=${opened#ok } ;;
    link | baddir | notreg | notmine) TS_CODE=$opened; return 1 ;;
    *) TS_CODE='nomeasure'; return 1 ;;
  esac
  [[ "$bytes" =~ ^[0-9]+$ ]] || { TS_CODE='nomeasure'; return 1; }
  TS_PATH=$t; TS_BYTES=$bytes
}
