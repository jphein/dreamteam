#!/usr/bin/env bash
# Tests for the train freeze (Flow 7d8ce926): while a repo's marker is set, pr-merge.sh merges into its default branch
# only the train's own PRs at the heads the train gated; everything else is refused (exit 23), stamped or not. The marker
# is written and removed by scripts/train-freeze.sh. A fake `gh` serves the PR, the stamp and the merge. No network, and
# never the real marker directory: DREAMTEAM_TRAIN_FREEZE_DIR is this test's own.
set -uo pipefail
S="$(cd "$(dirname "$0")/.." && pwd)/scripts"
M="${MERGE_SCRIPT:-$S/pr-merge.sh}"; F="${FREEZE_SCRIPT:-$S/train-freeze.sh}"
t=$(mktemp -d "${TMPDIR:-/tmp}/prmf.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
HEAD=abc1234def5678abc1234def5678abc1234def56; TIP=7777777777777777777777777777777777777777; H8=8888888888888888888888888888888888888888
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in
  *"/compare/"*) printf 'src/app.py\n' ;;
  *"/comments"*) printf 'page\nc'; printf '%s' "$SS" | base64 -w0; echo ;;
  *"-X PUT"*"/pulls/7/merge"*) printf 'true\tmerged\t9999999999999999999999999999999999999999\n' ;;
  *"--jq .changed_files"*) echo 1 ;;
  *"--jq .head.sha"*) echo "$HEAD" ;;
  *"/pulls/7"*) case "$*" in
      *default_branch*) printf 'title\t7\tbr\t%s\t%s\tmain\n' "$BASE" "$HEAD" ;;
      *) echo absent ;; esac ;;
  *"/commits/"*) echo 1111111111 ;;
esac
FAKE
chmod +x "$t/gh"
# the CI gate: GATE_DO, when set, is run while it "waits" (a train that starts during the gate)
printf '#!/usr/bin/env bash\n[ -z "${GATE_DO:-}" ] || eval "$GATE_DO"\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
. "$(dirname "$0")/lib/sen-stamp-key.sh"   # a THROWAWAY key in this test's temp dir
sen_stamp_key "$t/sk" || { echo "FAIL: no throwaway stamp key"; exit 1; }
SS=$(sen_stamp o/r 7 "$HEAD"); BASE=main
export T="$t" F HEAD SS BASE TIP H8 DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_TRAIN_FREEZE_DIR="$t/share/scratch/dreamteam/train-freeze"
unset ASK_WHO TMUX_PANE; export DREAMTEAM_TRAIN_FREEZE_WHO=tester
D=$DREAMTEAM_TRAIN_FREEZE_DIR; K="$D/o__r"
fresh(){ rm -rf "$t/share"; mkdir -p "$D"; }
run(){ : > "$t/calls"; out=$(bash "$M" "$@" "${ASKED:-o/r}" 7 2>&1); rc=$?; }
fz(){ fout=$(bash "$F" "$@" 2>&1); frc=$?; }
merged(){ grep -q -- "-X PUT" "$t/calls"; }
LG=(--gated-sha "$HEAD" --gate-rc 0 --suite "train cb1: a-z rc 0")

# no marker: unchanged
fresh; run
[ "$rc" = 0 ] && merged && ! grep -qi freeze <<<"$out" && ok "no marker: a stamped PR merges, nothing said (the control)" || bad "no marker [$rc $out]"
# a marker, a PR outside the train
fresh; fz set o/r cb1 "$TIP" "8=$H8"
[ "$frc" = 0 ] && [ -f "$K" ] && ok "train-freeze set writes the repo's marker" || bad "set [$frc $fout]"
run
[ "$rc" = 23 ] && ! merged && grep -q "cb1" <<<"$out" && grep -q "o/r#7 is not in" <<<"$out" && grep -qF "(#8)" <<<"$out" && grep -qi "stamp" <<<"$out" \
  && ok "a stamped PR outside the train: refused (23), nothing merged; the train, its PRs and the stamp are named" || bad "outside [$rc $out]"
run "${LG[@]}"; [ "$rc" = 23 ] && ! merged && ok "…with --gated-sha too" || bad "outside gated [$rc $out]"
run --dry-run; [ "$rc" = 23 ] && ! grep -q "would merge" <<<"$out" && ok "…and in a dry run" || bad "outside dry [$rc $out]"
GATE_DO='echo gated >> "$T/calls"' run; [ "$rc" = 23 ] && ! grep -q '^gated' "$t/calls" && ok "…before the gate is waited for" || bad "gate first [$rc $(cat "$t/calls")]"
# the train's own PR
fresh; fz set o/r cb1 "$TIP" "8=$H8" "7=$HEAD"; run "${LG[@]}"
[ "$rc" = 0 ] && merged && ok "the train's own PR at its gated head merges" || bad "own [$rc $out]"
fresh; fz set o/r cb1 "$TIP" "7=$H8"; run "${LG[@]}"
[ "$rc" = 23 ] && ! merged && grep -q "${H8:0:8}" <<<"$out" && grep -q "${HEAD:0:8}" <<<"$out" && ok "the train's PR at another head than it gated: refused, both heads named" || bad "own moved [$rc $out]"
fresh; fz set o/r cb1 "$TIP" "77=$HEAD"; run; [ "$rc" = 23 ] && ! merged && ok "PR 77 in the train does not let 7 through" || bad "77 [$rc $out]"
# set while the gate runs
fresh; GATE_DO='bash "$F" set o/r cb1 "$TIP" "8=$H8"' run
[ "$rc" = 23 ] && ! merged && ok "a marker set while the gate ran is seen before the merge call" || bad "late [$rc $out]"
# another repo, another base
fresh; fz set o/other cb1 "$TIP" "8=$H8"; run; [ "$rc" = 0 ] && merged && ok "another repo's marker changes nothing" || bad "other repo [$rc $out]"
fresh; fz set O/R cb1 "$TIP" "8=$H8"; run; [ "$rc" = 23 ] && ! merged && ok "the repo's name is compared without case, as GitHub does" || bad "case [$rc $out]"
fresh; fz set o/r cb1 "$TIP" "8=$H8"; ASKED=O/R run
[ "$rc" = 23 ] && ! merged && ok "…also when pr-merge.sh is given the name in another case (O/R)" || bad "asked in another case [$rc $out]"
fresh; fz set o/r cb1 "$TIP" "7=$HEAD"; ASKED=O/R run "${LG[@]}"; [ "$rc" = 0 ] && merged && ok "…and the train's own PR still merges that way" || bad "own in another case [$rc $out]"
fresh; fz set o/r cb1 "$TIP" "8=$H8"; BASE=side run --allow-base side; [ "$rc" = 0 ] && merged && ok "a merge into a side branch is not frozen" || bad "side [$rc $out]"
# a marker that cannot be read whole refuses
SET=$'\nset 2026-12-29T00:00:00Z tester'; P7=$'\npr 7 '"$HEAD"; TT=$'train cb1\ntip '"$TIP"
n=0; for body in '' 'train cb1' $'train cb1\ntip 7777777'"$SET$P7" "$TT$SET" "$TT$SET"$'\npr 7 '"${HEAD:0:8}" "$TT$SET$P7"$'\nand more' "tip $TIP$SET$P7" "$TT$P7" "$TT"$'\nset yesterday tester'"$P7" "$TT"$'\nset 2026-12-29T00:00:00Z'"$P7" "$TT"$'\nset 2026-12-29T00:00:00Z a b'"$P7"; do
  fresh; mkdir -p "$D"; [ -z "$body" ] && : > "$K" || printf '%s\n' "$body" > "$K"; run
  { [ "$rc" = 3 ] && ! merged && grep -q "$K" <<<"$out"; } && n=$((n+1)) || bad "marker [$body]: [$rc $out]"; done
[ "$n" = 11 ] && ok "an empty, cut or odd marker refuses (3) and names the file, even when it lists this PR (11 shapes)"
fresh; mkdir -p "$K"; run; [ "$rc" = 3 ] && ! merged && ok "a directory in the marker's place refuses (3)" || bad "dir [$rc $out]"
fresh; mkdir -p "$D"; ln -s "$t/nowhere" "$K"; run; [ "$rc" = 3 ] && ! merged && ok "a dangling link in the marker's place refuses (3)" || bad "dangling [$rc $out]"
# the marker directory: absent = no freeze, with one line that says so; there but not readable = refused
absent(){ [ "$rc" = 0 ] && [ "$(grep -c "train freeze: no marker directory" <<<"$out")" = 1 ] && grep "train freeze: no marker directory" <<<"$out" | grep -qF "$D"; }
rm -rf "$t/share"; run; absent && merged && ok "no marker directory on this host: not frozen, the merge goes on; one line names the directory" || bad "absent [$rc $out]"
run "${LG[@]}"; absent && merged && ok "…with --gated-sha too" || bad "absent gated [$rc $out]"
run --dry-run; absent && ! merged && ok "…and in a dry run" || bad "absent dry [$rc $out]"
mkdir -p "$(dirname "$D")"; ln -s "$t/unmounted" "$D"; run; absent && merged && ok "a link to a place that is not there is an absent directory" || bad "absent link [$rc $out]"
rm -rf "$t/share"; BASE=side run --allow-base side; [ "$rc" = 0 ] && merged && ! grep -q "train freeze" <<<"$out" && ok "a side branch does not look for it" || bad "absent side [$rc $out]"
rm -rf "$t/share"; GATE_DO='mkdir -p "$DREAMTEAM_TRAIN_FREEZE_DIR"; bash "$F" set o/r cb1 "$TIP" "8=$H8"' run
[ "$rc" = 23 ] && ! merged && ok "absent at first, a marker there before the merge call: refused (23)" || bad "absent then set [$rc $out]"
unread(){ [ "$rc" = 3 ] && ! merged && grep -qF "$D" <<<"$out" && ! grep -q "no marker directory" <<<"$out"; }
rm -rf "$t/share"; mkdir -p "$(dirname "$D")"; : > "$D"; run; unread && ok "a file in the directory's place: refused (3)" || bad "file for dir [$rc $out]"
if [ "$(id -u)" != 0 ]; then
  fresh; chmod 000 "$D"; run; chmod 755 "$D"; unread && ok "a marker directory that cannot be listed: refused (3), the directory named" || bad "unlistable [$rc $out]"
  fresh; chmod 000 "$t/share/scratch"; run; chmod 755 "$t/share/scratch"; unread && ok "a directory above it that cannot be entered: refused (3), not taken as absent" || bad "unenterable [$rc $out]"
  fresh; fz set o/r cb1 "$TIP" "7=$HEAD"; chmod 000 "$K"; run; chmod 644 "$K"; [ "$rc" = 3 ] && ! merged && grep -qF "$K" <<<"$out" && ok "a marker that cannot be read: refused (3), even for a PR it lists" || bad "unreadable marker [$rc $out]"
fi
mkdir -p "$t/slow"; printf '#!/usr/bin/env bash\necho "ls: cannot access: Stale file handle" >&2; exit 2\n' > "$t/slow/ls"; chmod +x "$t/slow/ls"
fresh; PATH="$t/slow:$PATH" run; unread && ok "a listing that fails in any other way (a stale mount): refused (3)" || bad "stale [$rc $out]"
fresh; chmod 000 "$D" 2>/dev/null; DREAMTEAM_TRAIN_FREEZE_UNCHECKED="a reason" run; chmod 755 "$D"; [ "$(id -u)" = 0 ] || { [ "$rc" = 3 ] && ! merged; } && ok "no variable lifts it" || bad "override [$rc $out]"

# train-freeze.sh
fresh; fz set o/r cb1 "$TIP" "7=$HEAD"; before=$(cat "$K" 2>/dev/null); fz set o/r cb2 "$TIP" "8=$H8"
[ "$frc" = 4 ] && [ -n "$before" ] && [ "$(cat "$K")" = "$before" ] && grep -q cb1 <<<"$fout" && ok "a second train cannot take a repo that is frozen (4); the marker stays" || bad "second set [$frc $fout]"
fz clear o/r cb2; [ "$frc" = 4 ] && [ -f "$K" ] && ok "clear names its train: another train's marker stays (4)" || bad "clear other [$frc $fout]"
fz show o/r; [ "$frc" = 0 ] && grep -q "^train cb1$" <<<"$fout" && ok "show prints the marker" || bad "show [$frc $fout]"
# who set it, and when
by(){ sed -n '3s/^set [0-9-]*T[0-9:]*Z //p' "$K" 2>/dev/null; }
at=$(sed -n '3s/^set \([0-9TZ:-]*\) .*/\1/p' "$K"); a=$(date -u -d "${at:-1970-01-01}" +%s 2>/dev/null || echo 0); d=$(( $(date +%s) - a ))
[ "$(by)" = tester ] && [ "$d" -ge 0 ] && [ "$d" -le 120 ] && ok "the marker records who set it and when" || bad "set line [$(cat "$K")]"
grep -qx "train-freeze: set by tester, 0h 0[0-2]m ago" <<<"$fout" && ok "show says who set it and how long ago" || bad "show who [$fout]"
aged(){ sed -i "3s/.*/set $1 tester/" "$K"; fz show o/r; }
aged "$(date -u -d "@$(( $(date +%s) - 98070 ))" +%Y-%m-%dT%H:%M:%SZ)"; [ "$frc" = 0 ] && grep -qx "train-freeze: set by tester, 27h 14m ago" <<<"$fout" && ok "…a day-old marker: 27h 14m ago; it does not expire" || bad "show age [$frc $fout]"
fz set o/r cb2 "$TIP" "8=$H8"; [ "$frc" = 4 ] && [ "$(by)" = tester ] && ok "…and still holds: another set is refused" || bad "old marker [$frc $fout]"
n=0; for v in 2999-01-01T00:00:00Z yesterday; do aged "$v"; [ "$frc" = 0 ] && grep -q "^train cb1$" <<<"$fout" && grep -qx "train-freeze: who set it and when cannot be read from it" <<<"$fout" && n=$((n+1)) || bad "show odd time [$v: $frc $fout]"; done
[ "$n" = 2 ] && ok "a set time in the future, or none: show prints the marker and says it cannot tell"
mkdir -p "$t/tm"; printf '#!/usr/bin/env bash\n[ "$*" = "display-message -p -t %%5 #{session_name}" ] && echo from-tmux\n' > "$t/tm/tmux"; chmod +x "$t/tm/tmux"
who(){ fresh; fout=$(env -u DREAMTEAM_TRAIN_FREEZE_WHO PATH="$t/tm:$PATH" "$@" bash "$F" set o/r cb1 "$TIP" "7=$HEAD" 2>&1); frc=$?; }
who DREAMTEAM_TRAIN_FREEZE_WHO=own ASK_WHO=asked TMUX_PANE=%5; a=$(by); who ASK_WHO=asked TMUX_PANE=%5; b=$(by); who TMUX_PANE=%5; c=$(by)
[ "$a/$b/$c" = own/asked/from-tmux ] && ok "the name: DREAMTEAM_TRAIN_FREEZE_WHO, else ASK_WHO, else the tmux session" || bad "who order [$a/$b/$c]"
n=0; for v in ASK_WHO= 'ASK_WHO=two words' $'ASK_WHO=a\npr 7 x' "ASK_WHO=$(printf 'x%.0s' $(seq 65))" TMUX_PANE=%9; do who "$v"; [ "$frc" = 2 ] && [ -z "$(ls -A "$D")" ] && grep -q DREAMTEAM_TRAIN_FREEZE_WHO <<<"$fout" && n=$((n+1)) || bad "who [$v]: [$frc $fout]"; done
[ "$n" = 5 ] && ok "no name, or one that is not a plain session name: 2, no marker, the variable named (5 shapes)"
who DREAMTEAM_TRAIN_FREEZE_WHO='two words' ASK_WHO=asked TMUX_PANE=%5; a=$frc$(by); who ASK_WHO='two words' TMUX_PANE=%5
[ "$a/$frc$(by)" = 2/2 ] && ok "a bad name is refused, never replaced by the next one in line" || bad "bad name replaced [$a/$frc$(by)]"
fresh; fz set o/r cb1 "$TIP" "7=$HEAD"
fz clear o/r cb1; run; [ "$frc" = 0 ] && [ ! -e "$K" ] && [ "$rc" = 0 ] && merged && ok "clear removes it, and the same PR merges" || bad "clear [$frc $fout / $rc $out]"
fz clear o/r cb1; [ "$frc" = 4 ] && ok "clear with nothing set: 4" || bad "clear none [$frc $fout]"
fz show o/r; [ "$frc" = 0 ] && grep -qi "not frozen" <<<"$fout" && ok "show with nothing set says so" || bad "show none [$frc $fout]"
n=0; while IFS='|' read -r a; do fresh; eval "fz $a"; { [ "$frc" = 2 ] && [ -z "$(ls -A "$D" 2>/dev/null)" ]; } && n=$((n+1)) || bad "usage [$a]: [$frc $fout]"; done <<'U'
set o/r cb1
set o/r cb1 $TIP
set o/r cb1 7777777 7=$HEAD
set o/r cb1 $TIP 7
set o/r cb1 $TIP 7=abc1234
set o/r cb1 $TIP 07=$HEAD
set o/r 'cb 1' $TIP 7=$HEAD
set r cb1 $TIP 7=$HEAD
set o/../r cb1 $TIP 7=$HEAD
set o/.. cb1 $TIP 7=$HEAD
set o/. cb1 $TIP 7=$HEAD
clear o/r
thaw o/r cb1

U
[ "$n" = 14 ] && ok "train-freeze: bad arguments are a usage error (2) and write nothing (14 shapes)"
rm -rf "$t/share"; fz show o/r; a=$frc; fz clear o/r cb1; b=$frc; fz set o/r cb1 "$TIP" "7=$HEAD"; [ "$a$b$frc" = 333 ] && [ ! -e "$t/share" ] && ok "set where the directory is not there: 3, never a marker only that host sees" || bad "set no share [$frc $fout]"

[ "$fails" = 0 ] && echo "pr-merge-train-freeze: all ok" || echo "pr-merge-train-freeze: $fails FAILED"
exit "$fails"
