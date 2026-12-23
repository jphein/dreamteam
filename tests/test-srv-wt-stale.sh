#!/usr/bin/env bash
# CHECK srv-wt-stale (scripts/srv-wt-stale-check.sh + scripts/lib/srv_wt_stale.py, Flow row f68b1730) on a fixture
# base, a made-up /proc, a fixture lane list and owner map, a private checks dir and a fixed host name. Pins: a big,
# quiet dir with no process and no lane cwd is listed with its owner (origin repo first, then the longest name prefix
# at a word boundary, else unresolved); under the size floor, a recent change (the dir or a direct entry), a process
# cwd or an open file in it, a registered lane's cwd inside it (the cwd is the record's FIFTH column, not the whole
# line), a dot dir and a symlink are not listed; unknown is never ok (no lane list, a bad setting); no base is ok;
# nothing under the base is ever changed; the line has three segments and the host's name; the JSON sidecar carries
# this run's list as items, and none on a fail. Units are verified.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/srv-wt-stale-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-sws.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

W="$T/wt"; P="$T/proc"; mkdir -p "$W" "$P" "$T/checks"
old() { touch -h -d '5 days ago' "$@"; }
mkbig() {   # mkbig <dir> [kb]: a dir holding one real (not sparse) file of <kb> KiB, default 2200
  mkdir -p "$1"; head -c "$(( ${2:-2200} * 1024 ))" /dev/zero > "$1/blob"
}
git_origin() { mkdir -p "$1/.git"; printf '[core]\n\tbare = false\n[remote "origin"]\n\turl = %s\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n' "$2" > "$1/.git/config"; }
age_all() { find "$1" -depth -exec touch -h -d '5 days ago' {} +; }

mkbig "$W/rw-gate"; git_origin "$W/rw-gate" https://github.com/jphein/realmwatch.git
mkbig "$W/site-assistant"                                   # no .git: owner by name prefix "site"
mkbig "$W/sitex-1"                                          # "site" is not a prefix at a word boundary here
mkbig "$W/orphan"                                           # nothing matches: unresolved
mkbig "$W/small" 100                                        # under the floor
mkbig "$W/fresh"                                            # changed now
mkbig "$W/fresh-child"; mkdir -p "$W/fresh-child/sub"       # a direct entry changed now
mkbig "$W/proc-cwd"                                         # a process works in it
mkbig "$W/proc-fd"                                          # a process holds a file of it open
mkbig "$W/lane-in"; mkdir -p "$W/lane-in/sub"               # a registered lane's cwd is inside it
mkbig "$W/.srvwt-trash-1"                                   # a dot dir: never listed
for d in rw-gate site-assistant sitex-1 orphan small proc-cwd proc-fd lane-in .srvwt-trash-1; do age_all "$W/$d"; done
age_all "$W/fresh-child"; touch "$W/fresh-child/sub"
ln -s "$W/rw-gate" "$W/link-to-rw"; old "$W/link-to-rw"   # an old link: only the islink rule keeps it out
mkdir -p "$P/4242" "$P/4243/fd" "$P/77"; ln -s "$W/proc-cwd" "$P/4242/cwd"; ln -s "$W/proc-fd/blob" "$P/4243/fd/3"
ln -s / "$P/4243/cwd"; ln -s /nowhere "$P/77/cwd"
printf 'lucid\tserialhub\tno\tsid-1\t%s\tclaude-sonnet-5-5\n' "$W/lane-in/sub" > "$T/lanes"
printf 'short\tline\n' >> "$T/lanes"                        # a record with no cwd column protects nothing, breaks nothing
printf 'realmwatch\trealmwatch\nsite\ttechempower\nrw\tsomeone-else\n' > "$T/owners"

run() {   # run [env…]: prints the line; rc in $RC
  OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=serialhub DREAMTEAM_SRVWT_BASE="$W" \
        DREAMTEAM_SRVWT_PROC="$P" DREAMTEAM_SRVWT_LANES="$T/lanes" DREAMTEAM_SRVWT_OWNERS="$T/owners" \
        DREAMTEAM_SRVWT_MIN_MB=2 DREAMTEAM_SRVWT_OUT="$T/list.tsv" "$@" bash "$CHK" 2>&1); RC=$?
}
snap() { (cd "$W" && find . -printf '%p %y %s %T@ %l\n' | sort | sha256sum); }

before=$(snap)
run; chk "warn: rc 0 (a line was published)" "$RC" 0
has "warn: status and host" "$OUT" "CHECK srv-wt-stale-serialhub warn · "
has "warn: four dirs, per owner" "$OUT" "4 dirs under $W over 2 MiB, quiet > 72 h, no process, no lane cwd"
has "warn: each owner with its count" "$OUT" "unresolved 0.0 G (2)"
LIST=$(cat "$T/list.tsv")
has "origin repo names the owner (realmwatch, not the rw prefix)" "$LIST" $'realmwatch\t2\trw-gate'
has "name prefix at a word boundary names the owner" "$LIST" $'techempower\t2\tsite-assistant'
has "a prefix without a boundary is unresolved" "$LIST" $'unresolved\t2\tsitex-1'
has "no match is unresolved" "$LIST" $'unresolved\t2\torphan'
for d in small fresh fresh-child proc-cwd proc-fd lane-in .srvwt-trash-1 link-to-rw; do
  hasnt "not listed: $d" "$LIST" $'\t'"$d"$'\t'
done
chk "the published file holds the line" "$(cat "$T/checks/srv-wt-stale-serialhub.line")" "$OUT"
chk "three segments" "$(awk -F ' · ' '{print NF}' <<< "$OUT")" 3
chk "the sidecar carries this run's list as items" "$(jq -r '.items | length' "$T/checks/srv-wt-stale-serialhub.json")" 4
chk "nothing under the base changed" "$(snap)" "$before"

# the lane cwd is the record's fifth column: the whole line is never compared (2026-12-22, the dry-run script's bug)
printf 'lucid\tserialhub\tno\tsid-1\t%s\tclaude-sonnet-5-5\n' "$W/orphan" > "$T/lanes2"
run DREAMTEAM_SRVWT_LANES="$T/lanes2"; hasnt "a lane cwd equal to the dir keeps it" "$(cat "$T/list.tsv")" $'\torphan\t'
printf 'lucid\tserialhub\tno\tsid-1\t%s\tclaude-sonnet-5-5\n' "$W" > "$T/lanes3"
run DREAMTEAM_SRVWT_LANES="$T/lanes3"; has "a lane whose cwd holds the base keeps every dir" "$OUT" "srv-wt-stale-serialhub ok"
# the floor and the quiet period are settings
run DREAMTEAM_SRVWT_MIN_MB=0; has "floor 0 lists the small dir too" "$(cat "$T/list.tsv")" $'\tsmall\t'
run DREAMTEAM_SRVWT_MIN_MB=3; has "floor above every dir is ok" "$OUT" "srv-wt-stale-serialhub ok · no dir under"
run DREAMTEAM_SRVWT_QUIET_HOURS=200; has "a quiet period longer than the age is ok" "$OUT" "srv-wt-stale-serialhub ok"
for v in abc -1 1.5 0; do
  run DREAMTEAM_SRVWT_QUIET_HOURS="$v"; has "bad quiet setting '$v' is a fail" "$OUT" "srv-wt-stale-serialhub fail · bad setting"
done
# unknown is never ok
run; chk "a warn run first: the list holds four" "$(grep -c '' "$T/list.tsv")" 4
run DREAMTEAM_SRVWT_LANES="$T/no-such-file"; has "no lane list is a fail" "$OUT" "fail · the lane registry could not be read"
chk "a fail carries no items" "$(jq -r '.items | length' "$T/checks/srv-wt-stale-serialhub.json")" 0
has "a seam-file fail says which file and why" "$OUT" "no-such-file: No such file or directory"
# the real reader (no seam): a copy of the tree whose lane-registry.sh fails says its exit status and first stderr
# line in the fail fact (Flow 57001bd7: the 12-22 19:59 fail gave no reason and could not be traced afterwards)
C="$T/copy"; mkdir -p "$C/scripts/lib"
cp "$HERE/scripts/lib/srv_wt_stale.py" "$HERE/scripts/lib/check-line.sh" "$C/scripts/lib/"
cp "$CHK" "$C/scripts/"
printf '#!/bin/bash\necho "lane-registry: %s is writable by others" >&2\necho "second line" >&2\nexit 3\n' /some/dir \
  > "$C/scripts/lane-registry.sh"
run_copy() { CLAUDE_PLUGIN_ROOT="$C" CHK="$C/scripts/srv-wt-stale-check.sh" run DREAMTEAM_SRVWT_LANES= "$@"; }
run_copy; has "a failing registry reader: its status and first stderr line are in the fact" "$OUT" \
  "fail · the lane registry could not be read (a lane's cwd would not be protected): lane-registry.sh list exit 3: lane-registry: /some/dir is writable by others"
hasnt "only the first stderr line" "$OUT" "second line"
printf '#!/bin/bash\nexit 1\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a silent failing reader says so" "$OUT" "lane-registry.sh list exit 1: no message"
printf '#!/bin/bash\nprintf "lucid\\th1\\tno\\tsid-1\\t/elsewhere\\tm\\n"\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a reader that works gives a warn, not a fail (control)" "$OUT" " warn · 5 dirs under"   # lane-in too: this reader's lane is elsewhere
run DREAMTEAM_SRVWT_PROC="$T/no-proc"; has "no process table is a fail" "$OUT" "fail · could not read"
run DREAMTEAM_SRVWT_OWNERS="$T/no-owners"; has "no owner map still lists, all unresolved" "$OUT" "owner map unreadable"
run DREAMTEAM_SRVWT_BASE="$T/absent"; has "no base is ok" "$OUT" "srv-wt-stale-serialhub ok · no $T/absent on this host"
chk "no base leaves an empty list" "$(wc -c < "$T/list.tsv")" 0
run DREAMTEAM_CHECK_HOST=familiar; has "on familiar the name has no host" "$OUT" "CHECK srv-wt-stale warn"
OUT=$(bash "$CHK" extra 2>&1); chk "an argument is 22" "$?" 22
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 1\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
run PATH="$T/bin:$PATH"; has "a measurer that prints nothing is a fail" "$OUT" "srv-wt-stale-serialhub fail · the measurer failed"
chk "nothing under the base changed after every run" "$(snap)" "$before"

if command -v systemd-analyze >/dev/null 2>&1; then
  v=$(systemd-analyze --user verify "$HERE/systemd/dreamteam-srv-wt-stale.service" "$HERE/systemd/dreamteam-srv-wt-stale.timer" 2>&1 | grep -v -e 'Unknown key name' -e 'not executable' -e 'No such file' || true)
  chk "units verify" "$v" ""
fi
grep -q 'OnCalendar=Mon' "$HERE/systemd/dreamteam-srv-wt-stale.timer" && ok "weekly timer" || bad "weekly timer"
grep -q '^| srv-wt-stale' "$HERE/docs/CHECKS.md" && ok "CHECKS.md row" || bad "CHECKS.md row"

echo "srv-wt-stale: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
