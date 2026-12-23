#!/bin/bash
# The first-match shape `grep … | head -1` is not used in tests/ (Flow 1bc19222, after 6f636d30) or scripts/ (the
# seven lines #622 left out of scope).
#
# Why: head exits after its first line. When grep still has output to write, the write fails. Where SIGPIPE is ignored
# (a systemd unit, as heavy-run starts full runs) grep exits 2 with "grep: write error: Broken pipe"; where it is
# default grep dies of the signal (141). Under pipefail either one fails the pipeline, so a check built on it goes red
# at random (test-transcripts-push-mux, 2026-12-23: 33/24 in a full run, 57/0 alone). `grep -m1` stops by itself after
# its first match, writes once and exits 0: nothing is left to break.
#
# The lint: a grep with no -m/--max-count in the same pipeline segment, piped into `head -1` / `head -n 1`. pgrep,
# zgrep and other *grep names do not count. A line whose first non-blank character is # is a comment.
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
      # every grep→head pair on the line; a pair whose grep carries -m or --max-count is bounded. Here-strings, no
      # pipes: this lint must not be the shape it looks for.
      segs=$(grep -oP -- "$SHAPE" <<<"$l")
      grep -qvP -- '^grep\b[^|]*\s(-m\s*[0-9]|-[a-zA-Z]*m[0-9]|--max-count)' <<<"$segs" && echo "${f#"$ROOT"/}:$n"
    done < <(grep -nP -- "$SHAPE" "$f" 2>/dev/null)
  done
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
FX
got=$(hits "$TMP/fx.sh"); got=$(cut -d: -f2 <<<"$got" | tr '\n' ' ')
[ "$got" = "1 2 3 11 13 14 " ] && pass "fixture: the six unbounded shapes are found (lines 1 2 3 11 13 14; a grep-head-ok marker with no reason does not count; a bounded grep earlier on the line does not excuse a later one), the nine others are not" \
  || fail "fixture: expected lines '1 2 3 11 13 14 ', got '$got'"

# The rule, over every suite and perturb harness in tests/.
mapfile -t H < <(hits "$ROOT"/tests/*.sh)
if [ "${#H[@]}" -eq 0 ]; then
  pass "no grep in tests/ is piped into head -1 without -m1"
else
  fail "${#H[@]} grep|head -1 line(s) in tests/, use grep -m1: ${H[*]}"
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
    pass "no grep in scripts/ is piped into head -1 without -m1 ($nsh .sh files of ${#S[@]} scanned)"
  else
    fail "${#H[@]} grep|head -1 line(s) in scripts/, use grep -m1: ${H[*]}"
  fi
fi

echo "grep-first-match: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
