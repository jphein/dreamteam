#!/usr/bin/env python3
"""Mutation table for the dated per-host mute in scripts/watch-once.sh (perturb-watch-once-host-mute.sh, by hand).
usage: mutants-watch-once-host-mute.py list | apply IDX SRC DST   (exit 3 when an old text is not found exactly once)
One mutant per rule; each must turn tests/test-watch-once-host-mute.sh red. A mutant may carry a second (old, new) pair,
applied after the first: H31 moves one read, which takes two edits.
H15 (xreview #678 r2): the shape check is NOT equivalent to the round trip over every date implementation: this host's
GNU date writes an expanded year with a sign (+99999-01-01), so the round trip refuses 99999-01-01 by itself here, but a
date that writes it unsigned would pass it; case 53 stands one in with a PATH stub, so only the shape check refuses it.
H2 asserts the LOAD-time expiry through what only that guard controls: an expired record is never loaded, so its down
line alerts with no "expired" note (5, 18) and a drop leaves the record in the file (36).
Attribution (xreview #678 r3): a kill is not always the named destruction. H32 drops the file check of hm_link_refused,
but hm_keep_lines refuses a link by itself, so no rewrite goes through the link: case 37 kills it on the missing
"symlink" diagnostic, and so does case 43 (named "-diagnostic" for that). H35 drops the check under the lock: case 43 (a swapped FILE) dies
on its diagnostic for the same reason; case 44 (a swapped DIRECTORY) is the rewrite only that check stops. H49 drops
BOTH file refusals, so a rewrite through a symlinked file really happens, and cases 37 and 43 kill it on bytes (the link
replaced). H30 (no lock) also fails the handshakes of 41, 43 and 44 (no waiter in that run's own tree)."""
import sys

M = [
    ("H1-host-mute-never-consulted", '  host_muted_line "$line" && continue\n', ''),
    ("H2-expired-record-loaded", '[[ $2 < $TODAY ]] || HMUTED["$1"]=$2', 'HMUTED["$1"]=$2'),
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
    ("H15-no-date-shape-check", '[[ $1 =~ $HOST_RE && $2 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1',
     '[[ $1 =~ $HOST_RE ]] || return 1'),
    ("H16-muted-line-not-on-stderr", "    printf '%s (muted)\\n' \"$1\" >&2\n    return 0", "    return 0"),
    ("H17-no-host-summary", 'hmuted_summary\n[ "$said"', '[ "$said"'),
    ("H18-comments-dropped-on-rewrite", '    HM_KEEP+=("$l")\n', '    [[ $l == \\#* ]] || HM_KEEP+=("$l")\n'),
    ("H19-every-host-record-dropped", '    if hm_parse "$l" && [[ $1 == *" $PH "* ]]; then', '    if hm_parse "$l"; then'),   # repointed r3
    ("H20-temp-failure-silent", '|| { hm_fail "cannot create a temp file beside it" "$2"; return 0; }', '|| { return 0; }'),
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
    ("H29-temp-not-exclusive", 'tmp=$(mktemp -- "$hmute_file.XXXXXX" 2>/dev/null) || {', 'tmp="$hmute_file.tmp.$$" || {'),
    ("H30-no-lock", '  if ! { exec {lk}<"$dir"; } 2>/dev/null || ! flock -w "$HOST_LOCK_SECS" "$lk"; then',
     '  if ! { exec {lk}<"$dir"; } 2>/dev/null; then'),
    ("H31-read-before-the-lock", '  if ! hm_keep_lines "$2" || [ "$HOST_FAULT" = read ]; then', '  if [ "$HOST_FAULT" = read ]; then',
     '  hm_link_refused "$dir" "$drop" && return 0\n  if ! { exec', '  hm_link_refused "$dir" "$drop" && return 0\n  hm_keep_lines "$drop"\n  if ! { exec'),
    ("H32-file-symlink-diagnostic-lost", '  [ -L "$hmute_file" ] || [ -L "$1" ] || return 1', '  [ -L "$1" ] || return 1'),
    ("H33-symlinked-dir-rewritten", '  [ -L "$hmute_file" ] || [ -L "$1" ] || return 1', '  [ -L "$hmute_file" ] || return 1'),
    ("H34-words-after-the-date-understood", '[[ -n $a && $a != \\#* && ( -z $c || $c == \\#* ) ]] || return 1',
     '[[ -n $a && $a != \\#* ]] || return 1'),
    # --- xreview #678 r2 ---
    ("H35-no-symlink-check-under-the-lock-dir-swap", '  hm_link_refused "$1" "$2" && return 0   # again under the lock', '  :   # again under the lock'),
    ("H36-read-failure-ignored", '  if ! hm_keep_lines "$2" || [ "$HOST_FAULT" = read ]; then',
     '  hm_keep_lines "$2"\n  if false; then'),
    ("H37-nul-file-read-for-the-rewrite", '  hm_no_nul || return 1\n  data=', '  data='),
    ("H38-mode-copy-failure-ignored", '  if ! chmod --reference="$hmute_file" -- "$tmp" 2>/dev/null || [ "$HOST_FAULT" = chmod ]; then',
     '  chmod --reference="$hmute_file" -- "$tmp" 2>/dev/null\n  if false; then'),
    ("H39-write-failure-ignored", '  if ! { [ "$HOST_FAULT" != write ] && printf \'%s\' "$out" > "$tmp"; } 2>/dev/null; then',
     '  { [ "$HOST_FAULT" != write ] && printf \'%s\' "$out" > "$tmp"; } 2>/dev/null\n  if false; then'),
    ("H40-rename-failure-ignored", '  if ! { [ "$HOST_FAULT" != mv ] && mv -f -T -- "$tmp" "$hmute_file"; } 2>/dev/null; then',
     '  { [ "$HOST_FAULT" != mv ] && mv -f -T -- "$tmp" "$hmute_file"; } 2>/dev/null\n  if false; then'),
    ("H41-temp-kept-after-mode-failure", '    rm -f -- "$tmp"; hm_fail "cannot give', '    hm_fail "cannot give'),
    ("H42-temp-kept-after-write-failure", '    rm -f -- "$tmp"; hm_fail "cannot write', '    hm_fail "cannot write'),
    ("H43-temp-kept-after-rename-failure", '    rm -f -- "$tmp"; hm_fail "cannot rename', '    hm_fail "cannot rename'),
    ("H44-last-line-always-terminated", '  [ "$HM_TAIL_NL" = 1 ] || out=${out%$\'\\n\'}   # an unterminated', '  :   # an unterminated'),
    ("H45-nul-file-loaded", '    if hm_no_nul; then\n      while', '    if true; then\n      while'),
    ("H46-lock-failure-silent", '    hm_fail "cannot lock $dir within ${HOST_LOCK_SECS}s" "$drop"', '    :'),
    # --- xreview #678 r3 ---
    ("H47-removed-unterminated-record-drops-a-newline",
     '      [ "$i" -eq $((n - 1)) ] && HM_TAIL_NL=1   # the unterminated', '      :   # the unterminated'),
    ("H48-mode-copy-failure-misnamed", 'hm_fail "cannot give the temp file its mode"', 'hm_fail "cannot read it whole"'),
    ("H49-both-file-symlink-refusals-removed", '  [ -L "$hmute_file" ] || [ -L "$1" ] || return 1', '  [ -L "$1" ] || return 1',
     '  [ -f "$hmute_file" ] && [ ! -L "$hmute_file" ] || return 1', '  [ -f "$hmute_file" ] || return 1'),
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
