#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the lane-tools gate, wrapper and claude-pin, each applied to a COPY of
# scripts/ and tests/, each of which must turn tests/test-lane-tools-gate.sh red. A mutation whose text is not found prints
# NOT APPLIED and counts as a failure of this harness, as does one that leaves the suite green. Each run is bounded (300 s).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lane-tools.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {  # m <name> <file under scripts/> <old literal> <new literal>
  rm -rf "$T/t"; mkdir -p "$T/t"; cp -r "$R/scripts" "$R/tests" "$T/t/"
  OLD="$3" NEW="$4" python3 -I - "$T/t/scripts/$2" <<'EOF'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); old = os.environ["OLD"]
if t.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(old, os.environ["NEW"]))
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 300 bash "$T/t/tests/test-lane-tools-gate.sh" > "$T/out" 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1))
  else echo "$1: red ($(grep -c '^  FAIL' "$T/out") failing)"; red=$((red+1)); fi
}
G=lane-tools-gate
m "key dropped from the log line"  $G '        log(rec)
    except OSError as e:' '        rec.pop("key", None)
        log(rec)
    except OSError as e:'
m "--as optional again"           $G '    if who is None:
        raise Refused("--as WHO is required' '    if False:
        raise Refused("--as WHO is required'
m "--key not checked"             $G '    if len(args) != 2 or args[0] != "--key" or not WHO_RE.fullmatch(args[1]):' '    if False:'
m "verb check dropped"            $G 'if len(argv) < 2 or argv[1] not in VERBS[tool]:' 'if len(argv) < 2:'
m "gh auth allowed"               $G '"gh": frozenset({"api"}),' '"gh": frozenset({"api", "auth"}),'
m "gh -F k=@path allowed"         $G 'if val.startswith("@") and val != "@-":' 'if False:'
m "gh --input path allowed"       $G 'if v != "-":
                    return "gh --input' 'if False:
                    return "gh --input'
m "gmail-fetch file flags allowed" $G '"gmail-fetch": frozenset({"--attach", "--body", "--body-file", "--file", "--from", "--out"}),' '"gmail-fetch": frozenset(),'
m "log after exec (allowed calls unlogged)" $G '        log(rec)
    except OSError as e:' '        if allowed is None:
            log(rec)
    except OSError as e:'
m "a log failure ignored"         $G '"lane-tools-gate: refused: the call log cannot be written (%s); nothing runs unlogged" % type(e).__name__, file=sys.stderr)
        return REFUSE' '"x", file=sys.stderr)'
m "the log followed through a symlink" $G 'os.O_CREAT | os.O_NOFOLLOW' 'os.O_CREAT'
m "PATH lookup for a tool"        $G '    raise Refused("tools.conf has no entry for %s" % tool)' '    import shutil
    return shutil.which(tool)'
m "--as name not checked"         $G 'if len(argv) < 2 or not WHO_RE.fullmatch(argv[1]):' 'if len(argv) < 2:'
m "any wire version accepted"     $G 'if parts[0] != "v1":' 'if not re.fullmatch(r"v[0-9]+", parts[0]):'
m "a NUL item accepted"           $G 'if "\0" in item:' 'if False:'
m "a shell runs the joined argv"  $G 'os.execv(path, [path] + rest)' 'os.execv("/bin/sh", ["sh", "-c", " ".join([path] + rest)])'
m "wrapper: file flags not refused locally" lane-tools-wrapper 'refuse "$name names a file or another host' ': "$name names a file or another host'
m "wrapper: who order changed"    lane-tools-wrapper 'for w in "${ASK_WHO:-}" "${GH_PACED_WHO:-}" "${GMAIL_FETCH_WHO:-}"; do' 'for w in "${GH_PACED_WHO:-}" "${ASK_WHO:-}" "${GMAIL_FETCH_WHO:-}"; do'
m "claude-pin: a live claude ignored" claude-pin.sh '0) die "a claude process is running on $host; pin it when none is (nothing changed)" ;;' '0) ;;'
m "claude-pin: --dry-run writes"  claude-pin.sh 'if [ "$dry" = 1 ]; then' 'if false; then'
m "claude-pin: a literal version" claude-pin.sh 'link=$(readlink "$HOME/.local/bin/claude" 2>/dev/null)' 'link=versions/9.9.9'
echo "perturb-lane-tools-gate: $red red, $notred still green, $na not applied"
[ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
