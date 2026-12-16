#!/usr/bin/env bash
# dreamteam tests — open-work FRESHNESS controls (scripts/lib/open_work.py). A ledger that lives in a git repo is read
# from a freshly FETCHED ref, never from a working copy that can lag (familiar's dreamteam sat behind #428 on 2026-12-15
# and tooling_friction moved the wrong way). Hermetic: a bare "origin" and a clone built in a temp dir, no network.
# Rules under test: a failed fetch is an error; the fetched ref, not the working copy, is what is counted; a tip older
# than the limit makes the count a lower bound; the plan ledger is read from its HEAD (a differing working file is a lower bound);
# Syncthing conflict or partial files make the deferrals count a lower bound.
set -uo pipefail
ROOT="${OPEN_WORK_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1 [$2]"; fi; }
G() { git -c user.email=t@t -c user.name=t "$@"; }
NOW=${OPEN_WORK_FRESH_TEST_NOW:-1797400000}   # pinned; the override exists only to prove no fixture uses the wall clock

ledger() {  # ledger <extra open rows>: a TOOLING-FRICTION-shaped file on stdout
  printf '%s\n' '# Tooling friction' '| Date | Tool | What happened | Fix |' '|---|---|---|---|' \
    '| 2026-12-01 10:0x PST | hookA | it blocked wrongly | fixed in dreamteam#10 |' '| 2026-12-10 09:00 PST | hookB | it misfired | open |'
  local i; for i in $(seq 1 "${1:-0}"); do printf '| 2026-12-1%s 09:00 PST | hookN%s | later row | open |\n' "$i" "$i"; done
}

mkrepos() {  # fresh bare origin + a clone that is then left BEHIND origin by one commit
  rm -rf "$TMP/origin.git" "$TMP/clone" "$TMP/seed"
  git init -q --bare -b main "$TMP/origin.git"
  git clone -q "$TMP/origin.git" "$TMP/seed" 2>/dev/null; mkdir -p "$TMP/seed/docs"
  ledger 0 > "$TMP/seed/docs/TOOLING-FRICTION.md"
  G -C "$TMP/seed" add docs/TOOLING-FRICTION.md; G -C "$TMP/seed" commit -q -m v1; G -C "$TMP/seed" push -q origin HEAD:main 2>/dev/null
  git clone -q "$TMP/origin.git" "$TMP/clone" 2>/dev/null          # the working copy: has v1
  ledger 2 > "$TMP/seed/docs/TOOLING-FRICTION.md"                  # origin moves on to v2 (2 more open rows); the clone does not fetch
  G -C "$TMP/seed" add docs/TOOLING-FRICTION.md; G -C "$TMP/seed" commit -q -m v2; G -C "$TMP/seed" push -q origin HEAD:main 2>/dev/null
}

rd() {  # rd <source> [extra env…]: run one reader, hermetic, JSON to $TMP/out.json
  env OPEN_WORK_NOW="${RUN_NOW:-$NOW}" OPEN_WORK_TF_REPO="$TMP/clone" OPEN_WORK_PLAN_REPO="$TMP/plan" \
    OPEN_WORK_DEFERRALS_DIR="$TMP/roll" OPEN_WORK_DEFERRALS_TRIAGE="$TMP/none.md" OPEN_WORK_LEDGER_MAX_AGE_H=24 \
    HOME="$TMP/home" "${@:2}" python3 -I "$ROOT/scripts/lib/open_work.py" --only "$1" > "$TMP/out.json" 2> "$TMP/err"
}
f() {  # f <source> <python expr over s>
  python3 -I - "$TMP/out.json" "$1" "$2" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))["sources"][sys.argv[2]]
print(eval(sys.argv[3], {"s": s}))
PY
}

# ---- tooling friction: the fetched ref, not the working copy
mkrepos
check "setup: the clone is behind origin (its working file has no hookN rows)" '! grep -q hookN "$TMP/clone/docs/TOOLING-FRICTION.md"'
RUN_NOW=$(G -C "$TMP/seed" log -1 --format=%ct)
rd tooling_friction
check "a stale working copy is not what is counted: the fetched v2 has 3 open rows (v1 would say 1)" '[ "$(f tooling_friction "s[\"count\"]")" = 3 ]'
check "the scope names the fetched ref and sha" 'f tooling_friction "s.get(\"scope\",\"\")" | grep -q "origin/main $(G -C "$TMP/seed" rev-parse --short=9 HEAD)"'
check "a working copy that differs from the ref is said in info" 'f tooling_friction "s.get(\"info\",\"\")" | grep -q "differs from origin/main"'
check "a fresh tip adds no lower-bound note" '[ "$(f tooling_friction "s.get(\"note\",\"\")")" = "" ]'

mkrepos; G -C "$TMP/clone" remote set-url origin "$TMP/does-not-exist.git"; RUN_NOW=$(G -C "$TMP/seed" log -1 --format=%ct)
rd tooling_friction
check "a failed fetch is an ERROR, not a stale read (count null, status error)" '[ "$(f tooling_friction "s[\"status\"]")" = error ] && [ "$(f tooling_friction "s[\"count\"]")" = None ]'

mkrepos; RUN_NOW=$(( $(G -C "$TMP/seed" log -1 --format=%ct) + 3*86400 ))
rd tooling_friction
check "a tip older than the limit makes the count a lower bound (a note), not an error" '[ "$(f tooling_friction "s[\"status\"]")" = ok ] && f tooling_friction "s.get(\"note\",\"\")" | grep -q "lower bound"'

mkrepos; RUN_NOW=$(G -C "$TMP/seed" log -1 --format=%ct); rm -rf "$TMP/clone/.git"
rd tooling_friction
check "a directory that is not a git checkout is an error" '[ "$(f tooling_friction "s[\"status\"]")" = error ]'

mkrepos; RUN_NOW=$(G -C "$TMP/seed" log -1 --format=%ct)
rd tooling_friction OPEN_WORK_TOOLING_FRICTION="$TMP/clone/docs/TOOLING-FRICTION.md"
check "an override path WITHOUT test mode is an error: no stale file can read ok past the freshness controls" '[ "$(f tooling_friction "s[\"status\"]")" = error ] && f tooling_friction "s.get(\"error\",\"\")" | grep -q "for tests only"'
rd plan_friction OPEN_WORK_PLAN_FRICTION="$TMP/clone/docs/TOOLING-FRICTION.md"
check "the plan override without test mode is an error too" '[ "$(f plan_friction "s[\"status\"]")" = error ]'
rd tooling_friction OPEN_WORK_TOOLING_FRICTION="$TMP/clone/docs/TOOLING-FRICTION.md" OPEN_WORK_ALLOW_OVERRIDE=1
check "with test mode the override is read as given and says so (no freshness control)" 'f tooling_friction "s.get(\"info\",\"\")" | grep -q "override path"'

# The ledger checks above run at the seed's commit time (RUN_NOW, the wall clock). Everything below runs at the pinned NOW:
# left set, RUN_NOW made "30 d ago" depend on how far the wall clock was past NOW (it would read 31 d from 2026-12-16 21:46).
unset RUN_NOW
# ---- plan friction: a local-only repo, file mtime against the last gated merge
mkplan() {  # mkplan: a repo with a committed FRICTION.md
  rm -rf "$TMP/plan"; mkdir -p "$TMP/plan/docs"; git init -q -b main "$TMP/plan"
  printf '%s\n' '# Friction log' '| Date | JP words | Page | Fix | Status |' '|---|---|---|---|---|' '| 10-27 | a thing | /now | did it | shipped abc1234 |' '| 12-14 | another | /now | will do | open |' > "$TMP/plan/docs/FRICTION.md"
  touch -d "@$NOW" "$TMP/plan/docs/FRICTION.md"
  G -C "$TMP/plan" add docs/FRICTION.md; GIT_COMMITTER_DATE="@$NOW" GIT_AUTHOR_DATE="@$NOW" G -C "$TMP/plan" commit -q -m gated
}
mkplan
rd plan_friction
check "plan: a clean repo reads HEAD: 1 open row, status ok, scope names HEAD" '[ "$(f plan_friction "s[\"status\"]")" = ok ] && [ "$(f plan_friction "s[\"count\"]")" = 1 ] && f plan_friction "s.get(\"scope\",\"\")" | grep -q "as of HEAD"'
check "plan: a clean repo has no lower-bound note" '[ "$(f plan_friction "s.get(\"note\",\"\")")" = "" ]'
mkplan; printf '| 12-15 | newer | /now | x | open |\n' >> "$TMP/plan/docs/FRICTION.md"; touch -d "@$((NOW+60))" "$TMP/plan/docs/FRICTION.md"
rd plan_friction
check "plan: uncommitted rows are NOT counted (HEAD is the gated truth) and the count is a lower bound" '[ "$(f plan_friction "s[\"count\"]")" = 1 ] && f plan_friction "s.get(\"note\",\"\")" | grep -q "differs from HEAD"'
mkplan; cp "$TMP/plan/docs/FRICTION.md" "$TMP/v1.md"
for i in 1 2 3; do printf '| 12-15 | row%s | /now | x | open |\n' "$i" >> "$TMP/plan/docs/FRICTION.md"; touch -d "@$((NOW+60*i))" "$TMP/plan/docs/FRICTION.md"; GIT_COMMITTER_DATE="@$((NOW+60*i))" GIT_AUTHOR_DATE="@$((NOW+60*i))" G -C "$TMP/plan" commit -q -am "c$i"; done
cp "$TMP/v1.md" "$TMP/plan/docs/FRICTION.md"; printf '\n' >> "$TMP/plan/docs/FRICTION.md"; touch -d "@$((NOW+9000))" "$TMP/plan/docs/FRICTION.md"   # restored old version + a blank line + a fresh mtime
rd plan_friction
check "plan: a restored old version with a trivial edit and a fresh mtime cannot pass as current: HEAD's 4 open rows are counted, the note says the file differs" '[ "$(f plan_friction "s[\"count\"]")" = 4 ] && f plan_friction "s.get(\"note\",\"\")" | grep -q "differs from HEAD"'
mkplan; git -C "$TMP/plan" remote add origin "$TMP/origin.git"
rd plan_friction
check "plan: a repo that has a remote is not local-only: error, not a possibly lagging HEAD read as ok" '[ "$(f plan_friction "s[\"status\"]")" = error ] && f plan_friction "s.get(\"error\",\"\")" | grep -q "has a remote"'
mkplan; rm -rf "$TMP/plan/.git"
rd plan_friction
check "plan: not a git checkout is an error" '[ "$(f plan_friction "s[\"status\"]")" = error ]'


# ---- deferrals: Syncthing'd, untracked: what the folder shows
mkroll() {
  rm -rf "$TMP/roll"; mkdir -p "$TMP/roll"
  printf '%s\n' '# DEFERRALS' '| lane | row | state | when | clock | item | tracker |' '|---|---|---|---|---|---|---|' '| ha | 06d5b83b | needs-jp | 14:39 | OVERDUE | wait | row 06d5b83b |' > "$TMP/roll/DEFERRALS-2026-12-10.md"
  # its mtime is the suite's clock, never the wall clock: with the real one, "older-named but modified later" (NOW+100)
  # stopped being later once the wall clock passed NOW+100 (2026-12-15 21:48 PST), and the check went red on main
  touch -d "@$NOW" "$TMP/roll/DEFERRALS-2026-12-10.md"
}
mkroll; rd deferrals
check "deferrals: a clean folder has no note" '[ "$(f deferrals "s[\"status\"]")" = ok ] && [ "$(f deferrals "s.get(\"note\",\"\")")" = "" ]'
mkroll; mv "$TMP/roll/DEFERRALS-2026-12-10.md" "$TMP/roll/DEFERRALS-2026-10-05.md"; touch -d "@$((NOW-60))" "$TMP/roll/DEFERRALS-2026-10-05.md"; rd deferrals
check "deferrals: an old snapshot restored and touched (fresh mtime, dated 2026-10-05) is a lower bound by its own date" 'f deferrals "s.get(\"note\",\"\")" | grep -q "is dated 2026-10-05"'
mkroll; touch -d "@$((NOW-30*86400))" "$TMP/roll/DEFERRALS-2026-12-10.md"; rd deferrals
check "deferrals: a newest list last modified 30 d ago (limit 14) is a lower bound, not a complete read" 'f deferrals "s.get(\"note\",\"\")" | grep -q "last modified 30 d ago"'
mkroll; cp "$TMP/roll/DEFERRALS-2026-12-10.md" "$TMP/roll/DEFERRALS-2026-12-10.sync-conflict-20261215-101010-ABCDEFG.md"; touch -d "@$NOW" "$TMP/roll/DEFERRALS-2026-12-10.sync-conflict-20261215-101010-ABCDEFG.md"; rd deferrals
check "deferrals: a Syncthing conflict file makes the count a lower bound" 'f deferrals "s.get(\"note\",\"\")" | grep -q "mid-sync"'
mkroll; cp "$TMP/roll/DEFERRALS-2026-12-10.md" "$TMP/roll/DEFERRALS-2026-12-09.md"; touch -d "@$((NOW+100))" "$TMP/roll/DEFERRALS-2026-12-09.md"; rd deferrals
check "deferrals: an older-named file modified later than the newest-by-name is flagged" 'f deferrals "s.get(\"note\",\"\")" | grep -q "which list is current is unclear"'

mkroll; mkdir -p "$TMP/triagedir"; printf '%s\n' '| row | class | evidence |' '|---|---|---|' '| `06d5b83b` | CLOSE-DONE | done |' > "$TMP/triagedir/t.md"
printf x > "$TMP/triagedir/.syncthing.t.md.tmp"; touch -d "@$NOW" "$TMP/triagedir/t.md" "$TMP/triagedir/.syncthing.t.md.tmp"
rd deferrals OPEN_WORK_DEFERRALS_TRIAGE="$TMP/triagedir/t.md"
check "deferrals: a partial Syncthing file beside the TRIAGE file (whose closures are subtracted) is a lower bound too" 'f deferrals "s.get(\"note\",\"\")" | grep -q "triagedir"'

echo "open-work freshness tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
