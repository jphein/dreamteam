#!/usr/bin/env python3
"""The mutants of tests/perturb-heavy-run-lead-host.sh: (name, old text, new text), each on scripts/heavy-run.sh.
list: a line per mutant. apply I SRC DST: DST = SRC with mutant I; exit 1 unless the old text is there exactly once."""
import sys

M = [
    ("L1-bar-gone", 'if [ "$nomut" = 1 ] && mutantrun "$@"; then', 'if false; then'),
    ("L2-default-empty", 'NOMUT=${HEAVY_RUN_NO_MUTANT_HOSTS-familiar}', 'NOMUT=${HEAVY_RUN_NO_MUTANT_HOSTS-}'),
    ("L3-empty-reads-default", 'NOMUT=${HEAVY_RUN_NO_MUTANT_HOSTS-familiar}', 'NOMUT=${HEAVY_RUN_NO_MUTANT_HOSTS:-familiar}'),
    ("L4-small-only", '[ "$NEXTSET" = 0 ] && [ "$HOST" != auto ]; then', '[ "$NEXTSET" = 0 ] && [ "$CLASS" = small ]; then'),
    ("L5-host-not-read", '[ -z "$HOST" ] || tgt=$(ident "$HOST"); nomut=0', 'nomut=0'),
    ("L6-first-host-only", '[ "$(ident "$h")" != "$tgt" ] || nomut=1; done', '[ "$(ident "$h")" != "$tgt" ] || nomut=1; break; done'),
    ("L7-name-perturb", "  'perturb'  ", "  'qqqq'  "),
    ("L8-name-mutant", "  'mutant'  ", "  'qqqq'  "),
    ("L9-name-breaks", "'breaks[a-z0-9_-]*\\.(sh|py)'", "'qqqq'"),
    ("L10-breaks-any-word", "'breaks[a-z0-9_-]*\\.(sh|py)'", "'breaks'"),
    ("L11-name-mut", "'mut(ate|s|p|job)?([0-9]+[a-z]?)?([-_][a-z0-9_-]*)?\\.(sh|py)'", "'qqqq'"),
    ("L12-mut-any-word", "'mut(ate|s|p|job)?([0-9]+[a-z]?)?([-_][a-z0-9_-]*)?\\.(sh|py)'", "'mut'"),
    ("L13-mut-no-digits", "job)?([0-9]+[a-z]?)?", "job)?"),
    ("L23-mut-no-job", "'mut(ate|s|p|job)?", "'mut(ate|s|p)?"),
    ("L24-mut-no-p", "'mut(ate|s|p|job)?", "'mut(ate|s|job)?"),
    ("L25-mut-no-ate", "'mut(ate|s|p|job)?", "'mut(s|p|job)?"),
    ("L26-name-pert", "'(^|[^a-z])pert[0-9]*\\.(sh|py)'", "'qqqq'"),
    ("L27-pert-no-edge", "'(^|[^a-z])pert", "'pert"),
    ("L28-mut-helper", "'(^|[^a-z0-9])mut[[:space:]]*\\(\\)'", "'qqqq'"),
    ("L29-wrapper-opened", "|time|no_live_hosts.sh)", "|time)"),
    ("L30-queue-refused", '[ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$HOST" != auto ]', '[ "$PROBE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$HOST" != auto ]'),
    ("L31-next-refused", '[ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$HOST" != auto ]', '[ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$HOST" != auto ]'),
    ("L14-who-not-read", "  printf '%s\\n' \"$WHO\" | mutnamed && return 0\n", ""),
    ("L15-unopened-passes", '''script=$(jobscript "$@") || { printf '%s\\n' "$@" | mutnamed; return; }''', 'script=$(jobscript "$@") || return 1'),
    ("L16-words-not-read", '''  for a in "$@"; do printf '%s\\n' "${a##*/}" | mutnamed && return 0; done\n''', ""),
    ("L17-suite-by-text", "  [[ ${script##*/} =~ ^test[-_] ]] && return 1\n", ""),
    ("L18-suite-names-count", '''n=$(sed -E 's/(^|[^A-Za-z0-9_.-])test[-_][A-Za-z0-9_.-]*/\\1/g' | grep''', "n=$(cat | grep"),
    ("L19-script-not-read", '''-- "$script" 2>/dev/null | mutnamed\n''', '''-- "$script" 2>/dev/null | false\n'''),
    ("L20-comments-count", '''  grep -vE '^[[:space:]]*#' -- "$script" 2>/dev/null | mutnamed''', '''  cat -- "$script" 2>/dev/null | mutnamed'''),
    ("L21-case-kept", 'grep -ciE -- "$MUTRE")\n  [[ ${n:-0}', 'grep -cE -- "$MUTRE")\n  [[ ${n:-0}'),
    ("L22-bad-entry-passes", 'hostlist HEAVY_RUN_NO_MUTANT_HOSTS "$NOMUT"; NL=("${HL[@]}")', 'NL=($NOMUT)'),
]


def main():
    if sys.argv[1:] == ["list"]:
        print("\n".join(n for n, _, _ in M))
        return 0
    _, verb, i, src, dst = sys.argv
    name, old, new = M[int(i)]
    s = open(src, encoding="utf-8").read()
    if verb != "apply" or s.count(old) != 1:
        print(f"{name}: old text found {s.count(old)} times")
        return 1
    open(dst, "w", encoding="utf-8").write(s.replace(old, new))
    return 0


sys.exit(main())
