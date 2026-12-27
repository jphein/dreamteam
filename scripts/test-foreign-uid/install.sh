#!/usr/bin/env bash
# install.sh: puts test-foreign-uid in place from this directory. It installs only in a root window that an operator
# opens on purpose; nothing runs it on its own.
#   install.sh             a dry run, any user: the plan, the sha256 of each file, and the checks below
#   install.sh --commit    as root: installs, then checks what it installed
#   install.sh --check     any user: compares what is installed with this directory (exit 1 on any difference)
# What it installs:
#   /usr/local/sbin/test-foreign-uid               root:root 0755
#   /usr/local/lib/test-foreign-uid/               root:root 0755
#   /usr/local/lib/test-foreign-uid/<script>       root:root 0644 (post.cjs send-exit.cjs listen.cjs hold.sh chown-test.py)
# It refuses (exit 2) unless every program the tool runs is at its fixed path, a regular file owned by root and
# writable by no one else: node, setpriv, setsid, python3, pkill, id and bash under /usr/bin. The sudoers lines that let
# a user run it are a separate change, made where the host's sudoers policy lives.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SBIN=/usr/local/sbin/test-foreign-uid
LIBDIR=/usr/local/lib/test-foreign-uid
FILES=(post.cjs send-exit.cjs listen.cjs hold.sh chown-test.py)
PROGS=(/usr/bin/node /usr/bin/setpriv /usr/bin/setsid /usr/bin/python3 /usr/bin/pkill /usr/bin/id /usr/bin/bash)
mode=dry
case "${1:-}" in "") ;; --commit) mode=commit ;; --check) mode=check ;; *) echo "usage: install.sh [--commit | --check]" >&2; exit 2 ;; esac

progs_ok() {
  local p r bad=0
  for p in "${PROGS[@]}"; do
    r=$(realpath -e -- "$p" 2>/dev/null) && [ -f "$r" ] && [ "$(stat -c %u -- "$r")" = 0 ] && (( (8#$(stat -c %a -- "$r") & 8#022) == 0 )) \
      || { echo "install: $p is missing, or not a root-owned file writable only by root" >&2; bad=1; }
  done
  return "$bad"
}
same() {   # same <installed> <source> <mode>: content, owner root, mode
  [ -f "$1" ] && cmp -s -- "$1" "$2" && [ "$(stat -c '%u %g %a' -- "$1")" = "0 0 $3" ]
}
check() {
  local f bad=0
  [ "$(stat -c '%u %g %a' -- "$LIBDIR" 2>/dev/null)" = "0 0 755" ] || { echo "check: $LIBDIR is not root:root 0755"; bad=1; }
  same "$SBIN" "$HERE/test-foreign-uid" 755 || { echo "check: $SBIN differs from this directory's, or is not root:root 0755"; bad=1; }
  for f in "${FILES[@]}"; do same "$LIBDIR/$f" "$HERE/$f" 644 || { echo "check: $LIBDIR/$f differs, or is not root:root 0644"; bad=1; }; done
  for f in "$LIBDIR"/* "$LIBDIR"/.[!.]*; do
    [ -e "$f" ] || continue
    case " ${FILES[*]} " in *" ${f##*/} "*) ;; *) echo "check: $f is not one of the tool's files"; bad=1 ;; esac
  done
  [ "$bad" = 0 ] && echo "check: installed test-foreign-uid matches $HERE"
  return "$bad"
}

progs_ok || exit 2
for f in test-foreign-uid "${FILES[@]}"; do sha256sum -- "$HERE/$f" | sed "s|  $HERE/|  |"; done
case $mode in
  dry) echo "dry run: --commit (as root) installs $SBIN and $LIBDIR/{${FILES[*]}}" ;;
  check) check; exit ;;
  commit)
    [ "$EUID" = 0 ] || { echo "install: --commit runs as root" >&2; exit 2; }
    install -d -o root -g root -m 0755 -- "$LIBDIR" || exit 1
    for f in "${FILES[@]}"; do install -o root -g root -m 0644 -- "$HERE/$f" "$LIBDIR/$f" || exit 1; done
    install -o root -g root -m 0755 -- "$HERE/test-foreign-uid" "$SBIN" || exit 1
    for f in "$SBIN" "${FILES[@]/#/$LIBDIR/}"; do sha256sum -- "$f"; done
    check; exit ;;
esac
