#!/usr/bin/env bash
# dreamteam — CHECK model-default: does every fleet host's ~/.claude/settings.json set `.model` to an Opus model?
# (friction row b64488d.) READ-ONLY: nothing is written but the CHECK line; each host's settings file is only read.
#
# THE RULE: docs/MODEL-POLICY.md, section "Fleet default": `.model` (the model a session on any fleet host starts on when
# nothing names another) is ANY `claude-opus-*` id, judged by lane_model_ok in scripts/lib/lane-launch-lib.sh, the one
# Opus test the lane launch uses. Which Opus is JP's pick in his synced settings.json (claude-opus-5-6 since 12-28 13:09;
# it was claude-opus-5-5): a pinned id read his pick as a fleet failure on 2026-12-30 06:38 (Sen 06:43).
#
#   model-default-check.sh        read `.model` on every host in the list and judge it against the default
#
# How each host is read: the local host (its name is `hostname -s`) directly from <claude home>/settings.json; every
# other host over ssh (BatchMode, a short ConnectTimeout, so no prompt and no long hang), running python3 there on a
# program sent on stdin that prints ONE word and the value: nothing else of the settings file leaves the host. Each
# probe is bounded by `timeout`.
#
# Per host:
#   ok           .model is an Opus id (claude-opus-*, a [1m]-style suffix allowed)
#   wrong        .model is set to anything else (another family, a short name, a value that is not a string) -> fail
#   unset        no .model key (the session then starts on the CLI's own default, not the fleet's) -> fail
#   unreachable  ssh failed or timed out, or printed nothing usable                                 -> warn
#   missing      no settings.json                                                                    -> warn
#   unreadable   settings.json cannot be read (permissions, too large, an I/O error)                 -> warn
#   invalid      settings.json is not valid JSON, or not a JSON object                               -> warn
# WARN OR FAIL, the choice and its reason: a host whose value was READ and is not the default is fail (a known
# divergence: lanes on that host start on another model, at another price). A host that could NOT be judged is warn,
# never ok: an unjudged host is not an ok one, but it is not a known divergence either, and gpu0/gpu1 sleep (a
# sleeping host would otherwise turn the line red every hour for no policy reason). The line names every host that
# is not ok, with its value or its reason. fail wins over warn; ok only when EVERY host is ok.
#
# Line:  CHECK model-default ok   · 5 hosts on claude-opus-5-6 (familiar, katana, serialhub, gpu0, gpu1) · hourly, owner Sen
#        (hosts on different Opus ids: each value with its hosts, "...-5-5 (katana); claude-opus-5-6 (familiar)")
#        CHECK model-default fail · katana claude-sonnet-5-5; gpu1 unset; 3 ok, expected an Opus id (claude-opus-*) · …
#        CHECK model-default warn · gpu0 unreachable; 4 ok, expected an Opus id (claude-opus-*) · hourly, owner Sen
# Every value from a settings file is escaped (anything outside printable ASCII becomes \xNN) and cut to 60
# characters, so the result is ONE physical line.
# Seams (tests need no real ssh): DREAMTEAM_MODEL_DEFAULT_HOSTS (space-separated, default "familiar katana serialhub
#        gpu0 gpu1"), DREAMTEAM_MODEL_DEFAULT_SSH (the ssh command and its options, default below),
#        DREAMTEAM_MODEL_DEFAULT_EXPECT (one exact id in place of the Opus rule; default empty = the rule),
#        DREAMTEAM_MODEL_DEFAULT_LOCAL (the host read
#        locally, default `hostname -s`), DREAMTEAM_MODEL_DEFAULT_TIMEOUT (seconds per host, default 20),
#        DREAMTEAM_CLAUDE_HOME (the local claude home, default ~/.claude).
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/lane-launch-lib.sh"   # lane_model_ok
[ "$#" -eq 0 ] || { echo "usage: model-default-check.sh" >&2; exit 22; }

NAME="$(check_name model-default)"
OWNER="hourly, owner Sen"
EXPECT="${DREAMTEAM_MODEL_DEFAULT_EXPECT:-}"   # empty: the Opus rule (docs/MODEL-POLICY.md "Fleet default")
want="${EXPECT:-an Opus id (claude-opus-*)}"
judged_ok() { if [ -n "$EXPECT" ]; then [ "$1" = "$EXPECT" ]; else [ -n "$1" ] && lane_model_ok "$1"; fi; }
HOSTS="${DREAMTEAM_MODEL_DEFAULT_HOSTS:-familiar katana serialhub gpu0 gpu1}"
LOCAL="${DREAMTEAM_MODEL_DEFAULT_LOCAL:-$(hostname -s 2>/dev/null)}"
TMO="${DREAMTEAM_MODEL_DEFAULT_TIMEOUT:-20}"; [[ "$TMO" =~ ^[1-9][0-9]{0,2}$ ]] || TMO=20
CH="${DREAMTEAM_CLAUDE_HOME:-$HOME/.claude}"
read -r -a SSH <<<"${DREAMTEAM_MODEL_DEFAULT_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5}"

# The probe: python3 -I reads this program from stdin, the settings path from argv; prints "<word>[\t<value>]".
PROBE='import json, os, sys
def esc(v, n=60):
    s = "".join(c if 0x20 <= ord(c) < 0x7f else "\\x%02x" % (ord(c) & 0xff) if ord(c) < 0x100 else "\\u%04x" % ord(c) for c in str(v))
    return s if len(s) <= n else s[:n - 3] + "..."
p = os.path.expanduser(sys.argv[1])
try:
    with open(p, "rb") as f:
        raw = f.read(4 * 1024 * 1024 + 1)
except FileNotFoundError:
    print("missing"); sys.exit(0)
except Exception as e:
    print("unreadable\t" + esc(type(e).__name__)); sys.exit(0)
if len(raw) > 4 * 1024 * 1024:
    print("unreadable\tover 4 MiB"); sys.exit(0)
try:
    d = json.loads(raw.decode("utf-8"))
except Exception:
    print("invalid\tnot valid JSON"); sys.exit(0)
if not isinstance(d, dict):
    print("invalid\tnot a JSON object"); sys.exit(0)
if "model" not in d:
    print("unset"); sys.exit(0)
m = d["model"]
print("value\t" + (esc(m) if isinstance(m, str) else esc("non-string " + json.dumps(m))))
'

probe() {   # probe <host>: prints "<word>[\t<value>]"; anything unusable is "unreachable"
  local h="$1" out rc
  if [ "$h" = "$LOCAL" ]; then
    out=$(printf '%s' "$PROBE" | timeout "$TMO" python3 -I - "$CH/settings.json" 2>/dev/null); rc=$?
    [ "$rc" = 0 ] || { printf 'unreadable\tthe local probe failed (rc %s)' "$rc"; return; }
  else
    # the ~ is the REMOTE home: it must reach the remote side unexpanded (the probe also expands it itself)
    # shellcheck disable=SC2088
    out=$(printf '%s' "$PROBE" | timeout "$TMO" "${SSH[@]}" "$h" python3 -I - '~/.claude/settings.json' 2>/dev/null); rc=$?
    [ "$rc" = 0 ] || { if [ "$rc" = 124 ]; then printf 'unreachable\tno answer in %ss' "$TMO"; else printf 'unreachable\tssh rc %s' "$rc"; fi; return; }
  fi
  case "${out%%$'\t'*}" in
    value|unset|missing|unreadable|invalid) printf '%s' "${out%%$'\n'*}" ;;
    *) printf 'unreachable\tthe probe printed nothing usable' ;;
  esac
}

st=ok; okn=0; vals=(); declare -A on=(); bad=()
for h in $HOSTS; do
  [[ "$h" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || { bad+=("a host name that is not one ($(printf '%q' "${h:0:40}")) unjudged"); [ "$st" = fail ] || st=warn; continue; }
  r=$(probe "$h"); w="${r%%$'\t'*}"; v=""; [ "$w" = "$r" ] || v="${r#*$'\t'}"
  case "$w" in
    value)
      if judged_ok "$v"; then
        okn=$((okn + 1)); [ -n "${on[$v]+x}" ] || vals+=("$v"); on[$v]="${on[$v]:+${on[$v]}, }$h"
      else bad+=("$h $v"); st=fail; fi ;;
    unset)   bad+=("$h unset"); st=fail ;;
    *)       bad+=("$h $w${v:+ ($v)}"); [ "$st" = fail ] || st=warn ;;
  esac
done

join() { local sep="$1" out="" x; shift; for x in "$@"; do out+="${out:+$sep}$x"; done; printf '%s' "$out"; }
if [ "$st" = ok ] && [ "$okn" -gt 0 ]; then
  groups=(); for x in "${vals[@]}"; do groups+=("$x (${on[$x]})"); done
  fact="$okn hosts on $(join '; ' "${groups[@]}")"
elif [ "$st" = ok ]; then
  st=warn; fact="no host to check (the host list is empty)"
else
  fact="$(join '; ' "${bad[@]}"); $okn ok, expected $want"
fi
check_line "$NAME" "$st" "$fact" "$OWNER"
