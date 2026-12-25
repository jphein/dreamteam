#!/usr/bin/env python3
"""Mutation table for the dated per-host mute in scripts/watch-once.sh (perturb-watch-once-host-mute.sh, by hand).
usage: mutants-watch-once-host-mute.py list | apply IDX SRC DST   (exit 3 when an old text is not found exactly once)
One mutant per rule; each must turn tests/test-watch-once-host-mute.sh red. A mutant may carry a second (old, new) pair,
applied after the first: H31 moves one line, which takes two edits.
Equivalent (named, no mutant): dropping the date's SHAPE check in hm_valid: the exact round trip (`date -d D +%F` == D)
refuses every string the shape check refuses ("tomorrow", "2030-6-20"), so the shape check is the cheaper first guard only."""
import sys

M = [
    ("H1-host-mute-never-consulted", '  host_muted_line "$line" && continue\n', ''),
    ("H2-expired-date-still-mutes", '[[ $2 < $TODAY ]] || HMUTED["$1"]=$2', 'HMUTED["$1"]=$2'),
    ("H3-any-host-muted", '    [ -n "${HMUTED[$h]:-}" ] || return 1\n', ''),
    ("H4-down-shape-anywhere-in-line", "HOST_DOWN_RE='^\\[squire\\]", "HOST_DOWN_RE='\\[squire\\]"),
    ("H5-squire-line-does-not-clear", '  [[ $1 == "[squire] "* ]] && host_clear "another squire line came through" "${!HMUTED[@]}"', '  :'),
    ("H6-file-not-rewritten-on-clear", '  [ -e "$hmute_file" ] || [ -L "$hmute_file" ] || return 0\n', '  return 0\n'),
    ("H7-no-gap-check-at-a-down-line", '    if [ $((CLK_S - ${HDOWN[$h]:-$RUN_START})) -gt "$HOST_GAP" ]; then', '    if false; then'),
    ("H8-last-down-not-recorded", '    HDOWN["$h"]=$CLK_S\n', ''),
    ("H9-no-end-check", 'host_mute_end\nmuted_summary', 'muted_summary'),
    ("H10-loaded-in-every-mode", 'if [ "$mode" = sen ] && [ -n "$TODAY" ]; then\n  hm_env', 'if [ -n "$TODAY" ]; then\n  hm_env'),
    ("H11-env-ignored", '[[ $hw == *:* ]] && hm_valid', 'false && hm_valid'),
    ("H12-env-commas-not-split", 'hm_env=${hm_env//,/ }', 'hm_env=$hm_env'),
    ("H13-file-ignored", 'if [ -r "$hmute_file" ] && [ -f "$hmute_file" ]; then', 'if false; then'),
    ("H14-file-variable-ignored",
     'hmute_file="${SEN_WATCH_MUTED_HOSTS_FILE:-${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-host-muted}"',
     'hmute_file="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}/watch-once-host-muted"'),
    ("H16-muted-line-not-on-stderr", "    printf '%s (muted)\\n' \"$1\" >&2\n    return 0", "    return 0"),
    ("H17-no-host-summary", 'hmuted_summary\n[ "$said"', '[ "$said"'),
    ("H18-comments-dropped-on-rewrite", '    HM_KEEP+=("$l")\n', '    [[ $l == \\#* ]] || HM_KEEP+=("$l")\n'),
    ("H19-every-host-record-dropped", 'hm_parse "$l" && [[ $1 == *" $PH "* ]] && continue', 'hm_parse "$l" && continue'),
    ("H20-rewrite-failure-silent", '  [ "$ok" = 1 ] || echo "watch-once: cannot rewrite', '  [ "$ok" = 1 ] || true "watch-once: cannot rewrite'),
    ("H21-end-check-ignores-last-down",
     '[ $((CLK_S - ${HDOWN[$h]:-$RUN_START})) -gt "$HOST_GAP" ] && gone+=', '[ $((CLK_S - RUN_START)) -gt "$HOST_GAP" ] && gone+='),
    ("H22-quiet-start-not-counted", '    if [ $((CLK_S - ${HDOWN[$h]:-$RUN_START}))', '    if [ $((CLK_S - ${HDOWN[$h]:-$CLK_S}))'),
    ("H23-cleared-host-stays-muted", "unset 'HMUTED[$h]'; drop=", 'drop='),
    # --- xreview #678 r1 ---
    ("H24-expiry-only-at-load", '    if [[ -z $CLK_D || ${HMUTED[$h]} < $CLK_D ]]; then', '    if false; then'),
    ("H25-no-calendar-round-trip", '  [ "$(date -d "$2" +%F 2>/dev/null)" = "$2" ]\n}', '  true\n}'),
    ("H26-env-not-validated", '[[ $hw == *:* ]] && hm_valid "${hw%%:*}" "${hw#*:}" && hmute_add', '[[ $hw == *:* ]] && hmute_add'),
    ("H27-file-records-not-validated", '  hm_valid "$a" "$b" || return 1\n  PH=$a', '  PH=$a'),
    ("H28-last-date-wins", '  [[ -n ${HMUTED[$1]:-} && ! ${HMUTED[$1]} < $2 ]] && return 0\n', ''),
    ("H29-temp-not-exclusive", 'if tmp=$(mktemp -- "$hmute_file.XXXXXX" 2>/dev/null); then', 'if tmp="$hmute_file.tmp.$$"; then'),
    ("H30-no-lock", '  if ! { exec {lk}<"$dir"; } 2>/dev/null || ! flock -w "$HOST_LOCK_SECS" "$lk"; then',
     '  if ! { exec {lk}<"$dir"; } 2>/dev/null; then'),
    ("H31-read-before-the-lock", '  hm_keep_lines "$drop"   # re-read under the lock: a record added meanwhile is kept\n', '',
     '  if ! { exec {lk}<"$dir"; }', '  hm_keep_lines "$drop"\n  if ! { exec {lk}<"$dir"; }'),
    ("H32-symlinked-file-rewritten", '  if [ -L "$hmute_file" ] || [ -L "$dir" ]; then', '  if [ -L "$dir" ]; then'),
    ("H33-symlinked-dir-rewritten", '  if [ -L "$hmute_file" ] || [ -L "$dir" ]; then', '  if [ -L "$hmute_file" ]; then'),
    ("H34-words-after-the-date-understood", '[[ -n $a && $a != \\#* && ( -z $c || $c == \\#* ) ]] || return 1',
     '[[ -n $a && $a != \\#* ]] || return 1'),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for m in M:
            print(m[0])
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    m = M[i]
    s = open(src).read()
    for old, new in zip(m[1::2], m[2::2]):
        if s.count(old) != 1:
            print(f"{m[0]}: old text found {s.count(old)} times")
            sys.exit(3)
        s = s.replace(old, new)
    open(dst, "w").write(s)
