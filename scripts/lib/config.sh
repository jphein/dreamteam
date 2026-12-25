# dreamteam per-host config overlay (Sen 2026-11-17). Sourced by every config reader: mem-gate.sh, mem-budget.sh,
# overnight-guarded.sh, lane-check.sh (dashboard-data.sh mirrors it in Python; tests/test-roster.sh guards that they agree).
#
#   dreamteam_host                 this host's short name: DREAMTEAM_HOST, else `hostname -s` (else `hostname` up to its
#                                  first dot), lower-cased. It must then be ^[a-z0-9][a-z0-9-]{0,62}$ AS IS: an invalid name
#                                  is never "cleaned" into another host's name (fami_liar must not become familiar); it
#                                  prints nothing, and no overlay applies. tests/run.sh pins DREAMTEAM_HOST=dreamteam-test.
#   dreamteam_config <config.json> the config as ONE JSON object on stdout: <config.json> deep-merged (jq `*`) with
#                                  config.<host>.json beside it, parsed by scripts/lib/config_merge.py (the one parser).
#                                  rc 3 when this host's overlay EXISTS but is not one strict-JSON object: callers MUST
#                                  treat the config as invalid (block / hold / report), never fall back to the base, whose
#                                  floors may be looser or absent. A base that is not one object gives "{}" (every reader
#                                  then uses its baked defaults, as before).
#   dreamteam_uint <value> <max>   rc 0 when <value> is a decimal integer 0..max (no sign, no exponent, no fraction): used
#                                  for MEASURED numbers (free -m). Config numbers go through dreamteam_int (policy below).
dreamteam_host() {
  local h="${DREAMTEAM_HOST:-}"
  if [ -z "$h" ]; then h=$(hostname -s 2>/dev/null) || h=""; [ -n "$h" ] || { h=$(hostname 2>/dev/null); h=${h%%.*}; }; fi
  h=$(printf '%s' "$h" | tr '[:upper:]' '[:lower:]')
  [[ "$h" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] && printf '%s' "$h"
}
dreamteam_config() { # rc 0 ok (with or without an overlay); rc 3 = this host's overlay EXISTS but is not one strict-JSON
  # object (the base is printed; callers must treat it as invalid: the overlay may hold floors the base does not have);
  # any other non-zero = the parser could not run (callers: invalid). ONE parser for every reader: config_merge.py
  # (xreview #230 r7: jq and Python disagreed on what a file says, e.g. 03000).
  python3 -I "$(dirname "${BASH_SOURCE[0]}")/config_merge.py" "$1" 2>/dev/null
}
dreamteam_uint() { [[ "$1" =~ ^[0-9]{1,9}$ ]] && [ "$((10#$1))" -le "$2" ]; }
# dreamteam_int <json> <section> <key> <default>: the integer (absent → default); rc 2 with the reason on stderr when it
# is present but not an integer 0..10^7, or the section is not an object
dreamteam_int() { # the VALUE is judged, numerically, so every jq version agrees with dashboard-data.sh (jq 1.7 keeps the
  # literal 750.0 / 7.5E+2, older jq normalises it; both are the integral number 750 and valid): a JSON number, integral,
  # 0..10^7. Strings ("3000", "1e4"), booleans, null and fractions are invalid (xreview #230 r5).
  local v n; v=$(dreamteam_cfg_raw "$1" "$2" "$3")
  case "$v" in ABSENT) printf '%s' "$((10#$4))"; return 0;; BADSECTION) echo "$2 is not an object" >&2; return 2;; esac
  n=$(jq -nr --argjson v "$v" '$v | if type == "number" and . == floor and . >= 0 and . <= 10000000 then (floor | if . == 0 then 0 else . end) else error("x") end' 2>/dev/null) \
    && dreamteam_uint "$n" 10000000 || { echo "$2.$3 is '$v', not an integer 0..10000000" >&2; return 2; }
  printf '%s' "$((10#$n))"
}
# dreamteam_bool <json> <section> <key> <default>: true|false (absent → default); rc 2 when present but not a boolean
dreamteam_bool() {
  local v; v=$(dreamteam_cfg_raw "$1" "$2" "$3")
  case "$v" in ABSENT) printf '%s' "$4";; true|false) printf '%s' "$v";;
    BADSECTION) echo "$2 is not an object" >&2; return 2;; *) echo "$2.$3 is '$v', not true/false" >&2; return 2;; esac
}
# dreamteam_cfg_many <json> <spec>...: many tunables in ONE jq pass (Flow 45ac2fc5: two jq per key, ten keys, put mem-gate past
# its 5 s hook timeout on a loaded host and the harness dropped every spawn). spec = <section>.<key>:int:<default> or
# <section>.<key>:pos:<default> or <section>.<key>:bool:<true|false>. Each key is judged exactly as dreamteam_int /
# dreamteam_bool judge it, with the same
# reason text: absent (or its section absent) → the default; a section present but not an object → "<section> is not an
# object"; an int must be a JSON number, integral, 0..10^7 (750.0 and -0 are 750 and 0; strings, booleans, null and
# fractions are invalid); pos is an int that must also be at least 1 ("<section>.<key> is 0"), and its default must be too.
# ONE deliberate difference from dreamteam_int (xreview #665 r1 item 4): a default above 10^7 is a bad spec here (rc 2),
# where dreamteam_int printed it for an absent key; every default the callers pass is a literal at or under 10^7.
# a bool must be true or false. Prints one value per line in spec order, and returns 0. The FIRST
# invalid key in spec order prints its reason on stderr and returns 2 (nothing on stdout). rc 3: the input is not one JSON
# object. A jq that cannot run, or output that is not one value per spec, is rc 2 too: never a default.
dreamteam_cfg_many() {
  local json=$1 out line i=0 t v; shift
  [ "$#" -ge 1 ] || { echo "dreamteam_cfg_many: no keys" >&2; return 2; }
  local -a spec=("$@") vals=()
  for line in "${spec[@]}"; do   # the spec is the caller's literal text; a malformed one is a bug, never a default
    [[ "$line" =~ ^[A-Za-z][A-Za-z0-9]*\.[A-Za-z][A-Za-z0-9]*:((int|pos):[0-9]{1,8}|bool:(true|false))$ ]] \
      || { echo "dreamteam_cfg_many: bad spec '$line'" >&2; return 2; }
    case "$line" in *:int:*|*:pos:*) [ "$((10#${line##*:}))" -le 10000000 ] || { echo "dreamteam_cfg_many: bad spec '$line' (a default is at most 10000000)" >&2; return 2; } ;; esac
    case "$line" in *:pos:*) [ "$((10#${line##*:}))" -ge 1 ] || { echo "dreamteam_cfg_many: bad spec '$line' (a pos default is at least 1)" >&2; return 2; } ;; esac
  done
  out=$(jq -r --arg spec "${spec[*]}" '
    def judge($s; $k; $t; $d):
      if has($s) | not then {v: $d}
      elif (.[$s] | type) != "object" then {e: "\($s) is not an object"}
      elif (.[$s] | has($k)) | not then {v: $d}
      else .[$s][$k] as $x
        | if $t == "int" or $t == "pos" then
            if ($x | type) == "number" and $x == ($x | floor) and $x >= 0 and $x <= 10000000
            then (if $t == "pos" and $x < 1 then {e: "\($s).\($k) is 0"}
                  else {v: ($x | floor | if . == 0 then 0 else . end | tostring)} end)
            else {e: "\($s).\($k) is '"'"'\($x | tojson)'"'"', not an integer 0..10000000"} end
          elif ($x | type) == "boolean" then {v: ($x | tostring)}
          else {e: "\($s).\($k) is '"'"'\($x | tojson)'"'"', not true/false"} end
      end;
    if type != "object" then "O"
    else . as $c
      | [ $spec | split(" ")[] | select(length > 0) | split(":") as [$sk, $t, $d] | ($sk | split(".")) as [$s, $k]
          | $c | judge($s; $k; $t; $d) ] as $r
      | ([ $r[] | select(has("e")) ] | first) as $bad
      | if $bad then "E" + ($bad.e | gsub("\n"; " ")) else ($r[] | "V" + .v) end
    end' <<<"$json" 2>/dev/null) || { echo "the config could not be read (jq failed)" >&2; return 2; }
  case "$out" in
    O) return 3 ;;
    E*) printf '%s\n' "${out#E}" >&2; return 2 ;;
  esac
  while IFS= read -r line; do
    case "$line" in V*) vals+=("${line#V}") ;; *) echo "the config reader gave an unexpected line" >&2; return 2 ;; esac
  done <<<"$out"
  [ "${#vals[@]}" -eq "${#spec[@]}" ] || { echo "the config reader gave ${#vals[@]} values for ${#spec[@]} keys" >&2; return 2; }
  for line in "${spec[@]}"; do   # the same last check dreamteam_int makes on jq's number, then the canonical form
    t=${line#*:}; t=${t%%:*}; v=${vals[$i]}
    if [ "$t" = int ] || [ "$t" = pos ]; then
      dreamteam_uint "$v" 10000000 || { echo "${line%%:*} is '$v', not an integer 0..10000000" >&2; return 2; }
      vals[$i]=$((10#$v))
    else
      case "$v" in true|false) ;; *) echo "${line%%:*} is '$v', not true/false" >&2; return 2 ;; esac
    fi
    i=$((i + 1))
  done
  printf '%s\n' "${vals[@]}"
}
# dreamteam_cfg_raw <json> <section> <key>: "ABSENT" when the key is not there (or the section is absent), else the
# value as JSON text (so false, null, "" and "3000" stay visibly what they are). A section that is present but not an
# object prints "BADSECTION". Callers decide: ABSENT → their default; anything else must validate or they block.
dreamteam_cfg_raw() {
  jq -r --arg s "$2" --arg k "$3" 'if has($s) | not then "ABSENT" elif (.[$s] | type) != "object" then "BADSECTION"
    elif (.[$s] | has($k)) then (.[$s][$k] | tojson) else "ABSENT" end' <<<"$1" 2>/dev/null || printf 'BADSECTION'
}
