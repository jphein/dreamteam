#!/usr/bin/env python3
"""Mutation table for scripts/test-foreign-uid (tests/perturb-test-foreign-uid.sh).
Each row: name, the file it changes (tool = test-foreign-uid, else a file of the lib dir), old text, new text.
usage: mutants-test-foreign-uid.py list | file IDX | apply IDX SRC DST   (apply exits 3 when the old text is not found exactly once)"""
import sys

UUID_RE = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
M = [
    ("F1-no-root-check", "tool", '[ "$NEED_ROOT" = 0 ] || [ "$EUID" = 0 ] || no', 'true || no'),
    ("F2-any-account", "tool", 'case $1 in nobody|root) ;; *) no', 'case $1 in *) ;; nobody|root) no'),
    ("F3-low-port", "tool", '10#$1 >= 1024', '10#$1 >= 1'),
    ("F4-leading-zero-port", "tool", '[[ $1 =~ ^[1-9][0-9]{3,4}$ ]] && (( 10#$1', '[[ $1 =~ ^[0-9]{4,5}$ ]] && (( 10#$1'),
    ("F5-upper-case-uuid", "tool", UUID_RE, UUID_RE.replace("a-f", "a-fA-F")),
    ("F6-long-hold", "tool", '(( $1 <= 60 ))', '(( $1 <= 99 ))'),
    ("F7-new-privs", "tool", ' --clear-groups --no-new-privs --)', ' --clear-groups --)'),
    ("F8-keeps-groups", "tool", ' --clear-groups --no-new-privs --)', ' --no-new-privs --)'),
    ("F9-keeps-env", "tool", 'trusted "$SETPRIV"; exec -c "${DROP[@]}" "$ID" -u', 'trusted "$SETPRIV"; exec "${DROP[@]}" "$ID" -u'),
    ("F10-trust-mode-off", "tool", '(( (8#$a & 8#022) == 0 ))', 'true'),
    ("F11-trust-owner-off", "tool", '[ "$u" = 0 ] || [ "$u" = "$OWNER_UID" ] ||', 'true ||'),
    ("F12-trust-resolved-only", "tool", 'for d in "$p" "$r"; do', 'for d in "$r"; do'),
    ("F13-send-exit-as-root", "tool", '[ "$acct" = nobody ] || no "send-exit', 'true || no "send-exit'),
    ("F14-listen-as-root", "tool", '[ "$acct" = nobody ] || no "listen', 'true || no "listen'),
    ("F15-hold-as-root", "tool", '[ "$1" = nobody ] || no "hold runs', 'true || no "hold runs'),
    ("F16-release-any-user", "tool", '"$PKILL" -u "$NOBODY" -f', '"$PKILL" -f'),
    ("F17-chown-root-no-mode", "tool", '[ "$1" = nobody ] || { account "$1"; no "chown-test root takes --mode 644 or 600"; }; target=$NOBODY',
     'account "$1"; target=$NOBODY'),
    ("F18-caller-root", "tool", '^[1-9][0-9]{0,9}$ ]] || no "chown-test needs', '^[0-9]{1,10}$ ]] || no "chown-test needs'),
    ("F19-any-node-job", "tool", '*) no "no node job', '*) : "no node job'),
    ("P1-second-link-ok", "chown-test.py", "if st.st_nlink != 1:", "if False:"),
    ("P2-any-owner", "chown-test.py", "if st.st_uid != caller:", "if False:"),
    ("P3-not-regular-ok", "chown-test.py", "if not stat.S_ISREG(st.st_mode):", "if False:"),
    ("P4-dirs-followed", "chown-test.py", "os.O_DIRECTORY | os.O_NOFOLLOW |", "os.O_DIRECTORY |"),
    ("P5-file-followed", "chown-test.py", "os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK", "os.O_RDONLY | os.O_NONBLOCK"),
    ("P6-dot-parts-ok", "chown-test.py", 'if any(p in ("", ".", "..") for p in parts):', "if False:"),
    # r3 (fix A): the file sits in the caller's runtime dir, on its filesystem, which is no shared one. No mutant for the
    # runtime dir's owner (no test can make a runtime dir another uid owns without root) nor for the file being on the
    # runtime dir's filesystem (that needs a mount inside it): both are read in the code
    ("P7-not-runtime", "chown-test.py", 'if not (path.startswith(rundir + "/") and len(path) > len(rundir) + 1):', "if False:"),
    ("P8-runtime-look-alike", "chown-test.py", 'path.startswith(rundir + "/")', "path.startswith(rundir)"),
    ("P9-shared-fs-ok", "chown-test.py", "        if shared:\n", "        if False:\n"),
    # r3: signals blocked from the start, so the undo always runs
    ("P17-signals-unblocked", "chown-test.py", "    signal.pthread_sigmask(signal.SIG_BLOCK,", "    (signal.SIG_BLOCK,"),
    ("P18-undo-mode-first", "chown-test.py", "            os.fchown(f, caller, -1)\n            os.fchmod(f, orig)\n",
     "            os.fchmod(f, orig)\n            os.fchown(f, caller, -1)\n"),
    ("P20-py-hardlinks-unchecked", "chown-test.py", '    if hl != "1":', "    if False:"),
    ("P10-runtime-not-private", "chown-test.py", "if rd is None or rd.st_uid != caller or rd.st_mode & 0o077:", "if rd is None or rd.st_uid != caller:"),
    # r2 item 1: no group or other write once given away (protected_hardlinks then lets no one else link the file)
    ("F21-mode-666-ok", "tool", "case $4 in 644|600) ;;", "case $4 in 644|600|666) ;;"),
    ("P14-nobody-writable-ok", "chown-test.py", "    if st.st_mode & 0o022:", "    if target == 0 and st.st_mode & 0o022:"),
    ("P19-root-writable-ok", "chown-test.py", "    if st.st_mode & 0o022:", "    if target == 65534 and st.st_mode & 0o022:"),
    # r2 item 3: chown-test runs only under fs.protected_hardlinks=1
    ("F22-hardlinks-unchecked", "tool", '[ "$hl" = 1 ] || no "fs.protected_hardlinks', 'true || no "fs.protected_hardlinks'),
    # r2 item 2: one name after the change too; a second one undoes the change
    ("P15-no-recheck", "chown-test.py", "if os.fstat(f).st_nlink != 1:", "if False:"),
    ("P16-undo-keeps-mode", "chown-test.py", "            os.fchmod(f, orig)\n", "            pass\n"),
    # r1 row 1: the file's directory is the caller's own and private
    # (P11, the directory's owner, is gone since r3: the runtime dir is the caller's own 0700 dir, so a directory of
    # another uid's inside it, the only case that check alone refuses, can be made only by root; the check stays)
    ("P12-dir-others-write", "chown-test.py", "if dst.st_uid != caller or dst.st_mode & 0o022:", "if dst.st_uid != caller:"),
    ("P13-dir-group-write", "chown-test.py", "dst.st_mode & 0o022:", "dst.st_mode & 0o002:"),
    ("J1-post-host-from-argv", "post.cjs", "host: '127.0.0.1'", "host: process.argv[3] || '127.0.0.1'"),
    ("J2-post-port-unchecked", "post.cjs", "if (process.argv.length !== 3 || !/^[1-9][0-9]{3,4}$/.test(p) || +p > 65535)", "if (false)"),
    ("J3-send-exit-host-from-argv", "send-exit.cjs", "connect(+p, '127.0.0.1'", "connect(+p, process.argv[3] || '127.0.0.1'"),
    ("J4-listen-any-address", "listen.cjs", "s.listen(0, '127.0.0.1'", "s.listen(0, '0.0.0.0'"),
    ("F20-root-node-extra-argument", "tool", 'exec -c "$NODE" "$LIB/$job.cjs" "$@"; fi', 'exec -c "$NODE" "$LIB/$job.cjs" "$@" "$SUDO_UID"; fi'),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for n, _, _, _ in M:
            print(n)
        sys.exit(0)
    if sys.argv[1] == "file":
        print(M[int(sys.argv[2])][1])
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    n, _, old, new = M[i]
    s = open(src).read()
    if s.count(old) != 1:
        print(f"{n}: old text found {s.count(old)} times")
        sys.exit(3)
    open(dst, "w").write(s.replace(old, new))
