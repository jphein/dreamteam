#!/usr/bin/env bash
# Tests for cascade.sh's per-PR local-gate pass-through: --gate-rc <pr>=0 --suite <pr>=<cmd> [--ran-on <pr>=<host>].
# pr-merge.sh refuses --gated-sha alone (first on a sensitive path only, since Flow fb20a266 on every PR; it needs --gate-rc 0 --suite, the
# full-suite line), and cascade.sh always merges with --gated-sha, so before this a sensitive PR could not merge
# through the cascade at all. The pass-through hands those flags to pr-merge.sh for the one PR they name. Without
# them a sensitive PR still stops (fail-closed). The real pr-merge.sh runs against a fake gh; a fake gate and a fake
# local-gate-status.sh record what they were asked. No network, nothing is merged or posted for real.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
C="$ROOT/scripts/cascade.sh"
[ -n "${CASCADE_SCRIPT-}" ] && C=$CASCADE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/cascadelg.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
. "$(dirname "$0")/lib/merger-map.sh"; merger_map_for_tests "$t" o/r   # pr-merge.sh merges only for a listed merger (practice 11)
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
MERGE40=9999999999999999999999999999999999999999
TREE=7777777777777777777777777777777777777777
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/pulls/8 "*".state"*) printf 'open\tfalse\tbr\tmain\t%s\tanother change\n' "$HEAD" ;;
  *"/pulls/7 "*".state"*) printf 'open\tfalse\tbr\tmain\t%s\ta change\n' "$HEAD" ;;           # the cascade's read
  *"/compare/main...br "*) echo 0 ;;                                                       # behind_by: up to date
  *"/compare/main...$HEAD"*) cat "$T/files" ;;                                             # pr-merge's file list
  *"/issues/7/comments"*) printf 'page\nc'; printf '%s' "$SS7" | base64 -w0; echo ;;
  *"/issues/8/comments"*) printf 'page\nc'; printf '%s' "$SS8" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tPull Request successfully merged\t%s\n' "$MERGE40" ;;
  *"/commits/$MERGE40"*".commit.tree.sha"*) echo "$TREE" ;;
  *"/commits/$HEAD"*".commit.tree.sha"*) echo "$TREE" ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/8"*) case "$*" in *default_branch*) printf 'title\t8\tbr\tmain\t%s\tmain\to/r\n' "$HEAD" ;; *) printf 'title\t8\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;   # pr-merge.sh's base check reads .base.repo.default_branch (#747)
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\to/r\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;
  *"/commits/HEAD"*) echo "$MERGE40" ;;
  *"/commits/main"*) echo "$MERGE40" ;;
esac
FAKE
cat > "$t/lgs" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$T/lgs-args"; echo called >> "$T/lgs-calls"
FAKE
printf '#!/bin/sh\nexit 0\n' > "$t/gate"
chmod +x "$t/gh" "$t/lgs" "$t/gate"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS7=$(sen_stamp o/r 7 "$HEAD"); SS8=$(sen_stamp o/r 8 "$HEAD")
export T="$t" HEAD SS7 SS8 MERGE40 TREE DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/lgs"
run(){ : > "$t/calls"; rm -f "$t/lgs-args" "$t/lgs-calls"; out=$(bash "$C" "$@" 2>&1); rc=$?; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }
posted(){ [ -s "$t/lgs-calls" ]; }
api_calls(){ [ -s "$t/calls" ]; }

printf 'hooks/example-guard.sh\n' > "$t/files"                       # a sensitive path

run o/r 7
[ "$rc" = 2 ] && ! merged && ! posted && grep -q -- "--gate-rc 7=0 --suite" <<<"$out" \
  && ok "a sensitive PR without the pass-through stops (exit 2), merges nothing and names the per-PR form" \
  || bad "fail-closed [$rc] out=$out"

run --gate-rc 7=0 --suite "7=bash tests/run-all.sh" --suite-sha 7=$HEAD --ran-on 7=build-1 o/r 7
want=$(printf '%s\n' --ran-on build-1 o/r "$MERGE40" success "bash tests/run-all.sh" 0 "https://github.com/o/r/pull/7")
[ "$rc" = 0 ] && merged && posted && [ "$(cat "$t/lgs-args" 2>/dev/null)" = "$want" ] \
  && ok "with --gate-rc/--suite/--ran-on for that PR it merges, and the suite line reaches local-gate-status" \
  || bad "pass-through [$rc] args=$(tr '\n' '|' < "$t/lgs-args" 2>/dev/null) out=$out"

run --gate-rc 7=0 --suite "7=make check" --suite-sha "7=${HEAD^^}" o/r 7
want=$(printf '%s\n' o/r "$MERGE40" success "make check" 0 "https://github.com/o/r/pull/7")
[ "$rc" = 0 ] && merged && [ "$(cat "$t/lgs-args" 2>/dev/null)" = "$want" ] \
  && ok "--ran-on is optional, as in pr-merge.sh" || bad "no ran-on [$rc] args=$(tr '\n' '|' < "$t/lgs-args" 2>/dev/null)"

run --gate-rc 8=0 --suite "8=make check" --suite-sha 8=$HEAD o/r 7
[ "$rc" = 2 ] && ! api_calls && ok "a pass-through for a PR not in the queue is a usage error before any API call" \
  || bad "stray PR [$rc] calls=$(wc -l < "$t/calls")"

run --suite "7=make check" --suite-sha 7=$HEAD o/r 7
[ "$rc" = 2 ] && ! api_calls && ok "--suite without --gate-rc for the same PR is a usage error before any API call" \
  || bad "half pair [$rc]"

run --gate-rc 7=0 --suite-sha 7=$HEAD --ran-on 7=build-1 o/r 7
[ "$rc" = 2 ] && ! api_calls && ok "the rest without --suite is a usage error before any API call" \
  || bad "no suite [$rc]"

run --gate-rc 7=1 --suite "7=make check" --suite-sha 7=$HEAD o/r 7
[ "$rc" = 2 ] && ! api_calls && ok "a failing local gate (--gate-rc 7=1) never merges: usage error before any API call" \
  || bad "rc 1 [$rc]"

# each value is given once and its other half is good, so only that value's own check can refuse it
A=(--suite-sha 7=$HEAD) G=(--gate-rc 7=0 "${A[@]}") U=(--suite "7=make check")
R=("${U[@]}" "${A[@]}")
refused(){ local why=$1; shift; run "$@" o/r 7; [ "$rc" = 2 ] && ! api_calls && ok "refused before any API call: $why" || bad "$why [$rc]"; }
refused "--gate-rc with no =" "${R[@]}" --gate-rc 7
refused "--gate-rc with no PR" "${U[@]}" "${G[@]}" --gate-rc =0
refused "--gate-rc with a PR that is not a number" "${U[@]}" "${G[@]}" --gate-rc x=0
refused "--gate-rc with a leading zero" "${U[@]}" "${G[@]}" --gate-rc 07=0
refused "--gate-rc with no value" "${R[@]}" --gate-rc 7=
refused "--gate-rc with a word" "${R[@]}" --gate-rc 7=ok
refused "--suite with no =" "${G[@]}" --suite 7
refused "--suite empty" "${G[@]}" --suite 7=
refused "--suite blank" "${G[@]}" --suite "7=   "
refused "--suite that is a flag" "${G[@]}" --suite 7=-x
refused "--suite of two lines" "${G[@]}" --suite $'7=make\ncheck'
P=(--gate-rc 7=0 "${U[@]}")
refused "no --suite-sha" "${P[@]}"
refused "--suite-sha short" "${P[@]}" --suite-sha 7=${HEAD:0:12}
refused "--suite-sha of 40 chars, not hex" "${P[@]}" --suite-sha 7=${HEAD:0:39}g
refused "--suite-sha twice" "${P[@]}" "${A[@]}" "${A[@]}"
refused "--ran-on that is not a host name" "${G[@]}" "${U[@]}" --ran-on 7=-x
refused "--gate-rc twice" "${U[@]}" "${G[@]}" --gate-rc 7=0
refused "--suite twice" "${G[@]}" "${U[@]}" --suite 7=again
refused "--ran-on twice" "${G[@]}" "${U[@]}" --ran-on 7=a --ran-on 7=b

OLD=1111111111111111111111111111111111111111
for d in "" --dry-run; do
  run $d --gate-rc 7=0 --suite "7=make check" --suite-sha 7=$OLD o/r 7
  [ "$rc" = 2 ] && ! merged && ! posted && grep -q "ran at $OLD, the head is $HEAD" <<<"$out" \
    && ok "a suite that ran at another head merges nothing (exit 2) and both shas are named ${d:-}" || bad "stale suite ${d:-} [$rc] out=$out"
done

run --gate-rc 7=0 --suite "7=make check" --suite-sha 7=$HEAD o/r 7 8
[ "$rc" = 2 ] && [ "$(grep -c -- "-X PUT" "$t/calls")" = 1 ] && grep -q -- "-X PUT.*/pulls/7/merge" "$t/calls" && grep -q -- "--gate-rc 8=0 --suite" <<<"$out" \
  && ok "the line for #7 merges #7 alone; #8, sensitive with no line of its own, stops the cascade" || bad "two PRs [$rc] $(grep PUT "$t/calls") out=$out"

printf 'src/app.py\n' > "$t/files"                                   # an ordinary path
run o/r 7
[ "$rc" = 2 ] && ! merged && ! posted && grep -q -- "--gate-rc 7=0 --suite" <<<"$out" \
  && ok "an ordinary PR without its line stops too (exit 2) and names the form (Flow fb20a266)" || bad "ordinary [$rc] out=$out"
run --dry-run o/r 7
[ "$rc" = 0 ] && ! merged && grep -q "the real run stops here without --gate-rc 7=0" <<<"$out" \
  && ok "a dry run without the line says the real run would stop" || bad "dry without its line [$rc] out=$out"
run --dry-run --gate-rc 7=0 --suite "7=make check" --suite-sha 7=$HEAD o/r 7
[ "$rc" = 0 ] && ! merged && grep -q "DRY RUN: would merge" <<<"$out" && ! grep -q "the real run stops" <<<"$out" \
  && ok "a dry run with the line says only that it would merge" || bad "dry with its line [$rc] out=$out"
run --gate-rc 7=0 --suite "7=make check" --suite-sha 7=$HEAD o/r 7
[ "$rc" = 0 ] && merged && posted && ok "an ordinary PR with its line merges" || bad "ordinary with its line [$rc] out=$out"

echo "── $fails failure(s)"
[ "$fails" = 0 ]
