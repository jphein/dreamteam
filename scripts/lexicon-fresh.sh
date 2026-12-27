#!/usr/bin/env bash
# dreamteam — keep this host's lexicon CLI built from the lexicon source the host already has (Flow 65d4a886 and
# 91713ec1, 12-26: one host's lexicon was a 12-12 build, schema 5, against catalog schema 6, so /projects showed no
# tool chips). config-pull.sh runs it after its own line, so every host on that timer gets it.
#
# One pass: fingerprint the source (go.mod, go.sum and every non-test .go file under <src>/go); rebuild when there is
# no binary, the fingerprint moved since the last good build, or the installed binary's schema disagrees with the
# catalog. A rebuild writes a new file beside the binary (nothing is written into the source tree, which may be a
# synced tree), proves its schema against the catalog, keeps the old binary as <bin>.prev and only then renames the
# new one in. A failed build or a refused new binary leaves the old binary byte for byte. Then `lexicon validate` runs
# in the source tree; its rc is the line's verdict.
#
# Line (docs/CHECKS.md):
#   CHECK lexicon-fresh[-<host>] ok   · <rebuilt (why)|current> at <fp>, schema ok, validate ok · after each config-pull, owner Sen
#   CHECK …                     fail · no lexicon source at … | <why>; no go toolchain | <why>; go build failed … |
#                                      <why>; the new build does not match the catalog schema … | … validate rc N: <last line>
# A desktop that does no heavy work marks itself with ~/.config/dreamteam/no-heavy-work (or LEXICON_FRESH_NO_BUILD=1):
# nothing is built there, and a stale or missing binary is a warn line (heavy work runs on the lane hosts).
# Source: LEXICON_SRC, else the synced ~/Projects/lexicon.realm.watch, else a plain git clone at ~/srv/wt/lexicon.realm.watch
# (a lane host whose ~/Projects carries no lexicon, 12-27). Only that clone is pulled here,
# fast-forward only, under the lock; a synced tree is never touched by git. A pull that fails builds from what the
# clone holds and turns an ok line into warn (… validate ok; the clone's pull failed (rc N), built from what it holds).
# Go: LEXICON_GO, else go on PATH, else mise (on PATH, then ~/.local/bin/mise: the user timer's PATH has no ~/.local/bin,
# two lane hosts 12-27), else /usr/local/go/bin/go or /snap/bin/go.
# Environment: LEXICON_FRESH_NO_BUILD, XDG_CONFIG_HOME, LEXICON_SRC, LEXICON_BIN (default ~/.local/bin/lexicon),
#   LEXICON_GO (a go binary; when set it is the only one tried), XDG_STATE_HOME. Nothing here reads a secret.
# State: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/lexicon-fresh/{built-from,refused,build.log,lock}. A build whose
# schema the catalog refused is not retried until the source or the catalog moves (refused = fingerprint + catalog).
# A pass killed mid-build removes its temp file (trap), and the next pass removes any left by a harder kill.
# Exit: 0 line published (any status) · 1 line not published · 75 another run holds the lock.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
CLONE="$HOME/srv/wt/lexicon.realm.watch"; pull=""
if [ -n "${LEXICON_SRC:-}" ]; then SRC=$LEXICON_SRC
elif [ -f "$HOME/Projects/lexicon.realm.watch/go/go.mod" ]; then SRC="$HOME/Projects/lexicon.realm.watch"
elif [ -d "$CLONE/.git" ] && [ ! -L "$CLONE" ]; then SRC=$CLONE; pull=1
else SRC="$HOME/Projects/lexicon.realm.watch"
fi
BIN="${LEXICON_BIN:-$HOME/.local/bin/lexicon}"
ST="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/lexicon-fresh"
CHECK="$(check_name lexicon-fresh)"
OWNER="after each config-pull, owner Sen"
CAT=catalog/projects.yaml
say() { check_line "$CHECK" "$1" "$2" "$OWNER"; exit $?; }
short() { printf '%s' "${1/#$HOME/\~}"; }

mkdir -p -- "$ST" 2>/dev/null && [ -d "$ST" ] && [ ! -L "$ST" ] || say fail "no state dir $(short "$ST")"
exec 9>> "$ST/lock" || say fail "cannot open the lock"
flock -n 9 || { echo "lexicon-fresh: another run holds the lock; nothing done" >&2; exit 75; }

pullnote=""
if [ -n "$pull" ]; then
  GIT_TERMINAL_PROMPT=0 timeout 60 git -C "$SRC" pull -q --ff-only >/dev/null 2>&1 9>&- \
    || pullnote="; the clone's pull failed (rc $?), built from what it holds"
fi

[ -f "$SRC/go/go.mod" ] || say fail "no lexicon source at $(short "$SRC")/go"
[ -f "$SRC/$CAT" ] || say fail "no catalog at $(short "$SRC")/$CAT"

fp=$(cd "$SRC/go" && find . -type f \( -name go.mod -o -name go.sum -o \( -name '*.go' ! -name '*_test.go' \) \) -print0 \
       | LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -c1-12) || say fail "cannot read the source"
schema_ok() { (cd "$SRC" && "$1" schema --catalog "$CAT") >/dev/null 2>&1; }

why=""
if [ ! -x "$BIN" ]; then why="no binary"
elif [ "$(cat "$ST/built-from" 2>/dev/null)" != "$fp" ]; then why="source changed"
elif ! schema_ok "$BIN"; then why="schema mismatch"
fi

state="current"
nobuild="${LEXICON_FRESH_NO_BUILD:-}"; [ -e "${XDG_CONFIG_HOME:-$HOME/.config}/dreamteam/no-heavy-work" ] && nobuild=1
if [ -n "$why" ] && [ "$nobuild" = 1 ]; then   # a desktop: heavy work (builds included) runs on the lane hosts only
  say warn "$why; this host builds nothing (no-heavy-work): copy a lane host's build by hand"
fi
if [ -n "$why" ]; then
  if [ -n "${LEXICON_GO:-}" ]; then GO=$LEXICON_GO
  else GO=$(command -v go 2>/dev/null || { command -v mise >/dev/null 2>&1 && mise which go 2>/dev/null; } \
      || { [ -x "$HOME/.local/bin/mise" ] && "$HOME/.local/bin/mise" which go 2>/dev/null; } || true)
    [ -n "$GO" ] || for c in /usr/local/go/bin/go /snap/bin/go; do [ -x "$c" ] && { GO=$c; break; }; done
  fi
  [ -n "${GO:-}" ] && [ -x "$GO" ] || say fail "$why; no go toolchain to build with"
  mkdir -p -- "$(dirname "$BIN")" || say fail "$why; cannot make $(short "$(dirname "$BIN")")"
  rm -f -- "$BIN".new.??????   # a pass killed mid-build left its temp file (we hold the lock: none is live)
  key="$fp $(sha256sum < "$SRC/$CAT" | cut -c1-12)"
  if [ "$(cat "$ST/refused" 2>/dev/null)" = "$key" ]; then
    say fail "$why; the build of $fp was refused against this catalog before, the old binary kept (no rebuild until the source or the catalog moves)"
  fi
  new=$(mktemp "$BIN.new.XXXXXX") || say fail "$why; cannot create a temp file beside $(short "$BIN")"
  trap 'rm -f -- "$new"' EXIT; trap 'rm -f -- "$new"; exit 143' TERM INT HUP
  if ! (cd "$SRC/go" && GOFLAGS=-mod=readonly "$GO" build -trimpath -o "$new" ./cmd/lexicon) > "$ST/build.log" 2>&1; then
    rm -f -- "$new"; say fail "$why; go build failed (log $(short "$ST")/build.log), the old binary kept"
  fi
  chmod 0755 "$new"
  if ! schema_ok "$new"; then
    rm -f -- "$new"; printf '%s\n' "$key" > "$ST/refused"; say fail "$why; the new build does not match the catalog schema, the old binary kept"
  fi
  if [ -e "$BIN" ]; then cp -p -- "$BIN" "$BIN.prev" || { rm -f -- "$new"; say fail "$why; cannot keep the old binary as .prev"; }; fi
  mv -f -- "$new" "$BIN" || { rm -f -- "$new"; say fail "$why; cannot install the new binary"; }
  printf '%s\n' "$fp" > "$ST/built-from"; rm -f -- "$ST/refused"
  state="rebuilt ($why)"
fi

v=$(cd "$SRC" && "$BIN" validate 2>&1); rc=$?
if [ "$rc" = 0 ] && [ -n "$pullnote" ]; then say warn "$state at $fp, schema ok, validate ok$pullnote"; fi
if [ "$rc" = 0 ]; then say ok "$state at $fp, schema ok, validate ok"; fi
say fail "$state at $fp; validate rc $rc: $(printf '%s\n' "$v" | tail -n 1 | tr -cd '[:print:]' | cut -c1-140)"
