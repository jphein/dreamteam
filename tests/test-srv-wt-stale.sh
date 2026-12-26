#!/usr/bin/env bash
# CHECK srv-wt-stale (scripts/srv-wt-stale-check.sh + scripts/lib/srv_wt_stale.py, Flow row f68b1730) on a fixture
# base, a made-up /proc, a fixture lane list and owner map, a private checks dir and a fixed host name. Pins: a big,
# quiet dir with no process and no lane cwd is listed with its owner (origin repo first, then the longest name prefix
# at a word boundary, else unresolved); under the size floor, a recent change (the dir or a direct entry), a process
# cwd or an open file in it, a registered lane's cwd inside it (the cwd is the record's FIFTH column, not the whole
# line), a dot dir and a symlink are not listed; unknown is never ok (no lane list, a bad setting, a base that cannot
# be stat'ed or is a file, a size du could not measure, a candidate whose entries cannot be read); a failing reader's
# stderr never reaches the line (it goes to a private err file, capped); only a base that does not exist is ok;
# nothing under the base is ever changed; the line has three segments and the host's name; the JSON sidecar carries
# this run's list as items, and none on a fail. Units are verified.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/srv-wt-stale-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-sws.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
# a private HOME: every default the check and its lib fall back to ($HOME/.local/state/checks, the list, the err file,
# ~/srv/wt) is then under $T, so a case or a mutant that drops a seam can never write the real ones
export HOME="$T/home"; mkdir -p "$HOME" || exit 1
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
printf 'realmwatch\trealmwatch\nsite\ttechempower\nrw\tsomeone-else\n' > "$T/owners"

run() {   # run [env…]: prints the line; rc in $RC
  OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=serialhub DREAMTEAM_SRVWT_BASE="$W" \
        DREAMTEAM_SRVWT_PROC="$P" DREAMTEAM_SRVWT_LANES="$T/lanes" DREAMTEAM_SRVWT_OWNERS="$T/owners" \
        DREAMTEAM_SRVWT_MIN_MB=2 DREAMTEAM_SRVWT_OUT="$T/list.tsv" DREAMTEAM_SRVWT_ERR="$T/err" "$@" bash "$CHK" 2>&1); RC=$?
}
snap() { (cd "$W" && find . -printf '%p %y %s %T@ %l\n' | sort | sha256sum); }

before=$(snap)
run; chk "warn: rc 0 (a line was published)" "$RC" 0
has "warn: status and host" "$OUT" "CHECK srv-wt-stale-serialhub warn · "
has "warn: four dirs, per owner" "$OUT" "4 dirs under $W over 2 MiB, quiet > 72 h, no process cwd, root or open path, no lane cwd"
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
has "a warn calls them review candidates, owner checks first" "$OUT" \
  "review candidates: the owner checks each for uncommitted, unpushed or untracked work before removing it"
hasnt "a warn never says regenerable" "$OUT" "regenerable"

# the lane cwd is the record's fifth column: the whole line is never compared (2026-12-22, the dry-run script's bug)
printf 'lucid\tserialhub\tno\tsid-1\t%s\tclaude-sonnet-5-5\n' "$W/orphan" > "$T/lanes2"
run DREAMTEAM_SRVWT_LANES="$T/lanes2"; hasnt "a lane cwd equal to the dir keeps it" "$(cat "$T/list.tsv")" $'\torphan\t'
printf 'lucid\tserialhub\tno\tsid-1\t%s\tclaude-sonnet-5-5\n' "$W" > "$T/lanes3"
run DREAMTEAM_SRVWT_LANES="$T/lanes3"; has "a lane whose cwd holds the base keeps every dir" "$OUT" "srv-wt-stale-serialhub ok"
# a lane cwd of "/", a symlink alias and a ".." spelling protect like the canonical path (xreview #602 r4)
printf 'lucid\th1\tno\tsid-1\t/\tm\n' > "$T/lanes-root"
run DREAMTEAM_SRVWT_LANES="$T/lanes-root"; has "a lane whose cwd is / keeps every dir" "$OUT" " ok · no dir under"
ln -s "$W" "$T/alias"
printf 'lucid\th1\tno\tsid-1\t%s\tm\n' "$T/alias/orphan" > "$T/lanes-alias"
run DREAMTEAM_SRVWT_LANES="$T/lanes-alias"; hasnt "a lane cwd through a symlink alias keeps the dir" "$(cat "$T/list.tsv")" $'\torphan\t'
has "the alias run still lists the others (control)" "$OUT" " warn · 4 dirs under"   # lane-in is free here: 4 listed
printf 'lucid\th1\tno\tsid-1\t%s\tm\n' "$W/small/../orphan" > "$T/lanes-dots"
run DREAMTEAM_SRVWT_LANES="$T/lanes-dots"; hasnt "a lane cwd spelled with .. keeps the dir" "$(cat "$T/list.tsv")" $'\torphan\t'
# a record that is not six fields is unknown: a tab or a newline inside a cwd splits it (xreview #602 r5)
printf 'lucid\th1\tno\tsid-1\t%s\tm\n' "$W/orphan"$'\t'"x" > "$T/lanes-tab"
run DREAMTEAM_SRVWT_LANES="$T/lanes-tab"; has "a lane cwd holding a tab is a fail" "$OUT" \
  " fail · the lane registry has 1 malformed record(s), not six tab-separated fields of the registry's form (first at record 1)"
printf 'lucid\th1\tno\tsid-1\t%s\tm\n' "$W/orphan"$'\n'"x" > "$T/lanes-nl"
run DREAMTEAM_SRVWT_LANES="$T/lanes-nl"; has "a lane cwd holding a newline is a fail" "$OUT" " fail · the lane registry has 2 malformed record(s)"
cp "$T/lanes" "$T/lanes-short"; printf 'short\tline\n' >> "$T/lanes-short"
run DREAMTEAM_SRVWT_LANES="$T/lanes-short"; has "a short record is a fail" "$OUT" "malformed record(s), not six tab-separated fields of the registry's form (first at record 2)"
# tabs AND a newline in a cwd: two halves of six fields each; each must also have the registry's form (xreview #602 r6)
printf 'lucid\th1\tno\tsid-1\t%s\tm\n' "$W/orphan"$'\tfake\nx\ty\tz\tw\toutside' > "$T/lanes-split6"
run DREAMTEAM_SRVWT_LANES="$T/lanes-split6"; has "a cwd split into two six-field records is a fail" "$OUT" \
  " fail · the lane registry has 1 malformed record(s), not six tab-separated fields of the registry's form (first at record 2)"
printf 'lucid\th1\tno\tsid-1\t%s\tm\nbad name\th1\tno\tsid-2\t/elsewhere\tm\n' "$W/orphan" > "$T/lanes-badname"
run DREAMTEAM_SRVWT_LANES="$T/lanes-badname"; has "a record whose name is not a lane name is a fail" "$OUT" "malformed record(s), not six tab-separated fields of the registry's form (first at record 2)"
printf 'lucid\th1\tno\tsid-1\t%s\tm\nluna\th1\tmaybe\tsid-2\t/elsewhere\tm\n' "$W/orphan" > "$T/lanes-badparked"
run DREAMTEAM_SRVWT_LANES="$T/lanes-badparked"; has "a record whose parked is not yes or no is a fail" "$OUT" "malformed record(s), not six tab-separated fields of the registry's form (first at record 2)"
printf 'lucid\th1\tno\tsid-1\t%s\tm\nluna\th1\tyes\tsid-2\telsewhere\tm\n' "$W/orphan" > "$T/lanes-relcwd"
run DREAMTEAM_SRVWT_LANES="$T/lanes-relcwd"; has "a record whose cwd is not absolute is a fail" "$OUT" "malformed record(s), not six tab-separated fields of the registry's form (first at record 2)"
printf 'lucid\th1\tno\tsid-1\t%s\tm\nluna\th1\tyes\tsid-2\t/else\x01where\tm\n' "$W/orphan" > "$T/lanes-ctlcwd"
run DREAMTEAM_SRVWT_LANES="$T/lanes-ctlcwd"; has "a record whose cwd holds a control character is a fail" "$OUT" "malformed record(s), not six tab-separated fields of the registry's form (first at record 2)"
printf 'lucid\th1\tno\tsid-1\t%s\tm\nluna\th1\tyes\t-\t/else where/a+b@c\t-\n' "$W/orphan" > "$T/lanes-goodform"
run DREAMTEAM_SRVWT_LANES="$T/lanes-goodform"; hasnt "a parked lane with a space, + and @ in its cwd is in the registry's form (control)" "$OUT" "malformed"
# xreview #602 r7: records split on LF only (splitlines broke at \x1c and \r, dropping the control the form check must
# see). A leading // is the same dir: the review said realpath keeps two leading slashes; Python 3.12 realpath folds them
# (checked), so these two pin that, and stay green on the round-6 head too.
printf '\034lucid\th1\tno\tsid-1\t%s\tm\n' "$W/orphan" > "$T/lanes-fs"
run DREAMTEAM_SRVWT_LANES="$T/lanes-fs"; has "a record led by \\x1c is a fail" "$OUT" "1 malformed record(s), not six tab-separated fields of the registry's form (first at record 1)"
printf 'lucid\th1\tno\tsid-1\t%s\rx\tm\n' "$W/orphan" > "$T/lanes-cr"
run DREAMTEAM_SRVWT_LANES="$T/lanes-cr"; has "a cwd holding a CR is a fail" "$OUT" "1 malformed record(s), not six tab-separated fields of the registry's form (first at record 1)"
printf 'lucid\th1\tno\tsid-1\t/%s\tm\n' "$W/orphan" > "$T/lanes-dslash"
run DREAMTEAM_SRVWT_LANES="$T/lanes-dslash"; hasnt "a lane cwd spelled //… keeps the dir" "$(cat "$T/list.tsv")" $'\torphan\t'
has "the // run still lists the others (control)" "$OUT" " warn · 4 dirs under"
run DREAMTEAM_SRVWT_BASE="/$W"; has "a base spelled //… still sees the lane inside it (control: 4 listed, lane-in kept)" "$OUT" " warn · 4 dirs under"
printf '\n' >> "$T/lanes-blank"; cat "$T/lanes" >> "$T/lanes-blank"
run DREAMTEAM_SRVWT_LANES="$T/lanes-blank"; has "an empty line is no record (control)" "$OUT" " warn · 4 dirs under"
# an owner value is escaped like a name: a non-UTF-8 byte in the owner map neither stops the write nor the line
printf 'orphan\t\xffowner\n' > "$T/owners-bin"
run DREAMTEAM_SRVWT_OWNERS="$T/owners-bin"; has "a non-UTF-8 owner: still a warn" "$OUT" " warn · 4 dirs under"
has "a non-UTF-8 owner is escaped in the list" "$(cat "$T/list.tsv")" '\xffowner'$'\t2\torphan'
has "a non-UTF-8 owner is escaped in the line" "$OUT" '\xffowner 0.0 G (1)'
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
has "a seam-file fail says which seam and why" "$OUT" "DREAMTEAM_SRVWT_LANES file: No such file or directory"
hasnt "a seam-file fail does not publish the path" "$OUT" "no-such-file"
# the real reader (no seam): a copy of the tree whose lane-registry.sh fails names the reader and its exit status in
# the fail fact (Flow 57001bd7: the 12-22 19:59 fail gave no reason) and NEVER its stderr, which may carry a secret,
# an escape sequence or the line's own " · " delimiter: that goes to the private err file (xreview #602 r1)
C="$T/copy"; mkdir -p "$C/scripts/lib"
cp "$HERE/scripts/lib/srv_wt_stale.py" "$HERE/scripts/lib/check-line.sh" "$C/scripts/lib/"
cp "$CHK" "$C/scripts/"
printf '#!/bin/bash\nprintf "token=SEKRET123 \\033[31mred · x\\n  second   line  \\n" >&2\nexit 3\n' > "$C/scripts/lane-registry.sh"
run_copy() { CLAUDE_PLUGIN_ROOT="$C" CHK="$C/scripts/srv-wt-stale-check.sh" run DREAMTEAM_SRVWT_LANES= "$@"; }
run_copy; has "a failing registry reader: its name and status are in the fact, with where its stderr is" "$OUT" \
  "fail · the lane registry could not be read (a lane's cwd would not be protected): lane-registry.sh list exit 3 (its stderr is in $T/err)"
hasnt "its stderr is not published (secret)" "$OUT" "SEKRET123"
hasnt "its stderr is not published (escape)" "$OUT" $'\e'
hasnt "its stderr is not published (second line)" "$OUT" "second"
chk "its stderr cannot add a segment" "$(awk -F ' · ' '{print NF}' <<< "$OUT")" 3
has "the err file keeps the stderr" "$(cat "$T/err")" "token=SEKRET123"
has "the err file keeps the second line too" "$(cat "$T/err")" "second   line"
chk "the err file is private" "$(stat -c %a "$T/err")" 600
printf '#!/bin/bash\nhead -c 9000 /dev/zero | tr "\\\\0" x >&2\nexit 4\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a long stderr: status only" "$OUT" "lane-registry.sh list exit 4 (its stderr is in"
chk "a long stderr is capped at 4 KiB in the err file" "$(tail -n +2 "$T/err" | wc -c)" 4096
printf '#!/bin/bash\nexit 1\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a silent failing reader says so" "$OUT" "lane-registry.sh list exit 1, no stderr"
printf '#!/bin/bash\nexec sleep 5\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_LIST_SECS=1; has "a reader that hangs is a fail with the time it was given" "$OUT" \
  "lane-registry.sh list took over 1 s"
run_copy DREAMTEAM_SRVWT_LIST_SECS=0; has "a reader time of 0 is a bad setting" "$OUT" "fail · bad setting"
# a reader that writes and then hangs: its stderr is kept on the timeout too (xreview #602 r2)
: > "$T/err"
printf '#!/bin/bash\necho "hang-diag SEKRET9" >&2\nexec sleep 5\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_LIST_SECS=1; has "a hanging reader's stderr is pointed at" "$OUT" \
  "lane-registry.sh list took over 1 s (its stderr is in $T/err)"
hasnt "a hanging reader's stderr is not published" "$OUT" "SEKRET9"
has "a hanging reader's stderr is in the err file" "$(cat "$T/err")" "hang-diag SEKRET9"
# a reader that exits 0 but leaves a child holding its output has not finished: unknown, not a list
printf '#!/bin/bash\nsleep 5 &\necho "lucid\th1\tno\tsid-1\t/elsewhere\tm"\nexit 0\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_LIST_SECS=1; has "a reader whose child holds the pipe is a timeout" "$OUT" "lane-registry.sh list took over 1 s"
# stderr is drained with only 4 KiB held: 64 MiB of it does not grow the measurer (max RSS, this process only)
printf '#!/bin/bash\nhead -c 67108864 /dev/zero >&2\nexit 4\n' > "$C/scripts/lane-registry.sh"
got=$(python3 -I - "$C/scripts/lib" "$T/err-mem" <<'PY'
import os, resource, sys
sys.path.insert(0, sys.argv[1])
import srv_wt_stale as s
os.environ.pop("DREAMTEAM_SRVWT_LANES", None)
r = s.read_list("DREAMTEAM_SRVWT_LANES", "lane-registry.sh", 60, sys.argv[2])
kb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
print(r is None, os.path.getsize(sys.argv[2]) < 4200, kb < 49152)
PY
)
chk "64 MiB of stderr: a fail, 4 KiB kept, max RSS under 48 MiB" "$got" "True True True"
# a pipe read that fails after a valid first chunk: the reader exits 0, the output is incomplete, so no list
# (xreview #602 r3: a drain thread that died quietly let a partial registry through as the whole one)
printf '#!/bin/bash\nprintf "lucid\\th1\\tno\\tsid-1\\t/elsewhere\\tm\\n"\nexit 0\n' > "$C/scripts/lane-registry.sh"
got=$(python3 -I - "$C/scripts/lib" "$T/err-pipe" <<'PY'
import errno, os, subprocess, sys
sys.path.insert(0, sys.argv[1])
import srv_wt_stale as s
Real = subprocess.Popen
class Flaky:   # the first read1 is the real one, every later read fails
    def __init__(self, f):
        self.f, self.n = f, 0
    def read1(self, size):
        self.n += 1
        if self.n == 1:
            return self.f.read1(size)
        raise OSError(errno.EIO, os.strerror(errno.EIO))
    def __getattr__(self, a):
        return getattr(self.f, a)
def popen(*a, **k):
    p = Real(*a, **k)
    p.stdout = Flaky(p.stdout)
    return p
subprocess.Popen = popen
k = "DREAMTEAM_SRVWT_LANES"
os.environ.pop(k, None)
r = s.read_list(k, "lane-registry.sh", 10, sys.argv[2])
print(r is None, s.WHY.get(k, ""))
PY
)
chk "a pipe read that fails is a fail with its class name, not a list" "$got" \
  "True lane-registry.sh list: its output could not be read (OSError), no stderr"
# a fail then a success on the same key leaves no reason behind (in one process: WHY is per run)
printf 'lucid\th1\tno\tsid-1\t/elsewhere\tm\n' > "$T/lanes-good"
got=$(python3 -I - "$C/scripts/lib" "$T/lanes-good" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
import srv_wt_stale as s
k = "DREAMTEAM_SRVWT_LANES"
os.environ[k] = "/no/such/lanes"
a = s.read_list(k, "lane-registry.sh") is None and k in s.WHY
os.environ[k] = sys.argv[2]
b = s.read_list(k, "lane-registry.sh") is not None and k not in s.WHY
print(a, b)
PY
)
chk "a fail then a success on one key: the reason is cleared" "$got" "True True"
printf '#!/bin/bash\nhead -c 17825792 /dev/zero | tr "\\\\0" x\nexit 0\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a reader with over 16 MiB of stdout is a fail, not a list" "$OUT" \
  "lane-registry.sh list: its output could not be read (over 16 MiB of output)"
printf '#!/bin/bash\nprintf "lucid\\th1\\tno\\tsid-1\\t/elsewhere\\tm\\n"\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a reader that works gives a warn, not a fail (control)" "$OUT" " warn · 5 dirs under"   # lane-in too: this reader's lane is elsewhere
# records split on LF only (xreview #602 r7): str.splitlines() also breaks at \x1c-\x1e, \x85, \u2028 and \r, which
# cut a control off a record before the form check could see it
printf '#!/bin/bash\nprintf "\\034lucid\\th1\\tno\\tsid-1\\t/elsewhere\\tm\\n"\n' > "$C/scripts/lane-registry.sh"
run_copy; has "a reader's record led by \\x1c is a fail, not a lane" "$OUT" "1 malformed record(s)"
run DREAMTEAM_SRVWT_PROC="$T/no-proc"; has "no process table is a fail" "$OUT" "fail · could not read"
run DREAMTEAM_SRVWT_OWNERS="$T/no-owners"; has "no owner map is a fail with its reason (xreview #631 r1: it was a warn)" "$OUT" \
  "fail · the owner map could not be read (every owner would be unresolved): DREAMTEAM_SRVWT_OWNERS file: No such file or directory"
printf '#!/bin/bash\necho broken >&2\nexit 5\n' > "$C/scripts/owner-map.sh"
run_copy DREAMTEAM_SRVWT_LANES="$T/lanes" DREAMTEAM_SRVWT_OWNERS=; has "a failing owner-map reader is a fail with its status" "$OUT" \
  "fail · the owner map could not be read (every owner would be unresolved): owner-map.sh list exit 5"
printf '#!/bin/bash\nprintf "site\\ttechempower\\n"\n' > "$C/scripts/owner-map.sh"
run_copy DREAMTEAM_SRVWT_LANES="$T/lanes" DREAMTEAM_SRVWT_OWNERS=; has "an owner-map reader that works gives a warn (control)" "$OUT" " warn · 4 dirs under"
# a seam file is held to the reader's limits (xreview #631 r1): a regular file, at most 16 MiB
mkfifo "$T/lanes-fifo"
OUT=$(timeout -k 2 20 env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=serialhub DREAMTEAM_SRVWT_BASE="$W" \
  DREAMTEAM_SRVWT_PROC="$P" DREAMTEAM_SRVWT_LANES="$T/lanes-fifo" DREAMTEAM_SRVWT_OWNERS="$T/owners" \
  DREAMTEAM_SRVWT_MIN_MB=2 DREAMTEAM_SRVWT_OUT="$T/list.tsv" DREAMTEAM_SRVWT_ERR="$T/err" bash "$CHK" 2>&1); RC=$?
chk "a FIFO as the lane file does not hang the run" "$RC" 0
has "a FIFO as the lane file is a fail" "$OUT" "fail · the lane registry could not be read (a lane's cwd would not be protected): DREAMTEAM_SRVWT_LANES file: not a regular file"
{ cat "$T/lanes"; head -c 16777216 /dev/zero | tr '\0' '#'; } > "$T/lanes-big"
run DREAMTEAM_SRVWT_LANES="$T/lanes-big"; has "a lane file over 16 MiB is a fail, not a list" "$OUT" "DREAMTEAM_SRVWT_LANES file: over 16 MiB"
head -c 16777000 /dev/zero | tr '\0' '\n' > "$T/lanes-near"; cat "$T/lanes" >> "$T/lanes-near"
run DREAMTEAM_SRVWT_LANES="$T/lanes-near"; has "a lane file just under 16 MiB is read (control)" "$OUT" " warn · 4 dirs under"
# a process of this user that cannot be inspected is unknown, never "not in use" (xreview #631 r1)
cp -a "$P" "$T/proc-bad"; mkdir -p "$T/proc-bad/88"; : > "$T/proc-bad/88/cwd"   # a file, not a link: readlink fails (EINVAL)
# 7, not 5: the two dirs another process holds count too, since an uninspectable process is unknown even there (r2)
run DREAMTEAM_SRVWT_PROC="$T/proc-bad"; has "a process of ours whose cwd cannot be read is a fail by the process table" "$OUT" \
  "fail · incomplete: 7 dir(s) under $W could not be measured (0 by stat: the dir, an entry or its git state; 0 by du: no exit 0 or no total; 7 by the process table"
cp -a "$P" "$T/proc-badfd"; mkdir -p "$T/proc-badfd/89"; ln -s /nowhere "$T/proc-badfd/89/cwd"; : > "$T/proc-badfd/89/fd"
run DREAMTEAM_SRVWT_PROC="$T/proc-badfd"; has "a process of ours whose fd list cannot be read is a fail" "$OUT" "7 by the process table"   # held dirs too (r2)
cp -a "$P" "$T/proc-gone"; mkdir -p "$T/proc-gone/90"   # no cwd, no fd: it ended since the listing
run DREAMTEAM_SRVWT_PROC="$T/proc-gone"; has "a process that ended since the listing is skipped (control)" "$OUT" " warn · 4 dirs under"
# another user's process cannot be read and is skipped by design: a real /proc/1 (root's) linked into the table
if [ "$(stat -L -c %u /proc/1 2>/dev/null)" != "$(id -u)" ] && ! readlink /proc/1/cwd >/dev/null 2>&1; then
  cp -a "$P" "$T/proc-other"; ln -s /proc/1 "$T/proc-other/1"
  run DREAMTEAM_SRVWT_PROC="$T/proc-other"; has "another user's process (unreadable) is skipped, not a fail" "$OUT" " warn · 4 dirs under"
else
  ok "another user's process: skipped here (pid 1 is ours or readable on this host)"
fi
# a change deeper than the direct entries is NOT seen as recent: the documented limit, pinned (xreview #631 r1 #2)
W8="$T/wt8"; mkbig "$W8/deep"; mkdir -p "$W8/deep/a/b"; : > "$W8/deep/a/b/f"; age_all "$W8"; touch "$W8/deep/a/b/f"
run DREAMTEAM_SRVWT_BASE="$W8"; has "a change two levels down alone does not make a dir recent (limit, pinned)" "$OUT" " warn · 1 dirs under $W8"
# what held before du is read again after it: du may run for an hour (xreview #631 r1 #3). Own base: the shared one
# must stay unchanged (its snapshot is compared at the end). du is called as `du -skx -- <path>`: the path is $3.
mkdir -p "$T/dubin"; W10="$T/wt10"; mkbig "$W10/keep"; mkbig "$W10/orphan"; age_all "$W10"
printf '#!/bin/sh\ncase "$3" in */orphan) touch "$3/blob" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; chmod +x "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W10"; has "a dir changed while du read it is not listed (1 of 2)" "$OUT" " warn · 1 dirs under $W10"
hasnt "the dir changed during du is not in the list" "$(cat "$T/list.tsv")" $'\torphan\t'
age_all "$W10"; cp -a "$P" "$T/proc-du"
printf '#!/bin/sh\ncase "$3" in */orphan) mkdir -p "$DU_PROC/999"; ln -sfn "$3" "$DU_PROC/999/cwd" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W10" DU_PROC="$T/proc-du" DREAMTEAM_SRVWT_PROC="$T/proc-du"
has "a process that entered a dir while du read it keeps it out (1 of 2)" "$OUT" " warn · 1 dirs under $W10"
hasnt "the dir a process entered during du is not in the list" "$(cat "$T/list.tsv")" $'\torphan\t'
cp "$T/lanes" "$T/lanes-du"
printf '#!/bin/sh\ncase "$3" in */orphan) printf "late\\th1\\tno\\tsid-9\\t%%s\\tm\\n" "$3" >> "$DU_LANES" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W10" DU_LANES="$T/lanes-du" DREAMTEAM_SRVWT_LANES="$T/lanes-du"
has "a lane registered while du read keeps its dir out (1 of 2)" "$OUT" " warn · 1 dirs under $W10"
hasnt "the dir a lane took during du is not in the list" "$(cat "$T/list.tsv")" $'\torphan\t'
printf 'late\th1\tno\tsid-9\t%s\tm\n' "$W10/orphan" > "$T/lanes-du-bad"; printf 'broken\n' >> "$T/lanes-du-bad"
printf '#!/bin/sh\ncase "$3" in */orphan) cp "$DU_BAD" "$DU_LANES" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
cp "$T/lanes" "$T/lanes-du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W10" DU_LANES="$T/lanes-du" DU_BAD="$T/lanes-du-bad" DREAMTEAM_SRVWT_LANES="$T/lanes-du"
has "a registry gone bad while du read is a fail on the second read" "$OUT" "fail · the lane registry has 1 malformed record(s)"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W10"; has "the same stub du changing nothing lists both (control)" "$OUT" " warn · 2 dirs under $W10"
# every path and owner in the line is escaped like a name: an ESC or a "·" can neither colour nor split the line
W9="$T/wt9·"$'\e'"x"; mkbig "$W9/orphan"; age_all "$W9"
printf 'orphan\tme·you\n' > "$T/owners-dot"
run DREAMTEAM_SRVWT_BASE="$W9" DREAMTEAM_SRVWT_OWNERS="$T/owners-dot"
has "a base holding · and ESC is escaped in the line" "$OUT" "1 dirs under $T/wt9\\u00b7\\x1bx over"
hasnt "no raw ESC reaches the line" "$OUT" $'\e'
has "an owner holding · is escaped in the line" "$OUT" 'me\u00b7you 0.0 G (1)'
has "an owner holding · is escaped the same in the list" "$(cat "$T/list.tsv")" 'me\u00b7you'$'\t2\torphan'
chk "the line still has three segments" "$(awk -F ' · ' '{print NF}' <<< "$OUT")" 3
printf 'orphan\tme\xc2\x85you\n' > "$T/owners-nel"
run DREAMTEAM_SRVWT_BASE="$W9" DREAMTEAM_SRVWT_OWNERS="$T/owners-nel"; has "a C1 control (NEL) in an owner is \\u0085" "$OUT" 'me\u0085you'
printf '#!/bin/bash\necho oops >&2\nexit 2\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_ERR="$T/e"$'\e'"rr·x"; has "the err file's path in a fact is escaped" "$OUT" "(its stderr is in $T/e\\x1brr\\u00b7x)"
run DREAMTEAM_SRVWT_BASE="$T/absent"; has "no base is ok" "$OUT" "srv-wt-stale-serialhub ok · no $T/absent on this host"
chk "no base leaves an empty list" "$(wc -c < "$T/list.tsv")" 0
# only absence is ok: a base that cannot be stat'ed, or is not a directory, is a fail (xreview #602 r1)
mkdir -p "$T/locked/wt"; chmod 000 "$T/locked"
run DREAMTEAM_SRVWT_BASE="$T/locked/wt"; chmod 755 "$T/locked"
has "a base that cannot be stat'ed is a fail, not ok" "$OUT" " fail · could not stat $T/locked/wt: Permission denied"
: > "$T/a-file"
run DREAMTEAM_SRVWT_BASE="$T/a-file"; has "a base that is a file is a fail" "$OUT" "fail · $T/a-file is not a directory"
# a size or time that cannot be measured is unknown, never small (xreview #602 r1)
mkdir -p "$T/dubin"
printf '#!/bin/sh\nprintf "5\\t%%s\\n" "$4"\nexit 1\n' > "$T/dubin/du"; chmod +x "$T/dubin/du"
run PATH="$T/dubin:$PATH"; has "du with a partial total and exit 1 is a fail" "$OUT" " fail · incomplete: 5 dir(s) under $W could not be measured (0 by stat"
has "du's fails are counted as du's" "$OUT" "; 5 by du:"
printf '#!/bin/sh\nexit 0\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH"; has "du with no total is a fail" "$OUT" "fail · incomplete: 5 dir(s)"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$4"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH"; has "a stub du that works gives a warn (control: the stub is the du used)" "$OUT" " warn · 5 dirs under"
W2="$T/wt2"; mkbig "$W2/shut"; age_all "$W2"; chmod 000 "$W2/shut"
run DREAMTEAM_SRVWT_BASE="$W2"; chmod 755 "$W2/shut"
has "a candidate whose entries cannot be read is a fail" "$OUT" "fail · incomplete: 1 dir(s) under $W2 could not be measured (1 by stat"
run DREAMTEAM_SRVWT_BASE="$W2"; has "the same dir readable is a warn (control)" "$OUT" " warn · 1 dirs under $W2"
# every stat that is refused is unknown (xreview #602 r2); "1 by stat" tells it from du failing on the same dir
W3="$T/wt3"; mkbig "$W3/kid"; age_all "$W3"; chmod 644 "$W3"           # the base lists, its children cannot be stat'ed
run DREAMTEAM_SRVWT_BASE="$W3"; chmod 755 "$W3"
has "a base that lists but whose children cannot be stat'ed is a fail" "$OUT" "fail · incomplete: 1 dir(s) under $W3 could not be measured (1 by stat"
run DREAMTEAM_SRVWT_BASE="$W3"; has "the same base searchable is a warn (control)" "$OUT" " warn · 1 dirs under $W3"
W4="$T/wt4"; mkbig "$W4/ent"; age_all "$W4"; chmod 644 "$W4/ent"       # the dir lists, its entries cannot be stat'ed
run DREAMTEAM_SRVWT_BASE="$W4"; chmod 755 "$W4/ent"
has "a dir whose entries cannot be stat'ed is a fail by stat" "$OUT" "fail · incomplete: 1 dir(s) under $W4 could not be measured (1 by stat"
# a per-inode error on ONE entry (EIO; a dir without search permission fails the git state too, so the case above
# cannot tell the entry rule from the git-state rule): newest() raises, never skips the entry
got=$(python3 -I - "$HERE/scripts/lib" "$W4/ent" <<'PY'
import errno, os, sys
sys.path.insert(0, sys.argv[1])
import srv_wt_stale as s
real = os.lstat
def fake(p, *a, **k):
    if str(p).endswith("/blob"):
        raise OSError(errno.EIO, os.strerror(errno.EIO), str(p))
    return real(p, *a, **k)
os.lstat = fake
try:
    s.newest(sys.argv[2]); print("skipped")
except OSError:
    print("raised")
PY
)
chk "an entry whose stat fails with EIO makes newest() raise" "$got" "raised"
W5="$T/wt5"; mkbig "$W5/g"; git_origin "$W5/g" https://github.com/jphein/realmwatch.git; : > "$W5/g/.git/HEAD"
age_all "$W5"; chmod 600 "$W5/g/.git"                                  # .git is an entry; .git/HEAD cannot be stat'ed
run DREAMTEAM_SRVWT_BASE="$W5"; chmod 755 "$W5/g/.git"
has "a dir whose git state cannot be stat'ed is a fail by stat" "$OUT" "fail · incomplete: 1 dir(s) under $W5 could not be measured (1 by stat"
age_all "$W5"
run DREAMTEAM_SRVWT_BASE="$W5"; has "the same git state readable is a warn (control)" "$OUT" " warn · 1 dirs under $W5"
# a name with a tab, a newline, a backslash or a byte that is not UTF-8 is one escaped field (xreview #602 r4)
W7="$T/wt7"; mkbig "$W7/tab"$'\t'"name"; mkbig "$W7/nl"$'\n'"name"; mkbig "$W7/back\\slash"; mkbig "$W7/"$'\xff'"bin"
age_all "$W7"
run DREAMTEAM_SRVWT_BASE="$W7"; has "odd names: a warn, four dirs" "$OUT" " warn · 4 dirs under $W7"
chk "odd names: four rows" "$(grep -c '' "$T/list.tsv")" 4
chk "odd names: four fields in every row" "$(awk -F '\t' 'NF != 4' "$T/list.tsv" | wc -l)" 0
has "a tab is \\x09" "$(cat "$T/list.tsv")" 'tab\x09name'
has "a newline is \\x0a" "$(cat "$T/list.tsv")" 'nl\x0aname'
has "a backslash is doubled" "$(cat "$T/list.tsv")" 'back\\slash'
has "a byte that is not UTF-8 is \\xff" "$(cat "$T/list.tsv")" '\xffbin'
chk "the sidecar has four items" "$(jq -r '.items | length' "$T/checks/srv-wt-stale-serialhub.json")" 4
W6="$T/wt6"; mkbig "$W6/wt-pointer"; printf 'gitdir: /nowhere\n' > "$W6/wt-pointer/.git"; age_all "$W6"
run DREAMTEAM_SRVWT_BASE="$W6"; has "a .git FILE (a worktree pointer) is no git state, not unknown" "$OUT" " warn · 1 dirs under $W6"
run DREAMTEAM_CHECK_HOST=familiar; has "on familiar the name has no host" "$OUT" "CHECK srv-wt-stale warn"
OUT=$(bash "$CHK" extra 2>&1); chk "an argument is 22" "$?" 22
# the call above has no seams, so a mutant that accepts the argument runs the whole check on its defaults: those are
# under the private HOME set at the top, never the real checks dir (a whole mutant run once published the real line)
chk "an argument publishes nothing, even at its defaults" \
  "$(find "$HOME/.local/state" -name 'srv-wt-stale*' 2>/dev/null | wc -l)" 0
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 1\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
run PATH="$T/bin:$PATH"; chk "a python that fails: the mount check cannot run, nothing is published (fail closed)" "$RC" 1
has "and the guard says so" "$OUT" "its dir could not be checked against the base (the mount check failed); not published"
printf '#!/bin/sh\n[ "$3" = --mount-check ] && exit 0\nexit 1\n' > "$T/bin/python3"
run PATH="$T/bin:$PATH"; has "a measurer that prints nothing is a fail" "$OUT" "srv-wt-stale-serialhub fail · the measurer failed"
chk "nothing under the base changed after every run" "$(snap)" "$before"

# --- xreview #631 r2 ------------------------------------------------------------------------------------------------
# a process whose leader exited while a thread lives on is read through its threads (ENOENT on the leader is no proof)
cp -a "$P" "$T/proc-thr"; mkdir -p "$T/proc-thr/91/task/92/fd"; ln -s "$W/orphan" "$T/proc-thr/91/task/92/cwd"
run DREAMTEAM_SRVWT_PROC="$T/proc-thr"; has "a live thread of an exited leader holds its dir (r2)" "$OUT" " warn · 3 dirs under $W"
hasnt "the dir a thread holds is not listed" "$(cat "$T/list.tsv")" $'\torphan\t'
cp -a "$P" "$T/proc-thr0"; mkdir -p "$T/proc-thr0/91/task"
run DREAMTEAM_SRVWT_PROC="$T/proc-thr0"; has "an exited leader with no thread left is skipped (control)" "$OUT" " warn · 4 dirs under $W"
cp -a "$P" "$T/proc-thrfile"; mkdir -p "$T/proc-thrfile/91"; : > "$T/proc-thrfile/91/task"   # listdir: ENOTDIR, not gone
run DREAMTEAM_SRVWT_PROC="$T/proc-thrfile"; has "an exited leader whose thread list cannot be read is unknown (r2)" "$OUT" "fail · incomplete: "
cp -a "$P" "$T/proc-thrbad"; mkdir -p "$T/proc-thrbad/91/task/92"; : > "$T/proc-thrbad/91/task/92/cwd"
run DREAMTEAM_SRVWT_PROC="$T/proc-thrbad"; has "a thread whose cwd cannot be read is unknown (r2)" "$OUT" "fail · incomplete: "
# an uninspectable process is unknown even when another process holds the dir: a held dir alone counts it (r2)
W11="$T/wt11"; mkbig "$W11/held"; age_all "$W11"; cp -a "$P" "$T/proc-held"
mkdir -p "$T/proc-held/93"; ln -s "$W11/held" "$T/proc-held/93/cwd"; mkdir -p "$T/proc-held/94"; : > "$T/proc-held/94/cwd"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-held"; has "busy and unknown together is unknown (r2)" "$OUT" "1 by the process table"
rm -f "$T/proc-held/94/cwd"; rmdir "$T/proc-held/94"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-held"; has "busy alone keeps the dir out, ok (control)" "$OUT" " ok · no dir under $W11"
# a malformed owner-map record is a fail, never skipped or cut (r2)
printf 'orphan\tlane\n\nrealmwatch\n' > "$T/owners-bad1"; printf 'orphan\tlane\tnote\textra\n' > "$T/owners-bad2"
printf 'orphan\t\n' > "$T/owners-bad3"; printf 'orphan\tlane\t2026-12-23 a note\n\n' > "$T/owners-good"
for b in bad1 bad2 bad3; do
  run DREAMTEAM_SRVWT_OWNERS="$T/owners-$b"; has "owner map $b is a fail (r2)" "$OUT" "fail · the owner map has 1 malformed record(s)"
done
run DREAMTEAM_SRVWT_OWNERS="$T/owners-good"; has "a key, a lane and a note, blank lines too, is a warn (control)" "$OUT" " warn · 4 dirs under $W"
# an unreadable .git/config is unknown, never "no origin" (r2); as root it reads, so only where the mode bites
W12="$T/wt12"; mkbig "$W12/repo"; git_origin "$W12/repo" https://github.com/jphein/realmwatch.git; age_all "$W12"
chmod 000 "$W12/repo/.git/config"
if ! cat "$W12/repo/.git/config" >/dev/null 2>&1; then
  run DREAMTEAM_SRVWT_BASE="$W12"; has "an unreadable git config is a fail by stat (r2)" "$OUT" "fail · incomplete: 1 dir(s) under $W12 could not be measured (1 by stat"
else
  ok "an unreadable git config: skipped here (the mode does not bite for this user)"
fi
chmod 644 "$W12/repo/.git/config"; age_all "$W12"
run DREAMTEAM_SRVWT_BASE="$W12"; has "the same config readable names its owner (control)" "$(cat "$T/list.tsv")" $'realmwatch\t2\trepo'
# the final pass: a dir made busy by a later candidate's du is not listed (r2: one du is no fence for another)
W13="$T/wt13"; mkbig "$W13/a"; mkbig "$W13/b"; age_all "$W13"
rm -f "$T/du-first"   # the second du touches the first dir, after the first's own re-read
printf '#!/bin/sh\nif [ -e "%s" ]; then touch "$(cat "%s")/blob"; else printf "%%s" "$3" > "%s"; fi\nprintf "3000\\t%%s\\n" "$3"\n' \
  "$T/du-first" "$T/du-first" "$T/du-first" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W13"; has "a dir changed by a later dir's du is not listed (r2)" "$OUT" " warn · 1 dirs under $W13"
age_all "$W13"; printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W13"; has "the same two with a du that touches nothing are listed (control)" "$OUT" " warn · 2 dirs under $W13"
# the final pass: a dir replaced after it was measured (another dir, a symlink) is not that candidate (r2)
for kind in dir link; do
  W14="$T/wt14-$kind"; mkbig "$W14/a"; mkbig "$W14/b"; age_all "$W14"; rm -f "$T/du-n" "$T/du-first"
  printf '#!/bin/sh\nif [ -e "%s" ]; then f=$(cat "%s"); mv "$f" "$f.old"\n  if [ "%s" = dir ]; then mkdir "$f"; touch -h -d "5 days ago" "$f" "$(dirname "$f")"; else ln -s "$f.old" "$f"; fi\nelse printf "%%s" "$3" > "%s"; fi\nprintf "3000\\t%%s\\n" "$3"\n' \
    "$T/du-first" "$T/du-first" "$kind" "$T/du-first" > "$T/dubin/du"
  run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W14"; has "a dir replaced by a $kind after its du is not listed (r2)" "$OUT" " warn · 1 dirs under $W14"
done
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
# a lane cwd that cannot be resolved is a fail, never an unresolved spelling that protects nothing (r2)
mkdir -p "$T/locked/in"; cp "$T/lanes" "$T/lanes-locked"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/locked/in" >> "$T/lanes-locked"; chmod 000 "$T/locked"
if ! ls "$T/locked" >/dev/null 2>&1; then
  run DREAMTEAM_SRVWT_LANES="$T/lanes-locked"; has "a lane cwd that cannot be resolved is a fail (r2)" "$OUT" "fail · a lane's cwd could not be resolved"
else
  ok "an unresolvable lane cwd: skipped here (the mode does not bite for this user)"
fi
chmod 755 "$T/locked"
run DREAMTEAM_SRVWT_LANES="$T/lanes-locked"; has "the same cwd resolvable is a warn (control)" "$OUT" " warn · 4 dirs under $W"
# --- xreview #631 r3 ------------------------------------------------------------------------------------------------
# a thread that unshared its fs or fd table can work in a dir its live leader is not in: every thread is read (r3)
cp -a "$P" "$T/proc-lthr"; mkdir -p "$T/proc-lthr/95/task/96"; ln -s / "$T/proc-lthr/95/cwd"; ln -s "$W/orphan" "$T/proc-lthr/95/task/96/cwd"
run DREAMTEAM_SRVWT_PROC="$T/proc-lthr"; has "a thread of a live leader working in a dir holds it (r3)" "$OUT" " warn · 3 dirs under $W"
cp -a "$P" "$T/proc-lthrfd"; mkdir -p "$T/proc-lthrfd/95/task/96/fd"; ln -s / "$T/proc-lthrfd/95/cwd"; ln -s / "$T/proc-lthrfd/95/task/96/cwd"
ln -s "$W/orphan/blob" "$T/proc-lthrfd/95/task/96/fd/4"
run DREAMTEAM_SRVWT_PROC="$T/proc-lthrfd"; has "a thread of a live leader holding a file holds its dir (r3)" "$OUT" " warn · 3 dirs under $W"
cp -a "$P" "$T/proc-lthr0"; mkdir -p "$T/proc-lthr0/95/task/96/fd"; ln -s / "$T/proc-lthr0/95/cwd"; ln -s / "$T/proc-lthr0/95/task/96/cwd"
run DREAMTEAM_SRVWT_PROC="$T/proc-lthr0"; has "a thread of a live leader outside the tree holds nothing (control)" "$OUT" " warn · 4 dirs under $W"
# no short circuit hides an unknown: a recent dir, an empty base, a held cwd, a holding thread (r3)
W15="$T/wt15"; mkbig "$W15/fresh"; cp -a "$P" "$T/proc-unk"; mkdir -p "$T/proc-unk/97"; : > "$T/proc-unk/97/cwd"
run DREAMTEAM_SRVWT_BASE="$W15" DREAMTEAM_SRVWT_PROC="$T/proc-unk"; has "a recent dir and a process that cannot be read is a fail (r3)" "$OUT" \
  "fail · incomplete: 1 process(es) of this user could not be inspected"
run DREAMTEAM_SRVWT_BASE="$W15"; has "the same recent dir with every process readable is ok (control)" "$OUT" " ok · no dir under $W15"
W16="$T/wt16"; mkdir -p "$W16"
run DREAMTEAM_SRVWT_BASE="$W16" DREAMTEAM_SRVWT_PROC="$T/proc-unk"; has "no candidate and a process that cannot be read is a fail (r3)" "$OUT" \
  "fail · incomplete: 1 process(es) of this user could not be inspected"
run DREAMTEAM_SRVWT_BASE="$W16"; has "no candidate and every process readable is ok (control)" "$OUT" " ok · no dir under $W16"
cp -a "$P" "$T/proc-cwdfd"; mkdir -p "$T/proc-cwdfd/93"; ln -s "$W11/held" "$T/proc-cwdfd/93/cwd"; : > "$T/proc-cwdfd/93/fd"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-cwdfd"; has "a cwd in the dir does not skip an fd list that cannot be read (r3)" "$OUT" "1 by the process table"
cp -a "$P" "$T/proc-thrhold"; mkdir -p "$T/proc-thrhold/98/task/a" "$T/proc-thrhold/98/task/b"
ln -s "$W11/held" "$T/proc-thrhold/98/task/a/cwd"; : > "$T/proc-thrhold/98/task/b/cwd"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-thrhold"; has "a holding thread does not skip a thread that cannot be read (r3)" "$OUT" "1 by the process table"
rm -f "$T/proc-thrhold/98/task/b/cwd"; ln -s / "$T/proc-thrhold/98/task/b/cwd"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-thrhold"; has "the same two threads readable keep the dir out, ok (control)" "$OUT" " ok · no dir under $W11"
# the same with the holder's hit in an fd, not its cwd: an fd hit does not end the reading either (r4: the end-of-run
# table pass would still fail the run, but as a process count; the dir is the one this pass could not judge)
cp -a "$P" "$T/proc-thrfdhold"; mkdir -p "$T/proc-thrfdhold/98/task/a/fd" "$T/proc-thrfdhold/98/task/b"
ln -s / "$T/proc-thrfdhold/98/task/a/cwd"; ln -s "$W11/held" "$T/proc-thrfdhold/98/task/a/fd/4"; : > "$T/proc-thrfdhold/98/task/b/cwd"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-thrfdhold"; has "a thread holding by an fd does not skip a thread that cannot be read (r4)" "$OUT" "1 by the process table"
rm -f "$T/proc-thrfdhold/98/task/b/cwd"; ln -s / "$T/proc-thrfdhold/98/task/b/cwd"
run DREAMTEAM_SRVWT_BASE="$W11" DREAMTEAM_SRVWT_PROC="$T/proc-thrfdhold"; has "the same with both threads readable keeps the dir out, ok (control)" "$OUT" " ok · no dir under $W11"
# a process table that goes unreadable during the run is said as such at the end, never as a count of processes
# (r4). Unreadable from the start it is caught at the start; here du removes its own dir (so the final pass reads no
# process for it) and puts a file where the table was, leaving the end-of-run pass as the only reader.
W25="$T/wt25"; mkbig "$W25/gone"; age_all "$W25"; cp -a "$P" "$T/proc-late"
printf '#!/bin/sh\ncase "$3" in */gone) rm -rf -- "$3" "$DU_PROC"; : > "$DU_PROC" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W25" DU_PROC="$T/proc-late" DREAMTEAM_SRVWT_PROC="$T/proc-late"
has "a process table gone unreadable during the run is a fail that says so (r4)" "$OUT" \
  "fail · could not read the process table: Not a directory"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
# a .git/config that is not a regular file is unknown, never "no origin" (r3)
W17="$T/wt17"; mkbig "$W17/repo"; git_origin "$W17/repo" https://github.com/jphein/realmwatch.git
mv "$W17/repo/.git/config" "$W17/repo/.git/config.real"; ln -s config.real "$W17/repo/.git/config"; age_all "$W17"
run DREAMTEAM_SRVWT_BASE="$W17"; has "a symlinked git config is a fail by stat (r3)" "$OUT" "fail · incomplete: 1 dir(s) under $W17 could not be measured (1 by stat"
rm "$W17/repo/.git/config"; mkdir "$W17/repo/.git/config"; age_all "$W17"
run DREAMTEAM_SRVWT_BASE="$W17"; has "a git config that is a dir is a fail by stat (r3)" "$OUT" "fail · incomplete: 1 dir(s) under $W17 could not be measured (1 by stat"
rmdir "$W17/repo/.git/config"; mv "$W17/repo/.git/config.real" "$W17/repo/.git/config"; age_all "$W17"
run DREAMTEAM_SRVWT_BASE="$W17"; has "the same config as a regular file names its owner (control)" "$(cat "$T/list.tsv")" $'realmwatch\t2\trepo'
# the final pass reads the owner again: a config made unreadable by a later dir's du is unknown (r3)
W18="$T/wt18"; mkbig "$W18/a"; mkbig "$W18/b"; git_origin "$W18/a" https://github.com/jphein/realmwatch.git; age_all "$W18"; rm -f "$T/du-first"
printf '#!/bin/sh\nif [ -e "%s" ]; then chmod 000 "$(cat "%s")/.git/config"; else printf "%%s" "$3" > "%s"; fi\nprintf "3000\\t%%s\\n" "$3"\n' \
  "$T/du-first" "$T/du-first" "$T/du-first" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W18"
if ! cat "$W18/a/.git/config" >/dev/null 2>&1; then
  has "a config made unreadable by a later dir's du is a fail by stat (r3)" "$OUT" "fail · incomplete: 1 dir(s) under $W18 could not be measured (1 by stat"
else
  ok "a config made unreadable during du: skipped here (the mode does not bite for this user)"
fi
chmod 644 "$W18/a/.git/config"; age_all "$W18"; printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W18"; has "the same two with their configs readable are listed (control)" "$OUT" " warn · 2 dirs under $W18"
# the base renamed during the run and a symlink left in its place: its dirs no longer match processes or lanes (r3)
W19="$T/wt19"; mkbig "$W19/a"; mkbig "$W19/b"; age_all "$W19"; rm -f "$T/du-first"
printf '#!/bin/sh\nif [ -e "%s" ]; then mv "%s" "%s.moved"; ln -s "%s.moved" "%s"; else printf "%%s" "$3" > "%s"; fi\nprintf "3000\\t%%s\\n" "$3"\n' \
  "$T/du-first" "$W19" "$W19" "$W19" "$W19" "$T/du-first" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W19"; has "a base renamed and linked during the run is a fail (r3)" "$OUT" "fail · $W19 moved or changed during the run"
rm "$W19"; mv "$W19.moved" "$W19"; age_all "$W19"; printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W19"; has "the same base left in place lists both (control)" "$OUT" " warn · 2 dirs under $W19"
# the base replaced by another dir of the same spelling, its dirs moved back in (their identities kept): only the
# base's own identity tells (xreview #631 r4)
W20="$T/wt20"; mkbig "$W20/a"; age_all "$W20"
printf '#!/bin/sh\ncase "$3" in */a) mv "%s" "%s.old" && mkdir "%s" && mv "%s.old/a" "%s/a" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' \
  "$W20" "$W20" "$W20" "$W20" "$W20" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W20"; has "a base replaced in place, its dirs moved back, is a fail (r4)" "$OUT" "fail · $W20 moved or changed during the run"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; age_all "$W20"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W20"; has "the new base left alone lists its dir (control)" "$OUT" " warn · 1 dirs under $W20"
# the base as given is walked by the kernel: "file/.." is refused there, though realpath folds it (r4)
W21="$T/wt21"; mkbig "$W21/a"; age_all "$W21"; : > "$T/blk21"
run DREAMTEAM_SRVWT_BASE="$T/blk21/../wt21"; has "a base spelled through a file is a fail, not the dir it folds to (r4)" "$OUT" "fail · could not stat $T/blk21/../wt21: Not a directory"
mkdir -p "$T/dir21"
run DREAMTEAM_SRVWT_BASE="$T/dir21/../wt21"; has "the same spelled through a dir is read (control)" "$OUT" " warn · 1 dirs under $W21"
# ... and must still walk in the final pass: a component turned into a file during the run is a fail (r4)
printf '#!/bin/sh\ncase "$3" in */a) rmdir "%s" && : > "%s" ;; esac\nprintf "3000\\t%%s\\n" "$3"\n' "$T/dir21" "$T/dir21" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$T/dir21/../wt21"; has "a base spelling that stops walking during the run is a fail (r4)" "$OUT" "fail · $W21 moved or changed during the run"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
# stated limits, pinned (r4): a file of the dir held open through a hard link outside it is not seen; a dir dropped
# before its owner is read (here: recent) never has its config read, so an unreadable one there is not a fail
W22="$T/wt22"; mkbig "$W22/repo"; age_all "$W22"; ln "$W22/repo/blob" "$T/elsewhere22"; cp -a "$P" "$T/proc-hl"
mkdir -p "$T/proc-hl/99/fd"; ln -s / "$T/proc-hl/99/cwd"; ln -s "$T/elsewhere22" "$T/proc-hl/99/fd/4"
run DREAMTEAM_SRVWT_BASE="$W22" DREAMTEAM_SRVWT_PROC="$T/proc-hl"; has "a hard link outside the dir held open is not seen (limit, pinned)" "$OUT" " warn · 1 dirs under $W22"
W23="$T/wt23"; mkbig "$W23/fresh"; mkdir -p "$W23/fresh/.git"; ln -s /dev/null "$W23/fresh/.git/config"
run DREAMTEAM_SRVWT_BASE="$W23"; has "a recent dir's unreadable config is never read: ok (limit, pinned)" "$OUT" " ok · no dir under $W23"
# xreview #631 r5. (a) The raw spelling is walked before absence is accepted: "file/../<absent>" is a fail, not "no
# base"; "dir/../<absent>" is absent (control); "<absent>/../<present>" names no dir the kernel can reach: a fail.
run DREAMTEAM_SRVWT_BASE="$T/blk21/../absent26"; has "an absent base spelled through a file is a fail (r5)" "$OUT" "fail · could not stat $T/blk21/../absent26: Not a directory"
mkdir -p "$T/dir26"
run DREAMTEAM_SRVWT_BASE="$T/dir26/../absent26"; has "an absent base spelled through a dir is ok, no base (control)" "$OUT" " ok · no $T/absent26 on this host"
run DREAMTEAM_SRVWT_BASE="$T/absent26/../wt21"; has "a base spelled through an absent dir is a fail (r5)" "$OUT" "fail · $T/absent26/../wt21 and its resolved path $W21 are not the same dir"
# (b) a process chrooted into the dir holds it whatever its cwd; a root that cannot be read is unknown
W27="$T/wt27"; mkbig "$W27/a"; age_all "$W27"; cp -a "$P" "$T/proc-root"
mkdir -p "$T/proc-root/99"; ln -s / "$T/proc-root/99/cwd"; ln -s "$W27/a" "$T/proc-root/99/root"
run DREAMTEAM_SRVWT_BASE="$W27" DREAMTEAM_SRVWT_PROC="$T/proc-root"; has "a process chrooted into the dir keeps it out (r5)" "$OUT" " ok · no dir under $W27"
rm "$T/proc-root/99/root"; ln -s / "$T/proc-root/99/root"
run DREAMTEAM_SRVWT_BASE="$W27" DREAMTEAM_SRVWT_PROC="$T/proc-root"; has "the same process rooted at / does not (control)" "$OUT" " warn · 1 dirs under $W27"
rm "$T/proc-root/99/root"; : > "$T/proc-root/99/root"
run DREAMTEAM_SRVWT_BASE="$W27" DREAMTEAM_SRVWT_PROC="$T/proc-root"; has "a root that cannot be read is unknown (r5)" "$OUT" "1 by the process table"
# (c) a kernel reference with no path (a bound UNIX socket, inotify, io_uring) is not seen (limit, pinned)
cp -a "$P" "$T/proc-sock"; mkdir -p "$T/proc-sock/99/fd"; ln -s / "$T/proc-sock/99/cwd"; ln -s 'socket:[4242]' "$T/proc-sock/99/fd/4"
ln -s 'anon_inode:inotify' "$T/proc-sock/99/fd/5"
run DREAMTEAM_SRVWT_BASE="$W27" DREAMTEAM_SRVWT_PROC="$T/proc-sock"; has "a pathless fd is not seen (limit, pinned)" "$OUT" " warn · 1 dirs under $W27"
# (d) the final pass runs with no row: a lane list gone bad, or a base spelling that stopped walking, while a dir under
#     the floor was measured, still fails the run
W28="$T/wt28"; mkbig "$W28/small"; age_all "$W28"; cp "$T/lanes" "$T/lanes-du28"
printf '#!/bin/sh\ncp "$DU_BAD" "$DU_LANES"\nprintf "5\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W28" DU_LANES="$T/lanes-du28" DU_BAD="$T/lanes-du-bad" DREAMTEAM_SRVWT_LANES="$T/lanes-du28"
has "a lane list gone bad with no row listed is a fail (r5)" "$OUT" "fail · the lane registry has 1 malformed record(s)"
mkdir -p "$T/dir28"
printf '#!/bin/sh\nrmdir "%s" && : > "%s"\nprintf "5\\t%%s\\n" "$3"\n' "$T/dir28" "$T/dir28" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$T/dir28/../wt28"; has "a base spelling that stops walking with no row listed is a fail (r5)" "$OUT" "fail · $W28 moved or changed during the run"
printf '#!/bin/sh\nprintf "5\\t%%s\\n" "$3"\n' > "$T/dubin/du"; rm -f "$T/dir28"; mkdir -p "$T/dir28"; cp "$T/lanes" "$T/lanes-du28"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$T/dir28/../wt28" DREAMTEAM_SRVWT_LANES="$T/lanes-du28"; has "the same small dir with nothing changed is ok (control)" "$OUT" " ok · no dir under $W28"
# ... and a base made searchable but unreadable while a dir under the floor was measured is a fail (xreview #631 r6);
#     as root it reads, so only where the mode bites
W29="$T/wt29"; mkbig "$W29/small"; age_all "$W29"
printf '#!/bin/sh\nchmod 0111 "%s"\nprintf "5\\t%%s\\n" "$3"\n' "$W29" > "$T/dubin/du"
chmod 0111 "$W29"
if ! ls "$W29" >/dev/null 2>&1; then
  chmod 0755 "$W29"
  run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W29"; has "a base made unreadable during the run, no row listed, is a fail (r6)" "$OUT" "fail · could not read $W29: Permission denied"
else
  ok "a base made unreadable during the run: skipped here (the mode does not bite for this user)"
fi
chmod 0755 "$W29"; printf '#!/bin/sh\nprintf "5\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$W29"; has "the same base left readable is ok (control)" "$OUT" " ok · no dir under $W29"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
# --- xreview #631 r7 ------------------------------------------------------------------------------------------------
# a lane cwd is walked by the kernel as recorded, like the base: realpath folds "<unsearchable dir>/.." and "file/.."
# by text, so the dir it folds to would be protected by a spelling the kernel refuses (r7); as root the mode does not bite
mkdir -p "$T/locked7" "$T/open7" "$T/else7"; : > "$T/file7"
cp "$T/lanes" "$T/lanes-l7"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/locked7/../else7" >> "$T/lanes-l7"
chmod 000 "$T/locked7"
if ! ls "$T/locked7" >/dev/null 2>&1; then
  run DREAMTEAM_SRVWT_LANES="$T/lanes-l7"; has "a lane cwd through an unsearchable dir and .. is a fail (r7)" "$OUT" "fail · a lane's cwd could not be resolved (Permission denied)"
else
  ok "a lane cwd through an unsearchable dir: skipped here (the mode does not bite for this user)"
fi
chmod 755 "$T/locked7"
cp "$T/lanes" "$T/lanes-o7"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/open7/../else7" >> "$T/lanes-o7"
run DREAMTEAM_SRVWT_LANES="$T/lanes-o7"; has "the same spelling through a searchable dir is a warn (control)" "$OUT" " warn · 4 dirs under $W"
cp "$T/lanes" "$T/lanes-f7"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/file7/../else7" >> "$T/lanes-f7"
run DREAMTEAM_SRVWT_LANES="$T/lanes-f7"; has "a lane cwd spelled file/.. over a dir that exists is a fail (r7)" "$OUT" "fail · a lane's cwd as recorded and its resolved path are not the same dir"
cp "$T/lanes" "$T/lanes-g7"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/file7/../gone7" >> "$T/lanes-g7"
run DREAMTEAM_SRVWT_LANES="$T/lanes-g7"; has "file/.. over nothing holds nothing (control)" "$OUT" " warn · 4 dirs under $W"
# --- full run at #642's head, Python 3.14 -----------------------------------------------------------------------------
# a strict realpath refusal is not "nothing there": 3.14's strict realpath refuses "file/../dir" (3.12 folds it), and
# a dangling link before ".." is refused by both, while the text fold names a dir that exists; that is a fail on any
# version. Nothing at the fold holds nothing; a fold that cannot be looked at is unknown
mkdir -p "$T/else8"; ln -s "$T/missing8" "$T/dang8"
cp "$T/lanes" "$T/lanes-d8"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/dang8/../else8" >> "$T/lanes-d8"
run DREAMTEAM_SRVWT_LANES="$T/lanes-d8"; has "a lane cwd spelled dangling/.. over a dir that exists is a fail, on any Python" "$OUT" "fail · a lane's cwd as recorded and its resolved path are not the same dir"
cp "$T/lanes" "$T/lanes-e8"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/dang8/../gone8" >> "$T/lanes-e8"
run DREAMTEAM_SRVWT_LANES="$T/lanes-e8"; has "dangling/.. over nothing holds nothing (control)" "$OUT" " warn · 4 dirs under $W"
# the kernel stops at missing9 (nothing there); the text fold goes on to locked8/x8, which cannot be looked at
mkdir -p "$T/locked8"; ln -s "$T/missing9/../locked8/sub" "$T/dangl8"
cp "$T/lanes" "$T/lanes-u8"; printf 'l\th1\tno\tsid-l\t%s\tm\n' "$T/dangl8/../x8" >> "$T/lanes-u8"
chmod 000 "$T/locked8"
if ! ls "$T/locked8" >/dev/null 2>&1; then
  run DREAMTEAM_SRVWT_LANES="$T/lanes-u8"; has "a fold that cannot be looked at is a fail (unknown)" "$OUT" "fail · a lane's cwd could not be resolved (Permission denied)"
else
  ok "a fold that cannot be looked at: skipped here (the mode does not bite for this user)"
fi
chmod 755 "$T/locked8"
# --- xreview #640 r1 ------------------------------------------------------------------------------------------------
# (2) each git-state path counts on its own: one touched alone (its parent left old) keeps its dir out
W31="$T/wt31"
for g in head index logs refs old; do
  mkbig "$W31/g-$g"; mkdir -p "$W31/g-$g/.git/logs" "$W31/g-$g/.git/refs/heads"
  : > "$W31/g-$g/.git/HEAD"; : > "$W31/g-$g/.git/index"; : > "$W31/g-$g/.git/logs/HEAD"
done
age_all "$W31"
touch "$W31/g-head/.git/HEAD" "$W31/g-index/.git/index" "$W31/g-logs/.git/logs/HEAD" "$W31/g-refs/.git/refs/heads"
run DREAMTEAM_SRVWT_BASE="$W31"; has "one git-state path changed keeps its dir out, each alone (#640 r1)" "$OUT" " warn · 1 dirs under $W31"
for g in head index logs refs; do hasnt "not listed: g-$g (#640 r1)" "$(cat "$T/list.tsv")" $'\t'"g-$g"$'\t'; done
has "the same tree with its git state old is listed (control)" "$(cat "$T/list.tsv")" $'\tg-old\t'
# (4) origin's owner/name before its name; the LONGEST owner-map prefix, not the first that matches
W30="$T/wt30"; mkbig "$W30/qual-x"; git_origin "$W30/qual-x" https://example.org/team/repo.git; mkbig "$W30/site-assistant-build"
age_all "$W30"
printf 'repo\tlane-b\nteam/repo\tlane-a\nsite\tlane-c\nsite-assistant\tlane-d\n' > "$T/owners30"
run DREAMTEAM_SRVWT_BASE="$W30" DREAMTEAM_SRVWT_OWNERS="$T/owners30"
has "origin's owner/name is looked up before its name (#640 r1)" "$(cat "$T/list.tsv")" $'lane-a\t2\tqual-x'
has "the longest owner-map prefix names the owner (#640 r1)" "$(cat "$T/list.tsv")" $'lane-d\t2\tsite-assistant-build'
# (3) a thread's root is read like its cwd: a thread chrooted into a dir holds it, its leader and cwd elsewhere
cp -a "$P" "$T/proc-troot"; mkdir -p "$T/proc-troot/97/task/98"
ln -s / "$T/proc-troot/97/cwd"; ln -s / "$T/proc-troot/97/root"; ln -s / "$T/proc-troot/97/task/98/cwd"
ln -s "$W/orphan" "$T/proc-troot/97/task/98/root"
run DREAMTEAM_SRVWT_PROC="$T/proc-troot"; has "a thread chrooted into a dir holds it (#640 r1)" "$OUT" " warn · 3 dirs under $W"
hasnt "the dir a thread is chrooted in is not listed (#640 r1)" "$(cat "$T/list.tsv")" $'\torphan\t'
ln -sfn / "$T/proc-troot/97/task/98/root"
run DREAMTEAM_SRVWT_PROC="$T/proc-troot"; has "the same thread rooted at / does not hold it (control)" "$OUT" " warn · 4 dirs under $W"
# (5) the size is this filesystem's only: du is asked for -skx (a mounted child is not counted)
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/du-args" > "$T/dubin/du"; rm -f "$T/du-args"
run PATH="$T/dubin:$PATH"; chk "du is asked for this filesystem only, -skx (#640 r1)" "$(sort -u "$T/du-args")" "-skx"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
# (1) recency is by mtime: a metadata-only change (chmod: the ctime moves) is not seen, the stated limit, pinned
W32="$T/wt32"; mkbig "$W32/meta"; age_all "$W32"; chmod 600 "$W32/meta/blob"
run DREAMTEAM_SRVWT_BASE="$W32"; has "a chmod alone does not make a dir recent: the stated limit (#640 r1)" "$OUT" " warn · 1 dirs under $W32"
grep -q 'a metadata-only change such as a chmod are not seen' "$HERE/docs/CHECKS.md" && ok "CHECKS.md says a metadata-only change is not seen (#640 r1)" || bad "CHECKS.md says a metadata-only change is not seen (#640 r1)"
grep -q 'neither is a change of metadata only' "$HERE/scripts/lib/srv_wt_stale.py" && ok "the measurer says a metadata-only change is not seen (#640 r1)" || bad "the measurer says a metadata-only change is not seen (#640 r1)"
# --- xreview #640 r2 ------------------------------------------------------------------------------------------------
# (1) the run's own files never go under the base, spelled directly or through an alias of it; nothing is written there
before=$(snap)
run DREAMTEAM_SRVWT_OUT="$W/results.tsv"; has "a list file under the base is a fail (#640 r2)" "$OUT" "fail · the list file $W/results.tsv is under $W: the check never writes there"
run DREAMTEAM_SRVWT_ERR="$W/sub-err"; has "a stderr file under the base is a fail (#640 r2)" "$OUT" "fail · the stderr file $W/sub-err is under $W: the check never writes there"
run DREAMTEAM_SRVWT_OUT="$T/alias/results.tsv"; has "a list file under an alias of the base is a fail (#640 r2)" "$OUT" "fail · the list file $T/alias/results.tsv is under $W"
chk "nothing was written under the base by those runs (#640 r2)" "$(snap)" "$before"
run DREAMTEAM_SRVWT_OUT="$T/wt-sibling.tsv"; has "a list file beside the base, its name sharing the prefix, is not under it (control)" "$OUT" " warn · 4 dirs under $W"
# --- xreview #640 r3 ------------------------------------------------------------------------------------------------
# (1) the publisher's checks dir under the base (directly or through an alias): a fail that is NOT published, exit 1,
#     and nothing is made there
before=$(snap)
run DREAMTEAM_CHECKS_DIR="$W/checks"; chk "a checks dir under the base: not published, rc 1 (#640 r3)" "$RC" 1
has "a checks dir under the base says why on stderr (#640 r3)" "$OUT" "srv-wt-stale: the checks dir $W/checks is under $W: the check never writes there; not published"
run DREAMTEAM_CHECKS_DIR="$T/alias/checks"; chk "a checks dir under an alias of the base: not published, rc 1 (#640 r3)" "$RC" 1
has "and it is refused by its resolved path, under the base (#641 r1: not only by identity)" "$OUT" "the checks dir $T/alias/checks is under $W: the check never writes there"
#     a base that does not exist has no identity to compare: its spelling alone keeps a checks dir under it out (#641 r1)
run DREAMTEAM_SRVWT_BASE="$T/absent31" DREAMTEAM_CHECKS_DIR="$T/absent31/checks"; chk "a checks dir under an absent base: not published, rc 1 (#641 r1)" "$RC" 1
has "and says why (#641 r1)" "$OUT" "the checks dir $T/absent31/checks is under $T/absent31: the check never writes there"
[ ! -e "$T/absent31" ] && ok "the absent base was not made (#641 r1)" || bad "the absent base was made: $(ls -A "$T/absent31")"
chk "nothing was made under the base by those runs (#640 r3)" "$(snap)" "$before"
[ ! -e "$W/checks" ] && ok "no checks dir appeared under the base (#640 r3)" || bad "a checks dir appeared under the base"
# r4: the checks dir is checked before anything else can return: with the list file, the stderr file or a bad setting
#     failing first, nothing is still published under the base
before=$(snap)
run DREAMTEAM_CHECKS_DIR="$W/checks" DREAMTEAM_SRVWT_OUT="$W/results.tsv"; chk "a checks dir and a list file under the base: not published, rc 1 (#640 r4)" "$RC" 1
run DREAMTEAM_CHECKS_DIR="$W/checks" DREAMTEAM_SRVWT_ERR="$W/e"; chk "a checks dir and a stderr file under the base: not published, rc 1 (#640 r4)" "$RC" 1
run DREAMTEAM_CHECKS_DIR="$W/checks" DREAMTEAM_SRVWT_QUIET_HOURS=abc; chk "a checks dir under the base with a bad setting: not published, rc 1 (#640 r4)" "$RC" 1
has "the bad-setting run says why on stderr (#640 r4)" "$OUT" "the checks dir $W/checks is under $W: the check never writes there; not published"
chk "nothing was made under the base by the combined runs (#640 r4)" "$(snap)" "$before"
[ ! -e "$W/checks" ] && ok "still no checks dir under the base (#640 r4)" || bad "a checks dir appeared under the base (r4)"
run DREAMTEAM_SRVWT_QUIET_HOURS=abc; has "a bad setting with the checks dir elsewhere is published as a fail (control)" "$OUT" "fail · bad setting"
chk "that fail is published, rc 0 (control)" "$RC" 0
run DREAMTEAM_SRVWT_BASE=/ DREAMTEAM_CHECKS_DIR="$T/checks"; chk "a base of / holds every checks dir: not published, rc 1 (#640 r4)" "$RC" 1
has "and says it is under / (#641 r1: not only by identity)" "$OUT" "the checks dir $T/checks is under /: the check never writes there"
before=$(snap)
run DREAMTEAM_CHECKS_DIR="$W"; chk "a checks dir that IS the base: not published, rc 1 (#640 r4)" "$RC" 1
has "and says it is under the base (#641 r1: not only by identity)" "$OUT" "the checks dir $W is under $W: the check never writes there"
chk "nothing was written into the base by it (#640 r4)" "$(snap)" "$before"
# r5: a base whose name ends in a newline is resolved with every byte ($( ) would strip it and the guard compare
#     another path): a checks dir under it is refused, nothing made
WNL="$T/wtnl"$'\n'; mkdir -p "$WNL"
run DREAMTEAM_SRVWT_BASE="$WNL" DREAMTEAM_CHECKS_DIR="$WNL/checks"; chk "a checks dir under a base named with a trailing newline: not published, rc 1 (#640 r5)" "$RC" 1
[ -z "$(ls -A "$WNL")" ] && ok "nothing was made in that base (#640 r5)" || bad "something was made in the newline-named base: $(ls -A "$WNL")"
run DREAMTEAM_SRVWT_BASE="$WNL"; chk "the same base with the checks dir elsewhere is published, rc 0 (control)" "$RC" 0
has "and reads as an empty base (control)" "$OUT" " ok · no dir under $T/wtnl\\x0a is over"
#     the guard runs again just before publishing: a link into the base put in place of a missing part of the checks
#     dir while the measurer ran is refused (du makes it), nothing made under the base
rm -f "$T/cklink"; before=$(snap)
printf '#!/bin/sh\n[ -e "%s" ] || ln -s "%s" "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/cklink" "$W" "$T/cklink" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_CHECKS_DIR="$T/cklink/checks"; chk "a checks dir linked into the base during the run: not published, rc 1 (#640 r5)" "$RC" 1
chk "nothing was made under the base by it (#640 r5)" "$(snap)" "$before"
rm -f "$T/cklink"; printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_CHECKS_DIR="$T/cklink/checks"; chk "the same checks dir with no link made is published, rc 0 (control)" "$RC" 0
rm -rf "$T/cklink"
#     the measurer's own writers check their dir again: a link into the base put in place of the list file's dir, or
#     the stderr file's, during the run is never written through
rm -rf "$T/olink"; before=$(snap)
printf '#!/bin/sh\n[ -e "%s" ] || ln -s "%s" "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/olink" "$W" "$T/olink" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/olink/list.tsv"; has "a list dir linked into the base during the run is not written through (#640 r5)" "$OUT" \
  "fail · the list could not be written (its dir is now under the base)"
chk "nothing was written under the base by it (#640 r5)" "$(snap)" "$before"
rm -f "$T/olink"; printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/olink/list.tsv"; has "the same list dir with no link made is a warn (control)" "$OUT" " warn · 5 dirs under $W"
[ -s "$T/olink/list.tsv" ] && ok "and its list is written there (control)" || bad "the control's list was not written"
rm -rf "$T/olink"; cp "$C/scripts/lane-registry.sh" "$T/lr-saved"; before=$(snap)
printf '#!/bin/bash\nif [ -L "%s" ]; then echo boom >&2; exit 3; fi\ncat "%s"\n' "$T/elink" "$T/lanes" > "$C/scripts/lane-registry.sh"
printf '#!/bin/sh\n[ -e "%s" ] || ln -s "%s" "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/elink" "$W" "$T/elink" > "$T/dubin/du"
run_copy PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_ERR="$T/elink/err"
has "a reader failing after its stderr dir was linked into the base: a fail (#640 r5)" "$OUT" "lane-registry.sh list exit 3"
hasnt "its stderr is not kept through the link (#640 r5)" "$OUT" "(its stderr is in"
chk "nothing was written under the base by it (#640 r5)" "$(snap)" "$before"
rm -f "$T/elink"; printf '#!/bin/bash\nif [ -e "%s" ]; then echo boom >&2; exit 3; fi\n: > "%s"\ncat "%s"\n' "$T/lr-n" "$T/lr-n" "$T/lanes" > "$C/scripts/lane-registry.sh"; rm -f "$T/lr-n"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run_copy PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_ERR="$T/elink/err"; has "the same failing reader with no link keeps its stderr (control)" "$OUT" "(its stderr is in $T/elink/err)"
cp "$T/lr-saved" "$C/scripts/lane-registry.sh"; rm -rf "$T/elink" "$T/lr-n"
#     the base itself moved during the run (#640 r6): a reader that renames the base and links its old spelling to the
#     new place, then fails. The stderr destination is inside the moved dir: the base as given now resolves there, and
#     its identity is that dir's, so nothing is written into it. The same rename with no link left behind (the spelling
#     now absent) is caught by identity alone; control: a dir of that name that never was the base keeps the stderr.
MV="$T/wmv"; rm -rf "$MV" "$MV.moved"; mkdir -p "$MV/a"; cp "$C/scripts/lane-registry.sh" "$T/lr-saved"
printf '#!/bin/bash\nmv "%s" "%s.moved" && ln -s "%s.moved" "%s"\necho boom >&2; exit 3\n' "$MV" "$MV" "$MV" "$MV" > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$MV" DREAMTEAM_SRVWT_ERR="$MV.moved/err"
has "a base moved and linked during the run, then a failing reader: a fail (#640 r6)" "$OUT" "lane-registry.sh list exit 3"
hasnt "its stderr is not kept in the moved base (#640 r6)" "$OUT" "(its stderr is in"
chk "nothing was written into the moved base (#640 r6)" "$(ls -A "$MV.moved" | tr '\n' ' ')" "a "
rm -rf "$MV" "$MV.moved"; mkdir -p "$MV/a"
printf '#!/bin/bash\nmv "%s" "%s.moved"\necho boom >&2; exit 3\n' "$MV" "$MV" > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$MV" DREAMTEAM_SRVWT_ERR="$MV.moved/err"
hasnt "a base renamed during the run with no link left: its stderr is not kept in it (#640 r6)" "$OUT" "(its stderr is in"
chk "nothing was written into the renamed base (#640 r6)" "$(ls -A "$MV.moved" | tr '\n' ' ')" "a "
rm -rf "$MV" "$MV.moved"; mkdir -p "$MV/a" "$MV.moved"
printf '#!/bin/bash\necho boom >&2; exit 3\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$MV" DREAMTEAM_SRVWT_ERR="$MV.moved/err"
has "the same failing reader with no move keeps its stderr in that dir (control)" "$OUT" "(its stderr is in $MV.moved/err)"
cp "$T/lr-saved" "$C/scripts/lane-registry.sh"; rm -rf "$MV" "$MV.moved"
#     the publisher too (#641 r1): a base renamed while the measurer ran, the checks dir inside the moved dir, is never
#     published in (the base's own dir by identity); control: an unrelated dir of that name
PM="$T/pmv"; rm -rf "$PM" "$PM.moved"; mkdir -p "$PM/a"; cp "$C/scripts/lane-registry.sh" "$T/lr-saved"
printf '#!/bin/bash\nmv "%s" "%s.moved"\necho boom >&2; exit 3\n' "$PM" "$PM" > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$PM" DREAMTEAM_CHECKS_DIR="$PM.moved/checks" DREAMTEAM_SRVWT_ERR="$PM.moved/err"
chk "a base renamed during the run, the checks dir in the moved dir: not published, rc 1 (#641 r1)" "$RC" 1
chk "nothing was published into the renamed base (#641 r1)" "$(ls -A "$PM.moved" | tr '\n' ' ')" "a "
rm -rf "$PM" "$PM.moved"; mkdir -p "$PM/a" "$PM.moved"
printf '#!/bin/bash\necho boom >&2; exit 3\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$PM" DREAMTEAM_CHECKS_DIR="$PM.moved/checks" DREAMTEAM_SRVWT_ERR="$PM.moved/err"
chk "the same checks dir with no move is published, rc 0 (control)" "$RC" 0
cp "$T/lr-saved" "$C/scripts/lane-registry.sh"; rm -rf "$PM" "$PM.moved"
#     a destination spelled through a link and .. (#641 r2): the kernel follows the link first, then ..; resolving the
#     text first (abspath) put it outside the base while the write went in. The list file, the stderr file and the
#     checks dir, each so spelled, are refused and nothing is made in the base; control: the same spelling through a
#     link to a dir outside it is written
JB="$T/wj"; rm -rf "$JB" "$T/wjo" "$T/jump" "$T/jumpo"; mkdir -p "$JB/sub" "$T/wjo/sub"
ln -s "$JB/sub" "$T/jump"; ln -s "$T/wjo/sub" "$T/jumpo"
run DREAMTEAM_SRVWT_BASE="$JB" DREAMTEAM_SRVWT_OUT="$T/jump/../list.tsv"
has "a list file spelled through a link into the base and .. is a fail (#641 r2)" "$OUT" "fail · the list file $T/jump/../list.tsv is under $JB: the check never writes there"
run DREAMTEAM_SRVWT_BASE="$JB" DREAMTEAM_SRVWT_ERR="$T/jump/../err"
has "a stderr file spelled through a link into the base and .. is a fail (#641 r2)" "$OUT" "fail · the stderr file $T/jump/../err is under $JB: the check never writes there"
run DREAMTEAM_SRVWT_BASE="$JB" DREAMTEAM_CHECKS_DIR="$T/jump/../checks"; chk "a checks dir spelled through a link into the base and ..: not published, rc 1 (#641 r2)" "$RC" 1
chk "nothing was made in the base by those three (#641 r2)" "$(ls -A "$JB" | tr '\n' ' ')" "sub "
run DREAMTEAM_SRVWT_BASE="$JB" DREAMTEAM_SRVWT_OUT="$T/jumpo/../list.tsv"; chk "the same spelling through a link outside the base: published, rc 0 (control)" "$RC" 0
[ -e "$T/wjo/list.tsv" ] && ok "and its list is written where the kernel puts it (control)" || bad "the control's list was not written in $T/wjo"
rm -rf "$JB" "$T/wjo" "$T/jump" "$T/jumpo"
#     a destination spelled through a missing dir of the base and .. out of it (#641 r3): creating it by its spelling
#     made that missing dir under the base on the way. The list file, the stderr file and the checks dir so spelled are
#     written where they resolve, outside, and nothing is made in the base
NB="$T/wn"; rm -rf "$NB" "$T/wnout"; mkdir -p "$NB/sub"
run DREAMTEAM_SRVWT_BASE="$NB" DREAMTEAM_SRVWT_OUT="$NB/new/../../wnout/list.tsv"; chk "a list file spelled through a missing dir of the base and .. out of it: published, rc 0 (#641 r3)" "$RC" 0
[ -e "$T/wnout/list.tsv" ] && ok "and its list is written where it resolves (#641 r3)" || bad "the list was not written in $T/wnout"
[ ! -e "$NB/new" ] && ok "the list file made nothing in the base (#641 r3)" || { bad "the list file made $NB/new"; rm -rf "$NB/new"; }
run DREAMTEAM_SRVWT_BASE="$NB" DREAMTEAM_CHECKS_DIR="$NB/new/../../wnout/checks"; chk "a checks dir so spelled: published, rc 0 (#641 r3)" "$RC" 0
[ -e "$T/wnout/checks/srv-wt-stale-serialhub.line" ] && ok "and its line is written where it resolves (#641 r3)" || bad "no line in $T/wnout/checks"
[ ! -e "$NB/new" ] && ok "the checks dir made nothing in the base (#641 r3)" || { bad "the checks dir made $NB/new"; rm -rf "$NB/new"; }
cp "$C/scripts/lane-registry.sh" "$T/lr-saved"; printf '#!/bin/bash\necho boom >&2; exit 3\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$NB" DREAMTEAM_SRVWT_ERR="$NB/new/../../wnout/err"
has "a stderr file so spelled is kept, and named, where it resolves (#641 r3, r4)" "$OUT" "(its stderr is in $T/wnout/err)"
[ -e "$T/wnout/err" ] && ok "and the err file is there (#641 r3)" || bad "no err file in $T/wnout"
[ ! -e "$NB/new" ] && ok "the stderr file made nothing in the base (#641 r3)" || { bad "the stderr file made $NB/new"; rm -rf "$NB/new"; }
cp "$T/lr-saved" "$C/scripts/lane-registry.sh"
rm -rf "$NB" "$T/wnout"
#     and the sidecar's items are read from the list where it was written, not through its spelling (#641 r3)
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; rm -rf "$T/wnout2"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$W/new/../../wnout2/list.tsv"; has "a list so spelled under the real base: a warn (#641 r3)" "$OUT" " warn · 5 dirs under $W"
chk "and the sidecar carries its five items (#641 r3)" "$(jq -r '.items | length' "$T/checks/srv-wt-stale-serialhub.json")" 5
has "and the line names the list where it was written (#641 r4)" "$OUT" "; list $T/wnout2/list.tsv; review candidates"
lp=${OUT#*; list }; lp=${lp%%; review candidates*}; [ -r "$lp" ] && ok "and that path opens (#641 r4)" || bad "the named list path does not open: $lp"
[ ! -e "$W/new" ] && ok "and nothing was made in the base (#641 r3)" || { bad "the list made $W/new"; rm -rf "$W/new"; }
rm -rf "$T/wnout2"
#     the list is named by the path its writer used (#641 r5): a link in the list's dir repointed while du ran (both
#     places outside the base) gives the new place in the line, and that path opens
rm -rf "$T/oa" "$T/ob" "$T/olk"; mkdir -p "$T/oa" "$T/ob"; ln -s "$T/oa" "$T/olk"
printf '#!/bin/sh\nln -sfn "%s" "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/ob" "$T/olk" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/olk/list.tsv"; has "a list dir repointed while du ran: the line names where the list was written (#641 r5)" "$OUT" "; list $T/ob/list.tsv; review candidates"
[ -r "$T/ob/list.tsv" ] && [ ! -e "$T/oa/list.tsv" ] && ok "and the list is there, not at the old place (#641 r5)" || bad "the list is not where the line says"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; rm -rf "$T/oa" "$T/ob" "$T/olk"
#     a destination that is this check's own published file (#641 r5): the publisher would overwrite it, and the line
#     would name a file holding something else. A fail is published, the measurer not run; an alias of the checks dir
#     counts; the list and the stderr file being one file is the same fail; control: another file in the checks dir
L1="$T/checks/srv-wt-stale-serialhub"; ln -sfn "$T/checks" "$T/chkalias"
run DREAMTEAM_SRVWT_OUT="$L1.line"; has "a list file that is the check's .line: a fail (#641 r5)" "$OUT" "fail · the list file is this check's own .line file in the checks dir: it would be overwritten"
chk "and the .line holds that line, not a list (#641 r5)" "$(cut -c1-5 "$L1.line")" "CHECK"
run DREAMTEAM_SRVWT_OUT="$T/chkalias/srv-wt-stale-serialhub.json"; has "a list file that is the check's .json through an alias of the checks dir: a fail (#641 r5)" "$OUT" "fail · the list file is this check's own .json file in the checks dir"
run DREAMTEAM_SRVWT_ERR="$L1.line"; has "a stderr file that is the check's .line: a fail (#641 r5)" "$OUT" "fail · the stderr file is this check's own .line file in the checks dir"
run DREAMTEAM_SRVWT_OUT="$T/same" DREAMTEAM_SRVWT_ERR="$T/same"; has "the list file and the stderr file one file: a fail (#641 r5)" "$OUT" "fail · the list file and the stderr file are one file"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/checks/list.tsv"; has "another file in the checks dir is a list as usual (control)" "$OUT" " warn · 5 dirs under $W"
rm -f "$T/chkalias" "$T/checks/list.tsv" "$T/same"
# --- #642 whole harness: three mutants no case saw ------------------------------------------------------------------
#     (a) a clash is a fail with the measurer NOT run: the list and the stderr file one file, nothing is written there
run DREAMTEAM_SRVWT_OUT="$T/same" DREAMTEAM_SRVWT_ERR="$T/same"; has "one file again: a fail" "$OUT" "fail · the list file and the stderr file are one file"
chk "and the measurer did not run: nothing was written to that file" "$([ -e "$T/same" ] && echo written || echo none)" "none"
rm -f "$T/same"
#     (b) the list's path in the line is a field: a backslash in its dir is doubled, as every path in a fact is
mkdir -p "$T/o\\b"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/o\\b/list.tsv"; has "a list path with a backslash is named escaped" "$OUT" "; list $T/o\\\\b/list.tsv; review candidates"
rm -rf "$T/o\\b"
#     (c) the base given as a link and repointed during the run onto a destination's dir: that dir is not under the
#     base as first resolved, nor under its identity, but the base as given now resolves there. Repointed while du
#     ran, the base check after du fails the run before any list is written; repointed by a failing lane-registry
#     reader, the stderr writer's own re-check of the base as given is what refuses it
rm -rf "$T/bl" "$T/b2"; mkdir -p "$T/b2"; ln -s "$W" "$T/bl"
printf '#!/bin/sh\nln -sfn "%s" "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/b2" "$T/bl" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$T/bl" DREAMTEAM_SRVWT_OUT="$T/b2/list.tsv"
has "a base link repointed onto the list's dir while du ran: a fail" "$OUT" "moved or changed during the run"
chk "and no list is in the dir the base now names" "$([ -e "$T/b2/list.tsv" ] && echo written || echo none)" "none"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; rm -rf "$T/bl" "$T/b2"; mkdir -p "$T/b2"; ln -s "$W" "$T/bl"
cp "$C/scripts/lane-registry.sh" "$T/lr-saved2"
printf '#!/bin/bash\nln -sfn "%s" "%s"\necho boom >&2; exit 3\n' "$T/b2" "$T/bl" > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$T/bl" DREAMTEAM_SRVWT_ERR="$T/b2/err"
has "a base link repointed by a failing reader: a fail" "$OUT" "lane-registry.sh list exit 3"
hasnt "its stderr is not kept where the base now resolves" "$OUT" "(its stderr is in"
chk "and nothing was written there" "$(ls -A "$T/b2" | tr '\n' ' ')" ""
rm -rf "$T/bl" "$T/b2"; mkdir -p "$T/b2"; ln -s "$W" "$T/bl"
printf '#!/bin/bash\necho boom >&2; exit 3\n' > "$C/scripts/lane-registry.sh"
run_copy DREAMTEAM_SRVWT_BASE="$T/bl" DREAMTEAM_SRVWT_ERR="$T/b2/err"
has "the same failing reader, the link left alone, keeps its stderr there (control)" "$OUT" "(its stderr is in $T/b2/err)"
cp "$T/lr-saved2" "$C/scripts/lane-registry.sh"
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; rm -rf "$T/bl" "$T/b2"; mkdir -p "$T/b2"; ln -s "$W" "$T/bl"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_BASE="$T/bl" DREAMTEAM_SRVWT_OUT="$T/b2/list.tsv"
has "the same base link left alone: the list is written there (control)" "$OUT" "; list $T/b2/list.tsv; review candidates"
rm -rf "$T/bl" "$T/b2"
#     and again after the measurer: a link in the list's dir repointed onto the checks dir while du ran put the list on
#     the .line; the line published is that fail, naming no list
rm -rf "$T/ca" "$T/clk"; mkdir -p "$T/ca"; ln -s "$T/ca" "$T/clk"
printf '#!/bin/sh\nln -sfn "%s" "%s"\nprintf "3000\\t%%s\\n" "$3"\n' "$T/checks" "$T/clk" > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/clk/srv-wt-stale-serialhub.line"; has "a list dir repointed onto the checks dir while du ran: a fail (#641 r5)" "$OUT" "fail · the list file is this check's own .line file in the checks dir: it would be overwritten"
hasnt "and the line names no list (#641 r5)" "$OUT" "; list "
printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"; rm -rf "$T/ca" "$T/clk"
#     a checks dir of / (#641 r6): its files are /<name>.line and .json, never //<name>.line, so a list file there is the
#     same clash. Run only where this user cannot write in /: the line is on stdout before the publisher writes, and
#     nothing is written (the measurer is not run, the publish fails)
if [ -w / ]; then bad "the checks-dir-/ case needs a / this user cannot write: not run"
else
  run DREAMTEAM_CHECKS_DIR=/ DREAMTEAM_SRVWT_OUT=/srv-wt-stale-serialhub.line
  has "a list file that is the .line of a checks dir of /: a fail (#641 r6)" "$OUT" "fail · the list file is this check's own .line file in the checks dir: it would be overwritten"
  run DREAMTEAM_CHECKS_DIR=/ DREAMTEAM_SRVWT_ERR=/srv-wt-stale-serialhub.json
  has "a stderr file that is the .json of a checks dir of /: a fail (#641 r6)" "$OUT" "fail · the stderr file is this check's own .json file in the checks dir"
fi
#     a list dir whose ancestor cannot be searched is unknown at the write's re-check: refused with that reason
mkdir -p "$T/nop"; chmod 000 "$T/nop"; printf '#!/bin/sh\nprintf "3000\\t%%s\\n" "$3"\n' > "$T/dubin/du"
run PATH="$T/dubin:$PATH" DREAMTEAM_SRVWT_OUT="$T/nop/sub/list.tsv"; has "a list dir that cannot be checked against the base is refused (#640 r6)" "$OUT" \
  "fail · the list could not be written (its dir could not be checked against the base)"
chmod 700 "$T/nop"; rm -rf "$T/nop"
# (2) an absent base: the list file under it is refused BEFORE the empty list is written, so the base stays absent
run DREAMTEAM_SRVWT_BASE="$T/absent30" DREAMTEAM_SRVWT_OUT="$T/absent30/results.tsv"
has "a list file under an absent base is a fail (#640 r3)" "$OUT" "fail · the list file $T/absent30/results.tsv is under $T/absent30: the check never writes there"
[ ! -e "$T/absent30" ] && ok "the absent base was not created (#640 r3)" || bad "the absent base was created"
run DREAMTEAM_SRVWT_BASE="$T/absent30"; has "the same absent base with the list elsewhere is ok (control)" "$OUT" " ok · no $T/absent30 on this host"
# (2) stdout is the line as published: under xpg_echo an escaped ESC stays \x1b (echo would decode it)
run BASHOPTS=xpg_echo DREAMTEAM_SRVWT_BASE="$W9" DREAMTEAM_SRVWT_OWNERS="$T/owners-dot"
has "under xpg_echo the base's ESC is still escaped on stdout (#640 r2)" "$OUT" '\x1bx over'
hasnt "under xpg_echo no raw ESC reaches stdout (#640 r2)" "$OUT" $'\e'
# what the list is: a sample, and the line's sums a summary of it (r2 points 5 and 7, stated where the CHECK is read)
grep -q 'listed per owner as a sample, never a lock' "$HERE/docs/CHECKS.md" && ok "CHECKS.md says the list is a sample (r3)" || bad "CHECKS.md says the list is a sample (r3)"
grep -q 'per-owner sums are a summary of it' "$HERE/scripts/lib/srv_wt_stale.py" && ok "the measurer says the sums are a summary (r3)" || bad "the measurer says the sums are a summary (r3)"
# --- the base reached through ANOTHER MOUNT of it (#642 post-merge r1, finding 1; ruled: enforce, never narrow). A
# bind of <base>/sub onto an alias is a second path to the base's own dir that realpath cannot see and the identity
# walk misses (the alias's ancestors are not the base). Each writer and the wrapper's checks-dir guard read the mount
# table (/proc/self/mountinfo): a destination dir whose mount is on the base's device and maps (mount root + the path
# under the mount point) at or under the base's place on that device is refused. The table that cannot be read or
# parsed refuses too (fail closed). The red case is a REAL bind mount in the test's own mount namespace; where no
# unprivileged namespace can be made it is SKIPPED with the reason, never passed (Sen 12-24 00:0x / 00:3x).
py() {   # py [env…]: the measurer alone, its own guards (the wrapper's are not in the way); line in $OUT
  OUT=$(env DREAMTEAM_SRVWT_BASE="$W" DREAMTEAM_SRVWT_PROC="$P" DREAMTEAM_SRVWT_LANES="$T/lanes" \
        DREAMTEAM_SRVWT_OWNERS="$T/owners" DREAMTEAM_SRVWT_MIN_MB=2 DREAMTEAM_SRVWT_OUT="$T/list.tsv" \
        DREAMTEAM_SRVWT_ERR="$T/err" "$@" python3 -I "$HERE/scripts/lib/srv_wt_stale.py" 2>&1); RC=$?
}
py DREAMTEAM_SRVWT_MOUNTINFO="$T/no-mountinfo"
has "the measurer: a mount table that cannot be read refuses the write (fail closed)" "$OUT" \
  "fail	the list file $T/list.tsv: the mount table could not be read, so its dir could not be checked against the base: the check never writes there"
printf '36 35 98:0 /mnt1 /mnt\n' > "$T/mi-short"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-short"
has "the measurer: a mount table line it cannot parse refuses the write (fail closed)" "$OUT" "the mount table could not be read"
{ grep -m1 ' / / ' /proc/self/mountinfo; printf '36 35 98:0 /mnt1 /mnt\n'; } > "$T/mi-mixed"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-mixed"
has "the measurer: one bad line among good ones refuses the write (never skipped)" "$OUT" "the mount table could not be read"
: > "$T/mi-empty"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-empty"
has "the measurer: an empty mount table refuses the write (fail closed)" "$OUT" "the mount table could not be read"
# r1 point 4: every line exactly the kernel's shape; one malformed line refuses the whole table
good=$(grep -m1 ' / / ' /proc/self/mountinfo)
for bad in '1 0 8:1 / / rw junk junk - ext4' 'x y 8:1 / / rw - ext4 /dev/sda rw' '1 0 8:1 / / rw - ext4 /dev/sda' \
           '1 0 8:1 / / rw - ext4 /dev/sda rw extra' '1 0 8:1 / relative rw - ext4 /dev/sda rw' '1 0 8:1 / / rw shared:1'; do
  printf '%s\n%s\n' "$good" "$bad" > "$T/mi-bad"
  py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-bad"
  has "the measurer: a malformed line refuses the table ($bad)" "$OUT" "the mount table could not be read"
done
# the extra line is a CHILD of the host's root line, with an id no host uses: a fixed "1 0" made the root's parent
# (1 on one lane host) appear in the table, so no root was found and the control refused there
gid=${good%% *}
printf '%s\n%s %s 8:1 / /mnt/a\\040-\\040b rw shared:1 master:2 - ext4 /dev/sda rw\n' "$good" "$((gid + 900000))" "$gid" > "$T/mi-okx"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-okx"
hasnt "the measurer: optional fields and an escaped ' - ' in a path parse (control)" "$OUT" "mount table"
# r2 points 1-4: an overlay's writes land in its upper AND work dirs, held by the kernel as mount objects that the
# table's option paths cannot be tied to (an escaped comma, a hidden upper mount); and a base on an overlay is backed
# by dirs a destination can reach from below. Neither is modelled: a dir on an overlay is never written, and a base on
# one refuses every write (fail closed). Upper and work dirs here are OUTSIDE the base: refused all the same.
mkdir -p "$T/ovl" "$T/low" "$T/up" "$T/ovw"
printf '%s\n%s %s 0:900 / %s rw - overlay ovl rw,lowerdir=%s,upperdir=%s,workdir=%s\n' "$good" "$((gid + 900001))" \
  "$gid" "$T/ovl" "$T/low" "$T/up" "$T/ovw" > "$T/mi-ovl"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-ovl" DREAMTEAM_SRVWT_OUT="$T/ovl/list.tsv"
has "the measurer: a list file on an overlay, its upper and work dirs outside the base, is refused (r2)" "$OUT" \
  "fail	the list file $T/ovl/list.tsv: its dir is on an overlay mount"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-ovl"
hasnt "the measurer: the same table, a list file off the overlay: it measures (control)" "$OUT" "overlay"
run DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-ovl" DREAMTEAM_CHECKS_DIR="$T/ovl"
chk "the wrapper: a checks dir on an overlay publishes nothing (rc 1, r2)" "$RC" 1
has "and the guard says why" "$OUT" "the checks dir $T/ovl: its dir is on an overlay mount"
printf '%s\n%s %s 0:901 / %s rw - overlay ovlb rw,lowerdir=%s,upperdir=%s,workdir=%s\n' "$good" "$((gid + 900002))" \
  "$gid" "$W" "$T/low" "$T/bup" "$T/bw" > "$T/mi-ovlb"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-ovlb"
has "the measurer: a base on an overlay refuses a list file off it (r2 point 4)" "$OUT" \
  "fail	the list file $T/list.tsv: the base is on an overlay mount"
run DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-ovlb"
chk "the wrapper: a base on an overlay publishes nothing (rc 1, r2 point 4)" "$RC" 1
has "and the guard says why" "$OUT" "the base is on an overlay mount"
# a loop device (block major 7) stores its writes in a backing FILE, which may sit under the base; the table does not
# show that file, so a dir on one is never written (#648, before r3); an empty sysfs stand-in, so only the major can
# refuse it (the host's /sys/dev/block/7:3 may name a loop)
mkdir -p "$T/loopmnt"
printf '%s\n%s %s 7:3 / %s rw - ext4 /dev/loop3 rw\n' "$good" "$((gid + 900003))" "$gid" "$T/loopmnt" > "$T/mi-loop"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-loop" DREAMTEAM_SRVWT_SYSBLOCK="$T/no-sysblk" DREAMTEAM_SRVWT_OUT="$T/loopmnt/list.tsv"
has "the measurer: a list file on a loop device is refused (its backing file may be under the base)" "$OUT" \
  "fail	the list file $T/loopmnt/list.tsv: its dir is on a loop device"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-loop"
hasnt "the measurer: the same table, a list file off the loop device: it measures (control)" "$OUT" "loop device"
run DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-loop" DREAMTEAM_SRVWT_SYSBLOCK="$T/no-sysblk" DREAMTEAM_CHECKS_DIR="$T/loopmnt"
chk "the wrapper: a checks dir on a loop device publishes nothing (rc 1)" "$RC" 1
# a stand-in sysfs shaped like the real one: $SB for /sys/dev/block, physical disks ($PB) under devices/pci0000:00, virtual
# ones (dm, md, loop, nbd, ublk, zram) under devices/virtual/block. The base's own device (the real root mount's,
# as 8:240) is a physical disk there, so the shared-storage check can read it (#648 r4)
SB="$T/sys/dev/block"; PB="$T/sys/devices/pci0000:00/0000:00:1f.2"; V="$T/sys/devices/virtual/block"
# goodS is the real root mount with its device set to 8:240, so no host's own root device number can collide with
# the stand-in's
goodS=$(printf '%s\n' "$good" | awk '{$3 = "8:240"; print}')
mkdir -p "$SB" "$PB/rootdisk" "$V"; ln -s "$PB/rootdisk" "$SB/8:240"
# a device STACKED on a loop (device-mapper, md, LVM) has a major of its own: its slaves are walked in sysfs
# (DREAMTEAM_SRVWT_SYSBLOCK stands in for /sys/dev/block). dm-0 sits on loop3 (refused); dm-1 on a disk (control);
# dm-2's slaves cannot be listed (refused: unknown is never safe)
mkdir -p "$V/dm-0/slaves" "$V/loop3" "$V/dm-1/slaves" "$PB/sdz1" "$V/dm-2/slaves" \
  "$T/dmmnt0" "$T/dmmnt1" "$T/dmmnt2"
ln -s "$V/loop3" "$V/dm-0/slaves/loop3"; ln -s "$PB/sdz1" "$V/dm-1/slaves/sdz1"
ln -s "$V/dm-0" "$SB/253:0"; ln -s "$V/dm-1" "$SB/253:1"; ln -s "$V/dm-2" "$SB/253:2"
chmod 000 "$V/dm-2/slaves"
{ printf '%s\n' "$goodS"; for i in 0 1 2; do
    printf '%s %s 253:%s / %s rw - ext4 /dev/mapper/probe-none-%s rw\n' "$((gid + 900010 + i))" "$gid" "$i" "$T/dmmnt$i" "$i"
  done; } > "$T/mi-dm"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-dm" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/dmmnt0/list.tsv"
has "the measurer: a list file on a device stacked on a loop is refused" "$OUT" "fail	the list file $T/dmmnt0/list.tsv: its dir is on a device that is not a disk on a PCI bus"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-dm" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/dmmnt1/list.tsv"
hasnt "the measurer: a device stacked on a disk: it measures (control)" "$OUT" "fail	the list file"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-dm" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/dmmnt2/list.tsv"
has "the measurer: a device whose slaves cannot be listed is refused (unknown)" "$OUT" "fail	the list file $T/dmmnt2/list.tsv: the devices under its dir could not be read"
chmod 755 "$V/dm-2/slaves"
# a PARTITION has no slaves of its own: sysfs puts it under its parent device (with a `partition` file), and the
# parent's slaves are the ones walked. md0p1 sits on md0, which sits on loop4 (refused); sdy2 on a plain disk (control)
mkdir -p "$V/md0/slaves" "$V/md0/md0p1" "$V/loop4" "$PB/sdy/slaves" "$PB/sdy/sdy2" \
  "$T/partmnt0" "$T/partmnt1"
: > "$V/md0/md0p1/partition"; : > "$PB/sdy/sdy2/partition"
ln -s "$V/loop4" "$V/md0/slaves/loop4"
ln -s "$V/md0/md0p1" "$SB/259:7"; ln -s "$PB/sdy/sdy2" "$SB/8:130"
{ printf '%s\n' "$goodS"
  printf '%s %s 259:7 / %s rw - ext4 /dev/md0p1 rw\n' "$((gid + 900020))" "$gid" "$T/partmnt0"
  printf '%s %s 8:130 / %s rw - ext4 /dev/sdy2 rw\n' "$((gid + 900021))" "$gid" "$T/partmnt1"
} > "$T/mi-part"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-part" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/partmnt0/list.tsv"
has "the measurer: a partition of a device stacked on a loop is refused" "$OUT" "fail	the list file $T/partmnt0/list.tsv: its dir is on a device that is not a disk on a PCI bus"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-part" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/partmnt1/list.tsv"
hasnt "the measurer: a partition of a plain disk: it measures (control)" "$OUT" "fail	the list file"
# nbd and ublk are loops by another name: a userspace server stores the writes wherever it likes (a file under the base
# too), and they have no slaves. nbd0, ublkb0 and a partition of nbd1 are refused
mkdir -p "$V/nbd0" "$V/ublkb0" "$V/nbd1/nbd1p1" "$T/srvmnt0" "$T/srvmnt1" "$T/srvmnt2"
: > "$V/nbd1/nbd1p1/partition"
ln -s "$V/nbd0" "$SB/43:0"; ln -s "$V/ublkb0" "$SB/259:9"; ln -s "$V/nbd1/nbd1p1" "$SB/43:33"
{ printf '%s\n' "$goodS"; i=0; for d in 43:0 259:9 43:33; do
    printf '%s %s %s / %s rw - ext4 /dev/x%s rw\n' "$((gid + 900025 + i))" "$gid" "$d" "$T/srvmnt$i" "$i"; i=$((i + 1))
  done; } > "$T/mi-srv"
for i in 0 1 2; do
  py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-srv" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/srvmnt$i/list.tsv"
  has "the measurer: a list file on a server-backed block device ($i: nbd, ublk, nbd partition) is refused" "$OUT" \
    "fail	the list file $T/srvmnt$i/list.tsv: its dir is on a device that is not a disk on a PCI bus"
done
# r3 points 1-3: only filesystems whose storage the table ties to ONE block device are written, and only on such a
# base: ext2/3/4, xfs and tmpfs. btrfs (a subvolume of the base's fs mounted anywhere gets its own anonymous device;
# several devices, one of them maybe a loop), FUSE (bindfs writes under another path), NFS/SMB of this host: refused,
# destination or base. xfs with a separate log or realtime device is refused (that device is not followed); a block
# filesystem whose device sysfs does not know is refused (unknown is never safe). tmpfs is the anonymous control.
mkdir -p "$T/bsub" "$T/fusemnt" "$T/nfsmnt" "$T/xfsmnt" "$T/xfsrt" "$T/xfsok" "$T/nosys" "$T/anon" "$T/tmpmnt" "$PB/sdq1"
ln -s "$PB/sdq1" "$SB/8:17"
{ printf '%s\n' "$goodS"
  printf '%s %s 0:978 /wt/sub %s rw - btrfs /dev/sdq1 rw,subvolid=257,subvol=/wt/sub\n' "$((gid + 900030))" "$gid" "$T/bsub"
  printf '%s %s 0:979 / %s rw,nosuid - fuse.bindfs bindfs rw,user_id=1000\n' "$((gid + 900031))" "$gid" "$T/fusemnt"
  printf '%s %s 0:980 / %s rw - nfs4 localhost:/srv rw,vers=4.2\n' "$((gid + 900032))" "$gid" "$T/nfsmnt"
  printf '%s %s 8:17 / %s rw - xfs /dev/sdq1 rw,attr2,inode64,logdev=/dev/loop5,noquota\n' "$((gid + 900033))" "$gid" "$T/xfsmnt"
  printf '%s %s 8:17 / %s rw - xfs /dev/sdq1 rw,attr2,inode64,rtdev=/dev/loop6,noquota\n' "$((gid + 900034))" "$gid" "$T/xfsrt"
  printf '%s %s 8:17 / %s rw - xfs /dev/sdq1 rw,attr2,inode64,noquota\n' "$((gid + 900035))" "$gid" "$T/xfsok"
  printf '%s %s 8:99 / %s rw - ext4 /dev/sdx9 rw\n' "$((gid + 900036))" "$gid" "$T/nosys"
  printf '%s %s 0:983 / %s rw - ext4 /dev/sdx8 rw\n' "$((gid + 900037))" "$gid" "$T/anon"
  printf '%s %s 0:982 / %s rw - tmpfs tmpfs rw,noswap\n' "$((gid + 900038))" "$gid" "$T/tmpmnt"
} > "$T/mi-fs"
fsy() { py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-fs" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/$1/list.tsv"; }
for x in bsub:btrfs fusemnt:FUSE nfsmnt:NFS; do
  fsy "${x%%:*}"; has "the measurer: a list file on ${x#*:} is refused (r3)" "$OUT" \
    "fail	the list file $T/${x%%:*}/list.tsv: its dir is on a filesystem type the check cannot tie to one block device"
done
fsy xfsmnt; has "the measurer: xfs with a separate log device is refused (r3)" "$OUT" "fail	the list file $T/xfsmnt/list.tsv: its dir is on an xfs mount with a separate log or realtime device"
fsy xfsrt; has "the measurer: xfs with a realtime device is refused (r3)" "$OUT" "fail	the list file $T/xfsrt/list.tsv: its dir is on an xfs mount with a separate log or realtime device"
fsy xfsok; hasnt "the measurer: xfs with neither: it measures (control)" "$OUT" "fail	the list file"
fsy nosys; has "the measurer: a block filesystem on a device sysfs does not know is refused (r3)" "$OUT" "fail	the list file $T/nosys/list.tsv: the devices under its dir could not be read"
fsy anon; has "the measurer: a block filesystem on an anonymous device is refused (r3)" "$OUT" "fail	the list file $T/anon/list.tsv: the devices under its dir could not be read"
fsy tmpmnt; hasnt "the measurer: tmpfs with noswap (no backing device, no swap): it measures (control)" "$OUT" "fail	the list file"
# #648 r4: a device is written only when every device at the bottom of its stack is a disk on a PCI bus. A same-host
# SCSI target (tcm_loop, or iSCSI to this host) and zram (its writeback device) look like plain leaves, and may store
# the writes in a file under the base: refused. ext2/3/4 with an external journal (journal_dev=, journal_path=) is
# refused like xfs logdev. A tmpfs without noswap can be swapped to a swap file under the base: refused.
mkdir -p "$T/sys/devices/tcm_loop_0/tcm_loop_adapter_0/host9/target9:0:1/9:0:1:0/block/sdt" \
  "$T/sys/devices/platform/host7/session1/target7:0:0/7:0:0:0/block/sdu" "$V/zram0" "$PB/sdq2"
ln -s "$T/sys/devices/tcm_loop_0/tcm_loop_adapter_0/host9/target9:0:1/9:0:1:0/block/sdt" "$SB/65:48"
ln -s "$T/sys/devices/platform/host7/session1/target7:0:0/7:0:0:0/block/sdu" "$SB/65:64"
ln -s "$V/zram0" "$SB/252:0"; ln -s "$PB/sdq2" "$SB/8:18"
for d in tcmmnt iscsimnt zrammnt jdevmnt jpathmnt extok tmpswap; do mkdir -p "$T/$d"; done
{ printf '%s\n' "$goodS"
  printf '%s %s 65:48 / %s rw - ext4 /dev/sdt rw\n' "$((gid + 900050))" "$gid" "$T/tcmmnt"
  printf '%s %s 65:64 / %s rw - ext4 /dev/sdu rw\n' "$((gid + 900051))" "$gid" "$T/iscsimnt"
  printf '%s %s 252:0 / %s rw - ext4 /dev/zram0 rw\n' "$((gid + 900052))" "$gid" "$T/zrammnt"
  printf '%s %s 8:18 / %s rw - ext4 /dev/sdq2 rw,journal_dev=0x0705\n' "$((gid + 900053))" "$gid" "$T/jdevmnt"
  printf '%s %s 8:18 / %s rw - ext4 /dev/sdq2 rw,journal_path=/dev/loop5\n' "$((gid + 900054))" "$gid" "$T/jpathmnt"
  printf '%s %s 8:18 / %s rw - ext4 /dev/sdq2 rw,errors=remount-ro\n' "$((gid + 900055))" "$gid" "$T/extok"
  printf '%s %s 0:984 / %s rw - tmpfs tmpfs rw,size=1024k\n' "$((gid + 900056))" "$gid" "$T/tmpswap"
} > "$T/mi-r4"
r4() { py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-r4" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/$1/list.tsv"; }
for x in tcmmnt:"a same-host SCSI target" iscsimnt:"an iSCSI disk" zrammnt:zram; do
  r4 "${x%%:*}"; has "the measurer: a list file on ${x#*:} is refused (r4)" "$OUT" \
    "fail	the list file $T/${x%%:*}/list.tsv: its dir is on a device that is not a disk on a PCI bus"
done
r4 jdevmnt; has "the measurer: ext4 with an external journal (journal_dev) is refused (r4)" "$OUT" "fail	the list file $T/jdevmnt/list.tsv: its dir is on an ext2/3/4 mount with an external journal"
r4 jpathmnt; has "the measurer: ext4 with an external journal (journal_path) is refused (r4)" "$OUT" "fail	the list file $T/jpathmnt/list.tsv: its dir is on an ext2/3/4 mount with an external journal"
r4 extok; hasnt "the measurer: ext4 on a PCI disk's partition, no journal device: it measures (control)" "$OUT" "fail	the list file"
r4 tmpswap; has "the measurer: a tmpfs without noswap is refused (r4)" "$OUT" "fail	the list file $T/tmpswap/list.tsv: its dir is on a tmpfs mounted without noswap"
# #648 r4 point 5: two devices can map the same sectors (two dm-linear views of one partition, or one of a whole disk
# and a partition of it), so a destination on ANOTHER device than the base's is refused when the two share any storage
# node. The base is on dm-20 over sdw1. dm-21 over sdw1: refused; sdw (the whole disk under sdw1): refused; dm-23 over
# sdw: refused; dm-22 over sdw2 (another partition of that disk): it measures (control)
mkdir -p "$PB/sdw/sdw1" "$PB/sdw/sdw2" "$PB/sdw/slaves"; : > "$PB/sdw/sdw1/partition"; : > "$PB/sdw/sdw2/partition"
for i in 20 21 22 23; do mkdir -p "$V/dm-$i/slaves"; ln -s "$V/dm-$i" "$SB/253:$i"; done
ln -s "$PB/sdw/sdw1" "$V/dm-20/slaves/sdw1"; ln -s "$PB/sdw/sdw1" "$V/dm-21/slaves/sdw1"
ln -s "$PB/sdw/sdw2" "$V/dm-22/slaves/sdw2"; ln -s "$PB/sdw" "$V/dm-23/slaves/sdw"; ln -s "$PB/sdw" "$SB/8:96"
for i in 0 1 2 3; do mkdir -p "$T/shmnt$i"; done
{ printf '%s\n' "$goodS"
  printf '%s %s 253:20 / %s rw - ext4 /dev/mapper/b rw\n' "$((gid + 900060))" "$gid" "$W"
  printf '%s %s 253:21 / %s rw - ext4 /dev/mapper/d1 rw\n' "$((gid + 900061))" "$gid" "$T/shmnt0"
  printf '%s %s 8:96 / %s rw - ext4 /dev/sdw rw\n' "$((gid + 900062))" "$gid" "$T/shmnt1"
  printf '%s %s 253:23 / %s rw - ext4 /dev/mapper/d3 rw\n' "$((gid + 900063))" "$gid" "$T/shmnt2"
  printf '%s %s 253:22 / %s rw - ext4 /dev/mapper/d2 rw\n' "$((gid + 900064))" "$gid" "$T/shmnt3"
} > "$T/mi-shared"
for i in 0 1 2; do
  py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-shared" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/shmnt$i/list.tsv"
  has "the measurer: a device sharing storage with the base's ($i: dm over the same partition, the whole disk, dm over the whole disk) is refused (r4)" \
    "$OUT" "fail	the list file $T/shmnt$i/list.tsv: its dir is on a device that shares storage with the base's device"
done
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-shared" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/shmnt3/list.tsv"
hasnt "the measurer: dm over another partition of the base's disk: it measures (control)" "$OUT" "fail	the list file"
# a partition of an md array built on two physical disks' partitions: its storage is md1's (the parent walked), whose
# bottoms are on the PCI bus: it measures (control; without the parent walk md1p1 is a virtual bottom). A base on a
# device sysfs does not know refuses a destination on another device (its storage cannot be compared)
mkdir -p "$PB/sdm/sdm1" "$PB/sdn/sdn1" "$V/md1/slaves" "$V/md1/md1p1" "$T/partmnt2" "$T/unkbase"
: > "$PB/sdm/sdm1/partition"; : > "$PB/sdn/sdn1/partition"; : > "$V/md1/md1p1/partition"
ln -s "$PB/sdm/sdm1" "$V/md1/slaves/sdm1"; ln -s "$PB/sdn/sdn1" "$V/md1/slaves/sdn1"; ln -s "$V/md1/md1p1" "$SB/259:11"
printf '%s\n%s %s 259:11 / %s rw - ext4 /dev/md1p1 rw\n' "$goodS" "$((gid + 900070))" "$gid" "$T/partmnt2" > "$T/mi-md1"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-md1" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/partmnt2/list.tsv"
hasnt "the measurer: a partition of an md array on physical disks: it measures (control)" "$OUT" "fail	the list file"
{ printf '%s\n' "$goodS"
  printf '%s %s 253:99 / %s rw - ext4 /dev/mapper/gone rw\n' "$((gid + 900071))" "$gid" "$W"
  printf '%s %s 8:18 / %s rw - ext4 /dev/sdq2 rw\n' "$((gid + 900072))" "$gid" "$T/unkbase"
} > "$T/mi-unkbase"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-unkbase" DREAMTEAM_SRVWT_SYSBLOCK="$SB" DREAMTEAM_SRVWT_OUT="$T/unkbase/list.tsv"
has "the measurer: a base on a device sysfs does not know refuses a destination on another device (r4)" "$OUT" \
  "fail	the list file $T/unkbase/list.tsv: the devices under its dir could not be read"
printf '%s\n%s %s 0:981 / %s rw - fuse.bindfs bindfs rw\n' "$good" "$((gid + 900039))" "$gid" "$W" > "$T/mi-bfuse"
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-bfuse"
has "the measurer: a base on FUSE refuses a list file off it (r3)" "$OUT" "fail	the list file $T/list.tsv: the base is on a filesystem type the check cannot tie to one block device"
run DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-bfuse"
chk "the wrapper: a base on FUSE publishes nothing (rc 1, r3)" "$RC" 1
printf '%s\n%s' "$good" "$good" > "$T/mi-nonl"   # two lines, the last cut short: never dropped silently
py DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-nonl"
has "the measurer: a table cut short (no final newline) refuses" "$OUT" "the mount table could not be read"
# r1 point 2: a base that cannot be stat'ed never skips the mount check (the table is read whatever the base)
mkdir -p "$T/locked2/wt"; chmod 000 "$T/locked2"
run DREAMTEAM_SRVWT_BASE="$T/locked2/wt" DREAMTEAM_SRVWT_MOUNTINFO="$T/no-mountinfo"
chk "the wrapper: a base that cannot be stat'ed and a table that cannot be read publish nothing (rc 1)" "$RC" 1
has "and the guard names the table" "$OUT" "the mount table could not be read"
run DREAMTEAM_SRVWT_BASE="$T/locked2/wt"
has "the same base with the real table: the measurer's own stat fail is published (control)" "$OUT" " fail · could not stat $T/locked2/wt: Permission denied"
chmod 755 "$T/locked2"
py; has "the measurer: the real mount table, no alias: it measures (control)" "$OUT" "warn	"
hasnt "the measurer: the real mount table parses (control)" "$OUT" "mount table"
run DREAMTEAM_SRVWT_MOUNTINFO="$T/no-mountinfo"
chk "the wrapper: a mount table that cannot be read publishes nothing (rc 1)" "$RC" 1
has "the wrapper: and says why, once" "$OUT" "the mount table could not be read"
chk "the wrapper: one line on stderr" "$(grep -c '' <<< "$OUT")" 1
run DREAMTEAM_SRVWT_MOUNTINFO="$T/mi-short"; chk "the wrapper: an unparsable mount table publishes nothing (rc 1)" "$RC" 1
#     the real bind mount, in a mount namespace of the test's own (it dies with the command)
nsreason=
if ! unshare -Urm true 2>/dev/null; then
  if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
    nsreason="apparmor_restrict_unprivileged_userns=1"
  else
    nsreason="unshare -Urm refused: no unprivileged mount namespace here"
  fi
fi
nsrun() {   # nsrun SRC DST [env…]: the wrapper with SRC bound onto DST in a private mount namespace; line in $OUT
  local src=$1 dst=$2; shift 2
  OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h1 DREAMTEAM_SRVWT_BASE="$W" \
        DREAMTEAM_SRVWT_PROC="$P" DREAMTEAM_SRVWT_LANES="$T/lanes" DREAMTEAM_SRVWT_OWNERS="$T/owners" \
        DREAMTEAM_SRVWT_MIN_MB=2 DREAMTEAM_SRVWT_OUT="$T/list.tsv" DREAMTEAM_SRVWT_ERR="$T/err" "$@" \
        unshare -Urm sh -c 'mount --bind "$1" "$2" && exec bash "$3"' sh "$src" "$dst" "$CHK" 2>&1); RC=$?
}
if [ -n "$nsreason" ]; then
  echo "SKIP: the base bound onto an alias (a real bind mount, 6 cases): $nsreason"
else
  mkdir -p "$W/bsub" "$T/alias" "$T/elsewhere"
  nsrun "$W/bsub" "$T/alias" DREAMTEAM_SRVWT_OUT="$T/alias/list.tsv"
  has "a list file in a bind of <base>/sub is a fail" "$OUT" \
    "fail · the list file $T/alias/list.tsv: its dir is the base through another mount of it: the check never writes there"
  [ ! -e "$W/bsub/list.tsv" ] && ok "nothing was written in <base>/sub through the bind" || bad "the list was written in <base>/sub"
  nsrun "$W/bsub" "$T/alias" DREAMTEAM_SRVWT_ERR="$T/alias/err"
  has "a stderr file in a bind of <base>/sub is a fail" "$OUT" "fail · the stderr file $T/alias/err: its dir is the base through another mount of it"
  nsrun "$W/bsub" "$T/alias" DREAMTEAM_CHECKS_DIR="$T/alias/checks"
  chk "a checks dir in a bind of <base>/sub publishes nothing (rc 1)" "$RC" 1
  has "and says why" "$OUT" "the checks dir $T/alias/checks: its dir is the base through another mount of it; not published"
  nsrun "$T/elsewhere" "$T/alias" DREAMTEAM_SRVWT_OUT="$T/alias/list.tsv"
  has "a list file in a bind of a dir outside the base is written (control)" "$OUT" " warn · "
  rm -rf "${W:?}/bsub"
fi
# --- (2) the list file directly in / (#642 post-merge r1, finding 2): the JSON sidecar's items name /<file>, never
# nothing. Hermetic: a copy of the tree whose measurer prints a fixed ok and writes nothing, and whose check-line.sh
# prints the items path it was handed, so no file is made in /.
C3="$T/copy3"; mkdir -p "$C3/scripts/lib"
cp "$CHK" "$C3/scripts/"
printf 'import sys\nif len(sys.argv) < 2:\n    print("ok\\tfixed")\n' >"$C3/scripts/lib/srv_wt_stale.py"
printf 'check_name() { printf "%%s-h1" "$1"; }\ncheck_line() { printf "items=%%s\\n" "${CHECK_LINE_ITEMS-<unset>}"; }\n' > "$C3/scripts/lib/check-line.sh"
OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_SRVWT_BASE="$W" DREAMTEAM_SRVWT_OUT=/srv-wt-stale-items.tsv \
      DREAMTEAM_SRVWT_ERR="$T/err" CLAUDE_PLUGIN_ROOT="$C3" bash "$C3/scripts/srv-wt-stale-check.sh" 2>&1)
chk "a list file directly in / is the sidecar's items file" "$OUT" "items=/srv-wt-stale-items.tsv"
OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_SRVWT_BASE="$W" DREAMTEAM_SRVWT_OUT="$T/x/../list3.tsv" \
      DREAMTEAM_SRVWT_ERR="$T/err" CLAUDE_PLUGIN_ROOT="$C3" bash "$C3/scripts/srv-wt-stale-check.sh" 2>&1)
chk "a list file elsewhere is its resolved path (control)" "$OUT" "items=$T/list3.tsv"
OUT=$(cd "$T" && env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_SRVWT_BASE="$W" DREAMTEAM_SRVWT_OUT=list4.tsv \
      DREAMTEAM_SRVWT_ERR="$T/err" CLAUDE_PLUGIN_ROOT="$C3" bash "$C3/scripts/srv-wt-stale-check.sh" 2>&1)
chk "a bare list file name is in the cwd (control)" "$OUT" "items=$T/list4.tsv"
# --- (3) a process the kernel refuses to this user BY DESIGN is the stated limit, never "unknown" (found 12-24 by the
# first live run of the installed unit: "incomplete: 105 dir(s) … a process of this user could not be inspected", every
# host). Two kinds: a non-dumpable process (its /proc dir is this user's, its entries are root's: sshd, gpg-agent,
# ssh-agent) and one holding a capability this one lacks (the systemd user manager's CAP_WAKE_ALARM: the ptrace
# access check). A fixture /proc whose entry links to the real process makes each case: a non-dumpable child of the
# test's own, and the user manager where one runs (else skipped with the reason).
P3="$T/proc3"; mkdir -p "$P3"
python3 -c 'import ctypes, time; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); time.sleep(60)' & ND=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(stat -c %u "/proc/$ND/cwd" 2>/dev/null)" = 0 ] && break; sleep 0.2; done
if [ "$(stat -c %u "/proc/$ND/cwd" 2>/dev/null)" = 0 ]; then
  ln -s "/proc/$ND" "$P3/$ND"
  run DREAMTEAM_SRVWT_PROC="$P3"; has "a non-dumpable process of this user is the stated limit, not unknown" "$OUT" " warn · "
  hasnt "and the run is not incomplete" "$OUT" "could not be inspected"
  rm -f "$P3/$ND"
else
  echo "SKIP: a non-dumpable child (its entries did not turn root's): no case"
fi
kill "$ND" 2>/dev/null; wait "$ND" 2>/dev/null
mkdir -p "$P3/9" && : > "$P3/9/status"; chmod 000 "$P3/9"
run DREAMTEAM_SRVWT_PROC="$P3"; has "a process dir that cannot be searched is still unknown (control)" "$OUT" "could not be inspected"
has "the fail line names the unknown process: pid comm step errno" "$OUT" "; unknown: 9 ? task EACCES"
chmod 700 "$P3/9"; rm -rf "${P3:?}/9"
mkdir -p "$P3/8"; : > "$P3/8/cwd"   # its cwd is no link (EINVAL): refused, but neither non-dumpable nor capability
run DREAMTEAM_SRVWT_PROC="$P3"; has "a cwd refused for another reason is still unknown (control)" "$OUT" "could not be inspected"
printf 'Name:\tx\nCapPrm:\t000001ffffffffff\nCapEff:\t000001ffffffffff\n' > "$P3/8/status"   # r1 point 7
run DREAMTEAM_SRVWT_PROC="$P3"; has "a cwd error that is not an access refusal is unknown, whatever the capabilities" "$OUT" "could not be inspected"
rm -rf "${P3:?}/8"
# the cwd reads but the fds (or the root) are refused: a process that turned non-dumpable or exec'd a setuid program
# between the two reads (a live run on a lane host, 12-24 08:26: "3 dir(s) … could not be inspected", a bash gone a
# moment later). The kernel guards its fd dir and root as it guards its cwd, so the same by-design rule applies there.
mkdir -p "$P3/7/fd"; ln -s / "$P3/7/cwd"; ln -s / "$P3/7/root"; chmod 000 "$P3/7/fd"
printf 'Name:\tx\nCapPrm:\t0000000000000000\nCapEff:\t0000000000000000\n' > "$P3/7/status"
run DREAMTEAM_SRVWT_PROC="$P3"; has "fds refused, nothing by design: still unknown (control)" "$OUT" "could not be inspected"
printf 'Name:\tx\nCapPrm:\t000001ffffffffff\nCapEff:\t000001ffffffffff\n' > "$P3/7/status"
run DREAMTEAM_SRVWT_PROC="$P3"; has "fds refused to a process holding a capability this one lacks: the stated limit" "$OUT" " warn · "
hasnt "and that run is not incomplete" "$OUT" "could not be inspected"
chmod 700 "$P3/7/fd"; ln -s / "$P3/7/fd/3"; chmod 400 "$P3/7/fd"   # listed (r), its entries refused (no x): EACCES
run DREAMTEAM_SRVWT_PROC="$P3"; has "an fd entry refused to a process holding a capability this one lacks: the stated limit" "$OUT" " warn · "
printf 'Name:\tx\nCapPrm:\t0000000000000000\nCapEff:\t0000000000000000\n' > "$P3/7/status"
run DREAMTEAM_SRVWT_PROC="$P3"; has "an fd entry refused, nothing by design: still unknown (control)" "$OUT" "could not be inspected"
chmod 700 "$P3/7/fd"; rm -rf "${P3:?}/7"
mkdir -p "$P3/6/fd"; ln -s / "$P3/6/cwd"; : > "$P3/6/root"   # root is no link: EINVAL
printf 'Name:\tx\nCapPrm:\t000001ffffffffff\nCapEff:\t000001ffffffffff\n' > "$P3/6/status"
run DREAMTEAM_SRVWT_PROC="$P3"; has "a root error that is not an access refusal is unknown, whatever the capabilities" "$OUT" "could not be inspected"
rm -rf "${P3:?}/6"
UM=
for s in /proc/[0-9]*/status; do   # the user manager: this user's process named systemd
  [ "$(stat -c %u "${s%/status}" 2>/dev/null)" = "$(id -u)" ] && grep -qx $'Name:\tsystemd' "$s" 2>/dev/null && { UM=${s#/proc/}; UM=${UM%/status}; break; }
done
if [ -n "$UM" ] && ! readlink "/proc/$UM/cwd" >/dev/null 2>&1 \
   && [ "$(stat -c %u "/proc/$UM/cwd" 2>/dev/null)" = "$(id -u)" ]; then
  ln -s "/proc/$UM" "$P3/$UM"
  run DREAMTEAM_SRVWT_PROC="$P3"; has "a process holding a capability this one lacks is the stated limit, not unknown" "$OUT" " warn · "
  rm -f "$P3/$UM"
else
  echo "SKIP: a process holding a capability this one lacks: no user manager refused by capability here"
fi
# --- (4) a vanished process is gone, an unknown is read once more, the unknowns are named (Flow row e00d5dbf: the first
# live run failed "1 by the process table", and three probes minutes later found 0 uninspectable processes: a process
# that exited or exec'd between a refused read and the follow-up). The races need a read that fails once and then
# does not, so the driver patches the lib's os reads; the shell cases above cover the real kernel's refusals.
cat > "$T/race.py" <<'RACE_PY'
import errno, importlib.util, os, shutil, sys, tempfile
spec = importlib.util.spec_from_file_location("srv", sys.argv[1])
srv = importlib.util.module_from_spec(spec); spec.loader.exec_module(srv)
os.environ["DREAMTEAM_SRVWT_RETRY_SECS"] = "0"
me = os.getuid()
fails = 0
def check(name, got, want):
    global fails
    if got == want:
        print("PASS:", name)
    else:
        fails += 1; print(f"FAIL: {name} (got {got!r}, want {want!r})")
T = tempfile.mkdtemp(prefix="race.")
real_readlink, real_lstat = os.readlink, os.lstat
def fixture(comm="sleeper\n"):
    shutil.rmtree(T + "/proc", ignore_errors=True)
    os.makedirs(T + "/proc/5")
    open(T + "/proc/5/comm", "w").write(comm)
    getattr(srv, "UNKNOWN_SEEN", []).clear()
def patch(readlinks, lstats=None):
    """readlinks: list of outcomes for successive reads of 5/cwd (an exception class instance, a string, or a callable)"""
    seq = list(readlinks)
    def rl(p, *a, **k):
        if p.endswith("/5/cwd"):
            o = seq.pop(0) if len(seq) > 1 else seq[0]
            if callable(o): o = o()
            if isinstance(o, BaseException): raise o
            return o
        return real_readlink(p, *a, **k)
    def ls(p, *a, **k):
        if p.endswith("/5/cwd") and lstats is not None:
            if isinstance(lstats, BaseException): raise lstats
            return lstats
        return real_lstat(p, *a, **k)
    os.readlink, os.lstat = rl, ls
def unpatch():
    os.readlink, os.lstat = real_readlink, real_lstat
class _St: st_uid = os.getuid()
FAKE = _St()
EACCES = lambda: PermissionError(errno.EACCES, "denied")
ENOENT = lambda: FileNotFoundError(errno.ENOENT, "gone")
EIO = lambda: OSError(errno.EIO, "io")
try:
    # 1. refused, then the cwd entry is gone: a vanished view is gone, not unknown
    fixture(); patch([EACCES()], ENOENT())
    check("a view whose cwd read is refused and whose cwd then vanishes is skipped", srv.users(T + "/proc", None), (None, 0))
    fixture(); patch([EACCES()], ProcessLookupError(errno.ESRCH, "no process"))
    check("the same with ESRCH", srv.users(T + "/proc", None), (None, 0))
    # control: refused, the cwd entry still there and this user's, no capability by design: unknown
    fixture(); patch([EACCES()], FAKE)
    check("control: refused and still there is unknown", srv.users(T + "/proc", None), (None, 1))
    # 2. read once more: a transient refusal that reads on the second try is not unknown
    fixture(); patch([EACCES(), "/"], FAKE)
    check("an unknown that reads clean the second time is not counted", srv.users(T + "/proc", None), (None, 0))
    fixture(); patch([EACCES(), "/nowhere/else"], FAKE)
    check("a second read finds nothing under the dir", srv.users(T + "/proc", "/x/y"), (None, 0))
    fixture(); patch([EACCES(), "/x/y/z"], FAKE)
    check("a hit on the second read is a hit", srv.users(T + "/proc", "/x/y"), ("5", 0))
    # both unknown, process still there: counted
    fixture(); patch([EACCES()], FAKE)
    check("unknown on both reads still counts", srv.users(T + "/proc", None), (None, 1))
    # unknown twice but the process ended before the second look: gone
    fixture()
    patch([EACCES(), lambda: (shutil.rmtree(T + "/proc/5"), EIO())[1]], FAKE)
    # first read: EACCES; its lstat succeeds (this user's); second read removes the dir and fails with EIO
    check("unknown, then the process is gone at the second look: not counted", srv.users(T + "/proc", None), (None, 0))
    # 3. names
    fixture(); patch([EACCES()], FAKE); srv.users(T + "/proc", None)
    check("the unknown is named: pid comm step errno", getattr(srv, "unknown_names", lambda: "")(), "5 sleeper cwd EACCES")
    fixture("a b/c\x01\n"); patch([EACCES()], FAKE); srv.users(T + "/proc", None)
    check("a comm is cut to a safe alphabet", getattr(srv, "unknown_names", lambda: "")(), "5 a_b_c_ cwd EACCES")
    fixture(); patch([EIO()], FAKE); srv.users(T + "/proc", None)
    check("another errno is named", getattr(srv, "unknown_names", lambda: "")(), "5 sleeper cwd EIO")
    fixture()
    for n in range(6, 11):
        os.makedirs(f"{T}/proc/{n}"); os.makedirs(f"{T}/proc/{n}/task")
    patch([EACCES()], FAKE)
    shutil.rmtree(T + "/proc/5"); os.makedirs(T + "/proc/5")
    def rl2(p, *a, **k):
        raise PermissionError(errno.EACCES, "denied")
    os.readlink = rl2
    os.lstat = lambda p, *a, **k: FAKE if p.endswith("/cwd") else real_lstat(p, *a, **k)
    srv.users(T + "/proc", None)
    check("at most three are named", len(getattr(srv, "unknown_names", lambda: "")().split("; ")), 3)
    fixture(); patch([EACCES(), EACCES(), EACCES(), EACCES()], FAKE); srv.users(T + "/proc", None); srv.users(T + "/proc", None)
    check("one process seen in two passes is named once", getattr(srv, "unknown_names", lambda: "")(), "5 sleeper cwd EACCES")
finally:
    unpatch(); shutil.rmtree(T, ignore_errors=True)
sys.exit(1 if fails else 0)
RACE_PY
RACE_OUT=$(python3 -I "$T/race.py" "$HERE/scripts/lib/srv_wt_stale.py" 2>&1); RACE_RC=$?
while IFS= read -r l; do
  case "$l" in PASS:*) ok "${l#PASS: }" ;; *) bad "${l#FAIL: }" ;; esac
done <<<"$RACE_OUT"
chk "the race driver exits 0" "$RACE_RC" 0
# a dir held by a live readable process is dropped from the list (busy), not a fail (item 5; the fixture's proc-cwd and
# proc-fd dirs above): the control run lists none of them and says nothing about unknowns
run; hasnt "a dir held by a readable live process is dropped, not a fail" "$OUT" "could not be inspected"
hasnt "and it is not in the list" "$(cat "$T/list.tsv")" $'\tproc-cwd'
if command -v systemd-analyze >/dev/null 2>&1; then
  v=$(systemd-analyze --user verify "$HERE/systemd/dreamteam-srv-wt-stale.service" "$HERE/systemd/dreamteam-srv-wt-stale.timer" 2>&1 | grep -F 'dreamteam-srv-wt-stale' | grep -v -e 'Unknown key name' -e 'not executable' -e 'No such file' || true)   # only our units: a host's other units warn too (another unit, 2026-12-23)
  chk "units verify" "$v" ""
fi
grep -q 'OnCalendar=Mon' "$HERE/systemd/dreamteam-srv-wt-stale.timer" && ok "weekly timer" || bad "weekly timer"
grep -q '^| srv-wt-stale' "$HERE/docs/CHECKS.md" && ok "CHECKS.md row" || bad "CHECKS.md row"

echo "srv-wt-stale: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
