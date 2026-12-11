#!/usr/bin/env bash
# One mutation per rule of the local-only allowlist (issue 372, part 1), by hand, not under run.sh.
# Each mutant is applied to a COPY of the scripts, checked to differ and to still parse, and run against the suites
# through their seams; a mutant is "red" only when a suite exits non-zero. A mutant not applied or not parsing tests
# nothing and is reported as such. PERTURB_ONLY="9 14" runs those numbers only. Run with TMPDIR set to a directory that is not /tmp.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/perturb-unpushed.XXXXXX") || exit 1
trap 'rm -rf -- "${W:?}"' EXIT
LIB=scripts/lib/unpushed_allowlist.py; CHK=scripts/unpushed-commits-check.sh
red=0; notred=0; notapplied=0; n=0
mut() {  # mut <label> <file> <old> <new> [<old2> <new2>]   (literal text; the second pair for two guards that cover each other)
  local label=$1 f=$2 old=$3 new=$4 c
  n=$((n+1)); case " ${PERTURB_ONLY:-$n} " in *" $n "*) ;; *) return ;; esac; rm -rf "${W:?}/t"; mkdir -p "$W/t"; cp -r "$ROOT/scripts" "$ROOT/tests" "$ROOT/systemd" "$W/t/" 2>/dev/null
  c=$(cat "$W/t/$f"; echo x); c=${c%x}
  case "$c" in *"$old"*) ;; *) echo "NOT APPLIED  $n $label (pattern absent)"; notapplied=$((notapplied+1)); return ;; esac
  c=${c/"$old"/"$new"}
  if [ -n "${5:-}" ]; then case "$c" in *"$5"*) c=${c/"$5"/"$6"} ;; *) echo "NOT APPLIED  $n $label (second pattern absent)"; notapplied=$((notapplied+1)); return ;; esac; fi
  printf '%s' "$c" > "$W/t/$f"
  cmp -s "$W/t/$f" "$ROOT/$f" && { echo "NOT APPLIED  $n $label (no change)"; notapplied=$((notapplied+1)); return; }
  case "$f" in *.py) python3 -I -m py_compile "$W/t/$f" 2>/dev/null || { echo "NOT APPLIED  $n $label (build error)"; notapplied=$((notapplied+1)); return; } ;;
               *) bash -n "$W/t/$f" || { echo "NOT APPLIED  $n $label (build error)"; notapplied=$((notapplied+1)); return; } ;; esac
  local a b
  UNPUSHED_SCRIPT="$W/t/$CHK" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-commits.sh" >"$W/o1" 2>&1; a=$?
  UNPUSHED_LIB="$W/t/$LIB" UNPUSHED_HELPER="$W/t/scripts/unpushed-local-only.sh" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-allowlist.sh" >"$W/o2" 2>&1; b=$?
  if [ "$a" != 0 ] || [ "$b" != 0 ]; then echo "red          $n $label  ($(grep -h FAIL "$W/o1" "$W/o2" | head -n 1 | cut -c1-90))"; red=$((red+1))
  else echo "NOT RED      $n $label"; notred=$((notred+1)); fi
}
mut "no reason accepted"            $LIB 'if len(fields) < 2 or not fields[1].strip():' 'if len(fields) < 2:'
mut "bad date accepted"             $LIB 'datetime.date.fromisoformat(fields[2])' 'pass'
mut "path outside the roots accepted" $LIB 'if not any(real.startswith(' 'if False and not any(real.startswith('
mut "duplicate path accepted"       $LIB '    if real in seen:' '    if False:'
mut "bad kind accepted"             $LIB 'if len(fields) == 5 and fields[4] not in KINDS:' 'if False:'
mut "helper lists a path twice"     $LIB 'if real in listed_reals(old):' 'if False:'
mut "helper takes no lock"          $LIB 'fcntl.flock(lockfd, fcntl.LOCK_EX | fcntl.LOCK_NB)' 'pass'
mut "helper rewrites from nothing"  $LIB 'return old + line, 0' 'return line, 0'
mut "a kind excuses any finding"    $LIB 'by_real[r][0] == k' 'True'
mut "the check ignores the list"    $CHK '[ -e "$allow" ] || [ -L "$allow" ]' 'false'
mut "an allowlist warn leaves the status"  $CHK '[ -z "$warns" ] || { status=warn;' ': || { status=warn;'
mut "counts not reduced"            $CHK '[ "$a" = ahead ] && ahead=$((ahead-1)) || noremote=$((noremote-1))' ':'
mut "control chars in a resolved path accepted" $LIB 'if any(ord(c) < 32 or ord(c) == 127 for c in real):' 'if False:'
mut "bad directory name accepted"   $LIB 'if not NAME_RE.match(os.path.basename(real)):' 'if False:'
mut "a control character in ANY field accepted" $LIB 'if any(ord(c) < 32 or ord(c) == 127 for f in fields for c in f):' 'if False:'
mut "helper takes a control character" $LIB 'return not any(ord(c) < 32 or ord(c) == 127 for c in s)' 'return True'
mut "editor temp name predictable"  $LIB 'fd, tmp = tempfile.mkstemp(prefix=".unpushed-local-only.", suffix=".tmp", dir=d)' 'tmp = os.path.join(d, f".unpushed-local-only.{os.getpid()}.tmp"); fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)'
mut "editor temp kept on failure"   $LIB '                os.unlink(tmp)' '                pass'
mut "reader crashes on a tab in a parent directory" $LIB 'return None, None, "resolved path holds a control character (tab, newline, CR ...)"' 'raise ValueError("crash")'
mut "CHECK delete unguarded"          $CHK 'rm -f -- "${sup:?}"; check_line' 'rm -f -- "$sup"; check_line'
mut "CHECK move unguarded"          $CHK 'mv -T -f -- "${newtold:?}" "${told:?}"' 'mv -T -f -- "$newtold" "$told"'
mut "wrong field count accepted"    $LIB 'if len(fields) not in (4, 5):' 'if False:'
mut "empty who accepted"            $LIB 'if not fields[3].strip():' 'if False:'
mut "empty kind column accepted"    $LIB 'if len(fields) == 5 and fields[4] not in KINDS:' 'if len(fields) == 5 and fields[4] and fields[4] not in KINDS:'
mut "trailing CRs trimmed before validation" $LIB '        fields = line.split("\t")' '        fields = line.rstrip("\r").split("\t")'
mut "live list opened following symlinks" $LIB 'os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK' 'os.O_RDONLY | os.O_NONBLOCK'
mut "non-regular list accepted"     $LIB 'if not stat.S_ISREG(st.st_mode):' 'if False:'
mut "replace without the identity check" $LIB 'if not same:' 'if False:'
mut "lock opened blocking"          $LIB 'os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)' 'os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)'
mut "hard-linked lock accepted"     $LIB 'if st.st_nlink != 1:' 'if False:'
mut "findings file opened by name" $LIB 'raw_rows, _ident = read_live(listf)' 'raw_rows = open(listf, "rb").read()'
mut "duplicate rule not shared (seen never filled)" $LIB '        if not why:
            seen.add(real)' '        if False:
            seen.add(real)'
mut "refused records counted as listed" $LIB 'return {rec[1] for _n, rec in parse_records(old) if rec is not None and rec[3] is None}' 'return {os.path.realpath(l.split("\t")[0]) for l in old.decode("utf-8", "surrogateescape").split("\n") if l.strip() and not l.startswith("#")}'
mut "remove verb still answered" $LIB '    if verb == "status" and len(a) == 3:' '    if verb == "remove" and len(a) == 3:
        return 0
    if verb == "status" and len(a) == 3:'
mut "allowlist inside the checks dir accepted" $CHK '  path_inside "$allow_real" "$checks_real" && return 0' '  false && return 0'
mut "allowlist inside the state dir accepted" $CHK '  path_inside "$allow_real" "$state_real" && return 0' '  false && return 0'
mut "hard link to a state file not compared" $CHK '"$state_real/unpushed-commits.lock"; do
    [ ! -e "$f" ] || [ ! "$allow" -ef "$f" ] || return 0' '"$state_real/unpushed-commits.lock"; do
    [ ! -e "$f" ] || true || return 0'
mut "hard link to a checks file not compared" $CHK '    [ ! -e "$f" ] || [ ! "$allow" -ef "$f" ] || return 0' '    [ ! -e "$f" ] || true || return 0'
mut "allowlist path not resolved through symlinks" $CHK 'resolve_path allow_real "$allow"' 'allow_real="$allow"'
mut "collision guard first: disabled (the publication wrapper alone remains)" $CHK 'if allow_hits_checks; then
  echo "unpushed-commits-check: the allowlist path collides' 'if false; then
  echo "unpushed-commits-check: the allowlist path collides'
mut "guard and publication wrapper both absent (the pre-fix order)" $CHK 'if allow_hits_checks; then
  echo "unpushed-commits-check: the allowlist path collides' 'if false; then
  echo "unpushed-commits-check: the allowlist path collides' '  if allow_hits_checks; then echo "unpushed-commits-check: refusing to publish onto the allowlist; nothing written" >&2; return 1; fi' '  :'
mut "preflight moved after the first publication (newline roots published before it)" $CHK 'roots_raw="${DREAMTEAM_UNPUSHED_ROOTS:-$HOME/Projects:$HOME/srv}"
# ---- PREFLIGHT BEGIN ----' 'roots_raw="${DREAMTEAM_UNPUSHED_ROOTS:-$HOME/Projects:$HOME/srv}"
case "$roots_raw" in *$'"'"'\n'"'"'*) check_line "$NAME" fail "DREAMTEAM_UNPUSHED_ROOTS holds a newline" "$OWNER"; exit $? ;; esac
# ---- PREFLIGHT BEGIN ----'
mut "checks dir inside a root accepted" $CHK '  path_inside "$checks_real" "$rr" &&' '  false &&'
mut "state dir inside a root accepted" $CHK '  path_inside "$state_real" "$rr" &&' '  false &&'
mut "allowlist state-file test dropped" $CHK 'if allow_hits_state; then' 'if false; then'
mut "unresolvable root ignored" $CHK '|| { echo "unpushed-commits-check: cannot resolve a root, so containment cannot be proved; nothing written" >&2; exit 1; }' '|| rr="$r"'
mut "preflight end marker moved before the resolution" $CHK '# ---- PREFLIGHT BEGIN ----' '# ---- PREFLIGHT END ----
# ---- PREFLIGHT BEGIN ----'
mut "root / contains nothing (the doubled-slash prefix)" $CHK '  [ "$2" = / ] && return 0' '  false && return 0'
mut "symlink loop walk dropped" $CHK '  if has_loop "$rr"; then' '  if false; then'
mut "resolved path loses a trailing newline" $CHK '  o=${o%x}; o=${o%$'"'"'\n'"'"'}' '  o=${o%x}; o=${o%$'"'"'\n'"'"'}; o=${o%$'"'"'\n'"'"'}'
mut "state dir written by the given spelling" $CHK 'STATE="$state_real"' ':'
mut "checks dir published by the given spelling" $CHK 'export DREAMTEAM_CHECKS_DIR="$checks_real"' ':'
echo "mutants: $n · red $red · not red $notred · not applied $notapplied"
[ "$notred" = 0 ] && [ "$notapplied" = 0 ]
