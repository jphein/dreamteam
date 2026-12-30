#!/usr/bin/env bash
# Tests for the one-merger-per-repo check in scripts/pr-merge.sh (docs/MANAGEMENT.md practice 11, Flow 54bd268f):
# a repo listed in scripts/mergers.conf merges only when the calling lane (AGENT_MAIL_FROM) is that repo's merger.
# The check runs before any API call, so a fake `gh` only records whether it was reached. No network, nothing merges.
set -uo pipefail
unset REPO
M="$(cd "$(dirname "$0")/.." && pwd)/scripts/pr-merge.sh"
[ -n "${MERGE_SCRIPT-}" ] && M=$MERGE_SCRIPT
CONF="$(cd "$(dirname "$0")/.." && pwd)/scripts/mergers.conf"
t=$(mktemp -d "${TMPDIR:-/tmp}/prmm.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
cat > "$t/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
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
# run <caller or -> <args...>: caller "-" runs with AGENT_MAIL_FROM unset
run(){ : > "$t/calls"; local who=$1; shift
  if [ "$who" = - ]; then out=$(env -u AGENT_MAIL_FROM DREAMTEAM_MERGERS="${MAPF-$t/map}" bash "$M" "$@" 2>&1); rc=$?
  else out=$(AGENT_MAIL_FROM="$who" DREAMTEAM_MERGERS="${MAPF-$t/map}" bash "$M" "$@" 2>&1); rc=$?; fi; }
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
{ [ "$rc" != 7 ] && called; } && ok "a repo not in the map: no merger check (its owning lane merges)" || bad "unlisted [$rc $out]"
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

# the shipped map: practice 11's table
for pair in "jphein/dreamteam teamclaude" "jphein/claude-config nebula-management" \
            "jphein/mempalace morpheus-palace" "jphein/palace-daemon morpheus-palace"; do
  grep -qE "^${pair% *}[[:space:]]+${pair#* }[[:space:]]*$" "$CONF" \
    && ok "scripts/mergers.conf: $pair" || bad "scripts/mergers.conf lacks: $pair"
done
# without DREAMTEAM_MERGERS the script reads the shipped map beside it
: > "$t/calls"; out=$(AGENT_MAIL_FROM=other-lane bash "$M" jphein/dreamteam 7 2>&1); rc=$?
{ [ "$rc" = 7 ] && ! called; } && ok "the default map is scripts/mergers.conf" || bad "default map [$rc $out]"

echo "pr-merge-merger: $fails failed"
[ "$fails" = 0 ]
