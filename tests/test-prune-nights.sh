#!/usr/bin/env bash
# scripts/lib/prune_nights.py (dreamteam #250/#255) on REAL git repositories: MOVE-THEN-DELETE, RENAME ONLY. A selected
# clone is moved by one rename to the quarantine dir on ITS OWN filesystem and deleted from there by age; a clone
# whose filesystem has no quarantine dir is not moved. Nothing is ever copied. The forge is a stub `gh` that answers
# `repos/<o>/<n>` and `repos/<o>/<n>/compare/<sha>...<branch>` from real bare repositories under $T/forge, so
# "is this commit on the remote now" is decided by real ancestry, not by a canned string.
# Every refusal the two reviews asked for has a case here.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PN="${PRUNE_NIGHTS:-$ROOT/scripts/lib/prune_nights.py}"
T=$(mktemp -d "${TMPDIR:-/tmp}/prune-nights.XXXXXX") || { echo "no temp dir"; exit 1; }
BG=()
trap 'for p in "${BG[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done; chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
       GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# every case runs with ample room whatever the host's disk (issue 590: on a host under the 10% floor, statvfs made
# unrelated cases refuse); the floor cases set their own value per command, and SEQ is read before this one
export DREAMTEAM_PRUNE_FREE_PCT=50
REALGIT=$(command -v git)
TONIGHT=2026-11-20
B="$T/wt"; Q="$T/q"; mkdir -p "$B" "$T/forge/t" "$T/out" "$T/ghbin" "$T/gitbin"
# ── the forge stub ──────────────────────────────────────────────────────────────────────────────────────────────
cat > "$T/ghbin/gh" <<EOS
#!/usr/bin/env bash
printf '%s | cwd=%s\n' "\$*" "\$PWD" >> "$T/gh.calls"
[ -e "$T/gh.down" ] && { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
case "\$2" in */compare/*) [ -e "$T/gh.cmpdown" ] && { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; } ;; esac
[ "\$1" = api ] || exit 2
url="\$2"; g="$REALGIT"
nf() { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
[ "\$2" = --paginate ] && url="\$3"
case "\$url" in
  repos/*/*/compare/*)
    rest="\${url#repos/}"; repo="\${rest%%/compare/*}"; cmp="\${rest#*/compare/}"
    sha="\${cmp%%...*}"; br="\${cmp#*...}"; br="\${br//%2F//}"
    bare="$T/forge/\$repo.git"; [ -d "\$bare" ] || nf
    tip=\$("\$g" --git-dir="\$bare" rev-parse -q --verify "refs/heads/\$br^{commit}" 2>/dev/null) || nf
    "\$g" --git-dir="\$bare" cat-file -e "\$sha^{commit}" 2>/dev/null || nf
    if [ "\$tip" = "\$sha" ]; then echo identical
    elif "\$g" --git-dir="\$bare" merge-base --is-ancestor "\$sha" "\$tip"; then echo ahead
    elif "\$g" --git-dir="\$bare" merge-base --is-ancestor "\$tip" "\$sha"; then echo behind
    else echo diverged; fi ;;
  repos/*/*/git/matching-refs/tags/)
    rest="\${url#repos/}"; repo="\${rest%%/git/*}"; bare="$T/forge/\$repo.git"; [ -d "\$bare" ] || nf
    [ -e "$T/gh.tagsdown" ] && { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
    "\$g" --git-dir="\$bare" for-each-ref --format='%(refname) %(objectname)' refs/tags ;;
  repos/*/*) [ -d "$T/forge/\${url#repos/}.git" ] || nf; echo main ;;
  *) exit 2 ;;
esac
EOS
chmod +x "$T/ghbin/gh"; : > "$T/gh.calls"
n_remote=0
mkclone() { # night name → a clean clone of a fresh forge repo with one commit on main; its URL is a github one
  n_remote=$((n_remote+1)); local r="$T/forge/t/r$n_remote.git" seed="$T/seed$n_remote"
  git init -q --bare -b main "$r"; git init -q -b main "$seed"
  echo one > "$seed/f.txt"; git -C "$seed" add f.txt; git -C "$seed" commit -q -m one
  git -C "$seed" push -q "$r" main; rm -rf "$seed"
  mkdir -p "$B/$1"; git clone -q "$r" "$B/$1/$2"
  git -C "$B/$1/$2" config remote.origin.url "https://github.com/t/r$n_remote.git"
  LAST_FORGE="$r"
}
topush() { git -C "$1" push -q "$LAST_FORGE" "${2:-main}"; git -C "$1" update-ref "refs/remotes/origin/${2:-main}" "$(git -C "$1" rev-parse "${2:-main}")"; }
prune() { PATH="${EXTRA_PATH:+$EXTRA_PATH:}$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS="${QUIET_H:-0}" python3 -I "$PN" "$@" --quarantine "$Q" "$B" "$TONIGHT" > "$T/out/res.json" 2> "$T/out/err"; }
pruned() { jq -e --arg c "$1" '.moved | index($c)' "$T/out/res.json" >/dev/null 2>&1; }
inq() { local n="${1%%/*}" c="${1#*/}"; c="${c#.pruning-}"; ls "$Q" 2>/dev/null | grep -qE "^${n}__${c}__q20261120(-[0-9]+)?\$"; }   # is it in the quarantine?
why() { jq -r --arg c "$1" '[.kept[] | select(.clone == $c) | .why] | first // ""' "$T/out/res.json"; }
kept_as() { # clone, text the reason must contain; the clone must still be on disk
  case "$(why "$1")" in *"$2"*) [ -e "$B/$1" ] && ok || bad "$1 is listed as kept but is gone" ;; *) bad "$1: expected kept for '$2', got why='$(why "$1")' pruned=$(pruned "$1" && echo yes || echo no)" ;; esac
}
goes() { pruned "$1" && [ ! -e "$B/$1" ] && inq "$1" && ok || bad "$1 should have been moved to the quarantine: why='$(why "$1")' in-quarantine=$(inq "$1" && echo yes || echo no)"; }

# ── which nights ────────────────────────────────────────────────────────────────────────────────────────────────
mkclone 2026-11-15 clean; mkclone 2026-11-16 clean2
mkclone 2026-11-19 prev; mkclone "$TONIGHT" now; mkclone 2026-11-25 future; mkclone 2026-00-99 baddate; mkclone notes misc
mkdir "$T/elsewhere"; mkclone 2026-11-02 viaLink; mv "$B/2026-11-02" "$T/elsewhere/2026-11-02"; ln -s "$T/elsewhere/2026-11-02" "$B/2026-11-02"
echo x > "$B/2026-11-03"                                   # a FILE named like a night
prune; rc=$?
[ "$rc" = 0 ] && jq -e . "$T/out/res.json" >/dev/null 2>&1 && ok || bad "rc $rc or no JSON: $(cat "$T/out/err")"
goes 2026-11-15/clean; [ ! -e "$B/2026-11-15" ] && ok || bad "an emptied night stayed"
qc=$(ls -d "$Q"/2026-11-15__clean__q20261120); [ "$(cat "$qc/f.txt")" = one ] && git -C "$qc" rev-parse -q --verify HEAD >/dev/null && ok || bad "the quarantined clone is not whole"
[ "$(jq -c '.quarantine[0] | [.dir, .refused, .keep_days, .min_free_pct]' "$T/out/res.json")" = "[\"$Q\",false,14,10]" ] && ok || bad "quarantine block: $(jq -c .quarantine "$T/out/res.json")"
goes 2026-11-16/clean2
[ -d "$B/2026-11-19/prev/.git" ] && ok || bad "the previous night was touched"
[ -d "$B/$TONIGHT/now/.git" ] && ok || bad "tonight was touched"
[ -d "$B/2026-11-25/future/.git" ] && ok || bad "a future-dated night was touched"
[ -d "$B/2026-00-99/baddate/.git" ] && ok || bad "an impossible date was treated as a night"
[ -d "$B/notes/misc/.git" ] && ok || bad "a directory that is not a date was touched"
[ -L "$B/2026-11-02" ] && [ -d "$T/elsewhere/2026-11-02/viaLink/.git" ] && ok || bad "a symlinked night was followed or removed"
[ -f "$B/2026-11-03" ] && ok || bad "a file named like a night was removed"
[ "$(jq -c '.protected' "$T/out/res.json")" = '["2026-11-20","2026-11-19"]' ] && ok || bad "protected: $(jq -c .protected "$T/out/res.json")"
for n in 2026-11-25 2026-00-99 notes 2026-11-02 2026-11-03; do jq -e --arg n "$n" '.ignored | index($n)' "$T/out/res.json" >/dev/null || bad "$n not listed as ignored"; done; ok
grep -v ' | cwd=/$' "$T/gh.calls" | grep -q . && bad "the forge was asked from inside a directory other than /: $(grep -v ' | cwd=/$' "$T/gh.calls" | sed -n 1p)" || ok
# the previous night is the newest EARLIER night that exists, even after a gap
mkclone 2026-11-14 old; mkclone 2026-11-17 gapprev; mv "$B/2026-11-19" "$T/aside-19"
prune; [ -d "$B/2026-11-17/gapprev/.git" ] && pruned 2026-11-14/old && ok || bad "with a gap, the newest earlier night was not the protected one"
mv "$T/aside-19" "$B/2026-11-19"

# ── which clones: every one of these stays, with its reason ─────────────────────────────────────────────────────
N=2026-11-10
c() { echo "$B/$N/$1"; }
mkclone $N dirty;      echo two >> "$(c dirty)/f.txt"
mkclone $N untracked;  echo new > "$(c untracked)/new.txt"; git -C "$(c untracked)" config status.showUntrackedFiles no   # also an untrusted key
mkclone $N untracked2; echo new > "$(c untracked2)/new.txt"
mkclone $N assume;     git -C "$(c assume)" update-index --assume-unchanged f.txt; echo hidden >> "$(c assume)/f.txt"
mkclone $N skipwt;     git -C "$(c skipwt)" update-index --skip-worktree f.txt; echo hidden >> "$(c skipwt)/f.txt"
mkclone $N detached;   git -C "$(c detached)" checkout -q --detach; git -C "$(c detached)" commit -q --allow-empty -m lost
mkclone $N detclean;   git -C "$(c detclean)" checkout -q --detach
mkclone $N ahead;      git -C "$(c ahead)" commit -q --allow-empty -m local
mkclone $N sidebranch; git -C "$(c sidebranch)" checkout -q -b side; git -C "$(c sidebranch)" commit -q --allow-empty -m s; git -C "$(c sidebranch)" checkout -q main
mkclone $N tagonly;    git -C "$(c tagonly)" commit -q --allow-empty -m tagged; git -C "$(c tagonly)" tag keep; git -C "$(c tagonly)" reset -q --hard origin/main
                       git -C "$(c tagonly)" reflog expire --expire=now --all
mkclone $N reflogonly; git -C "$(c reflogonly)" commit -q --allow-empty -m amended-away; git -C "$(c reflogonly)" reset -q --hard origin/main
mkclone $N stale;      git -C "$(c stale)" checkout -q -b fix; git -C "$(c stale)" commit -q --allow-empty -m fix; topush "$(c stale)" fix
                       git -C "$LAST_FORGE" update-ref -d refs/heads/fix; git -C "$(c stale)" checkout -q main      # merged and deleted on the remote
mkclone $N forged;     git -C "$(c forged)" commit -q --allow-empty -m never-pushed; git -C "$(c forged)" update-ref refs/remotes/origin/main HEAD
mkclone $N rewritten;  git -C "$(c rewritten)" commit -q --allow-empty -m pushed; topush "$(c rewritten)" main
                       git -C "$LAST_FORGE" update-ref refs/heads/main "$(git -C "$(c rewritten)" rev-parse HEAD~1)"  # force-pushed away on the remote
mkclone $N stash;      echo s >> "$(c stash)/f.txt"; git -C "$(c stash)" stash -q
mkclone $N noremote;   git -C "$(c noremote)" remote remove origin
mkclone $N localurl;   git -C "$(c localurl)" config remote.origin.url "$LAST_FORGE"
mkclone $N credurl;    git -C "$(c credurl)" config remote.origin.url "https://user:pw@github.com/t/r1.git"
mkclone $N refspec;    git -C "$(c refspec)" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
mkclone $N sshcmd;     git -C "$(c sshcmd)" config core.sshCommand "touch $T/ran-from-config"
mkclone $N filter;     git -C "$(c filter)" config filter.x.clean "touch $T/ran-from-config"
mkclone $N include;    git -C "$(c include)" config include.path "$T/other.config"
mkclone $N remote2;    git -C "$(c remote2)" remote add other "$LAST_FORGE"
mkclone $N promisor;   git -C "$(c promisor)" config remote.origin.promisor true
mkclone $N alternates; echo "$T/forge/t/r1.git/objects" > "$(c alternates)/.git/objects/info/alternates"
mkclone $N objlink;    mv "$(c objlink)/.git/objects" "$T/objects-moved"; ln -s "$T/objects-moved" "$(c objlink)/.git/objects"
mkclone $N gitfile;    mv "$(c gitfile)/.git" "$T/gitfile.git"; echo "gitdir: $T/gitfile.git" > "$(c gitfile)/.git"
mkdir -p "$(c plain)"; echo data > "$(c plain)/notes.txt"
mkdir -p "$(c broken)/.git"; echo data > "$(c broken)/keep.txt"
mkdir "$T/target"; echo precious > "$T/target/p.txt"; ln -s "$T/target" "$(c link)"
echo f > "$(c afile)"
# a `.pruning-…` NAME earns nothing: a dirty one stays, a clean pushed one is judged like any clone
mkclone $N tmpd; echo unsaved > "$(c tmpd)/work.txt"; mv "$(c tmpd)" "$B/$N/.pruning-dirty-abc123"
mkclone $N tmpc; mv "$(c tmpc)" "$B/$N/.pruning-clean-abc123"
# round 3 of the review: history must be read as it is, and the object store is looked at, not only the refs
mkclone $N graft;      git -C "$(c graft)" commit -q --allow-empty -m hidden; h=$(git -C "$(c graft)" rev-parse HEAD); git -C "$(c graft)" reset -q --hard origin/main
                       git -C "$(c graft)" reflog expire --expire=now --all; mkdir -p "$(c graft)/.git/info"; echo "$(git -C "$(c graft)" rev-parse origin/main) $h" > "$(c graft)/.git/info/grafts"
mkclone $N replace;    git -C "$(c replace)" commit -q --allow-empty -m r; git -C "$(c replace)" replace origin/main HEAD 2>/dev/null; git -C "$(c replace)" reset -q --hard origin/main
mkclone $N dangling;   git -C "$(c dangling)" commit -q --allow-empty -m dropped; git -C "$(c dangling)" reset -q --hard origin/main; git -C "$(c dangling)" reflog expire --expire=now --all
mkclone $N localtag;   git -C "$(c localtag)" tag only-here
mkclone $N anntag;     git -C "$(c anntag)" tag -a -m note ann-here
mkclone $N tagok;      git -C "$(c tagok)" tag v1; git -C "$(c tagok)" tag -a -m rel v2; git -C "$(c tagok)" push -q "$LAST_FORGE" v1 v2
mkclone $N mapped;     python3 -I -c 'import mmap,os,sys,time; f=open(sys.argv[1],"rb"); m=mmap.mmap(f.fileno(),0,prot=mmap.PROT_READ); os.closerange(3,4096); open(sys.argv[2],"w").write("up"); time.sleep(120)' "$(c mapped)/f.txt" "$T/mapped.up" & BG+=("$!"); map_pid=$!
for _ in $(seq 1 50); do [ -s "$T/mapped.up" ] && break; sleep 0.1; done
# a filter defined in the RUNNER's own git config, switched on by a clone's committed .gitattributes: never run
mkclone $N inherit;    echo '* filter=evil' > "$(c inherit)/.gitattributes"; git -C "$(c inherit)" add .gitattributes; git -C "$(c inherit)" commit -q -m attrs
                       topush "$(c inherit)" main; touch -d '3 days ago' "$(c inherit)/f.txt"       # stat differs: git must re-read the file
printf '#!/bin/sh\ntouch "%s/ran-inherited-filter"\nexec cat\n' "$T" > "$T/evilfilter.sh"; chmod +x "$T/evilfilter.sh"   # a script: no quoting to lose
printf '[filter "evil"]\n\tclean = %s/evilfilter.sh\n\tsmudge = cat\n' "$T" > "$T/evil.gitconfig"
# the fixture must FIRE with a plain git, or the check after the prune proves nothing (it once did not: quotes lost)
( cd "$(c inherit)" && GIT_CONFIG_GLOBAL="$T/evil.gitconfig" git status --porcelain >/dev/null 2>&1 ); [ -e "$T/ran-inherited-filter" ] && ok || bad "fixture: the inherited filter does not fire with a plain git"
rm -f "$T/ran-inherited-filter"; touch -d '5 days ago' "$(c inherit)/f.txt"                      # stat differs again: git must re-read it
# round 7: a populated submodule with its OWN .git and a filter in ITS config. Parent clean and pushed; the child's
# config is something the selector never reads, so a clone with any gitlink is refused BEFORE status runs.
mkclone $N submod;     git init -q -b main "$(c submod)/child"; echo c > "$(c submod)/child/cf.txt"
                       printf '* filter=sub\n' > "$(c submod)/child/.gitattributes"; git -C "$(c submod)/child" add -A; git -C "$(c submod)/child" commit -q -m child
                       printf '#!/bin/sh\ntouch "%s/ran-submodule-filter"\nexec cat\n' "$T" > "$T/subfilter.sh"; chmod +x "$T/subfilter.sh"
                       git -C "$(c submod)/child" config filter.sub.clean "$T/subfilter.sh"
                       git -C "$(c submod)" add child 2>/dev/null; git -C "$(c submod)" commit -q -m "gitlink"; topush "$(c submod)" main
                       touch -d '6 days ago' "$(c submod)/child/cf.txt"
[ "$(git -C "$(c submod)" ls-files -s child | cut -c1-6)" = 160000 ] && [ -z "$(git -C "$(c submod)" status --porcelain 2>/dev/null)" ] && [ -e "$T/ran-submodule-filter" ] && ok || bad "fixture: the parent is not a clean clone with a gitlink, or a plain recursive status does not fire the child's filter"
rm -f "$T/ran-submodule-filter"; touch -d '7 days ago' "$(c submod)/child/cf.txt"
# positive controls: a clean clone, and one whose remote main has simply moved on since the night
mkclone $N good
mkclone $N behind; git clone -q "$LAST_FORGE" "$T/adv"; git -C "$T/adv" commit -q --allow-empty -m later; git -C "$T/adv" push -q origin main
snap_ahead=$(cd "$(c ahead)" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)
GIT_CONFIG_GLOBAL="$T/evil.gitconfig" prune
[ ! -e "$T/ran-inherited-filter" ] && ok || bad "a filter from the runner's global git config was run on a clone"
goes $N/inherit
kept_as $N/dirty "uncommitted or untracked"
kept_as $N/untracked "a config key this tool does not trust (status.showuntrackedfiles)"
kept_as $N/untracked2 "uncommitted or untracked"
kept_as $N/assume "hidden from status"
kept_as $N/skipwt "hidden from status"
kept_as $N/detached "detached HEAD"
kept_as $N/detclean "detached HEAD"
kept_as $N/ahead "1 commit(s) its remote-tracking branches do not hold"
kept_as $N/sidebranch "1 commit(s) its remote-tracking branches do not hold"
kept_as $N/tagonly "1 commit(s) its remote-tracking branches do not hold"
kept_as $N/reflogonly "1 commit(s) its remote-tracking branches do not hold"
kept_as $N/stale "origin/fix is not on the remote any more"
kept_as $N/forged "origin/main is not on the remote any more"
kept_as $N/rewritten "origin/main is not on the remote any more"
kept_as $N/stash "a stash"
kept_as $N/submod "a submodule (gitlink) in its index"
[ ! -e "$T/ran-submodule-filter" ] && ok || bad "a filter from a submodule's own config was run"
kept_as $N/graft "history is not read as it is (.git/info/grafts exists)"
kept_as $N/replace "history is not read as it is (.git/refs/replace exists)"
kept_as $N/dangling "1 commit or tag object(s) in its store that the remote does not hold"
kept_as $N/localtag "a tag the remote does not have"
kept_as $N/anntag "a tag the remote does not have"
goes $N/tagok
kept_as $N/mapped "a process has a file of it mapped (pid $map_pid)"
[ -z "$(ls -l /proc/$map_pid/fd 2>/dev/null | grep -F "$(c mapped)")" ] && grep -qF "$(c mapped)/f.txt" "/proc/$map_pid/maps" && ok || bad "fixture: the mapping process still has a descriptor open, or no mapping"
kept_as $N/noremote "no remote"
kept_as $N/localurl "not one plain https://github.com"
kept_as $N/credurl "not one plain https://github.com"
kept_as $N/refspec "fetch refspec is not the default"
kept_as $N/sshcmd "a config key this tool does not trust (core.sshcommand)"
kept_as $N/filter "a config key this tool does not trust (filter.x.clean)"
kept_as $N/include "a config key this tool does not trust (include.path)"
kept_as $N/remote2 "a config key this tool does not trust (remote.other.url)"
kept_as $N/promisor "a config key this tool does not trust (remote.origin.promisor)"
kept_as $N/alternates "storage is not its own"
kept_as $N/objlink "not a plain directory"
kept_as $N/gitfile "not a directory"
kept_as $N/plain "not a git clone"
kept_as $N/broken "not a plain directory"
kept_as $N/link "a symlink"
[ -L "$(c link)" ] && [ "$(cat "$T/target/p.txt")" = precious ] && ok || bad "a symlinked clone entry was followed or removed"
kept_as $N/afile "not a directory"
kept_as "$N/.pruning-dirty-abc123" "uncommitted or untracked"
[ "$(cat "$B/$N/.pruning-dirty-abc123/work.txt" 2>/dev/null)" = unsaved ] && ok || bad "a directory was deleted because of its .pruning- name"
goes "$N/.pruning-clean-abc123"
goes $N/good
goes $N/behind
[ -d "$B/$N" ] && ok || bad "a night that still holds kept clones was removed"
[ ! -e "$T/ran-from-config" ] && ok || bad "something from a clone's config was executed"
[ "$(cd "$(c ahead)" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)" = "$snap_ahead" ] && ok || bad "judging a kept clone changed a file in it"
[ "$(git -C "$(c forged)" rev-parse refs/remotes/origin/main)" = "$(git -C "$(c forged)" rev-parse HEAD)" ] && ok || bad "a local ref was moved by the judgment"
[ "$(ls -a "$B/$N" | grep -c '^\.pruning-')" = 1 ] && ok || bad "unexpected .pruning- entries: $(ls -a "$B/$N" | grep '^\.pruning-' | tr '\n' ' ')"
# a second run over the same refusals deletes none of them (the first review's "next run deletes what this one kept")
prune; [ -d "$B/$N/.pruning-dirty-abc123" ] && [ -d "$(c dirty)/.git" ] && [ -d "$(c forged)/.git" ] && [ "$(jq '.moved | length' "$T/out/res.json")" = 0 ] && ok || bad "a second run moved something the first kept: $(jq -c .moved "$T/out/res.json")"
kill "$map_pid" 2>/dev/null; wait "$map_pid" 2>/dev/null

# every git call forbids transports and lazy fetching, and none of them is a command that fetches or writes refs
printf '#!/bin/sh\nprintf "%%s | lazy=%%s\\n" "$*" "${GIT_NO_LAZY_FETCH:-unset}" >> "%s/git.calls"\nexec %s "$@"\n' "$T" "$REALGIT" > "$T/gitbin/git"; chmod +x "$T/gitbin/git"
mkclone 2026-11-12 logged; : > "$T/git.calls"; EXTRA_PATH="$T/gitbin" prune; goes 2026-11-12/logged
n=$(wc -l < "$T/git.calls"); g=$(grep -c -- '-c protocol.allow=never .* | lazy=1$' "$T/git.calls" || true)
[ "$n" -ge 8 ] && [ "$n" = "$g" ] && ok || bad "git calls without the transport guard: $g of $n"
subs=$(sed -E 's/.* -C [^ ]+ ([a-z-]+).*/\1/' "$T/git.calls" | sort -u | tr '\n' ' ')
[ "$subs" = "cat-file config for-each-ref ls-files rev-list rev-parse status symbolic-ref " ] && ok || bad "git subcommands used: $subs"

# a broken clone INSIDE an enclosing repository must not be judged as that repository. The enclosing one is made to
# look prunable (clean, pushed, a github URL), so being judged as it would mean deletion. Two safeguards each prevent
# that (git's discovery ceiling; comparing git's toplevel with the directory): the mutant removes both.
mkclone encnight enc; E="$T/enc"; mv "$B/encnight/enc" "$E"; rmdir "$B/encnight"
mkdir -p "$E/wt/2026-11-01/kid/.git/objects" "$E/wt/2026-11-01/kid/.git/refs" "$E/wt/2026-11-18"; : > "$E/wt/2026-11-01/kid/.git/HEAD"; : > "$E/wt/2026-11-01/kid/.git/config"
echo keep > "$E/wt/2026-11-01/kid/only-here.txt"; echo "wt/" > "$E/.git/info/exclude"
[ -z "$(git -C "$E" status --porcelain)" ] && ok || bad "fixture: the enclosing repo is not clean"
PATH="$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$PN" --quarantine "$T/qenc" "$E/wt" "$TONIGHT" > "$T/out/enc.json" 2>/dev/null
[ "$(cat "$E/wt/2026-11-01/kid/only-here.txt" 2>/dev/null)" = keep ] && jq -e '.moved == [] and (.kept | length) == 1' "$T/out/enc.json" >/dev/null && ok || bad "a broken clone inside an enclosing repo was judged as it: $(cat "$T/out/enc.json")"

# ── the forge cannot be asked: keep ─────────────────────────────────────────────────────────────────────────────
N5=2026-11-11; mkclone $N5 f1
touch "$T/gh.down"; prune; rm -f "$T/gh.down"; kept_as $N5/f1 "the forge could not be asked"
# ...also when it names the default branch and then fails on the comparison itself (an unanswered question is not a yes)
touch "$T/gh.cmpdown"; prune; rm -f "$T/gh.cmpdown"; kept_as $N5/f1 "the forge could not be asked"
mkdir "$T/nogh"; for b in python3 git env sh bash; do ln -s "$(command -v $b)" "$T/nogh/$b"; done
PATH="$T/nogh" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$PN" --quarantine "$Q" "$B" "$TONIGHT" > "$T/out/res.json" 2>/dev/null; kept_as $N5/f1 "the forge could not be asked"
prune; goes $N5/f1                                           # control: the same clone goes once the forge answers

# ── someone is using it ─────────────────────────────────────────────────────────────────────────────────────────
N2=2026-11-09
mkclone $N2 busy; ( cd "$B/$N2/busy" && exec sleep 60 ) & BG+=("$!"); busy_pid=$!
mkclone $N2 openfd; ( exec 7< "$B/$N2/openfd/f.txt"; exec sleep 60 ) & BG+=("$!"); fd_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [ "$(readlink "/proc/$busy_pid/cwd" 2>/dev/null)" = "$B/$N2/busy" ] && [ "$(readlink "/proc/$fd_pid/fd/7" 2>/dev/null)" = "$B/$N2/openfd/f.txt" ] && break; sleep 0.1
done
mkclone $N2 fresh; mkclone $N2 quietold
for d in quietold busy openfd; do touch -d '2 days ago' "$B/$N2/$d" "$B/$N2/$d/.git" "$B/$N2/$d/.git/HEAD" "$B/$N2/$d/.git/index" "$B/$N2/$d/.git/logs/HEAD" "$B/$N2/$d/.git/config" "$B/$N2/$d/.git/refs" "$B/$N2/$d/.git/refs/heads"; done
QUIET_H=6 prune
kept_as $N2/busy "a process is working in it (pid $busy_pid)"
kept_as $N2/openfd "a process has a file open in it (pid $fd_pid)"
kept_as $N2/fresh "quiet period 6 h"
goes $N2/quietold
kill "$busy_pid" "$fd_pid" 2>/dev/null; wait "$busy_pid" "$fd_pid" 2>/dev/null

# ── judgment failures: a git that fails or stalls on ONE call means keep ────────────────────────────────────────
stubgit() { printf '#!/bin/sh\ncase " $* " in *" %s "*) %s ;; esac\nexec %s "$@"\n' "$1" "$2" "$REALGIT" > "$T/gitbin/git"; chmod +x "$T/gitbin/git"; }
N3=2026-11-08
for sub in config status ls-files rev-list symbolic-ref for-each-ref; do
  mkclone $N3 "f-$sub"; stubgit "$sub" "exit 3"
  EXTRA_PATH="$T/gitbin" prune
  [ -d "$B/$N3/f-$sub/.git" ] && [ -n "$(why "$N3/f-$sub")" ] && ok || bad "git $sub failing did not keep the clone"
done
mkclone $N3 stall; stubgit status "exec sleep 30"
s0=$(date +%s); DREAMTEAM_PRUNE_GIT_TIMEOUT=1 EXTRA_PATH="$T/gitbin" prune; s1=$(date +%s)
kept_as $N3/stall "git status did not finish"; [ $((s1-s0)) -lt 40 ] && ok || bad "a stalled git took $((s1-s0)) s"
prune; pruned $N3/stall && pruned $N3/f-status && pruned $N3/f-config && ok || bad "control: the same clones were not removed with a working git"

# ── --dry-run changes nothing ───────────────────────────────────────────────────────────────────────────────────
N4=2026-11-07; mkclone $N4 dry
before=$(find "$B/$N4" "$Q" | sort | sha256sum)
prune --dry-run
[ "$(jq -r .dry_run "$T/out/res.json")" = true ] && pruned $N4/dry && [ "$(find "$B/$N4" "$Q" | sort | sha256sum)" = "$before" ] && ok || bad "--dry-run changed something or did not list the clone"

# ── between judgment and the move (a driver wraps the tool's own functions to act at the exact moment) ──────────
cat > "$T/drv.py" <<'EOP'
import errno, importlib.util, os, shutil, sys
import sys as _nobc; _nobc.dont_write_bytecode = True; spec = importlib.util.spec_from_file_location("pn", sys.argv[1]); pn = importlib.util.module_from_spec(spec); spec.loader.exec_module(pn)
mode, extra, qdir = sys.argv[4], sys.argv[5], sys.argv[6]
real_judge, real_users, real_new, real_expire, real_listdir, seen = pn.judge, pn.users_of, pn.rename_new, pn.expire, os.listdir, {"n": 0, "c": 0, "j": 0, "l": 0}
def judge(path, fd, now, dry, home=None):
    why = real_judge(path, fd, now, dry, home)
    if why is None and mode == "swap" and path.endswith("/swap"):
        os.rename(path, path + ".judged")              # the judged clone is moved away...
        os.mkdir(path); shutil.copy(extra, path + "/newcomer.txt")     # ...and something else takes its name
    if why is None and mode in ("latewrite", "backcollide") and path.endswith("/" + mode):
        shutil.copy(extra, path + "/arrived.txt")      # a write that lands after the first judgment
    if why is None and mode == "nightmoved" and path.endswith("/nightmoved"):
        night = os.path.dirname(path); os.rename(night, extra + ".night-away"); os.mkdir(night)   # the whole night leaves the base
    if mode == "nightmoved2" and "/.pruning-nightmoved2-" in path and not seen["j"]:
        seen["j"] = 1
        shutil.copy(extra, path + "/arrived.txt")      # the second judgment will refuse...
        night = os.path.dirname(path); os.rename(night, extra + ".night-away"); os.mkdir(night)   # ...and the night leaves before the put-back
        return real_judge(extra + ".night-away/" + os.path.basename(path), fd, now, dry, home)
    if why is None and mode == "qmoved" and path.endswith("/qmoved"):
        os.rename(qdir, qdir + ".away"); os.mkdir(qdir)                # the quarantine is moved away, a decoy takes its place
    return why
def users_of(real, skip):
    if mode == "outside" and "/.pruning-" in real and not seen["n"]:
        seen["n"] = 1
        os.rename(real, extra + ".moved-outside")      # after it was set aside and opened: moved out of the night...
        os.symlink(extra + ".moved-outside", real)     # ...with a symlink left at its name
    return real_users(real, skip)
def rename_new(src_fd, src, dst_fd, dst):
    cross = src_fd != dst_fd
    if mode == "xdev" and cross:
        raise OSError(errno.EXDEV, "cross-device (injected)")          # the kernel says: not one filesystem after all
    if mode == "qcollide" and cross and not seen["c"]:
        seen["c"] = 1
        os.mkdir(dst, dir_fd=dst_fd)                   # an EMPTY directory appears at the destination just before the move
        open(extra + ".ino", "w").write(str(os.stat(dst, dir_fd=dst_fd).st_ino))
    if mode == "backcollide" and not cross and src.startswith(".pruning-") and not seen["c"]:
        seen["c"] = 1
        os.mkdir(dst, dir_fd=dst_fd)                   # an EMPTY directory takes the clone's old name before the put-back
        open(extra + ".ino", "w").write(str(os.stat(dst, dir_fd=dst_fd).st_ino))
    if mode == "retryq" and cross and not seen["c"]:
        seen["c"] = 1
        os.mkdir(dst, dir_fd=dst_fd)                   # the first destination name is TAKEN (EEXIST on this attempt)...
        os.rename(qdir, qdir + ".away"); os.mkdir(qdir)   # ...and the quarantine is moved away before the numbered retry (#275)
    if mode == "retrynight" and cross and not seen["c"]:
        seen["c"] = 1
        os.mkdir(dst, dir_fd=dst_fd)                   # the first destination name is TAKEN...
        night = os.readlink(f"/proc/self/fd/{src_fd}"); os.rename(night, extra + ".night-away"); os.mkdir(night)   # ...and the night leaves the base before the retry (#275)
    return real_new(src_fd, src, dst_fd, dst)
def expire(q, tonight, keep_days, dry):
    if mode == "basemoved":
        b = sys.argv[2]; os.rename(b, extra + ".base-away"); os.mkdir(b)   # the whole base leaves during expiry
    if mode == "qexpire":
        os.rename(qdir, qdir + ".away"); os.mkdir(qdir)                # moved away before the first removal
    return real_expire(q, tonight, keep_days, dry)
def listdir(arg="."):
    if mode == "expmoved" and isinstance(arg, int) and not seen["l"]:
        p = os.readlink(f"/proc/self/fd/{arg}")
        if os.path.basename(p) == "2026-09-03__expmoved__q20260910":
            seen["l"] = 1
            os.rename(p, extra + ".exp-away")          # the entry leaves the quarantine as its removal begins
    return real_listdir(arg)
os.listdir = listdir
pn.judge, pn.users_of, pn.rename_new, pn.expire = judge, users_of, rename_new, expire
sys.exit(pn.main(["prune_nights.py", "--quarantine", qdir, sys.argv[2], sys.argv[3]]))
EOP
drv() { PATH="$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$T/drv.py" "$PN" "$B" "$TONIGHT" "$1" "$T/newcomer.txt" "$Q" > "$T/out/res.json" 2> "$T/out/err"; }
echo "arrived later" > "$T/newcomer.txt"
N6=2026-11-06
mkclone $N6 swap; drv swap
[ "$(cat "$B/$N6/swap/newcomer.txt" 2>/dev/null)" = "arrived later" ] && ok || bad "the directory that took the clone's name was moved or deleted: $(ls -a "$B/$N6")"
[ -d "$B/$N6/swap.judged/.git" ] && ok || bad "the judged clone, moved away by someone else, was taken through its old name"
kept_as $N6/swap "replaced while being judged"
rm -rf "$B/$N6/swap" "$B/$N6/swap.judged"
mkclone $N6 latewrite; drv latewrite
kept_as $N6/latewrite "uncommitted or untracked files (found after it was set aside)"
[ "$(cat "$B/$N6/latewrite/arrived.txt" 2>/dev/null)" = "arrived later" ] && [ -d "$B/$N6/latewrite/.git" ] && ok || bad "a write that landed after the first judgment was lost, or the clone was not put back: $(ls -a "$B/$N6")"
rm -rf "$B/$N6/latewrite"
# moved out of the night with a symlink left at its name, after it was set aside: nothing is taken, wherever it is
mkclone $N6 outside; drv outside
case "$(why $N6/outside)" in *"moved or replaced after being set aside"*) ok ;; *) bad "outside: why='$(why $N6/outside)'" ;; esac
[ -d "$T/newcomer.txt.moved-outside/.git" ] && [ "$(cat "$T/newcomer.txt.moved-outside/f.txt")" = one ] && ok || bad "a directory moved outside its night was emptied or moved"
! ls "$Q" | grep -q "__outside__" && ok || bad "something reached the quarantine through a symlink"
rm -rf "$B/$N6"/.pruning-outside-* "$T/newcomer.txt.moved-outside"
# NOTHING IS EVER COPIED. If the kernel refuses the rename as cross-device, the clone is not moved: it is back in
# its night under its own name, whole, and nothing of it is in the quarantine.
mkclone $N6 xdev; m0=$(cd "$B/$N6/xdev" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)
drv xdev
kept_as $N6/xdev "not on its filesystem after all (nothing is ever copied)"
[ "$(cd "$B/$N6/xdev" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)" = "$m0" ] && ! ls -a "$Q" | grep -q "xdev" && ok || bad "after a refused cross-device rename: night=$(ls -a "$B/$N6" | tr '\n' ' ') quarantine=$(ls -a "$Q" | grep xdev | tr '\n' ' ')"
! ls -a "$Q" "$B/$N6" 2>/dev/null | grep -qE '\.partial$|^\.pruning-' && ok || bad "a .partial or .pruning- entry was left: $(ls -a "$Q" "$B/$N6" 2>/dev/null | grep -E 'partial|pruning' | tr '\n' ' ')"
! grep -qE '"cp"|copytree|shutil\.copy|shutil\.move|sendfile' "$PN" && ok || bad "the tool contains a copy primitive"

# ── round 5: no rename ever REPLACES anything (renameat2 RENAME_NOREPLACE), not even an empty directory ──────────
mkclone $N6 qcollide; rm -f "$T/newcomer.txt.ino"; drv qcollide
goes $N6/qcollide
[ -d "$Q/${N6}__qcollide__q20261120" ] && [ -z "$(ls -A "$Q/${N6}__qcollide__q20261120")" ] && [ "$(stat -c %i "$Q/${N6}__qcollide__q20261120")" = "$(cat "$T/newcomer.txt.ino")" ] && [ -d "$Q/${N6}__qcollide__q20261120-2/.git" ] \
  && ok || bad "an empty directory that appeared at the quarantine name was replaced: $(ls "$Q" | grep qcollide | tr '\n' ' ')"
mkclone $N6 backcollide; rm -f "$T/newcomer.txt.ino"; drv backcollide
[ -d "$B/$N6/backcollide" ] && [ -z "$(ls -A "$B/$N6/backcollide")" ] && [ "$(stat -c %i "$B/$N6/backcollide")" = "$(cat "$T/newcomer.txt.ino")" ] && ok || bad "an empty directory that took the clone's name was replaced by the put-back: $(ls -a "$B/$N6" | tr '\n' ' ')"
tb=$(ls -d "$B/$N6"/.pruning-backcollide-* 2>/dev/null | head -n 1); [ -n "$tb" ] && [ "$(cat "$tb/arrived.txt")" = "arrived later" ] && [ -d "$tb/.git" ] && ok || bad "the clone that could not be put back is not whole under its set-aside name"
case "$(why $N6/backcollide)" in *"its name was taken meanwhile"*) ok ;; *) bad "backcollide why: $(why $N6/backcollide)" ;; esac
rm -rf "$B/$N6/backcollide" "$B/$N6"/.pruning-backcollide-*
# ── #275: a taken name is tried again under a numbered one, and the identity checks run before EVERY attempt ────
# The rename runs through the night's and the quarantine's descriptors. Between the first attempt (EEXIST) and the
# numbered retry the owner moves the quarantine away (a decoy at its path): the retry must be refused; neither the
# relocated quarantine nor its replacement receives the clone, which is back in its night under its own name.
mkclone $N6 retryq; drv retryq
kept_as $N6/retryq "its quarantine dir was moved or replaced during the run"
[ -d "$B/$N6/retryq/.git" ] && ! ls "$Q.away" | grep -q -- "__retryq__q[0-9]*-2" && [ -z "$(ls -A "$Q")" ] && [ "$(jq -c '.quarantine[0] | [.relocated, .refused]' "$T/out/res.json")" = '[true,true]' ] \
  && ok || bad "the numbered retry went through the moved quarantine's descriptor: away=$(ls "$Q.away" | grep retryq | tr '\n' ' ') decoy=$(ls -A "$Q" | tr '\n' ' ') night=$(ls -a "$B/$N6" | tr '\n' ' ')"
rmdir "$Q"; mv "$Q.away" "$Q"; rm -rf "$Q/${N6}__retryq__q20261120" "$B/$N6/retryq"
# ...and the same with the NIGHT moved out of the base before the retry: the clone stays where the night went,
# set aside, whole; nothing reaches the quarantine.
mkclone $N6 retrynight; drv retrynight
case "$(why $N6/retrynight)" in *"moved or replaced after being set aside"*) ok ;; *) bad "retrynight why: '$(why $N6/retrynight)'" ;; esac
[ -n "$(ls -d "$T/newcomer.txt.night-away"/.pruning-retrynight-*/.git 2>/dev/null)" ] && ! ls "$Q" | grep -q -- "__retrynight__q[0-9]*-2" \
  && ok || bad "the numbered retry took the clone out of a night that had left the base: q=$(ls "$Q" | grep retrynight | tr '\n' ' ') away=$(ls -a "$T/newcomer.txt.night-away" 2>/dev/null | tr '\n' ' ')"
rm -rf "$T/newcomer.txt.night-away" "$Q/${N6}__retrynight__q20261120"; mkdir -p "$B/$N6"
# ── round 5: the quarantine dir itself is re-checked before every move and every expiry ─────────────────────────
mkclone $N6 qmoved; drv qmoved
kept_as $N6/qmoved "its quarantine dir was moved or replaced during the run"
[ -z "$(ls -A "$Q")" ] && ! ls "$Q.away" | grep -q qmoved && [ "$(jq -c '.quarantine[0] | [.relocated, .refused]' "$T/out/res.json")" = '[true,true]' ] && ok || bad "a moved-away quarantine received a clone: decoy=$(ls -A "$Q" | tr '\n' ' ') away=$(ls "$Q.away" | grep qmoved | tr '\n' ' ')"
rmdir "$Q"; mv "$Q.away" "$Q"
mkdir -p "$Q/2026-09-01__gone__q20260910"; echo keep > "$Q/2026-09-01__gone__q20260910/f"; drv qexpire
[ "$(cat "$Q.away/2026-09-01__gone__q20260910/f" 2>/dev/null)" = keep ] && [ "$(jq -c '.expired' "$T/out/res.json")" = '[]' ] && ok || bad "expiry deleted from a quarantine that had been moved away: $(jq -c .expired "$T/out/res.json")"
rmdir "$Q"; mv "$Q.away" "$Q"; rm -rf "$Q/2026-09-01__gone__q20260910"
# ── round 6: a night moved out of the base during the run has NOTHING renamed in it ─────────────────────────────
N10=2026-10-28
mkclone $N10 nightmoved; drv nightmoved
[ "$(ls -A "$T/newcomer.txt.night-away" | tr '\n' ' ')" = "nightmoved " ] && [ -d "$T/newcomer.txt.night-away/nightmoved/.git" ] && ok || bad "entries of a night that was moved away were renamed: $(ls -A "$T/newcomer.txt.night-away" | tr '\n' ' ')"
case "$(why $N10/nightmoved)" in *"its night was moved or replaced during the run (nothing was renamed)"*) ok ;; *) bad "nightmoved why: $(why $N10/nightmoved)" ;; esac
rm -rf "$B/$N10" "$T/newcomer.txt.night-away"
mkclone $N10 nightmoved2; drv nightmoved2
left=$(ls -A "$T/newcomer.txt.night-away" | tr '\n' ' ')
case "$left" in ".pruning-nightmoved2-"*" ") [ "$(cat "$T/newcomer.txt.night-away"/.pruning-nightmoved2-*/arrived.txt)" = "arrived later" ] && ok || bad "the set-aside clone in a moved night is not whole" ;; *) bad "a put-back was renamed inside a night that had been moved away: $left" ;; esac
rm -rf "$B/$N10" "$T/newcomer.txt.night-away"
# round 7: the BASE moved away during the run: an empty old night in it is not removed, nothing in it is renamed
mv "$B" "$T/wt-real"; mkdir -p "$B/2026-10-01" "$B/2026-10-05"; mkclone 2026-10-02 inmoved
drv basemoved
[ -d "$T/newcomer.txt.base-away/2026-10-01" ] && [ "$(ls -A "$T/newcomer.txt.base-away/2026-10-02" | tr '\n' ' ')" = "inmoved " ] && [ -z "$(ls -A "$Q" | grep inmoved)" ] && ok || bad "a base that was moved away had a night removed or a clone renamed: $(ls -A "$T/newcomer.txt.base-away" "$T/newcomer.txt.base-away/2026-10-02" 2>&1 | tr '\n' ' ')"
rm -rf "$B" "$T/newcomer.txt.base-away"; mv "$T/wt-real" "$B"
# control: an emptied old night in a base that stayed put IS removed
mkdir -p "$B/2026-10-03"; prune; [ ! -e "$B/2026-10-03" ] && ok || bad "an empty old night was not removed (control)"
# ── round 6: an entry moved out of the quarantine WHILE it is being expired is left alone ──────────────────────
mkdir -p "$Q/2026-09-03__expmoved__q20260910/deep/er" "$Q/2026-09-03__expstays__q20260910/d"
for f in a deep/b deep/er/c; do echo keep > "$Q/2026-09-03__expmoved__q20260910/$f"; done; echo x > "$Q/2026-09-03__expstays__q20260910/d/f"
drv expmoved
[ "$(cat "$T/newcomer.txt.exp-away/a" "$T/newcomer.txt.exp-away/deep/b" "$T/newcomer.txt.exp-away/deep/er/c" 2>/dev/null | tr '\n' ' ')" = "keep keep keep " ] && ok || bad "files of an entry moved out of the quarantine mid-expiry were deleted: $(find "$T/newcomer.txt.exp-away" -type f | wc -l) left"
[ "$(jq -c '.quarantine[0].not_expired' "$T/out/res.json")" = '["2026-09-03__expmoved__q20260910"]' ] && [ ! -e "$Q/2026-09-03__expstays__q20260910" ] && ok || bad "after a mid-expiry move: not_expired=$(jq -c '.quarantine[0].not_expired' "$T/out/res.json") the plain entry $([ -e "$Q/2026-09-03__expstays__q20260910" ] && echo stayed || echo went)"
rm -rf "$T/newcomer.txt.exp-away"
# expiry removes read-only files and nested dirs like any other (the walker is not rmtree)
mkdir -p "$Q/2026-09-04__ro__q20260910/.git/objects/ab"; echo o > "$Q/2026-09-04__ro__q20260910/.git/objects/ab/cdef"; chmod 444 "$Q/2026-09-04__ro__q20260910/.git/objects/ab/cdef"; ln -s /etc/hostname "$Q/2026-09-04__ro__q20260910/alink"
prune; [ ! -e "$Q/2026-09-04__ro__q20260910" ] && [ -e /etc/hostname ] && ok || bad "an entry with read-only files and a symlink was not fully expired: $(find "$Q/2026-09-04__ro__q20260910" 2>/dev/null | head -n 3 | tr '\n' ' ')"
# ── round 5: mounts. An old entry, or a clone, with something mounted inside is never walked into ───────────────
mkdir -p "$Q/2026-09-02__mnt__q20260910/sub" "$Q/2026-09-02__plain__q20260910"; echo foreign > "$Q/2026-09-02__mnt__q20260910/sub/theirs"
mkclone $N6 hasmount; mkdir "$B/$N6/hasmount/mnt"; echo "mnt/" >> "$B/$N6/hasmount/.git/info/exclude"; mkclone $N6 nomount
{ cat /proc/self/mountinfo; printf '9001 1 0:99 / %s rw - tmpfs none rw\n9002 1 0:98 / %s rw - tmpfs none rw\n' "$Q/2026-09-02__mnt__q20260910/sub" "$B/$N6/hasmount/mnt"; } > "$T/mountinfo"
DREAMTEAM_PRUNE_MOUNTINFO="$T/mountinfo" prune
[ "$(cat "$Q/2026-09-02__mnt__q20260910/sub/theirs")" = foreign ] && [ ! -e "$Q/2026-09-02__plain__q20260910" ] && ok || bad "expiry walked into a mount, or skipped the plain entry beside it"
[ "$(jq -c '.quarantine[0].not_expired' "$T/out/res.json")" = '["2026-09-02__mnt__q20260910"]' ] && ok || bad "not_expired: $(jq -c '.quarantine[0].not_expired' "$T/out/res.json")"
kept_as $N6/hasmount "something is mounted inside it"; goes $N6/nomount
: > "$T/empty-mountinfo"; printf 'garbage\n' > "$T/bad-mountinfo"; mkclone $N6 mtab
printf '36 35 98:0 / /mnt rw\n' > "$T/short-mountinfo"; printf '36 35 98:0 / /mnt rw shared:1 ext4 /dev/x rw,errors=continue\n' > "$T/nosep-mountinfo"
for tab in bad empty short nosep; do                                                             # a table that is not one: fail closed
  DREAMTEAM_PRUNE_MOUNTINFO="$T/$tab-mountinfo" prune; kept_as $N6/mtab "something is mounted inside it"
done
mkdir -p "$Q/2026-09-05__tab__q20260910"; DREAMTEAM_PRUNE_MOUNTINFO="$T/empty-mountinfo" prune
[ -d "$Q/2026-09-05__tab__q20260910" ] && jq -e '.quarantine[0].not_expired | index("2026-09-05__tab__q20260910")' "$T/out/res.json" >/dev/null && [ "$(jq '.expired | length' "$T/out/res.json")" = 0 ] && ok || bad "an empty mount table let an entry be expired: $(jq -c '[.expired, .quarantine[0].not_expired]' "$T/out/res.json")"
rm -rf "$Q/2026-09-05__tab__q20260910"
DREAMTEAM_PRUNE_MOUNTINFO="$T/no-such-file" prune; kept_as $N6/mtab "something is mounted inside it"
rm -rf "$Q/2026-09-02__mnt__q20260910"; prune; goes $N6/mtab; goes $N6/hasmount
# ── round 5: git's environment is BUILT, not inherited: no channel for a filter the selector did not see ────────
mkclone $N6 envp; echo '* filter=evil' > "$B/$N6/envp/.gitattributes"; git -C "$B/$N6/envp" add .gitattributes; git -C "$B/$N6/envp" commit -q -m attrs; topush "$B/$N6/envp" main
touch -d '3 days ago' "$B/$N6/envp/f.txt"; rm -f "$T/ran-env-filter"
( cd "$B/$N6/envp" && GIT_CONFIG_PARAMETERS="'filter.evil.clean=sh -c \"touch $T/ran-env-filter; cat\"'" git status --porcelain >/dev/null 2>&1 ); [ -e "$T/ran-env-filter" ] && ok || bad "fixture: the command-scope filter never fires, so the next check proves nothing"
rm -f "$T/ran-env-filter"; touch -d '4 days ago' "$B/$N6/envp/f.txt"
GIT_CONFIG_PARAMETERS="'filter.evil.clean=sh -c \"touch $T/ran-env-filter; cat\"'" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=filter.evil.clean GIT_CONFIG_VALUE_0="sh -c \"touch $T/ran-env-filter; cat\"" prune
[ ! -e "$T/ran-env-filter" ] && ok || bad "a filter from the inherited environment (GIT_CONFIG_PARAMETERS / GIT_CONFIG_COUNT) was run on a clone"
goes $N6/envp

# ── one quarantine per filesystem: a clone is only ever moved within its own ────────────────────────────────────
OTHER=""; for cand in /dev/shm /run/user/$(id -u) /var/tmp; do
  [ -d "$cand" ] && [ -w "$cand" ] && [ "$(stat -c %d "$cand")" != "$(stat -c %d "$T")" ] && { OTHER="$cand"; break; }
done
if [ -n "$OTHER" ]; then
  QO=$(mktemp -d "$OTHER/prune-nights-q.XXXXXX"); trap 'rm -rf -- "$QO"; for p in "${BG[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done; chmod -R u+rwx "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
  N9=2026-11-01; mkclone $N9 lonely
  PATH="$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$PN" --quarantine "$QO" "$B" "$TONIGHT" > "$T/out/res.json" 2>/dev/null
  kept_as $N9/lonely "no quarantine dir on its filesystem: not moved"
  [ "$(jq -c '.no_quarantine' "$T/out/res.json" | grep -c "$N9/lonely")" = 1 ] && [ -z "$(ls -A "$QO")" ] && ok || bad "a clone was moved to a quarantine on another filesystem: $(ls -A "$QO" | tr '\n' ' ') $(jq -c .no_quarantine "$T/out/res.json")"
  PATH="$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$PN" --quarantine "$QO" --quarantine "$Q" "$B" "$TONIGHT" > "$T/out/res.json" 2>/dev/null
  goes $N9/lonely; [ -z "$(ls -A "$QO")" ] && [ "$(jq '.quarantine | length' "$T/out/res.json")" = 2 ] && [ "$(jq '.no_quarantine | length' "$T/out/res.json")" = 0 ] && ok || bad "with a quarantine on each filesystem: $(ls -A "$QO" | tr '\n' ' ')"
  # expiry runs in EVERY quarantine dir
  mkdir -p "$QO/2026-10-01__far__q20261101" "$Q/2026-10-01__near__q20261101"
  PATH="$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$PN" --quarantine "$QO" --quarantine "$Q" "$B" "$TONIGHT" > "$T/out/res.json" 2>/dev/null
  [ ! -e "$QO/2026-10-01__far__q20261101" ] && [ ! -e "$Q/2026-10-01__near__q20261101" ] && [ "$(jq '.expired | length' "$T/out/res.json")" = 2 ] && ok || bad "expiry did not run in every quarantine dir: $(jq -c .expired "$T/out/res.json")"
else
  echo "  note: no second writable filesystem here; the other-filesystem cases were skipped"
fi
# two quarantine dirs on ONE filesystem is a configuration mistake: refused, nothing moved
mkclone 2026-10-30 twoq; mkdir -p "$T/q-second"
PATH="$T/ghbin:$PATH" python3 -I "$PN" --quarantine "$Q" --quarantine "$T/q-second" "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 2 ] && [ -d "$B/2026-10-30/twoq/.git" ] && ok || bad "two quarantines on one filesystem were accepted"

# ── the quarantine itself: expiry by the date in the name, the free-space floor, name collisions ────────────────
mkdir -p "$Q/2026-10-01__old__q20261101" "$Q/2026-10-20__edge__q20261106" "$Q/2026-10-21__young__q20261107" "$Q/not-ours" "$Q/2026-10-01__x__q2026"
echo keep > "$Q/2026-10-01__old__q20261101/f"; echo keep > "$Q/not-ours/f"; ln -s "$T/target" "$Q/2026-09-01__lnk__q20260901"
touch -d '100 days ago' "$Q/2026-10-21__young__q20261107" "$Q/not-ours"                         # mtime must not matter
prune
[ ! -e "$Q/2026-10-01__old__q20261101" ] && [ ! -e "$Q/2026-10-20__edge__q20261106" ] && ok || bad "entries 19 and 14 days in quarantine were not deleted"
[ -d "$Q/2026-10-21__young__q20261107" ] && ok || bad "an entry 13 days in quarantine was deleted (or judged by mtime)"
[ "$(cat "$Q/not-ours/f")" = keep ] && [ -d "$Q/2026-10-01__x__q2026" ] && [ -L "$Q/2026-09-01__lnk__q20260901" ] && [ "$(cat "$T/target/p.txt")" = precious ] && ok || bad "something that is not a quarantine entry of ours was deleted or followed"
[ "$(jq -c '.expired' "$T/out/res.json")" = '["2026-10-01__old__q20261101","2026-10-20__edge__q20261106"]' ] && ok || bad "expired list: $(jq -c .expired "$T/out/res.json")"
# under the floor: nothing is moved or judged, the result says so, and expiry still runs (it is what frees space)
N7=2026-11-04; mkclone $N7 floor; mkdir -p "$Q/2026-10-02__old2__q20261101"; : > "$T/gh.calls"
DREAMTEAM_PRUNE_FREE_PCT=9 prune
[ "$(jq -c '.quarantine[0] | [.refused, .free_pct]' "$T/out/res.json")" = '[true,9]' ] && [ -d "$B/$N7/floor/.git" ] && [ "$(jq '.moved | length' "$T/out/res.json")" = 0 ] && ok || bad "under the floor: $(jq -c '[.quarantine, .moved]' "$T/out/res.json")"
[ ! -e "$Q/2026-10-02__old2__q20261101" ] && [ ! -s "$T/gh.calls" ] && ok || bad "under the floor: expiry did not run, or clones were judged"
# a free share that cannot be READ is a refusal too (unknown is never "enough room")
DREAMTEAM_PRUNE_FREE_PCT=unreadable prune
[ "$(jq -c '.quarantine[0] | [.refused, .free_pct]' "$T/out/res.json")" = '[true,null]' ] && [ -d "$B/$N7/floor/.git" ] && ok || bad "an unreadable free share: $(jq -c '[.quarantine, .moved]' "$T/out/res.json")"
DREAMTEAM_PRUNE_FREE_PCT=10 prune; goes $N7/floor                                                # exactly at the floor is enough
# the floor is read again before EVERY move: room for the first clone, not for the second
N8=2026-11-13; mkclone $N8 a-first; mkclone $N8 b-second; mkclone $N8 c-third; : > "$T/gh.calls"
DREAMTEAM_PRUNE_FREE_PCT_SEQ="40,40,9" prune
goes $N8/a-first
kept_as $N8/b-second "its quarantine went under the free-space floor"
kept_as $N8/c-third "not looked at: its quarantine takes nothing more this run (under the free-space floor)"
[ "$(jq -c '.quarantine[0] | [.refused, .free_pct]' "$T/out/res.json")" = '[true,9]' ] && ! ls -a "$B/$N8" | grep -q '^\.pruning-' && ok || bad "floor mid-run: $(jq -c .quarantine "$T/out/res.json") $(ls -a "$B/$N8" | tr '\n' ' ')"
prune; goes $N8/b-second; goes $N8/c-third                                                       # control: with room, both go
# a name already in the quarantine is never overwritten: the newcomer gets a numbered name
mkclone $N7 twin; mkdir -p "$Q/${N7}__twin__q20261120"; echo first > "$Q/${N7}__twin__q20261120/mark"
prune; [ "$(cat "$Q/${N7}__twin__q20261120/mark")" = first ] && [ -d "$Q/${N7}__twin__q20261120-2/.git" ] && ok || bad "a quarantine name collision: $(ls "$Q" | grep twin | tr '\n' ' ')"

# ── arguments and the base itself ───────────────────────────────────────────────────────────────────────────────
python3 -I "$PN" >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "no arguments not 22"
python3 -I "$PN" "$B" 2026-13-40 >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "an impossible tonight not 22"
python3 -I "$PN" relative/dir "$TONIGHT" >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "a relative base not 22"
python3 -I "$PN" "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "no --quarantine not 22"
python3 -I "$PN" --quarantine relative/q "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "a relative quarantine not 22"
python3 -I "$PN" --quarantine "$Q" --keep-days 0 "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "--keep-days 0 not 22"
python3 -I "$PN" --quarantine "$Q" --nope "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 22 ] && ok || bad "an unknown option not 22"
python3 -I "$PN" --quarantine "$Q" "$T/nowhere" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 2 ] && ok || bad "a missing base not 2"
ln -s "$B" "$T/wtlink"; mkclone 2026-11-05 vialink
PATH="$T/ghbin:$PATH" python3 -I "$PN" --quarantine "$Q" "$T/wtlink" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 2 ] && [ -d "$B/2026-11-05/vialink/.git" ] && ok || bad "a symlinked base was followed"
# a refused quarantine path is not CREATED on the way to being refused
mkdir "$T/realq"; ln -s "$T/realq" "$T/qanc"
PATH="$T/ghbin:$PATH" python3 -I "$PN" --quarantine "$T/qanc/new/deep" "$B" "$TONIGHT" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ -z "$(ls -A "$T/realq")" ] && ok || bad "a quarantine behind a symlinked ancestor: rc $rc, created: $(ls -A "$T/realq" | tr '\n' ' ')"
PATH="$T/ghbin:$PATH" python3 -I "$PN" --quarantine "$B/inside-q2/deep" "$B" "$TONIGHT" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ ! -e "$B/inside-q2" ] && ok || bad "a quarantine inside the base was created before being refused (rc $rc)"
PATH="$T/ghbin:$PATH" python3 -I "$PN" --dry-run --quarantine "$T/absent-q" "$B" "$TONIGHT" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ ! -e "$T/absent-q" ] && ok || bad "a dry run created its quarantine (rc $rc)"
# the quarantine must be a plain directory OUTSIDE the base, with no symlink in its path
PATH="$T/ghbin:$PATH" python3 -I "$PN" --quarantine "$B/inside-q" "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 2 ] && [ -d "$B/2026-11-05/vialink/.git" ] && ok || bad "a quarantine inside the base was accepted"
ln -s "$Q" "$T/qlink"; PATH="$T/ghbin:$PATH" python3 -I "$PN" --quarantine "$T/qlink" "$B" "$TONIGHT" >/dev/null 2>&1; [ "$?" = 2 ] && [ -d "$B/2026-11-05/vialink/.git" ] && ok || bad "a symlinked quarantine was accepted"
# the real statvfs path, once: the seam unset and a floor of 0, so any host's disk passes
env -u DREAMTEAM_PRUNE_FREE_PCT PATH="$T/ghbin:$PATH" DREAMTEAM_PRUNE_QUIET_HOURS=0 python3 -I "$PN" --quarantine "$T/newq/deep" --keep-days 30 --min-free-pct 0 "$B" "$TONIGHT" > "$T/out/res.json" 2>/dev/null
[ "$?" = 0 ] && [ -d "$T/newq/deep/2026-11-05__vialink__q20261120/.git" ] && [ "$(jq -c '.quarantine[0] | [.keep_days, .min_free_pct]' "$T/out/res.json")" = '[30,0]' ] && ok || bad "a new quarantine dir was not created and used: $(ls "$T/newq/deep" 2>&1 | tr '\n' ' ')"

# ── #250 B: clones whose linked worktrees live INSIDE them (the coordinator's <clone>/.claude/worktrees/wf_*) ────
# A night of their own. `.claude/` is excluded in each clone (on the hosts the user's global ignore does that), so
# the clone's own status is clean and the worktrees are judged on their own.
W=2026-11-08; cw() { echo "$B/$W/$1"; }
mkwt() {   # mkwt <clone> <worktree add args...>: a fresh clone with `.claude/` excluded, then one `git worktree add`
  local c="$1"; shift; mkclone "$W" "$c"; echo '.claude/' >> "$(cw "$c")/.git/info/exclude"
  git -C "$(cw "$c")" worktree add -q "$@" >/dev/null 2>&1
}
mkwt wtclean -b fix/a .claude/worktrees/wf_a
echo a > "$(cw wtclean)/.claude/worktrees/wf_a/a.txt"; git -C "$(cw wtclean)/.claude/worktrees/wf_a" add a.txt
git -C "$(cw wtclean)/.claude/worktrees/wf_a" commit -q -m a; topush "$(cw wtclean)/.claude/worktrees/wf_a" fix/a
mkwt wtdetok --detach .claude/worktrees/wf_ok main            # detached, on a commit origin/main holds
mkwt wtdirty -b fix/d .claude/worktrees/wf_d; echo junk > "$(cw wtdirty)/.claude/worktrees/wf_d/junk.txt"
mkwt wtlocked -b fix/l .claude/worktrees/wf_l; git -C "$(cw wtlocked)" worktree lock .claude/worktrees/wf_l
mkwt wtdetached --detach .claude/worktrees/wf_x main
echo x > "$(cw wtdetached)/.claude/worktrees/wf_x/x.txt"; git -C "$(cw wtdetached)/.claude/worktrees/wf_x" add x.txt
git -C "$(cw wtdetached)/.claude/worktrees/wf_x" commit -q -m local-only
mkdir -p "$T/outside"; mkwt wtoutside -b fix/o "$T/outside/wf_o"
mkwt wtgone -b fix/g .claude/worktrees/wf_g; rm -rf "$(cw wtgone)/.claude/worktrees/wf_g"
[ "$(git -C "$(cw wtclean)" worktree list --porcelain | grep -c '^worktree ')" = 2 ] && [ -f "$(cw wtclean)/.claude/worktrees/wf_a/.git" ] \
  && ok || bad "fixture: wtclean has no linked worktree inside it"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#250 B run: rc $rc $(head -3 "$T/out/err")"
goes $W/wtclean
goes $W/wtdetok
kept_as $W/wtdirty "a worktree (.claude/worktrees/wf_d): uncommitted or untracked files"
kept_as $W/wtlocked "a locked worktree"
kept_as $W/wtdetached "a worktree detached on a commit no remote branch holds"
kept_as $W/wtoutside "a worktree outside the clone"
kept_as $W/wtgone "a worktree whose directory is gone"
[ -d "$T/outside/wf_o" ] && [ -f "$T/outside/wf_o/.git" ] && ok || bad "the outside worktree was touched"
# reversible: the quarantined clone carries its worktree; renamed back to its path in the night, git reads it again
qd=$(ls -d "$Q/${W}__wtclean__q"* 2>/dev/null | head -1)
[ -n "$qd" ] && [ -f "$qd/.claude/worktrees/wf_a/a.txt" ] && ok || bad "the quarantined clone does not hold its worktree: '$qd'"
mv "$qd" "$(cw wtclean)"
[ "$(git -C "$(cw wtclean)/.claude/worktrees/wf_a" rev-parse --abbrev-ref HEAD 2>/dev/null)" = fix/a ] \
  && [ -z "$(git -C "$(cw wtclean)/.claude/worktrees/wf_a" status --porcelain 2>&1)" ] \
  && ! git -C "$(cw wtclean)" worktree list --porcelain | grep -q '^prunable' \
  && ok || bad "restore by renaming back: the worktree is not whole ($(git -C "$(cw wtclean)" worktree list --porcelain 2>&1 | tr '\n' ' '))"


# ── #250 B, review round 1 ──────────────────────────────────────────────────────────────────────────────────────
W=2026-11-07; cw() { echo "$B/$W/$1"; }
wtcommit() {   # wtcommit <clone> <worktree rel> <branch> <file> <text>: one commit in that worktree, pushed
  echo "$5" > "$(cw "$1")/$2/$4"; git -C "$(cw "$1")/$2" add "$4"; git -C "$(cw "$1")/$2" commit -q -m "$4"; topush "$(cw "$1")/$2" "$3"
}
# r1 #1: an IGNORED file in an agent worktree may be the only copy of its work: the clone stays
mkwt wtignored -b fix/i .claude/worktrees/wf_i
wtcommit wtignored .claude/worktrees/wf_i fix/i .gitignore 'notes/'
mkdir -p "$(cw wtignored)/.claude/worktrees/wf_i/notes"; echo draft > "$(cw wtignored)/.claude/worktrees/wf_i/notes/design.txt"
# r1 #2: a linked entry whose commondir names ANOTHER repository: held, and git never runs against it (a filter
# defined in that repository's config would run during status)
mkwt wtcommon -b fix/c .claude/worktrees/wf_c
echo '* filter=evil' > "$(cw wtcommon)/.claude/worktrees/wf_c/.gitattributes"
wtcommit wtcommon .claude/worktrees/wf_c fix/c .gitattributes '* filter=evil'
git clone -q --mirror "$(cw wtcommon)" "$T/evil.git"
git --git-dir="$T/evil.git" config filter.evil.clean "sh -c 'touch $T/evil.ran; cat'"
git --git-dir="$T/evil.git" config filter.evil.smudge cat
printf '%s\n' "$T/evil.git" > "$(cw wtcommon)/.git/worktrees/wf_c/commondir"
touch -d '+1 hour' "$(cw wtcommon)/.claude/worktrees/wf_c/f.txt"        # a tracked file that must be read again
# r1 #3: a REAL clone whose name looks like a set-aside one, with a clean worktree inside it: judged as itself
mkwt real -b fix/r .claude/worktrees/wf_r; wtcommit real .claude/worktrees/wf_r fix/r r.txt r
mv "$(cw real)" "$(cw .pruning-real-0123456789ab)"
git -C "$(cw .pruning-real-0123456789ab)" worktree repair .claude/worktrees/wf_r >/dev/null 2>&1
grep -q "/.pruning-real-0123456789ab/" "$(cw .pruning-real-0123456789ab)/.git/worktrees/wf_r/gitdir" && ok || bad "fixture: the real clone's worktree links do not name it"
#   an interrupted set-aside WITH its record: judged against the name it came from, and moved
mkwt asidek -b fix/k .claude/worktrees/wf_k; wtcommit asidek .claude/worktrees/wf_k fix/k k.txt k
mv "$(cw asidek)" "$(cw .pruning-asidek-abcdefabcdef)"; printf 'asidek\n' > "$(cw .pruning-asidek-abcdefabcdef.home)"
#   an interrupted set-aside with NO record: nothing says where its links point, so it stays
mkwt asideu -b fix/u .claude/worktrees/wf_u; wtcommit asideu .claude/worktrees/wf_u fix/u u.txt u
mv "$(cw asideu)" "$(cw .pruning-asideu-abcdefabcdef)"
# r1 #4: during the SECOND judgment the verified (dirty) worktree is moved aside and its path replaced by a symlink
# to a clean copy outside: git must still read the directory that was verified
mkwt wtswap -b fix/s .claude/worktrees/wf_s; wtcommit wtswap .claude/worktrees/wf_s fix/s s.txt s
cp -a "$(cw wtswap)/.claude/worktrees/wf_s" "$T/swapclean"
cat > "$T/gitbin/git" <<EOS
#!/bin/sh
case " \$* " in *" --git-dir=.git/worktrees/wf_s "*" ls-files -s "*)
  n=\$(cat "$T/swap.n" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "$T/swap.n"
  if [ "\$n" = 2 ]; then
    prev=; for a in "\$@"; do [ "\$prev" = -C ] && d="\$a"; prev="\$a"; done
    ( cd "\$d" && echo junk > .claude/worktrees/wf_s/junk.txt && mv .claude/worktrees/wf_s "$T/swapdirty" && ln -s "$T/swapclean" .claude/worktrees/wf_s )
  fi ;;
esac
exec $REALGIT "\$@"
EOS
chmod +x "$T/gitbin/git"; rm -f "$T/swap.n"
# (the junk is written by the swap itself, during the second judgment: the first one sees a clean worktree)
EXTRA_PATH="$T/gitbin" prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#250 B r1 run: rc $rc $(head -3 "$T/out/err")"
kept_as $W/wtignored "ignored"
kept_as $W/wtcommon "commondir"
[ ! -e "$T/evil.ran" ] && ok || bad "r1 #2: a filter from the other repository's config ran"
goes $W/.pruning-real-0123456789ab
goes $W/.pruning-asidek-abcdefabcdef
[ ! -e "$(cw .pruning-asidek-abcdefabcdef.home)" ] && ok || bad "r1 #3: the set-aside record outlived its move"
kept_as $W/.pruning-asideu-abcdefabcdef "a worktree outside the clone"
jq -e --arg c "$W/.pruning-asidek-abcdefabcdef.home" '[.kept[].clone] | index($c) | not' "$T/out/res.json" >/dev/null && ok \
  || bad "r1 #3: a set-aside record was judged as a clone"
[ "$(cat "$T/swap.n" 2>/dev/null)" -ge 2 ] 2>/dev/null && ok || bad "fixture: the swap never ran (calls: $(cat "$T/swap.n" 2>/dev/null))"
case "$(why $W/wtswap)" in *"worktree"*) ok ;; *) bad "r1 #4: the swapped worktree was not caught: why='$(why $W/wtswap)' pruned=$(pruned $W/wtswap && echo yes || echo no)" ;; esac
[ -e "$T/swapdirty/junk.txt" ] && ok || bad "fixture: the dirty worktree is not where the swap put it"

# ── #250 B, review round 2 ──────────────────────────────────────────────────────────────────────────────────────
W=2026-10-10; cw() { echo "$B/$W/$1"; }
# r2 #3: a run that died between writing a set-aside record and the rename aside leaves a record no directory
# carries: it is removed, so it neither holds the emptied night nor waits for a later directory of that name
mkdir -p "$B/$W"; printf 'gone\n' > "$(cw .pruning-gone-0123456789ab.home)"
# r2 #4: a CLEAN clone whose name matches the record pattern is an entry like any other: judged, and moved
mkclone "$W" .pruning-proj-0123456789ab.home
#   and a record-named PLAIN FILE whose directory exists stays (it is that directory's record)
mkclone "$W" .pruning-held-0123456789ab; echo dirty > "$(cw .pruning-held-0123456789ab)/u.txt"
printf 'held\n' > "$(cw .pruning-held-0123456789ab.home)"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#250 B r2 run: rc $rc $(head -3 "$T/out/err")"
[ ! -e "$(cw .pruning-gone-0123456789ab.home)" ] && ok || bad "r2 #3: an orphan set-aside record was left in its night"
pruned "$W/.pruning-proj-0123456789ab.home" && [ ! -e "$(cw .pruning-proj-0123456789ab.home)" ] && ok \
  || bad "r2 #4: a clean clone named like a record was not judged: why='$(why "$W/.pruning-proj-0123456789ab.home")'"
[ -f "$(cw .pruning-held-0123456789ab.home)" ] && ok || bad "r2 #3 control: a record whose directory exists was removed"
kept_as "$W/.pruning-held-0123456789ab" "untracked"

# ── #250 C: an agent worktree whose only ignored files are regenerable caches does not keep its clone ────────────
# (measured 12-25: 5 of the 17 clones rule 5b kept held only __pycache__/.pytest_cache/.ruff_cache/.hypothesis/.venv)
W=2026-10-09; cw() { echo "$B/$W/$1"; }
IGN=$'__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.hypothesis/\n.venv/\nnode_modules/\nnotes/\n.venv-notes/'
mkwt wtcache -b fix/cc .claude/worktrees/wf_cc; wtcommit wtcache .claude/worktrees/wf_cc fix/cc .gitignore "$IGN"
d="$(cw wtcache)/.claude/worktrees/wf_cc"
#   each cache laid out as its tool writes it (#762 r1 row 2 reads the top of each one)
mkdir -p "$d/__pycache__" "$d/pkg/sub/__pycache__" "$d/.pytest_cache/v/cache" "$d/.ruff_cache/0.6.9" "$d/.mypy_cache/3.12" \
  "$d/.hypothesis/examples/ab" "$d/.venv/bin" "$d/.venv/lib/python3.12/site-packages/p/__pycache__" "$d/node_modules/x" "$d/node_modules/.bin"
for f in __pycache__/a.pyc pkg/sub/__pycache__/b.pyc .pytest_cache/v/cache/lastfailed .pytest_cache/README.md .pytest_cache/CACHEDIR.TAG \
  .ruff_cache/0.6.9/123 .ruff_cache/CACHEDIR.TAG .mypy_cache/3.12/m.json .mypy_cache/CACHEDIR.TAG .hypothesis/examples/ab/cd \
  .venv/pyvenv.cfg .venv/bin/g .venv/lib/python3.12/site-packages/p/__init__.py .venv/lib/python3.12/site-packages/p/__pycache__/i.pyc \
  node_modules/x/package.json node_modules/x/index.js node_modules/.package-lock.json; do echo c > "$d/$f"; done
ln -s lib "$d/.venv/lib64"; ln -s ../x/index.js "$d/node_modules/.bin/x"
#   the same caches plus one ignored notes file: that note may be the only copy, so the clone stays
mkwt wtcachenote -b fix/cn .claude/worktrees/wf_cn; wtcommit wtcachenote .claude/worktrees/wf_cn fix/cn .gitignore "$IGN"
d="$(cw wtcachenote)/.claude/worktrees/wf_cn"; mkdir -p "$d/__pycache__" "$d/notes"; echo c > "$d/__pycache__/a.pyc"; echo draft > "$d/notes/n.txt"
#   a directory whose name only CONTAINS a cache name (`.venv-notes`) is not a cache
mkwt wtcachelike -b fix/cl .claude/worktrees/wf_cl; wtcommit wtcachelike .claude/worktrees/wf_cl fix/cl .gitignore "$IGN"
d="$(cw wtcachelike)/.claude/worktrees/wf_cl"; mkdir -p "$d/.venv-notes"; echo draft > "$d/.venv-notes/n.txt"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#250 C run: rc $rc $(head -3 "$T/out/err")"
goes $W/wtcache
kept_as $W/wtcachenote "ignored"
kept_as $W/wtcachelike "ignored"

# ── #762 r1 rows: a cache counts only as a DIRECTORY that holds nothing but its tool's own output ────────────────────
W=2026-10-10; cw() { echo "$B/$W/$1"; }
IGN2=$'__pycache__/\n.venv\nnode_modules'      # no trailing "/": these patterns match a FILE of that name too
#   row 1: an ignored regular FILE named like a cache is somebody's file: the clone stays
mkwt wtcfile -b fix/cf .claude/worktrees/wf_cf; wtcommit wtcfile .claude/worktrees/wf_cf fix/cf .gitignore "$IGN2"
d="$(cw wtcfile)/.claude/worktrees/wf_cf"; mkdir -p "$d/__pycache__"; echo c > "$d/__pycache__/a.pyc"; echo "my only notes" > "$d/.venv"
mkwt wtcfilenm -b fix/cm .claude/worktrees/wf_cm; wtcommit wtcfilenm .claude/worktrees/wf_cm fix/cm .gitignore "$IGN2"
d="$(cw wtcfilenm)/.claude/worktrees/wf_cm"; echo "my only notes" > "$d/node_modules"
#   row 2: a hand-made file at the top of a venv: the clone stays
mkvenv() { mkdir -p "$1/.venv/bin" "$1/.venv/lib"; echo c > "$1/.venv/pyvenv.cfg"; echo c > "$1/.venv/bin/python"; }
mkwt wtvnote -b fix/vn .claude/worktrees/wf_vn; wtcommit wtvnote .claude/worktrees/wf_vn fix/vn .gitignore "$IGN2"
d="$(cw wtvnote)/.claude/worktrees/wf_vn"; mkvenv "$d"; echo "my only notes" > "$d/.venv/NOTES.md"
#   row 2: a repository with a commit no remote holds, checked out under .venv/src (pip install -e): the clone stays
mkwt wtvgit -b fix/vg .claude/worktrees/wf_vg; wtcommit wtvgit .claude/worktrees/wf_vg fix/vg .gitignore "$IGN2"
d="$(cw wtvgit)/.claude/worktrees/wf_vg"; mkvenv "$d"; git init -q "$d/.venv/src/pkg"
echo w > "$d/.venv/src/pkg/w.py"; git -C "$d/.venv/src/pkg" add w.py; git -C "$d/.venv/src/pkg" commit -q -m unpushed
#   row 2: a .git FILE deep in node_modules (a linked checkout): the clone stays
mkwt wtnmgit -b fix/ng .claude/worktrees/wf_ng; wtcommit wtnmgit .claude/worktrees/wf_ng fix/ng .gitignore "$IGN2"
d="$(cw wtnmgit)/.claude/worktrees/wf_ng"; mkdir -p "$d/node_modules/x/lib"; echo c > "$d/node_modules/x/package.json"
echo "gitdir: /elsewhere/.git/worktrees/x" > "$d/node_modules/x/lib/.git"
#   control: the same venv with nothing of anyone's in it goes, also under patterns without the "/"
mkwt wtvok -b fix/vo .claude/worktrees/wf_vo; wtcommit wtvok .claude/worktrees/wf_vo fix/vo .gitignore "$IGN2"
d="$(cw wtvok)/.claude/worktrees/wf_vo"; mkvenv "$d"; mkdir -p "$d/__pycache__"; echo c > "$d/__pycache__/a.pyc"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#762 r1 run: rc $rc $(head -3 "$T/out/err")"
kept_as $W/wtcfile "ignored files (in a worktree they may be the only copy"   # rule 5b itself, not a later layer (r2 row 1)
kept_as $W/wtcfilenm "ignored files (in a worktree they may be the only copy"   # rule 5b itself, not a later layer (r2 row 1)
kept_as $W/wtvnote "a cache directory holding"
kept_as $W/wtvgit "a git repository inside a cache directory"
kept_as $W/wtnmgit "a git repository inside a cache directory"
[ -f "$(cw wtcfile)/.claude/worktrees/wf_cf/.venv" ] && [ -d "$(cw wtvgit)/.claude/worktrees/wf_vg/.venv/src/pkg/.git" ] \
  && ok || bad "#762 r1: a kept clone lost its file"
goes $W/wtvok

# ── #762 r2 rows: what a cache's top holds ─────────────────────────────────────────────────────────────────────────
W=2026-10-11; cw() { echo "$B/$W/$1"; }
#   row 2: a .venv with bin/ and lib/ but no pyvenv.cfg is not a venv its tool made: the clone stays
mkwt wtvnocfg -b fix/vc .claude/worktrees/wf_vc; wtcommit wtvnocfg .claude/worktrees/wf_vc fix/vc .gitignore "$IGN2"
d="$(cw wtvnocfg)/.claude/worktrees/wf_vc"; mkdir -p "$d/.venv/bin" "$d/.venv/lib"; echo c > "$d/.venv/bin/python"
#   row 3: a hand-written package dir in node_modules (no package.json), in a scope dir, or a note in .venv/lib may be
#   the only copy of an edit (before patch-package or a fork): the clone stays
mkwt wtnmhand -b fix/nh .claude/worktrees/wf_nh; wtcommit wtnmhand .claude/worktrees/wf_nh fix/nh .gitignore "$IGN2"
d="$(cw wtnmhand)/.claude/worktrees/wf_nh"; mkdir -p "$d/node_modules/mylib"; echo "my only edit" > "$d/node_modules/mylib/index.js"
mkwt wtnmscope -b fix/ns .claude/worktrees/wf_ns; wtcommit wtnmscope .claude/worktrees/wf_ns fix/ns .gitignore "$IGN2"
d="$(cw wtnmscope)/.claude/worktrees/wf_ns"; mkdir -p "$d/node_modules/@sc/p" "$d/node_modules/@sc/hand"
echo c > "$d/node_modules/@sc/p/package.json"; echo "my only edit" > "$d/node_modules/@sc/hand/index.js"
mkwt wtvlibnote -b fix/vl .claude/worktrees/wf_vl; wtcommit wtvlibnote .claude/worktrees/wf_vl fix/vl .gitignore "$IGN2"
d="$(cw wtvlibnote)/.claude/worktrees/wf_vl"; mkvenv "$d"; echo "my only notes" > "$d/.venv/lib/NOTES.md"
#   control: node_modules as npm and pnpm write it (package dirs, a scope, .bin, .pnpm, .cache) and a venv's lib go
mkwt wtnmok -b fix/no .claude/worktrees/wf_no; wtcommit wtnmok .claude/worktrees/wf_no fix/no .gitignore "$IGN2"
d="$(cw wtnmok)/.claude/worktrees/wf_no"; mkdir -p "$d/node_modules/x" "$d/node_modules/@sc/p" "$d/node_modules/.bin" \
  "$d/node_modules/.pnpm/y@1.0.0/node_modules/y" "$d/node_modules/.cache/t"; mkvenv "$d"; mkdir -p "$d/.venv/lib/python3.12/site-packages"
for f in x/package.json @sc/p/package.json .pnpm/y@1.0.0/node_modules/y/package.json .cache/t/c .package-lock.json; do echo c > "$d/node_modules/$f"; done
echo c > "$d/.venv/lib/python3.12/site-packages/m.py"; ln -s ../x/index.js "$d/node_modules/.bin/x"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#762 r2 run: rc $rc $(head -3 "$T/out/err")"
kept_as $W/wtvnocfg "a .venv without pyvenv.cfg"
kept_as $W/wtnmhand "a cache directory holding"
kept_as $W/wtnmscope "a cache directory holding"
kept_as $W/wtvlibnote "a cache directory holding"
[ -f "$(cw wtnmhand)/.claude/worktrees/wf_nh/node_modules/mylib/index.js" ] && ok || bad "#762 r2: a kept clone lost its file"
goes $W/wtnmok

# ── #762 r4 rows: the second level's own names, pinned ─────────────────────────────────────────────────────────────
W=2026-10-12; cw() { echo "$B/$W/$1"; }
#   row 2: a hand-made DIRECTORY in .venv/lib (not an interpreter's) and a hand-made dot dir in node_modules (not .bin,
#   .pnpm or .cache) may each be the only copy of somebody's work: the clone stays
mkwt wtvlibdir -b fix/vd .claude/worktrees/wf_vd; wtcommit wtvlibdir .claude/worktrees/wf_vd fix/vd .gitignore "$IGN2"
d="$(cw wtvlibdir)/.claude/worktrees/wf_vd"; mkvenv "$d"; mkdir -p "$d/.venv/lib/mywork"; echo "my only notes" > "$d/.venv/lib/mywork/x"
mkwt wtnmdot -b fix/nd .claude/worktrees/wf_nd; wtcommit wtnmdot .claude/worktrees/wf_nd fix/nd .gitignore "$IGN2"
d="$(cw wtnmdot)/.claude/worktrees/wf_nd"; mkdir -p "$d/node_modules/.hand"; echo "my only edit" > "$d/node_modules/.hand/x"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#762 r4 run: rc $rc $(head -3 "$T/out/err")"
kept_as $W/wtvlibdir "a cache directory holding"
kept_as $W/wtnmdot "a cache directory holding"
[ -f "$(cw wtvlibdir)/.claude/worktrees/wf_vd/.venv/lib/mywork/x" ] && [ -f "$(cw wtnmdot)/.claude/worktrees/wf_nd/node_modules/.hand/x" ] \
  && ok || bad "#762 r4: a kept clone lost its file"
#   row 3: a free-threaded venv's lib dir (python3.13t, as `python3.13t -m venv` writes it) is an interpreter's: the
#   clone goes like any other venv's
W=2026-10-13; cw() { echo "$B/$W/$1"; }
mkwt wtvlibt -b fix/vt .claude/worktrees/wf_vt; wtcommit wtvlibt .claude/worktrees/wf_vt fix/vt .gitignore "$IGN2"
d="$(cw wtvlibt)/.claude/worktrees/wf_vt"; mkvenv "$d"; mkdir -p "$d/.venv/lib/python3.13t/site-packages"
echo c > "$d/.venv/lib/python3.13t/site-packages/m.py"
prune; rc=$?
[ "$rc" = 0 ] && ok || bad "#762 r4 row 3 run: rc $rc $(head -3 "$T/out/err")"
goes $W/wtvlibt

echo "prune-nights: $pass passed, $fail failed"
[ "$fail" = 0 ]
