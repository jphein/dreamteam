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
# exactly 1 (-m1, -m 1, --max-count=1, --max=1) and none of the options that write more lines (see bounded() below). The
# options are read as grep's getopt reads them (clusters, values, long-name prefixes, --) from the shell words, quotes
# removed: `grep 'x -m1' f` has the one pattern word `x -m1` and no count, and `grep -m1 '-o' x f` has -o. More than one
# file operand, or an unquoted glob or brace that can make more, is not bounded either; redirections are not words.
# pgrep, zgrep and other *grep names do not count. A line whose first non-blank character is # is a comment. Lexical,
# not a shell parser: what a word cannot be read literally ($'…' and $"…" quoting) is never excused, an expansion
# ($f, $(…)) is taken as the one word it is written as, and a pattern holding a `|` inside quotes ends the segment early.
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
# A `&` ends a segment except in a redirection (>&, <&, &>): `grep -o x f 2>&1 | head -1` is one pipeline. A `|` ends
# it except in >| (noclobber override). The pipe into head may be |& (stderr too).
SHAPE='(?<![\w-])grep\b((?:(?!(?<![\w-])grep\b)(?:[^|;&]|[<>]&|&>|>\|))*)\|&?\s*head\s+-(n\s*)?1(?![0-9])'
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
#   -o (many matches on a line), -A/-B/-C/-NUM (lines around the match), -z (a "line" is a NUL record, as big as the
#   file), -r/-R/-h/-l/-L and -d/--directories recurse (one line per file), -V/--help (several lines, no match needed).
# The words are read the way grep's getopt reads them, not matched as text: a short cluster left to right (a digit in
# it is a context count, so -1A2 and -n5 are context; m, A, B, C, D, d, e, f and X take the rest of the cluster or the
# next word as their value), a long name exact or as any prefix that names one option (--after= is --after-context;
# an ambiguous or unknown prefix is never excused), the last count wins, and -- ends the options. The long names are
# GNU grep 3.11's (`grep --help`).
LONG_ALL="after-context basic-regexp before-context binary binary-files byte-offset color colour context count
 dereference-recursive devices directories exclude exclude-dir exclude-from extended-regexp file files-with-matches
 files-without-match fixed-strings group-separator help ignore-case include initial-tab invert-match label line-buffered
 line-number line-regexp max-count no-filename no-group-separator no-ignore-case no-messages null null-data only-matching
 perl-regexp quiet recursive regexp silent text version with-filename word-regexp"
LONG_MANY=" after-context before-context context dereference-recursive files-with-matches files-without-match help
 no-filename null-data only-matching recursive version "
LONG_ARG=" after-context before-context binary-files context devices directories exclude exclude-dir exclude-from file
 group-separator include label max-count regexp "
long_name() { # NAME: print the long option grep takes NAME for, or fail (unknown, or a prefix of two)
  local n=$1 x hit=
  for x in $LONG_ALL; do [ "$x" = "$n" ] && { echo "$x"; return 0; }; done
  for x in $LONG_ALL; do
    [[ $x == "$n"* ]] || continue
    [ -z "$hit" ] || [ "$hit:$x" = color:colour ] || return 1
    hit=${hit:-$x}
  done
  [ -n "$hit" ] && echo "$hit"
}
# split_words TEXT: TEXT's shell words into W, with WG[i] set when word i holds an unquoted glob or brace (it can become
# several words). Quotes are removed and what they hold is kept, with its word boundaries: '-o' is the option -o
# (quoting keeps a word whole, it does not make it an operand), 'x -m1' is one word, \-o is -o. A redirection (2>f,
# 2> -m1, <f) and its target are not words (and see the allowlist below). $'…' and $"…" are not read: ODD is set. An
# expansion stays as written ($f, $(…)): a variable that holds an option, or that splits into several files, is outside
# the lint. Lexical: a quote nested in $( ) inside double quotes is not followed.
# Redirections are an ALLOWLIST (after #628 r1-r5 each found one more way for a redirection to put lines into the
# pipe): an input redirection (<f, <<<w, <<EOF) on fd 0, and an output redirection of any fd to /dev/null with no &
# in the operator, are excused. Anything else (2>&1, 2>/dev/stdout, &>f, >&f, 3>f, a dup, a process substitution)
# sets ODD. grep writes its diagnostics to stderr (a usage text of several lines), so where fd 2 goes matters. An
# unquoted ( ) or backtick (a subshell, a command substitution, a process substitution) also sets ODD.
end_word() { # split_words' helper (its locals, by bash's dynamic scope): close the word being read
  if [ -n "$have" ]; then
    if [ -n "$redir" ]; then
      if [ -n "$rdup" ]; then ODD=1                                             # a dup (>&, <&, 2>&1): never
      elif [ "$rdir" = in ]; then [ "$rfd" = 0 ] || ODD=1                        # input: fd 0 only
      else [ "$w" = /dev/null ] && [ -z "$qd" ] || ODD=1                         # output (&> too): /dev/null only
      fi
      redir= rdup= rdir=
    else W+=("$w"); WG+=("$g"); fi
  fi
  w= have= g= qd=
}
split_words() {
  local t=$1 i ch q= w= have= g= redir= qd= rfd= amp= rdup= rdir=   # qd: a quote or escape made part of this word;
  # rfd: the fd redirected; rdup: the operator held a & (a dup); rdir: in or out
  W=(); WG=(); ODD=
  for ((i = 0; i < ${#t}; i++)); do
    ch=${t:i:1}
    if [ "$q" = "'" ]; then
      if [ "$ch" = "'" ]; then q=; else w+=$ch; fi; continue
    elif [ "$q" = '"' ]; then
      case "$ch" in
        '"') q= ;;
        \\) case "${t:i+1:1}" in [\"\\\$\`]) i=$((i + 1)); w+=${t:i:1} ;; *) w+=$ch ;; esac ;;
        *) w+=$ch ;;
      esac
      continue
    fi
    case "$ch" in
      "'"|'"') q=$ch; have=1; qd=1 ;;
      \\) i=$((i + 1)); w+=${t:i:1}; have=1; qd=1 ;;
      [[:space:]]) end_word ;;
      '$') case "${t:i+1:1}" in "'"|'"') ODD=1 ;; esac; w+=$ch; have=1 ;;
      [\<\>]) # 2>: a bare unquoted number before the operator is its fd and goes with it; '2'< is a file, then a <
              # (<( ) and >( ) reach the ( branch below: never excused.)
              if [ -n "$amp" ]; then rfd=1; amp=; [ "$ch" = '>' ] || ODD=1          # &> and &>>: output; &< is none
              elif [ -n "$w" ] && [ -z "$qd" ] && [[ $w != *[!0-9]* ]]; then rfd=$w; w= have= g= qd=
              else end_word; rfd=; fi
              if [ -z "$rfd" ]; then if [ "$ch" = '<' ]; then rfd=0; else rfd=1; fi; fi
              if [ "$ch" = '<' ]; then rdir=in; else rdir=out; fi
              while [[ ${t:i+1:1} == [\<\>\&\|] ]]; do                              # >>, >&, <<<, >| …
                i=$((i + 1))
                case "${t:i:1}" in
                  '&') rdup=1 ;;
                  '>') rdir=out ;;                                                 # <> opens for writing too
                esac
              done
              redir=1 ;;
      [\(\)\`]) ODD=1; w+=$ch; have=1 ;;
      '&') # &> is an operator wherever it stands, x&>f too: the word before it ends there
           if [ "${t:i+1:1}" = '>' ]; then end_word; amp=1; else w+=$ch; have=1; fi ;;
      [*?[]) w+=$ch; have=1; g=1 ;;
      '{') [ "${t:i-1:1}" = '$' ] || g=1; w+=$ch; have=1 ;;
      *) w+=$ch; have=1 ;;
    esac
  done
  # a quote still open at the end: the segment began or ended inside quoted text (a pattern holding `grep` or `|`
  # moves the shape's start or end there), so its words are not the grep's words. Never excused.
  [ -z "$q" ] || ODD=1
  end_word
}
# dir_ok VALUE: true when the directory action VALUE cannot be recurse. grep takes any unique prefix of read, recurse
# and skip (rec is recurse; r and re are refused as ambiguous), so only rea, read and s to skip pass.
dir_ok() { case "$1" in rea|read|s|sk|ski|skip) return 0 ;; *) return 1 ;; esac; }
bounded() {
  local w c ch n count= skip= i ODD pat= done= ops=0
  # |& puts stderr into the pipe after every redirection the grep names, so 2>/dev/null does not help
  case "${1##*|}" in '&'*) return 1 ;; esac
  local -a W WG; split_words "${1%|*}"              # the grep's own words: not the `| head -1` it feeds
  [ -z "$ODD" ] || return 1
  for ((i = 1; i < ${#W[@]}; i++)); do
    w=${W[i]}
    # an unquoted glob or brace can make several words of any of them, an option or its value as much as a file:
    # -e {x,-o} is -e x -o
    [ -z "${WG[i]}" ] || return 1
    case "$skip" in
      m) count=$w; skip=; continue ;;
      d) dir_ok "$w" || return 1; skip=; continue ;;
      p) pat=1; skip=; continue ;;
      1) skip=; continue ;;
    esac
    # an operand: the pattern (unless -e/-f gave one) or a file. More than one file is a line per file, and a glob
    # or brace can make more than one.
    case "$done$w" in
      1*|[!-]*|-|'') ops=$((ops + 1)); continue ;;
    esac
    case "$w" in
      --) done=1 ;;
      --*) n=${w#--}; n=${n%%=*}
           n=$(long_name "$n") || return 1
           case "$LONG_MANY" in *[[:space:]]"$n"[[:space:]]*) return 1 ;; esac
           if [ "$n" = max-count ]; then
             case "$w" in *=*) count=${w#*=} ;; *) skip=m ;; esac
           elif [ "$n" = directories ]; then
             case "$w" in *=*) dir_ok "${w#*=}" || return 1 ;; *) skip=d ;; esac
           elif [ "$n" = regexp ] || [ "$n" = file ]; then
             case "$w" in *=*) pat=1 ;; *) skip=p ;; esac
           else
             case "$w" in *=*) ;; *) case "$LONG_ARG" in *[[:space:]]"$n"[[:space:]]*) skip=1 ;; esac ;; esac
           fi ;;
      -?*) c=${w#-}
           while [ -n "$c" ]; do
             ch=${c:0:1}; c=${c:1}
             case "$ch" in
               [0-9oRrhzlLABCV]) return 1 ;;
               m) if [ -n "$c" ]; then count=$c; else skip=m; fi; break ;;
               d) if [ -n "$c" ]; then dir_ok "$c" || return 1; else skip=d; fi; break ;;
               [ef]) if [ -n "$c" ]; then pat=1; else skip=p; fi; break ;;
               [DX]) [ -n "$c" ] || skip=1; break ;;
             esac
           done ;;
    esac
  done
  [ -n "$pat" ] || ops=$((ops - 1))                 # without -e/-f the first operand is the pattern
  [ "$ops" -le 1 ] && [ "$count" = 1 ]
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
af=$(grep -m1 -1A200000 x "$f" | head -1)
ag=$(grep -m1 --after=200000 x "$f" | head -1)
ah=$(grep -m1 -n5 x "$f" | head -1)
ai=$(grep -m1 -e'x' -o "$f" | head -1)
aj=$(grep -m1 --only x "$f" | head -1)
ak=$(grep -m1 --c=3 x "$f" | head -1)
al=$(grep -m1 -V | head -1)
am=$(grep -m1 -m5 x "$f" | head -1)
an=$(grep --max=1 --null -H x "$f" | head -1)
ao=$(grep -m1 -e -o "$f" | head -1)
ap=$(grep -m1 -- -o "$f" | head -1)
aq=$(grep -m 1 -ni --regexp x "$f" | head -1)
ar=$(grep -m1 'a -o b' "$f" | head -1)
as=$(printf '%s\n' "$o" | grep -m1 '-o' x | head -1)
at=$(printf '%s\n' "$o" | grep -m1 "-m5" x | head -1)
au=$(grep -m1 -d recurse x "$d" | head -1)
av=$(grep -m1 --directories=recurse x "$d" | head -1)
aw=$(grep -m1 -drec x "$d" | head -1)
ax=$(grep -m1 --dir=rec x "$d" | head -1)
ay=$(grep -m1 -d skip x "$f" | head -1)
az=$(grep -m1 --directories=read x "$f" | head -1)
ba=$(printf '%s\n' "$o" | grep -m1 \-o x | head -1)
bb=$(printf '%s\n' "$o" | grep -m1 $'-o' x | head -1)
bc=$(grep -m5 x "$f" 2> -m1 | head -1)
bd=$(grep -m1 x "$a" "$b" | head -1)
be=$(grep -m1 x "$d"/*.log | head -1)
bf=$(grep -m1 x {a,b}.log | head -1)
bg=$(grep -m1 x "$f" 2>/dev/null | head -1)
bh=$(grep -m1 -e x -e y "$f" | head -1)
bi=$(grep -m1 -e x "$a" "$b" | head -1)
bj=$(grep -m1 x "${f}" | head -1)
bk=$(grep -m1 x <"$f" | head -1)
bl=$(grep -m1 -- -x "$f" | head -1)
bm=$(printf '%s\n' "$o" | grep -m1 -A 5 x | head -1)
bn=$(printf '%s\n' "$o" | grep -m1 -e {x,-o} | head -1)
bo=$(grep -m1 x '2'</dev/null b | head -1)
bp=$(grep -m1 x "$f" 2</dev/null | head -1)
bq=$(printf '%s\n' "$o" | grep -m1 -e{x,-o} | head -1)
br=$(grep -m1 -J x 2>/dev/stdout | head -1)
bs=$(grep -m1 --text=bad x "$f" 2>&1 | head -1)
bt=$(grep -m1 -o x "$f" 2>&1 | head -1)
bu=$(grep -m1 x "$f" >&/dev/stdout | head -1)
bv=$(grep -m1 x "$f" &>/dev/stdout | head -1)
bw=$(grep -m1 x "$f" 2>/dev/null >&2 | head -1)
bx=$(grep -m1 x "$f" &>/dev/null | head -1)
by=$(grep -m1 -J x 02>/dev/stdout | head -1)
bz=$(grep -m1 -J x&>/dev/stdout | head -1)
ca=$(grep -m1 -J x 2>&1>/dev/null | head -1)
cb=$(grep -m1 -J x 2>|/dev/stdout | head -1)
cc=$(grep -m1 -o x "$f" >|/dev/stdout | head -1)
cd=$(grep -m1 -J x |& head -1)
ce=$(grep -m1 -J x 2>/dev/null |& head -1)
cf=$(grep -m1 x "$f" 2>|/dev/null | head -1)
cg=$(grep -m1 '^' <(echo) <(echo) | head -1)
ch=$(grep -m1 x "$f" 2> >(cat) | head -1)
ci=$(grep -m1 x '2'>/dev/null b | head -1)
cj=$(grep -m1 x "$f" 2>/dev/null </dev/null | head -1)
ck=$(grep -m1 x `ls` | head -1)
cl=$(grep -m1 -o 'grep -m1 x' "$f" | head -1)
FX
got=$(hits "$TMP/fx.sh"); got=$(cut -d: -f2 <<<"$got" | tr '\n' ' ')
want="1 2 3 4 5 11 13 14 16 17 18 20 21 22 23 24 25 26 27 28 29 31 32 33 34 35 36 37 38 44 45 46 47 48 49 52 53 54 55 56 57 60 64 65 66 67 68 69 70 71 72 73 74 76 77 78 79 80 81 82 84 85 86 88 89 "
[ "$got" = "$want" ] && pass "fixture: the 65 unbounded or not provably bounded shapes are found (lines $want: no count, -m1 with -o, -m5, -m10, a quoted 'x -m1', -h over files, a marker with no reason, a later grep after a bounded one, -A/-C/-B/--context/-NUM context, -z, -l, a clustered -nA3; r3: -1A200000, --after=, -n5, -e'x' -o, --only, the ambiguous --c=3, -V, a later -m5; r4: a quoted '-o' and \"-m5\", -d recurse, --directories=recurse, -drec, --dir=rec, an escaped \\-o; r5: \$'-o', a redirection target -m1, two files, a glob, a brace, -e with two files, -A 5 over stdin; the quoted, escaped and \$'' options read stdin so no file count hides them; r6: -e {x,-o} and -e{x,-o} over stdin, a quoted '2' before < as a second file; #628 r1: stderr into the pipe by 2>/dev/stdout, 2>&1 (the shape now sees a & in a redirection), >&/dev/stdout, &>/dev/stdout; r2: 02>/dev/stdout, x&>/dev/stdout with no space; r3: 2>&1>/dev/null; r4: 2>|/dev/stdout, -o into >|/dev/stdout, |& head, 2>/dev/null |& head; r5: <(echo) <(echo), 2> >(cat); the redirection allowlist also refuses the safe but unproven 2</dev/null and >&2; '2'>/dev/null b is two files; a backtick; r6: a quoted pattern holding grep, which moves the shape's start inside it), the 24 others are not (-m1 -n -i, --max=1 --null, -e -o and -- -o as patterns, -m 1 with --regexp x, a quoted 'a -o b', -d skip, --directories=read; r5: 2>/dev/null, -e x -e y over one file, \${f}, <\"\$f\", -- -x; &>/dev/null; 2>|/dev/null; 2>/dev/null </dev/null)" \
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
