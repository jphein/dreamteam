# dreamteam — the one name a lane's systemd scope carries (Flow cfcc5233, Sen 2026-12-11 20:40). Sourced by
# scripts/lane-slice.sh, which attaches or names a lane's processes; launch() in scripts/lib/lane-launch-lib.sh
# names a lane it starts by calling `lane-slice.sh name <lane>` (when tmux started it, LANE_RELAUNCH_SCOPE is not off and systemd-run is on PATH),
# so there is one creator and one name.
#
# unit_for <prefix> <raw tmux session name>  (prefix: lane or out)
#   • a plain name, ^[a-z0-9][a-z0-9-]{0,79}$ (every lane today: money, ubox0, plan-62 …) → <prefix>-<name>.scope.
#     A reader of /proc/<pid>/cgroup (plan.realm.watch's iostall, ^lane-([a-z0-9-]+)\.scope$) reads the lane off it.
#   • any other name → <prefix>-<safe name, cut to 80>-<8 hex of sha256(RAW name)>.scope. safe() folds every
#     character but letters, digits, _ and - to "_", so "a.b" and "a_b" would share a unit; the hash of the raw name
#     keeps them apart, with 32 bits: two different raw names that fold to the same stem share a unit only if their
#     8 hex collide (about 1 in 4e9 per pair; xreview #389 r1 item 3). Low odds, not a guarantee, and only ever for
#     a name that is not plain; a plain name is the unit's name exactly.
#   The two forms never meet: a hashed name that LOOKS plain would need safe(raw) of at most 71 characters with no
#   "_" and no capital, and then raw itself was plain (safe() changes no character of a plain name) and was never
#   hashed. A folded name carries an "_" or a capital, which the iostall pattern does not match; the only hashed
#   names it can match (a raw name starting with "-", or over 80 plain characters) name a lane the plan does not
#   know, and the plan tells nobody about a lane it does not know.
safe() { printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'; }
unit_for() {
  if [[ "$2" =~ ^[a-z0-9][a-z0-9-]{0,79}$ ]]; then printf '%s-%s.scope' "$1" "$2"
  else printf '%s-%s-%s.scope' "$1" "$(safe "$2" | cut -c1-80)" "$(printf '%s' "$2" | sha256sum | cut -c1-8)"; fi
}
