#!/bin/bash
# By hand, not under run.sh: one mutant per rule of lead-stamp's lane mail (Flow 3b1fbcd2). Each must turn
# tests/test-lead-stamp.sh red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-lsm.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0
fresh() { rm -rf -- "${W:?}/t"; mkdir -p "$W/t"; cp -a "$ROOT/scripts" "$ROOT/tests" "$ROOT/config.json" "$W/t/"; }
mutate() { # name, from, to (in scripts/lead-stamp)
  fresh
  python3 -I - "$W/t/scripts/lead-stamp" "$2" "$3" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
P
  out=$(bash "$W/t/tests/test-lead-stamp.sh" 2>&1 | tail -n 1)
  case "$out" in *", 0 failed"*) echo "STILL GREEN: $1"; green=$((green+1)) ;; *) echo "red ($out): $1"; red=$((red+1)) ;; esac
}
fresh
base=$(bash "$W/t/tests/test-lead-stamp.sh" 2>&1 | tail -n 1)
case "$base" in *", 0 failed"*) echo "baseline green: $base" ;; *) echo "BASELINE RED: $base"; exit 2 ;; esac
mutate "a stamp without --mail goes ahead" "        if not a.mail or not LANE.match(a.mail):" "        if a.mail and not LANE.match(a.mail):"
mutate "any --mail text is taken as a lane" 'LANE = re.compile(r"^[a-z0-9][a-z0-9_.-]{0,63}@[a-z0-9][a-z0-9.-]{0,63}$")' 'LANE = re.compile(r"^.+$")'
mutate "a failed mail still exits 0" "          f\"mail it by hand: {text}\", file=sys.stderr)
    return 6" "          f\"mail it by hand: {text}\", file=sys.stderr)
    return 0"
mutate "the signed stamp mails before its read-back verifies" "    got = post(owner, repo, n, body, dry)
    if got is None:
        return mail_lane(lane, target, head, dry)
" "    got = post(owner, repo, n, body, dry)
    mail_lane(lane, target, head, dry)
    if got is None:
        return 0
"
mutate "the sen-stamp mails before its read-back verifies" "    if checked_after_post(\"sen-stamp\", got.get(\"id\"), verify):
        return 4" "    mail_lane(lane, target, first, dry)
    if checked_after_post(\"sen-stamp\", got.get(\"id\"), verify):
        return 4"
mutate "a dry run sends the mail" "    if dry:
        print(f\"mail {lane}: {text}\")
        return 0
    am =" "    am ="
mutate "the sen-stamp line carries a short sha" '    body = f"sen-stamp: {first}"' '    body = f"sen-stamp: {first[:8]}"'
mutate "the sen-stamp reads the head once" '    if not dry and head() != first:
        raise Refused("the head moved while stamping' '    if False:
        raise Refused("the head moved while stamping'
mutate "a ruling may carry --mail" "            if not (a.ruling and a.text_file) or a.sen_stamp or a.mail:" "            if not (a.ruling and a.text_file) or a.sen_stamp:"
mutate "the mail names a short sha" '    return f"stamped {target} at {sha}: merge --gated-sha"' '    return f"stamped {target} at {sha[:8]}: merge --gated-sha"'
echo "---"
echo "$red red, $green still green, $na not applied"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ]
