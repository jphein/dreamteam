#!/usr/bin/env python3
"""Mutation table for --mutant-tree in scripts/heavy-run.sh (perturb-heavy-run-mutant-tree.sh).
usage: mutants-heavy-run-mutant-tree.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

M = [
    ("T1-bar-lifted-without-admission", 'if [ -n "$MTREE" ] && [ "$PROBE" = 0 ]; then mtree_admit "$@" || exit 22; fi', ':'),
    ("T2-bar-ignores-tree", '[ "$ongate" = 1 ] && [ -z "$MTREE" ] && perturbish "$@"', '[ "$ongate" = 1 ] && perturbish "$@"'),
    ("T3-nonempty-accepted", '[ -z "$(ls -A -- "$MT" 2>/dev/null)" ] ||', 'true ||'),
    ("T4-link-accepted", 'if [ -L "$MT" ]; then echo', 'if false; then echo'),
    ("T5-outside-accepted", 'case "$parent/" in "$TK/"*) ;; *) echo', 'case "$parent/" in *) ;; "$TK/"*) echo'),
    ("T6-dot-accepted", '|| "$MTREE" == "." ]]; then', ']]; then'),
    ("T7-git-tree-accepted", 'if [ -e "$d/.git" ]; then echo', 'if false; then echo'),
    ("T8-script-anywhere", 'case "$rs" in "$TK"/*) ;; *) echo', 'case "$rs" in *) ;; "$TK"/*) echo'),
    ("T9-abs-paths-unchecked", '  mtree_paths "$text" || { MT=""; return 1; }', '  true'),
    ("T10-dotdot-unchecked", "if grep -qE '(^|[/[:space:]", "if false && grep -qE '(^|[/[:space:]"),
    ("T11-tilde-unchecked", """if grep -qE '(^|[[:space:]"'"'"'=(<>|;&`:])~' <<<"$t"; then""", 'if false; then'),
    ("T12-tmp-allowed", '/etc/*|/opt/*) return 0 ;;', '/etc/*|/opt/*|/tmp/*) return 0 ;;'),
    # no mutant for the O_EXCL claim: a held tree is already not empty, so the claim only decides a race of two admissions
    ("T14-home-real", '"HOME=$mh"', '"HOME=$RH"'),
    ("T15-heavy-run-vars-kept", 'for v in ${!HEAVY_RUN_@}; do mtenv+=(-u "$v"); done', ':'),
    ("T16-tree-not-removed", 'chmod -R u+w -- "$MT" 2>/dev/null; rm -rf -- "$MT" ;;', ': ;;'),
    ("T17-host-drops-flag", '[ -z "$MTREE" ] || run="$run --mutant-tree $(q "$MTREE")"', ':'),
    ("T18-detach-drops-flag", '[ -z "$MTREE" ] || AGAIN+=(--mutant-tree "$MTREE")', ':'),
    ("T19-probe-takes-tree", '[ -z "$MTREE" ] || { [ "${PROBE:-0}" = 0 ]', '[ -z "$MTREE" ] || true || { [ "${PROBE:-0}" = 0 ]'),
    ("T20-tmpdir-outside", '"LANE_TMP_BASE=$mh/.cache/hr"', '"LANE_TMP_BASE=$RH/.cache/hr"'),
    ("T21-git-config-real", '"GIT_CONFIG_GLOBAL=$mh/.gitconfig"', '"GIT_CONFIG_UNUSED=$mh/.gitconfig"'),
    # 768 r1 row 1: no /proc path, and /dev/fd/N only alone
    ("T22-proc-allowed", '/proc|/proc/*) echo "heavy-run: --mutant-tree: the job names /proc', '/proc/nonexistent-x) echo "heavy-run: --mutant-tree: the job names /proc'),
    ("T23-devfd-dir-allowed", "[[ $p =~ ^/dev/fd/[0-9]{1,4}$ ]] && continue", "[[ $p =~ ^/dev/fd/[0-9]{1,4} ]] && continue"),
    # 768 r1 row 2: the real HOME's tools are never a name the job may write; mise's global config is the tree's copy
    ("T24-home-tools-allowed", '/dev/stderr|/dev/tty) continue ;;', '/dev/stderr|/dev/tty|"$RH"/.local/bin/*|"$RH"/.cargo/bin/*|"$RH"/.local/share/mise/shims/*) continue ;;'),
    ("T25-mise-config-real", '"MISE_CONFIG_DIR=$mh/.config/mise"', '"MISE_CONFIG_DIR=$RH/.config/mise"'),
    ("T26-mise-config-not-copied", 'cp -rL -- "$RH/.config/mise/." "$mh/.config/mise/"', 'true'),
    ("T27-auto-install-on", '"MISE_AUTO_INSTALL=0" ', ''),
    ("T28-global-config-kept", '-u MISE_GLOBAL_CONFIG_FILE ', ''),
    # 768 r1 row 6: the cleanup never goes through a link (the review's O1)
    ("T29-cleanup-follows-link", '[ -n "$MT" ] && [ -d "$MT" ] && [ ! -L "$MT" ] || return 0', '[ -n "$MT" ] || return 0'),
    # 768 r2 row 1: mise looks for config no higher than the ticket dir
    ("T30-mise-ceiling-dropped", '"MISE_CEILING_PATHS=$TK" ', ''),
    # 768 r2 row 2: words the shell takes apart are refused outright
    ("T31-backslash-allowed", "if grep -qE '\\\\.' <<<\"$t\"; then", 'if false; then'),
    ("T32-brace-allowed", "| grep -qvxE '[{}]'; then", '| grep -qvxE ".*"; then'),
    ("T33-glued-option-allowed", "-+[A-Za-z0-9_-]*=?/[^[:space:]", "-+[A-Za-z0-9_-]*=?/[^[:print:][:space:]"),
    # 768 r2 row 3: a read-only tool path only where this user can write neither it nor a directory up to its root
    ("T34-writable-ro-allowed", '      if mt_writable "$p"; then', '      if false; then'),
    ("T35-new-name-not-walked", 'mt_ro "$p" && [ "$p" != / ] || return 1', 'return 1'),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for n, _, _ in M:
            print(n)
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    n, old, new = M[i]
    s = open(src).read()
    if s.count(old) != 1:
        print(f"{n}: old text found {s.count(old)} times")
        sys.exit(3)
    open(dst, "w").write(s.replace(old, new))
