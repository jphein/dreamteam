#!/usr/bin/env python3
"""Mutation table for the dated per-host mute in scripts/watch-once.sh (perturb-watch-once-host-mute.sh, by hand).
usage: mutants-watch-once-host-mute.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)
One mutant per rule; each must turn tests/test-watch-once-host-mute.sh red."""
import sys

M = [
    ("H1-host-mute-never-consulted", '  host_muted_line "$line" && continue\n', ''),
    ("H2-expired-date-still-mutes", '[[ $2 < $TODAY ]] || HMUTED["$1"]=1', 'HMUTED["$1"]=1'),
    ("H3-any-host-muted", '    [ -n "${HMUTED[$h]:-}" ] || return 1\n', ''),
    ("H4-down-shape-anywhere-in-line", "HOST_DOWN_RE='^\\[squire\\]", "HOST_DOWN_RE='\\[squire\\]"),
    ("H5-squire-line-does-not-clear", '  [[ $1 == "[squire] "* ]] && host_clear "a squire line came through" "${!HMUTED[@]}"', '  :'),
    ("H6-file-not-rewritten-on-clear", '  [ -f "$hmute_file" ] || return 0\n', '  return 0\n'),
    ("H7-no-gap-check-at-a-down-line", '    if [ $((now - ${HDOWN[$h]:-$RUN_START})) -gt "$HOST_GAP" ]; then', '    if false; then'),
    ("H8-last-down-not-recorded", '    HDOWN["$h"]=$now\n', ''),
    ("H9-no-end-check", 'host_mute_end\nmuted_summary', 'muted_summary'),
    ("H10-loaded-in-every-mode", 'if [ "$mode" = sen ]; then\n  hm_env', 'if true; then\n  hm_env'),
    ("H11-env-ignored", '[[ $hw == *:* ]] && hmute_add', 'false && hmute_add'),
    ("H12-env-commas-not-split", 'hm_env=${hm_env//,/ }', 'hm_env=$hm_env'),
    ("H13-file-ignored", 'if [ -r "$hmute_file" ] && [ -f "$hmute_file" ]; then', 'if false; then'),
    ("H14-file-variable-ignored",
     'hmute_file="${SEN_WATCH_MUTED_HOSTS_FILE:-${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-host-muted}"',
     'hmute_file="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-host-muted"'),
    ("H15-date-shape-not-checked", '[[ $1 =~ $HOST_RE && $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 0', '[[ $1 =~ $HOST_RE ]] || return 0'),
    ("H16-muted-line-not-on-stderr", "    printf '%s (muted)\\n' \"$1\" >&2\n    return 0", "    return 0"),
    ("H17-no-host-summary", 'hmuted_summary\n[ "$said"', '[ "$said"'),
    ("H18-comments-dropped-on-rewrite", '    keep+=("$l")\n', '    [[ $l == \\#* ]] || keep+=("$l")\n'),
    ("H19-every-host-line-dropped", '[[ -n $first && $drop == *" $first "* ]] && continue', '[[ -n $first ]] && continue'),
    ("H20-rewrite-failure-silent", '    echo "watch-once: cannot rewrite $hmute_file; remove the line(s) for$drop by hand" >&2\n', ''),
    ("H21-end-check-ignores-last-down",
     '[ $((now - ${HDOWN[$h]:-$RUN_START})) -gt "$HOST_GAP" ] && gone+=', '[ $((now - RUN_START)) -gt "$HOST_GAP" ] && gone+='),
    ("H22-quiet-start-not-counted", '    if [ $((now - ${HDOWN[$h]:-$RUN_START}))', '    if [ $((now - ${HDOWN[$h]:-$now}))'),
    ("H23-cleared-host-stays-muted", "unset 'HMUTED[$h]'; ", ''),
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
