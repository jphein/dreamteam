#!/usr/bin/env bash
# dreamteam — tests for scripts/local-gate-status.sh: a gate verdict becomes a GitHub commit status (context local-gate)
# through `gh api`, which is stubbed on PATH and records its argv; nothing reaches GitHub. Exit 0 = all pass.
set -uo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"; S="$DIR/scripts/local-gate-status.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS: $1"; }; bad() { fail=$((fail+1)); echo "FAIL: $1${2:+ — $2}"; }
mkdir -p "$T/bin"; cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
# the repo's visibility read (repos/<o>/<r> --jq .private): GH_PRIVATE (default true: a private repo, the host named),
# GH_VIS_FAIL=1 refuses it; only the status POST is recorded in GH_ARGV
case " $* " in *" --jq .private "*)
  [ -n "${GH_VIS_FAIL:-}" ] && { echo '{"message":"Not Found","status":"404"}' >&2; exit 1; }
  printf '%s\n' "${GH_PRIVATE-true}"; exit 0 ;; esac
printf '%s\n' "$@" > "$GH_ARGV"
[ -n "${GH_FAIL:-}" ] && { echo '{"message":"Not Found","status":"404"}' >&2; exit 1; }
echo "local-gate success id 1234567"
STUB
cat > "$T/bin/hostname" <<'STUB'
#!/usr/bin/env bash
echo testhost
STUB
chmod +x "$T/bin/gh" "$T/bin/hostname"
sha=0123456789abcdef0123456789abcdef01234567
run() { : > "$T/argv"; (PATH="$T/bin:$PATH" GH_ARGV="$T/argv" "$@" bash "$S" "${ARGS[@]}" > "$T/out" 2> "$T/err"); echo $?; }
argv() { tr '\n' ' ' < "$T/argv"; }

ARGS=(jphein/forge-gateway "$sha" success "tests/test-keys-argv.sh" 0); r=$(run env)
[ "$r" = 0 ] && ok "a green gate posts and exits 0" || bad "green exit" "rc $r: $(cat "$T/err")"
a=$(argv)
case "$a" in *"-X POST repos/jphein/forge-gateway/statuses/$sha "*) ok "REST: POST repos/<owner/repo>/statuses/<full sha>" ;; *) bad "endpoint" "$a" ;; esac
case "$a" in *"state=success"*) ok "state=success carried as given" ;; *) bad "state" "$a" ;; esac
case "$a" in *"context=local-gate"*) ok "context is local-gate (the mark the merge step reads)" ;; *) bad "context" "$a" ;; esac
case "$a" in *"description=testhost: tests/test-keys-argv.sh rc 0 ("*) ok "description = host: suite rc N (stamp)" ;; *) bad "description" "$a" ;; esac
case "$a" in *"target_url"*) bad "no target_url when none given" "$a" ;; *) ok "no target_url field when none is given" ;; esac
grep -q "jphein/forge-gateway@${sha:0:12} ← local-gate success id 1234567" "$T/out" && ok "stdout names repo@sha12 and gh's answer" || bad "stdout" "$(cat "$T/out")"

ARGS=(jphein/forge-gateway "$sha" failure "go test ./..." 1 https://plan.realm.watch/flow/427260a7); r=$(run env)
a=$(argv); [ "$r" = 0 ] && case "$a" in *"state=failure"*"target_url=https://plan.realm.watch/flow/427260a7"*) ok "a red gate posts failure with the target url" ;; *) bad "failure+url" "$a" ;; esac || bad "failure exit" "rc $r"

long=$(printf 'x%.0s' $(seq 1 200)); ARGS=(jphein/x "$sha" success "$long" 0); r=$(run env); a=$(argv)
d=$(grep -m1 -o 'description=.*' "$T/argv"); [ "${#d}" -le $((140+12)) ] && ok "the description is cut to GitHub's 140 chars" || bad "140 cut" "${#d}"

ARGS=(jphein/x "${sha:0:12}" success s 0); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && grep -q "40-hex" "$T/err" && ok "a short sha is refused (exit 2, nothing posted)" || bad "short sha" "rc $r"
ARGS=(jphein/x "$sha" green s 0); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "an unknown state is refused (exit 2, nothing posted)" || bad "state refusal" "rc $r"
ARGS=(jphein/x "$sha" success s rc0); r=$(run env); [ "$r" = 2 ] && ok "a non-numeric rc is refused (exit 2)" || bad "rc refusal" "rc $r"
ARGS=(jphein "$sha" success s 0); r=$(run env); [ "$r" = 2 ] && ok "a repo without owner/ is refused (exit 2)" || bad "repo refusal" "rc $r"
ARGS=(jphein/x "$sha" success s 0 'javascript:alert(1)'); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "a non-http target url is refused (exit 2, nothing posted)" || bad "url refusal" "rc $r"
ARGS=(jphein/x "$sha" success s 0); r=$(run env GH_FAIL=1); [ "$r" = 3 ] && grep -q "gh refused the status on jphein/x@${sha:0:12}" "$T/err" && ok "a refused POST exits 3 with gh's answer on stderr" || bad "gh failure" "rc $r: $(cat "$T/err")"
ARGS=(); r=$(run env); [ "$r" = 2 ] && ok "no arguments: usage, exit 2" || bad "usage" "rc $r"
# --ran-on HOST: the gate ran on a lane host (heavy-run on serialhub) and the status is posted from another (familiar).
# The status must name the host the suite ran on, and say where it was posted from when the two differ (friction e46c651).
ARGS=(--ran-on serialhub jphein/x "$sha" success "tests/run.sh" 0); r=$(run env); a=$(argv)
[ "$r" = 0 ] && case "$a" in *"description=serialhub (via testhost): tests/run.sh rc 0 ("*) ok "--ran-on: description names the host the suite ran on, then the posting host" ;; *) bad "--ran-on description" "rc $r: $a $(cat "$T/err")" ;; esac || bad "--ran-on exit" "rc $r: $(cat "$T/err")"
grep -q "serialhub (via testhost): tests/run.sh rc 0" "$T/out" && ok "--ran-on: stdout carries the same description" || bad "--ran-on stdout" "$(cat "$T/out")"
ARGS=(--ran-on=serialhub jphein/x "$sha" success s 0); r=$(run env); a=$(argv)
[ "$r" = 0 ] && case "$a" in *"description=serialhub (via testhost): s rc 0 ("*) ok "--ran-on=HOST form works the same" ;; *) bad "--ran-on= form" "$a" ;; esac || bad "--ran-on= exit" "rc $r: $(cat "$T/err")"
ARGS=(--ran-on testhost jphein/x "$sha" success s 0); r=$(run env); a=$(argv)
case "$a" in *"description=testhost: s rc 0 ("*) ok "--ran-on the posting host itself: no '(via …)'" ;; *) bad "--ran-on same host" "$a" ;; esac
long=$(printf 'y%.0s' $(seq 1 200)); ARGS=(--ran-on serialhub jphein/x "$sha" success "$long" 0); r=$(run env)
d=$(grep -m1 -o 'description=.*' "$T/argv"); case "$d" in "description=serialhub (via testhost): y"*) [ "${#d}" -le $((140+12)) ] && ok "--ran-on with a long suite: the host survives the 140 cut" || bad "--ran-on 140" "${#d}" ;; *) bad "--ran-on long prefix" "$d" ;; esac
ARGS=(--ran-on 'bad host' jphein/x "$sha" success s 0); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && grep -q "ran-on" "$T/err" && ok "--ran-on with a malformed host is refused (exit 2, nothing posted)" || bad "--ran-on bad host" "rc $r: $(cat "$T/err")"
ARGS=(--ran-on '-x' jphein/x "$sha" success s 0); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "--ran-on with a flag-like value is refused (exit 2, nothing posted)" || bad "--ran-on -x" "rc $r"
ARGS=(--ran-on); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "--ran-on with no value: usage, exit 2" || bad "--ran-on no value" "rc $r"
ARGS=(jphein/x "$sha" success s 0 --ran-on); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "--ran-on after the positionals is refused (exit 2), never taken as the url" || bad "--ran-on trailing" "rc $r"
# --json and --dry-run (dreamteam#199: the plan calls only tools with a machine-readable answer and a preview for anything that mutates)
ARGS=(--json jphein/forge-gateway "$sha" success "tests/run.sh" 0); r=$(run env)
[ "$r" = 0 ] && jq -e --arg sha "$sha" '.ok == true and .dry_run == false and .repo == "jphein/forge-gateway" and .sha == $sha and .state == "success" and .context == "local-gate" and (.description | startswith("testhost: tests/run.sh rc 0 (")) and .target_url == null and .host == "testhost" and .ran_on == null and .id == 1234567' "$T/out" >/dev/null && [ "$(wc -l < "$T/out")" = 1 ] && ok "--json: one object on stdout with the posted status and gh's id" || bad "--json" "rc $r: $(cat "$T/out") $(cat "$T/err")"
case "$(argv)" in *"-X POST repos/jphein/forge-gateway/statuses/$sha "*"state=success"*) ok "--json posts the same status" ;; *) bad "--json post" "$(argv)" ;; esac
ARGS=(--ran-on serialhub --json jphein/x "$sha" failure s 1 https://plan.realm.watch/flow/1); r=$(run env)
[ "$r" = 0 ] && jq -e '.ran_on == "serialhub" and .target_url == "https://plan.realm.watch/flow/1" and .state == "failure" and (.description | startswith("serialhub (via testhost): s rc 1 ("))' "$T/out" >/dev/null && ok "--json with --ran-on and a url, options in any order" || bad "--json ran-on" "rc $r: $(cat "$T/out") $(cat "$T/err")"
ARGS=(--json jphein/x "$sha" success s 0); r=$(run env GH_FAIL=1)
[ "$r" = 3 ] && jq -e '.ok == false and .code == 3 and (.error | test("gh refused"))' "$T/out" >/dev/null && grep -q "gh refused" "$T/err" && ok "--json: a refused POST is exit 3, an error object on stdout and the message on stderr" || bad "--json gh fail" "rc $r: $(cat "$T/out")"
ARGS=(--json jphein/x "${sha:0:12}" success s 0); r=$(run env)
[ "$r" = 2 ] && [ ! -s "$T/argv" ] && jq -e '.ok == false and .code == 2' "$T/out" >/dev/null && ok "--json: a usage refusal is exit 2 with an error object, nothing posted" || bad "--json usage" "rc $r: $(cat "$T/out")"
ARGS=(--dry-run jphein/x "$sha" success "tests/run.sh" 0); r=$(run env)
[ "$r" = 0 ] && [ ! -s "$T/argv" ] && grep -q "dry run, nothing posted" "$T/out" && grep -q "testhost: tests/run.sh rc 0 (" "$T/out" && ok "--dry-run: validated, the description shown, gh never called" || bad "--dry-run" "rc $r: $(argv) $(cat "$T/out")"
ARGS=(--dry-run --json jphein/x "$sha" pending s 0); r=$(run env)
[ "$r" = 0 ] && [ ! -s "$T/argv" ] && jq -e '.ok == true and .dry_run == true and .id == null and .state == "pending"' "$T/out" >/dev/null && ok "--dry-run --json: the object that would be posted, gh never called" || bad "--dry-run --json" "rc $r: $(cat "$T/out")"
ARGS=(--dry-run jphein/x "$sha" green s 0); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "--dry-run still refuses a bad state (exit 2)" || bad "--dry-run refusal" "rc $r"
mkdir -p "$T/nojq"; printf '#!/bin/sh\nexit 127\n' > "$T/nojq/jq"; chmod +x "$T/nojq/jq"
ARGS=(--json jphein/x "$sha" success s 0); r=$(run env PATH="$T/nojq:$T/bin:$PATH")
[ "$r" = 5 ] && [ ! -s "$T/argv" ] && ok "--json with no working jq: exit 5 before anything is posted" || bad "--json no jq" "rc $r: $(argv) $(cat "$T/err")"
ARGS=(--frob jphein/x "$sha" success s 0); r=$(run env); [ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "an unknown option: usage, exit 2" || bad "unknown option" "rc $r"
# a PUBLIC repo's status never names an internal host (the posting host, the --ran-on host, or one in the suite or
# target url): the description says "lane host". Public, or a visibility read that fails or answers anything but true
# or false, is treated as public (fail closed); a private repo keeps the real host.
ARGS=(--ran-on hostA jphein/x "$sha" success "tests/run.sh" 0); r=$(run env GH_PRIVATE=false); a=$(argv)
[ "$r" = 0 ] && case "$a" in *"description=lane host: tests/run.sh rc 0 ("*) ok "public repo: --ran-on host replaced by 'lane host'" ;; *) bad "public ran-on" "rc $r: $a" ;; esac || bad "public ran-on exit" "rc $r: $(cat "$T/err")"
case "$a" in *hostA*|*testhost*) bad "public: no host name anywhere in the status" "$a" ;; *) ok "public: neither the ran-on nor the posting host is in the status" ;; esac
ARGS=(jphein/x "$sha" success s 0); r=$(run env GH_PRIVATE=false); a=$(argv)
case "$a" in *"description=lane host: s rc 0 ("*) ok "public repo, no --ran-on: the posting host is replaced too" ;; *) bad "public posting host" "rc $r: $a" ;; esac
ARGS=(--ran-on hostA jphein/x "$sha" success s 0); r=$(run env GH_VIS_FAIL=1); a=$(argv)
[ "$r" = 0 ] && case "$a" in *"description=lane host: s rc 0 ("*) ok "visibility read refused: treated as public (fail closed), still posted" ;; *) bad "vis fail" "rc $r: $a" ;; esac || bad "vis fail exit" "rc $r: $(cat "$T/err")"
ARGS=(--ran-on hostA jphein/x "$sha" success s 0); r=$(run env GH_PRIVATE=); a=$(argv)
case "$a" in *"description=lane host: s rc 0 ("*) ok "visibility answer empty: treated as public" ;; *) bad "vis empty" "rc $r: $a" ;; esac
ARGS=(--ran-on hostA jphein/x "$sha" success s 0); r=$(run env GH_PRIVATE=maybe); a=$(argv)
case "$a" in *"description=lane host: s rc 0 ("*) ok "visibility answer not true/false: treated as public" ;; *) bad "vis junk" "rc $r: $a" ;; esac
ARGS=(--ran-on hostA jphein/x "$sha" success s 0); r=$(run env GH_PRIVATE=true); a=$(argv)
case "$a" in *"description=hostA (via testhost): s rc 0 ("*) ok "private repo: the real hosts stay" ;; *) bad "private" "rc $r: $a" ;; esac
ARGS=(--ran-on hostA jphein/x "$sha" success "heavy-run on hostA from TESTHOST: make test" 0); r=$(run env GH_PRIVATE=false); a=$(argv)
case "$a" in *hostA*|*[Tt][Ee][Ss][Tt][Hh][Oo][Ss][Tt]*) bad "public: a host named in the suite text is replaced" "$a" ;; *"description=lane host: heavy-run on lane host from lane host: make test rc 0"*) ok "public: a host named in the suite text is replaced" ;; *) bad "public suite scrub" "$a" ;; esac
ARGS=(--ran-on hostA jphein/x "$sha" success s 0 http://hostA:8080/log); r=$(run env GH_PRIVATE=false)
[ "$r" = 2 ] && [ ! -s "$T/argv" ] && grep -q "internal host" "$T/err" && ok "public: a target url on an internal host is refused (exit 2, nothing posted)" || bad "public url host" "rc $r: $(argv) $(cat "$T/err")"
ARGS=(jphein/x "$sha" success s 0 http://10.1.2.3/log); r=$(run env GH_PRIVATE=false)
[ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "public: a target url on a private address is refused" || bad "public url ip" "rc $r: $(argv)"
ARGS=(jphein/x "$sha" success s 0 http://buildbox/log); r=$(run env GH_PRIVATE=false)
[ "$r" = 2 ] && [ ! -s "$T/argv" ] && ok "public: a target url on a one-label host is refused" || bad "public url label" "rc $r: $(argv)"
ARGS=(jphein/x "$sha" success s 0 https://github.com/jphein/x/pull/7); r=$(run env GH_PRIVATE=false); a=$(argv)
[ "$r" = 0 ] && case "$a" in *"target_url=https://github.com/jphein/x/pull/7"*) ok "public: a public target url is kept" ;; *) bad "public url kept" "$a" ;; esac || bad "public url kept exit" "rc $r"
ARGS=(--ran-on hostA jphein/x "$sha" success s 0 http://hostA:8080/log); r=$(run env GH_PRIVATE=true); a=$(argv)
[ "$r" = 0 ] && case "$a" in *"target_url=http://hostA:8080/log"*) ok "private: an internal target url is allowed" ;; *) bad "private url" "$a" ;; esac || bad "private url exit" "rc $r: $(cat "$T/err")"
ARGS=(--ran-on hostA --json jphein/x "$sha" success s 0); r=$(run env GH_PRIVATE=false)
[ "$r" = 0 ] && jq -e '.visibility == "public" and (.description | startswith("lane host: s rc 0 (")) and (.description | test("hostA|testhost") | not)' "$T/out" >/dev/null && ok "--json on a public repo: visibility public, the description generic" || bad "--json public" "rc $r: $(cat "$T/out")"
ARGS=(--ran-on hostA --dry-run jphein/x "$sha" success s 0); r=$(run env GH_PRIVATE=false)
[ "$r" = 0 ] && [ ! -s "$T/argv" ] && grep -q "lane host: s rc 0 (" "$T/out" && ! grep -q hostA "$T/out" && ok "--dry-run on a public repo: the generic description shown, nothing posted" || bad "dry public" "rc $r: $(cat "$T/out")"

grep -q "rc=\$?" "$S" || grep -q "never through a pipe" "$S" && ok "the header says the rc is captured, never read through a pipe" || bad "header rule"
! grep -q "graphql" "$S" && ok "REST only, no GraphQL" || bad "graphql"

echo "local-gate-status: $pass passed, $fail failed"
[ "$fail" = 0 ]
