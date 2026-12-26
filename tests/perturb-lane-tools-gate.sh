#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the lane-tools gate, wrapper and claude-pin, each applied to a COPY of
# scripts/ and tests/, each of which must turn tests/test-lane-tools-gate.sh red AT THE CHECK THAT PINS IT: a mutant counts
# as killed only when the suite exits 1 (its own failing exit), printed its summary line (it ran to the end) and a
# `FAIL <expected check>` line is in its output. A crash, or a timeout (exit 124) after the FAIL line, is not a kill
# (xreview r1 finding 7, r2 finding 6). A mutation whose text is not found exactly once prints
# NOT APPLIED and counts as a failure of this harness, as does one that leaves its check green. Each run is bounded (300 s).
# PERTURB_ANCHORS_ONLY=1 checks that every mutation applies and runs no suite.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lane-tools.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {  # m <name> <file under scripts/> <expected failing check (a prefix of its name)> <old literal> <new literal>
  rm -rf "$T/t"; mkdir -p "$T/t"; cp -r "$R/scripts" "$R/tests" "$T/t/"
  OLD="$4" NEW="$5" python3 -I - "$T/t/scripts/$2" <<'EOF'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); old = os.environ["OLD"]
if t.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(old, os.environ["NEW"]))
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if [ -n "${PERTURB_ANCHORS_ONLY:-}" ]; then echo "$1: applies"; red=$((red+1)); return; fi
  timeout 300 bash "$T/t/tests/test-lane-tools-gate.sh" > "$T/out" 2>&1; rc=$?
  if [ "$rc" -eq 1 ] && grep -qE '^test-lane-tools-gate: [0-9]+ passed, [0-9]+ failed$' "$T/out" && grep -qF -- "  FAIL $3" "$T/out"; then
    echo "$1: red at '$3' ($(grep -c '^  FAIL' "$T/out") failing)"; red=$((red+1))
  else
    echo "$1: NOT KILLED at '$3' (rc=$rc, $(grep -c '^  FAIL' "$T/out") failing)"; notred=$((notred+1))
  fi
}
G=lane-tools-gate W=lane-tools-wrapper P=claude-pin.sh
# ── the gate: attribution and the forced command
m "key dropped from the log line" $G "log: every line has who and key" '    try:
        log(rec, home)
' '    try:
        rec.pop("key", None)
        log(rec, home)
'
m "--as optional again" $G "no --as: refused" '    if who is None:
        raise Refused("--as WHO is required' '    if False:
        raise Refused("--as WHO is required'
m "--as name not checked" $G "--as 'Bad': refused" 'if len(argv) < 2 or not WHO_RE.fullmatch(argv[1]):' 'if len(argv) < 2:'
m "who dropped on a refused call" $G "log: a refused verb with a valid --as is logged with that who" \
  '            rec["who"] = argv[1]' '            pass'
m "--key not checked" $G "forced command args '--other x': refused" \
  '    if len(args) != 2 or args[0] != "--key" or not WHO_RE.fullmatch(args[1]):
        return None, home
    return args[1], home' '    return (args[1] if len(args) > 1 else "x"), home'
# ── verbs, tools, wire
m "verb check dropped" $G "gh auth token: refused" 'if len(argv) < 2 or argv[1] not in VERBS[tool]:' 'if len(argv) < 2:'
m "gh auth allowed" $G "gh auth token: refused" '"gh": frozenset({"api"}),' '"gh": frozenset({"api", "auth"}),'
m "PATH lookup for a tool" $G "tools.conf without the tool: refused" '    raise Refused("tools.conf has no entry for %s" % tool)' '    import shutil
    return shutil.which(tool)'
m "any wire version accepted" $G "wire 'v2" 'if parts[0] != "v1":' 'if not re.fullmatch(r"v[0-9]+", parts[0]):'
m "a NUL item accepted" $G "wire 'v1 LS1hcw== bGFuZS10 Z2g…g= YXBp YQBi'" 'if "\0" in item:' 'if False:'
m "a shell runs the joined argv" $G "injection strings arrive byte-identical" \
  'os.execve(path, [path] + rest, tool_env(home, who))' 'os.execve("/bin/sh", ["sh", "-c", " ".join([path] + rest)], tool_env(home, who))'
# ── gh api: the allowlist
m "gh -F k=@path allowed" $G "gh api -F body=@/etc/passwd: refused" \
  'if kind == "field" and val.startswith("@") and val != "@-":' 'if False:'
m "gh --input path allowed" $G "gh api --input f: refused" \
  'return None if v == "-" else "gh --input: only - (stdin) is accepted"' 'return None'
m "gh endpoint not checked" $G "gh api https://api.github.com/user: refused" 'if not ENDPOINT_RE.fullmatch(a):' 'if False:'
m "gh endpoint allows empty segments" $G "gh api repos//x: refused" \
  '(?:/[A-Za-z0-9._~{}%:@,+=-]+)*' '(?:/[A-Za-z0-9._~{}%:@,+=/-]*)*'
m "gh unknown flags skipped" $G "gh api --verbose: refused" \
  '                return "gh %s: not an allowed flag form (docs/LANE-TOOLS.md lists them)" % a.split("=", 1)[0][:40]' '                i += 1
                continue'
m "gh short flag joined to its value" $G "gh api -XGET: refused" \
  '            elif a.startswith("--") and "=" in a and a.split("=", 1)[0] in GH_VALUE:' '            elif a[:2] in GH_VALUE and len(a) > 2:
                n, v = a[:2], a[2:]
                kind, i = GH_VALUE[n], i + 1
            elif a.startswith("--") and "=" in a and a.split("=", 1)[0] in GH_VALUE:'
m "gh any method" $G "gh api -X TRACE: refused" 'return None if v in GH_METHODS else' 'return None if v else'
m "gh any header name" $G "gh api -H Host:evil.example: refused" \
  'if not m or m.group(1).lower() not in GH_HEADERS:' 'if not m:'
m "gh header matched as a prefix" $G "gh api: a header with a line break: refused" \
  'm = re.fullmatch(r"([A-Za-z0-9-]+):' 'm = re.match(r"([A-Za-z0-9-]+):'
# ── r2: start-up variables, dot segments
m "start-up variables not checked" $G "a start-up variable in the gate's environment (LD_PRELOAD)" \
  '        if bad:
            raise Refused("the session environment carries' '        if False:
            raise Refused("the session environment carries'
m "PYTHON* not a start-up prefix" $G "a start-up variable in the gate's environment (PYTHONPATH)" \
  'STARTUP_PREFIXES = ("LD_", "PYTHON", "BASH_FUNC_", "MALLOC_")' 'STARTUP_PREFIXES = ("LD_", "BASH_FUNC_", "MALLOC_")'
m "a path in LANG/LC_* accepted" $G "a start-up variable in the gate's environment (LC_ALL)" \
  '                  or ((n == "LANG" or n.startswith("LC_")) and "/" in env[n]))' '                  )'
m "python3 without -I" $G "python3 -I: a sitecustomize on PYTHONPATH never runs" '#!/usr/bin/python3 -I' '#!/usr/bin/python3'
m "dot segments accepted" $G "gh api repos/o/r/../x (a dot segment): refused" \
  'if any(s in (".", "..") for s in' 'if any(False for s in'
m "dot segments not decoded" $G "gh api repos/o/r/%2e%2e/x (a dot segment): refused" \
  'urllib.parse.unquote(a.split("?", 1)[0])' 'a.split("?", 1)[0]'
# ── gmail-fetch
m "gmail-fetch file flags allowed" $G "gmail-fetch draft-create --attach f: refused" \
  '"gmail-fetch": frozenset({"--attach", "--body", "--body-file", "--file", "--from", "--out"}),' '"gmail-fetch": frozenset(),'
m "gmail-fetch short options allowed" $G "gmail-fetch draft-create -o f (a short option): refused" \
  'if tool in SHORT_REFUSED and' 'if False and'
m "gmail-fetch: a dash-led query with a space refused" $G "gmail-fetch search: a query starting with - and holding a space runs" \
  'and a[1] != "-" and " " not in a:' 'and a[1] != "-":'
m "gmail-fetch prefixes allowed" $G "gmail-fetch draft-create --att f (a prefix): refused" \
  'hit = sorted(f for f in flags if f.startswith(name))' 'hit = sorted(f for f in flags if f == name)'
# ── the built environment
m "the caller's environment inherited" $G "env: HOME is the trusted home" \
  'os.execve(path, [path] + rest, tool_env(home, who))' 'os.execve(path, [path] + rest, dict(os.environ, **tool_env(home, who)))'
m "PATH inherited" $G "env: PATH is the fixed list" \
  '"PATH": "%s/.local/bin:/usr/local/bin:/usr/bin:/bin" % home' '"PATH": os.environ.get("PATH", "")'
# ── the log
m "log after exec (allowed calls unlogged)" $G "log: one line for an allowed call" '    try:
        log(rec, home)
    except OSError as e:' '    try:
        if allowed is None:
            log(rec, home)
    except OSError as e:'
m "a log failure ignored" $G "log cannot be written: refused, tool not run" \
  '"lane-tools-gate: refused: the call log cannot be written (%s); nothing runs unlogged" % type(e).__name__, file=sys.stderr)
        return REFUSE' '"x", file=sys.stderr)'
m "the log file followed through a symlink" $G "log path is a symlink: refused" \
  'os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK' 'os.O_CREAT | os.O_CLOEXEC | os.O_NONBLOCK'
m "a log dir followed through a symlink" $G "log: a symlinked state dir refuses" \
  'os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd)' 'os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC, dir_fd=fd)'
m "the log opened blocking" $G "log: a FIFO in place of the log refuses at once" \
  'os.O_CLOEXEC | os.O_NONBLOCK,' 'os.O_CLOEXEC,'
# ── the wrapper
m "wrapper: who order changed" $W "wrapper: the first who variable set (ASK_WHO)" \
  'for w in "${ASK_WHO:-}" "${GH_PACED_WHO:-}" "${GMAIL_FETCH_WHO:-}"; do' 'for w in "${GH_PACED_WHO:-}" "${ASK_WHO:-}" "${GMAIL_FETCH_WHO:-}"; do'
m "wrapper: no who sent anyway" $W "wrapper: no who variable set: refused locally, no ssh" \
  '[ -n "$who" ] || refuse "set ASK_WHO' '[ -n "$who" ] || : "set ASK_WHO'
# ── claude-pin
m "claude-pin: a live claude ignored" $P "claude-pin: a live claude on the target refuses" \
  '0) die "a claude process is running on $host; pin it when none is (nothing changed)" ;;' '0) ;;'
m "claude-pin: --dry-run writes" $P "claude-pin --dry-run: exit 0, nothing changed" 'if [ "$dry" = 1 ]; then' 'if false; then'
m "claude-pin: a literal version" $P "claude-pin: the version is read from the lead's symlink" \
  'src=$(readlink -f -- "$HOME/.local/bin/claude")' 'src="$HOME/.local/share/claude/versions/9.9.9"'
m "claude-pin: a link outside versions/ accepted" $P "claude-pin: a lead link that resolves outside versions/ refuses" \
  '[ "$(dirname -- "$src")" = "$vdir" ] || die' 'true || die'
m "claude-pin: an existing file trusted by name" $P "claude-pin: a stale versions/<V> on the target is replaced" \
  'if [ "$have" != "$want" ]; then' 'if [ -z "$have" ]; then'
m "claude-pin: the copy's sha256 not checked" $P "claude-pin: a copy with another sha256 is removed" \
  '[ "$got" = "$want" ] || {' 'true || {'
m "claude-pin: no lock" $P "claude-pin: a held lock on the target refuses" \
  'rsh '"'"'mkdir "$HOME/.local/share/claude/.pin.lock"'"'"' || die' 'true || die'
m "claude-pin: the lock never released" $P "claude-pin: no lock left on the target" \
  '  rsh "rmdir \"\$HOME/.local/share/claude/.pin.lock\"" 2>/dev/null
  exit "$rc"' '  exit "$rc"'
m "claude-pin: the readback not compared" $P "claude-pin: a binary that reads back another version fails" \
  '[ "${now%% *}" = "$V" ] || die "claude on $host reads back' 'true || die "claude on $host reads back'
m "claude-pin: the old link not restored" $P "claude-pin: a binary that reads back another version fails" \
  '    if restore; then echo' '    if true; then echo'
# ── r2: the pin's rollback
m "claude-pin: a failed link read taken for no link" $P "claude-pin: the old link cannot be read (ssh fails)" \
  '    *) echo "$me: could not read the claude link on $host (exit $rc)" >&2; return 1 ;;' "    *) printf '' ;;"
m "claude-pin: swapped set after the swap" $P "claude-pin: the swap happened but its report was lost" \
  'swapped=1   # set first: the remote swap may succeed even when its report is lost
swap "\$HOME/$final" || die "could not link claude on $host"' 'swap "\$HOME/$final" || die "could not link claude on $host"
swapped=1'
m "claude-pin: the restore not checked" $P "claude-pin: a restore that fails is reported as NOT restored" \
  '  now=$(read_old 2>/dev/null) && [ "$now" = "$oldlink" ]' '  true'
m "claude-pin: TERM not trapped" $P "claude-pin: TERM right after the swap" "trap 'exit 1' INT TERM HUP" ':'
# (not a mutant here: the old link read BEFORE the lock needs two edits, a read moved above the mkdir; the harness
#  applies one, so the lock-snapshot case is checked by the suite alone)
echo "perturb-lane-tools-gate: $red red, $notred not killed, $na not applied"
[ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
