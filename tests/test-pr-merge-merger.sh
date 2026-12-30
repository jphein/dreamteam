#!/usr/bin/env bash
# Tests for the one-merger-per-repo check in scripts/pr-merge.sh (docs/MANAGEMENT.md practice 11, Flow 54bd268f):
# a repo merges only when the calling lane (AGENT_MAIL_FROM) is the merger scripts/mergers.conf names for it; a repo
# with no line is refused too. The check runs on the argument before any API call, and again on the PR's
# .base.repo.full_name (a renamed or transferred repo). A fake `gh` records every call; it answers the PR read only when
# FULL is set (that full name), and fails everything else. No network, nothing merges.
set -uo pipefail
unset REPO
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
CONF="$(cd "$(dirname "$0")/.." && pwd)/scripts/mergers.conf"
t=$(mktemp -d "${TMPDIR:-/tmp}/prmm.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
LIM=${PR_MERGE_TEST_LIMIT:-60}   # a call that never returns is ended, and the suite with it (tests/test-pr-merge-bounded.sh)
spun(){ case $rc in 124|137) echo "FAIL: pr-merge.sh was still running after ${LIM}s: ended, the suite stops here"; exit 1 ;; esac; }
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
case "$*" in *"/pulls/7 "*default_branch*)
  [ "${FULL_SET-0}" = 1 ] && { printf 'title\t7\tbr\tmain\t%s\tmain\t%s\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$FULL"; exit 0; } ;;
esac
exit 1
FAKE
chmod +x "$t/gh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$t/gate"; chmod +x "$t/gate"
cat > "$t/map" <<'MAP'
# repo            merger
jphein/dreamteam  teamclaude

jphein/claude-config nebula-management
MAP
export T="$t" DREAMTEAM_GH="$t/gh" DREAMTEAM_PR_GATE="$t/gate" DREAMTEAM_LOCAL_GATE_STATUS="$t/gate"
# run <caller or -> <args...>: caller "-" runs with AGENT_MAIL_FROM unset; MAPF (default $t/map) is the test map,
# FULL (when set) the base repo's full name the fake PR read answers (FULL_SET=1 marks it set, empty included)
run(){ : > "$t/calls"; local who=$1; shift; local fs=0; [ -n "${FULL+x}" ] && fs=1
  if [ "$who" = - ]; then
    out=$(env -u AGENT_MAIL_FROM DREAMTEAM_MERGERS="${MAPF-$t/map}" DREAMTEAM_MERGERS_TEST=1 FULL_SET=$fs FULL="${FULL-}" timeout -k 5 "$LIM" bash "$M" "$@" 2>&1); rc=$?; spun
  else
    out=$(env AGENT_MAIL_FROM="$who" DREAMTEAM_MERGERS="${MAPF-$t/map}" DREAMTEAM_MERGERS_TEST=1 FULL_SET=$fs FULL="${FULL-}" timeout -k 5 "$LIM" bash "$M" "$@" 2>&1); rc=$?; spun
  fi; }
called(){ [ -s "$t/calls" ]; }

run other-lane jphein/dreamteam 7
{ [ "$rc" = 7 ] && ! called && grep -q 'teamclaude' <<<"$out" && grep -q 'other-lane' <<<"$out"; } \
  && ok "another lane on a listed repo: exit 7, merger and caller named, no API call" || bad "wrong lane [$rc $out]"
run - jphein/dreamteam 7
{ [ "$rc" = 7 ] && ! called && grep -qi 'no calling lane' <<<"$out"; } \
  && ok "no AGENT_MAIL_FROM on a listed repo: exit 7 (an unnamed caller is never the merger), no API call" || bad "unset caller [$rc $out]"
run "" jphein/dreamteam 7
{ [ "$rc" = 7 ] && ! called; } && ok "an empty AGENT_MAIL_FROM: exit 7, no API call" || bad "empty caller [$rc $out]"
run other-lane JPHEIN/DreamTeam 7
{ [ "$rc" = 7 ] && ! called; } && ok "the repo matches in any case (GitHub names are case-blind)" || bad "case [$rc $out]"
run teamclaude JPHEIN/DreamTeam 7
{ [ "$rc" != 7 ] && called; } && ok "the merger passes under any case of the name" || bad "case merger [$rc $out]"
run teamclaude jphein/dreamteam 7
{ [ "$rc" != 7 ] && called; } && ok "the merger itself passes the check and reaches the API" || bad "merger [$rc $out]"
run nebula-management jphein/claude-config 7
{ [ "$rc" != 7 ] && called; } && ok "a merger line with trailing blanks still names its lane" || bad "trailing blanks [$rc $out]"
run teamclaude jphein/claude-config 7
{ [ "$rc" = 7 ] && ! called && grep -q 'nebula-management' <<<"$out"; } \
  && ok "one repo's merger is not another repo's: exit 7" || bad "cross repo [$rc $out]"
run teamclaude-w1 jphein/dreamteam 7
{ [ "$rc" = 7 ] && ! called; } && ok "a lane whose name starts with the merger's is not the merger" || bad "prefix [$rc $out]"
run anyone o/r 7
{ [ "$rc" = 7 ] && ! called && grep -qi 'no merger listed' <<<"$out"; } \
  && ok "a repo not in the map: exit 7, 'no merger listed', no API call (its first merge files the line)" || bad "unlisted [$rc $out]"
run other-lane --dry-run jphein/dreamteam 7
{ [ "$rc" = 7 ] && ! called; } && ok "a dry run by another lane is refused too (nobody else rehearses a merge)" || bad "dry run [$rc $out]"
MAPF="$t/none" run teamclaude o/r 7
{ [ "$rc" = 3 ] && ! called && grep -qi 'merger map' <<<"$out"; } \
  && ok "an unreadable merger map: exit 3, no API call, on any repo" || bad "no map [$rc $out]"
printf 'jphein/dreamteam teamclaude\njphein/dreamteam other-lane\n' > "$t/map2"
MAPF="$t/map2" run other-lane jphein/dreamteam 7
{ [ "$rc" = 3 ] && ! called; } && ok "a repo listed twice: exit 3 (the map is broken, nobody merges)" || bad "dup [$rc $out]"
printf 'jphein/dreamteam\n' > "$t/map3"
MAPF="$t/map3" run teamclaude jphein/dreamteam 7
{ [ "$rc" = 3 ] && ! called; } && ok "a line with no merger: exit 3" || bad "half line [$rc $out]"
MAPF=/dev/null run teamclaude jphein/dreamteam 7
{ [ "$rc" = 3 ] && ! called && grep -qi 'no entry' <<<"$out"; } && ok "an empty map (/dev/null): exit 3, nobody merges" || bad "empty map [$rc $out]"
printf '# only a comment\n\n   \n' > "$t/map4"
MAPF="$t/map4" run teamclaude o/r 7
{ [ "$rc" = 3 ] && ! called; } && ok "a map of comments and blank lines only: exit 3" || bad "comment-only map [$rc $out]"
# DREAMTEAM_MERGERS outside a test (no DREAMTEAM_MERGERS_TEST=1): refused, never followed and never silently ignored
printf 'o/r other-lane\n' > "$t/map5"
: > "$t/calls"; out=$(env -u DREAMTEAM_MERGERS_TEST AGENT_MAIL_FROM=other-lane DREAMTEAM_MERGERS="$t/map5" timeout -k 5 "$LIM" bash "$M" o/r 7 2>&1); rc=$?; spun
{ [ "$rc" = 3 ] && ! called && grep -q 'DREAMTEAM_MERGERS' <<<"$out"; } \
  && ok "DREAMTEAM_MERGERS without the test switch: exit 3, no API call" || bad "override outside a test [$rc $out]"

# the second check, on the base repo's full name from the PR read (a redirected old name)
printf 'jphein/oldname other-lane\njphein/dreamteam teamclaude\njphein/moved other-lane\n' > "$t/map6"
MAPF="$t/map6" FULL=jphein/dreamteam run other-lane jphein/oldname 7
{ [ "$rc" = 7 ] && called && grep -q 'jphein/dreamteam is merged by teamclaude' <<<"$out"; } \
  && ok "an old name that passes, whose PR's full name is another repo's: exit 7 under the full name" || bad "full name merger [$rc $out]"
MAPF="$t/map6" FULL=newowner/moved run other-lane jphein/moved 7
{ [ "$rc" = 7 ] && grep -qi 'newowner/moved has no merger listed' <<<"$out"; } \
  && ok "a full name with no line: exit 7, 'no merger listed', named as GitHub names it" || bad "full name unlisted [$rc $out]"
MAPF="$t/map6" FULL="" run other-lane jphein/moved 7
{ [ "$rc" = 3 ] && grep -qi 'full name' <<<"$out"; } && ok "a full name that cannot be read: exit 3 (fail closed)" || bad "no full name [$rc $out]"
MAPF="$t/map6" FULL=JPHEIN/Moved run other-lane jphein/moved 7
{ [ "$rc" != 7 ] && called && ! grep -qi 'full name' <<<"$out"; } && ok "a full name that is the argument in another case: the merger passes" || bad "full name same [$rc $out]"
MAPF="$t/map6" FULL=jphein/dreamteam run teamclaude jphein/oldname 7
{ [ "$rc" = 7 ] && ! called && grep -q 'jphein/oldname is merged by other-lane' <<<"$out"; } \
  && ok "the argument is checked as well: the full name's merger is refused on another repo's line" || bad "arg still checked [$rc $out]"

# --check-merger: the merger check alone, for a merge a workflow agent makes with gh itself (Oracle N1)
MAPF="$t/map6" FULL=jphein/dreamteam run teamclaude --check-merger jphein/dreamteam 7
{ [ "$rc" = 0 ] && grep -q 'merger check: teamclaude' <<<"$out" && [ "$(wc -l < "$t/calls")" = 1 ]; } \
  && ok "--check-merger by the merger: exit 0 after the one PR read, nothing else called" || bad "check-merger ok [$rc $out]"
MAPF="$t/map6" FULL=jphein/dreamteam run other-lane --check-merger jphein/dreamteam 7
{ [ "$rc" = 7 ] && ! called; } && ok "--check-merger by another lane: exit 7, no API call" || bad "check-merger other [$rc $out]"
MAPF="$t/map6" FULL=jphein/dreamteam run other-lane --check-merger jphein/oldname 7
{ [ "$rc" = 7 ] && grep -q 'jphein/dreamteam is merged by teamclaude' <<<"$out"; } \
  && ok "--check-merger checks the PR's full name too" || bad "check-merger full name [$rc $out]"
MAPF="$t/map6" run teamclaude --check-merger jphein/dreamteam 7
{ [ "$rc" = 3 ]; } && ok "--check-merger with an unreadable PR: exit 3" || bad "check-merger unreadable [$rc $out]"
# every direct `gh pr merge` the plugin hands an agent is preceded by the merger check
R="$(cd "$(dirname "$0")/.." && pwd)"
for f in workflows/merge-cascade.js workflows/overnight.js skills/dreamteam/SKILL.md; do
  awk '/--check-merger/{seen=1} /gh pr merge [<$0-9]/ && !seen {bad=1} END{exit bad}' "$R/$f" && grep -q -- '--check-merger' "$R/$f" \
    && ok "$f: the merger check comes before every direct gh pr merge" || bad "$f: a gh pr merge with no --check-merger before it"
done

# a call through a symlink still finds the map beside the real file (Oracle N3)
mkdir "$t/link"; ln -s "$M" "$t/link/pr-merge.sh"
: > "$t/calls"; out=$(env -u DREAMTEAM_MERGERS -u DREAMTEAM_MERGERS_TEST AGENT_MAIL_FROM=other-lane timeout -k 5 "$LIM" bash "$t/link/pr-merge.sh" jphein/dreamteam 7 2>&1); rc=$?; spun
{ [ "$rc" = 7 ] && ! called; } && ok "through a symlink: the shipped map beside the real file is read (exit 7, not 3)" || bad "symlink [$rc $out]"

# the shipped map: the canonical names, the old names that redirect, and the lead's 2026-12-30 placements
for pair in "jphein/dreamteam teamclaude" "jphein/claude-config nebula-management" \
            "techempower-org/mempalace morpheus-palace" "techempower-org/palace-daemon morpheus-palace" \
            "jphein/mempalace morpheus-palace" "jphein/palace-daemon morpheus-palace" \
            "jphein/squire squire" "jphein/teamclaude teamclaude" "jphein/car-coop luna-carcoop" \
            "jphein/lexicon.realm.watch realmwatch" "techempower-org/admin money"; do
  grep -qE "^${pair% *}[[:space:]]+${pair#* }[[:space:]]*$" "$CONF" \
    && ok "scripts/mergers.conf: $pair" || bad "scripts/mergers.conf lacks: $pair"
done
n=$(grep -cvE '^[[:space:]]*(#|$)' "$CONF"); [ "$n" -ge 40 ] && ok "scripts/mergers.conf lists $n repos" || bad "scripts/mergers.conf lists only $n repos"
bad_lines=$(grep -vE '^[[:space:]]*(#|$)' "$CONF" | grep -vE '^[A-Za-z0-9-]+/[A-Za-z0-9_.-]+[[:space:]]+[a-z0-9][a-z0-9-]*[[:space:]]*$')
[ -z "$bad_lines" ] && ok "every line of scripts/mergers.conf is '<owner/repo> <lane>'" || bad "malformed map lines: $bad_lines"
# without DREAMTEAM_MERGERS the script reads the shipped map beside it
: > "$t/calls"; out=$(env -u DREAMTEAM_MERGERS -u DREAMTEAM_MERGERS_TEST AGENT_MAIL_FROM=other-lane timeout -k 5 "$LIM" bash "$M" jphein/dreamteam 7 2>&1); rc=$?; spun
{ [ "$rc" = 7 ] && ! called; } && ok "the default map is scripts/mergers.conf" || bad "default map [$rc $out]"

echo "pr-merge-merger: $fails failed"
[ "$fails" = 0 ]
