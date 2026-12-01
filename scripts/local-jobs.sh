#!/usr/bin/env bash
# dreamteam — local-jobs.sh: the MECHANICAL jobs the local lane carries (Flow row 4159452b; the lane: local-model.sh).
#
#   local-jobs.sh [--stats] digest-briefing <briefing.md>      ≤3 plain sentences on a morning briefing → stdout
#   local-jobs.sh [--stats] digest-audit     < suite output     ≤3 plain sentences naming the failing suites → stdout
#   local-jobs.sh [--stats] commit-stub      < a diff           a conventional-commit stub, under the DRAFT header
#   local-jobs.sh [--stats] triage "<question>" < a list        the input lines the model names, under the DRAFT header
#
# The law (SKILL.md, "Local-Model Lane"): what the lane writes is a DRAFT. A digest is marked as such where it lands;
# a commit stub or a triage list starts with a header naming the oracle (Fable/Opus) that must read it before anything
# is committed. Nothing here commits, writes a repo file or decides: the caller does, after the oracle.
# triage never invents: only lines that were IN the input are printed, so a model that hallucinates a path cannot send
# an agent to read it. An answer naming nothing from the list is "unavailable" (3): the caller reads everything, as before.
#
# Exit: 0 output on stdout · 3 the lane is unavailable or answered nothing usable (the caller goes on without; NOTHING
# on stdout) · 22 bad argument. --stats: one line on stderr per job:
#   job=<name> backend=… model=… served_by=… tok_s=… prompt_tokens=… completion_tokens=… claude_tokens_replaced=… seconds=…
# where claude_tokens_replaced = prompt + completion tokens: what the same call would have cost on the cloud lane.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
LM="${DREAMTEAM_LOCAL_MODEL_SH:-$ROOT/scripts/local-model.sh}"
STATS=0; [ "${1:-}" = --stats ] && { STATS=1; shift; }
JOB="${1:-}"; [ -n "$JOB" ] || { echo "usage: local-jobs.sh [--stats] digest-briefing <file> | digest-audit | commit-stub | triage <question>" >&2; exit 22; }
shift
HEADER="# DRAFT by the local lane (%s): not a judgement; oracle before commit (SKILL.md, verification law)"
# scratch (xreview #313 r1): the prompt and the answer live in a 0700 directory of our own under $XDG_RUNTIME_DIR (the
# user's private tmpfs), never /tmp or /var/tmp (RAM on these hosts, world-readable by name); without a runtime dir,
# under the user's cache. Removed in the EXIT trap.
scratch_dir() {
  local base="${XDG_RUNTIME_DIR:-}"
  { [ -n "$base" ] && [ -d "$base" ] && [ -O "$base" ]; } || { base="${XDG_CACHE_HOME:-$HOME/.cache}/dreamteam/run"; mkdir -p -m 700 "$base" 2>/dev/null || return 1; }
  mktemp -d "$base/dreamteam-lj.XXXXXX"
}
T=$(scratch_dir) || exit 3; trap 'rm -rf "$T"' EXIT

ask() {  # ask <system> <prompt on stdin> → $T/out (the answer), $T/stats (the lane's JSON stats line: always asked for,
         # so the DRAFT header can name the model that served; printed as the job= line only under --stats); rc 3 when nothing came
  bash "$LM" --stats --system "$1" < "$T/in" > "$T/out" 2> "$T/err"; local rc=$?
  grep '^{' "$T/err" | tail -n 1 > "$T/stats"
  [ "$rc" -eq 0 ] && [ -s "$T/out" ] && grep -q '[^[:space:]]' "$T/out" || return 3
}
served() { jq -r '.served_by // .model // "?"' "$T/stats" 2>/dev/null || echo "?"; }
report() {  # report <job>: the measured line, when --stats
  [ "$STATS" -eq 1 ] && [ -s "$T/stats" ] || return 0
  jq -r --arg j "$1" '"job=\($j) backend=\(.backend) model=\(.model) served_by=\(.served_by) tok_s=\(.tok_s) prompt_tokens=\(.prompt_tokens) completion_tokens=\(.completion_tokens) claude_tokens_replaced=\(.prompt_tokens + .completion_tokens) seconds=\(.seconds)"' "$T/stats" >&2
}

case "$JOB" in
  digest-briefing)
    f="${1:-}"; [ -n "$f" ] && [ -f "$f" ] || { echo "local-jobs.sh: digest-briefing needs an existing briefing file" >&2; exit 22; }
    cp "$f" "$T/in"
    ask "You summarize a status briefing for its reader. Answer in at most 3 plain sentences, no markdown, no headings, no list. State only facts that are in the input; if the input is empty or has nothing to say, answer with one sentence saying so. Never add advice or speculation." || exit 3
    report digest-briefing; cat "$T/out"; exit 0 ;;
  digest-audit)
    cat > "$T/in"
    ask "You summarize the output of a test run. Answer in at most 3 plain sentences, no markdown. Name each failing suite and, in a few words, what its first FAIL line says. State only facts that are in the input. Never guess at causes." || exit 3
    report digest-audit; cat "$T/out"; exit 0 ;;
  commit-stub)
    cat > "$T/in"
    ask "You draft a git commit message for the diff given. Line 1: a conventional-commit subject (type(scope): what), at most 72 characters, imperative. Then an empty line, then at most 3 short bullet lines naming what changed and why, from the diff only. No markdown headings, no prose beyond that, no claims about tests or results." || exit 3
    report commit-stub; printf "$HEADER\n" "$(served)"; cat "$T/out"; exit 0 ;;
  triage)
    q="${1:-}"; [ -n "$q" ] || { echo "local-jobs.sh: triage needs a question" >&2; exit 22; }
    cat > "$T/list"; grep -v '^[[:space:]]*$' "$T/list" > "$T/names"; [ -s "$T/names" ] || { echo "local-jobs.sh: triage needs a list on stdin" >&2; exit 22; }
    { printf 'Question: %s\n\nCandidates, one per line:\n' "$q"; cat "$T/names"; } > "$T/in"
    ask "You pick, from a list of file or log names, the ones a person should read first to answer the question. Answer with those names only, one per line, exactly as written in the list, most relevant first, at most 10. Nothing else: no explanation, no names that are not in the list." || exit 3
    # only names that were IN the input, in the model's order, once each
    : > "$T/picked"
    while IFS= read -r l; do l="${l#"${l%%[![:space:]]*}"}"; l="${l%"${l##*[![:space:]]}"}"; l="${l#- }"; l="${l#* }"; [ -n "$l" ] || continue
      grep -qxF -- "$l" "$T/names" && ! grep -qxF -- "$l" "$T/picked" && printf '%s\n' "$l" >> "$T/picked"; done < "$T/out"
    [ -s "$T/picked" ] || exit 3
    report triage; printf "$HEADER\n" "$(served)"; cat "$T/picked"; exit 0 ;;
  *) echo "local-jobs.sh: unknown job '$JOB'" >&2; exit 22 ;;
esac
