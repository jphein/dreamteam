#!/usr/bin/env bash
# dreamteam tests — scripts/lanehost-uv-reclaim.sh (Flow 4c2320a3): an uv archive entry is removed only when it is a
# real directory, no symlink points into it, no file inside has a second link (an environment uses it), and nothing
# inside is newer than the age limit; all of it decided and done under uv's cache lock held exclusively. Dry run
# unless --commit. Real hard links, real symlinks and a real flock here: only `uv` is a stub (it logs its argv).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/scripts/lanehost-uv-reclaim.sh"
TMP="$(mktemp -d)"; HOLD=""
trap '[ -n "$HOLD" ] && kill "$HOLD" 2>/dev/null; chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
HOME0=$HOME UV0=$(command -v uv)   # the real uv, for 8.14 and 8.15 only
export HOME="$TMP/home"
mkdir -p "$TMP/bin" "$HOME"
cat > "$TMP/bin/uv" <<EOF
#!/usr/bin/env bash
echo "uv \$* cache=\${UV_CACHE_DIR-}" >> "$TMP/calls"
[ ! -e "$TMP/fail-uv" ]
EOF
chmod +x "$TMP/bin/uv"
export PATH="$TMP/bin:$PATH"

C="$TMP/cache" A="$TMP/cache/archive-v0" V="$TMP/venvs"
old() { find "$1" -exec touch -h -d '30 days ago' {} + ; }
entry() { mkdir -p "$A/$1/pkg"; printf '%s\n' "$1" > "$A/$1/pkg/mod.py"; printf 'x\n' > "$A/$1/pkg/__init__.py"; old "$A/$1"; }
fresh() {   # a cache with: orphan (eligible), linked (a venv hard-links a file), recent, symlinked, a plain file
  rm -rf "$C" "$V" "$TMP/calls"; mkdir -p "$A" "$V/v1/lib" "$V/v2/lib"; : > "$C/.lock"
  entry orphan; entry orphan2; entry linked; entry recent; entry symlinked
  ln "$A/linked/pkg/mod.py" "$V/v1/lib/mod.py"
  touch "$A/recent/pkg/mod.py"
  ln -s "$A/symlinked/pkg/mod.py" "$V/v2/lib/mod.py"
  echo note > "$A/README"
  export UVR_CACHE="$C" UVR_SCAN_DIRS="$V" UVR_DAYS=14
}
run() { out=$(bash "$S" "$@" 2>"$TMP/err"); rc=$?; }
has() { case "$out" in *"$1"*) return 0 ;; esac; return 1; }

# 1. dry run: decides, removes nothing, calls no uv
fresh; run
{ [ $rc = 0 ] && has "dry run, 2 of 6 entries eligible" && has "symlinked 1" && has "linked 1" && has "recent 1" && has "not dirs 1" \
  && [ -d "$A/orphan" ] && [ -d "$A/orphan2" ] && [ ! -e "$TMP/calls" ]; } && ok "1.1 dry run counts 2 eligible, removes nothing, calls no uv" || bad "1.1 dry run ($rc: $out)"

# 2. commit: only the orphans go; the linked, recent and symlinked entries and the plain file stay; then uv cache prune
fresh; run --commit
{ [ $rc = 0 ] && [ ! -e "$A/orphan" ] && [ ! -e "$A/orphan2" ] && has "2 of 6 entries removed"; } && ok "2.1 the orphaned entries are removed" || bad "2.1 ($rc: $out)"
[ -d "$A/linked" ] && ok "2.2 an entry a venv hard-links is kept" || bad "2.2 linked entry removed"
[ -d "$A/recent" ] && ok "2.3 an entry with a file newer than the age limit is kept" || bad "2.3 recent entry removed"
[ -d "$A/symlinked" ] && ok "2.4 an entry a symlink points into is kept" || bad "2.4 symlinked entry removed"
[ -f "$A/README" ] && ok "2.5 a plain file in archive-v0 is never touched" || bad "2.5 plain file removed"
grep -qx "uv cache prune cache=$C" "$TMP/calls" 2>/dev/null && ok "2.6 uv cache prune runs on that cache after the removal" || bad "2.6 calls: $(cat "$TMP/calls" 2>/dev/null)"
[ "$(cat "$V/v1/lib/mod.py")" = linked ] && ok "2.7 the venv's linked file still reads" || bad "2.7 venv file broken"

# 3. the lock: a uv holding it (shared) means nothing is removed; the decision runs under it
fresh; ( flock -s 9; sleep 30 ) 9< "$C/.lock" & HOLD=$!; sleep 0.3
run --commit
{ [ $rc = 0 ] && has "uv is running" && [ -d "$A/orphan" ] && [ ! -e "$TMP/calls" ]; } && ok "3.1 a held cache lock: nothing removed, rc 0, said so" || bad "3.1 ($rc: $out)"
kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; HOLD=""
fresh; rm -f "$C/.lock"; run --commit
{ [ $rc = 1 ] && has "no $C/.lock" && [ -d "$A/orphan" ]; } && ok "3.2 no .lock: refused, nothing removed" || bad "3.2 ($rc: $out)"
fresh; run --commit
( exec 9<> "$C/.lock"; flock -n -x 9 && echo free || echo held ) > "$TMP/peek-after"
[ "$(cat "$TMP/peek-after")" = free ] && ok "3.3 the lock is free again after a run" || bad "3.3 lock left held"

# 4. fail closed
fresh; mkdir -p "$V/locked/inner"; chmod 000 "$V/locked"; run --commit; chmod 700 "$V/locked"
{ [ $rc = 1 ] && has "symlink scan failed" && [ -d "$A/orphan" ]; } && ok "4.1 a symlink scan that cannot read a dir: nothing removed, rc 1" || bad "4.1 ($rc: $out)"
fresh; mv "$C" "$TMP/real-cache"; ln -s "$TMP/real-cache" "$C"; run --commit
{ [ $rc = 1 ] && has "not a real directory" && [ -d "$TMP/real-cache/archive-v0/orphan" ]; } && ok "4.2 a cache dir that is a symlink is refused" || bad "4.2 ($rc: $out)"
rm -f "$C"; rm -rf "$TMP/real-cache"
fresh; mv "$A" "$TMP/real-archive"; ln -s "$TMP/real-archive" "$A"; run --commit
{ [ $rc = 1 ] && [ -d "$TMP/real-archive/orphan" ]; } && ok "4.3 an archive-v0 that is a symlink is refused" || bad "4.3 ($rc: $out)"
rm -f "$A"; rm -rf "$TMP/real-archive"
fresh; UVR_DAYS=0 run --commit
{ [ $rc = 1 ] && [ -d "$A/orphan" ]; } && ok "4.4 an age of 0 days is refused, nothing removed" || bad "4.4 ($rc: $out)"
fresh; UVR_DAYS=abc run --commit
{ [ $rc = 1 ] && [ -d "$A/orphan" ]; } && ok "4.5 an age that is not a number is refused" || bad "4.5 ($rc: $out)"
fresh; run --bogus
[ $rc = 22 ] && ok "4.6 an unknown argument is rc 22" || bad "4.6 ($rc)"

# 5. the checks look inside: a deep second link or a deep recent file keeps the entry
fresh; mkdir -p "$A/orphan/pkg/sub"; printf 'y\n' > "$A/orphan/pkg/sub/deep.py"; old "$A/orphan"; ln "$A/orphan/pkg/sub/deep.py" "$V/v1/lib/deep.py"
run --commit
[ -d "$A/orphan" ] && ok "5.1 a second link on a file deep inside keeps the entry" || bad "5.1 removed"
fresh; mkdir -p "$A/orphan/pkg/sub"; old "$A/orphan"; printf 'y\n' > "$A/orphan/pkg/sub/new.py"
run --commit
[ -d "$A/orphan" ] && ok "5.2 a recent file deep inside keeps the entry" || bad "5.2 removed"
fresh; ln -s "../../cache/archive-v0/orphan2" "$V/v2/rel"; run --commit
[ -d "$A/orphan2" ] && ok "5.3 a relative symlink into an entry keeps it" || bad "5.3 removed"

fresh; mkdir -p "$C/wheels-v8/pypi/six" "$C/sdists-v11/x"; ln -s "$A/orphan" "$C/wheels-v8/pypi/six/six-1.16.0"; ln -s "$A/orphan2" "$C/sdists-v11/x/y"
export UVR_SCAN_DIRS="$V:$TMP"; run --commit
{ [ ! -e "$A/orphan" ] && [ ! -e "$A/orphan2" ] && [ -d "$A/symlinked" ]; } && ok "5.4 uv's own index symlinks inside the cache do not keep an entry; a venv's still does" || bad "5.4 ($rc: $out)"
ln -s "$C/wheels-v8/pypi/six/six-1.16.0" "$V/v2/via-index" 2>/dev/null; mkdir -p "$A/orphan"; old "$A/orphan"; run --commit
[ -d "$A/orphan" ] && ok "5.5 a venv symlink that reaches an entry through the index still keeps it" || bad "5.5 removed"

# 6. no cache, no archive: nothing to do, rc 0
fresh; rm -rf "$C"; run --commit
{ [ $rc = 0 ] && has "no uv cache"; } && ok "6.1 no uv cache: rc 0, nothing to reclaim" || bad "6.1 ($rc: $out)"
fresh; rm -rf "$A"; run --commit
{ [ $rc = 0 ] && has "no archive-v0"; } && ok "6.2 no archive-v0: rc 0" || bad "6.2 ($rc: $out)"

# 7. a failing uv cache prune is rc 1 after the removal is done
fresh; touch "$TMP/fail-uv"; run --commit; rm -f "$TMP/fail-uv"
{ [ $rc = 1 ] && has "uv cache prune failed" && [ ! -e "$A/orphan" ]; } && ok "7.1 a failing uv cache prune is rc 1 and named" || bad "7.1 ($rc: $out)"

# 8. a run stopped in the middle of a removal (Flow f05bfb5f): uv's index still names the entry, so half of one under its own
#    name would be installed as it is. The entry leaves its name in one rename first. `rm` here deletes one file, then kills the run.
T="$A/.reclaim-trash"   # inside archive-v0, so always on the entries' own mount (Flow 28f696f6); it is never counted as an entry
mkdir -p "$TMP/cut"
cat > "$TMP/cut/rm" <<'EOF'
#!/usr/bin/env bash
for last; do :; done
/usr/bin/find "$last" -name mod.py -delete
kill -KILL "$PPID"
EOF
chmod +x "$TMP/cut/rm"
whole() { [ -f "$A/$1/pkg/mod.py" ] && [ -f "$A/$1/pkg/__init__.py" ]; }
fresh; PATH="$TMP/cut:$PATH" run --commit
{ [ $rc = 137 ] && [ ! -e "$A/orphan" ] && whole orphan2; } && ok "8.1 stopped midway: the entry is gone from its name, the next one is whole" || bad "8.1 ($rc: $(ls "$A/orphan/pkg" 2>&1 | tr '\n' ' '))"
[ -e "$T/orphan/pkg/__init__.py" ] && ok "8.2 control: that run was stopped with files still to delete" || bad "8.2 no half entry in the trash"
run
{ [ $rc = 0 ] && has "1 of 5 entries eligible" && has "1 left by a stopped run" && [ -e "$T/orphan" ]; } && ok "8.3 a dry run names what was left and removes nothing" || bad "8.3 ($rc: $out)"
run --commit
{ [ $rc = 0 ] && [ ! -e "$T" ] && [ ! -e "$A/orphan2" ] && has "1 of 5 entries removed" && has "1 left by a stopped run cleared"; } && ok "8.4 the next run clears it and goes on" || bad "8.4 ($rc: $out)"
run --commit
{ [ $rc = 0 ] && [ ! -e "$T" ] && ! has "stopped run"; } && ok "8.5 with nothing left behind it says nothing about it" || bad "8.5 ($rc: $out)"
for form in link file; do
  fresh; mkdir -p "$TMP/mine/orphan"; echo keep > "$TMP/mine/orphan/keep"
  if [ "$form" = link ]; then ln -s "$TMP/mine" "$T"; else echo note > "$T"; fi
  run --commit
  { [ $rc = 1 ] && has "$T is not a real directory" && whole orphan && whole orphan2 && [ -f "$TMP/mine/orphan/keep" ] && { [ -L "$T" ] || [ -f "$T" ]; }; } \
    && ok "8.6 a trash name that is a $form is refused, nothing removed" || bad "8.6 $form ($rc: $out)"
  rm -f "$T"; rm -rf "$TMP/mine"
done
fresh; chmod 555 "$A"; run --commit; chmod 755 "$A"
{ [ $rc = 1 ] && has "2 not moved out of archive-v0 in one step (the first: orphan;" && ! has "removing" && whole orphan && whole orphan2 && has "0 of 6 entries removed"; } && ok "8.7 an entry that cannot be moved stays whole and is named" || bad "8.7 ($rc: $out)"
fresh; chmod 555 "$A/orphan/pkg"; run --commit
{ [ $rc = 1 ] && has "removing orphan failed" && [ ! -e "$A/orphan" ] && [ ! -e "$A/orphan2" ]; } && ok "8.8 one that cannot be deleted is named and not left under its name" || bad "8.8 ($rc: $out)"
run --commit
{ [ $rc = 1 ] && has "1 left by a stopped run not cleared"; } && ok "8.9 and it is named again until it can be" || bad "8.9 ($rc: $out)"
chmod -R u+rwx "$T" 2>/dev/null
fresh; mkdir -p "$T/orphan"; ( flock -s 9; sleep 30 ) 9< "$C/.lock" & HOLD=$!; sleep 0.3; run --commit
{ [ $rc = 0 ] && has "uv is running" && [ -d "$T/orphan" ]; } && ok "8.10 under a held cache lock the trash is left too" || bad "8.10 ($rc: $out)"
kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; HOLD=""
fresh; mkdir -p "$T/orphan/pkg"; echo x > "$T/orphan/pkg/mod.py"; chmod 555 "$T/orphan/pkg"; run --commit; chmod 755 "$T/orphan/pkg"
{ [ $rc = 1 ] && whole orphan && [ ! -e "$A/orphan2" ] && has "1 left by a stopped run not cleared" && has "1 not moved out of archive-v0 in one step (the first: orphan;" \
  && has "a leftover of the same name in $T"; } && ok "8.11 a leftover that cannot be cleared keeps its namesake whole, and the hint names it" || bad "8.11 ($rc: $out)"
rm -rf "$T"
fresh; entry .odd; run --commit
{ [ $rc = 0 ] && [ ! -e "$A/.odd" ] && has "3 of 7 entries removed"; } && ok "8.12 only the trash is no entry: another dot-directory is judged like the rest" || bad "8.12 ($rc: $out)"
# `uv cache prune` deletes what the index does not name in archive-v0, the trash too (probed, uv 0.13.9). That is safe because it
# waits for the cache lock, and the lock is held for everything done in the trash. Both halves are pinned here.
mkdir -p "$TMP/peek"
for c in rm python3; do
  printf '#!/usr/bin/env bash\nflock -n -s "%s/.lock" true && l=free || l=held\necho "%s $l ${*: -1}" >> "%s/peeks"\nexec %q "$@"\n' "$C" "$c" "$TMP" "$(command -v "$c")" > "$TMP/peek/$c"
done
cat > "$TMP/peek/uv" <<EOF
#!/usr/bin/env bash
flock -n -s "$C/.lock" true && l=free || l=held
[ -e "$T" ] && t=trash || t=none
echo "uv \$l \$t" >> "$TMP/peeks"
EOF
chmod +x "$TMP/peek/"*
fresh; mkdir -p "$T/left"; /usr/bin/rm -f "$TMP/peeks"; PATH="$TMP/peek:$PATH" run --commit
want="rm held $T|python3 held $T/orphan|rm held $T/orphan|python3 held $T/orphan2|rm held $T/orphan2|uv free none|"
got=$(tr '\n' '|' < "$TMP/peeks")
{ [ $rc = 0 ] && [ "$got" = "$want" ]; } && ok "8.13 the cache lock is held for every move into the trash and every delete there, and free with the trash gone when uv's prune starts" || bad "8.13 ($rc: $got)"
ruv() { HOME="$HOME0" UV_CACHE_DIR="$C" UV_NO_CONFIG=1 timeout -k 5 "$1" "$UV0" "${@:2}" > /dev/null 2>&1; }
if [ -n "$UV0" ] && ruv 20 --version; then
  fresh; mkdir -p "$T/half"; echo x > "$T/half/mod.py"
  ( flock -x 9; exec sleep 30 ) 9< "$C/.lock" & HOLD=$!; sleep 0.3
  ruv 4 cache prune; r1=$?; [ -f "$T/half/mod.py" ] && k=kept || k=gone
  kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; HOLD=""
  { [ $r1 = 124 ] && [ $k = kept ]; } && ok "8.14 the real uv cache prune waits while the lock is held, the trash is untouched" || bad "8.14 (rc $r1, trash $k)"
  ruv 60 cache prune; r2=$?
  { [ $r2 = 0 ] && [ ! -e "$T" ]; } && ok "8.15 control: with the lock free it runs and clears the trash" || bad "8.15 (rc $r2: $(ls -A "$A" | tr '\n' ' '))"
else echo "SKIP: 8.14-8.15 need a real uv"; fi

# 9. an entry leaves in one rename or not at all (Flow 2e790020). `mv` copies and then deletes when a rename is refused, which a
#    mount does. archive-v0 on a disk of its own, or a bind mount, is reclaimed like any other: the trash is inside it (Flow 28f696f6).
mkdir -p "$TMP/slow"
cat > "$TMP/slow/mv" <<'EOF'
#!/usr/bin/env bash
/usr/bin/find "${@: -2:1}" -name mod.py -delete
kill -KILL "$PPID"
EOF
chmod +x "$TMP/slow/mv"
fresh; PATH="$TMP/slow:$PATH" run --commit
{ [ $rc = 0 ] && [ ! -e "$A/orphan" ] && [ ! -e "$A/orphan2" ] && has "2 of 6 entries removed"; } && ok "9.1 no command that could copy moves an entry" || bad "9.1 ($rc: $(ls "$A/orphan/pkg" 2>&1 | tr '\n' ' '))"
fresh; chmod 555 "$A"; PATH="$TMP/slow:$PATH" run --commit; chmod 755 "$A"
{ [ $rc = 1 ] && whole orphan && whole orphan2 && has "2 not moved" && has "is archive-v0 not writable" && has "is $T a mount of its own"; } && ok "9.1b nor is one tried after a refused rename" || bad "9.1b ($rc: $out)"
box=(/usr/bin/bwrap --dev-bind / / --bind "$TMP/other" "$A")
mounted() { out=$("${box[@]}" bash "$S" "$@" 2>"$TMP/err"); rc=$?; }
rm -rf "$TMP/other"; mkdir -p "$TMP/other"
if [ -x /usr/bin/bwrap ] && "${box[@]}" true 2>/dev/null; then
  fresh; rm -rf "$TMP/other"; mv -T "$A" "$TMP/other"; mkdir "$A"; A0=$A; A="$TMP/other"
  mounted --commit
  { [ $rc = 0 ] && [ ! -e "$A/orphan" ] && [ ! -e "$A/orphan2" ] && has "2 of 6 entries removed" && ! has "not moved"; } \
    && ok "9.2 archive-v0 that is a mount is reclaimed too" || bad "9.2 ($rc: $out)"
  { whole linked && whole recent && whole symlinked && [ ! -e "$A/.reclaim-trash" ] && [ ! -e "$C/.reclaim-trash" ]; } && ok "9.3 the entries in use stay whole and no trash is left" || bad "9.3 $(ls -A "$A" "$C" | tr '\n' ' ')"
  mounted
  { [ $rc = 0 ] && has "0 of 4 entries eligible"; } && ok "9.4 control: the script sees the entries through the mount" || bad "9.4 ($rc: $out)"
  A=$A0; rm -rf "$TMP/other"
  fresh; A0=$A; box=(/usr/bin/bwrap --dev-bind / / --bind "$A" "$A"); mounted --commit
  { [ $rc = 0 ] && [ ! -e "$A/orphan" ] && [ ! -e "$A/orphan2" ] && has "2 of 6 entries removed"; } && ok "9.5 the same for a bind mount of the directory onto itself" || bad "9.5 ($rc: $out)"
  fresh; mkdir -p "$T" "$TMP/far"; box=(/usr/bin/bwrap --dev-bind / / --bind "$TMP/far" "$T"); mounted --commit
  { [ $rc = 1 ] && whole orphan && whole orphan2 && has "0 of 6 entries removed" && has "2 not moved" && has "a mount of its own" && ! has "removing" && [ -z "$(ls -A "$TMP/far")" ]; } \
    && ok "9.6 a trash that is a mount of its own: every entry stays whole, no copy, rc 1, and it says why" || bad "9.6 ($rc: $out)"
  rm -rf "$T" "$TMP/far"
else echo "SKIP: 9.2-9.6 need a mount without root (bwrap)"; fi

echo "lanehost-uv-reclaim: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
