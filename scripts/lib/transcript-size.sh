# shellcheck shell=bash
# shellcheck disable=SC2034  # TS_* are read by the callers
# dreamteam — the byte length of ONE Claude Code session's transcript, found by its session id (sourced, never run).
#
#   transcript_measure <projects dir> <session cwd> <session id>
#     rc 0: TS_PATH (the file measured) and TS_BYTES (its length) are set
#     rc 1: TS_CODE says why, and TS_N is set for "many":
#       none      no <id>.jsonl under the projects dir
#       many      TS_N files of that id in different project dirs (which one Claude Code reads is not known here)
#       link      the name is a symlink, not a plain file, or it cannot be opened
#       notreg    what was opened is not a regular file
#       notmine   what was opened is not this user's
#       nomeasure its length could not be read
#
# WHICH FILE: <projects>/<key>/<id>.jsonl, where <key> is the session's directory with every character that is not a
# letter or a digit turned into - (the key Claude Code derives; lane-launch-lib.sh's resumable() does the same). When
# that file is not there (a session resumed in another directory), the ONE file <projects>/*/<id>.jsonl is measured;
# two or more are refused. Never "the newest or biggest file in a directory".
#
# HOW: the length of the OPENED file (fstat through the descriptor, never a stat of a name and never a read of its
# bytes: reading 500 MB to measure it would be the very load the checks that call this exist to prevent). A symlink at
# the name, a non-regular file or a file of another user is refused.
#
# Callers: scripts/lead-transcript-size-check.sh (the lead, by the lead record), scripts/lane-transcript-size-check.sh
# (every registered lane, by its registry record). Each words the reasons itself.
transcript_measure() {
  local projects="$1" cwd="$2" sid="$3" key t x isreg meta uid bytes found=()
  TS_PATH=""; TS_BYTES=""; TS_CODE=""; TS_N=0
  key=$(printf '%s' "$cwd" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
  t="$projects/$key/$sid.jsonl"
  if [ ! -e "$t" ] && [ ! -L "$t" ]; then
    for x in "$projects"/*/"$sid.jsonl"; do [ -e "$x" ] || [ -L "$x" ] || continue; found+=("$x"); done
    [ "${#found[@]}" -gt 0 ] || { TS_CODE='none'; return 1; }
    [ "${#found[@]}" -eq 1 ] || { TS_CODE='many'; TS_N=${#found[@]}; return 1; }
    t=${found[0]}
  fi
  # no symlink followed, a regular file of this user, length by fstat, no byte read
  if [ -L "$t" ] || [ ! -f "$t" ] || ! exec 3< "$t" 2>/dev/null; then TS_CODE='link'; return 1; fi
  # /dev/fd/3 is the descriptor opened above: what is judged is the file that was opened, whatever the name says now
  isreg=no; [ -f /dev/fd/3 ] && isreg=yes
  meta=$(stat -L -c '%u %s' /dev/fd/3 2>/dev/null); exec 3<&-
  read -r uid bytes <<<"$meta"
  [ "$isreg" = yes ] || { TS_CODE='notreg'; return 1; }
  [ "$uid" = "$(id -u)" ] || { TS_CODE='notmine'; return 1; }
  [[ "$bytes" =~ ^[0-9]+$ ]] || { TS_CODE='nomeasure'; return 1; }
  TS_PATH=$t; TS_BYTES=$bytes
}
