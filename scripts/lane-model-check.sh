#!/usr/bin/env bash
# dreamteam — CHECK lane-model: is every registered lane on Opus? (JP 2026-12-27 18:30, a hard rule: "lanes themselves
# have to be opus"; Flow b6616c9d; docs/MODEL-POLICY.md "Per-lane assignment".) READ-ONLY: nothing is written but the
# CHECK line; it starts, types into and ends nothing.
#
#   lane-model-check.sh           every host in the list; publishes CHECK lane-model (the nightly timer, on familiar)
#   lane-model-check.sh --local   this host only: the same line on stdout, without "CHECK", never published
#                                 (lane-relaunch.sh ends with it; a partial line must not replace the fleet's)
#
# Two facts per lane of the registry (~/.claude/state/dreamteam/lanes/<name>.lane, the records of that host only):
#   runs     what the lane's pane title says now, "🕯 <Model> · <effort>", which scripts/statusline.sh writes. Only the
#            lane's OWN pane counts, the one its record names: teammates in the same tmux session may run Sonnet or Haiku.
#            When that pane is gone, the session's only pane counts; with several there is no telling, so: unjudged
#   record   the record's model=, what a relaunch would start it on (none = the fleet default, which is Opus). Judged by
#            lane_model_ok in scripts/lib/lane-launch-lib.sh, the test the launch itself uses
# A lane is bad when either is not Opus. A lane that is not running (no session, or only a shell in its pane) is judged by
# its record alone, parked or not, and counted as such.
#
# How a host is read: the local one (`hostname -s`) directly, the others over ssh (BatchMode, a short ConnectTimeout, each
# bounded by `timeout`), running python3 there on a program sent on stdin. It prints one line per lane and an end line
# with their number; an answer without that end line is no answer.
#
# Status: fail when a lane is known not to be on Opus. warn when a host or a lane could not be judged (unreachable, a
# title that names no model, a refused record) or no lane was seen at all: never ok. fail wins, and names both.
# It raises no Flow row itself (no CHECK in this repo does): it prints the line and exits 1, so its unit shows as failed.
#
# Line:  CHECK lane-model ok   · 17 lanes on Opus on 5 hosts (2 not running: judged by the record) · nightly, owner Sen
#        CHECK lane-model fail · <lane>@<host> runs Sonnet 5.5, record claude-sonnet-5-5; 16 of 17 lanes on Opus · …
#        CHECK lane-model warn · katana unreachable (ssh rc 255); 14 of 14 lanes on Opus · nightly, owner Sen
# Not seen: a Claude session nobody registered; the lead (never in the registry; it runs on Mythos); a model= in a lane's
# settings sidecar, until the lane runs and its title shows it.
# Seams (tests): DREAMTEAM_LANE_MODEL_HOSTS (default "familiar katana serialhub gpu0 gpu1"), _SSH (the ssh command),
#        _LOCAL (the host read locally), _TIMEOUT (seconds per host, default 20), DREAMTEAM_LANE_REGISTRY (the local
#        registry), DREAMTEAM_TMUX_SOCKET (the local tmux -L name); LANE_MODEL_HOSTNAME (a remote's own name).
# Exit: 0 no lane known to be off Opus (ok or warn) · 1 at least one lane is not on Opus · 3 the line was not published
#       · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/lane-launch-lib.sh"   # lane_model_ok
ONE=0
case "$#:${1:-}" in 0:) ;; 1:--local) ONE=1 ;; *) echo "usage: lane-model-check.sh [--local]" >&2; exit 22 ;; esac

LOCAL="${DREAMTEAM_LANE_MODEL_LOCAL:-$(hostname -s 2>/dev/null)}"; LOCAL=${LOCAL,,}
HOSTS="${DREAMTEAM_LANE_MODEL_HOSTS:-familiar katana serialhub gpu0 gpu1}"
[ "$ONE" = 0 ] || HOSTS=$LOCAL
TMO="${DREAMTEAM_LANE_MODEL_TIMEOUT:-20}"; [[ "$TMO" =~ ^[1-9][0-9]{0,2}$ ]] || TMO=20
read -r -a SSH <<<"${DREAMTEAM_LANE_MODEL_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5}"

# The probe: python3 -I - <registry dir> <seconds for tmux> [<host name> [<tmux socket>]]. One line per lane of that
# host, tab-separated: "lane", name, record (ok | refused), record model, run (down | title | none | gone | unread), model
# in the title. Then "end", their number.
PROBE='import glob, os, re, stat, subprocess, sys
def esc(v, n=60):
    s = "".join(c if 0x20 <= ord(c) < 0x7f else "\\x%02x" % ord(c) if ord(c) < 0x100 else "\\u%04x" % ord(c) for c in v)
    return s if len(s) <= n else s[:n - 3] + "..."
a = sys.argv[1:] + ["", ""]
reg, secs = os.path.expanduser(a[0]), float(a[1])
host = (a[2] or os.environ.get("LANE_MODEL_HOSTNAME") or os.uname().nodename).split(".")[0].lower()
panes, tmux_ok = {}, True
try:
    p = subprocess.run(["tmux", "-u"] + (["-L", a[3]] if a[3] else []) + ["list-panes", "-a", "-F",
        "#{session_name}:#{window_index}.#{pane_index}|#{pane_current_command}|#{pane_title}"],
        capture_output=True, timeout=secs, stdin=subprocess.DEVNULL)
    err = p.stderr.decode("utf-8", "replace")
    if p.returncode != 0:
        tmux_ok = "no server running" in err or ("error connecting" in err and "No such file" in err)
    for l in p.stdout.decode("utf-8", "replace").split("\n") if p.returncode == 0 else []:
        w = l.split("|", 2)
        if len(w) == 3 and ":" in w[0]:
            panes.setdefault(w[0].rsplit(":", 1)[0], {})[w[0]] = (w[1], w[2])
except (OSError, subprocess.SubprocessError):
    tmux_ok = False
TITLE = re.compile(r"^\U0001F56F\ufe0f? ([A-Z][A-Za-z]*) ([0-9]+(?:\.[0-9]+)*)(?= |$)")
SHELLS = {"bash", "sh", "zsh", "dash", "fish"}
def record(f):
    st = os.lstat(f)
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o022 or st.st_size > 65536:
        return None
    d = {}
    for l in open(f, encoding="utf-8", errors="replace").read().rstrip("\n").split("\n"):
        k, s, v = l.partition("=")
        if not s or k in d:
            return None
        d[k] = v
    return d if all(k in d for k in ("name", "host", "pane", "model")) and d["name"] == os.path.basename(f)[:-5] else None
n = 0
for f in sorted(glob.glob(os.path.join(glob.escape(reg), "*.lane"))):
    try:
        d = record(f)
    except OSError:
        d = None
    name = esc(os.path.basename(f)[:-5], 63)
    n += 1
    if d is None:
        print("lane", name, "refused", "", "none", "", sep="\t"); continue
    if d["host"].lower() != host:
        n -= 1; continue
    mine, run, m = panes.get(d["name"], {}), "down", None
    if not tmux_ok:
        run = "unread"
    elif mine:
        at = mine.get(d["pane"]) or (list(mine.values())[0] if len(mine) == 1 else None)
        if at is None:
            run = "gone"
        elif at[0] not in SHELLS:
            m = TITLE.match(at[1]); run = "title" if m else "none"
    print("lane", name, "ok", esc(d["model"]), run, esc(m.group(1) + " " + m.group(2)) if m else "", sep="\t")
print("end", n, sep="\t")
'

WHY=""; ROWS=""
probe() {   # probe <host>: 0 and the lane lines in ROWS, or 1 and the reason in WHY
  local h="$1" out rc n
  if [ "$h" = "$LOCAL" ]; then
    out=$(printf '%s' "$PROBE" | timeout "$TMO" python3 -I - "${DREAMTEAM_LANE_REGISTRY:-$HOME/.claude/state/dreamteam/lanes}" "$((TMO > 5 ? 5 : TMO - 1)).5" "$h" "${DREAMTEAM_TMUX_SOCKET:-}" 2>/dev/null); rc=$?
    [ "$rc" = 0 ] || { WHY="the local probe failed, rc $rc"; return 1; }
  else
    # the ~ is the REMOTE home: it must reach the remote side unexpanded (the probe expands it itself)
    # shellcheck disable=SC2088
    out=$(printf '%s' "$PROBE" | timeout "$TMO" "${SSH[@]}" "$h" python3 -I - "'~/.claude/state/dreamteam/lanes'" "$((TMO > 5 ? 5 : TMO - 1)).5" 2>/dev/null); rc=$?
    [ "$rc" = 0 ] || { if [ "$rc" = 124 ]; then WHY="no answer in ${TMO}s"; else WHY="ssh rc $rc"; fi; return 1; }
  fi
  ROWS=$(grep '^lane'$'\t' <<<"$out"); n=$(grep -c . <<<"$ROWS")
  [ "$(tail -n 1 <<<"$out")" = "end"$'\t'"$n" ] || { WHY="the probe printed nothing usable"; return 1; }
}

bad=(); odd=(); total=0; on=0; down=0; hosts=0
for h in $HOSTS; do
  [[ "$h" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || { odd+=("a host name that is not one ($(printf '%q' "${h:0:40}")) unjudged"); continue; }
  probe "$h" || { odd+=("$h unreachable ($WHY)"); continue; }
  hosts=$((hosts + 1))
  # a tab is IFS white space, so empty fields would fold: every field is read with a different separator
  while IFS=$'\x1f' read -r _ name rec model run title; do
    [ -n "$name" ] || continue
    total=$((total + 1)); why=""; who="$name@$h"
    [ "$rec" = ok ] || { odd+=("$who unjudged (its record is refused)"); continue; }
    [ "$run" != title ] || [ "${title%% *}" = Opus ] || why="runs $title"
    lane_model_ok "$model" || why="${why:+$why, }record $model"
    if [ -n "$why" ]; then bad+=("$who $why"); continue; fi
    case "$run" in
      title) on=$((on + 1)) ;;
      down)  on=$((on + 1)); down=$((down + 1)) ;;
      gone)  odd+=("$who unjudged (its recorded pane is gone)") ;;
      none)  odd+=("$who unjudged (its pane title names no model)") ;;
      *)     odd+=("$who unjudged (its pane titles could not be read)") ;;
    esac
  done < <(tr '\t' '\037' <<<"$ROWS")
done

st=ok; [ "${#odd[@]}" = 0 ] || st=warn; [ "${#bad[@]}" = 0 ] || st=fail
note=""; [ "$down" = 0 ] || note=" ($down not running: judged by the record)"
if [ "$st" = ok ] && [ "$total" = 0 ]; then st=warn; fact="no registered lane was seen on any host"
elif [ "$st" = ok ]; then fact="$on lanes on Opus on $hosts hosts$note"
else
  fact=""; for x in "${bad[@]}" "${odd[@]}"; do fact+="$x; "; done
  fact+="$on of $total lanes on Opus$note"
fi
if [ "$ONE" = 1 ]; then printf 'lane-model %s · %s\n' "$st" "$fact"
else check_line "$(check_name lane-model)" "$st" "$fact" "nightly, owner Sen" || exit 3; fi
[ "$st" != fail ]
