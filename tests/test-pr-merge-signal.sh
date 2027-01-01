#!/usr/bin/env bash
# Tests for pr-merge.sh's temp files under a signal (Flow 2740076c; smol on dt#810, 8184099550): a HUP, INT or TERM sent to
# the script's whole process group while it waits inside a temp file's window (the file-list read, the stamp's signature
# check, the merge call) leaves nothing behind in TMPDIR. bash runs its EXIT trap when a TERM or INT ends it, but a group
# HUP beat it (the file-list file was left in 59/189 runs), and the signature and merge windows had no trap at all. A stub
# `gh` (and `ssh-keygen` for the signature window) says when it is inside the window, then sleeps; the test signals the
# group there. No network, nothing is merged.
set -uo pipefail
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
t=$(mktemp -d "${TMPDIR:-/tmp}/prmsig.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56
mkdir -p "$t/bin" "$t/kbin" "$t/tmp"
cat > "$t/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  *"/compare/"*|*"/pulls/7/files"*)
    if [ "${WIN-}" = list ]; then : > "$T/in"; sleep 20; fi
    cat "$T/files" ;;
  *"/issues/7/comments"*) printf 'page\nc'; printf '%s' "$SS" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*)
    if [ "${WIN-}" = merge ]; then : > "$T/in"; sleep 20; fi
    printf 'true\tmerged\t9999999999999999999999999999999999999999\n' ;;
  *"--jq .changed_files"*) echo 2 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in *default_branch*) printf 'title\t7\tbr\tmain\t%s\tmain\n' "$HEAD" ;; *) printf 'title\t7\tbr\tmain\t%s\n' "$HEAD" ;; esac ;;
  *"/commits/main"*) echo 1111111111 ;;
esac
FAKE
# the signature window: a stub ssh-keygen that says it is inside, then sleeps (only on PATH for that window). Short: it runs
# under `timeout`, which puts itself in its own process group, so the group signal never reaches it and bash runs its trap
# only once the stub is done (a real ssh-keygen -Y verify returns at once)
printf '#!/bin/sh\n: > "$T/in"; sleep 2; exit 1\n' > "$t/kbin/ssh-keygen"
chmod +x "$t/bin/gh" "$t/kbin/ssh-keygen"; printf '#!/bin/sh\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
printf 'src/app.py\ndocs/README.md\n' > "$t/files"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir (Flow 9358f391)
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD")
export T="$t" HEAD SS DREAMTEAM_PR_GATE="$t/gate"
unset DREAMTEAM_GH

# hit <window> <signal>: run the script in its own session (SIGINT back to default: a background job of a non-interactive
# shell starts with it ignored, and bash cannot trap a signal ignored at entry), wait until the stub is inside the window,
# signal the whole group, wait for it. Sets LEFT (what is left in TMPDIR) and REACHED (1 when the stub was inside).
hit() {
  local w=$1 sig=$2 p i path="$t/bin:$PATH"
  [ "$w" = keygen ] && path="$t/kbin:$path"
  rm -f "$t/in"; rm -rf "${t:?}/tmp"; mkdir -p "$t/tmp"
  WIN=$w TMPDIR="$t/tmp" PATH="$path" python3 -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' bash "$M" o/r 7 >/dev/null 2>&1 &
  p=$!; REACHED=0
  for i in $(seq 1 100); do [ -e "$t/in" ] && { REACHED=1; break; }; sleep 0.1; done
  sleep 0.05
  kill "-$sig" -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
  LEFT=$(find "$t/tmp" -mindepth 1 -maxdepth 1 -printf '%f ' 2>/dev/null)
}

for w in list keygen merge; do
  for sig in HUP TERM INT; do
    case $sig in HUP) n=20 ;; *) n=6 ;; esac
    left=0; missed=0; ex=""
    for _ in $(seq 1 "$n"); do
      hit "$w" "$sig"
      [ "$REACHED" = 1 ] || missed=$((missed+1))
      [ -z "$LEFT" ] || { left=$((left+1)); ex=$LEFT; }
    done
    [ "$missed" = 0 ] && [ "$left" = 0 ] && ok "$w window, $sig to the group x$n: nothing left in TMPDIR" \
      || bad "$w window, $sig to the group: left in $left/$n runs (e.g. $ex), stub not reached in $missed"
  done
done

# control: no signal, the same harness runs to the end (merged) and leaves nothing (so the rows above test the windows)
rm -rf "${t:?}/tmp"; mkdir -p "$t/tmp"
out=$(TMPDIR="$t/tmp" PATH="$t/bin:$PATH" bash "$M" o/r 7 2>&1); rc=$?
[ "$rc" = 0 ] && [ -z "$(find "$t/tmp" -mindepth 1 2>/dev/null)" ] && ok "control: no signal, merged, nothing left in TMPDIR" \
  || bad "control [$rc $(find "$t/tmp" -mindepth 1 -printf '%f ' 2>/dev/null) ${out:0:200}]"

[ "$fails" = 0 ] && echo "pr-merge-signal: all ok" || echo "pr-merge-signal: $fails FAILED"
exit "$fails"
