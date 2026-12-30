# dreamteam — the one CHECK line a timer job writes (FOR-AGENTS rule 24; docs/CHECKS.md).
#
#   . "$ROOT/scripts/lib/check-line.sh"
#   check_line <name> <ok|warn|fail> "<fact>" "<next/owner>"     → echoes the line; publishes it; rc 1 if not published
#   check_name <base>                                              → <base> on familiar, <base>-<host> elsewhere
#
# JSON sidecar (dreamteam#199; schema 1, written down once in docs/CHECKS.md "The JSON sidecar"): with
# CHECK_LINE_JSON=1 set by the caller, check_line ALSO writes <name>.json beside <name>.line. The text line is never
# replaced: stdout, the .line file and the return code are what they are without the switch.
#   {"schema":1,"name","status","fact","next","ts","line","items":[[field,…],…]}
# One source of values: the object is made from the same sanitized name, status, fact and next the line is made of,
# and carries the line itself. `ts` is UTC, YYYY-MM-DDTHH:MM:SSZ. `items` are the rows of the TSV file named by
# CHECK_LINE_ITEMS (one array of strings per row), and [] when that is unset or not a readable plain file. Bytes
# that are not UTF-8 never reach the file raw: jq replaces them with U+FFFD.
# A sidecar that cannot be written (no jq, a jq that fails, no room) never costs the line: the old sidecar is removed,
# ", json sidecar not written" is added to the fact, and the line is published with its own status. The sidecar is
# written first (unique temp file, then `mv -T`), so a reader holds the rule: a sidecar is current only when its
# `line` equals the .line file; a run without the switch leaves an older sidecar behind, and that rule shows it.
#
# The line is exactly three segments, `CHECK <name> <status> · <fact> · <next>`, because the Watch (plan
# checks.py, LINE) reads the fact as everything up to the FIRST " · ": a " · " inside the fact would push the rest
# into "next". So the fact's " · " become ", ", any other "·" becomes "," (no "·" is left in a fact, so none can form a
# separator with the delimiters around it: "a ·", "· a", "a · · b"), and every newline becomes a space. A status that is not ok, warn or
# fail is published as fail (an unknown verdict is never ok). The name must match the Watch's NAME
# ([a-z0-9][a-z0-9-]{0,63}) or nothing is published anywhere.
#
# Publication: a unique, exclusively created temp file in the checks dir, then `mv -T` over <name>.line, so a symlink
# at the destination is replaced and never followed, a directory there is refused, overlapping writers never share a
# temp file, and a reader never sees half a line. Dir: $DREAMTEAM_CHECKS_DIR, else ~/.local/state/checks (each host
# writes its own; the Watch reads familiar's folder, other hosts arrive by push: plan FRICTION 11-16 08:5x).

check_name() {   # check_name <base>
  local h="${DREAMTEAM_CHECK_HOST:-$(hostname 2>/dev/null)}"
  h=${h,,}; h=${h//[^a-z0-9-]/}; h=${h:-unknown-host}
  if [ "$h" = familiar ]; then printf '%s' "$1"; else printf '%s-%s' "$1" "$h"; fi
}

check_line() {   # check_line <name> <status> <fact> <next>
  local name="$1" st="$2" fact="$3" nxt="$4" dir tmp line
  case "$st" in ok|warn|fail) ;; *) fact="unknown status '${st//[^a-z]/}': ${fact}"; st=fail ;; esac
  fact=${fact//[$'\n\r']/ }
  fact=${fact// · /, }; fact=${fact//·/,}   # then NO "·" is left in a fact, so no separator can form at any edge
  nxt=${nxt//[$'\n\r']/ }
  line="CHECK ${name} ${st} · ${fact} · ${nxt}"
  if ! [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]]; then
    echo "check-line: refusing name '${name//[^[:print:]]/?}' (not [a-z0-9][a-z0-9-]{0,63}); not published" >&2
    printf '%s\n' "$line"; return 1   # printf, never echo: xpg_echo would decode a fact's \x escapes (dreamteam#640)
  fi
  dir="${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}"
  if [ "${CHECK_LINE_JSON:-0}" = 1 ] && ! _check_sidecar "$dir" "$name" "$st" "$fact" "$nxt" "$line"; then
    fact="$fact, json sidecar not written"; line="CHECK ${name} ${st} · ${fact} · ${nxt}"
  fi
  printf '%s\n' "$line"   # never echo: under xpg_echo it decodes \x1b, \x0a back into raw characters (dreamteam#640)
  mkdir -p "$dir" 2>/dev/null && [ -d "$dir" ] || { echo "check-line: no checks dir $dir" >&2; return 1; }
  tmp=$(mktemp "$dir/.$name.line.XXXXXX" 2>/dev/null) || { echo "check-line: cannot create a temp file in $dir" >&2; return 1; }
  if printf '%s\n' "$line" > "$tmp" && mv -T -f "$tmp" "$dir/$name.line" 2>/dev/null; then return 0; fi
  rm -f "$tmp"; echo "check-line: could not publish $dir/$name.line" >&2; return 1
}

_check_sidecar() {   # _check_sidecar <dir> <name> <status> <fact> <next> <line>: <dir>/<name>.json, or rc 1 and no sidecar
  local dir="$1" name="$2" items=/dev/null obj tmp ts raw="" lossy
  [ -n "${CHECK_LINE_ITEMS:-}" ] && [ -f "$CHECK_LINE_ITEMS" ] && [ ! -L "$CHECK_LINE_ITEMS" ] && [ -r "$CHECK_LINE_ITEMS" ] && items=$CHECK_LINE_ITEMS
  if mkdir -p "$dir" 2>/dev/null && [ -d "$dir" ] \
     && ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) && [[ "$ts" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
     && { lossy=$(jq -Rs 'contains("\ufffd")' < "$items" 2>/dev/null); [ "$lossy" != true ] || { raw=$(base64 -w0 < "$items" 2>/dev/null) && [ -n "$raw" ]; }; } \
     && obj=$(jq -Rsc --arg raw "$raw" --arg name "$name" --arg status "$3" --arg fact "$4" --arg next "$5" --arg ts "$ts" --arg line "$6" \
          '{schema: 1, name: $name, status: $status, fact: $fact, next: $next, ts: $ts, line: $line,
            items: (split("\n") | map(select(length > 0) | split("\t")))}
           + (if $raw == "" then {} else {items_lossy: true, items_raw_b64: $raw} end)' < "$items" 2>/dev/null) \
     && [[ "$obj" == \{*\} ]] \
     && tmp=$(mktemp "$dir/.$name.json.XXXXXX" 2>/dev/null); then
    # mktemp makes it 0600 and a rename keeps that: readable by the group like the other published files, set BEFORE
    # the rename so no reader ever meets it closed
    if printf '%s\n' "$obj" > "$tmp" && chmod 0640 "$tmp" 2>/dev/null && mv -T -f "$tmp" "$dir/$name.json" 2>/dev/null; then return 0; fi
    rm -f "$tmp"
  fi
  rm -f -- "$dir/$name.json" 2>/dev/null   # an old sidecar would describe another run; a directory there stays
  echo "check-line: the JSON sidecar $dir/$name.json could not be written (jq missing or failed, or no room); the line is published without it" >&2
  return 1
}
