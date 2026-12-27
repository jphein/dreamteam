#!/usr/bin/env bash
# scripts/heavy-run.sh --mutant-tree DIR (2026-12-26 18:3x rule: mutants move off the lead host to gate-host tickets). The PERTURB BAR
# refuses a heavy perturbation or mutant run on a gate host; a ticket is admitted there ONLY when it declares a fresh throwaway tree with
# --mutant-tree and names no shared path. Covers: the bar still refuses without the flag; with it the job runs, sees its tree in
# HEAVY_RUN_MUTANT_TREE, and its HOME, XDG dirs, git global config and TMPDIR all sit inside the tree, with no HEAVY_RUN_* variable; a write
# to $HOME never reaches the real HOME; the tree is removed after the job; the tree must be new or empty, a real directory (no link),
# under the ticket's own directory and not the directory itself, outside any git work tree, and claimed by one ticket at a time; the job
# script must sit in the ticket directory and name no path outside it (an absolute path, .., ~) except read-only tool paths; --probe takes
# no --mutant-tree; --host and --detach carry the flag to the run that does the job.
# MUTANT_TREE_SCRIPT runs these cases against another copy of the script.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${MUTANT_TREE_SCRIPT:-$R/scripts/heavy-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-mtree.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
T=$(cd "$T" && pwd -P)
BGS=()
cleanup() { local p; touch "$T/tk/rel" 2>/dev/null; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; chmod -R u+w "$T" 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim" "$T/tk" "$T/shared"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small.lock" HEAVY_RUN_LONG_LOCK="$T/long.lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO HEAVY_RUN_LANE_CAP HEAVY_RUN_SLOTS
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_JOBLOG="$T/jobs.log" HEAVY_RUN_LANE_HOSTS=""
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
export HEAVY_RUN_HOSTS="$ME gate-b"   # this host is a gate host: the perturb bar applies to every heavy run here
echo shared > "$T/shared/f"
cd "$T/tk" || exit 1
waitfor() { local _i; for _i in $(seq 1 300); do eval "$1" && return 0; sleep 0.05; done; return 1; }
# the job: a mutant run by name (the bar reads it), which records its environment and writes where a mutant might
cat > job.sh <<'EOF'
# a mutant run
echo "mutant run" > ran
env > env.out
echo stray > "$HOME/stray"
mkdir -p "$HEAVY_RUN_MUTANT_TREE/src" && echo x > "$HEAVY_RUN_MUTANT_TREE/src/f" && ls "$HEAVY_RUN_MUTANT_TREE/src" > tree.out
EOF
H() { bash "$S" --wait 20 --who lane1 "$@"; }
reset() { rm -rf ran env.out tree.out mt mt2 e.*; }
envv() { sed -n "s/^$1=//p" env.out; }

# 1. the bar still holds without the flag
H -- bash job.sh 2> e.1; rc=$?
[ "$rc" = 22 ] && [ ! -e ran ] && grep -q 'never runs on a gate host' e.1 && ok "no --mutant-tree: a mutant run on a gate host is still 22, CMD not run" || bad "bar without the flag: rc $rc $(cat e.1)"
reset

# 2. with a fresh tree: it runs, contained, and the tree is gone after
H --mutant-tree mt -- bash job.sh 2> e.2; rc=$?
[ "$rc" = 0 ] && [ -e ran ] && ok "--mutant-tree mt (new, under the ticket dir): the mutant run is admitted on a gate host and runs" || bad "admit: rc $rc $(tr '\n' '|' < e.2)"
mt="$T/tk/mt"
[ "$(envv HEAVY_RUN_MUTANT_TREE)" = "$mt" ] && ok "the job sees its tree in HEAVY_RUN_MUTANT_TREE" || bad "HEAVY_RUN_MUTANT_TREE=$(envv HEAVY_RUN_MUTANT_TREE)"
h=$(envv HOME); case $h in "$mt"/*) ok "HOME is inside the tree ($h)" ;; *) bad "HOME outside the tree: $h" ;; esac
for v in XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME GIT_CONFIG_GLOBAL TMPDIR; do
  x=$(envv "$v"); case $x in "$mt"/*) ok "$v is inside the tree" ;; *) bad "$v outside the tree: '$x'" ;; esac
done
n=$(grep '^HEAVY_RUN_' env.out 2>/dev/null | grep -vc '^HEAVY_RUN_MUTANT_TREE=')
[ -s env.out ] && [ "$n" = 0 ] && ok "no HEAVY_RUN_* variable reaches the job (its locks and queue are not the job's)" || bad "HEAVY_RUN_* in the job: $(grep '^HEAVY_RUN_' env.out | tr '\n' ' ')"
[ -s env.out ] && [ ! -e "$HOME/stray" ] && ok "a write to \$HOME never reaches the real HOME" || bad "the job wrote into the real HOME"
[ "$(cat tree.out 2>/dev/null)" = f ] && ok "the job extracts into its tree" || bad "tree.out: $(cat tree.out 2>/dev/null)"
[ ! -e mt ] && ok "the tree is removed after the job" || bad "the tree is still there after the job"
reset

# 3. an empty directory the caller made is a tree too
mkdir mt; H --mutant-tree mt -- bash job.sh 2> e.3; rc=$?
[ "$rc" = 0 ] && [ -e ran ] && [ ! -e mt ] && ok "an empty directory under the ticket dir is accepted (and removed after)" || bad "empty dir: rc $rc $(tr '\n' '|' < e.3)"
reset

# 4. refusals: 22, CMD not run, the reason named
refuse() {   # refuse <label> <grep for the reason> <heavy-run args...>
  local label=$1 why=$2; shift 2
  H "$@" 2> e.r; local rc=$?
  if [ "$rc" = 22 ] && [ ! -e ran ] && grep -qi -- "$why" e.r; then ok "refused: $label"; else bad "not refused as expected: $label (rc $rc: $(tr '\n' '|' < e.r))"; fi
  rm -f ran
}
mkdir mt; echo old > mt/f
refuse "a tree that is not empty (a reused or shared checkout)" 'is not empty' --mutant-tree mt -- bash job.sh
[ -e mt/f ] && ok "...and that tree is left as it was" || bad "a refused non-empty tree was changed"
rm -rf mt
mkdir "$T/tk/real"; ln -s real mt
refuse "a tree that is a symbolic link" 'is a symbolic link' --mutant-tree mt -- bash job.sh
rm -f mt; rmdir "$T/tk/real"
refuse "a tree outside the ticket dir (absolute)" 'must be under the ticket dir' --mutant-tree "$T/elsewhere" -- bash job.sh
[ ! -e "$T/elsewhere" ] && ok "...and nothing was made there" || bad "a refused outside tree was created"
refuse "a tree outside the ticket dir (..)" 'must be under the ticket dir' --mutant-tree ../mt -- bash job.sh
refuse "the ticket dir itself as the tree" 'must be under the ticket dir' --mutant-tree . -- bash job.sh
refuse "--mutant-tree with --probe" 'mutant-tree runs a job' --mutant-tree mt --probe
mkdir -p "$T/repo/tk" && git -C "$T/repo" init -q && cp job.sh "$T/repo/tk/" && ( cd "$T/repo/tk" && H --mutant-tree mt -- bash job.sh 2> "$T/tk/e.r"; echo $? > "$T/tk/rc.r" )
[ "$(cat rc.r)" = 22 ] && [ ! -e "$T/repo/tk/ran" ] && grep -qi 'inside a git work tree' e.r && ok "refused: a ticket dir inside a git work tree (a worktree of a shared clone)" || bad "git work tree: rc $(cat rc.r) $(tr '\n' '|' < e.r)"
[ ! -e "$T/repo/tk/mt" ] && ok "...and no tree was made in it" || bad "a tree was made inside a git work tree"
rm -f rc.r
# the job script: in the ticket dir, naming nothing outside it
printf '# a mutant run\necho mutant > ran\ncat %s/shared/f\n' "$T" > job-abs.sh
refuse "a job script naming an absolute path outside the ticket dir (a shared clone)" "names a path outside the ticket dir: $T/shared" --mutant-tree mt -- bash job-abs.sh
printf '# a mutant run\necho mutant > ran\ncat ../shared/f\n' > job-up.sh
refuse "a job script naming .." 'parent directory (\.\.)' --mutant-tree mt -- bash job-up.sh
printf '# a mutant run\necho mutant > ran\nls ~/x\n' > job-tilde.sh
refuse "a job script naming ~" 'home directory (~)' --mutant-tree mt -- bash job-tilde.sh
printf '# a mutant run\necho mutant > ran\necho x > /tmp/mutant-x\n' > job-tmp.sh
refuse "a job script naming /tmp" 'outside the ticket dir: /tmp/mutant-x' --mutant-tree mt -- bash job-tmp.sh
mkdir -p "$T/other"; cp job.sh "$T/other/job.sh"
refuse "a job script outside the ticket dir" 'job script .* is not in the ticket dir' --mutant-tree mt -- bash "$T/other/job.sh"
refuse "a CMD word naming a path outside the ticket dir" "names a path outside the ticket dir: $T/shared" --mutant-tree mt -- bash job.sh "$T/shared/f"
[ ! -e mt ] && ok "no refused case left a tree behind" || bad "a refused case left mt"
reset

# 4b. /proc: /proc/self/root is /, /proc/self/cwd the job's own directory, so no /proc path is a name the check can trust
mkdir -p "$T/outside"
printf '# a mutant run\necho mutant > ran\necho esc > /proc/self/root%s/outside/p1\n' "$T" > job-proc.sh
refuse "a job writing through /proc/self/root (/ by another name)" 'names /proc' --mutant-tree mt -- bash job-proc.sh
[ ! -e "$T/outside/p1" ] && ok "...and nothing was written outside the ticket dir" || bad "/proc/self/root wrote outside the ticket dir"
printf '# a mutant run\necho mutant > ran\ncd / && echo esc > /proc/self/cwd/p2\n' > job-cwd.sh
refuse "a job writing through /proc/self/cwd" 'names /proc' --mutant-tree mt -- bash job-cwd.sh
printf '# a mutant run\necho mutant > ran\ncat /proc/1/root/etc/hostname\n' > job-proc1.sh
refuse "a job naming another process's /proc entry" 'names /proc' --mutant-tree mt -- bash job-proc1.sh
printf '# a mutant run\necho mutant > ran\nexec 5<%s; echo esc > /dev/fd/5/p3\n' "$T/tk" > job-fddir.sh
refuse "a job writing under a directory descriptor (/dev/fd/N/...)" 'outside the ticket dir: /dev/fd/5/p3' --mutant-tree mt -- bash job-fddir.sh
[ ! -e mt ] && ok "no /proc refusal left a tree behind" || bad "a /proc refusal left mt"
reset

# 4c. words the shell takes apart at run time, so the look by name never sees the path they make (768 r2 row 2): a path
# glued to an option, a brace word, a backslash. Refused outright, each one; a lone { or } (a group, a function body) and a
# backslash that ends a line are not expansions and pass
mkdir -p "$T/out" "$HOME/.local/bin"
printf '# a mutant run\necho mutant > ran\nsort -o%s/out/pA /dev/null\n' "$T" > job-optA.sh
refuse "a path glued to an option (sort -o/abs)" 'option word with a path glued' --mutant-tree mt -- bash job-optA.sh
printf '# a mutant run\necho mutant > ran\ncp -t%s/.local/bin job.sh\n' "$HOME" > job-optT.sh
refuse "a path glued to an option, into the real HOME's tools (cp -t/abs)" 'option word with a path glued' --mutant-tree mt -- bash job-optT.sh
printf '# a mutant run\necho mutant > ran\ntouch {%s/out/pB,}\n' "$T" > job-brace.sh
refuse "a brace word ({/abs,})" 'brace' --mutant-tree mt -- bash job-brace.sh
printf '# a mutant run\necho mutant > ran\ntouch \\%s/out/pC\n' "$T" > job-bslash.sh
refuse "a backslash before a path (\\/abs)" 'backslash' --mutant-tree mt -- bash job-bslash.sh
printf '# a mutant run\necho mutant > ran\necho esc > ${NO_SUCH_VAR}%s/out/pD\n' "$T" > job-pexp.sh
refuse "a braced expansion before a path (\${EMPTY}/abs)" 'brace' --mutant-tree mt -- bash job-pexp.sh
n=$(ls -A "$T/out" | wc -l); [ "$n" = 0 ] && [ ! -e "$HOME/.local/bin/job.sh" ] && ok "...and none of them wrote outside the ticket dir" || bad "an expansion form wrote outside the ticket dir: $(ls -A "$T/out" | tr '\n' ' ') $(ls "$HOME/.local/bin" | tr '\n' ' ')"
cat > job-group.sh <<'EOF'
# a mutant run
f() {
  echo mutant > ran
}
f && cut -d/ -f1 > /dev/null < ran \
  && true
EOF
H --mutant-tree mt -- bash job-group.sh 2> e.4c; rc=$?
[ "$rc" = 0 ] && [ -e ran ] && ok "a lone { and }, a line that ends in a backslash and cut -d/ are admitted" || bad "group/continuation: rc $rc $(tr '\n' '|' < e.4c)"
rm -rf -- "$T/out"; reset

# 5. read-only tool paths are allowed
printf '# a mutant run\n/usr/bin/env true > /dev/null 2>/dev/fd/2\necho mutant > ran\n' > job-tool.sh
H --mutant-tree mt -- bash job-tool.sh 2> e.5; rc=$?
[ "$rc" = 0 ] && [ -e ran ] && ok "a job script naming /usr/bin/env, /dev/null and /dev/fd/2 is admitted" || bad "tool paths: rc $rc $(tr '\n' '|' < e.5)"
reset

# 5b. the tools under the real HOME are on PATH, never names a job may write: the job may not name them, and mise's global
# config is the tree's own copy (768 r1 row 2: a write through ~/.local/bin, or `mise use -g`, changed the shared tools)
mkdir -p "$HOME/.local/bin" "$HOME/.local/share/mise/shims" "$HOME/.cargo/bin" "$HOME/.config/mise"
for tp in .local/bin/p3 .local/share/mise/shims/p4 .cargo/bin/p5; do
  printf '# a mutant run\necho mutant > ran\necho esc > %s/%s\n' "$HOME" "$tp" > job-rh.sh
  refuse "a job naming the real HOME's $tp" "outside the ticket dir: $HOME/$tp" --mutant-tree mt -- bash job-rh.sh
  [ ! -e "$HOME/$tp" ] && ok "...and nothing was written to $tp" || bad "the job wrote $HOME/$tp"
done
printf '[tools]\n# real-global-marker\n' > "$HOME/.config/mise/config.toml"
cat > job-mise.sh <<'EOF'
# a mutant run
env > env.out
cat "$MISE_CONFIG_DIR/config.toml" > mise.seen
echo '# changed by the job' >> "$MISE_CONFIG_DIR/config.toml"
EOF
MISE_GLOBAL_CONFIG_FILE="$HOME/.config/mise/config.toml" H --mutant-tree mt -- bash job-mise.sh 2> e.5b; rc=$?
x=$(envv MISE_CONFIG_DIR); case $x in "$mt"/*) ok "MISE_CONFIG_DIR is inside the tree" ;; *) bad "MISE_CONFIG_DIR outside the tree: '$x' (rc $rc)" ;; esac
grep -q 'real-global-marker' mise.seen 2>/dev/null && ok "...holding a copy of the real global mise config (tools still resolve)" || bad "the tree's mise config is not a copy of the real one"
[ "$(cat "$HOME/.config/mise/config.toml")" = "$(printf '[tools]\n# real-global-marker')" ] && ok "a write to the job's mise config never reaches the real one" || bad "the job changed the real global mise config"
for v in MISE_AUTO_INSTALL MISE_EXEC_AUTO_INSTALL MISE_NOT_FOUND_AUTO_INSTALL MISE_TASK_RUN_AUTO_INSTALL; do
  [ "$(envv "$v")" = 0 ] && ok "$v=0 (no ticket installs a tool by itself)" || bad "$v='$(envv "$v")'"
done
grep -q '^MISE_GLOBAL_CONFIG_FILE=' env.out && bad "MISE_GLOBAL_CONFIG_FILE reaches the job" || ok "MISE_GLOBAL_CONFIG_FILE never reaches the job"
rm -f mise.seen; reset

# 5c. a ticket under the real HOME (the production layout: ~/srv/wt/...): mise walks up from the ticket and takes the real
# HOME's .config/mise/config.toml as the nearest config, so a plain `mise set` in the job wrote the real one (768 r2 row 1).
# The job's mise stops at the ticket dir (MISE_CEILING_PATHS). The real mise runs the case where it is installed.
TH="$HOME/srv/tk"; mkdir -p "$TH"
printf '[tools]\n# real-global-marker\n' > "$HOME/.config/mise/config.toml"
cat > "$TH/job-mset.sh" <<'EOF'
# a mutant run
env > env.out
if command -v mise > /dev/null; then mise set HR_MT_PROBE=1 > mset.out 2>&1; echo "rc=$?" >> mset.out; mise config ls > mls.out 2>&1; fi
EOF
( cd "$TH" && H --mutant-tree mt -- bash job-mset.sh 2> e.5c; echo $? > rc.5c )
[ "$(cat "$TH/rc.5c")" = 0 ] && [ "$(sed -n 's/^MISE_CEILING_PATHS=//p' "$TH/env.out")" = "$TH" ] \
  && ok "a ticket under the real HOME: the job's mise stops at the ticket dir (MISE_CEILING_PATHS=$TH)" || bad "MISE_CEILING_PATHS='$(sed -n 's/^MISE_CEILING_PATHS=//p' "$TH/env.out" 2>/dev/null)' rc $(cat "$TH/rc.5c") $(tr '\n' '|' < "$TH/e.5c")"
if [ -e "$TH/mset.out" ]; then
  [ "$(cat "$HOME/.config/mise/config.toml")" = "$(printf '[tools]\n# real-global-marker')" ] \
    && ok "...a plain \`mise set\` in that ticket leaves the real HOME's mise config as it was" || bad "mise set wrote the real HOME's config: $(tr '\n' '|' < "$HOME/.config/mise/config.toml") ($(tr '\n' '|' < "$TH/mset.out"))"
  grep -qF -- "$HOME/.config/mise" "$TH/mls.out" && bad "mise config ls in the ticket loads the real HOME's config: $(tr '\n' '|' < "$TH/mls.out")" \
    || ok "...and \`mise config ls\` there loads no config from the real HOME"
else
  echo "SKIP: no mise on PATH: the real-mise half of the ticket-under-HOME case did not run"
fi
rm -rf -- "$TH"; reset

# 5d. a read-only tool path this user can write is not read-only (768 r2 row 3: an /opt/<dir> was the user's on a gate host,
# and `test -w` on its binary was admitted). No host has such a path for every run, so a copy of the script takes one more
# read-only root, $T/ro (the /opt/* pattern widened, nothing else changed), with a read-only and a writable tool under it
mkdir -p "$T/ro/ro" "$T/ro/w/bin" "$T/rs/scripts"; echo t > "$T/ro/ro/tool"; echo t > "$T/ro/w/bin/tool"
chmod 444 "$T/ro/ro/tool"; chmod 555 "$T/ro/ro" "$T/ro"
cp -r "$(dirname "$S")/lib" "$(dirname "$S")/lane-tmp-run.sh" "$T/rs/scripts/"
sed "s#|/opt/\*)#|/opt/*|$T/ro/*)#" "$S" > "$T/rs/scripts/heavy-run.sh"
grep -qF "|$T/ro/*)" "$T/rs/scripts/heavy-run.sh" || bad "the test could not add its read-only root to the copy (the /opt/* pattern moved)"
rorun() {   # rorun <label> <want: admit|refuse> <job text after the first line>
  printf '# a mutant run\necho mutant > ran\n%s\n' "$3" > job-ro.sh
  bash "$T/rs/scripts/heavy-run.sh" --wait 20 --who lane1 --mutant-tree mt -- bash job-ro.sh 2> e.ro; local rc=$?
  if [ "$2" = admit ]; then [ "$rc" = 0 ] && [ -e ran ] && ok "admitted: $1" || bad "not admitted: $1 (rc $rc: $(tr '\n' '|' < e.ro))"
  else [ "$rc" = 22 ] && [ ! -e ran ] && grep -q 'read-only tool path this user can write' e.ro && ok "refused: $1" || bad "not refused as writable: $1 (rc $rc: $(tr '\n' '|' < e.ro))"; fi
  rm -f ran
}
rorun "a read-only tool under a read-only root (the copy's \$T/ro/ro/tool)" admit "cat $T/ro/ro/tool > /dev/null"
rorun "a tool file this user can write, under a read-only root" refuse "test -w $T/ro/w/bin/tool && echo WRITABLE > ran.w"
rorun "a new name in a directory this user can write, under a read-only root" refuse "echo x > $T/ro/w/bin/new"
[ ! -e "$T/ro/w/bin/new" ] && [ ! -e ran.w ] && ok "...and neither refused job ran" || bad "a refused writable-tool job ran"
chmod 755 "$T/ro" "$T/ro/ro"; rm -rf -- "$T/ro" "$T/rs" ran.w job-ro.sh e.ro; reset

# 6. one ticket per tree: a second ticket naming the tree the first holds is refused
printf '# a mutant run\necho mutant > ran\nwhile [ ! -e rel ]; do sleep 0.1; done\n' > job-hold.sh
rm -f rel; H --mutant-tree mt -- bash job-hold.sh 2> e.6a & BGS+=($!)
waitfor "[ -e ran ]"; rm -f ran
H --mutant-tree mt -- bash job.sh 2> e.6b; rc=$?
[ "$rc" = 22 ] && [ ! -e env.out ] && grep -q 'is not empty' e.6b && ok "a second ticket naming a tree another ticket holds is refused" || bad "shared tree: rc $rc $(tr '\n' '|' < e.6b)"
touch rel; wait "${BGS[-1]}"; rm -f rel
[ ! -e mt ] && ok "...and the holder's tree is removed when it ends" || bad "the holder's tree stayed"
reset

# 6b. cleanup never goes through a link: a job that swaps its tree for a link to a directory outside the tree leaves that
# directory as it was (768 r1 row 6: an unguarded `chmod -R u+w` follows the link and changes the target's mode)
mkdir keep && echo k > keep/f && chmod 500 keep
printf '# a mutant run\necho mutant > ran\nrm -rf "$HEAVY_RUN_MUTANT_TREE" && ln -s keep "$HEAVY_RUN_MUTANT_TREE"\n' > job-link.sh
H --mutant-tree mt -- bash job-link.sh 2> e.6c; rc=$?
[ -e ran ] && [ -L mt ] || bad "the link job did not run as planned: rc $rc $(tr '\n' '|' < e.6c)"
[ "$(stat -c %a keep)" = 500 ] && [ "$(cat keep/f 2>/dev/null)" = k ] && ok "cleanup never follows a link the job left as its tree (the target keeps its mode and files)" || bad "cleanup went through the link: keep is $(stat -c %a keep), f='$(cat keep/f 2>/dev/null)'"
rm -f mt; chmod 700 keep; rm -rf keep; reset

# 7. --host (this host by name) carries the flag to the run that does the job
H --host "$ME" --dir "$T/tk" --mutant-tree mt -- bash job.sh 2> e.7; rc=$?
[ "$rc" = 0 ] && [ "$(envv HEAVY_RUN_MUTANT_TREE)" = "$mt" ] && [ ! -e mt ] && ok "--host carries --mutant-tree: the far run is contained" || bad "--host: rc $rc $(tr '\n' '|' < e.7)"
reset

# 8. --detach carries the flag into the unit's run
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/tk/sdrun.args"\n' "$T" > "$T/dfshim/systemd-run-shim"; chmod +x "$T/dfshim/systemd-run-shim"
HEAVY_RUN_SYSTEMD_RUN="$T/dfshim/systemd-run-shim" H --detach "$T/tk/d.log" --mutant-tree mt -- bash job.sh 2> e.8; rc=$?
[ "$rc" = 0 ] && grep -qx -- '--mutant-tree' sdrun.args && grep -qx 'mt' sdrun.args && ok "--detach carries --mutant-tree into the unit" || bad "--detach: rc $rc $(tr '\n' '|' < e.8) $(tr '\n' ' ' < sdrun.args 2>/dev/null)"
[ ! -e mt ] && ok "...and the outer run made no tree (the unit's run does)" || bad "the detaching run made the tree"
rm -f sdrun.args d.log
reset

echo "heavy-run mutant tree: $pass passed, $fail failed"
[ "$fail" = 0 ]
