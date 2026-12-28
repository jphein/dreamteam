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
# for the real-go rows (10-12): this host's real go BINARY (not a mise shim, which needs the real HOME) and its module
# cache, read once before HOME moves; the rows seed a private GOMODCACHE from it and skip when either is missing
REALGO=""; REALMC=""
if rg=$(PATH="$PATH:$HOME/.local/bin:$HOME/.local/share/mise/shims" command -v go 2>/dev/null) \
   && groot=$(GOTOOLCHAIN=local timeout -k 2 20 "$rg" env GOROOT 2>/dev/null) && [ -x "$groot/bin/go" ]; then
  REALGO="$groot/bin/go"; REALMC=$(GOTOOLCHAIN=local timeout -k 2 20 "$REALGO" env GOMODCACHE 2>/dev/null)
fi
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

# a fake go that acts as go 1.26.12 was measured to (Oracle probe on df8b9125, w3 measure-ro/measure-modfile 12-27):
# `go mod download` reads the require lines of -modfile=X (else ./go.mod), finds each in a fake offline module cache
# ($HOME/go/pkg/mod/cache/download/<module>/@v/<version>.zip) only when GOPROXY=off, never reads vendor/, and then WRITES
# each module's go.mod-hash line into the go.sum beside that file (X with .mod -> .sum), -mod=readonly or not.
# `go build` / `go test` use vendor/ when vendor/modules.txt exists or GOFLAGS says -mod=vendor; otherwise each module
# needs its go.mod-hash line in ./go.sum ("missing go.sum entry for go.mod file"). Every call is logged.
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/go" <<'EOF'
#!/bin/bash
echo "args=$* GOPROXY=${GOPROXY-} GOFLAGS=${GOFLAGS-} GOWORK=${GOWORK-} cwd=$PWD" >> "$HOME/go-calls.log"
reqs() { sed -n 's/^[[:space:]]*\(require[[:space:]]\+\)\?\([a-z][^[:space:]]*\.[^[:space:]]*\)[[:space:]]\+\(v[^[:space:]]*\).*/\2 \3/p' "$1"; }
case "$1 $2" in
  "mod download")
    mf=go.mod; for a in "$@"; do case $a in -modfile=*) mf=${a#-modfile=} ;; esac; done
    [ "${GOPROXY-}" = off ] || { echo "go-stub: would go to the network (GOPROXY=${GOPROXY-unset})" >&2; exit 3; }
    [ -f "$mf" ] || { echo "go: go.mod file not found in current directory or any parent directory" >&2; exit 1; }
    cache=$HOME/go/pkg/mod/cache/download
    while read -r m v; do
      [ -f "$cache/$m/@v/$v.zip" ] || { echo "go: $m@$v: module lookup disabled by GOPROXY=off" >&2; exit 1; }
    done < <(reqs "$mf")
    sf=${mf%.mod}.sum
    while read -r m v; do
      grep -qF "$m $v/go.mod " "$sf" 2>/dev/null || echo "$m $v/go.mod h1:stub=" >> "$sf"
    done < <(reqs "$mf")
    exit 0 ;;
  "build "*|"test "*|"vet "*)
    if [ -f vendor/modules.txt ] || [[ "${GOFLAGS-}" == *-mod=vendor* ]]; then echo "go-stub $1 (vendor)"; exit 0; fi
    while read -r m v; do
      grep -qF "$m $v/go.mod " go.sum 2>/dev/null || { echo "go: $m@$v: missing go.sum entry for go.mod file" >&2; exit 1; }
    done < <(reqs go.mod)
    echo "go-stub $1"; exit 0 ;;
esac
echo "go-stub $*"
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
# (Oracle on df8b9125: -mod=mod let the preflight write go.sum; -mod=readonly alone does not stop go mod download either,
# measured, so the call names a COPY of go.mod with -modfile, outside the job's tree, and GOWORK=off since -modfile and a
# workspace do not go together)
if grep -q "GOPROXY=off GOFLAGS=-mod=readonly GOWORK=off cwd=$T/cwd" "$HOME/go-calls.log" 2>/dev/null \
   && grep -q -- "-modfile=/" "$HOME/go-calls.log" && ! grep -q -- "-modfile=$T/cwd" "$HOME/go-calls.log"; then
  ok "go asked offline: GOPROXY=off GOFLAGS=-mod=readonly GOWORK=off, in the job's cwd, -modfile a copy outside the tree"
else bad "go call env ($(cat "$HOME/go-calls.log" 2>/dev/null))"; fi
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

# 10. (Oracle finding 1) a vendored module (vendor/modules.txt) with its module NOT in the cache: go build uses vendor/,
#     so the preflight passes or skips, never 69; the same when GOFLAGS says -mod=vendor
srvtmp 700; mkdir -p "$T/vend/vendor" && cd "$T/vend" || exit 1
gomod example.org/vendored-only@v1.0.0; echo "# example.org/vendored-only v1.0.0" > vendor/modules.txt
runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "vendored module, not in the cache: not 69, CMD runs" || bad "vendored module (rc $RC; $OUT)"
rm -rf vendor
GOFLAGS=-mod=vendor runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "GOFLAGS=-mod=vendor, module not in the cache: not 69, CMD runs" || bad "GOFLAGS=-mod=vendor (rc $RC; $OUT)"
cd "$T/cwd" || exit 1

# 11. (Oracle finding 2) the preflight never writes the job's tree: go.mod and go.sum byte-identical (sha256), with no
#     go.sum, with a go.sum holding only the zip hash, and with a full one; the JOB reports the missing go.sum entry
treesum() { { sha256sum go.mod; sha256sum go.sum 2>/dev/null || echo "no go.sum"; ls -A; } | sha256sum; }
mkdir -p "$T/tree" && cd "$T/tree" || exit 1
gomod gopkg.in/yaml.v3@v3.0.1; rm -f go.sum; b=$(treesum)
runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && [ ! -e go.sum ] && [ "$(treesum)" = "$b" ] \
  && ok "no go.sum: the preflight passes and leaves the tree byte-identical (no go.sum made)" || bad "no go.sum: tree (rc $RC; go.sum $([ -e go.sum ] && echo MADE || echo absent); $OUT)"
echo "gopkg.in/yaml.v3 v3.0.1 h1:zip-only=" > go.sum; b=$(treesum)
rm -f "$HOME/go-calls.log"; OUT=$(bash "$S" --wait 5 -- go build ./... 2>&1); RC=$?
if [ "$RC" = 1 ] && grep -q 'missing go.sum entry' <<<"$OUT" && [ "$(treesum)" = "$b" ]; then
  ok "zip-hash-only go.sum: tree byte-identical, the job's go build reports the missing go.sum entry (rc 1, not 69)"
else bad "zip-hash-only go.sum (rc $RC; tree $([ "$(treesum)" = "$b" ] && echo same || echo CHANGED); $OUT)"; fi
printf 'gopkg.in/yaml.v3 v3.0.1 h1:zip=\ngopkg.in/yaml.v3 v3.0.1/go.mod h1:mod=\n' > go.sum; b=$(treesum)
OUT=$(bash "$S" --wait 5 -- go build ./... 2>&1); RC=$?
[ "$RC" = 0 ] && [ "$(treesum)" = "$b" ] && ok "full go.sum: the job builds, tree byte-identical" || bad "full go.sum (rc $RC; $OUT)"
cd "$T/cwd" || exit 1

# 12. the same two findings with this host's REAL go (go 1.26.12 when measured) and a private GOMODCACHE seeded from this
#     host's cache, GOPROXY=off, no network: skipped (said) when either is missing
seedfrom=${REALMC:+$REALMC/cache/download}
if [ -n "$REALGO" ] && [ -f "$seedfrom/gopkg.in/yaml.v3/@v/v3.0.1.zip" ] && [ -f "$seedfrom/gopkg.in/yaml.v3/@v/v3.0.1.ziphash" ] \
   && [ -f "$seedfrom/gopkg.in/check.v1/@v/v0.0.0-20161208181325-20d25e280405.mod" ]; then
  printf '#!/bin/sh\nexec %q "$@"\n' "$REALGO" > "$HOME/.local/bin/go"; chmod +x "$HOME/.local/bin/go"
  export GOTOOLCHAIN=local GOSUMDB=off GOPATH="$T/gopath" GOCACHE="$T/gocache" GOMODCACHE="$T/mc1"
  mkdir -p "$GOMODCACHE/cache/download/gopkg.in/yaml.v3/@v" "$GOMODCACHE/cache/download/gopkg.in/check.v1/@v" "$T/mc-empty"
  cp "$seedfrom"/gopkg.in/yaml.v3/@v/v3.0.1.{info,mod,zip,ziphash} "$GOMODCACHE/cache/download/gopkg.in/yaml.v3/@v/"
  cp "$seedfrom"/gopkg.in/check.v1/@v/v0.0.0-20161208181325-20d25e280405.{info,mod} "$GOMODCACHE/cache/download/gopkg.in/check.v1/@v/"
  zl="gopkg.in/yaml.v3 v3.0.1 $(cat "$seedfrom/gopkg.in/yaml.v3/@v/v3.0.1.ziphash")"
  realmod() { mkdir -p "$1"; printf 'module example.com/job\n\ngo 1.22\n\nrequire gopkg.in/yaml.v3 v3.0.1\n' > "$1/go.mod"
    printf 'package main\n\nimport (\n\t"fmt"\n\n\t"gopkg.in/yaml.v3"\n)\n\nfunc main() { b, _ := yaml.Marshal(1); fmt.Print(string(b)) }\n' > "$1/main.go"; }
  # vendored, then an EMPTY cache: go build passes on its own; the run must too
  realmod "$T/rv"; cd "$T/rv" || exit 1
  GOPROXY=off GOFLAGS=-mod=mod "$REALGO" mod download >/dev/null 2>&1; echo "$zl" >> go.sum; GOPROXY=off "$REALGO" mod vendor >/dev/null 2>&1
  if [ -f vendor/modules.txt ]; then
    OUT=$(GOMODCACHE="$T/mc-empty" bash "$S" --wait 5 -- go build -o "$T/rv.bin" . 2>&1); RC=$?
    [ "$RC" = 0 ] && [ -s "$T/rv.bin" ] && ok "real go: vendored, empty cache: not 69, the job builds" || bad "real go: vendored, empty cache (rc $RC; $OUT)"
  else bad "real go: go mod vendor made no vendor/modules.txt (setup)"; fi
  # no go.sum: the run passes and makes none
  realmod "$T/rn"; cd "$T/rn" || exit 1; b=$(treesum)
  runit
  [ "$RC" = 0 ] && [ ! -e go.sum ] && [ "$(treesum)" = "$b" ] && ok "real go: no go.sum: the preflight makes none, tree byte-identical" \
    || bad "real go: no go.sum (rc $RC; go.sum $([ -e go.sum ] && echo "MADE, $(wc -l < go.sum) lines" || echo absent); $OUT)"
  # the zip hash only: the job's go build fails on its own (missing go.sum entry), the tree stays as it was
  realmod "$T/rz"; cd "$T/rz" || exit 1; echo "$zl" > go.sum; b=$(treesum)
  OUT=$(bash "$S" --wait 5 -- go build -o "$T/rz.bin" . 2>&1); RC=$?
  if [ "$RC" = 1 ] && grep -q 'missing go.sum entry' <<<"$OUT" && [ "$(treesum)" = "$b" ]; then
    ok "real go: zip-hash-only go.sum: the job reports the missing entry (rc 1, not 69), tree byte-identical"
  else bad "real go: zip-hash-only go.sum (rc $RC; tree $([ "$(treesum)" = "$b" ] && echo same || echo "CHANGED, $(wc -l < go.sum) lines"); $OUT)"; fi
  cd "$T/cwd" || exit 1
else
  echo "SKIP: real-go rows (no real go binary or no seed modules in this host's cache: go=${REALGO:-none} cache=${REALMC:-none})"
fi

echo "test-heavy-run-preflight-host: $pass passed, $fail failed"
[ "$fail" = 0 ]
