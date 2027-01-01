#!/usr/bin/env bash
# scripts/heavy-run.sh TOOLCHAIN PATH and the compiler preflight (friction 85ea0b0): a gate job started over ssh or as a
# detached unit got the login-less PATH (no ~/.cargo/bin, no mise shims), so a Rust job built nothing and compared two
# empty outputs, and a Go job died with "no go".
# Covers: every job run on this host (heavy, --small, detached) finds cargo and go when they are installed in the user's
# toolchain dirs (~/.local/bin, the mise shims, ~/.cargo/bin; HEAVY_RUN_TOOLPATH overrides, empty turns it off), which are
# APPENDED to PATH, so a tool the caller's PATH already resolves keeps resolving to the same binary. A job that runs
# cargo, rustc or go (in its CMD words, or on a non-comment line of a job script it names) and whose compiler is on no
# PATH is refused before it takes a ticket: 69, one line naming the compiler, CMD not run. A job that runs no compiler
# (a test suite) runs as before with no toolchain at all; a compiler named only in a comment is not a run. A job's own
# exit 127 is its status. --expect-artifact: a job that exits 0 with a named path missing or empty is 65.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-tools.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HEAVY_RUN_QPOLL_MIN=1   # a test seam: the 30 s floor between queue looks is test-heavy-run-admit.sh's; here looks stay quick
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_TOOLPATH
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG="$T/no-config.json"
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide
export HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS=""
# The caller's PATH: the system dirs only, the way a non-interactive ssh shell or a user unit gets it, with every dir
# that holds a cargo or go on this host left out (the suite runs on hosts that have them, wherever they are)
base="$T/dfshim"; IFS=: read -r -a sys <<< "/usr/local/bin:/usr/bin:/bin"
for d in "${sys[@]}"; do [ -x "$d/cargo" ] || [ -x "$d/go" ] || [ -x "$d/rustc" ] || base="$base:$d"; done
export PATH="$base"
command -v cargo >/dev/null 2>&1 || command -v go >/dev/null 2>&1 && { echo "FAIL: the base PATH still finds a compiler"; exit 1; }
# the user's toolchain dirs, as installed on a lane host: cargo in ~/.cargo/bin, go behind a mise shim
tools() {   # (re)make the fake toolchain: tools cargo go | tools none
  rm -rf -- "$HOME/.cargo" "$HOME/.local"
  mkdir -p "$HOME/.cargo/bin" "$HOME/.local/share/mise/shims" "$HOME/.local/bin"
  local t
  for t in "$@"; do case $t in
    cargo) printf '#!/bin/sh\necho "cargo-stub $*"\n' > "$HOME/.cargo/bin/cargo"; chmod +x "$HOME/.cargo/bin/cargo" ;;
    go) printf '#!/bin/sh\necho "go-stub $*"\n' > "$HOME/.local/share/mise/shims/go"; chmod +x "$HOME/.local/share/mise/shims/go" ;;
  esac; done
}
# a build job like the ones that failed: the compiler builds into out/, and the job says what resolved
cat > "$T/build.sh" <<'EOF'
set -u
mkdir -p out
cargo build --release > out/cargo.txt 2>&1
go build ./... > out/go.txt 2>&1
type -P cargo > out/which-cargo; type -P go > out/which-go
EOF
runit() { rm -rf out "$T/ran"; OUT=$(bash "$S" --wait 5 "$@" 2>&1); RC=$?; }

# 1. a heavy job finds cargo in ~/.cargo/bin and go behind the mise shim, with the caller's PATH lacking both
tools cargo go
runit -- bash "$T/build.sh"
if [ "$RC" = 0 ] && grep -q '^cargo-stub build --release$' out/cargo.txt 2>/dev/null && grep -q '^go-stub build ./...$' out/go.txt 2>/dev/null; then
  ok "heavy job: cargo and go resolve from the user's toolchain dirs"
else bad "heavy job: cargo and go resolve (rc $RC; cargo: $(cat out/cargo.txt 2>/dev/null); go: $(cat out/go.txt 2>/dev/null); $OUT)"; fi

# 2. the same as --small (this host is not a gate host here)
runit --small -- bash "$T/build.sh"
[ "$RC" = 0 ] && grep -q '^cargo-stub' out/cargo.txt 2>/dev/null && grep -q '^go-stub' out/go.txt 2>/dev/null \
  && ok "--small job: cargo and go resolve" || bad "--small job: cargo and go resolve (rc $RC; $OUT)"

# 3. a detached run: the unit gets the caller's PATH only, and still finds both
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
rm -rf out; HEAVY_RUN_SYSTEMD_RUN="$T/sb/systemd-run" bash "$S" --detach "$T/det.log" --wait 5 -- bash "$T/build.sh" 2>/dev/null
grep -q '^heavy-run: exit 0 at' "$T/det.log" 2>/dev/null && grep -q '^cargo-stub' out/cargo.txt 2>/dev/null && grep -q '^go-stub' out/go.txt 2>/dev/null \
  && ok "detached job: cargo and go resolve in the unit" || bad "detached job: cargo and go resolve ($(tail -3 "$T/det.log" 2>/dev/null | tr '\n' '|'))"

# 4. appended, never first: a cargo the caller's PATH already finds is the one the job runs
mkdir -p "$T/sys"; printf '#!/bin/sh\necho "system-cargo $*"\n' > "$T/sys/cargo"; chmod +x "$T/sys/cargo"
PATH="$T/sys:$PATH" runit -- bash "$T/build.sh"
[ "$RC" = 0 ] && grep -q '^system-cargo build' out/cargo.txt 2>/dev/null && [ "$(cat out/which-cargo)" = "$T/sys/cargo" ] \
  && ok "the caller's own cargo still wins (the toolchain dirs are appended)" || bad "caller's cargo shadowed (rc $RC; $(cat out/cargo.txt 2>/dev/null))"

# 5. no cargo anywhere: a cargo job is refused, 69, the line names cargo, CMD never runs, nothing left in the queue
tools go
runit -- bash -c "touch '$T/ran'; cargo build"
if [ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q 'runs cargo' <<<"$OUT" && grep -q 'CMD not run' <<<"$OUT" && [ -z "$(ls -A "$T/lock.queue" 2>/dev/null)" ]; then
  ok "missing cargo: 69, said, CMD not run, no ticket left"
else bad "missing cargo (rc $RC, ran=$([ -e "$T/ran" ] && echo yes || echo no); $OUT)"; fi

# 6. no go: a go job named in a job script is refused the same; and as CMD words
tools cargo
printf 'set -u\ntouch %q\ngo test ./...\n' "$T/ran" > "$T/gojob.sh"
runit -- bash "$T/gojob.sh"
[ "$RC" = 69 ] && [ ! -e "$T/ran" ] && grep -q 'runs go' <<<"$OUT" && ok "missing go (job script): 69, CMD not run" || bad "missing go, job script (rc $RC; $OUT)"
runit --small -- go vet ./...
[ "$RC" = 69 ] && grep -q 'runs go' <<<"$OUT" && ok "missing go (CMD words, --small): 69" || bad "missing go, CMD words (rc $RC; $OUT)"

# 7. a job that runs no compiler runs as before with no toolchain at all, and one that names cargo only in a comment too
tools none
printf 'set -u\n# was: cargo build; go test ./...\ntouch %q\n' "$T/ran" > "$T/suite.sh"
runit -- bash "$T/suite.sh"
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "a job with no compiler runs (a compiler in a comment is not a run)" || bad "non-build job (rc $RC; $OUT)"
runit --small -- bash -c "echo hello; touch '$T/ran'"
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "a --small job with no compiler runs" || bad "--small non-build job (rc $RC; $OUT)"

# 8. HEAVY_RUN_TOOLPATH names the dirs; empty adds none, so a cargo job with cargo only in ~/.cargo/bin is refused
tools cargo go
HEAVY_RUN_TOOLPATH="" runit -- bash "$T/build.sh"
[ "$RC" = 69 ] && ok "HEAVY_RUN_TOOLPATH empty: no toolchain dirs added (69)" || bad "HEAVY_RUN_TOOLPATH empty (rc $RC; $OUT)"
mkdir -p "$T/elsewhere"; mv "$HOME/.cargo/bin/cargo" "$T/elsewhere/cargo"
HEAVY_RUN_TOOLPATH="$T/elsewhere:$HOME/.local/share/mise/shims" runit -- bash "$T/build.sh"
[ "$RC" = 0 ] && grep -q '^cargo-stub' out/cargo.txt 2>/dev/null && ok "HEAVY_RUN_TOOLPATH: its dirs are the ones added" || bad "HEAVY_RUN_TOOLPATH dirs (rc $RC; $OUT)"

# 10. a job's own 127 (command not found) is its status, never 0: heavy, --small and detached
runit -- bash -c 'no-such-tool-anywhere'
[ "$RC" = 127 ] && ok "heavy job exiting 127: the run is 127" || bad "heavy job exiting 127 (rc $RC)"
runit --small -- bash -c 'exit 127'
[ "$RC" = 127 ] && ok "--small job exiting 127: the run is 127" || bad "--small job exiting 127 (rc $RC)"
rm -f "$T/det127.log"; HEAVY_RUN_SYSTEMD_RUN="$T/sb/systemd-run" bash "$S" --detach "$T/det127.log" --wait 5 -- bash -c 'exit 127' 2>/dev/null
grep -q '^heavy-run: exit 127 at' "$T/det127.log" 2>/dev/null && ok "detached job exiting 127: its log ends exit 127" || bad "detached 127 ($(tail -1 "$T/det127.log" 2>/dev/null))"

# 11. --expect-artifact PATH (repeatable; relative to the job's cwd, or absolute): a job that exits 0 with a named path
# missing or 0 bytes is 65, one line per such path; a nonzero job keeps its own status; without the flag nothing changes
tools none
art() { rm -rf out; OUT=$(bash "$S" --wait 5 "$@" 2>&1); RC=$?; }
art --expect-artifact out/bin -- bash -c 'true'
[ "$RC" = 65 ] && grep -qx 'heavy-run: artifact missing: out/bin' <<<"$OUT" && ok "artifact missing: 65 and the line" || bad "artifact missing (rc $RC; $OUT)"
art --expect-artifact out/bin -- bash -c 'mkdir -p out; : > out/bin'
[ "$RC" = 65 ] && grep -qx 'heavy-run: artifact empty: out/bin' <<<"$OUT" && ok "artifact empty: 65 and the line" || bad "artifact empty (rc $RC; $OUT)"
art --expect-artifact out/bin -- bash -c 'mkdir -p out; echo x > out/bin'
[ "$RC" = 0 ] && ! grep -q 'artifact' <<<"$OUT" && ok "artifact present: the job's 0, nothing said" || bad "artifact present (rc $RC; $OUT)"
art --expect-artifact out/bin -- bash -c 'exit 3'
[ "$RC" = 3 ] && ! grep -q 'artifact' <<<"$OUT" && ok "nonzero job with a missing artifact: the job's own 3 wins" || bad "nonzero job (rc $RC; $OUT)"
art --expect-artifact out/a --expect-artifact out/b --expect-artifact "$T/abs-art" -- bash -c "mkdir -p out; echo x > out/a; : > out/b"
if [ "$RC" = 65 ] && ! grep -q 'out/a' <<<"$OUT" && grep -qx 'heavy-run: artifact empty: out/b' <<<"$OUT" && grep -qx "heavy-run: artifact missing: $T/abs-art" <<<"$OUT"; then
  ok "several paths: one line per bad path (relative and absolute), a good one unnamed"
else bad "several paths (rc $RC; $OUT)"; fi
art --small --expect-artifact out/bin -- bash -c 'true'
[ "$RC" = 65 ] && ok "--small keeps --expect-artifact" || bad "--small artifact (rc $RC; $OUT)"
rm -rf out; rm -f "$T/det-art.log"; HEAVY_RUN_SYSTEMD_RUN="$T/sb/systemd-run" bash "$S" --detach "$T/det-art.log" --expect-artifact out/bin --wait 5 -- bash -c 'true' 2>/dev/null
grep -q '^heavy-run: exit 65 at' "$T/det-art.log" 2>/dev/null && grep -q 'artifact missing: out/bin' "$T/det-art.log" && ok "a detached run keeps --expect-artifact" || bad "detached artifact ($(tail -2 "$T/det-art.log" 2>/dev/null | tr '\n' '|'))"
# --host (this host by its own name: the run line is built as for a far host, then run here without ssh), in --dir
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}; mkdir -p "$T/hostdir"
rm -rf "$T/hostdir/out"; OUT=$(bash "$S" --host "$ME" --dir "$T/hostdir" --wait 5 --expect-artifact out/bin -- bash -c 'mkdir -p out; : > out/bin' 2>&1); RC=$?
[ "$RC" = 65 ] && grep -q 'artifact empty: out/bin' <<<"$OUT" && ok "a --host run carries --expect-artifact (relative to DIR)" || bad "--host artifact (rc $RC; $OUT)"
OUT=$(bash "$S" --wait 5 --expect-artifact "" -- true 2>&1); RC=$?
[ "$RC" = 22 ] && ok "an empty --expect-artifact is a usage error" || bad "empty --expect-artifact (rc $RC)"
art -- bash -c 'true'
[ "$RC" = 0 ] && ok "no --expect-artifact: a job that builds nothing is still the job's own 0" || bad "no flag (rc $RC)"

# 12. a compiler behind a mise shim must resolve: a shim with no version set for its tool exits nonzero ("No version is
#     set for shim"), and type -P alone found it, so the job ran and printed the error while the run said 0. Now the
#     preflight asks the shim for its version and refuses with 69, naming the shim; a shim that resolves runs as before;
#     a real binary (not a shim) is not asked, as before.
noshim() {   # a mise shim for $1 that names no version, as mise prints it
  printf '#!/bin/sh\necho "mise ERROR No version is set for shim: %s" >&2\nexit 1\n' "$1" > "$HOME/.local/share/mise/shims/$1"
  chmod +x "$HOME/.local/share/mise/shims/$1"
}
tools cargo; noshim go
runit -- bash "$T/build.sh"
if [ "$RC" = 69 ] && grep -q 'mise shim' <<<"$OUT" && grep -q 'no version' <<<"$OUT" && grep -q 'CMD not run' <<<"$OUT" && [ ! -e out ]; then
  ok "a go job whose go is a mise shim with no version: 69, the line names the shim, CMD never runs"
else bad "unresolved go shim (rc $RC; $OUT)"; fi
runit --small -- go version
[ "$RC" = 69 ] && grep -q 'mise shim' <<<"$OUT" && ok "the same as CMD words with --small" || bad "unresolved go shim, CMD words (rc $RC; $OUT)"
# a shim reached through a symlink to the mise binary, as mise installs them (the shim's own name is not 'go' there)
tools cargo; mkdir -p "$HOME/.local/bin"; printf '#!/bin/sh\necho "mise ERROR No version is set for shim: $(basename "$0")" >&2\nexit 1\n' > "$HOME/.local/bin/mise"
chmod +x "$HOME/.local/bin/mise"; mkdir -p "$T/lshims"; ln -sf "$HOME/.local/bin/mise" "$T/lshims/go"
HEAVY_RUN_TOOLPATH="$T/lshims:$HOME/.cargo/bin" runit -- bash "$T/build.sh"
[ "$RC" = 69 ] && grep -q 'mise shim' <<<"$OUT" && [ ! -e out ] && ok "a symlinked shim (-> mise) with no version: 69" || bad "symlinked unresolved shim (rc $RC; $OUT)"
rm -rf "$T/lshims"
# a shim that resolves runs the job as before (case 1 covers it too); a real binary that fails --version is not asked
tools cargo go
printf '#!/bin/sh\n[ "$1" = --version ] && exit 3\necho "cargo-stub $*"\n' > "$HOME/.cargo/bin/cargo"; chmod +x "$HOME/.cargo/bin/cargo"
runit -- bash "$T/build.sh"
[ "$RC" = 0 ] && grep -q '^cargo-stub build --release$' out/cargo.txt 2>/dev/null && grep -q '^go-stub build ./...$' out/go.txt 2>/dev/null \
  && ok "a resolving shim and a real binary run as before (the binary is not asked for its version)" || bad "resolving shim / real binary (rc $RC; $OUT)"

# 9. --probe runs no job and asks for no compiler
tools none
bash "$S" --probe > /dev/null 2>&1; [ $? = 0 ] && ok "--probe unaffected" || bad "--probe unaffected"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
