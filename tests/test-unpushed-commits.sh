#!/usr/bin/env bash
# CHECK unpushed-commits (scripts/unpushed-commits-check.sh + scripts/lib/unpushed_commits.py) on real temp git
# repositories with a local bare remote, a stub mail command, a fixed clock, and its own state and checks dirs.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${UNPUSHED_SCRIPT:-$ROOT/scripts/unpushed-commits-check.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/unpushed.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "${T:?}"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
       GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
NOW=1800000000; DAY=86400
P="$T/Projects"; V="$T/srv"; mkdir -p "$P" "$V" "$T/state" "$T/checks" "$T/remotes" "$T/bin" "$T/cfg"
cat > "$T/bin/mail" <<EOS
#!/usr/bin/env bash
[ -e "$T/mail.fail" ] && exit 1
printf '%s\t%s\n' "\$1" "\$2" >> "$T/mail.log"
EOS
chmod +x "$T/bin/mail"; : > "$T/mail.log"
run() { DREAMTEAM_UNPUSHED_LOCAL_ONLY="$T/cfg/lo.tsv" DREAMTEAM_BUNDLE_DIR="$T/bundles" DREAMTEAM_UNPUSHED_ROOTS="${ROOTS_OVERRIDE:-$P:$V}" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" \
        DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar \
        HOME="$T" bash "$S" "$@" > "$T/stdout"; local rc=$?; case "${1:-}" in --list) cat "$T/stdout" ;; esac; return "$rc"; }
run_lead() { DREAMTEAM_UNPUSHED_ROOTS="$T/onlyok" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" \
        DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL="$1" DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar \
        HOME="$T" bash "$S" > /dev/null 2>&1; }
line() { cat "$T"/checks/unpushed-commits*.line 2>/dev/null; }
golden() {  # golden <check> <line>: the line with --json off is, byte for byte, the line main's scripts gave on this fixture
  local f="$ROOT/tests/golden/$1.line"; [ -z "${GOLDEN_WRITE:-}" ] || { mkdir -p "$ROOT/tests/golden"; printf '%s\n' "$2" > "$f"; }
  cmp -s "$f" <(printf '%s\n' "$2") && ok "golden: $1's line without --json is byte-identical to the line before the sidecar change" || bad "golden $1: [$2] is not [$(cat "$f" 2>&1)]"
}
mails() { wc -l < "$T/mail.log"; }
commit() { # repo, message, age in days
  local at=$(( NOW - $3 * DAY ))
  GIT_AUTHOR_DATE="@$at +0000" GIT_COMMITTER_DATE="@$at +0000" git -C "$1" commit -q --allow-empty -m "$2"
}
mkrepo() { # dir [remote-name]  → repo with one pushed commit, 30 days old
  git init -q -b main "$1"
  commit "$1" first 30
  if [ -n "${2:-}" ]; then
    git init -q --bare "$T/remotes/$2.git"
    git -C "$1" remote add origin "$T/remotes/$2.git"; git -C "$1" push -q -u origin main
  fi
}

# 1. everything pushed → ok, nothing told
mkrepo "$P/alpha" alpha; mkrepo "$V/site" site
mkdir "$P/plain"; echo x > "$P/afile"; ln -s "$P/alpha" "$P/alink"; git init -q "$P/empty"
run; rc=$?
[ "$rc" = 0 ] && ok || bad "rc $rc on a clean tree"
[ "$(line)" = "CHECK unpushed-commits ok · 0 of 3 repos ahead for a day or more, 0 without a remote · daily, owner Sen" ] && ok || bad "clean line: $(line)"
[ "$(mails)" = 0 ] && ok || bad "a clean run sent mail"
[ ! -s "$T/state/dreamteam/unpushed-commits.list" ] && ok || bad "clean list not empty"

# 2. a young unpushed commit is work in progress: not a finding
commit "$P/alpha" wip 0
run; case "$(line)" in "CHECK unpushed-commits ok · 0 of 3 "*) ok ;; *) bad "young commit reported: $(line)" ;; esac

# 3. the same commit a day later IS one; the lead hears once
NOW=$(( NOW + DAY + 60 )); run
case "$(line)" in "CHECK unpushed-commits warn · 1 of 3 repos ahead for a day or more (oldest: alpha, 1 d), 0 without a remote · list: ~/state/dreamteam/unpushed-commits.list") ok ;; *) bad "ahead line: $(line)" ;; esac
golden unpushed-commits "$(line)"
[ ! -e "$T/checks/unpushed-commits.json" ] && ok || bad "a run without --json wrote a sidecar"
[ "$(mails)" = 1 ] && grep -q $'^lead\t.*alpha (ahead, 1 commits)' "$T/mail.log" && ok || bad "lead not told once: $(cat "$T/mail.log")"
grep -q "history on familiar only" "$T/mail.log" && ok || bad "the message does not say where the only copy is"
run; [ "$(mails)" = 1 ] && ok || bad "told twice for the same finding"
grep -q $'^ahead\t'"$P/alpha"$'\t1\t' "$T/state/dreamteam/unpushed-commits.list" && ok || bad "list row: $(cat "$T/state/dreamteam/unpushed-commits.list")"
[ "$(stat -c %a "$T/state/dreamteam/unpushed-commits.list")" = 600 ] && ok || bad "list mode"

# 4. pushed → gone and forgotten; a later return is told again
git -C "$P/alpha" push -q origin main; run
case "$(line)" in "CHECK unpushed-commits ok · "*) ok ;; *) bad "after push: $(line)" ;; esac
[ ! -s "$T/state/dreamteam/unpushed-commits.told" ] && ok || bad "a finding that went away is still remembered"
commit "$P/alpha" again 3; run
[ "$(mails)" = 2 ] && ok || bad "a returned finding was not told again ($(mails))"
case "$(line)" in *"(oldest: alpha, 3 d)"*) ok ;; *) bad "age in days: $(line)" ;; esac
git -C "$P/alpha" push -q origin main

# 5. no remote at all → a finding at once (age does not matter), told once
mkrepo "$V/lonely"; run
case "$(line)" in "CHECK unpushed-commits warn · 0 of 4 repos ahead for a day or more, 1 without a remote · list: "*) ok ;; *) bad "no-remote line: $(line)" ;; esac
grep -q $'^lead\t.*lonely (no-remote, 1 commits)' "$T/mail.log" && ok || bad "no-remote not told"
m=$(mails); run; [ "$(mails)" = "$m" ] && ok || bad "no-remote told twice"

# 6. an owner map routes a finding to its lane; an invalid lane name falls back to the lead
printf 'beta\tluna-web\ngamma\t-oBad Name\n' > "$T/cfg/owners.tsv"
mkrepo "$P/beta" beta; commit "$P/beta" x 2; mkrepo "$P/gamma" gamma; commit "$P/gamma" y 2
: > "$T/mail.log"; run
grep -q $'^luna-web\t.*beta (ahead, 1 commits)' "$T/mail.log" && ok || bad "owner not told: $(cat "$T/mail.log")"
grep -q $'^lead\t.*gamma (ahead' "$T/mail.log" && ok || bad "invalid lane did not fall back to the lead"
! grep -q -- "-oBad" "$T/mail.log" && ok || bad "an invalid lane name reached the mail command"
[ "$(mails)" = 2 ] && ok || bad "one message per owner expected, got $(mails)"

# 7. many new findings for one owner → ONE message naming five and counting the rest
for i in 1 2 3 4 5 6 7; do mkrepo "$P/many$i"; done
: > "$T/mail.log"; run
[ "$(mails)" = 1 ] && ok || bad "seven findings sent $(mails) messages"
grep -q "and 2 more" "$T/mail.log" && ok || bad "the rest is not counted: $(cat "$T/mail.log")"
[ "$(grep -o 'many[0-9] (no-remote' "$T/mail.log" | wc -l)" = 5 ] && ok || bad "the message names $(grep -o 'many[0-9] (no-remote' "$T/mail.log" | wc -l) repos, not five"
case "$(line)" in *"2 of 13 repos ahead for a day or more"*", 8 without a remote"*) ok ;; *) bad "counts: $(line)" ;; esac

# 8. a message that cannot be sent is owed: tried again, then remembered
mkrepo "$P/late"; : > "$T/mail.log"; touch "$T/mail.fail"; run 2>/dev/null
[ "$(mails)" = 0 ] && ! grep -q "late" "$T/state/dreamteam/unpushed-commits.told" && ok || bad "an unsent message was remembered as told"
rm -f "${T:?}/mail.fail"; run; grep -q "late (no-remote" "$T/mail.log" && ok || bad "the owed message was not retried"
m=$(mails); run; [ "$(mails)" = "$m" ] && ok || bad "retried message sent again"

# 9. only HEAD is asked: an unpushed commit on a branch that is not checked out is not a finding (pinned limit)
mkrepo "$P/side" side; git -C "$P/side" checkout -q -b feature; commit "$P/side" f 5; git -C "$P/side" checkout -q main
run --list > "$T/list.out"; ! grep -q "/side" "$T/list.out" && ok || bad "a not-checked-out branch was reported"
git -C "$P/side" checkout -q feature; run --list > "$T/list.out"; grep -q $'^ahead\t'"$P/side"$'\t1\t' "$T/list.out" && ok || bad "the same commit on HEAD is not reported"
head -n 1 "$T/list.out" | grep -q '^CHECK unpushed-commits warn' && ok || bad "--list does not print the line first"
#    --json (dreamteam#199): the same line, plus the sidecar unpushed-commits.json with this run's rows
JS="$T/checks/unpushed-commits.json"
run; [ ! -e "$JS" ] && ok || bad "a sidecar without --json"; plain=$(cat "$T/stdout")
run --json; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/stdout")" = "$plain" ] && [ "$(line)" = "$plain" ] && jq -e --arg p "$P/side" --arg l "$plain" --argjson n "$(wc -l < "$T/state/dreamteam/unpushed-commits.list")" \
  '.schema == 1 and .name == "unpushed-commits" and .status == "warn" and .line == $l and (.items | length) == $n
   and (.items | any(.[0] == "ahead" and .[1] == $p and .[2] == "1")) and (.items | all(length == 4))' "$JS" >/dev/null \
  && ok || bad "--json: rc=$rc $(cat "$JS" 2>&1)"
rm -f "${JS:?}"; CHECK_LINE_JSON=1 run; [ ! -e "$JS" ] && ok || bad "an inherited CHECK_LINE_JSON wrote a sidecar"
ROOTS_OVERRIDE="relative/root" run --json; jq -e --arg l "$(line)" '.status == "fail" and .items == [] and .line == $l' "$JS" >/dev/null && ok || bad "--json on a failing run: $(cat "$JS" 2>&1)"
run --json extra 2>/dev/null; [ "$?" = 22 ] && ok || bad "--json extra not 22"

# 10. a repository git cannot read is counted, makes the line warn, and is never part of an ok
mkdir -p "$T/only/broken/.git" "$T/onlyok"; mkrepo "$T/onlyok/fine" fine
ROOTS_OVERRIDE="$T/only" run
case "$(line)" in "CHECK unpushed-commits warn · 0 of 1 repos ahead for a day or more, 0 without a remote, 1 unreadable · list: "*) ok ;; *) bad "unreadable line: $(line)" ;; esac
ROOTS_OVERRIDE="$T/onlyok" run; case "$(line)" in "CHECK unpushed-commits ok · 0 of 1 "*) ok ;; *) bad "control for unreadable: $(line)" ;; esac

# 11. a root that is missing, unreadable or relative is a fail, never a zero
ROOTS_OVERRIDE="$T/onlyok:$T/nowhere" run; case "$(line)" in "CHECK unpushed-commits fail · "*"is not a readable directory"*) ok ;; *) bad "missing root: $(line)" ;; esac
ROOTS_OVERRIDE="relative/dir" run; case "$(line)" in "CHECK unpushed-commits fail · a root is not an absolute path"*) ok ;; *) bad "relative root: $(line)" ;; esac
if [ "$(id -u)" != 0 ]; then
  mkdir "$T/locked"; chmod 000 "$T/locked"; ROOTS_OVERRIDE="$T/locked" run
  case "$(line)" in "CHECK unpushed-commits fail · "*) ok ;; *) bad "unreadable root: $(line)" ;; esac
  chmod 700 "$T/locked"
fi

# 12. a measurement that does not finish is a fail (python3 replaced by one that prints nothing, then one that lies)
mkdir "$T/pybin"; printf '#!/bin/sh\nexit 0\n' > "$T/pybin/python3"; chmod +x "$T/pybin/python3"
PATH="$T/pybin:$PATH" ROOTS_OVERRIDE="$T/onlyok" run
case "$(line)" in "CHECK unpushed-commits fail · the measurement did not finish"*) ok ;; *) bad "silent measurer: $(line)" ;; esac
printf '#!/bin/sh\nprintf "ahead\\t/x/y\\t1\\t5\\nRESULT repos=3 ahead=0 noremote=0 errors=0 young=0 empty=0\\n"\n' > "$T/pybin/python3"
PATH="$T/pybin:$PATH" ROOTS_OVERRIDE="$T/onlyok" run
case "$(line)" in "CHECK unpushed-commits fail · the findings do not match their own counts"*) ok ;; *) bad "lying measurer: $(line)" ;; esac
# a well-formed RESULT from a measurer that exited non-zero is not believed either
printf '#!/bin/sh\nprintf "RESULT repos=3 ahead=0 noremote=0 errors=0 young=0 empty=0\\n"\nexit 3\n' > "$T/pybin/python3"
PATH="$T/pybin:$PATH" ROOTS_OVERRIDE="$T/onlyok" run
case "$(line)" in "CHECK unpushed-commits fail · the measurement did not finish (exit 3)"*) ok ;; *) bad "failed measurer believed: $(line)" ;; esac

# 13. nothing is written into any repository: every file under every .git is byte-identical after a run, none added
snap() { find "$P" "$V" -path '*/.git/*' -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum; find "$P" "$V" -path '*/.git/*' | wc -l; }
a=$(snap); run; b=$(snap); [ "$a" = "$b" ] && ok || bad "a run changed something under a .git"
[ -z "$(git -C "$P/alpha" for-each-ref refs/remotes | head -c 1)" ] && bad "fixture has no remote ref (control)" || ok

# 13b. review round 1. A PARTIAL clone is never inspected (an old git could fetch a missing object there, which
# writes): it is unreadable, not clean. Positive control: the same repo without the setting is clean.
mkdir "$T/pc"; mkrepo "$T/pc/part" part
ROOTS_OVERRIDE="$T/pc" run; case "$(line)" in "CHECK unpushed-commits ok · 0 of 1 "*) ok ;; *) bad "partial-clone control: $(line)" ;; esac
git -C "$T/pc/part" config remote.origin.promisor true
ROOTS_OVERRIDE="$T/pc" run; case "$(line)" in "CHECK unpushed-commits warn · "*"1 unreadable"*) ok ;; *) bad "promisor remote inspected: $(line)" ;; esac
git -C "$T/pc/part" config --unset remote.origin.promisor; git -C "$T/pc/part" config extensions.partialClone origin
ROOTS_OVERRIDE="$T/pc" run; case "$(line)" in "CHECK unpushed-commits warn · "*"1 unreadable"*) ok ;; *) bad "extensions.partialClone inspected: $(line)" ;; esac
# every git call the check makes forbids all transports and lazy fetching, and none is a command that writes
# (a wrapper logs each call's arguments and environment, then runs the real git)
realgit=$(command -v git); mkdir "$T/gitlog"
printf '#!/bin/sh\nprintf "%%s | lazy=%%s locks=%%s\\n" "$*" "${GIT_NO_LAZY_FETCH:-unset}" "${GIT_OPTIONAL_LOCKS:-unset}" >> "%s/git.calls"\nexec %s "$@"\n' "$T" "$realgit" > "$T/gitlog/git"; chmod +x "$T/gitlog/git"
: > "$T/git.calls"; PATH="$T/gitlog:$PATH" ROOTS_OVERRIDE="$T/onlyok:$T/pc" run
n=$(wc -l < "$T/git.calls"); g=$(grep -c -- '-c protocol.allow=never .* | lazy=1 locks=0$' "$T/git.calls" || true)
[ "$n" -ge 4 ] && [ "$n" = "$g" ] && ok || bad "git calls without the transport guard: $g of $n guarded"
! grep -qE ' (fetch|pull|push|status|gc|checkout|commit|add|reset|update-ref|pack-refs|repack|prune) ' "$T/git.calls" && ok || bad "a writing git command was called: $(grep -E ' (fetch|status|gc) ' "$T/git.calls" | head -n 2)"
[ "$(sed -E 's/.* -C [^ ]+ ([a-z-]+).*/\1/' "$T/git.calls" | sort -u | tr '\n' ' ')" = "config remote rev-list rev-parse " ] && ok || bad "git subcommands used: $(sed -E 's/.* -C [^ ]+ ([a-z-]+).*/\1/' "$T/git.calls" | sort -u | tr '\n' ' ')"
# a HEAD that exists but cannot be resolved is unreadable, never "empty"
mkdir "$T/hd"; mkrepo "$T/hd/gone" gone2; mkrepo "$T/hd/tree" tree2; git init -q -b main "$T/hd/unborn"
printf '%s\n' 1111111111111111111111111111111111111111 > "$T/hd/gone/.git/refs/heads/main"; rm -f "${T:?}/hd/gone/.git/packed-refs"
tr=$(git -C "$T/hd/tree" rev-parse 'HEAD^{tree}'); [ "${#tr}" = 40 ] || bad "fixture: no tree id"   # read BEFORE the ref is overwritten
printf '%s\n' "$tr" > "$T/hd/tree/.git/refs/heads/main"; rm -f "${T:?}/hd/tree/.git/packed-refs"
[ "$(git -C "$T/hd/tree" cat-file -t "$(cat "$T/hd/tree/.git/refs/heads/main")")" = tree ] && ok || bad "fixture: HEAD's ref does not name a tree"
ROOTS_OVERRIDE="$T/hd" run
case "$(line)" in "CHECK unpushed-commits warn · 0 of 3 repos ahead for a day or more, 0 without a remote, 2 unreadable · list: "*) ok ;; *) bad "broken HEADs: $(line)" ;; esac
grep -q $'^error\t'"$T/hd/gone"$'\t' "$T/state/dreamteam/unpushed-commits.list" && grep -q $'^error\t'"$T/hd/tree"$'\t' "$T/state/dreamteam/unpushed-commits.list" && ok || bad "broken HEADs not listed as errors"
! grep -q "unborn" "$T/state/dreamteam/unpushed-commits.list" && ok || bad "a truly unborn repo was listed"
# a git call that never finishes is cut by the timeout and that repo is unreadable (stub git: sleeps on the first call)
mkdir "$T/gitbin"; printf '#!/bin/sh\nexec sleep 30\n' > "$T/gitbin/git"; chmod +x "$T/gitbin/git"
s0=$(date +%s); PATH="$T/gitbin:$PATH" DREAMTEAM_UNPUSHED_GIT_TIMEOUT=1 ROOTS_OVERRIDE="$T/onlyok" run; s1=$(date +%s)
case "$(line)" in "CHECK unpushed-commits warn · "*"1 unreadable"*) [ $((s1-s0)) -lt 15 ] && ok || bad "stalled git took $((s1-s0)) s" ;; *) bad "stalled git: $(line)" ;; esac
# the lead's name is held to the lane grammar before anything is measured or sent
: > "$T/mail.log"
for badlead in "-oProxy" "Sen" "a b" ""; do
  run_lead "$badlead"
  case "$(line)" in "CHECK unpushed-commits fail · DREAMTEAM_LEAD_MAIL is not a plain lane name"*) : ;; *) [ -z "$badlead" ] || bad "lead '$badlead' accepted: $(line)" ;; esac
done
[ "$(mails)" = 0 ] && ok || bad "a message was sent with an invalid lead name"
# an unreadable run does not erase the told-once memory: finding → unreadable → the same finding = no second message
mkdir "$T/mem"; mkrepo "$T/mem/keep"; : > "$T/mail.log"
ROOTS_OVERRIDE="$T/mem" run; [ "$(mails)" = 1 ] && ok || bad "memory fixture not told ($(mails))"
mv "$T/mem/keep/.git/HEAD" "$T/mem/keep/.git/HEAD.aside"
ROOTS_OVERRIDE="$T/mem" run; case "$(line)" in *"1 unreadable"*) ok ;; *) bad "memory fixture not unreadable: $(line)" ;; esac
grep -q $'^no-remote\t'"$T/mem/keep"'$' "$T/state/dreamteam/unpushed-commits.told" && ok || bad "an unreadable run erased the memory"
mv "$T/mem/keep/.git/HEAD.aside" "$T/mem/keep/.git/HEAD"
ROOTS_OVERRIDE="$T/mem" run; [ "$(mails)" = 1 ] && ok || bad "told again after an unreadable run ($(mails))"

# 13c. review round 2. A repository directory that cannot be looked into is unreadable, never skipped.
if [ "$(id -u)" != 0 ]; then
  mkdir "$T/perm"; mkrepo "$T/perm/shut" shut; mkrepo "$T/perm/open" open2; chmod 000 "$T/perm/shut"
  ROOTS_OVERRIDE="$T/perm" run
  case "$(line)" in "CHECK unpushed-commits warn · 0 of 2 repos ahead for a day or more, 0 without a remote, 1 unreadable · list: "*) ok ;; *) bad "a closed repo dir was skipped: $(line)" ;; esac
  grep -q $'^error\t'"$T/perm/shut"$'\t' "$T/state/dreamteam/unpushed-commits.list" && ok || bad "closed repo dir not listed"
  chmod 700 "$T/perm/shut"
  ROOTS_OVERRIDE="$T/perm" run; case "$(line)" in "CHECK unpushed-commits ok · 0 of 2 "*) ok ;; *) bad "control for the closed dir: $(line)" ;; esac
fi
# a directory with no .git at all is still simply not a repository (control for the rule above)
mkdir -p "$T/perm2/justadir"; mkrepo "$T/perm2/r" r2; ROOTS_OVERRIDE="$T/perm2" run
case "$(line)" in "CHECK unpushed-commits ok · 0 of 1 "*) ok ;; *) bad "a plain dir was counted: $(line)" ;; esac
# a symlink where the memory or the list should be is refused BEFORE anything is opened: nothing is written through it
mkdir "$T/sl"; mkrepo "$T/sl/victim" victim; echo "sentinel" > "$T/sl/victim/keepme.txt"; mkdir -p "$T/slstate/dreamteam"
for f in unpushed-commits.told unpushed-commits.list; do
  rm -f "${T:?}/slstate/dreamteam/"unpushed-commits.*; ln -s "$T/sl/victim/keepme.txt" "$T/slstate/dreamteam/$f"
  DREAMTEAM_UNPUSHED_ROOTS="$T/sl" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/slstate" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_MAIL_CMD="$T/bin/mail" \
    DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1
  case "$(line)" in "CHECK unpushed-commits fail · a state file is a symlink or not a plain file of ours: $f"*) : ;; *) bad "symlinked $f not refused: $(line)" ;; esac
  [ "$(cat "$T/sl/victim/keepme.txt")" = "sentinel" ] && [ -L "$T/slstate/dreamteam/$f" ] || bad "something was written through the symlinked $f"
done
[ "$(cat "$T/sl/victim/keepme.txt")" = "sentinel" ] && ok || bad "the repository file behind the symlink changed"
rm -f "${T:?}/slstate/dreamteam/"unpushed-commits.*
# a first run with no memory file creates it by rename and works
DREAMTEAM_UNPUSHED_ROOTS="$T/sl" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/slstate" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_MAIL_CMD="$T/bin/mail" \
  DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1
[ -f "$T/slstate/dreamteam/unpushed-commits.told" ] && [ ! -L "$T/slstate/dreamteam/unpushed-commits.told" ] && ok || bad "first run did not create the memory file"
# a directory whose name holds a control character is not inspected: an error under a stable printable name,
# never a finding, nobody told; a sibling that sorts before it does not change that name
mkdir "$T/odd"; oddn="$T/odd/we"$'\t'"ird"; mkrepo "$oddn"; : > "$T/mail.log"
ROOTS_OVERRIDE="$T/odd" run
case "$(line)" in "CHECK unpushed-commits warn · 0 of 1 repos ahead for a day or more, 0 without a remote, 1 unreadable · list: "*) ok ;; *) bad "odd name inspected: $(line)" ;; esac
a=$(cat "$T/state/dreamteam/unpushed-commits.list"); [ "$a" = "error"$'\t'"$T/odd/we?ird"$'\t0\t0' ] && ok || bad "odd name row: $a"
mkrepo "$T/odd/aaa" aaa; ROOTS_OVERRIDE="$T/odd" run
grep -qxF "$a" "$T/state/dreamteam/unpushed-commits.list" && ok || bad "the odd name's row changed when a sibling was added"
[ "$(mails)" = 0 ] && ok || bad "an uninspected odd-named dir was told as a finding"

# 13d. review round 3. A broken repository inside a clean ENCLOSING repository is unreadable: git must not climb to
# the parent and report the parent's state as the child's. (The root here is itself a repository.)
mkrepo "$T/enc" enc; mkdir -p "$T/enc/kid/.git"; mkrepo "$T/enc/good" encgood
ROOTS_OVERRIDE="$T/enc" run
case "$(line)" in "CHECK unpushed-commits warn · 0 of 2 repos ahead for a day or more, 0 without a remote, 1 unreadable · list: "*) ok ;; *) bad "a broken child read as its parent: $(line)" ;; esac
grep -q $'^error\t'"$T/enc/kid"$'\t' "$T/state/dreamteam/unpushed-commits.list" && ok || bad "broken child not listed"
# the state dir and the checks dir may not lie inside an inspected root, through any symlink: nothing is created there
mkdir "$T/sy"; mkrepo "$T/sy/victim2" victim2; mkdir -p "$T/systate"; ln -s "$T/sy/victim2" "$T/systate/dreamteam"
before=$(find "$T/sy/victim2" | sort | sha256sum)
DREAMTEAM_UNPUSHED_ROOTS="$T/sy" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/systate" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_MAIL_CMD="$T/bin/mail" \
  DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1
case "$(line)" in "CHECK unpushed-commits fail · the state dir lies inside an inspected root"*) ok ;; *) bad "state dir inside a root accepted: $(line)" ;; esac
[ "$(find "$T/sy/victim2" | sort | sha256sum)" = "$before" ] && ok || bad "files were created inside the repository: $(find "$T/sy/victim2" -newer "$T/systate" | head -n 3)"
old=$(line); mkdir -p "$T/sy/victim2/sub"
DREAMTEAM_UNPUSHED_ROOTS="$T/sy" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/sy/victim2/sub/checks" DREAMTEAM_MAIL_CMD="$T/bin/mail" \
  DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/sy/victim2/sub/checks" ] && [ "$(line)" = "$old" ] && ok || bad "a checks dir inside a root was written to (rc $rc)"
# a directory name with literal backslashes finds its own owner (awk -v would read \n and \\ as escapes)
mkdir "$T/bs"; mkrepo "$T/bs/"'we\nird'; mkrepo "$T/bs/"'back\\slash'; mkrepo "$T/bs/"'wenird'
printf '%s\t%s\n' 'we\nird' lane-a 'back\\slash' lane-b 'wenird' lane-c > "$T/cfg/owners.tsv"; : > "$T/mail.log"
ROOTS_OVERRIDE="$T/bs" run
grep -q $'^lane-a\t.*we\\\\nird (no-remote' "$T/mail.log" && grep -q $'^lane-b\t.*back\\\\\\\\slash (no-remote' "$T/mail.log" && grep -q $'^lane-c\t.*wenird (no-remote' "$T/mail.log" && ok || bad "backslash names not routed to their owners: $(cut -c1-70 "$T/mail.log" | tr '\n' '|')"
[ "$(mails)" = 3 ] && ok || bad "three owners expected, $(mails) messages"
printf 'beta\tluna-web\ngamma\t-oBad Name\n' > "$T/cfg/owners.tsv"

# 13e. review round 4. The branch name is kept byte for byte when asking whether its ref exists: a name ending in
# a no-break space, or holding a byte that is not UTF-8, with a broken ref is unreadable, never "empty".
mkdir "$T/rn"
git init -q -b "main"$' ' "$T/rn/nbsp"; commit "$T/rn/nbsp" one 30
git init -q -b "b"$'\xff' "$T/rn/raw"; commit "$T/rn/raw" one 30
ROOTS_OVERRIDE="$T/rn" run; case "$(line)" in "CHECK unpushed-commits warn · 0 of 2 repos ahead for a day or more, 2 without a remote · list: "*) ok ;; *) bad "odd branch names (control): $(line)" ;; esac
printf '%s\n' 1111111111111111111111111111111111111111 > "$T/rn/nbsp/.git/refs/heads/main"$' '
printf '%s\n' 1111111111111111111111111111111111111111 > "$T/rn/raw/.git/refs/heads/b"$'\xff'
ROOTS_OVERRIDE="$T/rn" run
case "$(line)" in "CHECK unpushed-commits warn · 0 of 2 repos ahead for a day or more, 0 without a remote, 2 unreadable · list: "*) ok ;; *) bad "a broken ref under an odd branch name read as empty: $(line)" ;; esac
# the place the line is published is settled before ANY line, against ALL roots: an early failure, or a state dir
# inside the first root with the checks dir inside the second, writes nothing into either repository
mkdir "$T/two"; mkrepo "$T/two/r1" tr1; mkrepo "$T/two/r2" tr2; mkdir "$T/twostate"; ln -s "$T/two/r1" "$T/twostate/dreamteam"
snap2() { find "$T/two" | sort | sha256sum; }
b=$(snap2); old=$(line)
DREAMTEAM_UNPUSHED_ROOTS="$T/two/r1:$T/two/r2" XDG_STATE_HOME="$T/twostate" DREAMTEAM_CHECKS_DIR="$T/two/r2/checks" DREAMTEAM_NOW="$NOW" \
  DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$(snap2)" = "$b" ] && [ "$(line)" = "$old" ] && ok || bad "state in root 1 + checks in root 2 wrote something (rc $rc)"
DREAMTEAM_UNPUSHED_ROOTS="$T/two" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/two/r2/checks" DREAMTEAM_NOW="$NOW" DREAMTEAM_UNPUSHED_MIN_AGE="soon" \
  DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$(snap2)" = "$b" ] && ok || bad "an early failure line was written into a repository (rc $rc)"
DREAMTEAM_UNPUSHED_ROOTS="$T/two" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_NOW="$NOW" DREAMTEAM_UNPUSHED_MIN_AGE="soon" \
  DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" >/dev/null 2>&1
case "$(line)" in "CHECK unpushed-commits fail · DREAMTEAM_UNPUSHED_MIN_AGE is not a number of seconds"*) ok ;; *) bad "control: the early failure line is not published where it is safe: $(line)" ;; esac

# 14. arguments, lock, units
run --nope 2>/dev/null; [ "$?" = 22 ] && ok || bad "bad argument not 22"
run --list extra 2>/dev/null; [ "$?" = 22 ] && ok || bad "extra argument not 22"
# 5. the local-only allowlist and the bundle status (issue 372)
st() { local r; r=$(realpath "$1"); printf "%s-%s" "$(basename "$r")" "$(printf %s "$r" | sha256sum | cut -c1-32)"; }
bf() { printf "%s/%s-%s.bundle" "$BD" "$(st "$1")" "$2"; }
own() { printf '%s\n' "$(realpath "$1")" > "$BD/$(st "$1").path"; }   # the owner record the weekly run writes; the CHECK counts no bundle without it
mkb() { git -C "$1" bundle create "$(bf "$1" "$2")" --all >/dev/null 2>&1; own "$1"; }
LO="$T/cfg/lo.tsv"; BD="$T/bundles"; mkdir -p "$BD"; HELD="$T/state/dreamteam/unpushed-bundle.held"
lst() { cat "$T/state/dreamteam/unpushed-commits.list"; }
has() { lst | grep -q $'^'"$1"$'\t'"$2"$'\t'; }   # has <kind> <path>: the finding is in the list
git init -q -b main "$P/lo1"; commit "$P/lo1" only 30
rm -f "${LO:?}"; run
has no-remote "$P/lo1" && ok || bad "baseline: no finding for a repo with no remote and no list: $(lst)"
case "$(line)" in *"local-only"*|*"bundled"*) bad "no list, yet the line talks of it: $(line)" ;; *) ok ;; esac
printf '%s\tpersonal letters\t2026-12-10\tjp\n' "$P/lo1" > "$LO"; run
has no-remote "$P/lo1" && bad "an allowlisted no-remote repo is still a finding" || ok
case "$(line)" in *", 1 local-only by decision"*) ok ;; *) bad "the line does not count the local-only repo: $(line)" ;; esac
case "$(line)" in "CHECK unpushed-commits warn · "*"not bundled: lo1"*) ok ;; *) bad "an unbundled listed repo does not warn: $(line)" ;; esac
mkb "$P/lo1" 20261210; run
case "$(line)" in *"stale"*|*"not bundled"*) bad "bundled and current, yet a warning: $(line)" ;; *", bundled 2026-12-10"*) ok ;; *) bad "the line has no bundled date: $(line)" ;; esac
commit "$P/lo1" later 0; run
case "$(line)" in *"stale bundle: lo1"*) ok ;; *) bad "a bundle that lacks HEAD does not warn: $(line)" ;; esac
mkb "$P/lo1" 20261211; run
case "$(line)" in *"stale"*|*"not bundled"*) bad "the newest bundle holds HEAD, yet: $(line)" ;; *) ok ;; esac
printf "%s\n" "$(st "$P/lo1")" > "$HELD"; run
case "$(line)" in *"held (size): lo1"*) ok ;; *) bad "a held repo is not named: $(line)" ;; esac
rm -f "${HELD:?}"
# a bundle with no readable owner record (absent, or a symlink) counts for nothing: not bundled, no bundled date
slo=$(st "$P/lo1"); rm -f "${BD:?}/${slo:?}.path"; run
case "$(line)" in *"not bundled: lo1"*) ok ;; *) bad "a matching bundle with no owner record was counted: $(line)" ;; esac
case "$(line)" in *", bundled "*) bad "a bundle with no owner record set the bundled date: $(line)" ;; *) ok ;; esac
ln -s "$T/nowhere.record" "$BD/$slo.path"; run
case "$(line)" in *"not bundled: lo1"*) ok ;; *) bad "a symlinked owner record was believed: $(line)" ;; esac
rm -f "${BD:?}/${slo:?}.path"
# a stem whose owner record names another path: the CHECK does not read its bundles as this repo's
printf '%s\n' "/somewhere/else/lo1" > "$BD/$(st "$P/lo1").path"; run
case "$(line)" in *"bundle owner differs: lo1"*) ok ;; *) bad "an owner record naming another path is not flagged: $(line)" ;; esac
case "$(line)" in *", bundled "*) bad "a mismatched owner set the bundled date: $(line)" ;; *) ok ;; esac
printf '%s\n' "$(realpath "$P/lo1")" > "$BD/$(st "$P/lo1").path"; run
case "$(line)" in *"owner differs"*) bad "the rightful owner record was flagged: $(line)" ;; *) ok ;; esac
slo=$(st "$P/lo1"); rm -f "${BD:?}/${slo:?}.path"
: > "$LO"; run
has no-remote "$P/lo1" && ok || bad "removed from the list, the repo is not a finding again"
# refused lines: a warn, never silent, and the repo stays a finding
printf '%s\t\t2026-12-10\tjp\n' "$P/lo1" > "$LO"; run
case "$(line)" in *"allowlist line 1 refused: no reason"*) ok ;; *) bad "no reason not refused with a warn: $(line)" ;; esac
has no-remote "$P/lo1" && ok || bad "a refused line excused the repo"
mkdir -p "$T/outside/lo9"; git init -q -b main "$T/outside/lo9"
printf '# a comment\n\n%s\tnot under a root\t2026-12-10\tjp\n' "$T/outside/lo9" > "$LO"; run
case "$(line)" in *"allowlist line 3 refused: path is not under a root"*) ok ;; *) bad "outside path not refused (line number 3 expected): $(line)" ;; esac
printf '%s\tbad date\t2026-13-45\tjp\n' "$P/lo1" > "$LO"; run
case "$(line)" in *"allowlist line 1 refused: bad date"*) ok ;; *) bad "bad date not refused: $(line)" ;; esac
has no-remote "$P/lo1" && ok || bad "a bad-date line excused the repo"
printf '%s\tx\t2026-12-10\tjp\tsideways\n' "$P/lo1" > "$LO"; run
case "$(line)" in *"allowlist line 1 refused: bad kind"*) ok ;; *) bad "bad kind not refused: $(line)" ;; esac
printf '%s\tfirst\t2026-12-10\tjp\n%s\tsecond\t2026-12-10\tjp\n' "$P/lo1" "$P/lo1" > "$LO"; run
case "$(line)" in *"allowlist line 2 refused: duplicate path"*) ok ;; *) bad "duplicate not refused: $(line)" ;; esac
has no-remote "$P/lo1" && bad "the first of two duplicate lines did not count" || ok
# a malformed record (no who, an empty who, an extra column, an empty kind, a trailing CR pair) never suppresses a finding and warns
for shape in '%s\tx\t2026-12-10\n' '%s\tx\t2026-12-10\t\n' '%s\tx\t2026-12-10\tjp\tahead\textra\n' '%s\tx\t2026-12-10\tjp\t\n' '%s\tx\t2026-12-10\tjp\r\r\n'; do
  printf "$shape" "$P/lo1" > "$LO"; run
  has no-remote "$P/lo1" && ok || bad "a malformed record excused the repo: $shape"
  case "$(line)" in *"allowlist line 1 refused"*) ok ;; *) bad "a malformed record was not refused with a warn ($shape): $(line)" ;; esac
done
# a listed repo WITH a remote and an unpushed commit is an ahead finding, whichever kind-less line names it
mkrepo "$P/lo2" lo2; commit "$P/lo2" unpushed 3
printf '%s\tonce had no remote\t2026-12-10\tjp\n' "$P/lo2" > "$LO"; run
has ahead "$P/lo2" && ok || bad "a no-remote-kind repo with a remote and an unpushed commit is not an ahead finding: $(lst)"
# kind ahead: the ahead finding of a fork with a remote is excused; the same line as no-remote kind does not excuse it
printf '%s\tthird-party fork\t2026-12-10\tjp\tahead\n' "$P/lo2" > "$LO"; run
has ahead "$P/lo2" && bad "an ahead-kind repo is still an ahead finding" || ok
case "$(line)" in *", 1 local-only by decision"*) ok ;; *) bad "the ahead-kind repo is not counted: $(line)" ;; esac
printf '%s\tfork\t2026-12-10\tjp\tno-remote\n' "$P/lo2" > "$LO"; run
has ahead "$P/lo2" && ok || bad "an explicit no-remote kind excused an ahead finding"
# kind ahead does not excuse a no-remote finding
printf '%s\tnot a fork\t2026-12-10\tjp\tahead\n' "$P/lo1" > "$LO"; run
has no-remote "$P/lo1" && ok || bad "an ahead-kind line excused a no-remote finding"
# the list is only read: the file is byte-identical after a run
cp "$LO" "$T/lo.before"; run; cmp -s "$LO" "$T/lo.before" && ok || bad "the check wrote the allowlist"
: > "$LO"
# one directory name in two roots: a bundle made for one repo never satisfies the other
mkrepo "$P/dup" dup; mkrepo "$V/dup" dup2; commit "$P/dup" a 30; commit "$V/dup" b 30
printf '%s\tp\t2026-12-10\tjp\n%s\tv\t2026-12-10\tjp\n' "$P/dup" "$V/dup" > "$LO"
mkb "$P/dup" 20261210; run
[ "$(line | grep -o 'not bundled: dup' | wc -l)" = 1 ] && ok || bad "one of two same-named listed repos is bundled, the other not: $(line)"
cp "$(bf "$P/dup" 20261210)" "$(bf "$V/dup" 20261210)"; own "$V/dup"; run
case "$(line)" in *"stale bundle: dup"*) ok ;; *) bad "another repo's bundle under this repo's name satisfied the check: $(line)" ;; esac
: > "$LO"
# a clean root of its own: here ONLY the allowlist can move the status
CL="$T/cl"; mkdir -p "$CL"; git init -q -b main "$CL/c1"; commit "$CL/c1" only 30
rm -f "${T:?}/bundles/"c1-*; printf '%s\tby decision\t2026-12-10\tjp\n' "$CL/c1" > "$LO"
ROOTS_OVERRIDE="$CL" run
[ "$(line)" = "CHECK unpushed-commits warn · 0 of 1 repos ahead for a day or more, 0 without a remote, 1 local-only by decision; not bundled: c1 · list: ~/state/dreamteam/unpushed-commits.list" ] && ok || bad "listed but not bundled, alone in its root: $(line)"
mkb "$CL/c1" 20261210
ROOTS_OVERRIDE="$CL" run
[ "$(line)" = "CHECK unpushed-commits ok · 0 of 1 repos ahead for a day or more, 0 without a remote, 1 local-only by decision, bundled 2026-12-10 · daily, owner Sen" ] && ok || bad "listed and bundled, alone in its root: $(line)"
git init -q -b main "$CL/plainf"; commit "$CL/plainf" x 30; ROOTS_OVERRIDE="$CL" run   # a second repo with no remote and no listing is a finding
case "$(line)" in "CHECK unpushed-commits warn · 0 of 2 repos ahead for a day or more, 1 without a remote, 1 local-only"*) ok ;; *) bad "an unlisted repo beside a listed one: $(line)" ;; esac

( exec 9>> "$T/state/dreamteam/unpushed-commits.lock"; flock -n 9; before=$(line); run 2>/dev/null; rc=$?; [ "$rc" = 75 ] && [ "$before" = "$(line)" ] ) && ok || bad "a held lock did not stop the run with 75"
python3 -I "$ROOT/scripts/lib/unpushed_commits.py" x y z >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "measurer bad arguments not 22"
python3 -I "$ROOT/scripts/lib/unpushed_commits.py" "$NOW" "$DAY" "$T/nowhere" >/dev/null 2>&1; [ "$?" = 2 ] && ok || bad "measurer missing root not 2"
if command -v systemd-analyze >/dev/null 2>&1; then
  d="$T/units"; mkdir "$d"; cp "$ROOT/systemd/dreamteam-unpushed-commits.service" "$ROOT/systemd/dreamteam-unpushed-commits.timer" "$d/"
  out=$(SYSTEMD_UNIT_PATH="$d:" systemd-analyze --user verify "$d/dreamteam-unpushed-commits.timer" 2>&1); rc=$?
  [ "$rc" = 0 ] && ! printf '%s\n' "$out" | grep -q 'unpushed-commits' && ok || bad "units: rc=$rc ${out:0:160}"
  sed -i 's/^OnCalendar=.*/OnCalendar=not a time/' "$d/dreamteam-unpushed-commits.timer"
  out=$(SYSTEMD_UNIT_PATH="$d:" systemd-analyze --user verify "$d/dreamteam-unpushed-commits.timer" 2>&1); rc=$?
  { [ "$rc" != 0 ] || printf '%s\n' "$out" | grep -q 'unpushed-commits'; } && ok || bad "verify accepted a broken timer (control)"
fi
grep -q '^| unpushed-commits |' "$ROOT/docs/CHECKS.md" && ok || bad "docs/CHECKS.md has no row"
# 6. the allowlist is read, never written: it may not be, or lie inside, a file the CHECK itself writes, and the check is made FIRST
#    (before any line can be published, so no early failure can overwrite it either). xreview on Part 1 at 872ed9c and at e2ff2d0.
STD="$T/state/dreamteam"; CHD="$T/checks"
XENV=(); CARGS=()   # extra environment (VAR=value ...) and arguments for the next run_allow
run_allow() {   # run_allow <allowlist path>: one run, stdout and stderr kept
  env DREAMTEAM_UNPUSHED_LOCAL_ONLY="$1" DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" \
    DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar \
    HOME="$T" "${XENV[@]}" bash "$S" "${CARGS[@]}" > "$T/stdout" 2> "$T/stderr"
}
printf '%s\tby decision\t2026-12-10\tjp\n' "$P/lo1" > "$T/allow.golden"
# collide <label> <allowlist path> <state|checks> [ro]: valid records AT that path; the file must survive byte for byte and the collision must
# be refused. `ro` marks a refusal-only case: the unguarded CHECK would not change those bytes (an append-only open, an unused name), so the
# byte comparison alone proves nothing there; the refusal assertion is what counts.
collide() {
  cp "$T/allow.golden" "$2"; cp "$2" "$T/allow.before"; rm -f "${T:?}/stderr"
  run_allow "$2"; local rc=$?
  cmp -s "$2" "$T/allow.before" && ok || bad "$1: the allowlist was overwritten or changed"
  if [ "$3" = state ]; then
    case "$(line)" in "CHECK unpushed-commits fail"*"allowlist path collides with a state file"*) ok ;; *) bad "$1: no collision line published (rc $rc): $(line)" ;; esac
  else
    [ "$rc" = 1 ] && grep -q "collides with a checks file" "$T/stderr" && ok || bad "$1: a checks-dir collision was not refused on stderr with rc 1 (rc $rc): $(cat "$T/stderr")"
  fi
}
# destructive (the unguarded CHECK replaces these files): the findings list and the told memory, and the published line
collide "the findings list" "$STD/unpushed-commits.list" state
collide "the told memory" "$STD/unpushed-commits.told" state
# refusal-only: the lock is opened for append and nothing is written to it; the other names are never touched by the CHECK
collide "the lock (refusal-only: append-only open)" "$STD/unpushed-commits.lock" state ro
collide "another name in the state dir (refusal-only)" "$STD/unpushed-commits.mine.tsv" state ro
collide "a temp-like name in the state dir (refusal-only)" "$STD/.unpushed-commits.raw.fixed" state ro
ln -sf "$STD/unpushed-commits.list" "$T/alias.tsv"; collide "a symlink alias of the findings list" "$T/alias.tsv" state
ln -sf "$STD/unpushed-commits.mine.tsv" "$T/alias3.tsv"; collide "a symlink alias of another name inside the state dir (refusal-only)" "$T/alias3.tsv" state ro
ln -f "$STD/unpushed-commits.told" "$T/hard.tsv"; cp "$T/allow.golden" "$T/hard.tsv"; cp "$T/hard.tsv" "$T/allow.before"; rm -f "${T:?}/stderr"; run_allow "$T/hard.tsv"
cmp -s "$T/hard.tsv" "$T/allow.before" && cmp -s "$STD/unpushed-commits.told" "$T/allow.before" && ok || bad "a hard-linked alias of the told memory was overwritten"
case "$(line)" in *"allowlist path collides with a state file"*) ok ;; *) bad "a hard-linked alias was not refused: $(line)" ;; esac
: > "$CHD/mine.tsv"; ln -sf "$CHD/mine.tsv" "$T/alias4.tsv"; collide "a symlink alias of another name inside the checks dir (refusal-only)" "$T/alias4.tsv" checks ro
collide "another name inside the checks dir (refusal-only)" "$CHD/mine.tsv" checks ro
[ -e "$CHD/unpushed-commits.line" ] || printf 'x\n' > "$CHD/unpushed-commits.line"; ln -f "$CHD/unpushed-commits.line" "$T/hard2.tsv"
collide "a hard link to the published line" "$T/hard2.tsv" checks
ln -sf "$CHD/unpushed-commits.line" "$T/alias2.tsv"; collide "a symlink alias of the published line" "$T/alias2.tsv" checks
collide "the published line file" "$CHD/unpushed-commits.line" checks
CARGS=(--json); collide "the JSON sidecar, with --json" "$CHD/unpushed-commits.json" checks
collide "the published line, with --json" "$CHD/unpushed-commits.line" checks
# every EARLY failure, combined with the line and the sidecar: the unguarded CHECK published these failures before the collision check and
# so replaced the allowlist with a CHECK line (or a sidecar). Now the allowlist survives byte for byte and the collision is what is reported.
early() {   # early <label> <XENV entry> : each target, with and without --json
  local tgt
  for tgt in "$CHD/unpushed-commits.line" "$CHD/unpushed-commits.json"; do
    XENV=("$2"); CARGS=(--json); collide "early failure ($1) with the allowlist at ${tgt##*/}, --json" "$tgt" checks
    XENV=("$2"); CARGS=(); [ "${tgt##*.}" = json ] || collide "early failure ($1) with the allowlist at ${tgt##*/}" "$tgt" checks
  done
  XENV=("$2"); CARGS=(--json); collide "early failure ($1) inside the state dir" "$STD/unpushed-commits.list" state
  XENV=(); CARGS=()
}
early "a bad MIN_AGE" "DREAMTEAM_UNPUSHED_MIN_AGE=soon"
early "a newline in the roots" "DREAMTEAM_UNPUSHED_ROOTS=$P"$'\n'"$V"
early "a relative root" "DREAMTEAM_UNPUSHED_ROOTS=relative/dir"
early "a missing root" "DREAMTEAM_UNPUSHED_ROOTS=$T/no-such-root"
early "an invalid lead" "DREAMTEAM_LEAD_MAIL=Bad Lead"
# a bad argument only prints usage to stderr (no line is published): the allowlist is untouched either way
cp "$T/allow.golden" "$CHD/unpushed-commits.line"; cp "$CHD/unpushed-commits.line" "$T/allow.before"; XENV=(); CARGS=(--nope); run_allow "$CHD/unpushed-commits.line"; rc=$?
[ "$rc" = 22 ] && cmp -s "$CHD/unpushed-commits.line" "$T/allow.before" && ok || bad "a bad argument: rc $rc, or the allowlist changed"
XENV=(); CARGS=()
# the publication path itself: a late failure (a state dir lying inside a root) with the allowlist at the line must not overwrite it either
# (this is what the single check_line wrapper guarantees even if an earlier check were missed)
# negative control: an allowlist anywhere else works, and the line shows it
mkdir -p "$T/elsewhere"; cp "$T/allow.golden" "$T/elsewhere/allow.tsv"; run_allow "$T/elsewhere/allow.tsv"
case "$(line)" in *"1 local-only by decision"*) ok ;; *) bad "negative control: a normal allowlist path was refused or ignored: $(line)" ;; esac
case "$(line)" in *"collides"*) bad "negative control: a collision was reported for a normal path" ;; *) ok ;; esac
# negative control for the early failures: the same failures with a NORMAL allowlist path still publish their line
XENV=("DREAMTEAM_UNPUSHED_MIN_AGE=soon"); CARGS=(); run_allow "$T/elsewhere/allow.tsv"
case "$(line)" in *"fail"*"DREAMTEAM_UNPUSHED_MIN_AGE is not a number"*) ok ;; *) bad "negative control: an early failure was not published with a normal allowlist: $(line)" ;; esac
XENV=()

echo "unpushed-commits: $pass passed, $fail failed"
[ "$fail" = 0 ]
