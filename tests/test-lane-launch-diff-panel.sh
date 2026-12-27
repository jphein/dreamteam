#!/usr/bin/env bash
# lane_diff_panel_closed (scripts/lib/lane-launch-lib.sh, Flow a842ef11, friction ed3aff4, Sen 2026-12-27 10:1x): before a
# lane starts, the host's store of Claude Code's builtin diff plugin says {"open": false}, so the plugin never opens its
# side panel by itself (openOnFirstEdit: stored preference not false, fullscreen, 144+ columns). While that panel was
# open a lane pane read every key and dropped it (gpu0, gpu1, exchange, 12-27). Cases: a missing store is created; open
# true becomes false and other keys stay; open false is left untouched (same bytes, same mtime); a symlink or a malformed
# file is never written (one stderr note) and never the launch's result (a file owned by another uid is refused too,
# but making one needs root, so no case here pins that clause: Oracle L1 on dreamteam 801); launch()
# calls it before the tmux session starts, so lane-relaunch gets it too.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-ldp.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
openv() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d.get("open")), json.dumps(d.get("other")))' "$1" 2>/dev/null || echo unreadable; }

. "$HERE/scripts/lib/lane-launch-lib.sh" || { echo "FAIL: no lib"; exit 1; }
command -v lane_diff_panel_closed >/dev/null 2>&1 || { bad "lane_diff_panel_closed is defined by the lib"; echo "passed $pass, failed $fail"; exit 1; }
S="$T/store/cc-plugin-diff_builtin-3903e77c01b1.json"
export DREAMTEAM_DIFF_STORE="$S"

# 0 the store name is computed by Claude Code, not fixed (Oracle L2 on dreamteam 801): when the named file is missing
# and the directory holds exactly ONE other cc-plugin-diff_builtin-*.json, that one is set to open false (with a note);
# with two or more others the named file is created and the note names them
mkdir -p "$T/store"; O1="$T/store/cc-plugin-diff_builtin-aaaaaaaaaaaa.json"
printf '{\n  "open": true\n}\n' > "$O1"
lane_diff_panel_closed 2>"$T/err"; rc=$?
chk "renamed store: rc 0" "$rc" 0
chk "renamed store: the one other file is open false" "$(openv "$O1")" "false null"
[ ! -e "$S" ] && ok "renamed store: the named file is not created" || bad "renamed store: the named file is not created"
has "renamed store: a note names it" "$(cat "$T/err")" "cc-plugin-diff_builtin-aaaaaaaaaaaa.json"
O2="$T/store/cc-plugin-diff_builtin-bbbbbbbbbbbb.json"; printf '{\n  "open": true\n}\n' > "$O2"; printf '{\n  "open": true\n}\n' > "$O1"
lane_diff_panel_closed 2>"$T/err"
chk "two other stores: the named file is created open false" "$(openv "$S")" "false null"
chk "two other stores: neither is touched" "$(openv "$O1") $(openv "$O2")" "true null true null"
has "two other stores: a note says so" "$(cat "$T/err")" "2 other"
rm -rf "$T/store"

# 1 a missing store (and its directory) is created with open false
lane_diff_panel_closed 2>"$T/err"; rc=$?
chk "missing: rc 0" "$rc" 0
chk "missing: created open false" "$(openv "$S")" "false null"
chk "missing: mode 600" "$(stat -c %a "$S" 2>/dev/null)" 600

# 2 open true becomes false; another key is kept
printf '{\n  "open": true,\n  "other": 7\n}\n' > "$S"
lane_diff_panel_closed 2>"$T/err"; rc=$?
chk "open true: rc 0" "$rc" 0
chk "open true: now false, other kept" "$(openv "$S")" "false 7"

# 3 open false: untouched (same bytes and mtime)
printf '{\n  "open": false\n}\n' > "$S"; touch -d '2026-12-01 00:00' "$S"
before=$(stat -c '%Y %s' "$S"); lane_diff_panel_closed 2>"$T/err"
chk "open false: not rewritten" "$(stat -c '%Y %s' "$S")" "$before"

# 4 a symlink is never followed or replaced
rm -f "$S"; printf '{"open": true}\n' > "$T/target.json"; ln -s "$T/target.json" "$S"
lane_diff_panel_closed 2>"$T/err"; rc=$?
chk "symlink: rc 0 (never the launch's result)" "$rc" 0
chk "symlink: target untouched" "$(openv "$T/target.json")" "true null"
[ -L "$S" ] && ok "symlink: still a symlink" || bad "symlink: replaced"
has "symlink: a note" "$(cat "$T/err")" "lane-launch-lib: diff panel store"

# 5 a malformed store is left as it is, with a note
rm -f "$S"; printf 'not json\n' > "$S"
lane_diff_panel_closed 2>"$T/err"; rc=$?
chk "malformed: rc 0" "$rc" 0
chk "malformed: left as it is" "$(cat "$S")" "not json"
has "malformed: a note" "$(cat "$T/err")" "lane-launch-lib: diff panel store"

# 6 launch() closes it before the tmux session starts (a fake tmux records whether the store was already false)
rm -f "$S"; printf '{"open": true}\n' > "$S"
mkdir -p "$T/bin"
cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
python3 -I -c 'import json,sys; print("store-at-tmux", json.dumps(json.load(open(sys.argv[1])).get("open")))' "$S" >> "$T/tmux.log" 2>&1
echo "%9"
EOF
chmod +x "$T/bin/tmux"
lane_settings() { :; }; lane_session_key() { :; }
PATH="$T/bin:$PATH" LANE_RELAUNCH_SCOPE=off LANE_RAVEN=/bin/false ENVF=/dev/null launch lane-x "$T" > /dev/null 2>"$T/err"; rc=$?
chk "launch: rc 0" "$rc" 0
chk "launch: the store was false when tmux started the lane" "$(cat "$T/tmux.log" 2>/dev/null)" "store-at-tmux false"

echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
