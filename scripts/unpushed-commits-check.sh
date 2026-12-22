#!/usr/bin/env bash
# dreamteam — CHECK unpushed-commits: repositories whose history exists on this disk only (docs/CHECKS.md).
#
#   unpushed-commits-check.sh            look at the roots, publish the line, tell each NEW finding's owner once
#   unpushed-commits-check.sh --list     also print the findings (stdout), after the line
#
# Two findings (measured by scripts/lib/unpushed_commits.py, which says exactly what they mean and do not mean):
#   ahead      commits on HEAD that no remote-tracking branch holds, the oldest at least a day old
#   no-remote  a repository with commits and no remote at all
# 2026-11-18: one repo had 14 unpushed commits for 16 days and another had no remote. A file syncer copies the
# working tree, never `.git`, so such history has ONE copy. This check makes that visible every day.
#
# Line:  CHECK unpushed-commits[-<host>] ok   · 0 of N repos ahead for a day or more, 0 without a remote · daily, owner Sen
#        CHECK …                         warn · A of N repos ahead for a day or more (oldest: <name>, <days> d), B without a remote[, E unreadable] · list: <file>
#        CHECK …                         fail · <root> is not a readable directory | the measurement did not finish · owner Sen
#        An unreadable repository is counted and makes the line warn: it was not measured, so it is never part of an ok.
#
# Roots: $DREAMTEAM_UNPUSHED_ROOTS (colon-separated, absolute), else ~/Projects:~/srv. Top-level directories only.
#        A root that does not exist on this host is a fail, not a zero.
# Age:   $DREAMTEAM_UNPUSHED_MIN_AGE seconds (default 86400). Each git call is bounded by
#        $DREAMTEAM_UNPUSHED_GIT_TIMEOUT seconds (default 120); a call that does not finish makes that repo unreadable.
# Tell:  each finding's owner hears of it ONCE, when it first appears: one message per owner per run, naming up to
#        five repos and the list file. The owner of a directory is its line in $DREAMTEAM_REPO_OWNERS (default
#        ~/.config/dreamteam/repo-owners.tsv, `<directory name><TAB><lane>`), else the lead ($DREAMTEAM_LEAD_MAIL,
#        default `sen`). Sent with $DREAMTEAM_MAIL_CMD (default `agent-mail send`). A finding that goes away and
#        comes back is told again. A message that cannot be sent is tried again at the next run. Nothing is sent
#        for a finding already told: a daily repeat is noise.
# Allowlist (issue 372): ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv}, read here, never written
#   (scripts/lib/unpushed_allowlist.py, edited by scripts/unpushed-local-only.sh); a listed repo no longer counts as a finding of
#   its kind (no-remote, or ahead for a fork with a remote) and the fact gains `, L local-only by decision, bundled <date>` and
#   warns for a refused line, a stale or missing bundle, a held repo (scripts/unpushed-bundle.sh). Docs: docs/CHECKS.md.
# Allowlist guard (see the ALLOWLIST GUARD block): first of all, before anything is published or written, the allowlist may not be,
#   lie inside, or be a hard link to, a file this run writes (the line, the sidecar, the list, the told memory, the lock, temp
#   files): stderr and exit 1. (The older guard that the checks dir and the state dir may not lie inside an inspected root is
#   unchanged below.)
# Writes nothing into any repository: no fetch, no status, GIT_OPTIONAL_LOCKS=0.
# State: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/unpushed-commits.{list,told,lock} (0600).
# Exit:  0 line published (any status) · 1 line not published · 22 bad argument · 75 another run holds the lock.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"

LIST=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # set by the argument only, never inherited
case "${1:-}" in
  "") ;;
  --list) LIST=1 ;;
  --json) CHECK_LINE_JSON=1 ;;                        # also write the JSON sidecar <name>.json (check-line.sh)
  *) echo "usage: unpushed-commits-check.sh [--list | --json]" >&2; exit 22 ;;
esac
[ "$#" -le 1 ] || { echo "usage: unpushed-commits-check.sh [--list | --json]" >&2; exit 22; }

umask 077
NAME="$(check_name unpushed-commits)"
OWNER="daily, owner Sen"
case "${XDG_STATE_HOME:-/}" in /*) ;; *) echo "XDG_STATE_HOME must be absolute" >&2; exit 22 ;; esac
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam"
# ---- ALLOWLIST GUARD BEGIN ----
# FIRST of all, before any line can be published or any file written (argument and XDG errors above only print to stderr): every
# guard decision, against ALL roots, is made here; nothing is published until the END marker has passed. A path is judged and
# then WRITTEN by ONE spelling: the canonical one (`canon`, below), which replaces DREAMTEAM_CHECKS_DIR and STATE after the
# decisions, so no write goes through the spelling that was not judged. The allowlist is READ here, never written, so it may not
# be, or lie inside, or be a hard link to, anything this run writes: the line and the sidecar in the checks dir (and their temp
# files), the list, the told memory, the lock and the temp files in the state dir. `allow_real` is the allowlist EVERYWHERE below.
GUARD_CWD=$(pwd -P 2>/dev/null && printf x) || { echo "unpushed-commits-check: cannot read the working directory; nothing written" >&2; exit 1; }
GUARD_CWD=${GUARD_CWD%x}; GUARD_CWD=${GUARD_CWD%$'\n'}; GUARD_CWD=${GUARD_CWD%/}
refuse() { echo "unpushed-commits-check: $1; nothing written" >&2; exit 1; }
path_inside() {   # path_inside <a> <b>: 0 when a is b or lies inside b (both canonical, absolute). The one containment test.
  [ "$2" = / ] && return 0                              # everything lies inside the root directory (no `//*` pattern)
  [ "$1" = "$2" ] && return 0
  case "$1" in "$2"/*) return 0 ;; esac                 # `/a/b` is not inside `/a/bc`: the separator is part of the pattern
  return 1
}
canon() {   # canon <path> <var>: the canonical path into <var>, trailing newlines of the NAME kept (a sentinel guards them)
  local cpath
  cpath=$(realpath -m -- "$1" 2>/dev/null && printf x) || return 1
  cpath=${cpath%x}; cpath=${cpath%$'\n'}                # exactly the one newline realpath prints, never the name's own
  [ -n "$cpath" ] || return 1
  printf -v "$2" '%s' "$cpath"
}
probe_class() {   # probe_class <path exactly as spelled>: ask the kernel once. 0 safe or missing · 1 symlink loop · 2 cannot be classified
  local err
  [ -e "$1" ] && return 0                               # followed, exists: safe
  err=$(LC_ALL=C stat -L -- "$1" 2>&1 >/dev/null) && return 0
  case "$err" in
    *": No such file or directory"|*": Not a directory") return 0 ;;            # missing: the deliberately supported layouts
    *": Too many levels of symbolic links") return 1 ;;
    *) return 2 ;;                                      # EACCES, ENAMETOOLONG, anything else: not safe, never "no loop"
  esac
}
walk_class() {   # walk_class <absolute spelling>: every cumulative prefix EXACTLY as supplied (`.`, `//`, `..` and a trailing `/` kept), then the whole
  local LC_ALL=C s=$1 i pre rc                          # string once. Nothing is dropped, split, joined or collapsed before the kernel is asked.
  for (( i = 1; i < ${#s}; i++ )); do
    [ "${s:i:1}" = / ] || continue
    pre=${s:0:i}; probe_class "$pre"; rc=$?; [ "$rc" = 0 ] || return "$rc"
  done
  probe_class "$s"
}
guard_walk() {   # guard_walk <path>: refuse, on stderr, a path with a loop or an unclassifiable component
  local gp=$1                                           # a relative spelling is walked as GIVEN, under the physical cwd, nothing normalised
  case "$gp" in /*) ;; *) gp="$GUARD_CWD/$gp" ;; esac
  walk_class "$gp"
  case $? in
    1) refuse "a symlink loop in a path component" ;;
    2) refuse "cannot classify a path component (not searchable, name too long or unreadable)" ;;
  esac
}
guard_canon() {   # guard_canon <what> <path> <var>: classify the spelling given, resolve it, classify the resolved path
  guard_walk "$2"
  canon "$2" "$3" || refuse "cannot resolve $1"
  guard_walk "${!3}"
}
guard_canon "the checks dir" "${DREAMTEAM_CHECKS_DIR:-$HOME/.local/state/checks}" al_checks
guard_canon "the state dir" "$STATE" al_state
allow="${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-$HOME/.config/dreamteam/unpushed-local-only.tsv}"
guard_canon "the allowlist path" "$allow" allow_real
allow_hits_checks() {   # 0 when publishing a line (or its sidecar) would write onto the allowlist
  local f
  path_inside "$allow_real" "$al_checks" && return 0
  for f in "${al_checks%/}/$NAME.line" "${al_checks%/}/$NAME.json"; do
    [ ! -e "$f" ] || [ ! "$allow_real" -ef "$f" ] || return 0
  done
  return 1
}
allow_hits_state() {    # 0 when the allowlist is, or lies inside, what this run writes in the state dir
  local f
  path_inside "$allow_real" "$al_state" && return 0
  for f in "${al_state%/}/unpushed-commits.list" "${al_state%/}/unpushed-commits.told" "${al_state%/}/unpushed-commits.lock"; do
    [ ! -e "$f" ] || [ ! "$allow_real" -ef "$f" ] || return 0
  done
  return 1
}
if allow_hits_checks; then refuse "the allowlist path collides with a checks file (it lies inside the checks dir or is one of its files)"; fi
if allow_hits_state; then refuse "the allowlist path collides with a state file (it lies inside the state dir or is one of its files)"; fi
# The roots: split without `read` (a root may hold a newline: that is a published failure line, but only AFTER every decision),
# then, for ALL of them: classified, resolved, and the checks dir may not lie inside one (stderr, exit 1). A state dir inside a
# root is decided here too and published later, at its old place, so the earlier failure lines keep their precedence.
roots_raw="${DREAMTEAM_UNPUSHED_ROOTS:-$HOME/Projects:$HOME/srv}"
ROOTS=(); rest=$roots_raw
while :; do ROOTS+=("${rest%%:*}"); case "$rest" in *:*) rest=${rest#*:} ;; *) break ;; esac; done
[ -n "${ROOTS[${#ROOTS[@]}-1]}" ] || unset 'ROOTS[${#ROOTS[@]}-1]'   # a trailing empty field is no root (as `read -a` did)
state_in_root=0
for r in "${ROOTS[@]}"; do
  case "$r" in /*) ;; *) guard_walk "$r"; continue ;; esac   # a relative root is walked as given, then refused below, with a line
  guard_canon "a root" "$r" rr
  path_inside "$al_checks" "$rr" && refuse "the checks dir lies inside an inspected root"
  ! path_inside "$al_state" "$rr" || state_in_root=1
done
# ---- ALLOWLIST GUARD END ----
# From here every write goes through the path that was judged above, never through the spelling it was given in.
DREAMTEAM_CHECKS_DIR="$al_checks"; export DREAMTEAM_CHECKS_DIR
STATE_SHOWN="$STATE"; STATE="$al_state"
eval "$(declare -f check_line | sed '1s/^check_line /_lib_check_line /')"
check_line() {   # the one publication path: never onto the allowlist, whatever is being reported
  if allow_hits_checks; then echo "unpushed-commits-check: refusing to publish onto the allowlist; nothing written" >&2; return 1; fi
  _lib_check_line "$@"
}
case "$roots_raw" in *$'\n'*|*$'\r'*) check_line "$NAME" fail "DREAMTEAM_UNPUSHED_ROOTS holds a newline" "$OWNER"; exit $? ;; esac
[ "${#ROOTS[@]}" -ge 1 ] || { check_line "$NAME" fail "no roots given" "$OWNER"; exit $?; }
min_age="${DREAMTEAM_UNPUSHED_MIN_AGE:-86400}"
[[ "$min_age" =~ ^[0-9]{1,9}$ ]] || { check_line "$NAME" fail "DREAMTEAM_UNPUSHED_MIN_AGE is not a number of seconds" "$OWNER"; exit $?; }
now="${DREAMTEAM_NOW:-$(date +%s)}"; [[ "$now" =~ ^[0-9]{1,12}$ ]] || now=$(date +%s)
# The lead's name becomes an argument of the mail command, like a mapped lane: the same plain grammar, checked first.
lead="${DREAMTEAM_LEAD_MAIL:-sen}"
[[ "$lead" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || { check_line "$NAME" fail "DREAMTEAM_LEAD_MAIL is not a plain lane name" "$OWNER"; exit $?; }

for r in "${ROOTS[@]}"; do
  case "$r" in /*) ;; *) check_line "$NAME" fail "a root is not an absolute path" "$OWNER"; exit $? ;; esac
  [ -d "$r" ] && [ -r "$r" ] && [ -x "$r" ] || { check_line "$NAME" fail "${r/#$HOME/\~} is not a readable directory" "$OWNER"; exit $?; }
done
# The state dir may not lie inside a root: decided in the guard block above (resolved through every symlink, against ALL
# roots) and said here, BEFORE anything is created in it.
[ "$state_in_root" = 0 ] || { check_line "$NAME" fail "the state dir lies inside an inspected root: nothing was written there" "$OWNER"; exit $?; }
mkdir -p "$STATE" 2>/dev/null && [ -d "$STATE" ] || { check_line "$NAME" fail "no state dir $STATE_SHOWN" "$OWNER"; exit $?; }
LOCK="$STATE/unpushed-commits.lock"
if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && { [ ! -f "$LOCK" ] || [ ! -O "$LOCK" ]; }; }; then
  check_line "$NAME" fail "lock file is a symlink or not ours" "$OWNER"; exit $?
fi
exec 9>> "$LOCK" || { check_line "$NAME" fail "cannot open the lock in $STATE" "$OWNER"; exit $?; }
flock -n 9 || { echo "unpushed-commits-check: another run holds the lock; nothing published" >&2; exit 75; }

# The state files this run reads must be plain files of ours, or absent: a symlink there could point into a
# repository, and this check never writes into one. Refused before anything is measured.
told="$STATE/unpushed-commits.told"
for f in "$told" "$STATE/unpushed-commits.list"; do
  if [ -L "$f" ] || { [ -e "$f" ] && { [ ! -f "$f" ] || [ ! -O "$f" ]; }; }; then
    check_line "$NAME" fail "a state file is a symlink or not a plain file of ours: $(basename -- "$f")" "$OWNER"; exit $?
  fi
done

# The measurement: idle I/O and low priority where the tools exist (the server's copy is on a slow disk).
pre=()
command -v ionice >/dev/null 2>&1 && pre+=(ionice -c3)
command -v nice >/dev/null 2>&1 && pre+=(nice -n 15)
raw=$(mktemp "$STATE/.unpushed-commits.raw.XXXXXX") || { check_line "$NAME" fail "no temp file in $STATE" "$OWNER"; exit $?; }
cleanup() { local x; for x in "$raw" "${newlist:-}" "${newtold:-}"; do [ -z "$x" ] || rm -f -- "${x:?}"; done; }
trap cleanup EXIT
"${pre[@]}" python3 -I "$ROOT/scripts/lib/unpushed_commits.py" "$now" "$min_age" "${ROOTS[@]}" > "$raw" 2>/dev/null 9>&-
mrc=$?
res=$(grep -c '^RESULT ' "$raw" 2>/dev/null || true)
last=$(tail -n 1 "$raw" 2>/dev/null)
if [ "$mrc" != 0 ] || [ "$res" != 1 ] || [[ ! "$last" =~ ^RESULT\ repos=([0-9]+)\ ahead=([0-9]+)\ noremote=([0-9]+)\ errors=([0-9]+)\ young=([0-9]+)\ empty=([0-9]+)$ ]]; then
  check_line "$NAME" fail "the measurement did not finish (exit $mrc): nothing was counted" "$OWNER"; exit $?
fi
repos=${BASH_REMATCH[1]}; ahead=${BASH_REMATCH[2]}; noremote=${BASH_REMATCH[3]}; errors=${BASH_REMATCH[4]}

# The list: every finding line, in the measurer's order, minus the RESULT line. Its row count must equal the counts.
listf="$STATE/unpushed-commits.list"
listshown="$STATE_SHOWN/unpushed-commits.list"   # shown to people in the original spelling; every write uses $listf
newlist=$(mktemp "$STATE/.unpushed-commits.list.XXXXXX") || { check_line "$NAME" fail "no temp file in $STATE" "$OWNER"; exit $?; }
grep -v '^RESULT ' "$raw" > "$newlist" || true
rows=$(wc -l < "$newlist")
if [ "$rows" != $(( ahead + noremote + errors )) ] || grep -qvE $'^(ahead|no-remote|error)\t/[^\t]*\t[0-9]+\t[0-9]+$' "$newlist"; then
  check_line "$NAME" fail "the findings do not match their own counts: nothing is reported" "$OWNER"; exit $?
fi
# The local-only allowlist (issue 372; scripts/lib/unpushed_allowlist.py): READ here, never written. A row it excuses
# (kind no-remote: a no-remote row; kind ahead: an ahead row) leaves the list and the counts; the line then says how many
# repos are local-only by decision, the newest bundle's date, and warns for a refused line, a stale or missing bundle
# and a repo held for its size. A missing list is an empty one and adds nothing to the line.
extra=""; warns=""
if [ -e "$allow_real" ] || [ -L "$allow_real" ]; then
  ast=$(DREAMTEAM_UNPUSHED_ROOTS="$roots_raw" DREAMTEAM_UNPUSHED_LOCAL_ONLY="$allow_real" "${pre[@]}" python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" \
        status "${DREAMTEAM_BUNDLE_DIR:-$HOME/backups/git-bundles}" "$STATE/unpushed-bundle.held" "$newlist" 2>/dev/null 9>&-) \
    || { check_line "$NAME" fail "the allowlist was not read: nothing was counted" "$OWNER"; exit $?; }
  sup=$(mktemp "$STATE/.unpushed-commits.sup.XXXXXX") || { check_line "$NAME" fail "no temp file in $STATE" "$OWNER"; exit $?; }
  listed=0; lo=0; bdate=""; sa=0; sn=0
  # the counts are lowered only AFTER the excused rows have left the list (issue 377 F10): until then they are only counted here
  while IFS=$'\t' read -r k a b; do
    case "$k" in
      SUPPRESS) printf '%s\t%s\n' "$a" "$b" >> "$sup"; [ "$a" = ahead ] && sa=$((sa+1)) || sn=$((sn+1)) ;;
      LISTED) listed=$a ;;
      LOCALONLY) lo=$a ;;
      BUNDLED) bdate=$a ;;
      WARN) warns="$warns; $a" ;;
    esac
  done <<< "$ast"
  if [ -s "$sup" ]; then
    kept=$(mktemp "$STATE/.unpushed-commits.kept.XXXXXX") || { rm -f -- "${sup:?}"; check_line "$NAME" fail "no temp file in $STATE" "$OWNER"; exit $?; }
    if ! awk -F '\t' 'NR==FNR { drop[$1 "\t" $2]=1; next } !(($1 "\t" $2) in drop)' "$sup" "$newlist" > "$kept" || ! cat -- "$kept" > "$newlist"; then
      rm -f -- "${kept:?}" "${sup:?}"
      check_line "$NAME" fail "the allowlist could not be applied to the findings: nothing is reported" "$OWNER"; exit $?
    fi
    rm -f -- "${kept:?}"
  fi
  rm -f -- "${sup:?}"
  ahead=$((ahead - sa)); noremote=$((noremote - sn))
  # and the list must still match its counts: a row excused but not removed (or removed but not excused) is never reported
  if [ "$(wc -l < "$newlist")" != $(( ahead + noremote + errors )) ]; then
    check_line "$NAME" fail "the findings do not match their own counts after the allowlist: nothing is reported" "$OWNER"; exit $?
  fi
  if [ "$listed" -gt 0 ]; then
    extra=", $lo local-only by decision"
    [ -n "$bdate" ] && extra="$extra, bundled $bdate"
  fi
fi
mv -T -f -- "${newlist:?}" "${listf:?}" || { check_line "$NAME" fail "could not write the list" "$OWNER"; exit $?; }

if [ "$ahead" = 0 ] && [ "$noremote" = 0 ] && [ "$errors" = 0 ]; then
  status=ok
  fact="0 of $repos repos ahead for a day or more, 0 without a remote"
  nxt="$OWNER"
else
  status=warn
  fact="$ahead of $repos repos ahead for a day or more"
  if [ "$ahead" -gt 0 ]; then
    # the oldest: smallest epoch among the `ahead` rows
    IFS=$'\t' read -r _ opath _ oepoch < <(grep $'^ahead\t' "$listf" | sort -t $'\t' -k4,4n | head -n 1)
    fact="$fact (oldest: $(basename -- "$opath"), $(( (now - oepoch) / 86400 )) d)"
  fi
  fact="$fact, $noremote without a remote"
  [ "$errors" -gt 0 ] && fact="$fact, $errors unreadable"
  nxt="list: ${listshown/#$HOME/\~}"
fi
fact="$fact$extra$warns"
[ -z "$warns" ] || { status=warn; nxt="list: ${listshown/#$HOME/\~}"; }
CHECK_LINE_ITEMS=$listf                              # this run's list: [kind, path, commits, epoch] per row
check_line "$NAME" "$status" "$fact" "$nxt"; rc=$?
[ "$LIST" = 1 ] && cat -- "$listf"

# Tell each NEW finding's owner once. `told` holds "<kind>\t<path>" for findings already told.
# (The memory file was checked before the measurement: a plain file of ours, or absent. It is only ever replaced by
# a rename, never opened for writing, so nothing can be written through it.)
[ -e "$told" ] || { nt=$(mktemp "$STATE/.unpushed-commits.told.XXXXXX") && mv -T -f -- "${nt:?}" "${told:?}"; } \
  || { echo "unpushed-commits-check: told memory could not be created; nobody is told this run" >&2; exit "$rc"; }
owners="${DREAMTEAM_REPO_OWNERS:-$HOME/.config/dreamteam/repo-owners.tsv}"
owner_of() {   # directory name → lane (a plain lane name from the map), else the lead
  local o=""
  if [ -f "$owners" ] && [ ! -L "$owners" ]; then
    # the name goes through the environment: `awk -v` would read backslash sequences in a directory name
    o=$(LOOKUP_NAME="$1" awk -F '\t' '$1 == ENVIRON["LOOKUP_NAME"] { print $2; exit }' "$owners" 2>/dev/null)
  fi
  [[ "$o" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] && printf '%s' "$o" || printf '%s' "$lead"
}
read -r -a mailcmd <<< "${DREAMTEAM_MAIL_CMD:-agent-mail send}"
host="${DREAMTEAM_CHECK_HOST:-$(hostname 2>/dev/null)}"
declare -A news=() count=()
while IFS=$'\t' read -r kind path n _; do
  [ "$kind" = error ] && continue                      # unreadable is in the line; it has no owner to act on it
  grep -qxF -- "$kind"$'\t'"$path" "$told" && continue
  o=$(owner_of "$(basename -- "$path")")
  count[$o]=$(( ${count[$o]:-0} + 1 ))
  [ "${count[$o]}" -le 5 ] && news[$o]="${news[$o]:-}${news[$o]:+; }$(basename -- "$path") ($kind, $n commits)"
done < "$listf"
newtold=$(mktemp "$STATE/.unpushed-commits.told.XXXXXX") || { echo "unpushed-commits-check: told memory not recorded" >&2; exit "$rc"; }
# Keep what is still a finding. A finding that went away is forgotten, so its return is told again; but only a
# MEASUREMENT can say it went away: a repo that could not be read this run keeps its memory (or every hiccup of an
# unreadable repo would tell its owner again).
while IFS= read -r line; do
  [ -n "$line" ] || continue
  if grep -qF -- "$line"$'\t' "$listf" || grep -qF -- "error"$'\t'"${line#*$'\t'}"$'\t' "$listf"; then
    printf '%s\n' "$line" >> "$newtold"
  fi
done < "$told"
for o in "${!news[@]}"; do
  more=""; [ "${count[$o]}" -gt 5 ] && more="; and $(( ${count[$o]} - 5 )) more"
  msg="CHECK $NAME: history on ${host:-?} only, yours to push or give a remote: ${news[$o]}$more. List: ${listshown/#$HOME/\~}"
  if "${mailcmd[@]}" "$o" "$msg" >/dev/null 2>&1 9>&-; then
    while IFS=$'\t' read -r kind path _; do
      [ "$kind" = error ] && continue
      [ "$(owner_of "$(basename -- "$path")")" = "$o" ] || continue
      grep -qxF -- "$kind"$'\t'"$path" "$newtold" || printf '%s\t%s\n' "$kind" "$path" >> "$newtold"
    done < "$listf"
  else
    echo "unpushed-commits-check: message to $o not sent (will retry next run)" >&2
  fi
done
mv -T -f -- "${newtold:?}" "${told:?}" || echo "unpushed-commits-check: told memory not recorded" >&2
exit "$rc"
