#!/usr/bin/env bash
# dreamteam tests — scripts/self-audit.sh: the weekly audit's CHECK line and its failure report.
#
# The 2026-11-15 audit failed one suite and nothing outside the journal said so: there was no CHECK line, and the
# journal kept only the LAST 40 lines of the suite run, so the failing suite's own FAIL lines were cut off. These tests
# run the real self-audit.sh against a fake plugin root whose tests/run.sh is a stub, with HOME, the state dir and the
# checks dir in a temp dir and curl stubbed (the palace answer is a fixture): no network, no real state touched.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SA="$ROOT/scripts/self-audit.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

# curl stub: prints $FAKE_PALACE_CODE as the HTTP code (the audit's only network call)
mkdir -p "$TMP/bin"
printf '%s\n' '#!/bin/bash' 'printf "%s" "${FAKE_PALACE_CODE:-200}"' > "$TMP/bin/curl"; chmod +x "$TMP/bin/curl"

mkroot() {  # mkroot <name> <run.sh body or "">  → a fake root with a palace env file (URL only; curl is stubbed)
  local r="$TMP/$1"; mkdir -p "$r/scripts" "$r/tests" "$r/home/.config/palace-daemon" "$r/state" "$r/checks"
  cp "$SA" "$r/scripts/self-audit.sh"; mkdir -p "$r/scripts/lib"; cp "$ROOT/scripts/lib/check-line.sh" "$r/scripts/lib/"
  echo 'PALACE_DAEMON_URL=http://palace.invalid' > "$r/home/.config/palace-daemon/env"
  [ -n "$2" ] && printf '%s\n' "$2" > "$r/tests/run.sh"
  echo "$r"
}
audit() {  # audit <root> [name]  → stdout+stderr to $root/out, rc to $root/rc
  local r="$1"
  HOME="$r/home" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$r" DREAMTEAM_STATE="$r/state" DREAMTEAM_CHECKS_DIR="$r/checks" \
    DREAMTEAM_CHECK_NAME="${2-dreamteam-audit}" bash "$r/scripts/self-audit.sh" > "$r/out" 2>&1; echo $? > "$r/rc"
}
line() { cat "$1/checks/dreamteam-audit.line" 2>/dev/null; }
SHAPE='^CHECK dreamteam-audit (ok|warn|fail) · [^·]+ · [^·]+$'   # exactly three segments: the Watch splits at the FIRST " · "
GREEN='echo "━━━ test-a.sh"; echo "PASS: a"; echo "═══"; echo "ALL SUITES PASS (40/40)"; exit 0'

bash -n "$SA" && ok "bash -n self-audit.sh" || bad "bash -n"

# 1. all green, palace answering, no statusline capture → ok with the suite count, one line, no temp file left
R=$(mkroot green "$GREEN"); audit "$R"; L=$(line "$R")
[[ "$L" =~ $SHAPE ]] && ok "green: line has the fleet shape" || bad "green: shape: '$L'"
[[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "green: ok · suites 40/40" || bad "green: '$L'"
[ "$(cat "$R/rc")" = 0 ] && ok "green: exit 0" || bad "green: rc $(cat "$R/rc")"
[ "$(wc -l < "$R/checks/dreamteam-audit.line")" = 1 ] && ok "green: exactly one line" || bad "green: line count"
[ "$(ls -A "$R/checks")" = "dreamteam-audit.line" ] && ok "green: no temp file left in the checks dir" || bad "green: leftovers: $(ls -A "$R/checks" | tr '\n' ' ')"

# 1b. a mixed tree (tracked files that are not HEAD's: a synced tree whose refs are behind) is NAMED, before the suites
gitroot() {  # gitroot <name> <run.sh body>  → a fake root that is a git work tree with everything committed
  local r; r=$(mkroot "$1" "$2"); git -C "$r" init -q -b main 2>/dev/null; printf 'state/\nchecks/\nhome/\nout\nrc\n' > "$r/.gitignore"
  git -C "$r" add -A >/dev/null 2>&1; git -C "$r" -c user.name=t -c user.email=t@t.invalid commit -q -m base >/dev/null 2>&1; echo "$r"
}
R=$(gitroot onecommit "$GREEN"); audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "a clean git tree: ok, the tree is not mentioned" || bad "clean tree: '$L'"
R=$(gitroot mixedgreen "$GREEN"); echo "# newer" >> "$R/scripts/lib/check-line.sh"; echo x > "$R/tests/extra.txt"; git -C "$R" add tests/extra.txt 2>/dev/null; echo untracked > "$R/untracked.txt"; audit "$R"; L=$(line "$R")
H=$(git -C "$R" rev-parse --short HEAD)
[[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit warn · tree not at its upstream (2 files out of step, HEAD $H, no upstream, compared with HEAD), suites 40/40, "* ]] \
  && ok "green suites on a mixed tree: warn, the tree named first with its count (a modified and a staged file; an untracked one is not counted)" || bad "mixed green: '$L'"
[[ "$L" == *" · check tree, owner Sen" ]] && ok "mixed green: the next step says check tree" || bad "mixed green next: '$L'"
git -C "$R" status --porcelain | grep -q 'check-line.sh' && ok "the audit changed nothing in the tree it measured" || bad "the tree was changed"
MB='echo "━━━ test-a.sh"; echo "FAIL: x"; echo "═══"; echo "FAILED: 1/40 suites — test-a.sh"; exit 1'
R=$(gitroot mixedred "$MB"); echo "# newer" >> "$R/tests/run.sh"; audit "$R"; L=$(line "$R")
H=$(git -C "$R" rev-parse --short HEAD)
[[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit warn · tree not at its upstream (1 files out of step, HEAD $H, no upstream, compared with HEAD), suites 39/40, failing test-a.sh, "* ]] && [[ "$L" == *" · align the tree first, then run again (failing now: test-a.sh), owner Sen" ]] \
  && ok "failing suites on a mixed tree: WARN (the tree is the cause), the tree named first, the next step is to align" || bad "mixed red: '$L'"
#     an unreadable summary on a mixed tree stays fail: nothing says which suites, so nothing is excused
R=$(gitroot mixedunread 'echo garbage; exit 1'); echo "# newer" >> "$R/tests/run.sh"; audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit fail · tree not at its upstream (1 files out of step, "*"suites unreadable"* ]] && [[ "$L" == *" · align the tree first, then fix the suite run, owner Sen" ]] && ok "an unreadable summary on a mixed tree: still fail" || bad "mixed unreadable: '$L'"
#     the comparison is with the UPSTREAM ref, not HEAD
uproot() {  # uproot <name> <run.sh body>  → a gitroot whose main tracks origin/main in a bare repository beside it
  local r; r=$(gitroot "$1" "$2"); git clone -q --bare "$r" "$r.origin.git" 2>/dev/null; git -C "$r" remote add origin "$r.origin.git"
  git -C "$r" fetch -q origin 2>/dev/null; git -C "$r" branch -q -u origin/main main >/dev/null 2>&1; echo "$r"
}
R=$(uproot upclean "$GREEN"); audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "a tree at its upstream: ok, the tree is not mentioned" || bad "upstream clean: '$L'"
R=$(uproot uplag "$GREEN"); U=$(git -C "$R" rev-parse --short origin/main); echo "# from another host" >> "$R/scripts/lib/check-line.sh"; audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit warn · tree not at its upstream (1 files out of step, HEAD $U, upstream $U), suites 40/40, "* ]] && ok "upstream lag: working files moved ahead of the refs: named with HEAD's and the upstream's sha" || bad "upstream lag: '$L'"
R=$(uproot upahead "$GREEN"); U=$(git -C "$R" rev-parse --short origin/main); echo "# local" >> "$R/tests/run.sh"; git -C "$R" -c user.name=t -c user.email=t@t.invalid commit -q -a -m local >/dev/null 2>&1
H=$(git -C "$R" rev-parse --short HEAD); [ -z "$(git -C "$R" status --porcelain --untracked-files=no)" ] || bad "fixture: the tree should be clean against HEAD"
audit "$R"; L=$(line "$R")
[ "$H" != "$U" ] && [[ "$L" == "CHECK dreamteam-audit warn · tree not at its upstream (1 files out of step, HEAD $H, upstream $U), suites 40/40, "* ]] && ok "a commit the upstream lacks, tree clean against HEAD: still out of step (git status would say nothing)" || bad "upstream ahead: '$L'"
R=$(uproot detached "$GREEN"); git -C "$R" checkout -q --detach 2>/dev/null; H=$(git -C "$R" rev-parse --short HEAD); audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "a detached HEAD with nothing changed: ok" || bad "detached clean: '$L'"
echo "# newer" >> "$R/tests/run.sh"; audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit warn · tree not at its upstream (1 files out of step, HEAD $H, detached HEAD, compared with HEAD), suites 40/40, "* ]] && ok "a detached HEAD with a changed file: named, compared with HEAD and said so" || bad "detached mixed: '$L'"
#     the tree's state is on the line BEFORE the suites end: a hung suite still leaves it
R=$(gitroot hung 'sleep 15'); echo "# newer" >> "$R/scripts/lib/check-line.sh"; H=$(git -C "$R" rev-parse --short HEAD)
( audit "$R" ) & AP=$!
for _ in $(seq 1 50); do [ -s "$R/checks/dreamteam-audit.line" ] && break; sleep 0.1; done
L=$(line "$R"); kill "$AP" 2>/dev/null; wait "$AP" 2>/dev/null
[[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit warn · tree not at its upstream (1 files out of step, HEAD $H, no upstream, compared with HEAD), suites not finished (started "*" · align the tree, owner Sen" ]] \
  && ok "a mixed tree is published before the suites run: a hung suite leaves the line" || bad "early line: '$L'"
R=$(gitroot hungclean 'sleep 3'); ( audit "$R" ) & AP=$!; sleep 1; [ ! -e "$R/checks/dreamteam-audit.line" ] && ok "a clean tree publishes nothing early (one line, at the end)" || bad "early line on a clean tree: '$(line "$R")'"; kill "$AP" 2>/dev/null; wait "$AP" 2>/dev/null
R=$(gitroot cleanred "$MB"); audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit fail · suites 39/40, failing test-a.sh, "* ]] && [[ "$L" == *" · fix test-a.sh, owner Sen" ]] && ok "failing suites on a clean tree: the line is as before" || bad "clean red: '$L'"
#     a root that is only INSIDE some other repository is not our tree: nothing is counted
O="$TMP/outer"; mkdir -p "$O"; git -C "$O" init -q -b main 2>/dev/null; echo y > "$O/f"; git -C "$O" add f 2>/dev/null
git -C "$O" -c user.name=t -c user.email=t@t.invalid commit -q -m base >/dev/null 2>&1; echo changed >> "$O/f"   # the OUTER tree is out of step
[ -n "$(git -C "$O" diff --name-only HEAD)" ] || bad "fixture: the outer repository should have a changed tracked file"
mkdir -p "$O/in"; R=$(mkroot "outer/in/root" "$GREEN"); audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "a root inside another repository's tree is not measured" || bad "nested root: '$L'"
#     git missing: said nothing, counted nothing (the suites still decide)
R=$(gitroot nogit "$GREEN"); echo "# newer" >> "$R/tests/run.sh"; mkdir -p "$TMP/nogit-bin"; for b in bash cat awk grep date mkdir mktemp mv rm wc tr xargs printf hostname realpath sed head tail sort env dirname basename ls find stat cut; do c=$(command -v "$b" 2>/dev/null) && ln -sf "$c" "$TMP/nogit-bin/$b"; done
HOME="$R/home" PATH="$TMP/bin:$TMP/nogit-bin" CLAUDE_PLUGIN_ROOT="$R" DREAMTEAM_STATE="$R/state" DREAMTEAM_CHECKS_DIR="$R/checks" DREAMTEAM_CHECK_NAME=dreamteam-audit bash "$R/scripts/self-audit.sh" > "$R/out" 2>&1
L=$(line "$R"); [[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "no git on PATH: the tree is not measured and the audit still runs" || bad "no git: '$L' $(head -3 "$R/out")"

# 2. one suite failed → fail naming it; the failing suite's FAIL line survives 80 later lines in the report
BODY='echo "━━━ test-standards.sh"; echo "PASS: s1"; echo "FAIL: wrong message: NOT inside tmux"; echo "  → test-standards.sh: FAILED (exit 1)"'
BODY="$BODY"'; for i in $(seq 1 80); do echo "PASS: later suite line $i"; done; echo "═══"; echo "FAILED: 1/39 suites — test-standards.sh"; exit 1'
R=$(mkroot red "$BODY"); audit "$R"; L=$(line "$R")
[[ "$L" =~ $SHAPE ]] && ok "red: line has the fleet shape" || bad "red: shape: '$L'"
[[ "$L" == "CHECK dreamteam-audit fail · suites 38/39, failing test-standards.sh, "* ]] && ok "red: fail · suites 38/39, failing test-standards.sh (one fact segment)" || bad "red: '$L'"
[[ "$L" == *"fix test-standards.sh, owner Sen" ]] && ok "red: next names the suite to fix" || bad "red: next: '$L'"
grep -q "FAIL: wrong message: NOT inside tmux" "$R/out" && ok "red: the failing suite's FAIL line survives 80 later lines" || bad "red: FAIL line cut from the report"
[ "$(cat "$R/rc")" = 0 ] && ok "red: still exit 0 (a report, not a gate)" || bad "red: rc $(cat "$R/rc")"
# 2b. the digest (row 4159452b): on a red run, scripts/local-jobs.sh digest-audit gets the suite output on stdin and its
#     answer is printed under "--- digest (local lane, draft) ---"; the CHECK line is byte-identical with and without it;
#     on a green run the lane is never asked. local-jobs.sh is a stub through DREAMTEAM_LOCAL_JOBS.
printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" > "$JOBS_ARGS"; cat > "$JOBS_IN"' '[ "${FAKE_DIGEST:-}" = none ] && exit 3' '[ "${FAKE_DIGEST:-}" = local ] && { echo "a line of noise" >&2; echo "local-failed:source-line" >&2; exit 3; }' '[ "${FAKE_DIGEST:-}" = other ] && { echo "check-failed:source-line (served by nebius/m)" >&2; exit 3; }' '[ "${FAKE_DIGEST:-}" = noise ] && { echo "curl: local-failed: no" >&2; exit 3; }' 'echo "One suite failed: test-standards.sh on a tmux message."' > "$TMP/bin/local-jobs.sh"; chmod +x "$TMP/bin/local-jobs.sh"
L0=$(line "$R")
R2=$(mkroot reddigest "$BODY"); JOBS_ARGS="$R2/jobs.args" JOBS_IN="$R2/jobs.in" DREAMTEAM_LOCAL_JOBS="$TMP/bin/local-jobs.sh" audit "$R2"
grep -q '^--- digest (local lane, draft) ---$' "$R2/out" && grep -q 'One suite failed: test-standards.sh on a tmux message.' "$R2/out" \
  && [ "$(cat "$R2/jobs.args")" = "digest-audit" ] && grep -q "FAIL: wrong message: NOT inside tmux" "$R2/jobs.in" \
  && ok "red + digest: the suite output reaches local-jobs.sh digest-audit; its answer is printed under the digest heading" \
  || bad "red digest: args=[$(cat "$R2/jobs.args" 2>/dev/null)] out=$(grep -n digest "$R2/out" | head -2 | tr '\n' '|')"
[ "$(line "$R2" | sed 's/(run [^)]*)//')" = "$(printf '%s' "$L0" | sed 's/(run [^)]*)//')" ] && ok "red + digest: the CHECK line is the same as without the digest (a digest never changes a measured line)" || bad "red digest line: '$(line "$R2")' vs '$L0'"
R3=$(mkroot reddigestnone "$BODY"); JOBS_ARGS="$R3/jobs.args" JOBS_IN="$R3/jobs.in" DREAMTEAM_LOCAL_JOBS="$TMP/bin/local-jobs.sh" FAKE_DIGEST=none audit "$R3"
! grep -q 'digest (local lane' "$R3/out" && grep -q "FAIL: wrong message: NOT inside tmux" "$R3/out" && [ "$(cat "$R3/rc")" = 0 ] \
  && ok "red, lane unavailable: no digest heading, the report complete, exit 0" || bad "red no digest: $(grep -c digest "$R3/out") headings, rc $(cat "$R3/rc")"
for c in "local|local-failed:source-line" "other|check-failed:source-line (served by nebius/m)"; do
  R5=$(mkroot "redwithheld${c%%|*}" "$BODY"); JOBS_ARGS="$R5/jobs.args" JOBS_IN="$R5/jobs.in" DREAMTEAM_LOCAL_JOBS="$TMP/bin/local-jobs.sh" FAKE_DIGEST="${c%%|*}" audit "$R5"
  [ "$(grep -c 'digest' "$R5/out")" = 1 ] && grep -qxF -- "--- local lane: digest withheld: ${c#*|} ---" "$R5/out" && [ "$(cat "$R5/rc")" = 0 ] \
    && [ "$(line "$R5" | sed 's/(run [^)]*)//')" = "$(printf '%s' "$L0" | sed 's/(run [^)]*)//')" ] && ! ls -A "$R5/state" 2>/dev/null | grep -q '^\.local-jobs' \
    && ok "red, the digest failed its check (${c%%|*}): one line says it was withheld and why; the CHECK line and exit code unchanged, no temp file left" \
    || bad "red withheld ${c%%|*}: $(grep -n digest "$R5/out" | head -3 | tr '\n' '|') rc $(cat "$R5/rc")"
done
R6=$(mkroot rednoise "$BODY"); JOBS_ARGS="$R6/jobs.args" JOBS_IN="$R6/jobs.in" DREAMTEAM_LOCAL_JOBS="$TMP/bin/local-jobs.sh" FAKE_DIGEST=noise audit "$R6"
! grep -q 'digest' "$R6/out" && ok "red, lane unavailable with other text on stderr: not called withheld" || bad "red noise: $(grep -n digest "$R6/out" | head -3 | tr '\n' '|')"
R4=$(mkroot greendigest "$GREEN"); JOBS_ARGS="$R4/jobs.args" JOBS_IN="$R4/jobs.in" DREAMTEAM_LOCAL_JOBS="$TMP/bin/local-jobs.sh" audit "$R4"
[ ! -e "$R4/jobs.args" ] && ! grep -q 'digest' "$R4/out" && ok "green: the lane is never asked (no digest of nothing)" || bad "green asked the lane: $(cat "$R4/jobs.args" 2>/dev/null)"

# 3. unreadable summaries are fail, never ok: missing run.sh, no summary, success string NOT on the last line,
#    inconsistent counts, zero suites, a pass summary with a non-zero exit
unreadable() {  # unreadable <case> <body>
  local R; R=$(mkroot "$1" "$2"); audit "$R"
  [[ "$(line "$R")" == "CHECK dreamteam-audit fail · suites unreadable"* ]] && ok "unreadable ($1): fail, not ok" || bad "unreadable ($1): '$(line "$R")'"
}
unreadable missing ""
unreadable nosummary 'echo "something else"; exit 0'
unreadable notlast 'echo "ALL SUITES PASS (40/40)"; echo "then it died"; exit 0'
unreadable inconsistent 'echo "ALL SUITES PASS (1/40)"; exit 0'
unreadable zero 'echo "ALL SUITES PASS (0/0)"; exit 0'
unreadable passrc1 'echo "ALL SUITES PASS (40/40)"; exit 1'
unreadable failrc0 'echo "FAILED: 1/40 suites — test-x.sh"; exit 0'
unreadable failtoomany 'echo "FAILED: 41/40 suites — test-x.sh"; exit 1'
unreadable noname 'echo "FAILED: 1/40 suites — "; exit 1'
unreadable punctname 'echo "FAILED: 1/40 suites — ;;;"; exit 1'
unreadable namecount 'echo "FAILED: 2/40 suites — test-a.sh"; exit 1'
unreadable hugecount 'echo "FAILED: 1/9999999999999999999999 suites — test-x.sh"; exit 1'
# a shard of the gate is never the suite result (Oracle r1 on dreamteam#802): its own last line is fail, named as a shard,
# never "suites n/n"; and a caller's RUN_SHARD never reaches the audit's run.sh (the stub below plays the old run.sh, which
# ended a shard with the full gate's line)
R=$(mkroot shardline 'echo "SHARD a-g PASS (21/21 of 157 suites)"; exit 0'); audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit fail · suites: shard a-g only (21/21 of 157), not the full gate, "* ]] \
  && ok "a shard's line: fail, named as shard a-g only, not the full gate" || bad "shard line: '$L'"
R=$(mkroot shardenv 'if [ -n "${RUN_SHARD+x}" ]; then echo "ALL SUITES PASS (1/1)"; else echo "ALL SUITES PASS (40/40)"; fi; exit 0')
RUN_SHARD=q audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "* ]] && ok "a caller's RUN_SHARD never reaches the audit's run.sh (suites 40/40)" || bad "RUN_SHARD passed through: '$L'"
# leading zeros are decimal, never a shell octal abort: published, exit 0
R=$(mkroot octal 'echo "FAILED: 1/09 suites — test-x.sh"; exit 1'); audit "$R"; L=$(line "$R")
[ "$(cat "$R/rc")" = 0 ] && [[ "$L" == "CHECK dreamteam-audit fail · suites 8/9, failing test-x.sh, "* ]] \
  && ok "counts: '1/09' reads as decimal (8/9), published, exit 0" || bad "octal: rc=$(cat "$R/rc") '$L'"

# 4. health: green suites with the palace down, or statusline drift, are warn (naming what), never ok
R=$(mkroot palace-down "$GREEN"); FAKE_PALACE_CODE=000 audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit warn · suites 40/40, "*"palace UNREACHABLE"*"check palace, owner Sen" ]] && ok "health: palace unreachable → warn naming the palace" || bad "palace-down: '$L'"
R=$(mkroot palace-noenv "$GREEN"); rm "$R/home/.config/palace-daemon/env"; audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit warn · "*"palace no-env-file"* ]] && ok "health: palace unmeasured (no env) → warn" || bad "palace-noenv: '$L'"
R=$(mkroot drift "$GREEN"); echo '{"x":1}' > "$R/state/statusline-payload.json"; audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit warn · "*"statusline DRIFT"*"check statusline, owner Sen" ]] && ok "health: statusline drift → warn naming the statusline" || bad "drift: '$L'"

# 5. the line also lands on stdout (the journal), beside the old summary
R=$(mkroot stdout 'echo "ALL SUITES PASS (3/3)"; exit 0'); audit "$R"
grep -q '^CHECK dreamteam-audit ok · suites 3/3' "$R/out" && ok "stdout carries the CHECK line" || bad "stdout: no CHECK line"
grep -q '^self-audit ' "$R/out" && ok "stdout keeps the self-audit summary" || bad "summary line gone"

# 6. publication safety
#  a) a SYMLINK at the destination is replaced, never followed (a direct write would overwrite the sentinel)
R=$(mkroot symlink "$GREEN"); echo SENTINEL > "$TMP/sentinel-a"; ln -s "$TMP/sentinel-a" "$R/checks/dreamteam-audit.line"; audit "$R"
[ "$(cat "$TMP/sentinel-a")" = SENTINEL ] && [ -f "$R/checks/dreamteam-audit.line" ] && [ ! -L "$R/checks/dreamteam-audit.line" ] \
  && ok "publish: a symlink at the destination is replaced, its target untouched" || bad "publish symlink: sentinel=$(cat "$TMP/sentinel-a")"
#  b) a DIRECTORY at the destination: nothing is moved inside it, exit 0, line still on stdout
R=$(mkroot dirdest "$GREEN"); mkdir "$R/checks/dreamteam-audit.line"; audit "$R"
[ -z "$(ls -A "$R/checks/dreamteam-audit.line")" ] && [ "$(cat "$R/rc")" = 0 ] && grep -q '^CHECK dreamteam-audit ok' "$R/out" \
  && ok "publish: a directory at the destination is refused, not written into" || bad "publish dir: $(ls -A "$R/checks/dreamteam-audit.line")"
#  c) an unwritable checks dir (a file in its place): exit 0, line on stdout
R=$(mkroot rodir "$GREEN"); rmdir "$R/checks"; : > "$R/checks"; audit "$R"
[ "$(cat "$R/rc")" = 0 ] && grep -q '^CHECK dreamteam-audit' "$R/out" && ok "publish: unwritable checks dir → exit 0, line on stdout" || bad "rodir: rc $(cat "$R/rc")"
#  d) a check name that is not a plain basename publishes nothing anywhere (traversal, separator, newline)
for nm in '../victim' 'a/b' $'x\ny' '.hidden'; do
  R=$(mkroot "badname$RANDOM" "$GREEN"); audit "$R" "$nm"
  stray=$(find "$TMP" -maxdepth 3 -name 'victim*' -o -maxdepth 3 -path "$R/checks/*" -name '*.line' | head -1)
  [ -z "$stray" ] && [ "$(cat "$R/rc")" = 0 ] && ok "publish: name '$(printf %q "$nm")' refused, nothing written" || bad "badname '$nm': wrote $stray"
done
#  e) staging never uses a predictable name: a planted symlink at the obvious temp names stays untouched
R=$(mkroot predictable "$GREEN"); echo SENTINEL > "$TMP/sentinel-e"
for t in dreamteam-audit.line.tmp .dreamteam-audit.line.tmp dreamteam-audit.tmp; do ln -s "$TMP/sentinel-e" "$R/checks/$t"; done
audit "$R"
[ "$(cat "$TMP/sentinel-e")" = SENTINEL ] && [[ "$(line "$R")" =~ $SHAPE ]] \
  && ok "publish: planted symlinks at predictable temp names are not followed" || bad "predictable temp followed: sentinel=$(cat "$TMP/sentinel-e")"
#  f) overlapping audits: one whole line, no temp left (a SMOKE check only: all writers publish the same content)
R=$(mkroot overlap "$GREEN")
for i in 1 2 3 4; do audit "$R" & done; wait
[ "$(wc -l < "$R/checks/dreamteam-audit.line")" = 1 ] && [[ "$(line "$R")" =~ $SHAPE ]] && [ "$(ls -A "$R/checks")" = "dreamteam-audit.line" ] \
  && ok "publish: 4 overlapping audits leave one whole line and no temp files" || bad "overlap: $(ls -A "$R/checks" | tr '\n' ' ')"

# 7. tests/run.sh gives every suite the timer's environment: TMUX unset even when the caller is inside tmux
H="$TMP/hermetic"; mkdir -p "$H/tests"; cp "$ROOT/tests/run.sh" "$H/tests/run.sh"
printf '%s\n' '#!/usr/bin/env bash' '[ -z "${TMUX:-}" ] && echo "PASS: no TMUX" || { echo "FAIL: TMUX leaked: $TMUX"; exit 1; }' > "$H/tests/test-probe.sh"
TMUX=/tmp/fake,1,1 bash "$H/tests/run.sh" > "$H/out" 2>&1 \
  && ok "run.sh: a suite never sees the caller's TMUX (timer and interactive runs agree)" || bad "run.sh leaks TMUX: $(grep -m1 FAIL "$H/out")"

# 8. tests/run.sh never lets a suite write a REAL check line: each suite gets a throwaway DREAMTEAM_CHECKS_DIR
H2="$TMP/realdir"; mkdir -p "$H2/tests"; cp "$ROOT/tests/run.sh" "$H2/tests/run.sh"
printf '%s\n' '#!/usr/bin/env bash' ': > "$PROBE_RAN"' 'd="${DREAMTEAM_CHECKS_DIR:-}"' \
  '[ -n "$d" ] && [ -d "$d" ] && [ "${d#"$DREAMTEAM_REAL_HOME"/.local/state}" = "$d" ] && echo "PASS: throwaway $d" || { echo "FAIL: checks dir is \"$d\""; exit 1; }' > "$H2/tests/test-probe.sh"
export PROBE_RAN="$TMP/probe-ran"
env -u DREAMTEAM_CHECKS_DIR bash "$H2/tests/run.sh" > "$H2/out" 2>&1 \
  && ok "run.sh: every suite gets a throwaway checks dir (no test can overwrite a real line)" || bad "run.sh checks dir: $(grep -m1 FAIL "$H2/out")"
# NEVER a real path here: on 2026-11-17 a mutated run.sh kept an inherited "$HOME/.local/state/checks" from this very
# case and its EXIT trap rm -rf'd the fleet's real checks folder. The inherited dir is a DECOY with a sentinel; the
# probe fails if it is handed the decoy, and the decoy must survive whatever run.sh does.
DECOY="$TMP/decoy-checks"; mkdir -p "$DECOY"; echo KEEP > "$DECOY/sentinel"
printf '%s\n' '#!/usr/bin/env bash' 'd="${DREAMTEAM_CHECKS_DIR:-}"' \
  '[ -n "$d" ] && [ -d "$d" ] && [ "$d" != "$DECOY_DIR" ] && echo "PASS: private $d" || { echo "FAIL: checks dir is \"$d\""; exit 1; }' > "$H2/tests/test-probe.sh"
DECOY_DIR="$DECOY" DREAMTEAM_CHECKS_DIR="$DECOY" bash "$H2/tests/run.sh" > "$H2/out2" 2>&1; rc=$?
[ "$rc" = 0 ] && ok "run.sh: an INHERITED checks dir is replaced by a private one" || bad "run.sh inherited dir leaked: $(grep -m1 FAIL "$H2/out2")"
[ "$(cat "$DECOY/sentinel" 2>/dev/null)" = KEEP ] && ok "run.sh: an inherited dir is never removed (its sentinel survives)" || bad "run.sh REMOVED the inherited dir"
printf '%s\n' '#!/usr/bin/env bash' ': > "$PROBE_RAN"' 'echo "PASS: ran"' > "$H2/tests/test-probe.sh"; rm -f "$PROBE_RAN"
TMPDIR="$TMP/no/such/dir" bash "$H2/tests/run.sh" > "$H2/out3" 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q "cannot create a private test home" "$H2/out3" && [ ! -e "$PROBE_RAN" ] \
  && ok "run.sh: no private home possible → exit $rc, and the probe suite never ran (its sentinel is absent)" || bad "run.sh mktemp failure: rc=$rc ran=$([ -e "$PROBE_RAN" ] && echo yes) $(head -2 "$H2/out3")"
# every suite sees a private HOME, never the caller's
printf '%s\n' '#!/usr/bin/env bash' '[ "$HOME" != "$DREAMTEAM_REAL_HOME" ] && [ -d "$HOME" ] && echo "PASS: private home" || { echo "FAIL: HOME is $HOME"; exit 1; }' > "$H2/tests/test-probe.sh"
bash "$H2/tests/run.sh" > "$H2/out4" 2>&1 && ok "run.sh: every suite runs with a private HOME" || bad "run.sh HOME: $(grep -m1 FAIL "$H2/out4")"
# an inherited XDG dir (a DECOY) never reaches a suite: config, state, data and cache all live under the private HOME
XD="$TMP/decoy-xdg"; mkdir -p "$XD"; echo KEEP > "$XD/sentinel"
printf '%s\n' '#!/usr/bin/env bash' 'for v in XDG_CONFIG_HOME XDG_STATE_HOME XDG_DATA_HOME XDG_CACHE_HOME; do d="${!v}"; [ "${d#"$HOME"/}" != "$d" ] || { echo "FAIL: $v=$d"; exit 1; }; done; echo "PASS: xdg private"' > "$H2/tests/test-probe.sh"
XDG_CONFIG_HOME="$XD" XDG_STATE_HOME="$XD" XDG_DATA_HOME="$XD" XDG_CACHE_HOME="$XD" bash "$H2/tests/run.sh" > "$H2/out5" 2>&1 \
  && [ "$(cat "$XD/sentinel")" = KEEP ] && ok "run.sh: inherited XDG dirs are replaced by private ones (decoy untouched)" || bad "run.sh XDG: $(grep -m1 FAIL "$H2/out5")"

# 9. the fleet host's overlay, config.familiar.json beside the plugin root, is a HOST fact the audit reports (Sen 12-27
# 04:2x). It was a test-gates.sh case that read the overlay of the host it ran on, which a hermetic suite must not do;
# on 12-27 it failed the suite because the lead had raised .memory.maxPerSession to 4 on 12-24. The audit checks the
# accepted floors (memory 3000/2048/800/2048, lane 6800/4096, overnight 5500/4096; extra .overnight keys allowed, no
# balloonReserveMB), and .memory.maxPerSession absent or a whole number 1 to 4. A bad overlay fails the audit and names
# the key; no overlay is said and changes nothing.
OV_MEM='"minAvailableMB":3000,"minSwapFreeMB":2048,"perAgentMB":800,"hostReserveMB":2048'
OV_REST='"lane":{"minAvailableMB":6800,"minSwapFreeMB":4096},"overnight":{"min_available_mb":5500,"min_swap_free_mb":4096,"prune_keep_days":14}'
ovl() {  # ovl <name> <overlay text or "-" for none> → runs the audit on green suites, sets L
  local r; r=$(mkroot "$1" "$GREEN"); [ "$2" = - ] || printf '%s\n' "$2" > "$r/config.familiar.json"; audit "$r"; L=$(line "$r")
}
ovl ov-none -
[[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "*", familiar overlay absent (run "* ]] && ok "overlay: none is said, and the line stays ok" || bad "overlay none: '$L'"
for c in 1 4; do
  ovl "ov-cap$c" "{\"memory\":{$OV_MEM,\"maxPerSession\":$c},$OV_REST}"
  [[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit ok · suites 40/40, "*", familiar overlay ok (maxPerSession $c) (run "* ]] && ok "overlay: the accepted floors with maxPerSession $c are ok, the cap named" || bad "overlay cap $c: '$L'"
done
ovl ov-nocap "{\"memory\":{$OV_MEM},$OV_REST}"
[[ "$L" == "CHECK dreamteam-audit ok · "*"familiar overlay ok (maxPerSession absent) (run "* ]] && ok "overlay: maxPerSession absent is ok" || bad "overlay no cap: '$L'"
ovbad() {  # ovbad <name> <overlay text> <reason text the fact must hold> <what>
  ovl "$1" "$2"
  [[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit fail · suites 40/40, "*"familiar overlay off ($3"* ]] && [[ "$L" == *" · fix config.familiar.json ($3"*", owner Sen" ]] \
    && ok "overlay: $4 fails the audit and names it" || bad "overlay $4: '$L'"
}
ovbad ov-cap5 "{\"memory\":{$OV_MEM,\"maxPerSession\":5},$OV_REST}" "memory.maxPerSession is 5, want 1 to 4" "maxPerSession 5"
ovbad ov-cap0 "{\"memory\":{$OV_MEM,\"maxPerSession\":0},$OV_REST}" "memory.maxPerSession is 0, want 1 to 4" "maxPerSession 0"
ovbad ov-capnull "{\"memory\":{$OV_MEM,\"maxPerSession\":null},$OV_REST}" "memory.maxPerSession is null, want 1 to 4" "maxPerSession null"
ovbad ov-capstr "{\"memory\":{$OV_MEM,\"maxPerSession\":\"4\"},$OV_REST}" 'memory.maxPerSession is "4", want 1 to 4' "maxPerSession as a string"
ovbad ov-capfrac "{\"memory\":{$OV_MEM,\"maxPerSession\":2.5},$OV_REST}" "memory.maxPerSession is 2.5, want 1 to 4" "a fractional maxPerSession"
ovbad ov-lowmem "{\"memory\":{\"minAvailableMB\":2500,\"minSwapFreeMB\":2048,\"perAgentMB\":800,\"hostReserveMB\":2048},$OV_REST}" "memory.minAvailableMB is 2500, want 3000" "a lowered memory floor"
ovbad ov-balloon "{\"memory\":{$OV_MEM,\"balloonReserveMB\":1000},$OV_REST}" 'memory."balloonReserveMB" is not an accepted key' "a balloonReserveMB"
ovbad ov-lownight "{\"memory\":{$OV_MEM},\"lane\":{\"minAvailableMB\":6800,\"minSwapFreeMB\":4096},\"overnight\":{\"min_available_mb\":5400,\"min_swap_free_mb\":4096}}" "overnight.min_available_mb is 5400, want 5500" "a lowered overnight floor"
ovbad ov-nonight "{\"memory\":{$OV_MEM},\"lane\":{\"minAvailableMB\":6800,\"minSwapFreeMB\":4096}}" "overnight is null, want an object" "a missing .overnight"
ovbad ov-lane "{\"memory\":{$OV_MEM},\"lane\":{\"minAvailableMB\":6000,\"minSwapFreeMB\":4096},\"overnight\":{\"min_available_mb\":5500,\"min_swap_free_mb\":4096}}" "lane.minAvailableMB is 6000, want 6800" "a lowered lane floor"
ovbad ov-junk 'not json {' "not one JSON object" "an overlay that is not JSON"
ovbad ov-two "{\"memory\":{$OV_MEM},$OV_REST} {}" "not one JSON object" "an overlay holding two JSON values"
ovbad ov-dot "{\"memory\":{$OV_MEM,\"a · b\":1},$OV_REST}" 'memory."a . b" is not an accepted key' "a key holding the segment separator (kept out of the line)"
ovl ov-many "{\"memory\":{\"minAvailableMB\":1,\"minSwapFreeMB\":1,\"perAgentMB\":1,\"hostReserveMB\":1},$OV_REST}"
[[ "$L" == *"familiar overlay off (memory.minAvailableMB is 1, want 3000, and 3 more)"* ]] && ok "overlay: several problems: the first named, the rest counted" || bad "overlay many: '$L'"
# a red suite run AND a bad overlay: still fail, both named in the next step
R=$(mkroot ov-redboth 'echo "━━━ test-a.sh"; echo "FAIL: x"; echo "═══"; echo "FAILED: 1/40 suites — test-a.sh"; exit 1')
printf '%s\n' "{\"memory\":{$OV_MEM,\"maxPerSession\":9},$OV_REST}" > "$R/config.familiar.json"; audit "$R"; L=$(line "$R")
[[ "$L" == "CHECK dreamteam-audit fail · suites 39/40, failing test-a.sh, "*"familiar overlay off (memory.maxPerSession is 9"*" · fix test-a.sh and config.familiar.json (memory.maxPerSession is 9, want 1 to 4), owner Sen" ]] \
  && ok "overlay: a red suite and a bad overlay: fail, both in the next step" || bad "overlay + red: '$L'"
# the overlay check never writes the overlay
R=$(mkroot ov-ro "$GREEN"); printf '%s\n' "{\"memory\":{$OV_MEM,\"maxPerSession\":4},$OV_REST}" > "$R/config.familiar.json"; S0=$(sha256sum < "$R/config.familiar.json"); audit "$R"
[ "$(sha256sum < "$R/config.familiar.json")" = "$S0" ] && ok "overlay: the audit leaves the overlay as it found it" || bad "overlay changed"
# Oracle row on #788 (12-29): an overlay the audit cannot read, or that is not a regular file (a directory, a named pipe
# that would block jq), is "unreadable", not "not one JSON object", and never hangs the audit
ovsp() {  # ovsp <name> <make: a command run with $1 = the overlay path> <what>
  local r; r=$(mkroot "$1" "$GREEN"); "$2" "$r/config.familiar.json"
  HOME="$r/home" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$r" DREAMTEAM_STATE="$r/state" DREAMTEAM_CHECKS_DIR="$r/checks" \
    DREAMTEAM_CHECK_NAME=dreamteam-audit timeout -k 2 20 bash "$r/scripts/self-audit.sh" > "$r/out" 2>&1; echo $? > "$r/rc"; L=$(line "$r")
  [[ "$L" =~ $SHAPE ]] && [[ "$L" == "CHECK dreamteam-audit fail · "*"familiar overlay off (unreadable"* ]] \
    && ok "overlay: $3 is unreadable, fails the audit, no hang (rc $(cat "$r/rc"))" || bad "overlay $3: rc $(cat "$r/rc") '$L'"
}
mk_dir() { mkdir -p "$1"; }
mk_fifo() { mkfifo "$1"; }
mk_noread() { printf '{}\n' > "$1"; chmod 000 "$1"; }
ovsp ov-dir mk_dir "a directory"
ovsp ov-fifo mk_fifo "a named pipe"
mk_dangle() { ln -s "$1.gone" "$1"; }
ovsp ov-dangle mk_dangle "a link to nothing"
if [ "$(id -u)" != 0 ]; then ovsp ov-noread mk_noread "a file with no read permission"
else echo "  SKIP: overlay with no read permission (root reads it anyway)"; fi
# the hermetic half: test-gates.sh no longer reads the plugin root's overlay
# (its own fixtures under a temp root may still be called config.familiar.json: only the plugin root's is the host's)
grep -qE '\$\{?ROOT\}?/config\.familiar\.json' "$ROOT/tests/test-gates.sh" && bad "test-gates.sh still reads \$ROOT/config.familiar.json (a suite reading the host it runs on)" || ok "test-gates.sh does not read the host overlay"

echo "─────────────────────────────────────────"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ]
