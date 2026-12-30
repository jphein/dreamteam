# shellcheck shell=bash
# dreamteam — compact-floor.sh, sourced by the sweep's item 2: where a lane's /compact is armed (Flow fead7c7a).
#
# Why (Sen 2026-12-26 10:39): a lane compacted at 72 % came back at 61 % and the flat threshold sent it another
# /compact within the hour. A compact cannot go below the lane's floor (summary + system prompt + injected context:
# medians 79k-136k of 1M across the fleet on 12-20, one lane at 61 % on 12-26), so a flat percent near the floor
# churns. The rule: compact at the lane's measured floor + working room (300k), never below the flat threshold, never
# above 90 % of the window; a window under twice the room (200k) keeps the flat percent.
#
# The floor is measured, never guessed: when a /compact goes out at USED tokens (cf_note_send), the first reading
# below USED within 2 h is the floor, and a lower one in that 2 h replaces it (cf_note_read). State per lane in the
# caller's state dir: floor-<lane> (tokens), await-floor-<lane> (the send's USED; its mtime is the send's time).
# A floor file that is not a whole number is ignored. Env: CF_ROOM (300000), CF_WINDOW_S (7200), CF_CAP_PCT (90).
CF_ROOM="${CF_ROOM:-300000}"
CF_WINDOW_S="${CF_WINDOW_S:-7200}"
CF_CAP_PCT="${CF_CAP_PCT:-90}"

# cf_used_total < pane text: "USED TOTAL" in tokens from the FIRST status line "ctx N% (USED/TOTAL)" below the input
# box's last frame rule (the same line ctx_of reads); nothing printed when there is none. "550k" = 550000, "1.2M" =
# 1200000, a bare number is tokens.
cf_used_total() {
  awk 'function tok(v,   n, u) { u = substr(v, length(v)); n = v + 0
         if (u == "k") n *= 1000; else if (u == "M") n *= 1000000
         return sprintf("%d", n + 0.5) }
       /^[[:space:]]*(╭|╰)?───/ { seen = 1; s = ""; got = 0; next }
       seen && !got && match($0, /ctx [0-9]+% \([0-9.]+[kM]?\/[0-9.]+[kM]\)/) {
         s = substr($0, RSTART, RLENGTH); sub(/^[^(]*\(/, "", s); sub(/\)$/, "", s); got = 1 }
       END { if (s != "") { split(s, p, "/"); print tok(p[1]), tok(p[2]) } }'
}

# cf_kilo <tokens>: "910k" for the held line
cf_kilo() { printf '%sk' "$(( ($1 + 500) / 1000 ))"; }

# cf_floor <state dir> <lane>: the recorded floor in tokens, or nothing
cf_floor() {
  local f
  f=$(cat "$1/floor-$2" 2>/dev/null) || return 0
  [[ "$f" =~ ^[0-9]+$ ]] && printf '%s' "$f"
}

# cf_arm_at <state dir> <lane> <total tokens> <flat threshold %>: the tokens at which /compact is armed
cf_arm_at() {
  local base floor a cap
  base=$(( $3 * $4 / 100 ))
  floor=$(cf_floor "$1" "$2")
  if [ -z "$floor" ] || [ "$3" -lt $(( 2 * CF_ROOM )) ]; then echo "$base"; return; fi
  a=$(( floor + CF_ROOM )); [ "$a" -gt "$base" ] || a=$base
  cap=$(( $3 * CF_CAP_PCT / 100 )); [ "$a" -le "$cap" ] || a=$cap
  echo "$a"
}

# cf_note_send <state dir> <lane> <used tokens>: a /compact goes out now at USED
cf_note_send() {
  [[ "$3" =~ ^[0-9]+$ ]] || return 0
  printf '%s\n' "$3" > "$1/await-floor-$2" 2>/dev/null || true
}

# cf_note_read <state dir> <lane> <used tokens>: a reading of the lane; within the window after a send, one below the
# lowest seen since that send is the floor (the await marker keeps its send time)
cf_note_read() {
  local w aw="$1/await-floor-$2" now t
  [ -f "$aw" ] && [[ "$3" =~ ^[0-9]+$ ]] || return 0
  now=$(date +%s); t=$(stat -c %Y "$aw" 2>/dev/null) || return 0
  if [ $(( now - t )) -gt "$CF_WINDOW_S" ]; then rm -f -- "$aw"; return 0; fi
  w=$(cat "$aw" 2>/dev/null)
  [[ "$w" =~ ^[0-9]+$ ]] || { rm -f -- "$aw"; return 0; }
  [ "$3" -lt "$w" ] || return 0
  printf '%s\n' "$3" > "$1/floor-$2.tmp" 2>/dev/null && mv -f -- "$1/floor-$2.tmp" "$1/floor-$2"
  printf '%s\n' "$3" > "$aw.tmp" 2>/dev/null && touch -r "$aw" "$aw.tmp" && mv -f -- "$aw.tmp" "$aw"
}
