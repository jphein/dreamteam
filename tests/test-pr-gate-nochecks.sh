#!/usr/bin/env bash
# Tests for the NO CHECKS verdict of pr-gate.sh (friction row 2026-12-15 16:49): on a head with no check runs the line
# said "gate on the local suite + review" and named no way through, so the caller had to know pr-merge.sh --gated-sha.
# The line now names that command for this very PR. A fake `gh` serves the PR and its check runs through the real jq
# with the filter the script sends; the last part runs the named command itself, as a dry run, against the same fake.
# No network, nothing is merged.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="${GATE_SCRIPT:-$ROOT/scripts/pr-gate.sh}"
t=$(mktemp -d "${TMPDIR:-/tmp}/prgnc.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/check-runs"*) f=$T/checks.json ;;
  *"/compare/main...$HEAD"*) cat "$T/files"; exit 0 ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf 'sen-stamp: %s' "$HEAD" | base64 -w0; echo; exit 0 ;;
  *"--jq .changed_files"*) echo 1; exit 0 ;;
  *"--jq .head.sha"*) echo "$HEAD"; exit 0 ;;
  *"/pulls/7"*"(.draft|tostring)"*) f=$T/pr.json ;;
  *"/pulls/7"*) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD"; exit 0 ;;
  *) echo "fake: unexpected call: $*" >&2; exit 9 ;;
esac
while [ $# -gt 0 ]; do [ "$1" = --jq ] && { jq -r "$2" < "$f"; exit; }; shift; done
exit 9
FAKE
chmod +x "$t/gh"
printf '{"head":{"sha":"%s"},"draft":false,"state":"open"}\n' "$HEAD" > "$t/pr.json"
printf 'src/app.py\n' > "$t/files"
export T="$t" HEAD DREAMTEAM_GH="$t/gh"
checks(){ printf '{"check_runs":[%s]}\n' "$1" > "$t/checks.json"; }
run(){ : > "$t/calls"; out=$(bash "$G" o/r 7 2>"$t/err"); rc=$?; err=$(cat "$t/err"); }

checks ""; run
[ "$rc" = 4 ] && ok "no check runs: the exit code is still 4" || bad "exit code [$rc] out=$out"
line=$(grep '^NO CHECKS on abc1234d ' <<<"$out")
[ "$(grep -c . <<<"$out")" = 1 ] && [ -n "$line" ] && ok "the verdict is one line and still starts with NO CHECKS and the short sha" || bad "line [$out]"
grep -qF -- "pr-merge.sh --gated-sha $HEAD o/r 7" <<<"$line" && ok "it names pr-merge.sh --gated-sha with the full head sha, the repo and the PR" || bad "no way through named [$line]"
grep -qF "after a local gate" <<<"$line" && ok "it says the command comes after a local gate" || bad "no local gate named [$line]"
grep -qF -- "--gate-rc 0 --suite" <<<"$line" && ok "it names the flags a PR on sensitive paths also needs" || bad "no suite flags [$line]"
[ -n "$out" ] && [ "$err" = "$out" ] && ok "stderr carries the same line, so a piped run shows it" || bad "stderr [$err]"

# the named command is one pr-merge.sh accepts: run it, with --dry-run, against the same fake
cmd=$(grep -oE "[^ ]*/pr-merge\.sh --gated-sha [0-9a-f]+ [^ ]+ [0-9]+" <<<"$line")
read -r -a argv <<<"$cmd"
if [ "${#argv[@]}" = 5 ] && [ -f "${argv[0]}" ]; then
  : > "$t/calls"; mout=$(bash "${argv[0]}" --dry-run "${argv[@]:1}" 2>&1); mrc=$?
  [ "$mrc" = 0 ] && grep -qF "gate skipped: caller already cleared ${HEAD:0:8}" <<<"$mout" && ! grep -q -- "-X PUT" "$t/calls" \
    && ok "the named command passes pr-merge.sh's gate as a dry run, and nothing is merged" || bad "named command [$mrc] $mout"
else bad "the named command is not a script that exists with four arguments [$cmd]"; fi

# only external review apps answered: they are not counted, so it is the same verdict with the same way through
checks '{"name":"CodeRabbit","conclusion":null,"status":"queued"}'; run
[ "$rc" = 4 ] && grep -qF -- "--gated-sha $HEAD o/r 7" <<<"$out" && ok "only ignored checks: exit 4 with the same way through" || bad "ignored only [$rc] $out"

# controls: a verdict made from real checks never points past them
checks '{"name":"unit","conclusion":"success","status":"completed"}'; run
[ "$rc" = 0 ] && ! grep -qF -- --gated-sha <<<"$out$err" && ok "control: a green PR names no --gated-sha" || bad "green [$rc] $out"
checks '{"name":"unit","conclusion":"failure","status":"completed"}'; run
[ "$rc" = 1 ] && ! grep -qF -- --gated-sha <<<"$out$err" && ok "control: a red PR names no --gated-sha" || bad "red [$rc] $out"
checks '{"name":"unit","conclusion":null,"status":"in_progress"}'; run
[ "$rc" = 1 ] && ! grep -qF -- --gated-sha <<<"$out$err" && ok "control: a running check names no --gated-sha" || bad "running [$rc] $out"

echo; [ "$fails" = 0 ] && echo "test-pr-gate-nochecks: all passed" || echo "test-pr-gate-nochecks: $fails failed"
[ "$fails" = 0 ]
