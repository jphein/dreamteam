#!/usr/bin/env bash
# dreamteam tests — scripts/lane-workdir.sh (Flow 6d0bc531): a lane's per-run working state (gate comments, PR bodies,
# ship stages, bundles) lives in ${XDG_STATE_HOME:-~/.local/state}/lane-work/<lane>/<task>/, never in a Syncthing'd
# tree, where every rewrite is copied to every other host.
#
# Pins: the path printed and made (0700, lane dir too), XDG_STATE_HOME honoured, a relative XDG_STATE_HOME refused;
# names refused (empty, '..', a slash, a leading dot, a space, upper case, 65 characters) with nothing made; a result
# under a synced root refused: a folder from the Syncthing config (both config places, a '~/' folder path), and the
# built-in roots ~/Projects and ~/.claude when there is no config; a symlink in the path into a synced root refused;
# a second call is idempotent; an existing dir wider than 0700 or not a plain dir is refused, never chmodded; a garbage config falls back to the built-in roots with one stderr note.
# --check PATH...: 0 when no path is under a synced root, 22 naming the first that is (a path that does not exist yet
# is judged by its nearest existing parent); no path is 22.
#
# Hermetic: HOME, XDG_STATE_HOME and XDG_CONFIG_HOME under a mktemp dir. SUT seam: LANE_WORKDIR_SH.
set -uo pipefail
umask 022   # hermetic: fixture dirs are 0755 whatever the caller's umask (0002 would make them group-writable)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUT="${LANE_WORKDIR_SH:-$ROOT/scripts/lane-workdir.sh}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
export HOME="$TMP/home"
mkdir -p "$HOME"
unset XDG_STATE_HOME XDG_CONFIG_HOME LANE_WORKDIR_SYNCTHING_CONFIG

PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
run() { "$SUT" "$@" >"$TMP/out" 2>"$TMP/err"; }
mode() { stat -c %a "$1" 2>/dev/null; }
fresh() { chmod -R u+rwx "$HOME" "$TMP/wide" 2>/dev/null; unset LANE_WORKDIR_TEST_PYVER; rm -rf "$HOME" "$TMP/xdg" "$TMP/cfg" "$TMP/base" "$TMP/shared" "$TMP/wide"; mkdir -p "$HOME"
  unset XDG_STATE_HOME XDG_CONFIG_HOME LANE_WORKDIR_SYNCTHING_CONFIG LANE_WORKDIR_TEST_MODE LANE_WORKDIR_HOLD_AFTER_WALK; }
stcfg() { # stcfg <config.xml path> <folder path>...: a Syncthing config naming these folders
  local f="$1"; shift; mkdir -p "$(dirname "$f")"
  { echo '<configuration version="37">'; for p in "$@"; do echo "  <folder id=\"x$RANDOM\" path=\"$p\" type=\"sendreceive\"></folder>"; done; echo '</configuration>'; } >"$f"
}

echo "== the work dir"
fresh; run lane-a task-1; rc=$?; W="$HOME/.local/state/lane-work/lane-a/task-1"
[ "$rc" = 0 ] && [ "$(cat "$TMP/out")" = "$W" ] && [ -d "$W" ] && ok "prints and makes ~/.local/state/lane-work/<lane>/<task>" || bad "default (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
[ "$(mode "$W")" = 700 ] && [ "$(mode "$HOME/.local/state/lane-work/lane-a")" = 700 ] && ok "the task and lane dirs are 0700" || bad "modes $(mode "$W") $(mode "$HOME/.local/state/lane-work/lane-a")"
run lane-a task-1; rc=$?; [ "$rc" = 0 ] && [ "$(cat "$TMP/out")" = "$W" ] && ok "a second call is idempotent" || bad "second call (rc=$rc)" "$(cat "$TMP/err")"
# round 1 (3): a dir that already exists is never chmodded: wider than 0700 (or another owner's) is refused
fresh; mkdir -p "$HOME/.local/state/lane-work/lane-a"; chmod 700 "$HOME/.local/state/lane-work"; chmod 755 "$HOME/.local/state/lane-work/lane-a"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ "$(mode "$HOME/.local/state/lane-work/lane-a")" = 755 ] && [ ! -e "$HOME/.local/state/lane-work/lane-a/task-1" ] && ok "a pre-existing lane dir at 0755: 22, its mode left as it was, nothing made below it" || bad "wide existing dir (rc=$rc, mode $(mode "$HOME/.local/state/lane-work/lane-a"))" "$(cat "$TMP/out" "$TMP/err")"
fresh; mkdir -p "$HOME/.local/state/lane-work/lane-a"; chmod 700 "$HOME/.local/state/lane-work" "$HOME/.local/state/lane-work/lane-a"; : > "$HOME/.local/state/lane-work/lane-a/task-1"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ -f "$HOME/.local/state/lane-work/lane-a/task-1" ] && ok "a regular file where the task dir goes: 22" || bad "file as task (rc=$rc)" "$(cat "$TMP/err")"
fresh; export XDG_STATE_HOME="$TMP/xdg"; run lane-a task-1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$TMP/out")" = "$TMP/xdg/lane-work/lane-a/task-1" ] && ok "XDG_STATE_HOME is honoured" || bad "xdg (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
fresh; export XDG_STATE_HOME="rel/state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/rel" ] && [ ! -e rel ] && ok "a relative XDG_STATE_HOME: 22, nothing made" || bad "relative xdg (rc=$rc)" "$(cat "$TMP/err")"

# round 2 (1): the state dir itself must be ours and not group- or world-writable (0755 is fine)
fresh; mkdir -p "$TMP/wide"; chmod 777 "$TMP/wide"; export XDG_STATE_HOME="$TMP/wide"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$TMP/wide/lane-work" ] && ok "a world-writable state dir: 22, nothing made in it" || bad "wide state dir (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
fresh; mkdir -p "$TMP/wide"; chmod 755 "$TMP/wide"; export XDG_STATE_HOME="$TMP/wide"; run lane-a task-1; rc=$?
[ "$rc" = 0 ] && ok "control: a 0755 state dir is fine" || bad "0755 state dir (rc=$rc)" "$(cat "$TMP/err")"
# round 2 (1): the returned path must be the very dir that was walked (st_dev + st_ino), not just the same string:
# lane-work renamed away and a replacement hierarchy put at its name after the walk (seam: LANE_WORKDIR_HOLD_AFTER_WALK)
fresh; export LANE_WORKDIR_TEST_MODE=1 LANE_WORKDIR_HOLD_AFTER_WALK="$TMP/go"; rm -f "$TMP/go" "$TMP/go.waiting"
"$SUT" lane-a task-1 >"$TMP/out" 2>"$TMP/err" & sp=$!
for _ in $(seq 1 100); do [ -e "$TMP/go.waiting" ] && break; sleep 0.05; done
L="$HOME/.local/state/lane-work"; mv "$L" "$L.orig" 2>/dev/null; mkdir -p "$L/lane-a/task-1"; chmod 700 "$L" "$L/lane-a" "$L/lane-a/task-1"
: > "$TMP/go"; wait "$sp"; rc=$?
[ "$rc" = 22 ] && ok "lane-work swapped for a replacement after the walk: 22 (dir identity, not the path string)" || bad "swap after walk (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"

# round 3 (4): the umask 022 pin stays; a caller umask of 0002 with a MISSING state dir still makes it 0700, and an
# EXISTING 0775 state dir is refused by design (group-writable)
fresh; ( umask 0002; "$SUT" lane-a task-1 >"$TMP/out" 2>"$TMP/err" ); rc=$?
[ "$rc" = 0 ] && [ "$(mode "$HOME/.local/state")" = 700 ] && [ "$(mode "$HOME/.local/state/lane-work/lane-a/task-1")" = 700 ] &&
  ok "umask 0002, no state dir yet: made, 0700 all the way" || bad "umask 0002 (rc=$rc, state $(mode "$HOME/.local/state"))" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/.local/state"; chmod 775 "$HOME/.local/state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && ok "an existing 0775 state dir: 22 by design" || bad "0775 state dir (rc=$rc)" "$(cat "$TMP/err")"

echo "== names"
fresh
for n in '' '..' '.' 'a/b' '.hidden' 'two words' 'Upper' "$(printf 'a%.0s' $(seq 65))" '-dash'; do
  run "$n" task-1; r1=$?; run lane-a "$n"; r2=$?
  [ "$r1" = 22 ] && [ "$r2" = 22 ] || { bad "name [$n]: rc $r1/$r2" "$(cat "$TMP/err")"; continue; }
done
[ ! -e "$HOME/.local/state/lane-work" ] && ok "bad lane or task names (empty, '..', '.', a slash, a leading dot or dash, a space, upper case, 65 chars): 22, nothing made" || bad "a bad name made $(find "$HOME/.local/state/lane-work" | head -3)"
run lane-a; rc=$?; [ "$rc" = 22 ] && ok "one argument: 22" || bad "one arg (rc=$rc)"
run lane-a task-1 extra; rc=$?; [ "$rc" = 22 ] && ok "three arguments: 22" || bad "three args (rc=$rc)"

echo "== synced roots"
fresh; export XDG_STATE_HOME="$HOME/Projects/state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && grep -q 'synced' "$TMP/err" && [ ! -e "$HOME/Projects/state/lane-work" ] && ok "no config: a result under ~/Projects is refused (22), nothing made" || bad "projects root (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
fresh; export XDG_STATE_HOME="$HOME/.claude/state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.claude/state/lane-work" ] && ok "no config: a result under ~/.claude is refused (22)" || bad "claude root (rc=$rc)" "$(cat "$TMP/err")"
fresh; stcfg "$HOME/.config/syncthing/config.xml" "~/Sync"; export XDG_STATE_HOME="$HOME/Sync/state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/Sync/state/lane-work" ] && ok "a '~/' folder of the Syncthing config in ~/.config is a synced root (22)" || bad "config ~/Sync (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
fresh; mkdir -p "$TMP/xdg"; stcfg "$TMP/xdg/syncthing/config.xml" "$TMP/xdg"; export XDG_STATE_HOME="$TMP/xdg"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && ok "a folder of the Syncthing config in XDG_STATE_HOME/syncthing is a synced root (22)" || bad "config in state (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
fresh; stcfg "$HOME/.config/syncthing/config.xml" "$TMP/elsewhere"; run lane-a task-1; rc=$?
[ "$rc" = 0 ] && ok "control: a config whose folders are elsewhere leaves ~/.local/state allowed" || bad "config control (rc=$rc)" "$(cat "$TMP/err")"
fresh; stcfg "$HOME/.config/syncthing/config.xml" "$TMP/elsewhere"; export XDG_STATE_HOME="$HOME/Projects/state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && ok "the built-in ~/Projects root holds even when the config does not name it" || bad "built-in with config (rc=$rc)"
# round 1 (4): a config that exists but cannot be used fails CLOSED; only a missing default config falls back (one line)
fresh; mkdir -p "$HOME/.config/syncthing"; printf '<configuration><folder path=' >"$HOME/.config/syncthing/config.xml"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && grep -q 'config.xml' "$TMP/err" && [ ! -e "$HOME/.local/state/lane-work" ] && ok "a default config that does not parse: 22, named, nothing made" || bad "garbage config (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/.config/syncthing"; printf '<other><folder path="%s"/></other>\n' "$TMP/elsewhere" >"$HOME/.config/syncthing/config.xml"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && ok "a config with an unexpected XML root counts as unparseable: 22" || bad "wrong root (rc=$rc)" "$(cat "$TMP/err")"
fresh; export LANE_WORKDIR_SYNCTHING_CONFIG="$TMP/cfg/none.xml"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && grep -q 'none.xml' "$TMP/err" && [ ! -e "$HOME/.local/state/lane-work" ] && ok "an explicit config override that is missing: 22, named" || bad "override missing (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$TMP/cfg"; printf 'not xml' >"$TMP/cfg/bad.xml"; export LANE_WORKDIR_SYNCTHING_CONFIG="$TMP/cfg/bad.xml"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && ok "an explicit config override that does not parse: 22" || bad "override garbage (rc=$rc)" "$(cat "$TMP/err")"
fresh; stcfg "$TMP/cfg/ok.xml" "$HOME/.local/state"; export LANE_WORKDIR_SYNCTHING_CONFIG="$TMP/cfg/ok.xml"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && ok "an explicit config override is read (its folder is a synced root)" || bad "override read (rc=$rc)" "$(cat "$TMP/err")"
# round 2 (4): a folder entry that cannot be interpreted is refused, named, never dropped
for fx in '<folder id="nopath"></folder>' '<folder id="empty" path=""></folder>' '<folder id="rel" path="rel/dir"></folder>' '<folder id="tuser" path="~nosuchuser9q/x"></folder>'; do
  fresh; mkdir -p "$HOME/.config/syncthing"; printf '<configuration>%s</configuration>\n' "$fx" >"$HOME/.config/syncthing/config.xml"; run lane-a task-1; rc=$?
  id=$(printf '%s' "$fx" | sed 's/.*id="\([a-z]*\)".*/\1/')
  [ "$rc" = 22 ] && grep -q "$id" "$TMP/err" && [ ! -e "$HOME/.local/state/lane-work" ] && ok "a folder entry ($id) the parser cannot interpret: 22, named" || bad "folder $id (rc=$rc)" "$(cat "$TMP/err")"
done
# round 2 (5): a config that cannot be stat'ed (unreadable parent) is not "no config"; an empty override is not unset
fresh; stcfg "$HOME/.config/syncthing/config.xml" "$TMP/elsewhere"; chmod 000 "$HOME/.config/syncthing"; run lane-a task-1; rc=$?; chmod 700 "$HOME/.config/syncthing"
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && ok "a default config behind an unreadable dir: 22, not 'no config'" || bad "unreadable parent (rc=$rc)" "$(cat "$TMP/err")"
fresh; export LANE_WORKDIR_SYNCTHING_CONFIG=""; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && ok "an empty LANE_WORKDIR_SYNCTHING_CONFIG: 22" || bad "empty override (rc=$rc)" "$(cat "$TMP/err")"
fresh; run lane-a task-1; rc=$?
[ "$rc" = 0 ] && [ "$(grep -c 'no Syncthing config' "$TMP/err")" = 1 ] && ok "no config at all: allowed, with exactly one warning line" || bad "no config (rc=$rc)" "$(cat "$TMP/err")"
# round 6 (2): a dangling default config is not "no config": the config itself a dangling symlink, or a dangling
# symlink on the way to it (both default places), each 22 with no dir made, said; a broken link is never read as absent
fresh; mkdir -p "$HOME/.config/syncthing"; ln -s "$TMP/gone-cfg.xml" "$HOME/.config/syncthing/config.xml"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && grep -q 'dangling' "$TMP/err" && ok "a dangling default config.xml symlink: 22, said, no dir made" || bad "dangling config (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/.config"; ln -s "$TMP/gone-dir" "$HOME/.config/syncthing"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && grep -q 'dangling' "$TMP/err" && ok "a dangling ancestor of the default config (~/.config/syncthing): 22, said, no dir made" || bad "dangling ancestor (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/.local/state"; ln -s "$TMP/gone-dir" "$HOME/.local/state/syncthing"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/.local/state/lane-work" ] && grep -q 'dangling' "$TMP/err" && ok "a dangling ancestor of the state-dir config: 22, said, no dir made" || bad "dangling state ancestor (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/.config/real"; ln -s "$HOME/.config/real" "$HOME/.config/syncthing"; run lane-a task-1; rc=$?
[ "$rc" = 0 ] && [ "$(grep -c 'no Syncthing config' "$TMP/err")" = 1 ] && ok "control: a live symlinked config dir with no config.xml in it is 'no config' (0, one warning)" || bad "live link control (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/Projects/x" "$HOME/.local/state"; ln -s "$HOME/Projects/x" "$HOME/.local/state/lane-work"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/Projects/x/lane-a" ] && ok "a symlink in the path into ~/Projects is refused (22), nothing made through it" || bad "symlink (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
# round 1 (1): symlinks are resolved BEFORE '..' is applied: link/.. lands where the filesystem says, not where the text says
fresh; mkdir -p "$TMP/base" "$HOME/Projects/sub"; ln -s "$HOME/Projects/sub" "$TMP/base/link"; export XDG_STATE_HOME="$TMP/base/link/../state"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ ! -e "$HOME/Projects/state" ] && [ ! -e "$TMP/base/state" ] && ok "XDG_STATE_HOME=<link into ~/Projects>/../state: 22, nothing made" || bad "link/.. create (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
# round 1 (2): the work dir must resolve inside the state dir: a symlinked lane-work or lane dir is refused, synced or not
fresh; mkdir -p "$TMP/shared" "$HOME/.local/state"; chmod 700 "$TMP/shared"; ln -s "$TMP/shared" "$HOME/.local/state/lane-work"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ -z "$(ls -A "$TMP/shared")" ] && ok "lane-work a symlink to a dir outside the state dir (not synced): 22, nothing made there" || bad "lane-work escape (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
fresh; mkdir -p "$TMP/shared" "$HOME/.local/state/lane-work"; chmod 700 "$HOME/.local/state/lane-work" "$TMP/shared"; ln -s "$TMP/shared" "$HOME/.local/state/lane-work/lane-a"; run lane-a task-1; rc=$?
[ "$rc" = 22 ] && [ -z "$(ls -A "$TMP/shared")" ] && ok "a lane dir that is a symlink out of the state dir: 22, nothing made there" || bad "lane escape (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"

# round 3 (1): an XDG value that is not absolute is refused (22) the same way everywhere: never a config location
# silently dropped, never --check accepting what creation refuses
fresh; stcfg "$TMP/rel/relcfg/syncthing/config.xml" "$HOME/.local/state"; ( cd "$TMP/rel" && XDG_CONFIG_HOME=relcfg "$SUT" lane-a task-1 >"$TMP/out" 2>"$TMP/err" ); rc=$?
[ "$rc" = 22 ] && grep -q XDG_CONFIG_HOME "$TMP/err" && [ ! -e "$HOME/.local/state/lane-work" ] && ok "a relative XDG_CONFIG_HOME: 22 on creation, named" || bad "relative XDG_CONFIG_HOME create (rc=$rc)" "$(cat "$TMP/out" "$TMP/err")"
( cd "$TMP/rel" && XDG_CONFIG_HOME=relcfg "$SUT" --check "$TMP/elsewhere/x" >"$TMP/out" 2>"$TMP/err" ); rc=$?
[ "$rc" = 22 ] && grep -q XDG_CONFIG_HOME "$TMP/err" && ok "a relative XDG_CONFIG_HOME: 22 on --check" || bad "relative XDG_CONFIG_HOME check (rc=$rc)" "$(cat "$TMP/err")"
rm -rf "$TMP/rel"
fresh; XDG_STATE_HOME=rel/state "$SUT" --check "$TMP/elsewhere/x" >"$TMP/out" 2>"$TMP/err"; rc=$?
[ "$rc" = 22 ] && grep -q XDG_STATE_HOME "$TMP/err" && ok "a relative XDG_STATE_HOME: 22 on --check too (creation refuses it)" || bad "relative XDG_STATE_HOME check (rc=$rc)" "$(cat "$TMP/err")"
# round 3 (2): resolution is strict but for a missing tail: an unreadable dir or a loop on the way refuses, for a
# configured root and for a candidate alike
fresh; mkdir -p "$HOME/hidden" "$HOME/public-sync"; ln -s "$HOME/public-sync" "$HOME/hidden/link"; stcfg "$HOME/.config/syncthing/config.xml" "$HOME/hidden/link"; chmod 000 "$HOME/hidden"
run --check "$HOME/public-sync/x"; rc=$?; chmod 700 "$HOME/hidden"
[ "$rc" = 22 ] && ok "a configured root behind an unsearchable dir (hidden/link -> public-sync): --check public-sync/x is 22" || bad "unresolvable root (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/hidden" "$HOME/public-sync"; ln -s "$HOME/public-sync" "$HOME/hidden/link"; stcfg "$HOME/.config/syncthing/config.xml" "$HOME/public-sync"; chmod 000 "$HOME/hidden"
run --check "$HOME/hidden/link/x"; rc=$?; chmod 700 "$HOME/hidden"
[ "$rc" = 22 ] && ok "a candidate behind an unsearchable dir (hidden/link/x, link -> a synced root): 22" || bad "unresolvable candidate (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/loop"; ln -s "$HOME/loop/b" "$HOME/loop/a"; ln -s "$HOME/loop/a" "$HOME/loop/b"
run --check "$HOME/loop/a/x"; rc=$?
[ "$rc" = 22 ] && ok "a candidate through a symlink loop: 22" || bad "loop (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/x"; ln -s "$HOME/Projects/new" "$HOME/x/link"
run --check "$HOME/x/link/body.md"; rc=$?
[ "$rc" = 22 ] && ok "a candidate through a dangling symlink into ~/Projects: 22" || bad "dangling (rc=$rc)" "$(cat "$TMP/err")"
fresh; mkdir -p "$HOME/ok"; run --check "$HOME/ok/not/yet/made.md"; rc=$?
[ "$rc" = 0 ] && ok "control: a missing tail under an ordinary dir is fine (0)" || bad "missing tail (rc=$rc)" "$(cat "$TMP/err")"
run --check "$HOME/ok/missing/../../Projects/x"; rc=$?
[ "$rc" = 22 ] && ok "a '..' after a missing name: 22 (it cannot be resolved)" || bad "dotdot after missing (rc=$rc)" "$(cat "$TMP/err")"

# round 4 (1): strict resolution needs Python 3.10+: an older one is refused (22, said), never a traceback
# (seam, test mode: LANE_WORKDIR_TEST_PYVER)
fresh; LANE_WORKDIR_TEST_MODE=1 LANE_WORKDIR_TEST_PYVER=3.9 "$SUT" lane-a task-1 >"$TMP/out" 2>"$TMP/err"; rc=$?
[ "$rc" = 22 ] && grep -q 'needs Python 3.10' "$TMP/err" && ! grep -q Traceback "$TMP/err" && [ ! -e "$HOME/.local/state/lane-work" ] && ok "Python 3.9 (stubbed): 22, 'needs Python 3.10+', nothing made" || bad "py 3.9 (rc=$rc)" "$(cat "$TMP/err")"
LANE_WORKDIR_TEST_MODE=1 LANE_WORKDIR_TEST_PYVER=3.9 "$SUT" --check "$TMP/elsewhere/x" >"$TMP/out" 2>"$TMP/err"; rc=$?
[ "$rc" = 22 ] && grep -q 'needs Python 3.10' "$TMP/err" && ok "Python 3.9 (stubbed): --check 22 too" || bad "py 3.9 check (rc=$rc)" "$(cat "$TMP/err")"
# round 5 (2): the shell wrapper refuses a python3 older than 3.10 before it loads the module (a Python too old to
# parse it gets the same clean 22): a stub python3 that fails the version probe
fresh; mkdir -p "$TMP/fakepy"; printf '#!/bin/sh\nexit 1\n' >"$TMP/fakepy/python3"; chmod +x "$TMP/fakepy/python3"
PATH="$TMP/fakepy:$PATH" "$SUT" lane-a task-1 >"$TMP/out" 2>"$TMP/err"; rc=$?
[ "$rc" = 22 ] && grep -q 'needs Python 3.10' "$TMP/err" && ok "the wrapper: a python3 that fails the version probe is 22, said, before the module loads" || bad "wrapper py check (rc=$rc)" "$(cat "$TMP/err")"
rm -rf "$TMP/fakepy"
# round 4 (2): both XDG vars are validated whatever config is used: a relative XDG_CONFIG_HOME with an explicit override
fresh; stcfg "$TMP/cfg/ok.xml" "$TMP/elsewhere"; export LANE_WORKDIR_SYNCTHING_CONFIG="$TMP/cfg/ok.xml"
XDG_CONFIG_HOME=relcfg "$SUT" lane-a task-1 >"$TMP/out" 2>"$TMP/err"; rc=$?
[ "$rc" = 22 ] && grep -q XDG_CONFIG_HOME "$TMP/err" && ok "a relative XDG_CONFIG_HOME with an explicit override: 22 on creation" || bad "rel config + override create (rc=$rc)" "$(cat "$TMP/err")"
XDG_CONFIG_HOME=relcfg "$SUT" --check "$TMP/elsewhere2/x" >"$TMP/out" 2>"$TMP/err"; rc=$?
[ "$rc" = 22 ] && grep -q XDG_CONFIG_HOME "$TMP/err" && ok "a relative XDG_CONFIG_HOME with an explicit override: 22 on --check" || bad "rel config + override check (rc=$rc)" "$(cat "$TMP/err")"
# round 4 (3): --check resolves the state dir as strictly as creation: a dangling XDG_STATE_HOME is 22, with or without
# an override
fresh; ln -s "$TMP/no-such-state" "$TMP/dangling-state"; export XDG_STATE_HOME="$TMP/dangling-state"
run --check "$TMP/elsewhere/x"; rc=$?
[ "$rc" = 22 ] && ok "a dangling XDG_STATE_HOME: --check 22 (no override)" || bad "dangling state check (rc=$rc)" "$(cat "$TMP/err")"
stcfg "$TMP/cfg/ok.xml" "$TMP/elsewhere3"; export LANE_WORKDIR_SYNCTHING_CONFIG="$TMP/cfg/ok.xml"; run --check "$TMP/elsewhere/x"; rc=$?
[ "$rc" = 22 ] && ok "a dangling XDG_STATE_HOME: --check 22 (with an override)" || bad "dangling state check override (rc=$rc)" "$(cat "$TMP/err")"
rm -f "$TMP/dangling-state"

echo "== --check"
fresh; mkdir -p "$TMP/other"
run --check "$TMP/other/body.txt"; rc=$?; [ "$rc" = 0 ] && ok "--check: a path outside every synced root is 0" || bad "check other (rc=$rc)" "$(cat "$TMP/err")"
run --check "$TMP/other/a" "$HOME/Projects/p/scratch/pr-body.md"; rc=$?
[ "$rc" = 22 ] && grep -q 'Projects/p/scratch/pr-body.md' "$TMP/err" && ok "--check: a path under ~/Projects (not there yet) is 22, named" || bad "check projects (rc=$rc)" "$(cat "$TMP/err")"
run --check; rc=$?; [ "$rc" = 22 ] && ok "--check with no path: 22" || bad "check none (rc=$rc)"
mkdir -p "$TMP/base" "$HOME/Projects/sub"; ln -sfn "$HOME/Projects/sub" "$TMP/base/link"
run --check "$TMP/base/link/../pr-body.md"; rc=$?
[ "$rc" = 22 ] && ok "--check <link into ~/Projects>/../pr-body.md: 22 (resolved through the link)" || bad "check link/.. (rc=$rc)" "$(cat "$TMP/err")"

echo
echo "lane-workdir: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
