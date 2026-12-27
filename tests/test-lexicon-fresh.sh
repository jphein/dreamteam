#!/usr/bin/env bash
# Hermetic test for scripts/lexicon-fresh.sh (Flow 65d4a886 / 91713ec1): a fake lexicon source tree, a fake go that
# writes a stub lexicon, a temp checks dir. Nothing touches ~/.local/bin or a real toolchain. Exit 0 = all pass.
# shellcheck disable=SC2016,SC2034  # chk evals its single-quoted condition later, where rc and old are read
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
S=$R/scripts/lexicon-fresh.sh
pass=0 fail=0
ok()  { pass=$((pass+1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL %s\n' "$1"; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
T=$(mktemp -d -p "${TMPDIR:-$HOME/.cache}"); trap 'rm -rf "$T"' EXIT
[ -f "$S" ] || { bad "script missing: $S"; echo "$pass ok, $fail fail"; exit 1; }

# fake go: "build -trimpath -o OUT ./cmd/lexicon" writes a stub lexicon to OUT; FAKE_GO_FAIL=1 fails the build
cat > "$T/go" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$PWD $*" >> "$FAKE_CALLS"
[ -n "${FAKE_GO_FAIL:-}" ] && { echo "fake go: build failed" >&2; exit 1; }
[ -n "${FAKE_GO_SLEEP:-}" ] && sleep "$FAKE_GO_SLEEP"
[ "$1" = build ] || exit 2
out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && { out=$2; shift; }; shift; done
[ -n "$out" ] || exit 2
printf '#!/usr/bin/env bash\n# stub %s\ncase $1 in schema) exit ${NEW_SCHEMA_RC:-0};; validate) [ "${STUB_VALIDATE_RC:-0}" = 0 ] || echo "1 error: recipe x names a missing vocabulary" >&2; exit ${STUB_VALIDATE_RC:-0};; esac; exit 2\n' "$(date +%s%N)" > "$out"
EOF
chmod +x "$T/go"
mksrc() {
  rm -rf "$T/src"; mkdir -p "$T/src/go/cmd/lexicon" "$T/src/catalog" "$T/src/vocabularies"
  printf 'module lexicon\n\ngo 1.26\n' > "$T/src/go/go.mod"
  printf 'package main\nfunc main() {}\n' > "$T/src/go/cmd/lexicon/main.go"
  printf 'package main\n' > "$T/src/go/cmd/lexicon/main_test.go"
  printf 'schema: 6\n' > "$T/src/catalog/projects.yaml"
}
fresh() { rm -rf "${T:?}/bin" "${T:?}/state" "${T:?}/checks"; : > "$T/calls"; mksrc; }
run() {
  env -u NEW_SCHEMA_RC XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$T/nocfg}" LEXICON_FRESH_NO_BUILD="${LEXICON_FRESH_NO_BUILD:-}" LEXICON_SRC="$T/src" LEXICON_BIN="$T/bin/lexicon" LEXICON_GO="${GO_OVERRIDE:-$T/go}" \
    XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=testhost FAKE_CALLS="$T/calls" \
    NEW_SCHEMA_RC="${NEW_SCHEMA_RC_FOR_BUILD:-0}" \
    bash "$S" > "$T/out" 2>&1
}
line() { cat "$T/checks/lexicon-fresh-testhost.line" 2>/dev/null; }
builds() { grep -c ' build ' "$T/calls"; }

# 1 no source: a fail line, no build
fresh; rm -rf "$T/src"; run; rc=$?
chk "no source: rc 0 and a fail line naming the missing source" '[ $rc = 0 ] && line | grep -q "^CHECK lexicon-fresh-testhost fail · no lexicon source"'
chk "no source: go is never called" '[ "$(builds)" = 0 ]'

# 2 a host with no binary: built from the source, installed, stamped, ok
fresh; touch "$T/marker"; run; rc=$?
chk "no binary: rc 0, built once from go/" '[ $rc = 0 ] && [ "$(builds)" = 1 ] && grep -q "^$T/src/go build -trimpath -o " "$T/calls"'
chk "no binary: the new binary is installed and executable" '[ -x "$T/bin/lexicon" ]'
chk "no binary: the line is ok and says rebuilt (no binary)" 'line | grep -q "^CHECK lexicon-fresh-testhost ok · rebuilt (no binary)"'
chk "the ok line says schema ok and validate ok" 'line | grep -q "schema ok, validate ok"'
chk "the build left nothing in the source tree" '[ -z "$(find "$T/src" -newer "$T/marker")" ]'
chk "no temp binary is left beside the installed one" '[ "$(find "$T/bin" -name "lexicon.new*" | wc -l)" = 0 ]'

# 3 nothing changed: no build, ok current
: > "$T/calls"; run; rc=$?
chk "unchanged: no build" '[ $rc = 0 ] && [ "$(builds)" = 0 ]'
chk "unchanged: the line is ok current" 'line | grep -q "^CHECK lexicon-fresh-testhost ok · current at "'

# 4 a non-test source change rebuilds and keeps the previous binary as .prev
old=$(cat "$T/bin/lexicon"); printf 'package main\nfunc main() { _ = 1 }\n' > "$T/src/go/cmd/lexicon/main.go"; : > "$T/calls"; run; rc=$?
chk "source changed: rebuilt once, line says so" '[ $rc = 0 ] && [ "$(builds)" = 1 ] && line | grep -q "ok · rebuilt (source changed)"'
chk "source changed: the previous binary is kept as lexicon.prev" '[ "$(cat "$T/bin/lexicon.prev")" = "$old" ]'
printf 'module lexicon\n\ngo 1.26\nrequire x v1\n' > "$T/src/go/go.mod"; : > "$T/calls"; run
chk "a go.mod change rebuilds" '[ "$(builds)" = 1 ]'

# 5 a _test.go change does not rebuild
printf 'package main\n// more\n' > "$T/src/go/cmd/lexicon/main_test.go"; : > "$T/calls"; run
chk "a _test.go change does not rebuild" '[ "$(builds)" = 0 ] && line | grep -q "ok · current"'

# 6 the installed binary's schema disagrees with the catalog: rebuild
sed -i 's/schema) exit \${NEW_SCHEMA_RC:-0}/schema) exit 1/' "$T/bin/lexicon"; : > "$T/calls"; run
chk "installed binary's schema stale: rebuilt (schema mismatch)" '[ "$(builds)" = 1 ] && line | grep -q "ok · rebuilt (schema mismatch)"'

# 7 a failed build keeps the old binary byte for byte, line fail, no stamp move
printf 'package main\nfunc main() { _ = 2 }\n' > "$T/src/go/cmd/lexicon/main.go"
cp "$T/bin/lexicon" "$T/keep"; : > "$T/calls"; FAKE_GO_FAIL=1 run; rc=$?
chk "build fails: rc 0, fail line names the build and the kept binary" '[ $rc = 0 ] && line | grep -q "fail · source changed; go build failed" && line | grep -q "old binary kept"'
chk "build fails: the old binary is unchanged" 'cmp -s "$T/keep" "$T/bin/lexicon"'
: > "$T/calls"; run
chk "after a failed build the next run builds again" '[ "$(builds)" = 1 ] && line | grep -q "ok · rebuilt (source changed)"'

# 8 the new build's schema disagrees with the catalog: refused, old binary kept
printf 'package main\nfunc main() { _ = 3 }\n' > "$T/src/go/cmd/lexicon/main.go"
cp "$T/bin/lexicon" "$T/keep"; NEW_SCHEMA_RC_FOR_BUILD=1 run
chk "new build's schema mismatch: fail, old binary kept" 'line | grep -q "fail · source changed; the new build does not match the catalog schema" && cmp -s "$T/keep" "$T/bin/lexicon"'

# 9 validate fails: the line is fail and carries the last validate line
fresh; STUB_VALIDATE_RC=1 run; rc=$?
chk "validate fails: rc 0, fail line with validate rc and its message" '[ $rc = 0 ] && line | grep -q "^CHECK lexicon-fresh-testhost fail · rebuilt (no binary) at [0-9a-f]*; validate rc 1: 1 error: recipe x"'

# 10 no toolchain: an explicit LEXICON_GO that is not executable is not replaced by a guess
fresh; GO_OVERRIDE=$T/nogo run; rc=$?
chk "no toolchain: fail line, nothing installed" '[ $rc = 0 ] && line | grep -q "fail · no binary; no go toolchain" && [ ! -e "$T/bin/lexicon" ]'

# 11 a second run while one holds the lock does nothing (75)
fresh; mkdir -p "$T/state/dreamteam/lexicon-fresh"; exec 8>> "$T/state/dreamteam/lexicon-fresh/lock"; flock -n 8
run; rc=$?; exec 8>&-
chk "lock held: exit 75, no build, no line" '[ $rc = 75 ] && [ "$(builds)" = 0 ] && [ ! -e "$T/checks/lexicon-fresh-testhost.line" ]'

# 12 config-pull runs it after its own line, with a time cap, its exit never config-pull's
chk "config-pull.sh calls lexicon-fresh.sh after clearing its stop trap, under timeout, and keeps its own rc" 'grep -Fxq "trap - TERM INT HUP" "$R/scripts/config-pull.sh" && grep -Fq "timeout \"\$left\" bash \"\$ROOT/scripts/lexicon-fresh.sh\" >/dev/null 2>&1 9>&- || true" "$R/scripts/config-pull.sh" && grep -Fxq "exit \"\$rc\"" "$R/scripts/config-pull.sh"'

# 13 a desktop marked no-heavy-work builds nothing: warn, go never called; a current binary there is still ok
fresh; mkdir -p "$T/cfg/dreamteam"; touch "$T/cfg/dreamteam/no-heavy-work"; XDG_CONFIG_HOME=$T/cfg run; rc=$?
chk "no-heavy-work marker, no binary: warn line, no build, nothing installed" '[ $rc = 0 ] && line | grep -q "^CHECK lexicon-fresh-testhost warn · no binary; this host builds nothing (no-heavy-work)" && [ "$(builds)" = 0 ] && [ ! -e "$T/bin/lexicon" ]'
fresh; run; : > "$T/calls"; XDG_CONFIG_HOME=$T/cfg run
chk "no-heavy-work marker, current binary: ok current, no build" '[ "$(builds)" = 0 ] && line | grep -q "ok · current at"'
fresh; LEXICON_FRESH_NO_BUILD=1 run
chk "LEXICON_FRESH_NO_BUILD=1 builds nothing either" '[ "$(builds)" = 0 ] && line | grep -q "warn · no binary; this host builds nothing"'

# 14 a build the catalog refused is not retried every pass; it is once the catalog moves
fresh; run; printf 'package main\nfunc main() { _ = 9 }\n' > "$T/src/go/cmd/lexicon/main.go"; : > "$T/calls"
NEW_SCHEMA_RC_FOR_BUILD=1 run; NEW_SCHEMA_RC_FOR_BUILD=1 run
chk "refused build: built once, the second pass says refused before, no rebuild" '[ "$(builds)" = 1 ] && line | grep -q "fail · source changed; the build of [0-9a-f]* was refused against this catalog before"'
printf 'schema: 6\n# moved\n' > "$T/src/catalog/projects.yaml"; : > "$T/calls"; run
chk "the catalog moved: built again and installed" '[ "$(builds)" = 1 ] && line | grep -q "ok · rebuilt (source changed)"'

# 15 a pass killed mid-build leaves no temp file; one left by a harder kill is removed by the next pass
fresh; run; printf 'package main\nfunc main() { _ = 10 }\n' > "$T/src/go/cmd/lexicon/main.go"
FAKE_GO_SLEEP=5 run & p=$!; sleep 1; pkill -TERM -P "$p" -f lexicon-fresh.sh; wait "$p" 2>/dev/null
chk "TERM mid-build: no lexicon.new.* left" '[ "$(find "$T/bin" -name "lexicon.new.*" | wc -l)" = 0 ]'
: > "$T/bin/lexicon.new.AbC123"; run
chk "a stale lexicon.new.* from a harder kill is removed by the next pass" '[ ! -e "$T/bin/lexicon.new.AbC123" ] && line | grep -q "ok · rebuilt"'

# 16 the user timer's PATH has no ~/.local/bin (two lane hosts 12-27: "no go toolchain" with mise there): mise in
# ~/.local/bin is still asked for go. PATH is a copy of /usr/bin and /bin without go or mise, so a real toolchain
# on the gate host cannot answer instead.
fresh; mkdir -p "$T/home/.local/bin" "$T/pbin"
for f in /usr/bin/* /bin/*; do case ${f##*/} in go|gofmt|mise) ;; *) [ -e "$T/pbin/${f##*/}" ] || ln -s "$f" "$T/pbin/${f##*/}" ;; esac; done
printf '#!/usr/bin/env bash\n[ "$1 $2" = "which go" ] && { echo %s; exit 0; }; exit 1\n' "$T/go" > "$T/home/.local/bin/mise"; chmod +x "$T/home/.local/bin/mise"
env -u LEXICON_GO -u NEW_SCHEMA_RC HOME="$T/home" PATH="$T/pbin" XDG_CONFIG_HOME="$T/nocfg" LEXICON_SRC="$T/src" LEXICON_BIN="$T/bin/lexicon" \
  XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=testhost FAKE_CALLS="$T/calls" \
  bash "$S" > "$T/out" 2>&1; rc=$?
chk "timer PATH without ~/.local/bin: ~/.local/bin/mise's go builds" '[ $rc = 0 ] && [ "$(builds)" = 1 ] && line | grep -q "ok · rebuilt (no binary)"'
mv "$T/home/.local/bin/mise" "$T/home/.local/bin/mise.off"; fresh
env -u LEXICON_GO -u NEW_SCHEMA_RC HOME="$T/home" PATH="$T/pbin" XDG_CONFIG_HOME="$T/nocfg" LEXICON_SRC="$T/src" LEXICON_BIN="$T/bin/lexicon" \
  XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=testhost FAKE_CALLS="$T/calls" \
  bash "$S" > "$T/out" 2>&1; rc=$?
[ -x /usr/local/go/bin/go ] || [ -x /snap/bin/go ] || chk "control: no go, no mise anywhere: no go toolchain" '[ $rc = 0 ] && [ "$(builds)" = 0 ] && line | grep -q "fail · no binary; no go toolchain"'

# 17 no ~/Projects source: a plain clone at ~/srv/wt/lexicon.realm.watch is pulled (fast-forward) and built
gq() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=t -c user.email=t "$@"; }
runh() { env -u LEXICON_SRC -u NEW_SCHEMA_RC HOME="$1" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/nocfg" LEXICON_BIN="$T/bin/lexicon" LEXICON_GO="$T/go" \
  XDG_STATE_HOME="$T/state" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=testhost FAKE_CALLS="$T/calls" bash "$S" > "$T/out" 2>&1; }
H=$T/h17; fresh; rm -rf "$H" "$T/up" "$T/origin.git"; mkdir -p "$H/srv/wt"
cp -r "$T/src" "$T/up"; gq -C "$T/up" init -q -b main && gq -C "$T/up" add -A && gq -C "$T/up" commit -q -m one
gq clone -q --bare "$T/up" "$T/origin.git"; gq clone -q "$T/origin.git" "$H/srv/wt/lexicon.realm.watch"
printf 'package main\nfunc main() { _ = 17 }\n' > "$T/up/go/cmd/lexicon/main.go"; gq -C "$T/up" commit -q -am two; gq -C "$T/up" push -q "$T/origin.git" main
runh "$H"; rc=$?
chk "clone source: pulled to origin's head, built, ok line" '[ $rc = 0 ] && grep -q "_ = 17" "$H/srv/wt/lexicon.realm.watch/go/cmd/lexicon/main.go" && [ "$(builds)" = 1 ] && line | grep -q "ok · rebuilt (no binary)"'
# 18 the clone's pull fails: built from what it holds, the line is warn and says so
fresh; gq -C "$H/srv/wt/lexicon.realm.watch" remote set-url origin "$T/no-such-origin.git"; runh "$H"; rc=$?
chk "clone pull fails: warn line names it, binary built" '[ $rc = 0 ] && [ -x "$T/bin/lexicon" ] && line | grep -q "warn · rebuilt (no binary) at [0-9a-f]*, schema ok, validate ok; the clone.s pull failed (rc [0-9]*), built from what it holds"'
# 19 a synced ~/Projects source wins over the clone, and the clone is never pulled
fresh; gq -C "$H/srv/wt/lexicon.realm.watch" remote set-url origin "$T/origin.git"; gq -C "$H/srv/wt/lexicon.realm.watch" reset -q --hard HEAD~1
mkdir -p "$H/Projects"; cp -r "$T/src" "$H/Projects/lexicon.realm.watch"; runh "$H"; rc=$?
chk "a ~/Projects source wins; the clone is not pulled" '[ $rc = 0 ] && line | grep -q "ok · rebuilt (no binary)" && ! grep -q "_ = 17" "$H/srv/wt/lexicon.realm.watch/go/cmd/lexicon/main.go" && grep -q "$H/Projects/lexicon.realm.watch/go " "$T/calls"'

echo "$pass ok, $fail fail"
[ "$fail" = 0 ]
