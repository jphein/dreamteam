#!/bin/bash
# The first-match shape `grep … | head -1` is not used in tests/ (Flow 1bc19222, after 6f636d30) or scripts/ (the
# seven lines #622 left out of scope).
#
# Why: head exits after its first line. When grep still has output to write, the write fails. Where SIGPIPE is ignored
# (a systemd unit, as heavy-run starts full runs) grep exits 2 with "grep: write error: Broken pipe"; where it is
# default grep dies of the signal (141). Under pipefail either one fails the pipeline, so a check built on it goes red
# at random (test-transcripts-push-mux, 2026-12-23: 33/24 in a full run, 57/0 alone).
#
# What bounds it: `grep -m1` stops after its first matching LINE, so with nothing else it writes one line. It does not
# bound -o (one long line can hold any number of matches), a larger count (-m5), or several files (-r, -h: one line per
# file). For those the first line is taken without an early reader: `| sed -n 1p` reads to the end of its input, or
# `x=${x%%$'\n'*}` on a captured value.
#
# The lint: a grep piped into `head -1` / `head -n 1` in the same pipeline segment is a hit unless it carries a count of
# exactly 1 (-m1, -m 1, --max-count=1) and none of -o/-r/-R/-h (and their long names). Quoted text is dropped before the
# options are read, so `grep 'x -m1' f` is not a count. pgrep, zgrep and other *grep names do not count. A line whose
# first non-blank character is # is a comment. Lexical, not a shell parser: several plain file operands (no -h/-r) are
# not seen, and a pattern holding a `|` inside quotes ends the segment early.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$TMP"' EXIT

# hits FILE…: print file:line for every grep-without-m piped into head -1
# A segment never runs over another grep: in `$(grep -m1 a f):$(grep b f | head -1)` the match must start at the second,
# unbounded grep, or the first one's -m1 would excuse it.
SHAPE='(?<![\w-])grep\b((?:(?!(?<![\w-])grep\b)[^|;&])*)\|\s*head\s+-(n\s*)?1(?![0-9])'
hits() {
  local f n l segs
  for f in "$@"; do
    [ "$(basename "$f")" = test-grep-first-match.sh ] && continue    # its own fixtures and messages hold the shape
    # read whole, then split: `IFS=: read n l` drops a trailing ":" from l, which hid a marker with no reason
    while IFS= read -r l; do
      n=${l%%:*}; l=${l#*:}
      case "${l#"${l%%[![:space:]]*}"}" in \#*) continue ;; esac
      case "$l" in *"# grep-head-ok: "?*) continue ;; esac     # named data (a mutant's from-text), never a pipeline run here
      # every grep→head pair on the line; a hit unless that grep is bounded to one line. Here-strings, no pipes: this
      # lint must not be the shape it looks for.
      segs=$(grep -oP -- "$SHAPE" <<<"$l")
      while IFS= read -r s; do
        bounded "$s" || { echo "${f#"$ROOT"/}:$n"; break; }
      done <<<"$segs"
    done < <(grep -nP -- "$SHAPE" "$f" 2>/dev/null)
  done
}
# bounded SEGMENT: a count of exactly 1 and no option that lets one match or one call write more than one line:
#   -o (many matches on a line), -A/-B/-C/-NUM and the --*context forms (lines around the match), -z (a "line" is a
#   NUL record, as big as the file), -r/-R/-h/-l/-L (one line per file).
COUNT1='\s(-m\s*1|-[a-zA-Z]*m1|--max-count[=\s]\s*1)(?![0-9])'
MANY='\s(-[a-zA-Z]*[orRhABCzlL][a-zA-Z0-9]*|-[0-9]+|--only-matching|--recursive|--dereference-recursive|--no-filename|--(after-|before-)?context|--null-data|--files-with(out)?-match(es)?)(?![\w-])'
bounded() {
  local s=${1%|*}                                        # the grep's own words: not the `| head -1` it feeds
  s=$(sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g" <<<"$s")   # quoted text is a pattern or a file, never an option
  grep -qP -- "$COUNT1" <<<"$s" && ! grep -qP -- "$MANY" <<<"$s"
}

# Controls first: the instrument must see each shape it claims to see, and pass each it claims to pass.
cat > "$TMP/fx.sh" <<'FX'
a=$(grep -o 'x' "$f" | head -1)
b=$(grep -n y "$f" | head -n 1 | cut -d: -f1)
c=$(printf '%s\n' "$o" | grep -E z | head -n1)
d=$(grep -m1 -o 'x' "$f" | head -n 1)
e=$(grep -a -b -m1 -o '^P' "$f" | head -n 1)
g=$(pgrep -f thing | head -1)
# h=$(grep q "$f" | head -1)
i=$(grep -q a "$f" && ls -d x* | head -n1)
j=$(grep --max-count=1 k "$f" | head -1)
k=$(grep k "$f" | head -12)
l=$(id -G | tr ' ' '\n' | grep -vx "$(id -g)" | head -n 1)
m 'x=$(grep q "$f" | head -1)'   # grep-head-ok: a from-text that must equal another file
n=$(grep q "$f" | head -1)   # grep-head-ok:
o=$(grep -m1 a "$f"):$(grep b "$f" | head -1)
p=$(grep -m1 a "$f"):$(grep -m1 b "$f" | head -1)
q=$(grep -m5 k "$f" | head -1)
r=$(grep 'x -m1' "$f" | head -1)
s=$(grep -h -m1 F "$a" "$b" | head -1)
t=$(grep -m1 -o 'x' "$f" | sed -n 1p)
u=$(grep -m10 k "$f" | head -1)
v=$(grep --max-count=1 -o k "$f" | head -1)
w=$(grep -m1 -A200000 '^match$' "$f" | head -1)
x=$(grep -m1 -C2 k "$f" | head -1)
y=$(grep -m1 -B 3 k "$f" | head -n 1)
z=$(grep -m1 --context=5 k "$f" | head -1)
aa=$(grep -m1 -5 k "$f" | head -1)
ab=$(grep -m1 -z k "$f" | head -1)
ac=$(grep -m1 -l k "$a" "$b" | head -1)
ad=$(grep -m1 -nA3 k "$f" | head -1)
ae=$(grep -m1 -n -i k "$f" | head -n 1)
FX
got=$(hits "$TMP/fx.sh"); got=$(cut -d: -f2 <<<"$got" | tr '\n' ' ')
want="1 2 3 4 5 11 13 14 16 17 18 20 21 22 23 24 25 26 27 28 29 "
[ "$got" = "$want" ] && pass "fixture: the 21 unbounded shapes are found (lines $want: no count, -m1 with -o, -m5, -m10, a quoted 'x -m1', -h over files, a marker with no reason, a later grep after a bounded one, -A/-C/-B/--context/-NUM context, -z, -l, a clustered -nA3), the 9 others are not (-m1 -n -i into head -n 1 among them)" \
  || fail "fixture: expected lines '$want', got '$got'"

# The fact behind the rule, shown: -m1 -o over ONE line holding many matches still breaks on an early head, with
# SIGPIPE ignored (as in heavy-run's units: grep's write fails, rc 2) and with it default (grep dies of it, 141); the same
# grep into `sed -n 1p` does not. Python already ignores SIGPIPE itself; restore_signals decides what the child gets
# (False: ignored, as a systemd unit; True: default).
python3 -I -c 'import sys; sys.stdout.write("x " * 200000 + "\n")' > "$TMP/long"
cat > "$TMP/pipe.py" <<'PY'
import signal, subprocess, sys
ign, reader, f = sys.argv[1] == "ign", sys.argv[2], sys.argv[3]
if ign:
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)
cmd = 'set -o pipefail; grep -m1 -o x "$1" | ' + reader + ' >/dev/null 2>&1; echo $?'
print(subprocess.run(["bash", "-c", cmd, "_", f], capture_output=True, text=True, restore_signals=not ign).stdout.strip())
PY
for mode in ign:2 dfl:141; do
  want_rc=${mode#*:}; mode=${mode%:*}
  rc_head=$(python3 -I "$TMP/pipe.py" "$mode" 'head -n 1' "$TMP/long")
  rc_sed=$(python3 -I "$TMP/pipe.py" "$mode" 'sed -n 1p' "$TMP/long")
  [ "$rc_head" = "$want_rc" ] && [ "$rc_sed" = 0 ] && pass "control ($mode SIGPIPE): -m1 -o on one long line into head -1 fails under pipefail with rc $want_rc; into sed -n 1p it gives 0" \
    || fail "control ($mode SIGPIPE): head rc '$rc_head' (want $want_rc), sed rc '$rc_sed' (want 0)"
done

# The rule, over every suite and perturb harness in tests/.
mapfile -t H < <(hits "$ROOT"/tests/*.sh)
if [ "${#H[@]}" -eq 0 ]; then
  pass "no grep in tests/ is piped into head -1 unless bounded to one line"
else
  fail "${#H[@]} grep|head -1 line(s) in tests/, bound grep to one line (-m1, no -o/-r/-h) or take the first line with sed -n 1p:${H[*]}"
fi

# And over every file under scripts/: shell scripts with and without .sh, the libs, and any Python that builds a
# shell line. The instrument must see the tree: a scripts/ listing with no shell file in it is a broken instrument.
mapfile -t S < <(find "$ROOT/scripts" -type f ! -name '*.pyc' | sort)
nsh=0; for f in "${S[@]}"; do case "$f" in *.sh) nsh=$((nsh + 1)) ;; esac; done
if [ "$nsh" -lt 20 ]; then
  fail "scripts/ scan sees only $nsh .sh files (expected dozens): the scan is not looking at the tree"
else
  mapfile -t H < <(hits "${S[@]}")
  if [ "${#H[@]}" -eq 0 ]; then
    pass "no grep in scripts/ is piped into head -1 unless bounded to one line ($nsh .sh files of ${#S[@]} scanned)"
  else
    fail "${#H[@]} grep|head -1 line(s) in scripts/, bound grep to one line (-m1, no -o/-r/-h) or take the first line with sed -n 1p:${H[*]}"
  fi
fi

echo "grep-first-match: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
