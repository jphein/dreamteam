#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the guard-row command field (scripts/friction-row.sh --cmd,
# --cmd-file, --cmd-lost and scripts/lib/friction_cmd.py), applied to a COPY, each of which must turn
# tests/test-friction-row.sh red. The unmutated copy is run first and must be green. A mutation whose text is not found
# exactly once prints NOT APPLIED and fails this harness (a mutant never applied tests nothing). Each run is bounded
# (120 s). Mutants marked [real gitleaks] can only go red on a host with gitleaks on PATH (the suite says SKIP without).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
# on disk, never a RAM dir (/run/user, /tmp): 47 copies of the tree and suite add up; run it under the host's heavy-run
mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}" || exit 2
T=$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/perturb-friction-row-cmd.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
S=scripts/friction-row.sh; L=scripts/lib/friction_cmd.py
copy() {
  rm -rf "$T/t"; mkdir -p "$T/t/scripts/lib" "$T/t/tests"
  cp "$R/scripts/friction-row.sh" "$R/scripts/gh-paced.sh" "$T/t/scripts/"; cp "$R/$L" "$T/t/scripts/lib/"
  cp "$R/tests/test-friction-row.sh" "$T/t/tests/"
}
copy; timeout 120 bash "$T/t/tests/test-friction-row.sh" >/dev/null 2>&1 || { echo "perturb-friction-row-cmd: the unmutated copy is not green: no mutant can be judged"; exit 2; }
m() {  # m <name> <file> <old literal> <new literal>
  copy
  OLD="$3" NEW="$4" python3 -I -B - "$T/t/$2" <<'EOF'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); old = os.environ["OLD"]
if t.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(old, os.environ["NEW"]))
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 120 bash "$T/t/tests/test-friction-row.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
# the guard rule
m "guard rule off (three arguments)"   $S '  elif guard_tool "$c1"; then' '  elif false; then'
m "a hook is not matched"              $S '[[ "$t" =~ guard|hook ]]' '[[ "$t" =~ guard ]]'
m "the match is case-sensitive"        $S "t=\$(printf '%s' \"\$1\" | tr '[:upper:]' '[:lower:]')" 't=$1'
m "row file: guard rule off"           $S 'if guard_tool "$t" && ! has_cmd "$r"; then' 'if false; then'
m "row file: any text is a cmd field"  $S "CMDFIELD='(^|[[:space:];(])cmd: [^[:space:]]'" "CMDFIELD='.'"
# --cmd-lost and the argument shapes
m "lost: the gap not written"          $S 'c2="$c2; cmd: lost ($CMDLOST)"' 'c2="$c2"'
m "lost: a ';' in the reason"          $S "*';'*) die 22 \"the --cmd-lost reason" "*';'*) : \"the --cmd-lost reason"
m "lost: a '|' in the reason"          $S "*'|'*) die 22 \"the --cmd-lost reason" "*'|'*) : \"the --cmd-lost reason"
m "lost: a line break in the reason"   $S "*\$'\\n'*|*\$'\\r'*) die 22 \"the --cmd-lost reason" "*\$'\\n'*|*\$'\\r'*) : \"the --cmd-lost reason"
m "lost: no length cap"                $S '[ "${#CMDLOST}" -le 200 ]' '[ "${#CMDLOST}" -le 2000 ]'
m "lost: an empty reason"              $S '[ -n "$CMDLOST" ] || die 22' 'true || die 22'
m "two command options"                $S '[ "$CMDN" -le 1 ] || die 22' 'true || die 22'
m "a command with a row file"          $S '[ "$CMDN" -eq 0 ] || { [ "$MODE" = row ] && [ -z "$ROWFILE" ]; }' 'true'
m "the encoder's refusal not passed"   $S '[ "$erc" -ne 22 ] || exit 22' '[ "$erc" -ne 22 ] || erc=0'
# gitleaks
m "gitleaks: a finding ignored"        $S '[ "$glrc" -ne 42 ] || die 22' '[ "$glrc" -ne 42 ] || glrc=0'
m "gitleaks: a failure fails open"     $S '[ "$glrc" -eq 0 ] || die 3 "gitleaks could not' 'true || die 3 "gitleaks could not'
m "gitleaks: never run"                $S 'if GL=$(command -v gitleaks 2>/dev/null); then' 'if false; then'
m "gitleaks: no note when absent"      $S 'echo "friction-row: gitleaks not on PATH' ': "friction-row: gitleaks not on PATH'
m "gitleaks: gitleaks:allow honoured [real gitleaks]" $S ' --ignore-gitleaks-allow --exit-code 42 -i "$W/scan"' ' --exit-code 42 -i "$W/scan"'
# the encoder: redaction
m "redact: private key block"          $L '    s = PEM.sub(R, s)' '    s = s'
m "redact: URL user:password"          $L '    s = URL_USERINFO.sub(lambda m: m.group(1) + R + "@", s)' '    s = s'
m "redact: token shapes"               $L '    s = TOKENS.sub(R, s)' '    s = s'
m "redact: Authorization header"       $L '    s = AUTH_HEADER.sub(lambda m: keep_or_redact(m, 2), s)' '    s = s'
m "redact: Bearer"                     $L '    s = BEARER.sub(lambda m: keep_or_redact(m, 2), s)' '    s = s'
m "redact: -u name:pass"               $L '    s = USER_FLAG.sub(keep_or_redact, s)' '    s = s'
m "redact: --token-style flags"        $L '    s = SECRET_FLAG.sub(keep_or_redact, s)' '    s = s'
m "redact: KEY=value"                  $L '    s = KEY_VALUE.sub(keep_or_redact, s)' '    s = s'
m "redact: a \$VAR value redacted too" $L '    if v.startswith("$") or v.startswith(R):' '    if v.startswith(R):'
m "redact: e-mail"                     $L '    s = EMAIL.sub(R, s)' '    s = s'
m "redact: private address"            $L '    s = PRIVATE_IP.sub(R, s)' '    s = s'
m "redact: long hex"                   $L '    s = HEX.sub(lambda m: m.group(0) if len(m.group(0)) == 40 else R, s)' '    s = s'
m "redact: a git id redacted too"      $L 'm.group(0) if len(m.group(0)) == 40 else R' 'R'
m "redact: base64-like"                $L '    s = B64.sub(b64_sub, s)' '    s = s'
m "redact: any long word"              $L '    if re.search(r"[A-Z]", s) and re.search(r"[a-z]", s) and re.search(r"[0-9]", s):' '    if True:'
# the encoder: shape
m "home path kept"                     $L '    s = HOME.sub("~", s)' '    s = s'
m "CR not a line break"                $L '    s = raw.replace("\r\n", "\n").replace("\r", "\n")' '    s = raw'
m "tab not a space"                    $L '    s = s.replace("\t", " ")' '    s = s'
m "control characters raw"             $L '    s = re.sub(r"[\x00-\x1f\x7f]", lambda m: control(m.group(0)), s)' '    s = s'
m "mark words not escaped"             $L '    s = MARKWORD.sub(lambda m: m.group(1) + "\\:", s)' '    s = s'
m "pipes not escaped"                  $L '    s = PIPE_RUN.sub(lambda m: "\\" * (2 * len(m.group(1)) + 1) + "|", s)' '    s = s'
m "a pipe after a backslash left even"  $L '"\\" * (2 * len(m.group(1)) + 1)' '"\\" * (len(m.group(1)) + 1)'
m "line breaks not encoded"            $L '    s = s.replace("\n", "⏎")' '    s = s'
m "no length cap"                      $L '    if len(s) > CAP:' '    if False:'
m "no cut mark"                        $L '        s = s[:CAP] + "…[cut: %d more characters]" % (len(s) - CAP)' '        s = s[:CAP]'
m "trailing line breaks kept"          $L '    s = s.strip(" \n")' '    s = s.strip(" ")'
m "an empty command taken"             $L '    if not s:' '    if False:'
m "a symlinked command file read"      $L '        if os.path.islink(p) or not os.path.isfile(p):' '        if not os.path.isfile(p):'
m "no size limit on the file"          $L '    if len(raw) > MAX_BYTES:' '    if False:'
echo "perturb-friction-row-cmd: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
