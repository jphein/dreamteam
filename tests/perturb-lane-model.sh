#!/usr/bin/env bash
# dreamteam — perturbations for the lane model and lane host rules (Flow b6616c9d). By hand, not under run.sh.
#   perturb-lane-model.sh [-j N]    N mutants at a time (default 4)
# Each mutant is one change in its own copy of the tree; its suite must go red (rc 1 with a FAIL line). A mutant that does
# not apply, does not parse, or leaves the suite green is a PROBLEM. The controls (no change) must be green.
# launch: section 9 of tests/test-lane-registry.sh on that suite's own harness · check: tests/test-lane-model-check.sh
# The last line is "problems=<n>"; exit 0 only when n is 0.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; J=4
[ "${1:-}" = -j ] && [[ "${2:-}" =~ ^[1-9][0-9]?$ ]] && J=$2
W=$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/perturb-lane-model.XXXXXX") || exit 2
trap 'rm -rf -- "${W:?}"' EXIT
cat > "$W/mutants.py" <<'EOF'
LIB, LAU, REL, CHK = "scripts/lib/lane-launch-lib.sh", "scripts/lane-launch.sh", "scripts/lane-relaunch.sh", "scripts/lane-model-check.sh"
M = {
 "control-launch": ("launch", None),
 "control-check": ("check", None),
 "L1 any model is a lane model": ("launch", (LIB, '|| [[ "$1" =~ ^claude-opus-', '|| true || [[ "$1" =~ ^claude-opus-')),
 "L2 the id is not anchored": ("launch", (LIB, '=~ ^claude-opus-', '=~ claude-opus-')),
 "L3 a launch without a model is refused": ("launch", (LIB, 'lane_model_ok() { [ -z "$1" ] || ', 'lane_model_ok() { ')),
 "L7 no model named is left out again": ("launch", (LIB, ' --model \\"${4:-$LANE_DEFAULT_MODEL}\\"', '${4:+ --model \\"$4\\"}')),
 "L8 the default is Sonnet": ("launch", (LIB, 'LANE_DEFAULT_MODEL="claude-opus-5-5"', 'LANE_DEFAULT_MODEL="claude-sonnet-5-5"')),
 "L9 the default replaces the named model": ("launch", (LIB, '${4:-$LANE_DEFAULT_MODEL}', '$LANE_DEFAULT_MODEL')),
 "L4 lane-launch does not ask": ("launch", (LAU, 'lane_model_ok "$model" || fail', 'true || fail')),
 "L5 lane-relaunch does not ask": ("launch", (REL, 'lane_model_ok "$model" ||', 'true ||')),
 "L6 a refused relaunch exits 0": ("launch", (REL, '$LANE_MODEL_RULE$now" >&2; rc=1; continue', '$LANE_MODEL_RULE$now" >&2; continue')),
 "H1 ubox0 is a host like any other": ("launch", (LIB, 'lane_host_is_ubox0 "$1" || return 0', 'return 0')),
 "H2 any reason will do": ("launch", (LIB, '|| return 1\n  local d=', '|| return 0\n  local d=')),
 "H3 a date that does not exist": ("launch", (LIB, '[ "$(date -d "$d" +%F 2>/dev/null)" = "$d" ] && ', '')),
 "H4 a date in the future": ("launch", (LIB, ' && [[ ! "$d" > "$(date +%F)" ]]', '')),
 "H6 lane-launch does not ask": ("launch", (LAU, 'lane_host_ok "$HOST" "$HREASON" ||', 'true ||')),
 "H7 a full name is another host": ("launch", (LIB, '[ "${1%%.*}" = ubox0 ]', '[ "$1" = ubox0 ]')),
 "H8 a reason never runs out": ("launch", (LIB, ' && [[ ! "$d" < "$(date -d "$(date +%F) -7 days" +%F)" ]]', '')),
 "H9 a reason needs no word": ("launch", (LIB, '[[ "$why" =~ [[:alpha:]]{3} ]] || return 1', ':')),
 "H5 lane-relaunch does not ask": ("launch", (REL, 'lane_host_ok "$HOST" "$HREASON" ||', 'true ||')),
 "R1 no check after a relaunch": ("launch", (REL, 'if [ "$started" -gt 0 ]; then', 'if false; then')),
 "R2 the check runs when nothing was relaunched": ("launch", (REL, 'if [ "$started" -gt 0 ]; then', 'if true; then')),
 "C1 the title is not judged": ("check", (CHK, '[ "$run" != title ] ||', 'true ||')),
 "C2 the record is not judged": ("check", (CHK, 'lane_model_ok "$model" || why=', 'true || why=')),
 "C3 a title only starts like Opus": ("check", (CHK, '[ "${title%% *}" = Opus ]', '[[ "$title" == Opus* ]]')),
 "C4 any pane of the session is judged": ("check", (CHK, 'mine.get(d["pane"]) or (list(mine.values())[0] if len(mine) == 1 else None)', 'list(mine.values())[-1]')),
 "C5 a bad lane exits 0": ("check", (CHK, '[ "$st" != fail ]\n', 'true\n')),
 "C6 an unjudged lane is ok": ("check", (CHK, '[ "${#odd[@]}" = 0 ] || st=warn;', '')),
 "C7 a cut answer is believed": ("check", (CHK, '|| { WHY="unreachable (the probe printed nothing usable)"; return 1; }', '|| :')),
 "C8 a failed tmux reads as not running": ("check", (CHK, 'if not tmux_ok:', 'if False:')),
 "C9 no lane anywhere is ok": ("check", (CHK, '[ "$total" = 0 ]; then st=warn;', '[ "$total" = 0 ]; then')),
 "C10 --local publishes": ("check", (CHK, 'if [ "$ONE" = 1 ]; then printf', 'if false; then printf')),
 "C11 a foreign record counts": ("check", (CHK, 'if d["host"].split(".")[0].lower() != host:', 'if False:')),
 "C12 a registry that cannot be read is empty": ("check", (CHK, 'print("noreg", "" if isinstance(e, FileNotFoundError) else type(e).__name__, sep="\\t"); sys.exit(0)', 'files = [] if not isinstance(e, FileNotFoundError) else sys.exit(print("noreg", "", sep="\\t"))')),
 "C13 a missing registry is empty": ("check", (CHK, 'except OSError as e:\n    print("noreg"', 'except FileNotFoundError:\n    files = []\nexcept OSError as e:\n    print("noreg"')),
 "C14 ubox0 is not visited": ("check", (CHK, 'katana exchange ubox0"', 'katana exchange"')),
 "C15 exchange is not visited": ("check", (CHK, 'katana exchange ubox0"', 'katana ubox0"')),
 "C16 another spelling of the host is ok": ("check", (CHK, '"ok" if d["host"] == host else', '"ok" if True else')),
 "C17 another spelling is another host": ("check", (CHK, 'd["host"].split(".")[0].lower() != host', 'd["host"] != host')),
 "C18 an empty host is another host": ("check", (CHK, ' and d["host"] and d["name"]', ' and d["name"]')),
 "C19 ssh is never killed": ("check", (CHK, 'timeout -k 2 "$TMO" "${SSH[@]}"', 'timeout "$TMO" "${SSH[@]}"')),
 "P1 the --model is not judged": ("check", (CHK, '[ -z "$pm" ] || lane_model_ok "$pm" ||', 'true ||')),
 "P2 the transcript is not judged": ("check", (CHK, '[ -z "$said" ] || lane_model_ok "$said" ||', 'true ||')),
 "P3 a subagent message is the lane's": ("check", (CHK, ' or e.get("isSidechain"):', ':')),
 "P4 any sessions file of that pid is believed": ("check", (CHK, ' or str(d.get("procStart")) != ps[2]', '')),
 "P5 a claude below a claude is judged too": ("check", (CHK, 'found.append(p); continue', 'found.append(p)')),
 "P6 only the pane process itself is looked at": ("check", (CHK, 'todo.extend(children(p))', 'pass')),
 "P7 the first answer wins": ("check", (CHK, 'for l in reversed(b.split(', 'for l in (b.split(')),
 "P8 a claude is known by its comm alone": ("check", (CHK, '(st[0] == "claude" or (bool(a) and os.path.basename(a[0]) == "claude"))', 'st[0] == "claude"')),
 "P9 a synthetic message is a model": ("check", (CHK, ' and m != "<synthetic>"', '')),
 "P10 several claudes: the first is judged": ("check", (CHK, '[ "$proc" != many ] ||', 'true ||')),
 "P11 no title stays unjudged": ("check", (CHK, '[ "$run" != none ] || [ -z "$pm$said" ] || run=title', ':')),
 "P12 a --model= is not read": ("check", (CHK, 'elif w.startswith("--model="):', 'elif False:')),
}
if __name__ == "__main__":
    import sys
    if len(sys.argv) == 1:
        print("\n".join(M)); sys.exit(0)
    kind, ch = M[sys.argv[1]]
    if ch:
        f = sys.argv[2] + "/" + ch[0]; s = open(f, encoding="utf-8").read()
        if s.count(ch[1]) != 1:
            print("NOT APPLIED"); sys.exit(0)
        open(f, "w", encoding="utf-8").write(s.replace(ch[1], ch[2]))
    print(kind)
EOF
one() {
  local n=$1 d k rc t; d=$(mktemp -d "$W/m.XXXXXX") || exit 1
  cp -r "$ROOT/scripts" "$ROOT/tests" "$ROOT/systemd" "$ROOT/docs" "$ROOT/skills" "$ROOT/config.json" "$d/"
  k=$(python3 -I "$W/mutants.py" "$n" "$d")
  for f in lib/lane-launch-lib lane-launch lane-relaunch lane-model-check; do bash -n "$d/scripts/$f.sh" 2>/dev/null || k="NOT PARSED"; done
  case "$k" in
    launch) t="$d/tests/zz-section9.sh"
            { sed -n '1,/^# 1\. the registry round trip/p' "$ROOT/tests/test-lane-registry.sh"; sed -n '/^# 9\. EVERY LANE ON OPUS/,$p' "$ROOT/tests/test-lane-registry.sh"; } > "$t" ;;
    check)  t="$d/tests/test-lane-model-check.sh" ;;
    *)      echo "PROBLEM: $n: $k"; return ;;
  esac
  timeout 300 bash "$t" > "$d/out" 2>&1; rc=$?
  case "$n:$rc" in
    control-*:0) echo "GREEN: $n ($(grep -c '^PASS' "$d/out") checks)" ;;
    control-*)   echo "PROBLEM: $n is red (rc $rc): $(grep '^FAIL' "$d/out" | sed -n 1p)" ;;
    *:1) if grep -q '^FAIL' "$d/out"; then echo "RED: $n: $(grep -c '^FAIL' "$d/out") checks, first: $(grep '^FAIL' "$d/out" | sed -n 1p | cut -c7-130)"; else echo "PROBLEM: $n: rc 1 without a FAIL line"; fi ;;
    *) echo "PROBLEM: $n: the suite ended $rc" ;;
  esac
  rm -rf -- "${d:?}"
}
export ROOT W; export -f one
python3 -I "$W/mutants.py" | xargs -d '\n' -P "$J" -I{} bash -c 'one "$1"' _ {} | tee "$W/results"
want=$(python3 -I "$W/mutants.py" | wc -l); got=$(grep -cE '^(RED|GREEN): ' "$W/results")
echo "problems=$((want - got))"; [ "$want" = "$got" ]
