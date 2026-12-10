#!/usr/bin/env bash
# One mutation per rule of the local-only allowlist and the bundle run (issue 372), by hand, not under run.sh.
# Each mutant is applied to a COPY of the scripts, checked to differ and to still parse, and run against the suites
# through their seams; a mutant is "red" only when a suite exits non-zero. A mutant not applied or not parsing tests
# nothing and is reported as such. PERTURB_ONLY="9 14" runs those numbers only. Run with TMPDIR set to a directory that is not /tmp.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/perturb-unpushed.XXXXXX") || exit 1
trap 'rm -rf -- "$W"' EXIT
LIB=scripts/lib/unpushed_allowlist.py; CHK=scripts/unpushed-commits-check.sh; BUN=scripts/unpushed-bundle.sh
red=0; notred=0; notapplied=0; n=0
mut() {  # mut <label> <file> <old> <new>   (literal text)
  local label=$1 f=$2 old=$3 new=$4 c
  n=$((n+1)); case " ${PERTURB_ONLY:-$n} " in *" $n "*) ;; *) return ;; esac; rm -rf "$W/t"; mkdir -p "$W/t"; cp -r "$ROOT/scripts" "$ROOT/tests" "$ROOT/systemd" "$W/t/" 2>/dev/null
  c=$(cat "$W/t/$f"; echo x); c=${c%x}
  case "$c" in *"$old"*) ;; *) echo "NOT APPLIED  $n $label (pattern absent)"; notapplied=$((notapplied+1)); return ;; esac
  printf '%s' "${c/"$old"/"$new"}" > "$W/t/$f"
  cmp -s "$W/t/$f" "$ROOT/$f" && { echo "NOT APPLIED  $n $label (no change)"; notapplied=$((notapplied+1)); return; }
  case "$f" in *.py) python3 -I -m py_compile "$W/t/$f" 2>/dev/null || { echo "NOT APPLIED  $n $label (build error)"; notapplied=$((notapplied+1)); return; } ;;
               *) bash -n "$W/t/$f" || { echo "NOT APPLIED  $n $label (build error)"; notapplied=$((notapplied+1)); return; } ;; esac
  local a b
  UNPUSHED_SCRIPT="$W/t/$CHK" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-commits.sh" >"$W/o1" 2>&1; a=$?
  UNPUSHED_HELPER="$W/t/scripts/unpushed-local-only.sh" UNPUSHED_BUNDLE="$W/t/$BUN" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-bundle.sh" >"$W/o2" 2>&1; b=$?
  if [ "$a" != 0 ] || [ "$b" != 0 ]; then echo "red          $n $label  ($(grep -h FAIL "$W/o1" "$W/o2" | head -n 1 | cut -c1-90))"; red=$((red+1))
  else echo "NOT RED      $n $label"; notred=$((notred+1)); fi
}
mut "no reason accepted"            $LIB 'if len(fields) < 2 or not fields[1].strip():' 'if len(fields) < 2:'
mut "bad date accepted"             $LIB 'datetime.date.fromisoformat(fields[2])' 'pass'
mut "path outside the roots accepted" $LIB 'if not any(real.startswith(' 'if False and not any(real.startswith('
mut "duplicate path accepted"       $LIB '    if real in seen:' '    if False:'
mut "bad kind accepted"             $LIB 'if len(fields) > 4 and fields[4] and fields[4] not in KINDS:' 'if False:'
mut "helper lists a path twice"     $LIB 'if real in listed_reals(old):' 'if False:'
mut "helper takes no lock"          $LIB 'fcntl.flock(lockfd, fcntl.LOCK_EX | fcntl.LOCK_NB)' 'pass'
mut "helper rewrites from nothing"  $LIB 'return old + line, 0' 'return line, 0'
mut "a kind excuses any finding"    $LIB 'by_real[r][0] == k' 'True'
mut "stale bundle not noticed"      $LIB 'if head is not None and (heads is None or head.strip() not in heads):' 'if False:'
mut "missing bundle not noticed"    $LIB 'print(f"WARN\tnot bundled: {name}")' 'pass'
mut "held repo not named"           $LIB 'if stem in held:' 'if False:'
mut "the check ignores the list"    $CHK '[ -e "$allow" ] || [ -L "$allow" ]' 'false'
mut "an allowlist warn leaves the status"  $CHK '[ -z "$warns" ] || { status=warn;' ': || { status=warn;'
mut "counts not reduced"            $CHK '[ "$a" = ahead ] && ahead=$((ahead-1)) || noremote=$((noremote-1))' ':'
mut "keeps three bundles"           $BUN '[ "$n" -gt 2 ]' '[ "$n" -gt 3 ]'
mut "prune takes foreign files"     $BUN '-[0-9]{8}\.bundle"' '-.*\.bundle"'
mut "no size cap"                   $BUN '-gt $(( MAXMB * 1048576 ))' '-gt $(( MAXMB * 1048576 * 100000 ))'
mut "a failed verify leaks its temp file" $BUN 'rm -f -- "$tmp"; tmp=""; logline "$name" "failed verify' 'tmp=""; logline "$name" "failed verify'
mut "failure exits 0"               $BUN '[ "$fails" = 0 ]' 'true'
mut "no lock"                       $BUN 'flock -n 9 || {' 'true || {'
mut "held list never rewritten"     $BUN 'mv -T -f -- "$held" "$STATE/unpushed-bundle.held"' 'true'
mut "log opened by plain append"    $BUN 'open_plain 8 "$LOG" || {' 'exec 8>>"$LOG" || {'
mut "lock opened by plain append"   $BUN 'open_plain 9 "$STATE/unpushed-bundle.lock" || {' 'exec 9>>"$STATE/unpushed-bundle.lock" || {'
mut "control chars in a resolved path accepted" $LIB 'if any(ord(c) < 32 or ord(c) == 127 for c in real):' 'if False:'
mut "dash-leading name accepted"    $LIB 'if os.path.basename(real).startswith("-"):' 'if False:'
mut "stem is the basename only"     $LIB 'hexdigest()[:8]' 'hexdigest()[:0]'
mut "rename status ignored"         $BUN 'if ! mv -T -f -- "$tmp" "$final" 2>/dev/null; then' 'mv -T -f -- "$tmp" "$final" 2>/dev/null; if false; then'
mut "verify result ignored"         $BUN '  if ! "${pre[@]}" git -C "$repo" bundle verify "$tmp"' '  if false && "${pre[@]}" git -C "$repo" bundle verify "$tmp"'
mut "bundle written under its final name" $BUN 'tmp=$(mktemp "$DEST/.$stem-$stamp.tmp.XXXXXX") ||' 'tmp="$DEST/$stem-$stamp.bundle"; : > "$tmp" ||'
mut "trap forgets the temp bundle"  $BUN 'rm -f -- "$held" "$tmp" "$ents" "$refusals"' 'rm -f -- "$held" "$ents" "$refusals"'
mut "stale temp sweep takes every hidden file" $BUN '"$DEST"/.*.tmp.??????' '"$DEST"/.*'
echo "mutants: $n · red $red · not red $notred · not applied $notapplied"
[ "$notred" = 0 ] && [ "$notapplied" = 0 ]
