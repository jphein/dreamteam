# shellcheck shell=bash
# merger_map_for_tests <dir> <owner/repo>...: scripts/pr-merge.sh merges a repo only for the merger lane its map names,
# and a repo with no line not at all (practice 11, Flow 54bd268f). A test that drives pr-merge.sh past that check
# sources this and calls it once: it writes <dir>/mergers.test listing each repo with the lane "test-lane", points
# pr-merge.sh at it (DREAMTEAM_MERGERS, honoured only with DREAMTEAM_MERGERS_TEST=1) and names the caller as that lane.
merger_map_for_tests() {
  local d=$1 r; shift
  : > "$d/mergers.test" || return 1
  for r in "$@"; do printf '%s test-lane\n' "$r" >> "$d/mergers.test"; done
  export DREAMTEAM_MERGERS="$d/mergers.test" DREAMTEAM_MERGERS_TEST=1 AGENT_MAIL_FROM=test-lane
}
