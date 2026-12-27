#!/usr/bin/env bash
# scripts/heavy-run.sh HOST SETUP preflight (friction ebefc03, 2026-12-26 22:19): a gate ticket on exchange held a heavy
# slot for 30 min and then failed rc 1 on host setup: no ~/srv/tmp (five forge-gateway test files mktemp there) and
# gopkg.in/yaml.v3 missing from the Go module cache with GOPROXY off.
# Covers: before a ticket or a slot, a run on this host checks (1) ~/srv/tmp (HEAVY_RUN_SRV_TMP; empty turns it off) is a
# directory of this user's at mode 0700, and (2) when the job's working directory holds a go.mod, `go mod download` with
# GOPROXY=off GOFLAGS=-mod=mod succeeds, the go found on the job's PATH plus the toolchain dirs. Either missing: 69 (the
# compiler preflight's code), one line naming the host and the missing piece (the path and its mode, or the module
# path), CMD never runs, no ticket left in the queue. Heavy, --small and detached runs alike; --probe asks nothing.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-host.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'chmod -R u+rwx -- "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD \
  HEAVY_RUN_LANE_CAP HEAVY_RUN_TOOLPATH HEAVY_RUN_SRV_TMP GOPROXY GOFLAGS GOMODCACHE GOPATH
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG="$T/no-config.json"
export HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS=""
# the caller's PATH: the system dirs with every dir that holds a go left out; go lives only in ~/.local/bin (a toolchain
# dir heavy-run appends), so the module check must use heavy-run's toolpath to find it
base="$T/dfshim"; IFS=: read -r -a sys <<< "/usr/local/bin:/usr/bin:/bin"
for d in "${sys[@]}"; do [ -x "$d/go" ] || base="$base:$d"; done
export PATH="$base"
command -v go >/dev/null 2>&1 && { echo "FAIL: the base PATH still finds a go"; exit 1; }
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}; ME=${ME,,}

# a fake go: `go mod download` reads ./go.mod's require lines and finds each in a fake offline module cache
# ($HOME/go/pkg/mod/cache/download/<module>/@v/<version>.zip), only when GOPROXY=off; it logs its env and args
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/go" <<'EOF'
#!/bin/bash
echo "args=$* GOPROXY=${GOPROXY-} GOFLAGS=${GOFLAGS-} cwd=$PWD" >> "$HOME/go-calls.log"
[ "$1 $2" = "mod download" ] || [ "$1 $2" = "list -m" ] || { echo "go-stub $*"; exit 0; }
[ "${GOPROXY-}" = off ] || { echo "go-stub: would go to the network (GOPROXY=${GOPROXY-unset})" >&2; exit 3; }
[ -f go.mod ] || { echo "go: go.mod file not found in current directory or any parent directory" >&2; exit 1; }
cache=$HOME/go/pkg/mod/cache/download
sed -n 's/^[[:space:]]*\(require[[:space:]]\+\)\?\([a-z][^[:space:]]*\.[^[:space:]]*\)[[:space:]]\+\(v[^[:space:]]*\).*/\2 \3/p' go.mod |
while read -r m v; do
  [ -f "$cache/$m/@v/$v.zip" ] || { echo "go: $m@$v: module lookup disabled by GOPROXY=off" >&2; exit 1; }
done
EOF
chmod +x "$HOME/.local/bin/go"
srvtmp() {   # srvtmp none | srvtmp MODE | srvtmp file
  chmod -R u+rwx -- "$HOME/srv" 2>/dev/null; rm -rf -- "$HOME/srv"
  case $1 in none) ;; file) mkdir -p "$HOME/srv"; : > "$HOME/srv/tmp" ;; *) mkdir -p "$HOME/srv/tmp"; chmod "$1" "$HOME/srv/tmp" ;; esac
}
gomod() {    # gomod none | gomod MODULE@VERSION... (a go.mod in the job's cwd requiring them)
  rm -f go.mod; [ "$1" = none ] && return
  { echo "module example.com/job"; echo; echo "go 1.22"; echo; echo "require ("
    local a; for a in "$@"; do echo "	${a%@*} ${a#*@}"; done; echo ")"; } > go.mod
}
cached() {   # cached MODULE@VERSION: put it in the fake offline cache
  mkdir -p "$HOME/go/pkg/mod/cache/download/${1%@*}/@v"; : > "$HOME/go/pkg/mod/cache/download/${1%@*}/@v/${1#*@}.zip"
}
runit() { rm -f "$T/ran" "$HOME/go-calls.log"; OUT=$(bash "$S" --wait 5 "$@" -- bash -c "touch '$T/ran'" 2>&1); RC=$?; }
noticket() { [ -z "$(ls -A "$T/lock.queue" 2>/dev/null)" ] && [ -z "$(ls -A "$T/small.queue" 2>/dev/null)" ]; }

# 1. no ~/srv/tmp: 69, the line names the host and the path, CMD never runs, no ticket left
gomod none; srvtmp none
runit
if [ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q "$ME" <<<"$OUT" && grep -q "$HOME/srv/tmp" <<<"$OUT" && grep -q 'CMD not run' <<<"$OUT" && noticket; then
  ok "no ~/srv/tmp: 69, the host and the path named, CMD not run, no ticket"
else bad "no ~/srv/tmp (rc $RC, ran=$([ -e "$T/ran" ] && echo yes || echo no); $OUT)"; fi
grep -qF "fix: mkdir -p -m 700 $HOME/srv/tmp" <<<"$OUT" && ok "no ~/srv/tmp: the line names the fix, mkdir -p -m 700 with the real path" \
  || bad "no ~/srv/tmp: fix command ($OUT)"

# 2. ~/srv/tmp at 0755: 69, the line names the path and its mode
srvtmp 755
runit
if [ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q "$HOME/srv/tmp" <<<"$OUT" && grep -q '0755' <<<"$OUT" && grep -q '0700' <<<"$OUT" && noticket; then
  ok "~/srv/tmp at 0755: 69, the path, its mode and the wanted 0700 named"
else bad "~/srv/tmp at 0755 (rc $RC, ran=$([ -e "$T/ran" ] && echo yes || echo no); $OUT)"; fi
grep -qF "fix: chmod 700 $HOME/srv/tmp" <<<"$OUT" && ok "~/srv/tmp at 0755: the line names the fix, chmod 700 with the real path" \
  || bad "~/srv/tmp at 0755: fix command ($OUT)"
srvtmp 775
runit
[ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q '0775' <<<"$OUT" && ok "~/srv/tmp at 0775 (group-writable): 69" || bad "~/srv/tmp at 0775 (rc $RC; $OUT)"

# 3. ~/srv/tmp a regular file, not a directory: 69
srvtmp file
runit
[ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q 'not a directory' <<<"$OUT" && ok "~/srv/tmp a file: 69, 'not a directory'" || bad "~/srv/tmp a file (rc $RC; $OUT)"

# 4. --small is checked the same, and a detached run's log ends exit 69 with CMD not run
srvtmp none
runit --small
[ "$RC" = 69 ] && [ ! -e "$T/ran" ] && noticket && ok "--small, no ~/srv/tmp: 69, CMD not run" || bad "--small no ~/srv/tmp (rc $RC; $OUT)"
mkdir -p "$T/sb"
cat > "$T/sb/systemd-run" <<'EOF'
#!/bin/bash
envs=(); out=""; wd=""
while [ $# -gt 0 ]; do
  case "$1" in
    -E) envs+=("$2"); shift 2 ;;
    -p) case "$2" in StandardOutput=append:*) out=${2#StandardOutput=append:} ;; esac; shift 2 ;;
    --working-directory=*) wd=${1#--working-directory=}; shift ;;
    --) shift; break ;;
    *) shift ;;
  esac
done
[ -n "$out" ] && [ -n "$wd" ] || exit 9
( cd "$wd" && env -i HOME="$HOME" "${envs[@]}" "$@" >> "$out" 2>&1 < /dev/null )
exit 0
EOF
chmod +x "$T/sb/systemd-run"
rm -f "$T/ran" "$T/det.log"; HEAVY_RUN_SYSTEMD_RUN="$T/sb/systemd-run" bash "$S" --detach "$T/det.log" --wait 5 -- bash -c "touch '$T/ran'" 2>/dev/null
if grep -q '^heavy-run: exit 69 at' "$T/det.log" 2>/dev/null && grep -q "$HOME/srv/tmp" "$T/det.log" && [ ! -e "$T/ran" ]; then
  ok "detached, no ~/srv/tmp: the log names the path and ends exit 69, CMD not run"
else bad "detached no ~/srv/tmp ($(tail -3 "$T/det.log" 2>/dev/null | tr '\n' '|'))"; fi

# 5. a go.mod whose module is not in the offline cache: 69, the line names the host and the module path; go was asked
#    with GOPROXY=off and GOFLAGS=-mod=mod, in the job's cwd
srvtmp 700; gomod gopkg.in/yaml.v3@v3.0.1 github.com/stretchr/testify@v1.9.0; cached github.com/stretchr/testify@v1.9.0
runit
if [ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q "$ME" <<<"$OUT" && grep -q 'gopkg.in/yaml.v3' <<<"$OUT" && ! grep -q 'testify' <<<"$OUT" \
   && grep -q 'CMD not run' <<<"$OUT" && noticket; then
  ok "module not in the offline cache: 69, the host and gopkg.in/yaml.v3 named (not the cached one), CMD not run"
else bad "module not cached (rc $RC, ran=$([ -e "$T/ran" ] && echo yes || echo no); $OUT)"; fi
grep -q "GOPROXY=off GOFLAGS=-mod=mod cwd=$T/cwd" "$HOME/go-calls.log" 2>/dev/null \
  && ok "go asked offline: GOPROXY=off GOFLAGS=-mod=mod, in the job's cwd" || bad "go call env ($(cat "$HOME/go-calls.log" 2>/dev/null))"
runit --small
[ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q 'gopkg.in/yaml.v3' <<<"$OUT" && ok "--small, module not cached: 69" || bad "--small module not cached (rc $RC; $OUT)"

# 6. the happy path: ~/srv/tmp at 0700, every module cached: CMD runs, rc 0, go was asked offline
cached gopkg.in/yaml.v3@v3.0.1
runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && grep -q 'GOPROXY=off' "$HOME/go-calls.log" 2>/dev/null \
  && ok "happy path: ~/srv/tmp 0700, modules cached: CMD runs, 0" || bad "happy path (rc $RC; $OUT; go: $(cat "$HOME/go-calls.log" 2>/dev/null))"
runit --small
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "happy path, --small: CMD runs" || bad "happy path --small (rc $RC; $OUT)"

# 7. no go.mod in the job's cwd: go is not asked, CMD runs
gomod none
runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && [ ! -s "$HOME/go-calls.log" ] && ok "no go.mod: go not asked, CMD runs" || bad "no go.mod (rc $RC; $OUT)"

# 8. HEAVY_RUN_SRV_TMP names the dir; empty turns the ~/srv/tmp check off
srvtmp none; mkdir -p "$T/elsewhere"; chmod 700 "$T/elsewhere"
HEAVY_RUN_SRV_TMP="$T/elsewhere" runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "HEAVY_RUN_SRV_TMP: its dir is the one checked" || bad "HEAVY_RUN_SRV_TMP dir (rc $RC; $OUT)"
HEAVY_RUN_SRV_TMP="" runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "HEAVY_RUN_SRV_TMP empty: no ~/srv/tmp check" || bad "HEAVY_RUN_SRV_TMP empty (rc $RC; $OUT)"

# 9. --probe runs no job and asks nothing (no ~/srv/tmp, a go.mod with an uncached module)
gomod example.org/never@v0.0.1; rm -f "$HOME/go-calls.log"
bash "$S" --probe > /dev/null 2>&1; [ $? = 0 ] && [ ! -s "$HOME/go-calls.log" ] && ok "--probe unaffected" || bad "--probe unaffected"

echo "test-heavy-run-preflight-host: $pass passed, $fail failed"
[ "$fail" = 0 ]
