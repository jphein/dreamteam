#!/usr/bin/env bash
# One mutation per rule of the local-only allowlist and the bundle run (issue 372), by hand, not under run.sh.
# Each mutant is applied to a COPY of the scripts, checked to differ and to still parse, and run against the suites
# through their seams; a mutant is "red" only when a suite exits non-zero. A mutant not applied or not parsing tests
# nothing and is reported as such. PERTURB_ONLY="9 14" runs those numbers only. Run with TMPDIR set to a directory that is not /tmp.
set -uo pipefail
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/perturb-unpushed.XXXXXX") || exit 1
trap 'rm -rf -- "${W:?}"' EXIT
LIB=scripts/lib/unpushed_allowlist.py; CHK=scripts/unpushed-commits-check.sh; BUN=scripts/unpushed-bundle.sh
red=0; notred=0; notapplied=0; n=0; selected=0
# the three suites, run once through the same seams as a mutant run
suites() {  # suites <script-root> <outprefix>  -> sets sa sb sc
  UNPUSHED_SCRIPT="$1/$CHK" CLAUDE_PLUGIN_ROOT="$1" bash "$ROOT/tests/test-unpushed-commits.sh" >"$2.1" 2>&1; sa=$?
  UNPUSHED_LIB="$1/$LIB" UNPUSHED_HELPER="$1/scripts/unpushed-local-only.sh" UNPUSHED_BUNDLE="$1/$BUN" CLAUDE_PLUGIN_ROOT="$1" bash "$ROOT/tests/test-unpushed-bundle.sh" >"$2.2" 2>&1; sb=$?
  UNPUSHED_LIB="$1/$LIB" UNPUSHED_HELPER="$1/scripts/unpushed-local-only.sh" CLAUDE_PLUGIN_ROOT="$1" bash "$ROOT/tests/test-unpushed-allowlist.sh" >"$2.3" 2>&1; sc=$?
}
# PERTURB_ONLY: every token a canonical positive integer (no sign, no leading zero, no suffix) naming a mutant this file declares,
# checked BEFORE any suite runs; then the ids are de-duplicated exactly. "76junk", "0", "077" or an id past the last mutant is refused.
if [ -n "${PERTURB_ONLY:-}" ]; then
  total=$(grep -c '^mut ' "${BASH_SOURCE[0]}")
  set -f   # no globbing: a token like '*' is judged as the text it is, never expanded to file names in the cwd
  _ifs=$IFS; IFS=$' \t\n'; _ids=( $PERTURB_ONLY ); IFS=$_ifs   # the WHOLE value, every line (read -ra reads only the first); set -f keeps it from globbing
  for tok in "${_ids[@]}"; do
    case "$tok" in ''|*[!0-9]*|0*) echo "PERTURB_ONLY: '$tok' is not a canonical positive mutant number: refused, nothing was run"; exit 2 ;; esac
    [ "$tok" -le "$total" ] || { echo "PERTURB_ONLY: $tok is past the last mutant ($total): refused, nothing was run"; exit 2; }
  done
  [ "${#_ids[@]}" -gt 0 ] || { echo "PERTURB_ONLY holds no mutant number: refused, nothing was run"; exit 2; }
  PERTURB_ONLY=$(printf '%s\n' "${_ids[@]}" | sort -un | tr '\n' ' '); PERTURB_ONLY=${PERTURB_ONLY% }
  set +f
fi
# A SELECTED run (PERTURB_ONLY set) is an acceptance check only if the unmutated suites are green first: mut() calls any
# non-zero suite a kill, so a red baseline would make every mutant look red. Whole-run mode keeps its old behaviour.
if [ -n "${PERTURB_ONLY:-}" ]; then
  suites "$ROOT" "$W/base"
  if [ "$sa" != 0 ] || [ "$sb" != 0 ] || [ "$sc" != 0 ]; then
    echo "BASELINE NOT GREEN: commits $sa, bundle $sb, allowlist $sc (unmutated); no mutant was run"; exit 1
  fi
  echo "baseline green: the three suites pass unmutated"
fi
mut() {  # mut <label> <file> <old> <new> [<old2> <new2>]   (literal text; the second pair for two guards that cover each other)
  local label=$1 f=$2 old=$3 new=$4 c
  n=$((n+1)); case " ${PERTURB_ONLY:-$n} " in *" $n "*) ;; *) return ;; esac; selected=$((selected+1)); rm -rf "${W:?}/t"; mkdir -p "$W/t"; cp -r "$ROOT/scripts" "$ROOT/tests" "$ROOT/systemd" "$W/t/" 2>/dev/null
  c=$(cat "$W/t/$f"; echo x); c=${c%x}
  case "$c" in *"$old"*) ;; *) echo "NOT APPLIED  $n $label (pattern absent)"; notapplied=$((notapplied+1)); return ;; esac
  c=${c/"$old"/"$new"}
  if [ -n "${5:-}" ]; then case "$c" in *"$5"*) c=${c/"$5"/"$6"} ;; *) echo "NOT APPLIED  $n $label (second pattern absent)"; notapplied=$((notapplied+1)); return ;; esac; fi
  if [ -n "${7:-}" ]; then case "$c" in *"$7"*) c=${c/"$7"/"$8"} ;; *) echo "NOT APPLIED  $n $label (third pattern absent)"; notapplied=$((notapplied+1)); return ;; esac; fi
  printf '%s' "$c" > "$W/t/$f"
  cmp -s "$W/t/$f" "$ROOT/$f" && { echo "NOT APPLIED  $n $label (no change)"; notapplied=$((notapplied+1)); return; }
  case "$f" in *.py) python3 -I -m py_compile "$W/t/$f" 2>/dev/null || { echo "NOT APPLIED  $n $label (build error)"; notapplied=$((notapplied+1)); return; } ;;
               *) bash -n "$W/t/$f" || { echo "NOT APPLIED  $n $label (build error)"; notapplied=$((notapplied+1)); return; } ;; esac
  local a b c
  UNPUSHED_SCRIPT="$W/t/$CHK" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-commits.sh" >"$W/o1" 2>&1; a=$?
  UNPUSHED_LIB="$W/t/$LIB" UNPUSHED_HELPER="$W/t/scripts/unpushed-local-only.sh" UNPUSHED_BUNDLE="$W/t/$BUN" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-bundle.sh" >"$W/o2" 2>&1; b=$?
  UNPUSHED_LIB="$W/t/$LIB" UNPUSHED_HELPER="$W/t/scripts/unpushed-local-only.sh" CLAUDE_PLUGIN_ROOT="$W/t" bash "$ROOT/tests/test-unpushed-allowlist.sh" >"$W/o3" 2>&1; c=$?
  if [ "$a" != 0 ] || [ "$b" != 0 ] || [ "$c" != 0 ]; then echo "red          $n $label  ($(grep -h -m1 FAIL "$W/o1" "$W/o2" "$W/o3" | sed -n 1p | cut -c1-90))"; red=$((red+1))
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
mut "a kind excuses any finding"    $LIB 'by_real[r][0] == EXCUSES[k]' 'True'
mut "stale bundle not noticed"      $LIB 'stale = head is not None and (heads is None or head.strip() not in adv.values())' 'stale = False'
mut "missing bundle not noticed"    $LIB 'print(f"WARN\tnot bundled: {name}")' 'pass'
mut "held repo not named"           $LIB 'if stem in held:' 'if False:'
mut "keeps three bundles"           $BUN '[ "$kept" -lt 2 ]' '[ "$kept" -lt 3 ]'
mut "prune takes foreign files"     $BUN '-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].bundle; do BLIST' '-*.bundle; do BLIST'
mut "no size cap"                   $BUN '-gt $(( MAXMB * 1048576 ))' '-gt $(( MAXMB * 1048576 * 100000 ))'
mut "a failed verify leaks its temp file" $BUN 'rm -f -- "${tmp:?}"; tmp=""; logline "$name" "failed verify' 'tmp=""; logline "$name" "failed verify'
mut "failure exits 0"               $BUN '[ "$fails" = 0 ]' 'true'
mut "no lock"                       $BUN 'flock -n 9 || {' 'true || {'
mut "held list never rewritten"     $BUN 'mv -T -f -- "${held:?}" "${STATE:?}/unpushed-bundle.held"' 'true'
mut "log opened by plain append"    $BUN 'open_plain 8 "$LOG" || {' 'exec 8>>"$LOG" || {'
mut "lock opened by plain append"   $BUN 'open_plain 9 "$STATE/unpushed-bundle.lock" || {' 'exec 9>>"$STATE/unpushed-bundle.lock" || {'
mut "control chars in a resolved path accepted" $LIB 'if any(ord(c) < 32 or ord(c) == 127 for c in real):' 'if False:'
mut "bad directory name accepted"   $LIB 'if not NAME_RE.match(os.path.basename(real)):' 'if False:'
mut "stem is the basename only"     $LIB 'STEM_DIGITS = 32' 'STEM_DIGITS = 0'
mut "rename status ignored"         $BUN 'if ! mv -T -f -- "${tmp:?}" "${final:?}" 2>/dev/null; then' 'mv -T -f -- "${tmp:?}" "${final:?}" 2>/dev/null; if false; then'
mut "verify result ignored"         $BUN '  if ! "${pre[@]}" git -C "$repo" bundle verify "$tmp"' '  if false && "${pre[@]}" git -C "$repo" bundle verify "$tmp"'
mut "bundle written under its final name" $BUN 'tmp=$(mktemp "$TMPD/$stem.XXXXXX") ||' 'tmp="$DEST/$stem-$stamp.bundle"; : > "$tmp" ||'
mut "trap forgets the temp bundle"  $BUN 'for f in "$held" "$tmp" "$ents" "$refusals"; do' 'for f in "$held" "$ents" "$refusals"; do'
mut "stale temp sweep reaches into the bundle dir" $BUN 'find "${TMPD:?}" -mindepth 1 -maxdepth 1 -type f -delete' 'find "$DEST" -mindepth 1 -maxdepth 1 -type f -name "*.tmp.*" -delete'
mut "a control character in ANY field accepted" $LIB 'if any(ord(c) < 32 or ord(c) == 127 for f in fields for c in f):' 'if False:'
mut "helper takes a control character" $LIB 'return not any(ord(c) < 32 or ord(c) == 127 for c in s)' 'return True'
mut "stem truncated to 8 digits"    $LIB 'STEM_DIGITS = 32' 'STEM_DIGITS = 8'
mut "records not re-validated"      $BUN 'if ! check_record "$repo" "$reason" "$kind" "$stem"; then' 'if false; then'
mut "stem not recomputed"           $BUN '[ "$stem" = "$base-$h" ] ||' 'true ||'
mut "roots not checked in bash"     $BUN '[ "$under" = 1 ] ||' 'true ||'
mut "canonical form not checked"    $BUN '[ "$rp" = "$p" ] ||' 'true ||'
mut "control characters in a record not checked" $BUN '[[ "$p$reason$kind$stem" != *[[:cntrl:]]* ]] ||' 'true ||'
mut "kind not checked in bash"      $BUN '*) rwhy="kind"; return 1 ;; esac' '*) ;; esac'
mut "truncated stream accepted"     $BUN 'if ! { IFS= read -r -d '"''"' reason && IFS= read -r -d '"''"' kind && IFS= read -r -d '"''"' stem; }; then' 'if false; then'
mut "unterminated last field accepted" $BUN '[ -z "$repo" ] || { logline allowlist "failed malformed record stream (unterminated field)"; fails=$((fails+1)); }' ':'
mut "caller git environment kept"   $BUN 'unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE' ':'
mut "size cap read as octal"        $BUN 'MAXMB=$((10#$MAXMB))' ':'
mut "CHECK counts a bundle with no owner record" $LIB 'if owner is None:                             # no readable' 'if False:                                     # no readable'
mut "CHECK counts a mismatched owner's bundle" $LIB $'            continue\n        if owner is None:' $'            pass\n        if owner is None:'
mut "temp dir symlink followed"     $BUN 'if [ -L "$TMPD" ] || { [ -e "$TMPD" ] && { [ ! -d "$TMPD" ] || [ ! -O "$TMPD" ]; }; }; then' 'if false; then' '{ [ -d "$TMPD" ] && [ ! -L "$TMPD" ] && [ -O "$TMPD" ] && chmod 700 -- "$TMPD"; }' '{ [ -d "$TMPD" ] && chmod 700 -- "$TMPD"; }'
mut "owner record not compared"     $BUN '[ -f "$own" ] && [ ! -L "$own" ] && [ "$(cat -- "$own" 2>/dev/null)" = "$repo" ]' 'true'
mut "bundles with no owner record adopted" $BUN 'bundles_of "$stem"; [ "${#BLIST[@]}" = 0 ] || return 1' ':'
mut "CHECK ignores a foreign owner" $LIB 'if owner is not None and owner != real:' 'if False:'
mut "held publish not counted"      $BUN '(could not publish $STATE/unpushed-bundle.held)"; fails=$((fails+1)); fi' '(could not publish $STATE/unpushed-bundle.held)"; fi'
mut "ownership by ls | grep -q (SIGPIPE adopts)" $BUN 'bundles_of "$stem"; [ "${#BLIST[@]}" = 0 ] || return 1' 'ls -1 -- "$DEST" | grep -qx -E "$stem-[0-9]{8}\.bundle" && return 1'
mut "the bundle made in this run may be pruned" $BUN '[ "$f" = "$cur" ] && continue' 'false && continue'
mut "owner link without ln -T"      $BUN 'ln -T -- "$t" "$own"' 'ln -- "$t" "$own"'
mut "bundle listing read from ls lines" $BUN 'for f in "$DEST/$1"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].bundle; do BLIST+=("$f"); done' 'while IFS= read -r f; do BLIST+=("$DEST/$f"); done < <(ls -1 -- "$DEST" | grep -x -E "$1-[0-9]{8}\.bundle" | sort)'
mut "editor temp name predictable"  $LIB 'fd, tmp = tempfile.mkstemp(prefix=".unpushed-local-only.", suffix=".tmp", dir=d)' 'tmp = os.path.join(d, f".unpushed-local-only.{os.getpid()}.tmp"); fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)'
mut "editor temp kept on failure"   $LIB '                os.unlink(tmp)' '                pass'
mut "reader crashes on a tab in a parent directory" $LIB 'return None, None, "resolved path holds a control character (tab, newline, CR ...)"' 'raise ValueError("crash")'
mut "prune delete unguarded"          $BUN 'rm -f -- "${DEST:?}/${f:?}"' 'rm -f -- "$DEST/$f"'
mut "record input not opened explicitly" $BUN 'if ! { exec 7< "$recs"; } 2>/dev/null || [ -d "$recs" ]; then' 'if false; then'
mut "any git failure is no commits" $BUN '*) logline "$name" "failed repository unreadable ($rstate)"; fails=$((fails+1)); continue ;;' '*) logline "$name" "skipped no commits"; continue ;;'
mut "refs beside an unresolved HEAD tolerated" $BUN '[ -z "$refs" ] || { rstate="HEAD does not resolve but the repository has refs"; return 0; }' ':' 'refs=$(git -C "$r" for-each-ref --count=1 --format=x 2>/dev/null </dev/null) || { rstate="for-each-ref failed"; return 0; }' 'refs=""'
mut ".git identity not compared"    $BUN ' && [ "$(stat -c %d:%i -- "$repo/.git" 2>/dev/null)" = "$pin" ]' ''
mut "a symlinked repo path accepted at use" $BUN '[ ! -L "$repo" ] && [ -d "$repo" ] && [ "$(realpath -m -- "$repo" 2>/dev/null)" = "$repo" ] \' '[ -d "$repo" ] \'
mut "repo change before bundling ignored" $BUN 'logline "$name" "failed repository changed before bundling (path or .git identity)"; fails=$((fails+1)); continue' ':'
mut "repo change during bundling ignored" $BUN 'logline "$name" "failed repository changed during bundling (path or .git identity)"; fails=$((fails+1)); continue' ':'
mut "hard-linked log or lock accepted" $BUN '[ -f "$p" ] && [ -O "$p" ] && [ "$(stat -c %h -- "$p" 2>/dev/null)" = 1 ] || return 1' '[ -f "$p" ] && [ -O "$p" ] || return 1' '&& [ "$(stat -L -c %h "/proc/self/fd/$fd" 2>/dev/null)" = 1 ]' '&& true'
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
mut "remove touches refused records" $LIB 'hit = next((i for i, real in accepted_in(recs) if real == target), None)' 'hit = next((i for i, (_n, _raw, rec) in enumerate(recs) if rec is not None and os.path.realpath(rec[0][0]) == target), None)'
mut "remove rebuilds with newline joins" $LIB 'return b"".join(raw for i, (_n, raw, _rec) in enumerate(recs) if i != hit), 0' 'return b"\n".join(raw.rstrip(b"\n") for i, (_n, raw, _rec) in enumerate(recs) if i != hit), 0'
mut "line terminators dropped on split" $LIB 'lines = [p + b"\n" for p in parts[:-1]]' 'lines = [p for p in parts[:-1]]'
mut "duplicate rule not shared (seen never filled)" $LIB '        if not why:
            seen.add(real)' '        if False:
            seen.add(real)'
mut "refused records counted as listed" $LIB 'return {real for _i, real in accepted_records(old)}' 'return {os.path.realpath(l.split("\t")[0]) for l in old.decode("utf-8", "surrogateescape").split("\n") if l.strip() and not l.startswith("#")}'
mut "the check ignores the list"    $CHK '[ -e "$allow_real" ] || [ -L "$allow_real" ]' 'false'
mut "an allowlist warn leaves the status"  $CHK '[ -z "$warns" ] || { status=warn;' ': || { status=warn;'
mut "counts not reduced"            $CHK '[ "$a" = ahead ] && sa=$((sa+1)) || sn=$((sn+1))' ':'
mut "CHECK delete unguarded"          $CHK 'rm -f -- "${sup:?}"; check_line' 'rm -f -- "$sup"; check_line'
mut "CHECK move unguarded"          $CHK 'mv -T -f -- "${newtold:?}" "${told:?}"' 'mv -T -f -- "$newtold" "$told"'
mut "allowlist inside the checks dir accepted" $CHK '  case "$allow_real/" in "$al_checks/"*) return 0 ;; esac' '  case "$allow_real/" in "/nonexistent-never/"*) return 0 ;; esac'
mut "allowlist inside the state dir accepted" $CHK '  case "$allow_real/" in "$al_state/"*) return 0 ;; esac' '  case "$allow_real/" in "/nonexistent-never/"*) return 0 ;; esac'
mut "hard link to a state file not compared" $CHK '"$al_state/unpushed-commits.lock"; do
    [ ! -e "$f" ] || [ ! "$allow_real" -ef "$f" ] || return 0' '"$al_state/unpushed-commits.lock"; do
    [ ! -e "$f" ] || true || return 0'
mut "hard link to a checks file not compared" $CHK '    [ ! -e "$f" ] || [ ! "$allow_real" -ef "$f" ] || return 0' '    [ ! -e "$f" ] || true || return 0'
mut "allowlist path not resolved through symlinks" $CHK 'allow_real=$(realpath -m -- "$allow" 2>/dev/null)' 'allow_real=$(printf "%s" "$allow" 2>/dev/null)'
mut "collision guard first: disabled (the publication wrapper alone remains)" $CHK 'if allow_hits_checks; then
  echo "unpushed-commits-check: the allowlist path collides' 'if false; then
  echo "unpushed-commits-check: the allowlist path collides'
mut "guard and publication wrapper both absent (the pre-fix order)" $CHK 'if allow_hits_checks; then
  echo "unpushed-commits-check: the allowlist path collides' 'if false; then
  echo "unpushed-commits-check: the allowlist path collides' '  if allow_hits_checks; then echo "unpushed-commits-check: refusing to publish onto the allowlist; nothing written" >&2; return 1; fi' '  :'
mut "a publication placed before the allowlist guard" $CHK '# ---- ALLOWLIST GUARD BEGIN ----' 'check_line "$NAME" fail "an early failure" "$OWNER"; exit 1
# ---- ALLOWLIST GUARD BEGIN ----'
mut "allowlist state-file test dropped" $CHK 'if allow_hits_state; then' 'if false; then'
mut "allowlist guard end marker moved before the guard" $CHK '# ---- ALLOWLIST GUARD BEGIN ----' '# ---- ALLOWLIST GUARD END ----
# ---- ALLOWLIST GUARD BEGIN ----'
mut "allowlist read through the given spelling" $CHK 'DREAMTEAM_UNPUSHED_LOCAL_ONLY="$allow_real" "${pre[@]}"' 'DREAMTEAM_UNPUSHED_LOCAL_ONLY="$allow" "${pre[@]}"'
mut "unresolvable allowlist path ignored" $CHK '  || { echo "unpushed-commits-check: cannot resolve the allowlist path; nothing written" >&2; exit 1; }' '  || true'
mut "CHECK believes a bundle on git bundle verify alone (the pack payload unchecked)" $LIB 'return bundle_pack_ok(path) and git(repo, "bundle", "verify", path) is not None' 'return git(repo, "bundle", "verify", path) is not None'
mut "the pack trailing checksum is not compared" $LIB 'return f.read(dlen) == h.digest() and f.read(1) == b""' 'return True'
mut "a missing allowlisted repository is skipped silently" $LIB '            print(f"WARN\tallowlisted repository missing (moved or deleted): {real}")' '            pass'
mut "staleness compares HEAD only" $LIB '            if not stale and heads is not None:' '            if False:'
mut "a moved branch tip is not seen (name only)" $LIB '                        if adv.get(ref) != sha:' '                        if ref not in adv:'
mut "the newest bundle file counts even when it is invalid" $LIB '            if bundle_ok(real, os.path.join(bdir, f"{stem}-{d}.bundle")):' '            if True:'
mut "invalid files take retention slots" $BUN '    if ! python3 -I "$ROOT/scripts/lib/unpushed_allowlist.py" bundle-ok "$repo" "$DEST/$f" >/dev/null 2>&1 9>&- </dev/null; then' '    if false; then'
mut "invalid files are deleted by retention" $BUN 'logline "$name" "invalid bundle left in place (not counted, not deleted) $f"; continue' 'rm -f -- "${DEST:?}/${f:?}"; continue'
mut "the pin is the .git child (bare repositories rejected)" $BUN 'gitdir=$(git -C "$repo" rev-parse --absolute-git-dir 2>/dev/null </dev/null) && [ -d "$gitdir" ] \' 'gitdir="$repo/.git"; [ -d "$gitdir" ] \'
mut "pack validation open can block on a FIFO" $LIB 'fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            if not stat.S_ISREG(' 'fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            if not stat.S_ISREG('
mut "pack validation follows a symlink" $LIB 'fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            if not stat.S_ISREG(' 'fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        try:
            if not stat.S_ISREG('
mut "a failed branch listing is read as zero branches" $LIB 'tips = git(real, "for-each-ref", "--format=%(objectname) %(refname)", "refs/heads")' 'tips = git(real, "for-each-ref", "--format=%(objectname) %(refname)", "refs/heads") or ""'
mut "git calls have a fixed timeout (no seam)" $LIB 'timeout=GIT_TIMEOUT)' 'timeout=120)'
mut "invalid files are unbounded (never moved)" $BUN 'for ((i = INVALID_KEEP; i < ${#INV[@]}; i++)); do' 'for ((i = 1000; i < ${#INV[@]}; i++)); do'
mut "the NEWEST invalid files move instead of the oldest" $BUN 'for ((i = INVALID_KEEP; i < ${#INV[@]}; i++)); do' 'for ((i = 0; i < ${#INV[@]} - INVALID_KEEP; i++)); do'
mut "invalid files are removed instead of moved" $BUN '  mv -T -n -- "${DEST:?}/${f:?}" "${t:?}" 2>/dev/null' '  rm -f -- "${DEST:?}/${f:?}"'
mut "invalid/ collisions are not renamed" $BUN '  while [ -e "$t" ] || [ -L "$t" ]; do' '  while false; do'
mut "invalid/ as a symlink is followed" $BUN '  if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then return 1; fi' '  :' '  [ -d "$d" ] && [ ! -L "$d" ] && [ -O "$d" ] || return 1' '  :'
mut "a verifier that times out is read as corruption" $LIB '        return BUNDLE_UNMEASURED
    return BUNDLE_OK if p.returncode == 0 else BUNDLE_INVALID' '        return BUNDLE_INVALID
    return BUNDLE_OK if p.returncode == 0 else BUNDLE_INVALID'
mut "the weekly run reads exit 2 as invalid" $BUN '      1) INV+=("$f"); logline' '      1|2) INV+=("$f"); logline'
mut "an unmeasured bundle does not fail the run" $BUN '(no verdict; left in place, not moved, not counted) $f"; fails=$((fails+1)); continue ;;' '(no verdict; left in place, not moved, not counted) $f"; continue ;;'
mut "the CHECK reports an unmeasured bundle as invalid" $LIB '            (unmeasured if st_ == BUNDLE_UNMEASURED else bad).append(d)' '            bad.append(d)'
mut "an existing invalid/ is not made private first" $BUN '  chmod 0700 -- "$d" 2>/dev/null' '  :'
mut "the mode of an existing invalid/ is neither set nor read back" $BUN '  chmod 0700 -- "$d" 2>/dev/null' '  :' '  [ "$(stat -c %a -- "$d" 2>/dev/null)" = 700 ] && [ -O "$d" ] || return 1' '  :'
mut "a read error on a valid bundle is read as invalid" $LIB '        return BUNDLE_UNMEASURED                       # the read itself failed: no verdict about the payload' '        return BUNDLE_INVALID                          # the read itself failed: no verdict about the payload'
mut "an unreadable (EACCES) regular bundle is read as invalid" $LIB '        except OSError:
            pass
        return BUNDLE_UNMEASURED' '        except OSError:
            pass
        return BUNDLE_INVALID'
mut "a crash inside bundle-ok is exit 1" $LIB '        except Exception:                                                                 # a crash is no verdict about the bundle either
            return 2' '        except Exception:                                                                 # a crash is no verdict about the bundle either
            return 1'
mut "the measurement failure is hidden behind held (size)" $LIB '        if unmeasured:
            print(f"WARN\tmeasurement failed (a bundle could not be verified, so it is neither usable nor proven bad)' '        if unmeasured and stem not in held:
            print(f"WARN\tmeasurement failed (a bundle could not be verified, so it is neither usable nor proven bad)'
# PR 494 review round 1: remove's one reading, raw bytes, exit codes, failed writes, durability and the replacement's mode
mut "remove reads the list twice (judge and delete from two parses)" $LIB 'hit = next((i for i, real in accepted_in(recs) if real == target), None)' 'hit = next((i for i, real in accepted_records(old) if real == target), None)'
mut "remove re-encodes the kept lines (non-UTF-8 bytes changed)" $LIB 'return b"".join(raw for i, (_n, raw, _rec) in enumerate(recs) if i != hit), 0' 'return b"".join(raw.decode("utf-8", "replace").encode("utf-8") for i, (_n, raw, _rec) in enumerate(recs) if i != hit), 0'
mut "duplicates judged by spelling, not resolved path" $LIB '            seen.add(real)' '            seen.add(fields[0])'
mut "remove's refusals are exit 1 (same as not listed)" $LIB 'return locked_edit(mutate, fail_rc=22)' 'return locked_edit(mutate)'
mut "a failed write escapes as a crash" $LIB '        except OSError as e:
            # a failed write' '        except ZeroDivisionError as e:
            # a failed write'
mut "a failed write leaves its temp file" $LIB '            _unlink_quiet(tmp)
            print(f"unpushed-local-only: the list could not be written' '            pass
            print(f"unpushed-local-only: the list could not be written'
mut "replacement mode left to the umask" $LIB 'os.fchmod(f.fileno(), 0o600)   # the policy' 'pass   # the policy'
mut "directory not synced after the rename" $LIB 'os.fsync(dfd)' 'pass'
mut "a failed directory sync reported as success" $LIB '"the change is not confirmed on disk", file=sys.stderr)
            return fail_rc' '"the change is not confirmed on disk", file=sys.stderr)
            return rc'
# issue 377 (follow-ups of the PR 375 review)
mut "F8: a non-canonical listed path is accepted" $LIB 'if canonical and real != path:' 'if False:'
mut "F8: add requires the canonical spelling too" $LIB 'set(), canonical=False)' 'set())'
mut "(a): bundles_of anchored with \$" $LIB '-(\d{8})\.bundle\Z")' '-(\d{8})\.bundle$")'
mut "F10: a failed filter is not a fail line" $CHK 'check_line "$NAME" fail "the allowlist could not be applied' 'true "the allowlist could not be applied'
mut "F10: the list not checked against its counts" $CHK 'if [ "$(wc -l < "$newlist")" != $(( ahead + noremote + errors )) ]; then' 'if false; then'
mut "F11: a bundle dir inside a root is accepted" $BUN 'if [ "$rr" = / ] || [ "$cdest" = "$rr" ] || [[ "$cdest" == "${rr%/}"/* ]]; then' 'if false; then'
mut "F11: the bundle dir judged as spelled" $BUN 'cdest=$(canon_p "$DEST")' 'cdest=$DEST'
mut "no-bundle: bundled anyway" $BUN 'if [ "$kind" = no-bundle ]; then logline' 'if false; then logline'
mut "no-bundle: excuses the no-remote finding" $LIB '"no-bundle": "ahead"}' '"no-bundle": "no-remote"}'
mut "no-bundle: judged as a bundled repo" $LIB 'if kind == "no-bundle":                 # never bundled' 'if False:                 # never bundled'
mut "invalid/ refused: the run does not fail" $BUN 'is not kept) ${INV[$i]}"; fails=$((fails+1)); fi' 'is not kept) ${INV[$i]}"; fi'
echo "mutants: $n · red $red · not red $notred · not applied $notapplied"
if [ -n "${PERTURB_ONLY:-}" ]; then
  want=$(printf '%s\n' $PERTURB_ONLY | wc -l)
  [ "$selected" = "$want" ] && [ "$((red+notred+notapplied))" = "$want" ] || { echo "SELECTION NOT RUN IN FULL: asked for $want ids, $selected selected, $((red+notred+notapplied)) reported (an id past the last mutant, or a repeat, runs nothing)"; exit 1; }
fi
[ "$notred" = 0 ] && [ "$notapplied" = 0 ]
