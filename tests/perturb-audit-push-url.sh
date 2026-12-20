#!/usr/bin/env bash
# perturb-audit-push-url.sh: tests/test-audit-push-url.sh must be able to go red. Each mutant edits a COPY of
# scripts/audit-push-url-check.sh (one at a time); a mutant whose text is not found exactly once FAILS this runner.
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d "${TMPDIR:-/tmp}/perturb-audit-push.XXXXXX"); trap 'rm -rf -- "${W:?}"' EXIT
F=scripts/audit-push-url-check.sh; bad=0; n=0
copy() { rm -rf "$W/c"; mkdir -p "$W/c/scripts/lib" "$W/c/tests"; cp "$R/$F" "$W/c/$F"; cp "$R/scripts/lib/check-line.sh" "$W/c/scripts/lib/"
         cp "$R/tests/test-audit-push-url.sh" "$W/c/tests/"; }
run() { (cd "$W/c" && bash tests/test-audit-push-url.sh) > "$W/out" 2>&1; }
copy; if run; then echo "  ok: the unchanged copy passes"; else echo "  FAIL: the unchanged copy fails"; bad=1; fi
mut() {   # mut NAME OLD NEW
  n=$((n + 1)); copy
  OLD=$2 NEW=$3 python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$W/c/$F"
  case $? in
    0) if run; then echo "  FAIL: $1 survives"; bad=1; else echo "  ok: $1 is caught ($(grep -m1 'FAIL:' "$W/out" | sed 's/^ *//' | cut -c1-90))"; fi ;;
    *) echo "  FAIL: $1 NOT APPLIED (text not found exactly once)"; bad=1 ;;
  esac
}
mut "the pushurl not read (url only)"   'remote get-url --push --all "$rem"'  'remote get-url --all "$rem"'
mut "unknown visibility taken as private" 'case "$v" in private|internal) continue ;;' 'case "$v" in private|internal|"") continue ;;'
mut "the AUDIT marker dropped"           '[ -n "$refs" ] || [ -e "$gd/AUDIT" ] || [ -e "$cd_/AUDIT" ] || continue' '[ -n "$refs" ] || continue'
mut "the branch prefixes dropped"        "for-each-ref --format='%(refname)' refs/heads/audit/ refs/heads/security-audit/" "for-each-ref --format='%(refname)' refs/heads/no-such-prefix/"
mut "security-audit/ not counted"        ' refs/heads/audit/ refs/heads/security-audit/' ' refs/heads/audit/'
mut "DISABLED not honoured"              '        case "$u" in DISABLED*) continue ;; esac' '        :'
mut "a non-GitHub host taken as safe"    '        elif is_local "$u"; then' '        elif true; then'
mut "a missing root taken as zero"       '[ -d "$r" ] && [ -r "$r" ] && [ -x "$r" ] || { check_line' '[ -d "$r" ] || continue; true || { check_line'
mut "the clone not named"                'names+=("${d##*/} ($found)")' 'names+=("a clone")'
mut "a worktree counted as a second clone" '[ -z "${CLONE_SEEN[$cd_]+x}" ] || continue' ':'
mut "a failed visibility read not retried" '[ -n "$v" ] || { sleep "${DREAMTEAM_AUDIT_RETRY_S:-2}"; v=$(vis_once "$1"); }' ':'
mut "visibility asked again for every remote" '    VIS_SEEN[$1]=$v' '    :'
mut "an unreadable repository not listed" "  n_unread=\$((n_unread + 1)); printf '%s\\t-\\t-\\tunreadable\\n' \"\$1\" >> \"\$tmp\"" '  n_unread=$((n_unread + 1))'
mut "an unreadable repository taken as ok" 'elif [ "$n_unread" -gt 0 ]; then' 'elif false; then'
echo "perturb-audit-push-url: $n mutants, problems=$bad"
exit "$bad"
