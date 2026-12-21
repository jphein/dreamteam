#!/usr/bin/env bash
# tests for scripts/gh-paced.sh: GitHub writes paced through one host-wide bucket, reads untouched, one retry after
# a secondary-rate-limit 403. A fake gh records each call (time, args) and answers as its mode says; no real gh runs.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GP="$ROOT/scripts/gh-paced.sh"
T="$(mktemp -d 2>/dev/null)"; [ -n "$T" ] && [ -d "$T" ] || { echo "FAIL: no temp dir"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
pass=0 fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }

# the fake gh: one line per call in $T/calls ("<epoch.ns> <args>"); FAKE_MODE picks the answer
cat > "$T/gh" <<'EOF'
#!/bin/bash
printf '%s %s\n' "$(date +%s.%N)" "$*" >> "$FAKE_DIR/calls"
n=$(wc -l < "$FAKE_DIR/calls")
case "${FAKE_MODE:-ok}" in
  ok) echo '{"ok":1}'; exit 0 ;;
  fail422) echo '{"message":"Validation Failed"}'; echo 'gh: Validation Failed (HTTP 422)' >&2; exit 4 ;;
  limit-once)
    if [ "$n" = 1 ]; then
      echo '{"message":"You have exceeded a secondary rate limit and have been temporarily blocked from content creation."}'
      echo 'gh: You have exceeded a secondary rate limit (HTTP 403)' >&2; exit 1
    fi
    echo '{"ok":2}'; exit 0 ;;
  limit-always)
    echo 'gh: You have exceeded a secondary rate limit and have been temporarily blocked from content creation. (HTTP 403)' >&2; exit 1 ;;
  limit-ra)
    if [ "$n" = 1 ]; then
      printf 'HTTP/2.0 403 Forbidden\nRetry-After: 1\n\n{"message":"You have exceeded a secondary rate limit"}\n'
      echo 'gh: You have exceeded a secondary rate limit (HTTP 403)' >&2; exit 1
    fi
    printf 'HTTP/2.0 201 Created\n\n{"ok":3}\n'; exit 0 ;;
  forbidden) echo 'gh: Resource not accessible by integration (HTTP 403)' >&2; exit 1 ;;
esac
EOF
chmod +x "$T/gh"

case_dir() { # fresh state + calls for one case
  C="$T/c$1"; rm -rf -- "$C"; mkdir -p "$C/state"; : > "$C/calls"
}
run() { # run gh-paced in the current case; extra env first
  env GH_PACED_GH="$T/gh" GH_PACED_STATE="$C/state" FAKE_DIR="$C" GH_PACED_GAP="${GAP:-0}" \
      GH_PACED_WINDOW="${WIN:-60}" GH_PACED_PER_WINDOW="${PERW:-20}" GH_PACED_HOLD="${HOLD:-600}" \
      FAKE_MODE="${MODE:-ok}" GH_PACED_WHO=test "$GP" "$@"
}
ncalls() { wc -l < "$C/calls"; }
nledger() { [ -f "$C/state/ledger" ] && wc -l < "$C/state/ledger" || echo 0; }
elapsed() { awk -v a="$1" -v b="$2" 'BEGIN{printf "%.3f", b-a}'; }
ge() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a>=b)}'; }

[ -x "$GP" ] || { bad "scripts/gh-paced.sh is missing or not executable"; echo "gh-paced: $pass passed, $fail failed"; exit 1; }

echo "== reads pass through: gh runs, nothing is taken from the bucket =="
i=0
for args in "api repos/o/r/pulls/1" "api -X GET repos/o/r/issues" "api --method=get repos/o/r" \
            "api graphql -f query={viewer{login}}" "pr view 3" "issue list" "api repos/o/r -H Accept:x --jq .x"; do
  i=$((i+1)); case_dir "r$i"
  # shellcheck disable=SC2086
  out=$(run $args); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '{"ok":1}' ] && [ "$(ncalls)" = 1 ] && [ "$(nledger)" = 0 ] && [ ! -e "$C/state/log" ] \
    && ok "read: gh $args" || bad "read: gh $args (rc=$rc out=$out calls=$(ncalls) ledger=$(nledger))"
done

echo "== writes take a token and are logged =="
printf '{"body":"x"}' > "$T/in.json"
printf 'mutation { addComment(input:{}) { clientMutationId } }' > "$T/mut.graphql"
i=0
for args in "api -X POST repos/o/r/issues/1/comments" "api --method=PATCH repos/o/r/issues/1" "api -XDELETE repos/o/r/labels/x" \
            "api repos/o/r/issues/1/comments -f body=x" "api repos/o/r/pulls --input $T/in.json" \
            "api -X PUT repos/o/r/pulls/2/merge" "api graphql -F query=@$T/mut.graphql" \
            "issue close 5" "pr merge 3 --squash" "pr create --title t" "label create due:x" "issue comment 5 --body x"; do
  i=$((i+1)); case_dir "w$i"
  # shellcheck disable=SC2086
  out=$(run $args); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '{"ok":1}' ] && [ "$(ncalls)" = 1 ] && [ "$(nledger)" = 1 ] && [ "$(wc -l < "$C/state/log")" = 1 ] \
    && ok "write: gh $args" || bad "write: gh $args (rc=$rc calls=$(ncalls) ledger=$(nledger))"
done
case_dir wq; run api graphql -f 'query=mutation { x }' >/dev/null
[ "$(nledger)" = 1 ] && ok "write: an inline graphql mutation" || bad "inline graphql mutation not paced (ledger $(nledger))"

echo "== the log names the endpoint, never a field value =="
case_dir log; run api repos/o/r/issues/9/comments -f body=SECRETWORD-not-logged >/dev/null
grep -q 'repos/o/r/issues/9/comments' "$C/state/log" && ! grep -q SECRETWORD "$C/state/log" \
  && ok "log line has the endpoint and no field value" || bad "log: $(cat "$C/state/log")"

echo "== the gap: one write per GAP seconds =="
case_dir gap; t0=$(date +%s.%N)
for _ in 1 2 3; do GAP=0.6 run api -X POST repos/o/r/x >/dev/null; done
d=$(elapsed "$t0" "$(date +%s.%N)")
ge "$d" 1.15 && ok "three writes with a 0.6 s gap took ${d}s (>= 1.2 less slack)" || bad "gap not kept: three writes in ${d}s"
d12=$(awk 'NR==1{a=$1} NR==2{printf "%.3f", $1-a}' "$C/calls")
ge "$d12" 0.55 && ok "the second call reached gh ${d12}s after the first" || bad "calls 1-2 only ${d12}s apart"

echo "== the window cap: PER_WINDOW writes per WINDOW seconds =="
case_dir win; t0=$(date +%s.%N)
for _ in 1 2 3; do WIN=1.5 PERW=2 run api -X POST repos/o/r/x >/dev/null; done
d13=$(awk 'NR==1{a=$1} NR==3{printf "%.3f", $1-a}' "$C/calls")
ge "$d13" 1.4 && ok "the third write waited for the window (${d13}s after the first)" || bad "window cap not kept: third call ${d13}s after the first"

echo "== the bucket is shared: two processes at once are still a gap apart =="
case_dir par
( GAP=0.8 run api -X POST repos/o/r/a >/dev/null ) & p1=$!
( GAP=0.8 run api -X POST repos/o/r/b >/dev/null ) & p2=$!
wait "$p1" "$p2"
dp=$(sort -n "$C/calls" | awk 'NR==1{a=$1} NR==2{printf "%.3f", $1-a}')
[ "$(ncalls)" = 2 ] && ge "$dp" 0.75 && ok "two concurrent writers reached gh ${dp}s apart" || bad "concurrent writers ${dp}s apart (calls $(ncalls))"

echo "== a secondary-rate-limit 403: host-wide hold, then ONE retry =="
case_dir lim; t0=$(date +%s.%N)
out=$(MODE=limit-once HOLD=1 run api -X POST repos/o/r/issues 2>"$C/err"); rc=$?
dl=$(awk 'NR==1{a=$1} NR==2{printf "%.3f", $1-a}' "$C/calls")
[ "$rc" = 0 ] && [ "$out" = '{"ok":2}' ] && [ "$(ncalls)" = 2 ] && ge "$dl" 0.95 \
  && ok "retried once after the hold (${dl}s), the retry's output and rc 0 are the caller's" || bad "limit-once: rc=$rc out=$out calls=$(ncalls) gap=${dl}"
grep -q 'holding every write on this host 1s' "$C/err" && ok "the hold is said on stderr" || bad "no hold line: $(cat "$C/err")"
[ -s "$C/state/hold-until" ] && ok "the hold is written for every lane (hold-until)" || bad "no hold-until file"
grep -q 'yes$' "$C/state/log" && ok "the log marks the write retried" || bad "log: $(cat "$C/state/log")"

case_dir hold; awk -v n="$(date +%s.%N)" 'BEGIN{printf "%.3f\n", n+1}' > "$C/state/hold-until"; t0=$(date +%s.%N)
run api -X POST repos/o/r/x >/dev/null; d=$(elapsed "$t0" "$(date +%s.%N)")
ge "$d" 0.9 && ok "another lane's write waits out a hold set by someone else (${d}s)" || bad "hold ignored: ${d}s"
case_dir holdr; awk -v n="$(date +%s.%N)" 'BEGIN{printf "%.3f\n", n+5}' > "$C/state/hold-until"; t0=$(date +%s.%N)
run api repos/o/r/x >/dev/null; d=$(elapsed "$t0" "$(date +%s.%N)")
ge 1 "$d" && ok "a read never waits for a hold (${d}s)" || bad "a read waited ${d}s"

case_dir ra; t0=$(date +%s.%N)
out=$(MODE=limit-ra HOLD=30 run api -i -X POST repos/o/r/issues 2>/dev/null); rc=$?
d=$(elapsed "$t0" "$(date +%s.%N)")
[ "$rc" = 0 ] && ge 5 "$d" && ge "$d" 0.9 && grep -q '"ok":3' <<<"$out" \
  && ok "a Retry-After of 1 s is used instead of the 30 s default (${d}s)" || bad "Retry-After: rc=$rc ${d}s out=$out"

case_dir again; out=$(MODE=limit-always HOLD=0.3 run api -X POST repos/o/r/issues 2>"$C/err"); rc=$?
[ "$rc" = 1 ] && [ "$(ncalls)" = 2 ] && grep -q 'secondary rate limit' "$C/err" \
  && ok "still limited after the retry: exactly 2 calls, gh's rc and stderr are the caller's" || bad "limit-always: rc=$rc calls=$(ncalls)"
# the retry is limited too (2026-12-18 18:35 live: the retry 600 s later was refused again): the host hold is renewed
# from the retry's time, so the next lane's write waits instead of hitting the limit at once
h=$(cat "$C/state/hold-until" 2>/dev/null); t2=$(awk 'NR==2{print $1}' "$C/calls")
awk -v h="${h:-0}" -v t="${t2:-0}" 'BEGIN{exit !(h+0 >= t+0.25)}' \
  && ok "a retry that is still limited renews the host hold from the retry (hold ends $(awk -v h="$h" -v t="$t2" 'BEGIN{printf "%.2f", h-t}')s after it)" \
  || bad "hold not renewed after a limited retry (hold-until ${h:-none}, retry at ${t2:-none})"
grep -q 'hold is renewed' "$C/err" && ok "the renewal is said on stderr" || bad "no renewal line: $(cat "$C/err")"

echo "== other failures are not retried =="
case_dir f422; out=$(MODE=fail422 run api -X POST repos/o/r/issues 2>"$C/err"); rc=$?
[ "$rc" = 4 ] && [ "$(ncalls)" = 1 ] && grep -q 'Validation Failed' <<<"$out" && grep -q 'HTTP 422' "$C/err" && [ ! -e "$C/state/hold-until" ] \
  && ok "a 422 is passed back as is (rc 4, stdout and stderr kept apart), no retry, no hold" || bad "422: rc=$rc calls=$(ncalls)"
case_dir f403; MODE=forbidden run api -X POST repos/o/r/issues >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$(ncalls)" = 1 ] && [ ! -e "$C/state/hold-until" ] \
  && ok "a plain 403 (not the rate limit) is not retried and sets no hold" || bad "plain 403: rc=$rc calls=$(ncalls)"

echo "== refusals: nothing is sent =="
case_dir bad; GAP=abc run api -X POST repos/o/r/x >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ "$(ncalls)" = 0 ] && ok "a non-numeric setting: rc 2, gh not called" || bad "bad setting: rc=$rc calls=$(ncalls)"
case_dir pw0; PERW=0 run api -X POST repos/o/r/x >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ "$(ncalls)" = 0 ] && ok "PER_WINDOW 0: rc 2, gh not called" || bad "per-window 0: rc=$rc calls=$(ncalls)"
case_dir ro; : > "$C/notadir"
env GH_PACED_GH="$T/gh" GH_PACED_STATE="$C/notadir/state" FAKE_DIR="$C" "$GP" api -X POST repos/o/r/x >/dev/null 2>&1; rc=$?
[ "$rc" = 75 ] && [ "$(ncalls)" = 0 ] && ok "an unusable state dir: rc 75, the write is NOT sent" || bad "state dir: rc=$rc calls=$(ncalls)"

echo "== a first word gh would not take: refused loudly, nothing sent (a lane passed 'git push' and believed it pushed) =="
i=0
for args in "git push origin HEAD" "gh pr create --title x" "./scripts/x.sh" "/usr/bin/gh pr view 1" "GH_TOKEN=x pr create"; do
  i=$((i+1)); case_dir nw$i
  # shellcheck disable=SC2086
  run $args > "$C/out" 2> "$C/err"; rc=$?
  first=${args%% *}
  [ "$rc" = 64 ] && [ "$(ncalls)" = 0 ] && [ "$(nledger)" = 0 ] && grep -q "not a gh command" "$C/err" \
    && grep -qF -- "$first" "$C/err" && [ ! -s "$C/out" ] \
    && ok "'$first …': rc 64, gh not called, stderr names it" || bad "'$args': rc=$rc calls=$(ncalls) err=$(head -c 200 "$C/err")"
done
case_dir nwgit; run git push > /dev/null 2> "$C/err"
grep -q "run git directly" "$C/err" && grep -q "not paced" "$C/err" \
  && ok "'git …': the refusal says to run git directly and that pushes are not paced" || bad "git hint: $(head -c 300 "$C/err")"
case_dir nwempty; run > /dev/null 2> "$C/err"; rc=$?
[ "$rc" = 64 ] && [ "$(ncalls)" = 0 ] && grep -q "usage" "$C/err" && ok "no arguments: rc 64 with the usage line" \
  || bad "no args: rc=$rc calls=$(ncalls)"
case_dir nwctl; run pr view 1 > /dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(ncalls)" = 1 ] && ok "control: 'pr view 1' still goes to gh" || bad "control: rc=$rc calls=$(ncalls)"
case_dir nwext; run my-extension do-thing > /dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(ncalls)" = 1 ] && ok "control: an unknown plain word (a gh extension) still goes to gh" || bad "extension: rc=$rc calls=$(ncalls)"

echo "gh-paced: $pass passed, $fail failed"
[ "$fail" = 0 ]
