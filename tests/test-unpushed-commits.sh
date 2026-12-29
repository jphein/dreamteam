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
# its mail names a sender (CHECK mail-from, Flow 9eed9062): unset, agent-mail sends as the bare host sender `agent`
grep -qx 'Environment=AGENT_MAIL_FROM=realmwatch' "$ROOT/systemd/dreamteam-unpushed-commits.service" && ok || bad "the unit sends without AGENT_MAIL_FROM"
# 7. what the CHECK believes about a bundle (xreview round 1 on PR 379; Sen 23:29 ruling B)
cut_after_header() {   # cut_after_header <bundle> <out>: cut a few bytes into the PACK payload (`git bundle verify` and `list-heads` still accept that)
  local off; off=$(grep -a -b -m1 -o '^PACK' "$1" | sed -n 1p | cut -d: -f1); head -c $((off + 16)) "$1" > "$2"
}
mkrepo7() { rm -rf "${P:?}/${1:?}"; git init -q -b main "$P/$1"; commit "$P/$1" first 30; }
fresh7() { rm -rf "${BD:?}"; mkdir -p "$BD"; rm -f "${HELD:?}"; }
# (1) a bundle whose payload is cut off, or that is empty, is NOT a backup: it is warned about and never read as `bundled <date>`
mkrepo7 b7; printf '%s\tx\t2026-12-10\tjp\n' "$P/b7" > "$LO"; fresh7; mkb "$P/b7" 20261210; run
case "$(line)" in *", bundled 2026-12-10"*) case "$(line)" in *"invalid"*|*"stale"*|*"not bundled"*) bad "control: a good bundle warned: $(line)" ;; *) ok ;; esac ;; *) bad "control: a good bundle is not read as bundled: $(line)" ;; esac
B7=$(bf "$P/b7" 20261210); cp "$B7" "$T/b7.good"; cut_after_header "$T/b7.good" "$B7"; run
git -C "$P/b7" bundle verify "$B7" >/dev/null 2>&1 && ok || bad "positive control: git bundle verify no longer accepts a bundle cut after its header (the premise of this fix)"
case "$(line)" in *"invalid bundle"*"b7"*) ok ;; *) bad "a truncated bundle was not warned about: $(line)" ;; esac
case "$(line)" in *", bundled "*) bad "a truncated bundle was read as bundled: $(line)" ;; *) ok ;; esac
: > "$B7"; run
case "$(line)" in *"invalid bundle"*"b7"*) ok ;; *) bad "an empty bundle file was not warned about: $(line)" ;; esac
case "$(line)" in *", bundled "*) bad "an empty bundle file was read as bundled: $(line)" ;; *) ok ;; esac
# a corrupt NEWER file does not hide a good older one: the good one is what counts (and the corrupt one is named)
cp "$T/b7.good" "$B7"; : > "$(bf "$P/b7" 20270101)"; run
case "$(line)" in *", bundled 2026-12-10"*) ok ;; *) bad "a corrupt newer file hid the good older bundle: $(line)" ;; esac
case "$(line)" in *"invalid bundle newer than the last good one: b7"*) ok ;; *) bad "a corrupt newer file was not named: $(line)" ;; esac
# (3) a branch other than HEAD's, with commits the bundle does not hold, makes the bundle stale
fresh7; mkb "$P/b7" 20261210; run
case "$(line)" in *"stale"*) bad "control: a current bundle is stale: $(line)" ;; *) ok ;; esac
git -C "$P/b7" checkout -q -b side7; commit "$P/b7" "only on the side branch" 0; git -C "$P/b7" checkout -q main; run
case "$(line)" in *"stale bundle: b7"*) ok ;; *) bad "a new local branch with unique commits did not make the bundle stale: $(line)" ;; esac
mkb "$P/b7" 20261210; run
case "$(line)" in *"stale"*) bad "negative control: a bundle made after the branch is stale: $(line)" ;; *) ok ;; esac
commit "$P/b7" "moves main only" 0; mkb "$P/b7" 20261210; run
git -C "$P/b7" checkout -q side7; commit "$P/b7" "side moves on" 0; git -C "$P/b7" checkout -q main; run
case "$(line)" in *"stale bundle: b7"*) ok ;; *) bad "a branch tip that moved since the bundle did not make it stale: $(line)" ;; esac
mkb "$P/b7" 20261210; git -C "$P/b7" checkout -q --detach; commit "$P/b7" "detached work" 0; run
case "$(line)" in *"stale bundle: b7"*) ok ;; *) bad "commits on a detached HEAD did not make the bundle stale: $(line)" ;; esac
git -C "$P/b7" checkout -q main
# (2) an allowlisted repository that was moved or deleted is named, never skipped silently
fresh7; mkrepo7 gone7; mkrepo7 mv7; printf '%s\tx\t2026-12-10\tjp\n%s\tx\t2026-12-10\tjp\n' "$P/gone7" "$P/mv7" > "$LO"
rm -rf "${P:?}/gone7"; mv "$P/mv7" "$P/mv7.moved"; run
case "$(line)" in *"allowlisted repository missing (moved or deleted): "*"/gone7"*) ok ;; *) bad "a deleted allowlisted repository was not named: $(line)" ;; esac
case "$(line)" in *"allowlisted repository missing (moved or deleted): "*"/mv7"*) ok ;; *) bad "a moved allowlisted repository was not named: $(line)" ;; esac
rm -rf "${P:?}/mv7.moved" "${P:?}/b7"; : > "$LO"; fresh7
# --- round 2 on PR 379 (xreview round 2; Sen's recommendation A)
GITREAL=$(command -v git)
run_t() {   # one CHECK run under an EXTERNAL timeout: a hang is rc 124, never a stuck suite
  env DREAMTEAM_UNPUSHED_LOCAL_ONLY="$T/cfg/lo.tsv" DREAMTEAM_BUNDLE_DIR="$T/bundles" DREAMTEAM_UNPUSHED_ROOTS="$P:$V" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" \
    DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar HOME="$T" \
    timeout 60 bash "$S" "$@" > "$T/stdout"
}
# (1) a FIFO, or a symlink to one, named like a bundle never blocks the CHECK; a good older bundle still counts
mkrepo7 c7; printf '%s\tx\t2026-12-10\tjp\n' "$P/c7" > "$LO"; fresh7; mkb "$P/c7" 20261210
mkfifo "$(bf "$P/c7" 20270101)"; mkfifo "$T/c7.fifo"; ln -s "$T/c7.fifo" "$(bf "$P/c7" 20270102)"
run_t; rc=$?
[ "$rc" != 124 ] && ok || bad "the CHECK hung on a FIFO named like a bundle (rc 124)"
case "$(line)" in *", bundled 2026-12-10"*"invalid bundle newer than the last good one: c7"*|*"invalid bundle newer than the last good one: c7"*", bundled 2026-12-10"*) ok ;; *) bad "a FIFO and a symlink-to-FIFO were not named, or hid the good bundle (rc $rc): $(line)" ;; esac
BF1=$(bf "$P/c7" 20270101); BF2=$(bf "$P/c7" 20270102); rm -f "${BF1:?}" "${BF2:?}"; run_t; rc=$?
[ "$rc" != 124 ] && case "$(line)" in *"invalid"*) bad "negative control: a good bundle alone warned: $(line)" ;; *", bundled 2026-12-10"*) ok ;; *) bad "negative control: a good bundle is not bundled: $(line)" ;; esac
# (2) a failed or timed-out branch listing is NOT "zero branches": it is said, never read as ok
mkdir -p "$T/gstub"; printf '%s\n' '#!/bin/sh' 'case " $* " in *"--format=%(objectname) %(refname)"*)' '  [ "$GSTUB_MODE" = fail ] && exit 1' '  [ "$GSTUB_MODE" = hang ] && sleep 5 ;; *" bundle verify "*)' '  [ "$GSTUB_MODE" = verifyhang ] && sleep 5 ;; esac' "exec \"$GITREAL\" \"\$@\"" > "$T/gstub/git"; chmod +x "$T/gstub/git"
git -C "$P/c7" branch side8; mkb "$P/c7" 20261210
PATH="$T/gstub:$PATH" GSTUB_MODE=none run
case "$(line)" in *"measurement failed"*|*"stale"*) bad "control: a working listing warned: $(line)" ;; *) ok ;; esac
PATH="$T/gstub:$PATH" GSTUB_MODE=fail run
case "$(line)" in *"measurement failed (the branch tips could not be read"*"c7"*) ok ;; *) bad "ONLY for-each-ref failed (verify and HEAD fine) and the CHECK did not say so: $(line)" ;; esac
PATH="$T/gstub:$PATH" GSTUB_MODE=hang DREAMTEAM_GIT_TIMEOUT=1 run
case "$(line)" in *"measurement failed (the branch tips could not be read"*"c7"*) ok ;; *) bad "a timed-out for-each-ref was read as zero branches: $(line)" ;; esac
# a verifier that times out is NO verdict: a measurement failure is said, the good bundle is never called invalid
PATH="$T/gstub:$PATH" GSTUB_MODE=verifyhang DREAMTEAM_GIT_TIMEOUT=1 run
case "$(line)" in *"measurement failed (a bundle could not be verified"*"c7"*) ok ;; *) bad "a timed-out bundle verification was not reported as a measurement failure: $(line)" ;; esac
case "$(line)" in *"invalid bundle"*) bad "a timed-out bundle verification was called an invalid bundle: $(line)" ;; *) ok ;; esac
PATH="$T/gstub:$PATH" GSTUB_MODE=none run
case "$(line)" in *"measurement failed"*|*"invalid bundle"*) bad "control: the same good bundle warned once the verifier works: $(line)" ;; *", bundled 2026-12-10"*) ok ;; *) bad "control: the good bundle is not bundled: $(line)" ;; esac
# round 4: the measurement failure is said even when the repo is HELD over the size cap (it was hidden behind `held (size)`)
HST=$(st "$P/c7"); printf '%s\n' "$HST" > "$HELD"
PATH="$T/gstub:$PATH" GSTUB_MODE=verifyhang DREAMTEAM_GIT_TIMEOUT=1 run
case "$(line)" in *"held (size): c7"*"measurement failed (a bundle could not be verified"*|*"measurement failed (a bundle could not be verified"*"held (size): c7"*) ok ;; *) bad "held plus a verify timeout: the measurement failure was hidden or the held warning lost: $(line)" ;; esac
rm -f "${HELD:?}"
# an unreadable (EACCES) valid bundle is a measurement failure, never an invalid bundle
if [ "$(id -u)" != 0 ]; then
  C7B=$(bf "$P/c7" 20261210); chmod 000 "$C7B"; run; chmod 600 "$C7B"
  case "$(line)" in *"measurement failed (a bundle could not be verified"*"c7"*) ok ;; *) bad "an unreadable valid bundle was not reported as a measurement failure: $(line)" ;; esac
  case "$(line)" in *"invalid bundle"*) bad "an unreadable valid bundle was called invalid: $(line)" ;; *) ok ;; esac
  run; case "$(line)" in *"measurement failed"*|*"invalid bundle"*) bad "control: readable again, still warning: $(line)" ;; *", bundled 2026-12-10"*) ok ;; *) bad "control: readable again but not bundled: $(line)" ;; esac
fi
rm -rf "${P:?}/c7"; : > "$LO"; fresh7


# 6. the ALLOWLIST GUARD: the allowlist is READ, never written, so it may not be, lie inside, or be a hard link to a file this run writes; the check is
#    made FIRST, before any line can be published, so none of the CHECK's own early failures can overwrite it either (xreview on Part 1). It is a
#    simple early check (realpath -m of the allowlist, the checks dir, the state dir); the older guard that the checks dir and the state dir may not
#    lie inside an inspected root is unchanged (tests near "the state dir and the checks dir may not lie inside an inspected root" above).
MX="$T/mx"; mxn=0
mx_new() {   # a fresh world under $MX/cN: state dir, checks dir (both with sentinel files), an other/ dir, a zroot/ dir
  mxn=$((mxn+1)); C="$MX/c$mxn"; rm -rf "${C:?}"; mkdir -p "$C/state/dreamteam" "$C/checks" "$C/o" "$C/zroot"
  local f; for f in list told lock; do printf 'SENTINEL\n' > "$C/state/dreamteam/unpushed-commits.$f"; done
  printf 'SENTINEL\n' > "$C/checks/unpushed-commits.line"; printf '{}\n' > "$C/checks/unpushed-commits.json"
  ALLOW="$C/o/allow.tsv"; ROOTBASE="$P:$V"; CHK="$C/checks"; XDG="$C/state"; XENV=(); CARGS=(); WANT=""
}
printf '%s\tby decision\t2026-12-10\tjp\n' "$P/lo1" > "$T/allow.golden"
mx_layout() {   # mx_layout <name>: puts valid allowlist records at the unsafe place and sets WANT (the phrase stderr must carry)
  local s="$C/state/dreamteam" k="$C/checks"
  case "$1" in
    safe)      cp "$T/allow.golden" "$ALLOW" ;;
    line)      ALLOW="$k/unpushed-commits.line"; WANT="collides with a checks file" ;;
    json)      ALLOW="$k/unpushed-commits.json"; WANT="collides with a checks file" ;;
    json-j)    ALLOW="$k/unpushed-commits.json"; WANT="collides with a checks file"; CARGS=(--json) ;;
    told)      ALLOW="$s/unpushed-commits.told"; WANT="collides with a state file" ;;
    list)      ALLOW="$s/unpushed-commits.list"; WANT="collides with a state file" ;;
    lock)      ALLOW="$s/unpushed-commits.lock"; WANT="collides with a state file" ;;
    instate)   ALLOW="$s/other.tsv"; WANT="collides with a state file" ;;
    inchk)     ALLOW="$k/mine.tsv"; WANT="collides with a checks file" ;;
    sym-inchk) : > "$k/mine.tsv"; ALLOW="$C/o/sym3.tsv"; ln -sf "$k/mine.tsv" "$ALLOW"; WANT="collides with a checks file" ;;
    sym-instate) : > "$s/mine.tsv"; ALLOW="$C/o/sym4.tsv"; ln -sf "$s/mine.tsv" "$ALLOW"; WANT="collides with a state file" ;;
    hard-line) ALLOW="$C/o/hard1.tsv"; ln -f "$k/unpushed-commits.line" "$ALLOW"; WANT="collides with a checks file" ;;
    hard-told) ALLOW="$C/o/hard2.tsv"; ln -f "$s/unpushed-commits.told" "$ALLOW"; WANT="collides with a state file" ;;
    sym-line)  ALLOW="$C/o/sym1.tsv"; ln -sf "$k/unpushed-commits.line" "$ALLOW"; WANT="collides with a checks file" ;;
    sym-list)  ALLOW="$C/o/sym2.tsv"; ln -sf "$s/unpushed-commits.list" "$ALLOW"; WANT="collides with a state file" ;;
    chk-root-allow) CHK="$C/zroot/checks"; mkdir -p "$CHK"; ALLOW="$CHK/unpushed-commits.line"; ROOTBASE="$C/zroot"; WANT="collides with a checks file" ;;
  esac
  case "$1" in line|json|json-j|told|list|lock|instate|inchk|chk-root-allow) mkdir -p "$(dirname "$ALLOW")"; cp "$T/allow.golden" "$ALLOW" ;; esac
}
mx_ef() {   # mx_ef <name>: one of the CHECK's existing early failures, added to whatever the layout set up
  case "$1" in
    none) ;;
    age) XENV+=("DREAMTEAM_UNPUSHED_MIN_AGE=soon") ;;
    nlroots) ROOTBASE="$ROOTBASE:bad"$'\n'"root" ;;
    relroot) ROOTBASE="$ROOTBASE:relative/dir" ;;
    missroot) ROOTBASE="$ROOTBASE:$C/no-such-root" ;;
    lead) XENV+=("DREAMTEAM_LEAD_MAIL=Bad Lead") ;;
    stateprob) : > "$C/stfile"; XDG="$C/stfile" ;;
    badarg) CARGS+=(--nope) ;;
  esac
}
mx_snap() { ( cd "$C" && find . | sort && find . -type f -printf '%p %i %s\n' | sort && find . -type f -exec sha256sum {} + | sort && find . -type l -printf '%p -> %l\n' | sort ); }
mx_run() {
  env DREAMTEAM_UNPUSHED_LOCAL_ONLY="$ALLOW" DREAMTEAM_UNPUSHED_ROOTS="$ROOTBASE" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$XDG" DREAMTEAM_CHECKS_DIR="$CHK" \
    DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar \
    HOME="$T" "${XENV[@]}" bash "$S" "${CARGS[@]}" > "$T/mx.out" 2> "$T/mx.err"
}
# (a) the matrix: every early failure the CHECK already had x every allowlist collision. Nothing created or changed anywhere in the world, stderr
# says why, exit 1 (a bad argument is refused before the guard: usage on stderr, exit 22, nothing touched).
for lay in line json json-j told list lock instate inchk sym-inchk sym-instate hard-line hard-told sym-line sym-list chk-root-allow; do
  for ef in none age nlroots relroot missroot lead stateprob badarg; do
    # a state problem replaces the state dir: layouts that point INTO the state dir would no longer be there
    case "$lay:$ef" in told:stateprob|list:stateprob|lock:stateprob|instate:stateprob|sym-instate:stateprob|hard-told:stateprob|sym-list:stateprob) continue ;; esac
    mx_new; mx_layout "$lay"; mx_ef "$ef"; snap0=$(mx_snap); mx_run; rc=$?; snap1=$(mx_snap)
    [ "$snap0" = "$snap1" ] && ok || bad "$lay x $ef: something was created or changed: $(diff <(printf '%s\n' "$snap0") <(printf '%s\n' "$snap1") | head -4)"
    if [ "$ef" = badarg ]; then
      [ "$rc" = 22 ] && grep -q "^usage:" "$T/mx.err" && ok || bad "$lay x $ef: a bad argument was not usage + exit 22 (rc $rc): $(cat "$T/mx.err")"
    else
      [ "$rc" = 1 ] && grep -q "$WANT" "$T/mx.err" && [ ! -s "$T/mx.out" ] && ok || bad "$lay x $ef: not refused on stderr with exit 1 and nothing on stdout (rc $rc, want '$WANT'): $(cat "$T/mx.err") / $(cat "$T/mx.out")"
    fi
  done
done
# (a1) a symlink loop in the allowlist path is refused on stderr with the loop-walk diagnostic whatever the resolver does (GNU `realpath -m` SUCCEEDS on a
# loop, uutils fails): the walk classifies every component of the spelling BEFORE the resolver is asked. The resolver FAILING is a separate refusal.
if realpath --version 2>&1 | head -n 1 | grep -qi 'GNU coreutils'; then RP=gnu; else RP=other; fi
mx_new; mx_layout safe; ln -s "$C/loopb" "$C/loopa"; ln -s "$C/loopa" "$C/loopb"; ALLOW="$C/loopa/allow.tsv"; snap0=$(mx_snap); mx_run; rc=$?; snap1=$(mx_snap)
[ "$rc" = 1 ] && grep -q "a symlink loop" "$T/mx.err" && [ ! -s "$T/mx.out" ] && ok || bad "an allowlist path under a symlink loop ($RP realpath) was not refused with the loop diagnostic (rc $rc): $(cat "$T/mx.err")"
[ "$snap0" = "$snap1" ] && ok || bad "an allowlist path under a symlink loop ($RP realpath) changed the world"
mkdir -p "$T/rpfail"; printf '%s\n' '#!/bin/sh' 'exit 1' > "$T/rpfail/realpath"; chmod +x "$T/rpfail/realpath"
mx_new; mx_layout safe; XENV+=("PATH=$T/rpfail:$PATH"); snap0=$(mx_snap); mx_run; rc=$?; snap1=$(mx_snap)
[ "$rc" = 1 ] && grep -q "cannot resolve the checks dir" "$T/mx.err" && [ "$snap0" = "$snap1" ] && ok || bad "a resolver that fails was not refused on stderr with nothing written (rc $rc): $(cat "$T/mx.err")"
# (a2) a root that is a symlink loop is refused on stderr by the loop walk, before anything is published, with the real resolver AND with a stub that
# behaves like GNU `realpath -m` (prints the absolute argument), which runs everywhere. Removing the walk turns both red.
mkdir -p "$T/rpstub"; printf '%s\n' '#!/bin/sh' 'for a in "$@"; do last=$a; done' 'case "$last" in /*) printf "%s\n" "$last" ;; *) printf "%s/%s\n" "$PWD" "$last" ;; esac' > "$T/rpstub/realpath"; chmod +x "$T/rpstub/realpath"
for res in real stub; do
  mx_new; mx_layout safe; ln -s "$C/loopb" "$C/loopa"; ln -s "$C/loopa" "$C/loopb"; ROOTBASE="$P:$C/loopa"; [ "$res" = stub ] && XENV+=("PATH=$T/rpstub:$PATH")
  cp "$ALLOW" "$T/allow.before"; snap0=$(mx_snap); mx_run; rc=$?; snap1=$(mx_snap)
  cmp -s "$ALLOW" "$T/allow.before" && ok || bad "root loop ($res resolver): the allowlist changed"
  [ "$snap0" = "$snap1" ] && ok || bad "root loop ($res resolver): something was created or changed"
  [ "$rc" = 1 ] && grep -q "a symlink loop" "$T/mx.err" && ok || bad "root loop ($res resolver, $RP realpath): no loop-walk diagnostic on stderr (rc $rc): $(cat "$C/checks/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")"
done
# (b) the control: a SAFE layout still publishes each early failure line
declare -A WANTLINE=([age]="DREAMTEAM_UNPUSHED_MIN_AGE is not a number" [nlroots]="DREAMTEAM_UNPUSHED_ROOTS holds a newline" [relroot]="a root is not an absolute path" \
  [missroot]="is not a readable directory" [lead]="DREAMTEAM_LEAD_MAIL is not a plain lane name" [stateprob]="no state dir")
for ef in age nlroots relroot missroot lead stateprob; do
  mx_new; mx_layout safe; mx_ef "$ef"; mx_run; rc=$?
  case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*"${WANTLINE[$ef]}"*) ok ;; *) bad "control: a safe layout did not publish the $ef failure (rc $rc): $(cat "$CHK/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")" ;; esac
done
mx_new; mx_layout safe; mx_run; case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "control: a normal allowlist path was refused or ignored: $(cat "$CHK/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")" ;; esac
# (c) STRUCTURAL: no publication (a check_line call, a temp file, an mkdir, a lock, a move) appears at a line before the end of the allowlist guard
pf_begin=$(grep -m1 -n '^# ---- ALLOWLIST GUARD BEGIN ----' "$S" | cut -d: -f1); pf_end=$(grep -m1 -n '^# ---- ALLOWLIST GUARD END ----' "$S" | cut -d: -f1)
early_writes() {   # early_writes <file> <end line>: the non-comment lines before it that publish or write
  awk -v e="$2" 'NR < e && $0 !~ /^[[:space:]]*#/ && /check_line|mktemp|mkdir|exec 9|mv -|rm -|tee |>> |> "/ { print NR ": " $0 }' "$1"
}
[ -n "$pf_begin" ] && [ -n "$pf_end" ] && [ "$pf_begin" -lt "$pf_end" ] && ok || bad "the allowlist guard markers are missing or out of order ($pf_begin, $pf_end)"
[ -z "$(early_writes "$S" "${pf_end:-0}")" ] && ok || bad "a publication or write precedes the end of the allowlist guard: $(early_writes "$S" "${pf_end:-0}")"
printf '%s\n' 'a=1' 'check_line "$NAME" fail "x" "$OWNER"' '# ---- ALLOWLIST GUARD END ----' > "$T/early.pos"
[ -n "$(early_writes "$T/early.pos" 3)" ] && ok || bad "positive control: the structural check cannot see a check_line before the marker"
printf '%s\n' 'a=1' '# check_line is mentioned in a comment' 'realpath -m -- "$x"' '# ---- ALLOWLIST GUARD END ----' 'check_line "$NAME" fail "x" "$OWNER"' > "$T/early.neg"
[ -z "$(early_writes "$T/early.neg" 4)" ] && ok || bad "negative control: a comment or a call after the marker was flagged"
# (d) allow_real is the allowlist everywhere: an allowlist reached through a symlink alias is read through the resolved path the guard checked
mx_new; cp "$T/allow.golden" "$C/o/real.tsv"; ln -s "$C/o/real.tsv" "$C/o/alias.tsv"; ALLOW="$C/o/alias.tsv"; mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "an allowlist reached through a symlink alias was not read via its resolved path: $(cat "$CHK/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")" ;; esac

# 7. publication safety (Flow row a289069f; xreview on PR 375 rounds 8 and 9): a path is judged and written by ONE spelling, and a path that cannot be
#    classified is never treated as safe. Findings 1-6 of the PR body; each block names the finding it pins.
mx_expect() {   # mx_expect <label> <want phrase>: the last mx_run refused on stderr, exit 1, nothing on stdout, and snap0 = snap1
  [ "$rc" = 1 ] && grep -q -- "$2" "$T/mx.err" && [ ! -s "$T/mx.out" ] && ok || bad "$1: not refused with '$2' (rc $rc): $(cat "$T/mx.err") / $(cat "$T/mx.out")"
  [ "$snap0" = "$snap1" ] && ok || bad "$1: something was created or changed: $(diff <(printf '%s\n' "$snap0") <(printf '%s\n' "$snap1") | head -4)"
}
mx_go() { snap0=$(mx_snap); mx_run; rc=$?; snap1=$(mx_snap); }
if [ "$(id -u)" != 0 ]; then
  # finding 1 (r8 #1): a component that cannot be classified (here EACCES on an ancestor) is refused BEFORE any publication; the reviewer's layout is a symlink
  # `hidden/root` inside an unsearchable directory that points at the real checks dir, configured as the inspected root.
  mx_new; mx_layout safe; mkdir "$C/hidden"; ln -s "$C/checks" "$C/hidden/root"; ROOTBASE="$P:$C/hidden/root"
  snap0=$(mx_snap); chmod 000 "$C/hidden"; mx_run; rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "unsearchable ancestor of a root that points at the checks dir" "cannot classify a path component"
  mx_new; mx_layout safe; mkdir "$C/hidden"; ln -s "$C/checks" "$C/hidden/root"; ROOTBASE="$P:$C/hidden/root"; mx_go
  mx_expect "control: the same layout with a searchable ancestor is the checks-dir-in-a-root refusal" "the checks dir lies inside an inspected root"
  # (ordering) a LATER root that cannot be classified is refused before an EARLIER missing root publishes its failure line
  mx_new; mx_layout safe; mkdir "$C/hidden"; ln -s "$C/checks" "$C/hidden/root"; ROOTBASE="$P:$C/no-such-root:$C/hidden/root"
  snap0=$(mx_snap); chmod 000 "$C/hidden"; mx_run; rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "ordering: an earlier missing root and a later unclassifiable one" "cannot classify a path component"
  [ "$(cat "$C/checks/unpushed-commits.line")" = SENTINEL ] && ok || bad "ordering: a line was published before the later root was judged"
  # an allowlist behind an unsearchable directory
  mx_new; mx_layout safe; mkdir "$C/hidden"; ALLOW="$C/hidden/allow.tsv"
  snap0=$(mx_snap); chmod 000 "$C/hidden"; mx_run; rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "an allowlist inside an unsearchable directory" "cannot classify a path component"
fi
# any other errno is unclassifiable too (ENAMETOOLONG here, through a stat that says so); a missing component is the supported layout
mkdir -p "$T/statstub"; printf '%s\n' '#!/bin/sh' 'for a in "$@"; do last=$a; done' \
  'case "$last" in */toolong) echo "stat: cannot statx '"'"'$last'"'"': File name too long" >&2; exit 1 ;; esac' "exec $(command -v stat) \"\$@\"" > "$T/statstub/stat"; chmod +x "$T/statstub/stat"
mx_new; mx_layout safe; ROOTBASE="$P:$C/toolong"; XENV+=("PATH=$T/statstub:$PATH"); mx_go
mx_expect "a root whose component stat answers ENAMETOOLONG" "cannot classify a path component"
mx_new; mx_layout safe; ROOTBASE="$P:$C/no-such-root"; XENV+=("PATH=$T/statstub:$PATH"); mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*"is not a readable directory"*) ok ;; *) bad "control: a missing root through the same stat stub no longer publishes its failure line: $(cat "$T/mx.err")" ;; esac
# finding 2 (r8 #2): the identity checks and the existence check use allow_real. The spelling `new/../..` cannot be traversed (new is absent); its canonical path is outside the state dir.
for hl in told list lock; do
  mx_new; mx_layout none; ln -f "$C/state/dreamteam/unpushed-commits.$hl" "$C/o/allow.tsv"; ALLOW="$C/zroot/new/../../o/allow.tsv"; mx_go
  mx_expect "allowlist spelled through an absent dir, canonical path a hard link to the state $hl" "collides with a state file"
done
mx_new; mx_layout none; ln -f "$C/checks/unpushed-commits.line" "$C/o/allow.tsv"; ALLOW="$C/zroot/new/../../o/allow.tsv"; mx_go
mx_expect "allowlist spelled through an absent dir, canonical path a hard link to the line" "collides with a checks file"
mx_new; mx_layout safe; ALLOW="$C/zroot/new/../../o/allow.tsv"; mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "control: a legitimate canonical allowlist with that spelling was silently skipped: $(cat "$CHK/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")" ;; esac
# finding 4 (r9 #1): the bytes of a path are kept, a trailing newline of the NAME included
NL=$'\n'
mx_new; mx_layout safe; CHK="$C/nlchk$NL"; mkdir -p "$CHK"; ALLOW="$CHK/unpushed-commits.line"; cp "$T/allow.golden" "$ALLOW"; mx_go
mx_expect "checks dir named with a trailing newline, allowlist is its line" "collides with a checks file"
mx_new; mx_layout safe; CHK="$C/nlchk$NL"; mkdir -p "$CHK"; ALLOW="$CHK/mine.tsv"; cp "$T/allow.golden" "$ALLOW"; mx_go
mx_expect "checks dir named with a trailing newline, allowlist inside it" "collides with a checks file"
mx_new; mx_layout safe; mkdir -p "$C/stnl$NL" "$C/st2"; ln -s "$C/stnl$NL" "$C/st2/dreamteam"; XDG="$C/st2"; ALLOW="$C/stnl$NL/unpushed-commits.list"; cp "$T/allow.golden" "$ALLOW"; mx_go
mx_expect "state dir (a symlink to a dir named with a trailing newline), allowlist is its list" "collides with a state file"
mx_new; mx_layout none; ALLOW="$C/o/allow.tsv$NL"; cp "$T/allow.golden" "$ALLOW"; mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "an allowlist whose NAME ends in a newline was not read (its name was changed before the existence test): $(cat "$CHK/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")" ;; esac
mx_new; mx_layout none; cp "$T/allow.golden" "$C/o/allow.tsv$NL"; ALLOW="$C/o/allow.tsv"; mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in *"local-only by decision"*) bad "negative control: allow.tsv was read as allow.tsv<newline>" ;; *) ok ;; esac
# finding 5 (r9 #2): the root directory. Everything lies inside `/`; `/a/b` is not inside `/a/bc` (control). Only as a non-root user: the bug would write there.
if [ "$(id -u)" != 0 ]; then
  mx_new; mx_layout safe; CHK=/; ALLOW=/unpushed-commits.line; mx_go
  mx_expect "checks dir /, allowlist absent at /unpushed-commits.line" "collides with a checks file"
  mx_new; mx_layout safe; mkdir -p "$C/rs"; ln -s / "$C/rs/dreamteam"; XDG="$C/rs"; ALLOW=/unpushed-commits.list; mx_go
  mx_expect "state dir resolving to /, allowlist absent at /unpushed-commits.list" "collides with a state file"
  mkdir -p "$T/py3fail"; printf '%s\n' '#!/bin/sh' 'exit 1' > "$T/py3fail/python3"; chmod +x "$T/py3fail/python3"
  mx_new; mx_layout safe; ROOTBASE=/; XENV+=("PATH=$T/py3fail:$PATH"); mx_go
  mx_expect "an inspected root of /, the checks dir lies inside it" "the checks dir lies inside an inspected root"
fi
mx_new; mx_layout safe; CHK="$C/o/ab"; mkdir -p "$CHK" "$C/o/abc"; ALLOW="$C/o/abc/allow.tsv"; cp "$T/allow.golden" "$ALLOW"; mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "control: /a/ab is not /a/abc (a sibling with a common prefix was refused): $(cat "$CHK/unpushed-commits.line" 2>&1) / $(cat "$T/mx.err")" ;; esac
mx_new; mx_layout safe; mkdir -p "$C/o/ab" "$C/o/abc"; CHK="$C/o/abc"; ROOTBASE="$P:$C/o/ab"; mx_run
case "$(cat "$CHK/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits "*) ok ;; *) bad "control: a checks dir /a/abc was taken for lying inside the root /a/ab: $(cat "$T/mx.err")" ;; esac
# finding 6: every write goes through the canonical path that was judged. Instrument: strace of every open-for-write, mkdir, rename and link of the whole run
# (the lock is an `exec 9>>` redirection that no stub could see). A positive control first: the same trace must SHOW the writes under the canonical names.
if command -v strace >/dev/null 2>&1 && strace -qq -o /dev/null true 2>/dev/null; then
  mx_new; mx_layout safe; mkdir -p "$C/real-st" "$C/real-ck"; ln -s "$C/real-st" "$C/alias-st"; ln -s "$C/real-ck" "$C/alias-ck"; XDG="$C/alias-st"; CHK="$C/alias-ck"; CARGS=(--json)
  mkdir -p "$T/mkstub"; : > "$T/mkdir.log"
  { echo '#!/bin/sh'; echo "echo \"\$*\" >> \"$T/mkdir.log\""; echo "$(command -v mkdir) \"\$@\""; } > "$T/mkstub/mkdir"; chmod +x "$T/mkstub/mkdir"
  PATH="$T/mkstub:$PATH" strace -f -qq -e trace=openat,open,creat,mkdir,mkdirat,rename,renameat,renameat2,link,linkat,symlink,unlink,unlinkat -o "$T/mx.strace" \
    env DREAMTEAM_UNPUSHED_LOCAL_ONLY="$ALLOW" DREAMTEAM_UNPUSHED_ROOTS="$ROOTBASE" DREAMTEAM_NOW="$NOW" XDG_STATE_HOME="$XDG" DREAMTEAM_CHECKS_DIR="$CHK" \
    DREAMTEAM_MAIL_CMD="$T/bin/mail" DREAMTEAM_LEAD_MAIL=lead DREAMTEAM_REPO_OWNERS="$T/cfg/owners.tsv" DREAMTEAM_CHECK_HOST=familiar HOME="$T" bash "$S" --json > "$T/mx.out" 2> "$T/mx.err"
  writes=$(grep -E 'O_WRONLY|O_RDWR|O_CREAT|mkdir|rename|link|unlink' "$T/mx.strace" | grep -v ENOENT)
  printf '%s\n' "$writes" | grep -q "$C/real-ck/unpushed-commits" && printf '%s\n' "$writes" | grep -q "$C/real-st/dreamteam/unpushed-commits" && ok || bad "positive control: the strace shows no write under the canonical names (the instrument is blind): $(printf '%s\n' "$writes" | head -n 3)"
  # mkdir -p walks relative components in the kernel, so strace cannot name its path: the argument it was given is logged by a stub (positive control: the canonical one)
  grep -qF "$C/real-st/dreamteam" "$T/mkdir.log" && ok || bad "positive control: the mkdir stub did not see the canonical state dir: $(cat "$T/mkdir.log")"
  grep -qF -e "alias-st" -e "alias-ck" "$T/mkdir.log" && bad "mkdir was given the spelling that was not judged: $(cat "$T/mkdir.log")" || ok
  [ -s "$C/real-ck/unpushed-commits.line" ] && [ -s "$C/real-ck/unpushed-commits.json" ] && ok || bad "the line and its sidecar did not land in the canonical checks dir"
  [ -z "$(printf '%s\n' "$writes" | grep -F -e "$C/alias-st" -e "$C/alias-ck")" ] && ok || bad "a write went through the spelling that was not judged: $(printf '%s\n' "$writes" | grep -F -e "$C/alias-st" -e "$C/alias-ck" | head -n 3)"
  case "$(cat "$C/real-ck/unpushed-commits.line")" in *"list: ~"*"alias-st/dreamteam/unpushed-commits.list"*|*"list: $C/alias-st"*) ok ;; *) bad "the list path shown to people should keep the original spelling: $(cat "$C/real-ck/unpushed-commits.line")" ;; esac
else echo "  (strace unavailable: the canonical-write test is skipped)"; fi

# xreview round 1 on PR 395: a RELATIVE spelling is walked as given under the physical cwd (nothing normalised), then resolved and walked again.
# `hidden/../checks` collapses to <cwd>/checks under `realpath -m`, whose own components are fine; walking the given spelling meets EACCES at `hidden/..`.
if [ "$(id -u)" != 0 ]; then
  mx_new; mx_layout safe; mkdir "$C/hidden"; CHK="hidden/../checks"; mx_ef age
  snap0=$(mx_snap); chmod 000 "$C/hidden"; ( cd "$C" && mx_run ); rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "relative checks dir through an unsearchable directory (hidden/../checks)" "cannot classify a path component"
  mx_new; mx_layout safe; mkdir "$C/hidden"; ALLOW="hidden/../o/allow.tsv"
  snap0=$(mx_snap); chmod 000 "$C/hidden"; ( cd "$C" && mx_run ); rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "relative allowlist through an unsearchable directory" "cannot classify a path component"
  mx_new; mx_layout safe; mkdir "$C/hidden"; ROOTBASE="$P:hidden/../x"
  snap0=$(mx_snap); chmod 000 "$C/hidden"; ( cd "$C" && mx_run ); rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "relative root through an unsearchable directory" "cannot classify a path component"
  mx_new; mx_layout safe; mkdir "$C/hidden"; XDG="$C/state"; CHK="hidden/../checks"; mx_ef age; ( cd "$C" && mx_run ); rc=$?
  case "$(cat "$C/checks/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*"MIN_AGE is not a number"*) ok ;; *) bad "control: the same relative spelling through a SEARCHABLE directory did not publish (rc $rc): $(cat "$T/mx.err")" ;; esac
fi
mx_new; mx_layout safe; CHK="checks"; ( cd "$C" && mx_run ); rc=$?
case "$(cat "$C/checks/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "a plain relative checks dir (relative to a writable cwd) is no longer supported (rc $rc): $(cat "$T/mx.err")" ;; esac
# xreview round 2 on PR 395: the GIVEN spelling is classified exactly as supplied (every cumulative prefix with `.`, `//`, `..` and a trailing `/` kept, then the whole
# string once), so `hidden/.` (EACCES) and a spelling over PATH_MAX (ENAMETOOLONG) refuse even though `realpath -m` reduces both to a safe path.
if [ "$(id -u)" != 0 ]; then
  mx_new; mx_layout safe; mkdir "$C/hidden"; ALLOW="$C/hidden/."
  snap0=$(mx_snap); chmod 000 "$C/hidden"; mx_run; rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "allowlist spelled hidden/. (hidden mode 000)" "cannot classify a path component"
  mx_new; mx_layout safe; mkdir "$C/hidden"; CHK="$C/hidden/."; mx_ef age
  snap0=$(mx_snap); chmod 000 "$C/hidden"; mx_run; rc=$?; chmod 755 "$C/hidden"; snap1=$(mx_snap)
  mx_expect "checks dir spelled hidden/. (hidden mode 000)" "cannot classify a path component"
  mx_new; mx_layout safe; mkdir "$C/open"; CHK="$C/open/."; mx_ef age; mx_run; rc=$?
  case "$(cat "$C/open/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*"MIN_AGE is not a number"*) ok ;; *) bad "control: open/. (searchable) did not publish (rc $rc): $(cat "$T/mx.err")" ;; esac
  # a REAL overlong spelling of a short, safe dir (4200 bytes of `./`), and the same dir spelled in 3000 bytes
  rep4200=$(printf './%.0s' $(seq 1 2100)); rep3000=$(printf './%.0s' $(seq 1 1500))
  mx_new; mx_layout safe; CHK="$C/${rep4200}checks"; mx_ef age; mx_go
  mx_expect "a checks dir spelled in more than PATH_MAX bytes (./ repeated)" "cannot classify a path component"
  mx_new; mx_layout safe; CHK="$C/${rep3000}checks"; mx_ef age; mx_run; rc=$?
  case "$(cat "$C/checks/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*"MIN_AGE is not a number"*) ok ;; *) bad "control: a 3000-byte spelling of the same dir did not publish (rc $rc): $(cat "$T/mx.err" | cut -c1-200)" ;; esac
fi
# doubled and trailing slashes of a good dir still publish; a `.`-only checks dir is the cwd; an EMPTY value is the default (unchanged)
mx_new; mx_layout safe; CHK="$C//checks//"; ALLOW="$C//o//allow.tsv"; cp "$T/allow.golden" "$C/o/allow.tsv"; mx_run; rc=$?
case "$(cat "$C/checks/unpushed-commits.line" 2>/dev/null)" in *"1 local-only by decision"*) ok ;; *) bad "a//b and trailing-slash spellings of good paths no longer publish/read (rc $rc): $(cat "$T/mx.err")" ;; esac
mx_new; mx_layout safe; CHK="."; ALLOW="$T/cfg/none.tsv"; mx_ef age; ( cd "$C" && mx_run ); rc=$?
case "$(cat "$C/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*) ok ;; *) bad "a dot-only checks dir (= the cwd) did not publish there (rc $rc): $(cat "$T/mx.err")" ;; esac
mx_new; mx_layout safe; CHK=""; mx_ef age; mx_run; rc=$?
case "$(cat "$T/.local/state/checks/unpushed-commits.line" 2>/dev/null)" in "CHECK unpushed-commits fail"*) ok ;; *) bad "an empty checks dir value is no longer the default under HOME (rc $rc): $(cat "$T/mx.err")" ;; esac
# --- issue 377
# F10: the counts are lowered only after the excused rows have left the list. If that filtering fails, nothing is reported (a fail
# line) and nobody is mailed about a finding that is excused.
REALAWK=$(command -v awk); REALMV=$(command -v mv); mkdir -p "$T/awkbin" "$T/mvbin"
printf '%s\n' '#!/bin/sh' 'case "$*" in *"drop["*) exit 1 ;; esac' "exec \"$REALAWK\" \"\$@\"" > "$T/awkbin/awk"; chmod +x "$T/awkbin/awk"
git init -q -b main "$P/lo377"; commit "$P/lo377" only 30
printf '%s\tby decision\t2026-12-10\tjp\n' "$(realpath "$P/lo377")" > "$LO"; m0=$(grep -c lo377 "$T/mail.log")
PATH="$T/awkbin:$PATH" run; rc=$?
case "$(line)" in "CHECK unpushed-commits fail"*"allowlist could not be applied"*) ok ;; *) bad "F10: a failed filter still published counts that do not match the list (rc $rc): $(line)" ;; esac
[ "$(grep -c lo377 "$T/mail.log")" = "$m0" ] && ok || bad "F10: an excused finding was mailed after the filter failed: $(grep lo377 "$T/mail.log")"
run; case "$(line)" in *"fail"*) bad "F10 control: with a working awk the run still fails: $(line)" ;; *) ok ;; esac
has no-remote "$P/lo377" && bad "F10 control: the excused finding is in the list" || ok
# F10: a filter that exits 0 yet leaves the excused rows in the list: the list no longer matches its counts, so the line fails
printf '%s\n' '#!/bin/sh' 'case "$*" in *"drop["*) for a; do :; done; cat "$a"; exit 0 ;; esac' "exec \"$REALAWK\" \"\$@\"" > "$T/awkbin/awk"; chmod +x "$T/awkbin/awk"
m0=$(grep -c lo377 "$T/mail.log"); PATH="$T/awkbin:$PATH" run; rc=$?
case "$(line)" in "CHECK unpushed-commits fail"*"do not match their own counts"*) ok ;; *) bad "F10: a filter that left the excused rows still published lowered counts (rc $rc): $(line)" ;; esac
[ "$(grep -c lo377 "$T/mail.log")" = "$m0" ] && ok || bad "F10: an excused finding was mailed when the list did not match its counts"
# (b): the list's temp file is removed when its rename fails (it is in the EXIT trap): a fail line, no temp left
printf '%s\n' '#!/bin/sh' 'for a; do last=$a; done' 'case "$last" in */unpushed-commits.list) exit 1 ;; esac' "exec \"$REALMV\" \"\$@\"" > "$T/mvbin/mv"; chmod +x "$T/mvbin/mv"
PATH="$T/mvbin:$PATH" run; rc=$?
case "$(line)" in "CHECK unpushed-commits fail"*"could not write the list"*) ok ;; *) bad "(b): a failed rename of the list did not fail the line (rc $rc): $(line)" ;; esac
[ -z "$(find "$T/state/dreamteam" -maxdepth 1 -name '.unpushed-commits.*')" ] && ok || bad "(b): temp files left after a failed rename: $(ls -A "$T/state/dreamteam")"
rm -f "${LO:?}"
echo "unpushed-commits: $pass passed, $fail failed"
[ "$fail" = 0 ]
