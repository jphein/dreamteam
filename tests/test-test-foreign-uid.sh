#!/usr/bin/env bash
# scripts/test-foreign-uid/test-foreign-uid: the root tool that runs a fixed test job as nobody (65534) or root, for test
# suites that need a second uid on a host. This suite needs no root and no sudo. It runs a COPY of the tool whose
# CONSTANTS block names this test's lib dir (a copy of the tool's scripts), a setpriv and a pkill that log their argv,
# this user as the owner a trusted file must have, and no root check. Covers:
# - every verb's argument checks refuse (exit 2, one line) before anything runs;
# - the trust check refuses a lib file or directory writable by others (exit 3);
# - each verb runs its fixed program with the fixed argv: setpriv drops to 65534:65534, no groups, no new privileges;
#   root jobs run without it; jobs start with an empty environment;
# - post, send-exit and listen work end to end; hold tags its process and gives it its own session; release names
#   only nobody's tagged processes;
# - chown-test refuses every PATH it must not touch, and reaches fchown (EPERM for a non-root caller) for one it may;
# - install.sh: a dry run changes nothing, --commit refuses without root, and --check reports a missing install.
# FOREIGN_UID_TOOL and FOREIGN_UID_LIB run these cases against another copy of the tool or its scripts (tests/perturb-test-foreign-uid.sh).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; SRC="$R/scripts/test-foreign-uid"; TOOL_SRC="${FOREIGN_UID_TOOL:-$SRC/test-foreign-uid}"; LIBSRC="${FOREIGN_UID_LIB:-$SRC}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
ME=$(id -u)
# the base: a directory this user owns whose parents only root owns, so the trust check can pass in a copy
base=""
for b in "${XDG_RUNTIME_DIR:-}" "/run/user/$ME"; do [ -n "$b" ] && [ -d "$b" ] && [ "$(stat -c %u "$b")" = "$ME" ] && { base=$b; break; }; done
[ -n "$base" ] || { echo "FAIL: no /run/user/$ME here: the trust check needs a base whose parents only root owns"; exit 1; }
T=$(mktemp -d "$base/test-foreign-uid.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
T=$(cd "$T" && pwd -P)
SRV=""; HOLD=""; VT=""; TT=""; TL=""; TL2=""; TH=""; VD=""; TD=""; CD=""; VB=""
cleanup() { [ -z "$SRV" ] || kill "$SRV" 2>/dev/null; [ -z "$HOLD" ] || kill "$HOLD" 2>/dev/null; wait 2>/dev/null; [ -z "$VT" ] || rm -f -- "$VT"; [ -z "$TT" ] || rm -f -- "$TT"; for x in "$TL" "$TL2" "$TH"; do [ -z "$x" ] || rm -f -- "$x"; done; for x in "$VD" "$TD" "$CD" "$VB"; do [ -z "$x" ] || rm -rf -- "$x"; done; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p "$T/lib" "$T/bin" "$T/d"
chmod 700 "$T/d"   # the file's directory is the caller's own and no one else writes it (a umask of 002 would leave it 775)
chmod 755 "$T/lib" "$T/bin"
if [ ! -f "$TOOL_SRC" ]; then echo "FAIL: no tool at $TOOL_SRC"; exit 1; fi
for f in post.cjs send-exit.cjs listen.cjs hold.sh chown-test.py; do cp "$LIBSRC/$f" "$T/lib/$f" 2>/dev/null && chmod 644 "$T/lib/$f"; done
cat > "$T/bin/setpriv" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> $T/setpriv.log
/usr/bin/env > $T/setpriv.env
while [ \$# -gt 0 ] && [ "\$1" != -- ]; do shift; done; shift
exec "\$@"
EOF
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> %s/pkill.log\nexit 1\n' "$T" > "$T/bin/pkill"
chmod 755 "$T/bin/setpriv" "$T/bin/pkill"
# the copy: only the CONSTANTS block differs
TOOL="$T/tool"
sed -e '/^# CONSTANTS/,/^# END CONSTANTS/{' -e "s|^LIB=.*|LIB=$T/lib|" -e "s|^SETPRIV=.*|SETPRIV=$T/bin/setpriv|" \
    -e "s|^PKILL=.*|PKILL=$T/bin/pkill|" -e "s|^OWNER_UID=.*|OWNER_UID=$ME|" -e 's|^NEED_ROOT=.*|NEED_ROOT=0|' -e '}' "$TOOL_SRC" > "$TOOL"
chmod 755 "$TOOL"
ndiff=$(diff "$TOOL_SRC" "$TOOL" | grep -c '^>')
[ "$ndiff" = 5 ] && ok "the copy differs from the tool in the 5 CONSTANTS lines only" || bad "the copy differs in $ndiff lines, not 5"
reset() { : > "$T/setpriv.log"; : > "$T/pkill.log"; rm -f "$T/setpriv.env"; }
ran_nothing() { [ ! -s "$T/setpriv.log" ] && [ ! -s "$T/pkill.log" ]; }
# refused <label> <message ERE> ARGS...: exit 2, the message, one line, nothing run
refused() {
  local label=$1 want=$2 out rc; shift 2; reset
  out=$(env -u SUDO_UID SUDO_UID="${CALLER:-$ME}" "${TOOLV:-$TOOL}" "$@" 2>&1); rc=$?
  if [ "$rc" = 2 ] && grep -qE "^test-foreign-uid: refused: .*$want" <<<"$out" && [ "$(wc -l <<<"$out")" = 1 ] && ran_nothing; then ok "refused: $label"
  else bad "refused: $label: rc=$rc out=$out setpriv=$(cat "$T/setpriv.log") pkill=$(cat "$T/pkill.log")"; fi
}

U=0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0
# --- argument checks
refused "no verb" "no verb"
refused "an unknown verb" "no verb 'exec'" exec /bin/sh
refused "probe: another account" "nobody or root, not 'daemon'" probe daemon
refused "probe: two accounts" "probe takes one account" probe nobody root
refused "probe: no account" "probe takes one account" probe
for p in 80 1023 65536 0 01024 abc "1024 " "" 99999 "4000;id" "-1"; do refused "post: port '$p'" "a port is 1024-65535" node nobody post "$p"; done
refused "post: two ports" "post takes one port" node nobody post 4000 4001
for p in 80 1023 65536 0 01024 abc "1024 " "" "127.0.0.2:4000" "4000/x" "0x1000" "+4000" "4e3"; do refused "root post: port '$p'" "a port is 1024-65535" node root post "$p"; done
for j in post.cjs /tmp/x "../../tmp/x" "$T/lib/post" ""; do refused "node: job '$j' (a path or script name is no job)" "no node job" node nobody "$j" 4000; done
refused "probe: a path for an account" "nobody or root" probe /tmp/x
refused "hold: a path for a UUID" "a UUID is lower-case" hold nobody /tmp/x 5
refused "node: another account" "nobody or root" node daemon post 4000
refused "send-exit as root" "send-exit runs as nobody only" node root send-exit 4000
refused "listen as root" "listen runs as nobody only" node root listen
refused "listen with an argument" "listen takes no argument" node nobody listen 4000
refused "node: an unknown job" "no node job 'exec'" node nobody exec 4000
refused "node: a job that is a path" "no node job '../x'" node nobody ../x 4000
refused "node: no job" "node takes an account and a job" node nobody
for u in not-a-uuid "${U^^}" "$U-x" "${U:0:35}" "x$U" "$U
"; do refused "hold: UUID '$(printf %q "$u")'" "a UUID is lower-case" hold nobody "$u" 5; done
for s in 0 61 5x 05 -1 "" 100; do refused "hold: SECONDS '$s'" "SECONDS is 1-60" hold nobody "$U" "$s"; done
refused "hold as root" "hold runs as nobody only" hold root "$U" 5
refused "hold: too few" "hold takes nobody" hold nobody "$U"
refused "release as root" "nobody's processes only" release root "$U"
refused "release: a bad UUID" "a UUID is lower-case" release nobody 'lw-other.*'
refused "release: too many" "release takes nobody and a UUID" release nobody "$U" extra
: > "$T/d/f"; chmod 644 "$T/d/f"   # no group or other write (a umask of 002 would leave 664)
refused "chown-test nobody with --mode" "chown-test is 'nobody PATH' or 'root PATH --mode 644|600'" chown-test nobody "$T/d/f" --mode 644
refused "chown-test root without --mode" "chown-test root takes --mode 644 or 600" chown-test root "$T/d/f"
# r2 item 1: no mode with group or other write. With fs.protected_hardlinks=1 a user links only a file they own or can read
# AND write, so a root-owned 644 or 600 file can be linked by no one else once the tool is done; a 666 one by anyone
refused "chown-test root --mode 666 (others could link the root-owned file)" "chown-test root takes --mode 644 or 600" chown-test root "$T/d/f" --mode 666
refused "chown-test root --mode 664" "no group or other write" chown-test root "$T/d/f" --mode 664
refused "chown-test root --mode 0644 (a leading zero)" "no group or other write" chown-test root "$T/d/f" --mode 0644
refused "chown-test root --mode 4666" "no group or other write" chown-test root "$T/d/f" --mode 4666
chmod 666 "$T/d/f"
refused "chown-test nobody on a file others can write (they could link it once it is nobody's)" "writable by group or others" chown-test nobody "$T/d/f"
# r3: for the root target too: between the fchown and the fchmod a group- or other-writable original would be a
# root-owned file others could write (and link) for a moment
chmod 664 "$T/d/f"
refused "chown-test root on a file its group can write (0664)" "writable by group or others" chown-test root "$T/d/f" --mode 644
chmod 644 "$T/d/f"
refused "chown-test: another account" "nobody or root, not 'daemon'" chown-test daemon "$T/d/f"
CALLER=0 refused "chown-test: SUDO_UID 0" "SUDO_UID" chown-test nobody "$T/d/f"
CALLER=abc refused "chown-test: SUDO_UID not a number" "SUDO_UID" chown-test nobody "$T/d/f"
reset; out=$(env -u SUDO_UID "$TOOL" chown-test nobody "$T/d/f" 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q 'SUDO_UID' <<<"$out" && ok "refused: chown-test with no SUDO_UID" || bad "no SUDO_UID: rc=$rc $out"
refused "chown-test: a relative PATH" "PATH must be absolute" chown-test nobody d/f
# --- PATH checks, inside chown-test.py
ln -s "$T/d" "$T/dl"; ln -s "$T/d/f" "$T/d/fl"; : > "$T/d/h1"; ln "$T/d/h1" "$T/d/h2"; mkdir "$T/d/sub"
refused "PATH outside the allowed roots" "PATH is not under" chown-test nobody /etc/passwd
refused "PATH with a .. part" "empty, . or .. part" chown-test nobody "$T/d/../d/f"
refused "PATH with a . part" "empty, . or .. part" chown-test nobody "$T/d/./f"
refused "PATH with an empty part" "empty, . or .. part" chown-test nobody "$T//d/f"
refused "PATH through a linked directory" "without following a link" chown-test nobody "$T/dl/f"
refused "PATH that is a link" "without following a link" chown-test nobody "$T/d/fl"
refused "PATH that is a directory" "not a regular file" chown-test nobody "$T/d/sub"
refused "PATH with a second link" "more than one link" chown-test nobody "$T/d/h1"
refused "PATH that is an allowed root itself" "PATH is not under" chown-test nobody "/run/user/$ME"
refused "PATH that is missing" "without following a link" chown-test nobody "$T/d/none"
mkdir -p "$T/d/a/b/c"; : > "$T/d/a/b/c/f"; ln -s "$T/d/a" "$T/d/al"; ln -s "$T/d/a/b" "$T/d/a/bl"
refused "PATH through a link two levels above the file" "without following a link" chown-test nobody "$T/d/al/b/c/f"
refused "PATH through a link in the middle" "without following a link" chown-test nobody "$T/d/a/bl/c/f"
HREAL=$(getent passwd "$ME" | cut -d: -f6)
refused "PATH in the caller's home outside .cache" "PATH is not under" chown-test nobody "$HREAL/.test-foreign-uid-none"
refused "PATH that is the caller's .cache itself" "PATH is not under" chown-test nobody "$HREAL/.cache"
refused "PATH under a look-alike of /tmp" "PATH is not under" chown-test nobody /tmpx/f
refused "PATH under a look-alike of /var/tmp" "PATH is not under" chown-test nobody /var/tmpx/f
refused "PATH under a look-alike of the caller's /run/user" "PATH is not under" chown-test nobody "/run/user/${ME}0/f"
refused "PATH with a NUL-free newline trick" "PATH is not under|empty, . or .. part" chown-test nobody "/etc/passwd
/tmp/x"
CALLER=65534 refused "PATH under another uid's /run/user" "PATH is not under" chown-test nobody "$T/d/f"
# --- r3 (fix A): the file sits in the caller's runtime dir, /run/user/<uid>, a filesystem of its own. Any name the caller
# makes for the file later (a link before the chown, a rename after it) stays on that filesystem: never in /tmp, /var/tmp
# or /dev/shm, nor on the home's filesystem, where such a name in a sticky world-writable directory passes
# fs.protected_regular for the file's new owner (r2 self-check: a rename out of a private directory under /tmp did)
VT=$(mktemp /var/tmp/test-foreign-uid.XXXXXX); TT=$(mktemp /tmp/test-foreign-uid.XXXXXX)
TL=$(mktemp -u /tmp/test-foreign-uid-link.XXXXXX); ln -s /etc/passwd "$TL"
TD=$(mktemp -d /tmp/test-foreign-uid-d.XXXXXX); VD=$(mktemp -d /var/tmp/test-foreign-uid-d.XXXXXX)
: > "$TD/f"; : > "$VD/f"; chmod 644 "$TD/f" "$VD/f"
refused "a file directly in /var/tmp" "PATH is not under" chown-test nobody "$VT"
refused "a file directly in /tmp" "PATH is not under" chown-test nobody "$TT"
refused "root --mode 644 on a file directly in /tmp" "PATH is not under" chown-test root "$TT" --mode 644
refused "/tmp: a planted link to another user's file (/etc/passwd)" "PATH is not under" chown-test nobody "$TL"
refused "a file in a private directory of the caller's under /tmp (a rename takes it out)" "PATH is not under" chown-test nobody "$TD/f"
refused "a file in a private directory of the caller's under /var/tmp" "PATH is not under" chown-test root "$VD/f" --mode 644
CD=$(mktemp -d "$HREAL/.cache/test-foreign-uid-d.XXXXXX"); : > "$CD/f"; chmod 644 "$CD/f"
refused "a file in a private directory under the caller's .cache" "PATH is not under" chown-test nobody "$CD/f"
rm -rf -- "$CD"
# RUNTIME (a CONSTANTS line) is where the runtime dirs are; copies point it at a base this test makes
grep -qx 'RUNTIME=/run/user' "$TOOL_SRC" && ok "the tool's runtime dirs are /run/user/<uid> (RUNTIME)" || bad "no RUNTIME=/run/user constant in the tool"
rtool() { sed -e "s|^RUNTIME=.*|RUNTIME=$2|" "$TOOL" > "$T/tool-$1"; chmod 755 "$T/tool-$1"; }
VB=$(mktemp -d /var/tmp/test-foreign-uid-rt.XXXXXX); mkdir -m 700 "$VB/$ME" "$VB/$ME/d"; : > "$VB/$ME/d/f"; chmod 644 "$VB/$ME/d/f"; rtool rv "$VB"
TOOLV="$T/tool-rv" refused "a runtime dir on the filesystem of /var/tmp" "on the filesystem of (/tmp|/var/tmp|/dev/shm)" chown-test nobody "$VB/$ME/d/f"
rm -rf -- "$VB"
mkdir -p "$T/rb/$ME/d"; chmod 750 "$T/rb/$ME"; chmod 700 "$T/rb/$ME/d"; : > "$T/rb/$ME/d/f"; chmod 644 "$T/rb/$ME/d/f"; rtool rg "$T/rb"
TOOLV="$T/tool-rg" refused "a runtime dir its group can read (not the caller's private dir)" "runtime dir .* is not the caller's own private" chown-test nobody "$T/rb/$ME/d/f"
chmod 700 "$T/rb/$ME"; reset; out=$(SUDO_UID=$ME "$T/tool-rg" chown-test nobody "$T/rb/$ME/d/f" 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q 'chown-test failed: Operation not permitted' <<<"$out" \
  && ok "the same runtime dir at 0700 passes every check and reaches fchown" || bad "runtime dir 0700: rc=$rc $out"
mkdir -p "$T/rb2/65534/d"; chmod 700 "$T/rb2/65534" "$T/rb2/65534/d"; : > "$T/rb2/65534/d/f"; chmod 644 "$T/rb2/65534/d/f"; rtool ro "$T/rb2"
CALLER=65534 TOOLV="$T/tool-ro" refused "a file that is not SUDO_UID's (in that uid's runtime dir)" "not the caller's own file" chown-test nobody "$T/rb2/65534/d/f"
# the file's directory must be the caller's own and writable by no one else (r1 row 1)
mkdir -m 770 "$T/gw"; chmod 770 "$T/gw"; : > "$T/gw/f"; chmod 644 "$T/gw/f"
mkdir "$T/ow"; chmod 1777 "$T/ow"; : > "$T/ow/f"; chmod 644 "$T/ow/f"
refused "a file in a private directory that its group can write" "others can write it" chown-test nobody "$T/gw/f"
refused "a file in a sticky directory of the caller's that anyone can write" "others can write it" chown-test root "$T/ow/f" --mode 644
# --- chown-test reaches fchown for a PATH it may change (a non-root caller then gets EPERM; nothing else runs)
for p in "$T/d/f"; do
  reset; out=$(SUDO_UID=$ME "$TOOL" chown-test nobody "$p" 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -q '^test-foreign-uid: chown-test failed: Operation not permitted$' <<<"$out" && [ "$(stat -c %u "$p")" = "$ME" ] \
    && ok "chown-test nobody in the caller's runtime dir: every check passes and it reaches fchown" || bad "chown-test nobody $p: rc=$rc $out"
done
for md in 644 600; do
m0=$(stat -c %a "$T/d/f"); reset; out=$(SUDO_UID=$ME "$TOOL" chown-test root "$T/d/f" --mode $md 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q 'chown-test failed: Operation not permitted' <<<"$out" && [ "$(stat -c %a "$T/d/f")" = "$m0" ] \
  && ok "chown-test root --mode $md: reaches fchown, and the mode is not changed when the chown fails" || bad "chown-test root --mode $md: rc=$rc $out mode $(stat -c %a "$T/d/f")"
done
# --- r2 item 2: one name after the change too. A stand-in copy of chown-test.py replaces only its CHANGE block (the fchown
# and fchmod, which need root) with a chown to the caller, which needs none; the race variant first makes a second name
# for the file inside the window, as a caller could between the check and the chown
standin() {   # standin DIR RACE(0|1): DIR/ holds a lib copy whose chown-test.py has the stand-in CHANGE block
  mkdir -p "$1"; chmod 755 "$1"; cp "$T/lib/"* "$1/"
  { [ "$2" = 0 ] || printf '        os.link(f"/proc/self/fd/{f}", "%s/d/race", follow_symlinks=True)\n' "$T"
    printf '        os.fchown(f, caller, -1)\n        if mode != "-":\n            os.fchmod(f, int(mode, 8))\n'; } > "$1/block"
  awk -v blk="$1/block" '/^ *# CHANGE/ { print; while ((getline l < blk) > 0) print l; skip = 1; next }
    /^ *# END CHANGE/ { skip = 0 } !skip' "$T/lib/chown-test.py" > "$1/chown-test.py"
  rm -f "$1/block"; chmod 644 "$1/"*
}
standin "$T/libr" 1; standin "$T/libc" 0
for v in r c; do sed -e "s|^LIB=.*|LIB=$T/lib$v|" "$TOOL" > "$T/tool-$v"; chmod 755 "$T/tool-$v"; done
strip() { awk '/^ *# CHANGE/ { skip = 1; next } /^ *# END CHANGE/ { skip = 0; next } !skip' "$1"; }
[ "$(grep -c '^ *# CHANGE' "$T/lib/chown-test.py")" = 1 ] && [ "$(strip "$T/lib/chown-test.py")" = "$(strip "$T/libr/chown-test.py")" ] \
  && ! cmp -s "$T/lib/chown-test.py" "$T/libr/chown-test.py" \
  && ok "the stand-in chown-test.py differs from the real one inside its CHANGE block only" || bad "the stand-in differs outside the CHANGE block, or there is none"
: > "$T/d/r"; chmod 644 "$T/d/r"; rm -f "$T/d/race"
reset; out=$(SUDO_UID=$ME "$T/tool-r" chown-test root "$T/d/r" --mode 600 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'second link appeared during the change' <<<"$out" && [ "$(stat -c '%u %a' "$T/d/r")" = "$ME 644" ] && [ -e "$T/d/race" ] \
  && ok "a link made between the check and the chown is caught: refused (3), the file given back with its mode" \
  || bad "the race: rc=$rc $out; now $(stat -c '%u %a %h' "$T/d/r")"
rm -f "$T/d/race" "$T/d/r"; : > "$T/d/r"; chmod 644 "$T/d/r"
reset; out=$(SUDO_UID=$ME "$T/tool-c" chown-test root "$T/d/r" --mode 600 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$out" = 0 ] && [ "$(stat -c '%a %h' "$T/d/r")" = "600 1" ] \
  && ok "with one name after the change the stand-in completes (mode 600, one link)" || bad "the clean stand-in: rc=$rc $out; now $(stat -c '%u %a %h' "$T/d/r")"
rm -f "$T/d/r"
# --- r3 (self-check attack 3): a signal between the change and the undo must not skip the undo. sudo passes on the
# signals the caller sends it, and a tty sends its own; the stand-in sends itself SIGTERM right after its change (as a
# relayed one could land), having first made a second name inside the window: the undo must still run, and the refusal
standin_blk() {   # standin_blk DIR: DIR/ holds a lib copy whose CHANGE block is the text on stdin
  mkdir -p "$1"; chmod 755 "$1"; cp "$T/lib/"* "$1/"; cat > "$1/block"
  awk -v blk="$1/block" '/^ *# CHANGE/ { print; while ((getline l < blk) > 0) print l; skip = 1; next }
    /^ *# END CHANGE/ { skip = 0 } !skip' "$T/lib/chown-test.py" > "$1/chown-test.py"
  rm -f "$1/block"; chmod 644 "$1/"*; sed -e "s|^LIB=.*|LIB=$1|" "$TOOL" > "$1.tool"; chmod 755 "$1.tool"
}
standin_blk "$T/libk" <<EOF
        os.link(f"/proc/self/fd/{f}", "$T/d/race", follow_symlinks=True)
        os.fchown(f, caller, -1)
        if mode != "-":
            os.fchmod(f, int(mode, 8))
        os.kill(os.getpid(), 15)
EOF
: > "$T/d/r"; chmod 644 "$T/d/r"; rm -f "$T/d/race"
reset; out=$(SUDO_UID=$ME "$T/libk.tool" chown-test root "$T/d/r" --mode 600 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'second link appeared during the change' <<<"$out" && [ "$(stat -c '%u %a' "$T/d/r")" = "$ME 644" ] \
  && ok "a SIGTERM between the change and the undo does not skip the undo: refused (3), the file given back with its mode" \
  || bad "a signal in the window: rc=$rc $out; now $(stat -c '%u %a %h' "$T/d/r")"
rm -f "$T/d/race" "$T/d/r"
# the undo's order is load-bearing: the owner goes back to the caller BEFORE the old mode does. The other way round, a
# caller's 4755 would make a setuid file of the new owner's, with the caller's name for it, until the chown cleared the bit.
# The stand-in records each chown and chmod (Python's audit events) after its change: the undo's two must be chown, chmod
standin_blk "$T/liba" <<EOF
        sys.addaudithook(lambda e, a: e in ("os.chown", "os.chmod") and print(e, file=sys.stderr))
        os.link(f"/proc/self/fd/{f}", "$T/d/race", follow_symlinks=True)
        os.fchown(f, caller, -1)
        if mode != "-":
            os.fchmod(f, int(mode, 8))
EOF
: > "$T/d/r"; chmod 644 "$T/d/r"; rm -f "$T/d/race"
reset; out=$(SUDO_UID=$ME "$T/liba.tool" chown-test root "$T/d/r" --mode 600 2>&1); rc=$?
ev=$(grep -xE 'os\.ch(own|mod)' <<<"$out" | tr '\n' ' ')
[ "$rc" = 3 ] && [ "$ev" = "os.chown os.chmod os.chown os.chmod " ] \
  && ok "the undo gives the owner back before the mode (chown, then chmod)" || bad "the undo's order: rc=$rc events: $ev"
rm -f "$T/d/race" "$T/d/r"
# --- r2 item 3: the guarantee (no one else can link a given-away file) rests on fs.protected_hardlinks=1; read at start
grep -qx 'HARDLINKS=/proc/sys/fs/protected_hardlinks' "$TOOL_SRC" && ok "the tool reads fs.protected_hardlinks from /proc/sys/fs/protected_hardlinks" || bad "no HARDLINKS constant naming /proc/sys/fs/protected_hardlinks"
printf '0\n' > "$T/hl0"; sed -e "s|^HARDLINKS=.*|HARDLINKS=$T/hl0|" "$TOOL" > "$T/tool-hl0"; chmod 755 "$T/tool-hl0"
sed -e "s|^HARDLINKS=.*|HARDLINKS=$T/hl-none|" "$TOOL" > "$T/tool-hlx"; chmod 755 "$T/tool-hlx"
for v in hl0 hlx; do
  reset; out=$(SUDO_UID=$ME "$T/tool-$v" chown-test nobody "$T/d/f" 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -q 'fs.protected_hardlinks is not 1' <<<"$out" && [ "$(stat -c %u "$T/d/f")" = "$ME" ] \
    && ok "chown-test refuses when fs.protected_hardlinks reads $( [ $v = hl0 ] && echo 0 || echo nothing)" || bad "protected_hardlinks $v: rc=$rc $out"
done
# r3: chown-test.py makes that check again itself (its docstring: every check is made again there); called directly,
# with the file the tool passes it, it refuses unless that file reads 1
printf '1\n' > "$T/hl1"
for v in hl0 hl-none hl1; do
  out=$(python3 -I -S "$T/lib/chown-test.py" "$ME" /run/user "$T/$v" 65534 - "$T/d/f" 2>&1); rc=$?
  if [ "$v" = hl1 ]; then
    [ "$rc" = 1 ] && grep -q 'chown-test failed: Operation not permitted' <<<"$out" && ok "chown-test.py itself: protected_hardlinks reading 1 passes (it reaches fchown)" || bad "chown-test.py with 1: rc=$rc $out"
  else
    [ "$rc" = 2 ] && grep -q "chown-test.py: $T/$v reads .*, not 1" <<<"$out" && [ "$(stat -c %u "$T/d/f")" = "$ME" ] \
      && ok "chown-test.py itself refuses when fs.protected_hardlinks reads $( [ $v = hl0 ] && echo 0 || echo nothing)" || bad "chown-test.py protected_hardlinks $v: rc=$rc $out"
  fi
done
# --- probe
reset; out=$("$TOOL" probe nobody 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$ME" ] && [ "$(cat "$T/setpriv.log")" = "--reuid=65534 --regid=65534 --clear-groups --no-new-privs -- /usr/bin/id -u" ] \
  && ok "probe nobody: setpriv drops to 65534:65534, no groups, no new privileges, then /usr/bin/id -u" || bad "probe nobody: rc=$rc out=$out log=$(cat "$T/setpriv.log")"
grep -vE '^PWD=/$' "$T/setpriv.env" > "$T/env.rest"
[ ! -s "$T/env.rest" ] && grep -qx 'PWD=/' "$T/setpriv.env" && ok "a job starts in / with an empty environment" || bad "environment: $(tr '\n' ' ' < "$T/setpriv.env")"
reset; out=$(FOREIGN_UID_MARK=x "$TOOL" probe root 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$ME" ] && ran_nothing && ok "probe root: /usr/bin/id -u with no setpriv" || bad "probe root: rc=$rc out=$out"
# --- node jobs, end to end against a local server that records each body
node -e 'const s=require("http").createServer((q,r)=>{let b="";q.on("data",c=>b+=c);q.on("end",()=>{require("fs").appendFileSync(process.argv[1],b+"\n");r.writeHead(200);r.end("{}")})});s.listen(0,"127.0.0.1",()=>require("fs").writeFileSync(process.argv[2],String(s.address().port)))' "$T/bodies" "$T/port" &
SRV=$!
for _ in $(seq 1 100); do [ -s "$T/port" ] && break; sleep 0.05; done
P=$(cat "$T/port" 2>/dev/null)
BODY='{"model":"claude-opus-5","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}'
reset; : > "$T/bodies"; out=$("$TOOL" node nobody post "$P" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$out" = 200 ] && [ "$(cat "$T/bodies")" = "$BODY" ] && [ "$(cat "$T/setpriv.log")" = "--reuid=65534 --regid=65534 --clear-groups --no-new-privs -- /usr/bin/node $T/lib/post.cjs $P" ] \
  && ok "node nobody post: the fixed body arrives; setpriv runs node on the lib's post.cjs" || bad "post: rc=$rc out=$out body=$(cat "$T/bodies") log=$(cat "$T/setpriv.log")"
reset; : > "$T/bodies"; out=$("$TOOL" node root post "$P" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$out" = 200 ] && [ "$(cat "$T/bodies")" = "$BODY" ] && ran_nothing && ok "node root post: no setpriv" || bad "root post: rc=$rc out=$out"
reset; : > "$T/bodies"; out=$("$TOOL" node nobody send-exit "$P" 2>&1); rc=$?
for _ in $(seq 1 50); do [ -s "$T/bodies" ] && break; sleep 0.05; done
[ "$rc" = 0 ] && [ "$out" = sent ] && [ "$(cat "$T/bodies")" = "$BODY" ] && ok "node nobody send-exit: sent, and the request arrives after it exits" || bad "send-exit: rc=$rc out=$out body=$(cat "$T/bodies")"
reset; "$TOOL" node nobody listen > "$T/listen.out" 2>&1 & LP=$!
for _ in $(seq 1 100); do grep -q '^PORT ' "$T/listen.out" && break; sleep 0.05; done
LPORT=$(sed -n 's/^PORT //p' "$T/listen.out")
curl -s --noproxy '*' -o /dev/null -H 'x-api-key: k-test' "http://127.0.0.1:$LPORT/x" 2>/dev/null
kill -TERM "$LP" 2>/dev/null; wait "$LP" 2>/dev/null
grep -qx 'SEEN k-test -' "$T/listen.out" && grep -q " -- /usr/bin/node $T/lib/listen.cjs\$" "$T/setpriv.log" && ok "node nobody listen: PORT, then the key it was sent; ends on SIGTERM" || bad "listen: $(tr '\n' ' ' < "$T/listen.out")"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" > %s/node.argv\n/usr/bin/env > %s/node.env\n' "$T" "$T" > "$T/bin/node-stub"; chmod 755 "$T/bin/node-stub"
sed -e "s|^NODE=.*|NODE=$T/bin/node-stub|" "$TOOL" > "$T/tool6"; chmod 755 "$T/tool6"
reset; rm -f "$T/node.argv"; "$T/tool6" node root post 4000 > /dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/node.argv" 2>/dev/null)" = "$T/lib/post.cjs 4000" ] && [ "$(grep -vx 'PWD=/' "$T/node.env" | wc -l)" = 0 ] && ran_nothing \
  && ok "node root post: node gets the lib's post.cjs and the port, nothing else, with an empty environment" || bad "root post argv: rc=$rc $(cat "$T/node.argv" 2>/dev/null)"
for p in 80 "127.0.0.2" "4000 x" "65536" "0x1000"; do
  node "$T/lib/post.cjs" "$p" > /dev/null 2>&1; r1=$?; node "$T/lib/send-exit.cjs" "$p" > /dev/null 2>&1; r2=$?
  [ "$r1$r2" = 22 ] || { bad "the lib scripts check the port themselves: '$p' gave post $r1, send-exit $r2"; continue; }
done
node "$T/lib/post.cjs" 4000 4001 > /dev/null 2>&1; r1=$?; node "$T/lib/listen.cjs" x > /dev/null 2>&1; r2=$?
[ "$r1$r2" = 22 ] && ok "the lib scripts refuse extra arguments and a bad port themselves (2)" || bad "lib extra args: post $r1 listen $r2"
hosts=$(cat "$T/lib/post.cjs" "$T/lib/send-exit.cjs" "$T/lib/listen.cjs" | grep -oE "host: *'[^']*'|connect\([^)]*\)|listen\([^)]*\)" | LC_ALL=C sort -u | tr '\n' '|')
[ "$hosts" = "connect(+p, '127.0.0.1', ()|host: '127.0.0.1'|listen(0, '127.0.0.1', ()|" ] \
  && ok "the lib scripts name no host but 127.0.0.1 (post, send-exit and listen)" || bad "hosts: $hosts"
argv=$(cat "$T/lib/post.cjs" "$T/lib/send-exit.cjs" "$T/lib/listen.cjs" | grep -oE 'process\.argv(\[[0-9]+\]|\.length)' | LC_ALL=C sort -u | tr '\n' ' ')
[ "$argv" = "process.argv.length process.argv[2] " ] && ok "the lib scripts read no argument but the port" || bad "argv use: $argv"
# --- no verb runs a path or script the caller names: the exec lines are exactly these (a change here is a change to review)
grep -oE 'exec -c .*' "$TOOL_SRC" | sed -e 's/;; *$//' -e 's/; fi$//' -e 's/ *$//' > "$T/exec.now"
cat > "$T/exec.want" <<'EOF'
exec -c "$ID" -u
exec -c "${DROP[@]}" "$ID" -u
exec -c "$NODE" "$LIB/$job.cjs" "$@"
exec -c "${DROP[@]}" "$NODE" "$LIB/$job.cjs" "$@"
exec -c "${DROP[@]}" "$SETSID" "$BASHBIN" "$LIB/hold.sh" lw-other "--resume=$2" "$3"
exec -c "$PKILL" -u "$NOBODY" -f -- "lw-other --resume=$2"
exec -c "$PYTHON" -I -S "$LIB/chown-test.py" "$SUDO_UID" "$RUNTIME" "$HARDLINKS" "$target" "$mode" "$2"
EOF
diff "$T/exec.want" "$T/exec.now" > "$T/exec.diff" && ok "the tool's 7 exec lines run constants only; the caller's words reach them as a checked port, UUID or SECONDS, or chown-test's PATH as data" || bad "exec lines changed: $(tr '\n' ' ' < "$T/exec.diff")"
grep -n '"\$@"' "$TOOL_SRC" | grep -v 'exec -c' > "$T/at"; n_at=$(grep -c 'exec -c.*"\$@"' "$TOOL_SRC")
[ ! -s "$T/at" ] && [ "$n_at" = 2 ] && ok '"$@" reaches only the node exec lines, after the port check (post, send-exit: one port; listen: none)' || bad "\$@ use: $(cat "$T/at") n=$n_at"
# --- hold and release
reset; "$TOOL" hold nobody "$U" 5 > /dev/null 2>&1 < /dev/null & HOLD=$!
hp=""; for _ in $(seq 1 60); do   # one grep over every command line (a loop of one process per pid outlasts the hold on a busy host)
  for c in $(grep -alF -- "--resume=$U" /proc/[0-9]*/cmdline 2>/dev/null); do
    [ "$(tr '\0' ' ' < "$c" 2>/dev/null)" = "/usr/bin/bash $T/lib/hold.sh lw-other --resume=$U 5 " ] && { hp=${c#/proc/}; hp=${hp%/cmdline}; break; }
  done
  [ -n "$hp" ] && break; sleep 0.05
done
[ -n "$hp" ] && [ "$(ps -o sid= -p "$hp" | tr -d ' ')" = "$hp" ] && grep -q " -- /usr/bin/setsid /usr/bin/bash $T/lib/hold.sh lw-other --resume=$U 5\$" "$T/setpriv.log" \
  && ok "hold: a process tagged 'lw-other --resume=<uuid>', leading its own session, run from the lib's hold.sh" || bad "hold: pid=$hp log=$(cat "$T/setpriv.log")"
wait "$HOLD" 2>/dev/null; HOLD=""
[ -n "$hp" ] && [ ! -e "/proc/$hp" ] && ok "hold: the process ends after SECONDS" || bad "hold: $hp still there"
reset; "$TOOL" release nobody "$U" > /dev/null 2>&1; rc=$?
[ "$(cat "$T/pkill.log")" = "-u 65534 -f -- lw-other --resume=$U" ] && [ "$rc" = 1 ] && [ ! -s "$T/setpriv.log" ] \
  && ok "release: pkill -u 65534 -f on the exact tag only; its exit status is the tool's" || bad "release: rc=$rc log=$(cat "$T/pkill.log")"
# --- the trust check
chmod 666 "$T/lib/post.cjs"; reset; out=$("$TOOL" node nobody post "$P" 2>&1); rc=$?; chmod 644 "$T/lib/post.cjs"
[ "$rc" = 3 ] && grep -q "not trusted: $T/lib/post.cjs is writable by group or others (mode 666)" <<<"$out" && ran_nothing && ok "trust: a lib script others can write is refused (3)" || bad "trust file: rc=$rc $out"
chmod 777 "$T/lib"; reset; out=$("$TOOL" hold nobody "$U" 1 2>&1); rc=$?; chmod 755 "$T/lib"
[ "$rc" = 3 ] && grep -q "not trusted: $T/lib is writable by group or others" <<<"$out" && ran_nothing && ok "trust: a lib directory others can write is refused (3)" || bad "trust dir: rc=$rc $out"
mv "$T/lib/listen.cjs" "$T/listen.away"; reset; out=$("$TOOL" node nobody listen 2>&1); rc=$?; mv "$T/listen.away" "$T/lib/listen.cjs"
[ "$rc" = 3 ] && grep -q "listen.cjs is missing" <<<"$out" && ran_nothing && ok "trust: a missing lib script is refused (3)" || bad "trust missing: rc=$rc $out"
sed -e "s|^LIB=.*|LIB=$T/bin|" "$TOOL" > "$T/tool2"; chmod 755 "$T/tool2"; cp "$T/lib/post.cjs" "$T/bin/post.cjs"; chmod 666 "$T/bin/post.cjs"
reset; out=$("$T/tool2" node root post "$P" 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q 'writable by group or others' <<<"$out" && ok "trust: checked for root jobs too" || bad "trust root: rc=$rc $out"
sed -e 's|^OWNER_UID=.*|OWNER_UID=0|' "$TOOL" > "$T/tool3"; chmod 755 "$T/tool3"
reset; out=$("$T/tool3" node nobody post "$P" 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q "is owned by uid $ME, not root" <<<"$out" && ran_nothing && ok "trust: a file not owned by root is refused (3)" || bad "trust owner: rc=$rc $out"
mkdir "$T/open"; chmod 777 "$T/open"; ln -s "$T/lib" "$T/open/lib"; sed -e "s|^LIB=.*|LIB=$T/open/lib|" "$TOOL" > "$T/tool5"; chmod 755 "$T/tool5"
reset; out=$("$T/tool5" node nobody post "$P" 2>&1); rc=$?
[ "$rc" = 3 ] && grep -q "not trusted: $T/open is writable by group or others" <<<"$out" && ran_nothing && ok "trust: a lib reached through a directory others can write is refused, though its target is trusted" || bad "trust named path: rc=$rc $out"
# --- not root
sed -e 's|^NEED_ROOT=.*|NEED_ROOT=1|' "$TOOL" > "$T/tool4"; chmod 755 "$T/tool4"
reset; out=$("$T/tool4" probe nobody 2>&1); rc=$?
[ "$ME" != 0 ] && [ "$rc" = 2 ] && grep -q 'run it as root, through sudo' <<<"$out" && ran_nothing && ok "the tool refuses to run when it is not root" || bad "not root: rc=$rc $out"
# --- install.sh (any user: no change to the system)
out=$(bash "$SRC/install.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q '^dry run: --commit' <<<"$out" && [ "$(grep -c '^[0-9a-f]\{64\}  ' <<<"$out")" = 6 ] && ok "install.sh: a dry run lists the 6 files' sha256 and installs nothing" || bad "install dry: rc=$rc $out"
if [ "$ME" != 0 ]; then out=$(bash "$SRC/install.sh" --commit 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -q 'runs as root' <<<"$out" && ok "install.sh --commit refuses without root" || bad "install commit: rc=$rc $out"; fi
if [ ! -e /usr/local/sbin/test-foreign-uid ]; then out=$(bash "$SRC/install.sh" --check 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -q 'differs from this directory' <<<"$out" && ok "install.sh --check: a missing install is a difference" || bad "install check: rc=$rc $out"; fi
out=$(bash "$SRC/install.sh" --bogus 2>&1); rc=$?
[ "$rc" = 2 ] && ok "install.sh: an unknown option is refused" || bad "install bogus: rc=$rc"
# --- the installed tool reads nothing from the caller's environment
grep -qE '^#!/usr/bin/bash -p$' "$TOOL_SRC" && ok "the tool runs under bash -p (no BASH_ENV, ENV or exported functions)" || bad "shebang: $(head -1 "$TOOL_SRC")"
echo "test-foreign-uid: $pass passed, $fail failed"
[ "$fail" = 0 ]
