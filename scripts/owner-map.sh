#!/usr/bin/env bash
# dreamteam — owner-map.sh: change ONE line of the owner map, under a lock, from the live file.
#
#   owner-map.sh get <key>                             print the key's lane (exit 1 when the key is not in the map)
#   owner-map.sh list                                  print the map
#   owner-map.sh add [--merge] <key> <lane> [note]     add the key; the same lane already there with no new note is
#                                                      "unchanged"; another lane already there is refused (exit 3):
#                                                      say `set` when you mean to move it
#   owner-map.sh set [--merge] <key> <lane> [note]     add the key, or change its line where it stands; moving a key
#                                                      to another lane needs a note (who ruled it)
#   owner-map.sh check                                 print the map's lines whose lane is not a known lane (exit 1
#                                                      when there is one): a retired lane holding an owner
#
# A lane must be KNOWN to be written (add, set) (Sen 2026-12-22 14:3x: palace-nemotron, retired on 12-15, still
# held five keys a week later). Known = this host's lane registry, the agents catalog's active ids and names, and
# `.ownerMap.knownLanes` in this host's config overlay (lanes registered on another host): scripts/lib/known_lanes.py.
# No name readable from any of them is a refusal, never a pass. $DREAMTEAM_OWNER_MAP_LANES (a file, one name per
# line) replaces the three for the tests.
#
# The map (`~/.config/dreamteam/repo-owners.tsv`, or $DREAMTEAM_REPO_OWNERS) is `key<TAB>lane[<TAB>note]` per line; the
# key is a directory name or `owner/repo`. CHECK unpushed-commits and CHECK interface-issues route by it.
#
# Why this exists (2026-12-02, Flow row 6e8d79a8): the map is one file written by several lanes. A lane added its line
# by writing the WHOLE file from a copy made hours before, and six rows another lane had added in between were gone
# for four hours. A dated backup did not help: nobody knew rows were missing. So nobody writes the file whole. A
# change is one line, made here:
#   - under `flock` on <map>.lock for the read, the change and the rename (waits up to 10 s, then exit 75);
#   - from the LIVE file, read once inside the lock, as BYTES: every byte that is not the key's line is carried over
#     unchanged, and that is CHECKED before the rename. A last record without a newline stays without one unless it
#     is the key's own line or a new line has to follow it (then exactly one newline separates them);
#   - a NOTE is history, never replaced: it must start with its date (`YYYY-MM-DD `, a real date) and is APPENDED to
#     the line's existing note as `; <note>`. A change that gives no note keeps the note that is there;
#   - a key that already has MORE THAN ONE line is refused (exit 4) with both lines named: someone must look. With
#     `--merge` the later lines are folded into the first (their notes are kept, joined in order);
#   - a dated copy first (<map>.bak-YYYYMMDD-HHMMSS-<pid>[-<n>], created exclusively: an existing name is never
#     written over or followed), then a temp file in the same directory and `mv -T`: a reader sees the old file or
#     the new one, whole, never a part;
#   - no symlink anywhere: a symlinked component of the map's directory is refused, the tool works from inside that
#     directory by relative names, and the lock, the map and the backup are each checked AFTER they are opened.
# Refused: a map that is a symlink or not a plain file, a key or lane that is not plain (below), a tab or newline in
# the note, a note without its date. Exit: 0 done or unchanged · 1 not in the map (get) or a failure · 3 the key has
# another lane (add) · 4 the key has more than one line (no --merge) · 6 the lane is not a known lane (add, set), or no
# lane name could be read · check: 1 a line names an unknown lane · 22 bad arguments · 75 the lock is held.
set -uo pipefail
MAP="${DREAMTEAM_REPO_OWNERS:-$HOME/.config/dreamteam/repo-owners.tsv}"
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
known_lanes() {   # one known lane name per line; rc 1 when none could be read
  if [ -n "${DREAMTEAM_OWNER_MAP_LANES:-}" ]; then
    local l; [ -r "$DREAMTEAM_OWNER_MAP_LANES" ] || return 1
    while IFS= read -r l || [ -n "$l" ]; do [[ "$l" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] && printf '%s\n' "$l"; done < "$DREAMTEAM_OWNER_MAP_LANES"
    return 0
  fi
  python3 -I "$ROOT/scripts/lib/known_lanes.py" "$ROOT" 2>/dev/null
}
usage() { echo "usage: owner-map.sh get <key> | list | check | add [--merge] <key> <lane> [note] | set [--merge] <key> <lane> [note]   (a note starts with its date: YYYY-MM-DD …)" >&2; exit 22; }
fail() { echo "owner-map: $1" >&2; exit "${2:-1}"; }

verb="${1:-}"; [ -n "$verb" ] || usage
shift
MERGE=0
case "$verb" in add|set) if [ "${1:-}" = --merge ]; then MERGE=1; shift; fi ;; esac
case "$verb" in
  list|check) [ "$#" -eq 0 ] || usage ;;
  get)  [ "$#" -eq 1 ] || usage ;;
  add|set) [ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage ;;
  *) usage ;;
esac
case "$MAP" in /*) ;; *) fail "the map path must be absolute" 22 ;; esac
BASE=${MAP##*/}; [ -n "$BASE" ] || fail "the map path names no file" 22

# Where the map lives. enter_dir makes the map's directory the working directory with NO symlinked component on the
# way, and from then on every file is named relative to it: the working directory is a handle on that one directory,
# so nothing swapped into the path later can move a read, the lock, the backup or the rename somewhere else.
enter_dir() {   # enter_dir <create: 0|1>
  local want a rest orig c p=""
  # every ORIGINAL component is looked at before the path is normalised: `link/..` is where the kernel says it is
  # (the parent of the link's target), not where the text says, and normalising the text first would hide the link
  orig=$(dirname -- "$MAP")
  # split with read, never with an unquoted expansion: `for c in $orig` would also EXPAND a component such as `*`
  # against the caller's directory, and the real link of that name would go unlooked at
  local -a comps=()
  IFS=/ read -r -d '' -a comps < <(printf '%s\0' "$orig") || true
  for c in "${comps[@]}"; do
    case "$c" in ""|.) continue ;; ..) p=${p%/*} ;; *) p="$p/$c" ;; esac
    [ ! -L "${p:-/}" ] || fail "a component of the map's directory is a symlink (${p}): refused"
  done
  want=$(realpath -m -s -- "$orig") || fail "the map's directory could not be named"
  a=$want; while [ "$a" != / ] && [ ! -e "$a" ] && [ ! -L "$a" ]; do a=$(dirname -- "$a"); done
  pause before-enter
  cd -- "$a" 2>/dev/null || fail "no directory $a"
  [ "$(pwd -P)" = "$a" ] || fail "a component of the map's directory is a symlink ($a is $(pwd -P)): refused"
  rest=${want#"$a"}; rest=${rest#/}
  if [ -n "$rest" ]; then
    [ "$1" = 1 ] || fail "no map at $MAP"
    pause before-mkdir
    comps=(); IFS=/ read -r -d '' -a comps < <(printf '%s\0' "$rest") || true
    for c in "${comps[@]}"; do                         # one component at a time, each made INSIDE the directory just
      [ -n "$c" ] || continue                          # proven: mkdir -p would follow a symlink that appeared meanwhile
      a="${a%/}/$c"
      mkdir -- "$c" 2>/dev/null || [ -d "$c" ] || fail "no directory $a"
      cd -- "$c" 2>/dev/null || fail "no directory $a"
      [ "$(pwd -P)" = "$a" ] || fail "a component of the map's directory is a symlink ($a is $(pwd -P)): refused"
    done
  fi
}
# opened_plain <fd> <name>: <name> is a plain file, not a symlink, and <fd> is open on THAT file. A test of the name
# before an open proves nothing about what the open then reached; this is asked after it, of the open file itself.
opened_plain() {
  [ ! -L "$2" ] && [ -f "$2" ] && [ "$(stat -L -c '%d:%i' "/proc/self/fd/$1" 2>/dev/null)" = "$(stat -c '%d:%i' -- "$2" 2>/dev/null)" ]
}
# nofollow_open <lock|new> <name>: open (lock: create when absent; new: create, and only when the name is free) WITHOUT
# following a symlink at the name, which no shell redirection can promise: a helper holds the file open with
# O_NOFOLLOW and the shell opens that same open file through /proc/<helper>/fd/<n>. Nothing is created behind a
# symlink, dangling or not. Sets NFP and NFD; on failure returns 1 with the reason in NFE (exists, symlink, …).
NF_PY='import os, stat, sys, errno
how, name = sys.argv[1], sys.argv[2]
flags = {"lock": os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW,
         "new":  os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW}[how]
try:
    fd = os.open(name, flags | os.O_NONBLOCK, 0o644)
except OSError as e:
    print("no", {errno.EEXIST: "exists", errno.ELOOP: "symlink"}.get(e.errno, "errno-%d" % e.errno), flush=True); sys.exit(1)
if not stat.S_ISREG(os.fstat(fd).st_mode):
    print("no not-a-plain-file", flush=True); sys.exit(1)
print("ok", fd, flush=True)
sys.stdin.read()'
nofollow_open() {
  local ans n; NFE="python3 missing or failed"; NFP=""; NFD=""
  coproc NF { exec python3 -I -c "$NF_PY" "$1" "$2"; } 2>/dev/null || return 1
  NFP=$NF_PID
  if IFS=' ' read -r ans n <&"${NF[0]}" && [ "$ans" = ok ] && [[ "$n" =~ ^[0-9]+$ ]]; then NFD=$n; return 0; fi
  [ "${ans:-}" = no ] && NFE=${n:-failed}
  wait "$NFP" 2>/dev/null; NFP=""; return 1
}
nofollow_close() { [ -z "$NFP" ] || { kill "$NFP" 2>/dev/null; wait "$NFP" 2>/dev/null; NFP=""; }; return 0; }
# the suite's seam: at one named point, tell the test "I am here" and wait for its "go on". Two FIFOs, each opened
# once (<fifo> to say it, <fifo>.go to hear it): with one FIFO opened twice a quick test could write its second word
# into the first open and leave the tool waiting for ever. No command is ever taken from the environment; unset, or
# anything but two FIFOs, it does nothing.
pause() {
  [ "${DREAMTEAM_OWNER_MAP_TEST_PAUSE:-}" = "$1" ] && [ -p "${DREAMTEAM_OWNER_MAP_TEST_FIFO:-}" ] && [ -p "${DREAMTEAM_OWNER_MAP_TEST_FIFO}.go" ] || return 0
  local _; echo at > "$DREAMTEAM_OWNER_MAP_TEST_FIFO"; read -r _ < "${DREAMTEAM_OWNER_MAP_TEST_FIFO}.go" || true
}

key="${1:-}"; lane="${2:-}"; note="${3:-}"
has_control() { local LC_ALL=C; [[ "$1" == *[[:cntrl:]]* ]]; }      # bytes, whatever the caller's locale
if [ "$verb" != list ] && [ "$verb" != check ]; then
  [[ "$key" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$ ]] || fail "the key must be a directory name or owner/repo ([A-Za-z0-9._-])" 22
  case "/$key/" in */./*|*/../*) fail "the key must not be . or .." 22 ;; esac
fi
if [ "$verb" = add ] || [ "$verb" = set ]; then
  [[ "$lane" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || fail "the lane must be a plain lane name ([a-z0-9-])" 22
  has_control "$note" && fail "the note holds a tab, a newline or another control byte (0x01-0x1f, 0x7f): refused" 22
  if [ -n "$note" ]; then
    [[ "$note" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})\ [^[:space:]] ]] || fail "a note starts with its date: YYYY-MM-DD and then the words" 22
    d=${BASH_REMATCH[1]}
    [ "$(date -u -d "$d" +%Y-%m-%d 2>/dev/null)" = "$d" ] || fail "the note's date $d is not a real date" 22
  fi
fi

lookup() { LOOKUP="$1" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { print $2; found = 1; exit } END { exit found ? 0 : 1 }' <&8; }
open_map() {    # fd 8 on the map, proven to be the plain file of that name
  [ ! -L "$BASE" ] || fail "the map is a symlink: refused"
  [ -e "$BASE" ] || fail "no map at $MAP"
  [ -f "$BASE" ] || fail "the map is not a plain file: refused"
  pause before-map-open
  # a writer may publish (rename a new file onto the name) between this open and its check: then the open file is
  # the whole OLD map and the name holds the whole new one. That is not a symlink; look again, a few times.
  local try
  for try in 1 2 3 4 5; do
    exec 8< "$BASE" || fail "the map could not be read"
    [ "$try" != 1 ] || pause after-map-open
    opened_plain 8 "$BASE" && return 0
    exec 8<&-
    [ ! -L "$BASE" ] && [ -f "$BASE" ] || break
  done
  fail "the map is a symlink or not a plain file (it changed while being opened): refused"
}

if [ "$verb" = add ] || [ "$verb" = set ] || [ "$verb" = check ]; then
  KNOWN=$(known_lanes) && [ -n "$KNOWN" ] || fail "no lane name could be read (this host's lane registry, the agents catalog, .ownerMap.knownLanes): refused" 6
fi
if [ "$verb" = add ] || [ "$verb" = set ]; then
  case $'\n'"$KNOWN"$'\n' in *$'\n'"$lane"$'\n'*) ;; *) fail "$lane is not a known lane (not registered on this host, not active in the agents catalog, not in .ownerMap.knownLanes): a retired lane cannot hold an owner" 6 ;; esac
fi

case "$verb" in
  list) enter_dir 0; open_map; cat <&8 || fail "the map could not be read"; exit 0 ;;
  check) enter_dir 0; open_map
         KNOWN="$KNOWN" awk -F '\t' 'BEGIN { n = split(ENVIRON["KNOWN"], k, "\n"); for (i = 1; i <= n; i++) ok[k[i]] = 1 }
           NF >= 2 && !($2 in ok) { print $1 "\t" $2; bad = 1 } END { exit bad ? 1 : 0 }' <&8; exit $? ;;
  get)  enter_dir 0; open_map; lookup "$key"; exit $? ;;
esac

# --- add / set: everything below happens under the lock -----------------------------------------------------------
enter_dir 1
LOCK="$BASE.lock"
if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && { [ ! -f "$LOCK" ] || [ ! -O "$LOCK" ]; }; }; then fail "the lock file is not a plain file of ours: refused"; fi
pause before-lock-open
nofollow_open lock "$LOCK" || fail "the lock file could not be opened without following a symlink (${NFE}): refused"
exec 9>> "/proc/$NFP/fd/$NFD" || { nofollow_close; fail "the lock file could not be opened"; }
nofollow_close
opened_plain 9 "$LOCK" && [ -O "$LOCK" ] || fail "the lock file is not a plain file of ours (it changed while being opened): refused"
# taken at once when it is free. When it is HELD, this writer says so itself before it waits (the suite's seam
# about-to-wait: its own barrier at the point of waiting, not something read off a process list)
flock -n 9 || { pause about-to-wait; flock -w "${DREAMTEAM_OWNER_MAP_WAIT:-10}" 9 || fail "the lock is held (another change is being made)" 75; }

[ ! -L "$BASE" ] || fail "the map is a symlink: refused"
if [ ! -e "$BASE" ]; then nofollow_open new "$BASE" || [ "$NFE" = exists ] || fail "the map could not be created (${NFE})"; nofollow_close; fi
open_map
tmp=$(mktemp "./.repo-owners.XXXXXX") || fail "no temp file in $(pwd -P)"
old=$(mktemp "./.repo-owners.XXXXXX") || { rm -f -- "$tmp"; fail "no temp file in $(pwd -P)"; }
trap 'rm -f -- "$tmp" "$old"' EXIT
cat <&8 > "$old" || fail "the map could not be read"               # ONE read of the live file; all work is on it

# The change itself, on BYTES (a line's own ending is part of it). Prints one line saying what it did; exit codes are
# this tool's: 0 written to $tmp · 10 unchanged · 3 another lane (add) · 4 duplicates without --merge · 1 anything else.
msg=$(VERB="$verb" KEY="$key" LANE="$lane" NOTE="$note" MERGE="$MERGE" python3 -I - "$old" "$tmp" <<'PY'
import os, sys
verb, key, lane, note, merge = (os.environ[k] for k in ("VERB", "KEY", "LANE", "NOTE", "MERGE"))
src, dst = sys.argv[1], sys.argv[2]
data = open(src, "rb").read()
def nl_lines(b):                                            # a line ends at \n and nowhere else (awk's reading too);
    parts = b.split(b"\n"); last = parts.pop()              # splitlines() would also break at a lone \r
    return [x + b"\n" for x in parts] + ([last] if last else [])
lines = nl_lines(data)                                      # every byte of the file is in exactly one element
assert b"".join(lines) == data
bkey = key.encode()
def fields(raw):                                            # (body without its line ending, the ending)
    body = raw.rstrip(b"\r\n"); return body, raw[len(body):]
hits = [i for i, raw in enumerate(lines) if fields(raw)[0].split(b"\t")[0] == bkey]
def show(i): return "line %d: %s" % (i + 1, fields(lines[i])[0].decode("utf-8", "replace"))
if len(hits) > 1 and merge != "1":
    print("%s has %d lines in the map (%s); look at them, then say --merge to fold them into the first" % (key, len(hits), "; ".join(show(i) for i in hits)))
    sys.exit(4)
if not hits:
    new = bkey + b"\t" + lane.encode() + ((b"\t" + note.encode()) if note else b"")
    sep = b"\n" if data and not data.endswith(b"\n") else b""          # exactly one newline, only when one is needed
    out = data + sep + new + b"\n"
    assert out.startswith(data)                                         # the old file is a prefix: nothing else moved
    open(dst, "wb").write(out)
    print("added %s → %s (%d lines)" % (key, lane, out.count(b"\n"))); sys.exit(0)
first = hits[0]
body, ending = fields(lines[first])
parts = body.split(b"\t")
cur = parts[1].decode("utf-8", "replace") if len(parts) > 1 else ""
notes = [b"\t".join(fields(lines[i])[0].split(b"\t")[2:]) for i in hits]   # every duplicate's note, in order
notes = [n for n in notes if n]
if verb == "add" and cur != lane:
    print("%s is %s in the map; use set to move it to %s" % (key, cur or "?", lane)); sys.exit(3)
if cur != lane and not note:
    print("moving %s from %s to %s needs a note that starts with its date (who ruled it)" % (key, cur or "?", lane)); sys.exit(22)
if cur == lane and not note and len(hits) == 1:
    print("unchanged (%s is %s)" % (key, lane)); sys.exit(10)
if note: notes.append(note.encode())
new = bkey + b"\t" + lane.encode() + ((b"\t" + b"; ".join(notes)) if notes else b"")
drop = set(hits[1:])
out_lines = []
for i, raw in enumerate(lines):
    if i == first: out_lines.append(new + ending)           # the key's line keeps its own ending, newline or none
    elif i in drop: continue
    else: out_lines.append(raw)
# a dropped duplicate that was the unterminated last line would leave the file's end as the line before it: fine,
# that line is carried over with its own ending
out = b"".join(out_lines)
others_before = [raw for i, raw in enumerate(lines) if i not in hits]
others_after = [raw for i, raw in enumerate(nl_lines(out)) if fields(raw)[0].split(b"\t")[0] != bkey]
if others_before != others_after:
    print("the other lines would change: nothing written"); sys.exit(1)
open(dst, "wb").write(out)
what = "%s: %s → %s" % (key, cur or "?", lane) if cur != lane else "%s: %s, note added" % (key, lane)
if drop: what += ", %d duplicate line(s) folded" % len(drop)
print("%s (%d lines)" % (what, len(nl_lines(out)))); sys.exit(0)
PY
); prc=$?
case "$prc" in
  0) ;;
  10) echo "owner-map: $msg"; exit 0 ;;
  3|4|22) fail "$msg" "$prc" ;;
  *) fail "${msg:-the change could not be computed (python3 missing or failed)}: nothing written" ;;
esac

# checked again here, by other means, before the rename: the file as read is still the file, and every byte outside
# the key's lines is where it was (cmp of the two files with the key's lines taken out, byte for byte)
opened_plain 8 "$BASE" && cmp -s -- "$old" "$BASE" || fail "the map changed while the lock was held (someone wrote it without this tool): nothing written"
strip() { KEY="$key" python3 -I -c 'import os,sys
k=os.environ["KEY"].encode()
sys.stdout.buffer.write(b"\n".join(r for r in sys.stdin.buffer.read().split(b"\n") if r.rstrip(b"\r").split(b"\t")[0]!=k))'; }
if [ "$(LOOKUP="$key" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { c++ } END { print c + 0 }' "$old")" -gt 0 ]; then
  cmp -s <(strip < "$old") <(strip < "$tmp") || fail "the other lines would change: nothing written"
else
  cmp -s -n "$(stat -c %s -- "$old")" -- "$old" "$tmp" || fail "the old file is not a prefix of the new one: nothing written"
fi
[ "$(LOOKUP="$key" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { c++ } END { print c + 0 }' "$tmp")" = 1 ] || fail "the key would not have exactly one line: nothing written"

# the dated copy is CREATED, never opened over something and never through a symlink (O_CREAT|O_EXCL|O_NOFOLLOW in
# the helper; a shell redirection, noclobber or not, follows a symlink before anything can be checked). A name that
# is taken, by a file or by a symlink, gets a counter. The bytes are the ones read above; mode and time are the map's, set on the open file.
if [ -s "$old" ]; then
  stamp="$(date +%Y%m%d-%H%M%S)-$$"; n=0; bak="$BASE.bak-$stamp"
  pause before-backup
  until nofollow_open new "$bak"; do
    [ "$NFE" = exists ] && [ "$n" -lt 9 ] || fail "the backup could not be made (${NFE}): nothing written"
    n=$((n + 1)); bak="$BASE.bak-$stamp-$n"
  done
  exec 7>> "/proc/$NFP/fd/$NFD" || { nofollow_close; fail "the backup could not be made: nothing written"; }
  nofollow_close
  opened_plain 7 "$bak" || fail "the backup's name is not a plain new file: nothing written"
  cat -- "$old" >&7 && chmod --reference="$BASE" /proc/self/fd/7 2>/dev/null && touch -r "$BASE" /proc/self/fd/7 2>/dev/null \
    || fail "the backup could not be made: nothing written"
  exec 7>&-
  cmp -s -- "$old" "$bak" || fail "the backup is not the map as read: nothing written"
  msg="$msg; backup $bak"
fi
chmod --reference="$BASE" -- "$tmp" 2>/dev/null || true
pause before-publish
mv -T -f -- "$tmp" "$BASE" || fail "the map could not be replaced"
echo "owner-map: $msg"
