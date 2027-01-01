#!/usr/bin/env bash
# Tests for the NO CHECKS verdict of pr-gate.sh (friction row 2026-12-15 16:49): on a head with no check runs the line
# said "gate on the local suite + review" and named no way through, so the caller had to know pr-merge.sh --gated-sha.
# The line now names that command for this very PR, but only when the head holds no .github/workflows: a repo with CI
# whose checks are not there yet gets no way past them. A fake `gh` serves the PR and its check runs through the real jq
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
  *"/git/trees/$HEAD"*) f=$T/root.json ;;
  *"/git/trees/$DOTGH"*) f=$T/dotgithub.json ;;
  *"/compare/main...$HEAD"*) cat "$T/files"; exit 0 ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf '%s' "$SS" | base64 -w0; echo; exit 0 ;;
  *"--jq .changed_files"*) echo 1; exit 0 ;;
  *"--jq .head.sha"*) echo "$HEAD"; exit 0 ;;
  *"/pulls/7"*"(.draft|tostring)"*) f=$T/pr.json ;;
  *"/pulls/7"*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD"; exit 0 ;;
  *) echo "fake: unexpected call: $*" >&2; exit 9 ;;
esac
[ -f "$f" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
while [ $# -gt 0 ]; do [ "$1" = --jq ] && { jq -r "$2" < "$f"; exit; }; shift; done
exit 9
FAKE
chmod +x "$t/gh"
printf '{"head":{"sha":"%s"},"draft":false,"state":"open"}\n' "$HEAD" > "$t/pr.json"
printf 'src/app.py\n' > "$t/files"
DOTGH=1111111111111111111111111111111111111111
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD") || { echo "FAIL: no throwaway stamp"; exit 1; }
export T="$t" HEAD DOTGH SS DREAMTEAM_GH="$t/gh"
# tree <file> <truncated> [path:type:sha]...: one git tree answer
tree(){ local f=$1 tr=$2 e j=""; shift 2; for e in "$@"; do IFS=: read -r a b c <<<"$e"; j="$j${j:+,}{\"path\":\"$a\",\"type\":\"$b\",\"sha\":\"$c\"}"; done
  printf '{"tree":[%s],"truncated":%s}\n' "$j" "$tr" > "$t/$f"; }
B=2222222222222222222222222222222222222222
noci(){ rm -f "$t/dotgithub.json"; tree root.json false "README.md:blob:$B" "workflows:tree:$B"; }   # its own workflows/ is not CI
noci
checks(){ printf '{"check_runs":[%s]}\n' "$1" > "$t/checks.json"; }
run(){ : > "$t/calls"; out=$(bash "$G" o/r 7 2>"$t/err"); rc=$?; err=$(cat "$t/err"); }

checks ""; run
[ "$rc" = 4 ] && ok "no check runs: the exit code is still 4" || bad "exit code [$rc] out=$out"
line=$(grep '^NO CHECKS on abc1234d ' <<<"$out")
[ "$(grep -c . <<<"$out")" = 1 ] && [ -n "$line" ] && ok "the verdict is one line and still starts with NO CHECKS and the short sha" || bad "line [$out]"
grep -qE -- "pr-merge\.sh --gated-sha $HEAD .*o/r 7( |$)" <<<"$line" && ok "it names pr-merge.sh --gated-sha with the full head sha, the repo and the PR" || bad "no way through named [$line]"
grep -qF "after a local gate" <<<"$line" && ok "it says the command comes after a local gate" || bad "no local gate named [$line]"
grep -qE -- '--gate-rc 0 --suite "[^"]+" o/r 7( |$)' <<<"$line" && ok "the flags pr-merge.sh always asks for stand before the repo and the PR" || bad "no suite flags [$line]"
[ -n "$out" ] && [ "$err" = "$out" ] && ok "stderr carries the same line, so a piped run shows it" || bad "stderr [$err]"

# the printed command is one pr-merge.sh accepts, word for word: the shell runs the text itself, with --dry-run put in and
# the suite's placeholder filled, on an ordinary PR and on one that touches a sensitive path
named(){ # <printed line>: the command, or nothing
  local c; c=$(grep -oE "[^ ]([^ ]|\\\\ )*/pr-merge\.sh --gated-sha .* o/r 7" <<<"$1"); printf '%s' "${c/ --gated-sha/ --dry-run --gated-sha}"; }
accepted(){ # <line>: run it; true when pr-merge.sh takes the head as gated and merges nothing
  local c; c=$(named "$1"); [ -n "$c" ] || { mout="no command"; return 1; }
  : > "$t/calls"; mout=$(bash -c "$c" 2>&1) && grep -qF "gate skipped: caller already cleared ${HEAD:0:8}" <<<"$mout" && ! grep -q -- "-X PUT" "$t/calls"; }
accepted "$line" && ok "pr-merge.sh accepts the printed command as a dry run, and nothing is merged" || bad "printed command: $mout"
SS="sen-stamp: $HEAD" accepted "$line" && bad "control: the printed command ran on an unsigned stamp: $mout" || { grep -q "has no Sen stamp" <<<"$mout" \
  && ok "control: on an unsigned stamp the same command is refused" || bad "control, unsigned: $mout"; }
printf '.github/workflows/x.yml\n' > "$t/files"
accepted "$line" && ok "and on a PR that touches a sensitive path" || bad "printed command, sensitive: $mout"
printf 'src/app.py\n' > "$t/files"

# a checkout whose path holds a space and a quote: the printed path still runs
odd="$t/a dir's"; mkdir "$odd"; cp -r "$(dirname "$G")" "$odd/scripts"
: > "$t/calls"; out2=$(bash "$odd/scripts/pr-gate.sh" o/r 7 2>/dev/null)
accepted "$out2" && ok "the script path is quoted: a path with a space and a quote runs as printed" || bad "odd path: $mout | $out2"

# the verdict is pasted into public places: a script under the home directory is named from ~, and still runs as printed
home="$t/ho me"; mkdir -p "$home/my dir"; cp -r "$(dirname "$G")" "$home/my dir/scripts"
athome(){ HOME=$1 bash "$2/scripts/pr-gate.sh" o/r 7 2>&1; }
for h in "$home" "$home/"; do
  out3=$(athome "$h" "$home/my dir")
  grep -qF -- ': ~/my\ dir/scripts/pr-merge.sh --gated-sha' <<<"$out3" && ! grep -qF -- "${t##*/}" <<<"$out3" && HOME=$h accepted "$(head -1 <<<"$out3")" \
    && ok "under the home directory (HOME ${h:+ends in ${h: -1}}): the path starts with ~/, shows no home, and runs as printed" || bad "home path, HOME=$h: $mout | $out3"
done
# a directory that only starts like the home, no home at all, and a home of /: the path stays whole
mkdir "${home}2"; cp -r "$(dirname "$G")" "${home}2/scripts"
for h in "$home" "" /; do
  out3=$(athome "$h" "${home}2")
  ! grep -qF '~' <<<"$out3" && HOME=$h accepted "$(head -1 <<<"$out3")" && ok "not under the home directory (HOME=${h/"$t"/T}): the whole path, and it runs" || bad "other path, HOME=$h: $mout | $out3"
done

# a head with workflows: its checks may still be on their way, so no way past them
hinted(){ grep -qE -- 'gated-sha|pr-merge' <<<"$out$err"; }
tree root.json false "README.md:blob:$B" ".github:tree:$DOTGH"; tree dotgithub.json false "workflows:tree:$B"; run
[ "$rc" = 4 ] && grep -q '^NO CHECKS on abc1234d ' <<<"$out" && ! hinted && grep -qF .github/workflows <<<"$out" \
  && ok "the head has .github/workflows: exit 4, it says so, and names no way through" || bad "with workflows [$rc] $out"
tree dotgithub.json false "ISSUE_TEMPLATE:tree:$B" "workflows:blob:$B"; run
[ "$rc" = 4 ] && hinted && ok ".github without a workflows directory: the way through is named" || bad "no workflows dir [$rc] $out"
tree root.json false ".github:blob:$B"; rm -f "$t/dotgithub.json"; run
[ "$rc" = 4 ] && hinted && ok "a file called .github is not CI" || bad ".github file [$rc] $out"
# what cannot be read is never taken for "no workflows"
unread(){ [ "$rc" = 4 ] && grep -q '^NO CHECKS on abc1234d ' <<<"$out" && ! hinted && ok "$1: exit 4 and no way through" || bad "$1 [$rc] $out"; }
rm -f "$t/root.json"; run; unread "the head's tree cannot be read"
tree root.json false ".github:tree:$DOTGH"; run; unread "the .github tree cannot be read"
tree root.json true "README.md:blob:$B"; run; unread "a truncated root tree"
tree root.json false ".github:tree:$DOTGH"; tree dotgithub.json true "ISSUE_TEMPLATE:tree:$B"; run; unread "a truncated .github tree"
echo '{"message":"odd"}' > "$t/root.json"; run; unread "an answer with no tree"
: > "$t/root.json"; run; unread "an empty answer"
noci

# only external review apps answered: they are not counted, so it is the same verdict with the same way through
checks '{"name":"CodeRabbit","conclusion":null,"status":"queued"}'; run
[ "$rc" = 4 ] && grep -qF -- "--gated-sha $HEAD " <<<"$out" && ok "only ignored checks: exit 4 with the same way through" || bad "ignored only [$rc] $out"

# controls: a verdict made from real checks never points past them
checks '{"name":"unit","conclusion":"success","status":"completed"}'; run
[ "$rc" = 0 ] && ! grep -qF -- --gated-sha <<<"$out$err" && ok "control: a green PR names no --gated-sha" || bad "green [$rc] $out"
checks '{"name":"unit","conclusion":"failure","status":"completed"}'; run
[ "$rc" = 1 ] && ! grep -qF -- --gated-sha <<<"$out$err" && ok "control: a red PR names no --gated-sha" || bad "red [$rc] $out"
checks '{"name":"unit","conclusion":null,"status":"in_progress"}'; run
[ "$rc" = 1 ] && ! grep -qF -- --gated-sha <<<"$out$err" && ok "control: a running check names no --gated-sha" || bad "running [$rc] $out"

echo; [ "$fails" = 0 ] && echo "test-pr-gate-nochecks: all passed" || echo "test-pr-gate-nochecks: $fails failed"
[ "$fails" = 0 ]
