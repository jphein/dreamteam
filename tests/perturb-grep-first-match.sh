#!/bin/bash
# By hand, not under run.sh: one mutant per rule of tests/test-grep-first-match.sh (Flow 1bc19222, Flow 76d7fdfa). Each
# must turn the lint red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing (said, and
# counted apart). The tree (tests/ and scripts/) is copied, so a mutant may put a real line back in either.
#   ONLY='<regex>' runs the mutants whose label matches (a part, for a --small slot).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-gfm.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0
fresh() { rm -rf -- "${W:?}/t"; mkdir -p "$W/t"; cp -a "$ROOT/tests" "$ROOT/scripts" "$W/t/"; }
mutate() { # name, file under the root, from, to
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  fresh
  python3 -I - "$W/t/$2" "$3" "$4" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
P
  out=$(bash "$W/t/tests/test-grep-first-match.sh" 2>&1 | tail -n 1)
  case "$out" in *", 0 failed"*) echo "STILL GREEN: $1"; green=$((green+1)) ;; *) echo "red ($out): $1"; red=$((red+1)) ;; esac
}
fresh
base=$(bash "$W/t/tests/test-grep-first-match.sh" 2>&1 | tail -n 1)
case "$base" in *", 0 failed"*) echo "baseline green: $base" ;; *) echo "BASELINE RED: $base"; exit 2 ;; esac
G=tests/test-grep-first-match.sh
mutate "pgrep counts as grep"              "$G" 'SHAPE = re.compile(r"(?<![\w\-\\/])' 'SHAPE = re.compile(r"(?<![\-\\/])'
mutate "comments are not cut"              "$G" '        if c == "#" and word_start:' '        if False:'
mutate "a marker needs no reason"          "$G" 'MARK = re.compile(r"# grep-head-ok: \S")' 'MARK = re.compile(r"# grep-head-ok:")'
mutate "backslash-newline leaves a space"  "$G" $'                i += 2; line += 1\n                continue\n            put(text[i:i + 2])' $'                put(" "); i += 2; line += 1\n                continue\n            put(text[i:i + 2])'
mutate "a pipe at the end does not carry"  "$G" '            if stack or CARRY.search(ops):' '            if stack:'
mutate "|& at the end does not carry"      "$G" 'CARRY = re.compile(r"(?:\||\|&|&&)$")' 'CARRY = re.compile(r"(?:\||&&)$")'
mutate "a comment's backslash carries"     "$G" '            coms.append(text[i:j]); i = j' '            coms.append(text[i:j]); i = j + 1 if text[i:j].endswith(chr(92)) else j'
mutate "a marker in quoted text counts"    "$G" '        if m and not any(MARK.search(c) for c in coms):' '        if m and not MARK.search(code) and not any(MARK.search(c) for c in coms):'
mutate "\$# starts a comment"              "$G" '        elif c in ";|&()<>":' '        elif c in ";|&()<>$":'
mutate "a # after a closing quote is a comment" "$G" $'# single quotes: everything literal up to the next \'\n            put(c); i += 1; line += c == "\\n"\n            if c == "\'":\n                stack.pop()' $'# single quotes: everything literal up to the next \'\n            put(c); i += 1; line += c == "\\n"\n            if c == "\'":\n                stack.pop(); word_start = True'
mutate "an escaped space ends a word"      "$G" $'            put(text[i:i + 2]); i += 2; line += text[i - 1] == "\\n"\n            word_start, ops = False, ""' $'            put(text[i:i + 2]); i += 2; line += text[i - 1] == "\\n"\n            word_start, ops = text[i - 1] in " \\t", ""'
mutate "a quote ends at its line"          "$G" $'# single quotes: everything literal up to the next \'\n            put(c); i += 1; line += c == "\\n"\n            if c == "\'":\n                stack.pop()' $'# single quotes: everything literal up to the next \'\n            put(c); i += 1; line += c == "\\n"\n            if c in "\'\\n":\n                stack.pop(); word_start = c == "\\n"'
mutate "heredoc bodies are not split off"  "$G" $'            m = HEREDOC.match(text, i)\n            if m:' $'            m = None\n            if m:'
mutate "heredoc bodies are not linted"     "$G" '                out.extend(commands("\n".join(body), body_start)[0])' '                pass'
mutate "\"\$( … )\" does not nest"          "$G" $'stack.append((\'"${\', line)); put("${"); i += 2\n                continue\n            if text.startswith("$(", i):' $'stack.append((\'"${\', line)); put("${"); i += 2\n                continue\n            if False:'
mutate "\$'…' is a plain quote"            "$G" '        elif text.startswith("$'"'"'", i):' '        elif False:'
mutate "the self skip is by basename"      "$G" '    if self_path and os.path.abspath(path) == self_path:' '    if path.rsplit("/", 1)[-1] == "test-grep-first-match.sh":'
mutate "an open quote at the end passes"   "$G" $'    if open_ctx:\n        print(' $'    if False:\n        print('
mutate "Python is lexed as shell"          "$G" $'def python_file(path, text):\n' $'def python_file(path, text):\n    return False\n'
mutate "symlinks in scripts/ not followed" "$G" 'find -L "$r/scripts"' 'find "$r/scripts"'
mutate "symlinks in tests/ not followed"   "$G" 'find -L "$r/tests"' 'find "$r/tests"'
mutate "a failed lint is a pass"           "$G" '"${A[@]}") || return 4' '"${A[@]}")'
mutate "a failed listing is a pass"        "$G" '| sort -z > "$TMP/list" || return 3' '| sort -z > "$TMP/list"'
mutate "the end of \$( … ) starts a word"   "$G" $'            if stack.pop()[0] == "$(":     # the end of a substitution is part of a word ($(x)#y is one word)\n                put(c); i += 1; word_start, ops = False, ""\n                continue' $'            stack.pop()'
mutate "names are newline-delimited"       "$G" $'  { find -L "$r/scripts" -type f ! -name \'*.pyc\' -print0 && find -L "$r/tests" -maxdepth 1 -type f -name \'*.sh\' -print0; } \\\n    | sort -z > "$TMP/list" || return 3\n  mapfile -d \'\' -t A < "$TMP/list"' $'  { find -L "$r/scripts" -type f ! -name \'*.pyc\' && find -L "$r/tests" -maxdepth 1 -type f -name \'*.sh\'; } \\\n    | sort > "$TMP/list" || return 3\n  mapfile -t A < "$TMP/list"'
mutate "a newline in a name is reported raw" "$G" '    shown = path.replace("\\", "\\\\").replace("\n", "\\n")' '    shown = path'
mutate "backticks are not tracked"         "$G" '        if c == "`":                       # a backtick substitution opens' '        if False:                       # a backtick substitution opens'
mutate "backticks in \"…\" are not tracked"  "$G" $'            if c == "`":\n                stack.append(("`", line)); put(c); i += 1; word_start, ops = True, ""' $'            if False:\n                stack.append(("`", line)); put(c); i += 1; word_start, ops = True, ""'
mutate "a ) closes a backtick"             "$G" '        elif c == ")" and top in CODE:' '        elif c == ")" and stack:'
mutate "a link to the suite is skipped"    "$G" '    if self_path and os.path.abspath(path) == self_path:' '    if self_path and os.path.realpath(path) == os.path.realpath(self_path):'
mutate "head -12 counts as head -1"        "$G" $'0*1)(?=[\\s|;&)}`\\"\']|$)"' $'0*1)(?=[0-9\\s|;&)}`\\"\']|$)"'
mutate "|& is not a pipe into head"        "$G" 'grep(?=\s).*\|&?" + PREFIX' 'grep(?=\s).*\|" + PREFIX'   # repointed #647 r4
mutate "head -n1 (no space) is missed"     "$G" '-(?:n\s*\+?0*1|0*1)' '-(?:n\s+\+?0*1|0*1)'
mutate "a grep bounded by -m1 is excused"  "$G" '        m = SHAPE.search(REDIR.sub(lambda r: " " * len(r.group()), code))' '        m = None if re.search(r"grep -m1\b", code) else SHAPE.search(REDIR.sub(lambda r: " " * len(r.group()), code))'
mutate "\${ … } is not a context"          "$G" $'        elif text.startswith("${", i):\n            stack.append(("${", line))' $'        elif False:\n            stack.append(("${", line))'
mutate "\"\${ … }\" is not a context"        "$G" $'            if text.startswith("${", i):\n                stack.append((\'"${\', line))' $'            if False:\n                stack.append((\'"${\', line))'
mutate "a ( group ends at its newline"     "$G" '        elif c == "(":                     # a subshell or group' '        elif c == "(" and stack:                     # a subshell or group'
mutate "a { group ends at its newline"     "$G" '        elif c == "{" and word_start and' '        elif False and c == "{" and word_start and'
mutate "a function body is a group"        "$G" ' and not FUNC.search("".join(code)):' ':'
mutate "command/env before head missed"    "$G" '|\{|\(|command(?:\s+-p)?(?=\s)|env(?=\s)))*"' '|\{|\())*"'
mutate "! { ( before head missed"          "$G" 'r"(?:\s*(?:!|\{|\(|command' 'r"(?:\s*(?:command'
mutate "a redirection is not blanked"      "$G" '        m = SHAPE.search(REDIR.sub(lambda r: " " * len(r.group()), code))' '        m = SHAPE.search(code)'
mutate "options after head missed"         "$G" 'OPTS = r"(?:\s+(?:-[qvz]+' 'OPTS = r"(?:\s+(?:-[QQ]+'
mutate "-q after head missed"              "$G" 'OPTS = r"(?:\s+(?:-[qvz]+' 'OPTS = r"(?:\s+(?:-[vz]+'   # #638 r4: one per promised option
mutate "-v after head missed"              "$G" 'OPTS = r"(?:\s+(?:-[qvz]+' 'OPTS = r"(?:\s+(?:-[qz]+'
mutate "-z after head missed"              "$G" 'OPTS = r"(?:\s+(?:-[qvz]+' 'OPTS = r"(?:\s+(?:-[qv]+'
mutate "--quiet after head missed"         "$G" '|--quiet|--silent' '|--silent'
mutate "--silent after head missed"        "$G" '|--silent|' '|'
mutate "--verbose after head missed"       "$G" '|--verbose|' '|'
mutate "--zero-terminated after head missed" "$G" '|--zero-terminated))' '))'
mutate "a redirection is padded, not blanked" "$G" 'REDIR.sub(lambda r: " " * len(r.group()), code)' 'REDIR.sub(lambda r: " " * (len(r.group()) + 1), code)'   # #638 r4
mutate "a redirection is cut, not blanked" "$G" 'REDIR.sub(lambda r: " " * len(r.group()), code)' 'REDIR.sub(" ", code)'
mutate "&> and &>> are not redirections"  "$G" '(?:&>>?|>&|<&|' '(?:>&|<&|'   # repointed: r2 rewrote REDIR
mutate "brace descriptors are not recognized" "$G" '(?:\{[A-Za-z_][A-Za-z0-9_]*\}|[0-9]+))?' '(?:[0-9]+))?'   # repointed: r2 rewrote REDIR
mutate ">| is not a redirection"          "$G" '|>\|?(?!\()|' '|>(?!\()|'
mutate "a double-quoted target is cut"   "$G" '\s*(?:"(?:[^"\\$`]|\\.|\$\{?\w+\}?)*"|' '\s*(?:'
mutate "-n 01 / -n +1 missed"              "$G" 'n\s*\+?0*1|0*1)' 'n\s*1|0*1)'
mutate "bare -01 missed"                "$G" '-(?:n\s*\+?0*1|0*1)' '-(?:n\s*\+?0*1|1)'   # #638 r5
mutate "&& does not carry a line"       "$G" 'CARRY = re.compile(r"(?:\||\|&|&&)$")' 'CARRY = re.compile(r"(?:\||\|&)$")'   # #638 r6
mutate "a double-quoted head counts"     "$G" 'PREFIX + r"\s*head" + OPTS' 'PREFIX + r'"'"'\s*"?head"?'"'"' + OPTS'   # #638 r6
mutate "env's long options take no operand" "$G" '        if a in ("--unset", "--chdir"):' '        if False:'   # #638 r6
mutate "N<&M is not a redirection"        "$G" '|>&|<&|<>|' '|>&|<>|'   # #643 r1
mutate "<> is not a redirection"          "$G" '|<&|<>|>>|' '|<&|>>|'   # #647 r1
mutate "an attached env -S is not split"  "$G" '                if c == "S":' '                if False:'   # #647 r1
mutate "--split-string= is not split"     "$G" '        if a.startswith("--split-string="):' '        if False:'   # #647 r2
# no mutant for `if a == "--split-string":` dropped (#647 r2): the generic "--" skip then steps over the same one word
# and scanning goes on from the next, exactly as the branch's restart does, so no input can tell them apart; the
# synthetic scripts/envss2 still pins the behaviour
mutate "an attached -C operand skips a word" "$G" 'step = 1 if a[j + 1:] else 2' 'step = 2'   # #647 r3
mutate "NAME=VALUE is the program"         "$G" '        if "=" in a:' '        if False:'   # #647 r3
mutate "a nested \${ is not held"           "$G" $'            if text.startswith("${", i):\n                stack.append((top, line));' $'            if False:\n                stack.append((top, line));'   # #647 r3
# no mutant for a quote guard on the grep word (#647 r4): a grep word needs whitespace after it, so 'grep' and
# "grep" never match and the old guard was dead code, removed; the mutant below sees both fixture lines
mutate "grep ends at any word boundary"    "$G" 'grep(?=\s).*\|&?' 'grep\b.*\|&?'   # #647 r4 defect
mutate "env -S keeps a quoted word"        "$G" '(env_command(rest) or "").strip("\"'"'"'")' '(env_command(rest) or "")'   # #647 r4 defect
mutate "no listing floor"                "$G" '  [ "$nsh" -ge "$fsh" ] && [ "$nts" -ge "$fts" ] || return 5' '  :'   # #647 r3
mutate "u or C only first in a cluster"   "$G" '                if c in "uC":' '                if c in "uC" and j == 1:'   # #647 r2
mutate "--lines missed"                    "$G" '|--lines(?:=|\s+)\+?0*1)' ')'
mutate "a .py name wins over the shebang"  "$G" $'    m = re.match(r"#!\\s*(\\S+)([^\\n]*)", text)\n    if m:' $'    m = re.match(r"#!\\s*(\\S+)([^\\n]*)", text)\n    if m and not path.endswith(".py"):'
mutate "python anywhere in the shebang"    "$G" '        return re.fullmatch(r"python[0-9.]*", prog) is not None' '        return "python" in m.group(0)'
mutate "env options are not skipped"       "$G" '            prog = os.path.basename((env_command(rest) or "").strip("\"'"'"'"))   # env -S "python3": a quoted word' '            rest = [a for a in rest if not a.startswith("-") and "=" not in a]; prog = os.path.basename(rest[0]) if rest else ""'   # repointed #647 r4
mutate "env -u / -C take no operand"       "$G" '                if c in "uC":' '                if False:'
mutate "a hit is at its command's start"   "$G" '            hits.append(max(ln for k, ln in at if k <= m.start()))' '            hits.append(at[0][1])'
mutate "the boundary widened (a path, \\head)" "$G" 'PREFIX + r"\s*head" + OPTS' 'PREFIX + r"\s*(?:/usr/bin/|\\)?head" + OPTS'
mutate "one real line back in tests/"      tests/test-prune-nights.sh '"$T/gh.calls" | sed -n 1p)' '"$T/gh.calls" | head -n 1)'   # grep-head-ok: a mutant's to-text
# #638 r1: a $( ) or escaped redirection target, the excluded grep names, a count that runs on, a wrapper glued to head
mutate "a \$( ) target is blanked"        "$G" '"(?:[^"\\$`]|\\.|\$\{?\w+\}?)*"' '"[^"]*"'
mutate "an escape ends an unquoted target" "$G" '|(?:\\.|\$\{?\w+\}?|[^' '|(?:\$\{?\w+\}?|[^'
mutate "a wrapper needs no space"        "$G" 'command(?:\s+-p)?(?=\s)|env(?=\s)' 'command(?:\s+-p)?|env'
mutate "a count may run on"              "$G" $'(?=[\\s|;&)}`\\"\']|$)"' '(?![0-9])"'
mutate "\\grep and /usr/bin/grep count"  "$G" 'SHAPE = re.compile(r"(?<![\w\-\\/])' 'SHAPE = re.compile(r"(?<![\w\-])'
mutate "a descriptor inside a word"      "$G" '(?:(?<![^\s|;&()])(?:\{' '(?:(?:\{'
mutate "command -p needs no space"       "$G" 'command(?:\s+-p)?(?=\s)|env(?=\s)' 'command(?=\s)(?:\s+-p)?|env(?=\s)'
mutate "one real line back in scripts/"    scripts/friction-row.sh '"$W/rows" | sed -n 1p || true)' '"$W/rows" | head -1 || true)'   # grep-head-ok: a mutant's to-text
echo "---"
echo "$red red, $green still green, $na not applied"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ]
