#!/usr/bin/env bash
# dreamteam — verb-json.sh <verb> <script> [ARG...]: the --json form of an interface verb (issue 199, Flow 2194b16b).
#
# pr-gate.sh, pr-merge.sh and cascade.sh each hand a run whose FIRST argument is --json to this script (one line
# after their shebang). It runs the verb once with the remaining arguments, its stdout and stderr captured apart, and
# prints ONE JSON object on stdout (docs/verb-json.md):
#
#   {"schema": "dreamteam.verb/v1", "verb": "pr-gate", "args": ["o/r", "12"], "exit": 1, "result": "not_green",
#    "ok": false, "dry_run": false, "stdout": ["NOT GREEN: …"], "stderr": ["NOT GREEN: …"]}
#
#   result   the verb's documented exit code as a word (the table below), "exit_<N>" for any other code
#   ok       exit == 0
#   dry_run  --dry-run was among the arguments
#   stdout, stderr   the verb's lines, as it printed them (one trailing newline dropped); never parsed for the verdict
#
# THE EXIT STATUS IS THE VERB'S OWN, so a caller that reads only $? gets the same verdict as without --json. Nothing
# goes to stderr unless this wrapper itself fails: exit 3 (no jq, no temp dir, an unknown verb) with one line saying why.
# The inner run carries DREAMTEAM_VERB_JSON=1, so a second --json reaches the verb as an ordinary argument (a usage
# error), never a second wrapper.
set -uo pipefail

verb=${1-}; script=${2-}
[ $# -ge 2 ] || { echo "verb-json: usage: verb-json.sh <verb> <script> [ARG...]" >&2; exit 3; }
shift 2
command -v jq >/dev/null 2>&1 || { echo "verb-json: needs jq on PATH: the verb did not run" >&2; exit 3; }

# each verb's EXIT CODES section, as words
result_of() { # result_of <verb> <exit> <dry 0|1>
  case "$1:$2" in
    pr-gate:0) echo green ;;
    pr-gate:1) echo not_green ;;
    pr-gate:3) echo unreadable ;;
    pr-gate:4) echo no_checks ;;
    pr-merge:0) [ "$3" = 1 ] && echo would_merge || echo merged ;;
    pr-merge:1) echo gate_refused ;;
    pr-merge:3) echo unreadable_or_rejected ;;
    pr-merge:4) echo no_stamp ;;
    pr-merge:22) echo base_refused ;;
    cascade:0) echo merged_all ;;
    cascade:1) echo needs_rebase ;;
    cascade:3) echo stopped ;;
    *:2) echo usage ;;
    *) echo "exit_$2" ;;
  esac
}
case "$verb" in pr-gate|pr-merge|cascade) ;; *) echo "verb-json: unknown verb '${verb:0:40}': the verb did not run" >&2; exit 3 ;; esac

d=$(mktemp -d "${TMPDIR:-/tmp}/verb-json.XXXXXX") || { echo "verb-json: cannot make a temp dir: the verb did not run" >&2; exit 3; }
trap 'rm -rf -- "$d"' EXIT
DREAMTEAM_VERB_JSON=1 bash "$script" "$@" > "$d/out" 2> "$d/err" < /dev/null; rc=$?
dry=0; for a in "$@"; do [ "$a" = --dry-run ] && dry=1; done
jq -n --arg verb "$verb" --argjson exit "$rc" --arg result "$(result_of "$verb" "$rc" "$dry")" --argjson dry "$dry" \
  --rawfile out "$d/out" --rawfile err "$d/err" '
  def lines: if . == "" then [] else (sub("\n$"; "") | split("\n")) end;
  {schema: "dreamteam.verb/v1", verb: $verb, args: $ARGS.positional, exit: $exit, result: $result, ok: ($exit == 0),
   dry_run: ($dry == 1), stdout: ($out | lines), stderr: ($err | lines)}' --args -- "$@" \
  || { echo "verb-json: jq could not build the object (the verb exited $rc)" >&2; exit 3; }
exit "$rc"
