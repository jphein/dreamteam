#!/usr/bin/env bash
# dreamteam tests — the lane-tools gate: scripts/lane-tools-gate (the forced command of one restricted ssh key on the lead
# host), scripts/lane-tools-wrapper (gh / gmail-fetch / plan-chat on a lane host) and scripts/claude-pin.sh.
#
# Pins: (1) one allowed call per tool reaches a stub tool, argv byte-identical (shell metacharacters, quotes, a newline,
# unicode, an empty item), stdin passed through, the tool's exit code returned. (2) refused: every verb outside the
# per-tool allowlist (gh auth token above all), an unknown tool, every bad wire format, a bad --as, every file-argument
# form (gh -F k=@path, --input path, --hostname; gmail-fetch --attach, --body, --body-file, --file, --from, --out), a
# tools.conf with no entry or a relative path (never a PATH lookup). Each refusal: exit 126, one stderr line, tool not
# run. (3) the log: one JSON line per call, allowed and refused, written before the tool runs; dir 0700, file 0600; an
# item over 2000 chars is cut; a log that cannot be written refuses the call. (4) --as WHO is required and
# sets ASK_WHO, GMAIL_FETCH_WHO and GH_PACED_WHO for the tool; the forced command's own --key LABEL (from the
# authorized_keys line) is required too; every log line names both (who caller-claimed, key key-bound). (5) the wrapper: a round trip through an ssh stub that sets SSH_ORIGINAL_COMMAND and runs
# the gate; the key, BatchMode and IdentitiesOnly options; the first who variable set travels as --as; the file-argument
# forms refused locally before any ssh. (6) claude-pin.sh: the version comes from the lead's claude symlink; a live
# claude on the target refuses; --dry-run changes nothing; a run copies, links and reads the version back.
#
# Hermetic: a private HOME under a mktemp dir; stub tools, stub ssh/scp/pgrep on a private PATH; the "remote" of
# claude-pin is a second directory. Nothing reaches a network or a real tool.
# tests/perturb-lane-tools-gate.sh runs this suite against mutants and expects each red.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/scripts/lane-tools-gate"; WRAP="$ROOT/scripts/lane-tools-wrapper"; PIN="$ROOT/scripts/claude-pin.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | head -5 | sed 's/^/       /'; }
t() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n" "rc=$RC err=$(head -c 300 "$TMP/err" 2>/dev/null)"; fi; }

unset ASK_WHO GMAIL_FETCH_WHO GH_PACED_WHO SSH_ORIGINAL_COMMAND
# the gate refuses a start-up variable in its own environment (r2 finding 1): a host that sets one (PYTHONUNBUFFERED, an
# LD_LIBRARY_PATH) must not turn every case red, so the suite clears them; the start-up cases set each on purpose
for v in $(compgen -e); do case "$v" in LD_*|PYTHON*|MALLOC_*|BASH_ENV|ENV|SHELLOPTS|BASHOPTS|GCONV_PATH|GLIBC_TUNABLES|LOCPATH|NLSPATH) unset "$v" ;; esac; done
for f in $(declare -F -x | cut -d" " -f3); do export -fn "$f"; done
export HOME="$TMP/home"; mkdir -p "$HOME/.config/lane-tools"
# the gate starts a tool with an environment it builds (xreview r1 of 536, finding 3): HOME is the trusted home (the
# forced command's --home here, the account's home in production), so the stub records under it, and its exit code
# comes from a file there, not from the caller's environment
export STUB_REC="$HOME/rec"
LOG="$HOME/.local/state/lane-tools-gate/calls.log"

# the stub tool: argv (NUL-separated), the three who variables, stdin, the environment it got; prints one line; exits
# with the number in $HOME/stub_rc (0 when absent)
mkdir -p "$TMP/tools"
cat > "$TMP/tools/stub" <<'EOF'
#!/usr/bin/env bash
R="$HOME/rec"; mkdir -p "$R"
printf '%s\0' "$@" > "$R/argv"
printf '%s\n' "${ASK_WHO-<unset>}" "${GMAIL_FETCH_WHO-<unset>}" "${GH_PACED_WHO-<unset>}" > "$R/env"
env -0 > "$R/fullenv"
cat > "$R/stdin"
echo "stub-out $(basename "$0")"
exit "$(cat "$HOME/stub_rc" 2>/dev/null || echo 0)"
EOF
for n in gh gmail-fetch plan-chat; do cp "$TMP/tools/stub" "$TMP/tools/$n"; chmod +x "$TMP/tools/$n"; done
CONF="$HOME/.config/lane-tools/tools.conf"
conf_all() { printf '# tool=absolute path\ngh=%s\ngmail-fetch=%s\nplan-chat=%s\n' "$TMP/tools/gh" "$TMP/tools/gmail-fetch" "$TMP/tools/plan-chat" > "$CONF"; }
conf_all

enc() { printf '%s' "$1" | base64 -w0 | tr '+/' '-_'; }
wire() { local w="v1" a; for a in "$@"; do w="$w $(enc "$a")"; done; printf '%s' "$w"; }
RC=0
KEYARGS=(--key lane-k1 --home "$HOME")   # the forced command's own arguments, as the authorized_keys line sets them
graw() {  # graw <SSH_ORIGINAL_COMMAND>: run the gate as sshd would, stdin from $IN, exit code for the stub from $STUB_RC
  rm -rf "$STUB_REC"; if [ -n "${STUB_RC:-}" ]; then echo "$STUB_RC" > "$HOME/stub_rc"; else rm -f "$HOME/stub_rc"; fi
  SSH_ORIGINAL_COMMAND="$1" SSH_CONNECTION="192.0.2.7 50000 192.0.2.1 22" timeout 30 "$GATE" "${KEYARGS[@]}" < "${IN:-/dev/null}" > "$TMP/out" 2> "$TMP/err"; RC=$?
}
gate() {  # a call; --as lane-t leads unless the call brings its own --as or NOAS=1
  if [ "${1:-}" = --as ] || [ -n "${NOAS:-}" ]; then graw "$(wire "$@")"; else graw "$(wire --as lane-t "$@")"; fi
}
ran() { [ -f "$STUB_REC/argv" ]; }
argv_is() { cmp -s <(printf '%s\0' "$@") "$STUB_REC/argv"; }
refused() { [ "$RC" = 126 ] && ! ran && [ "$(wc -l < "$TMP/err")" = 1 ]; }
refused_for() { [ "$RC" = 126 ] && ! ran && grep -qF -- "$1" "$TMP/err"; }
lastlog() { tail -n 1 "$LOG"; }

# ── 1. allowed calls
gate gh api repos/o/r/pulls
t "gh api: runs, exit 0" bash -c '[ "$0" = 0 ]' "$RC"
t "gh api: argv reaches the tool" argv_is api repos/o/r/pulls
t "gh api: the tool's stdout comes back" grep -qx 'stub-out gh' "$TMP/out"
gate gmail-fetch search 'from:a@example.com newer_than:2d'
t "gmail-fetch search runs" argv_is search 'from:a@example.com newer_than:2d'
for v in thread attachments draft-info drafts draft draft-update; do gate gmail-fetch "$v" x; t "gmail-fetch $v runs" argv_is "$v" x; done
for v in inbox show reply say prep typing question answered withdraw asked outcome asked-list status; do gate plan-chat "$v"; t "plan-chat $v runs" argv_is "$v"; done
INJ=('; id' '$(id)' '`id`' "\"q'uote" $'two\nlines' 'héllo ✓ ünïcode' '' '-' '--as' '|cat /etc/passwd' '&& rm -rf ~')
gate plan-chat say "${INJ[@]}"
t "injection strings arrive byte-identical" argv_is say "${INJ[@]}"
# gh api: the exact flag forms the gate parses (xreview r1 of 536, findings 1-2); each runs, argv unchanged
GHOK=('-X PATCH repos/o/r/issues/1' '--method=POST repos/o/r/issues' '/repos/o/r/pulls' 'graphql -f query=x'
      'repos/o/r/pulls?state=open&per_page=100' '--paginate repos/o/r/pulls' '-i user' '--include user' '--silent user'
      '--jq .x user' '-q .[0] user' '--template {{.x}} user' '-t {{.x}} user' '--raw-field=k=v user' '--field=k=1 user'
      '-H Accept:application/vnd.github+json user' '--header=X-GitHub-Api-Version:2022-11-28 user' '-F n=@- user')
for a in "${GHOK[@]}"; do
  read -ra A <<< "$a"; gate gh api "${A[@]}"; t "gh api $a: runs" argv_is api "${A[@]}"
done
printf 'line one\nline two\n' > "$TMP/body"
IN="$TMP/body" gate gmail-fetch draft-create --to a@example.com --subject s
t "gmail-fetch draft-create: the body comes on stdin" cmp -s "$TMP/body" "$STUB_REC/stdin"
IN="$TMP/body" gate gh api repos/o/r/issues -F body=@- -f title=@literal
t "gh -F body=@- and -f k=@x pass" argv_is api repos/o/r/issues -F body=@- -f title=@literal
t "gh -F body=@-: stdin reaches the tool" cmp -s "$TMP/body" "$STUB_REC/stdin"
IN="$TMP/body" gate gh api graphql --input -
t "gh --input - passes" argv_is api graphql --input -
STUB_RC=7 gate plan-chat status
t "the tool's exit code comes back" bash -c '[ "$0" = 7 ]' "$RC"
NOAS=1 gate gh api user;         t "no --as: refused" refused
gate --as lane-a1 gh api user
t "--as sets ASK_WHO, GMAIL_FETCH_WHO, GH_PACED_WHO" bash -c '[ "$(cat "$0")" = "$(printf "lane-a1\nlane-a1\nlane-a1")" ]' "$STUB_REC/env"
t "--as is not passed to the tool" argv_is api user

# ── 2. refusals
gate gh auth token;               t "gh auth token: refused" refused
gate gh auth status;              t "gh auth status: refused" refused
for v in repo pr secret config extension alias ''; do gate gh "$v" x; t "gh '$v': refused" refused; done
gate gh --hostname h api user;    t "gh global flag first: refused" refused
for v in label trash-draft attachment-save consent draft-attach draft-detach draft-restore send nope; do gate gmail-fetch "$v" x; t "gmail-fetch $v: refused" refused; done
for v in invite devices revoke delivery target bridge watch redact nope; do gate plan-chat "$v" x; t "plan-chat $v: refused" refused; done
for tl in bash sh /usr/bin/gh ./gh gh2 GH ssh python3 ''; do gate "$tl" api x; t "tool '$tl': refused" refused; done
gate gh;                          t "tool with no verb: refused" refused
# file arguments: a path means nothing on the lead host, or leaks a file there
for a in '-F body=@/etc/passwd' '-Fbody=@/etc/passwd' '--field body=@x' '--field=body=@x' '-F a=b -F c=@f' '--input f' '--input=f' '--hostname h' '--hostname=h'; do
  read -ra A <<< "$a"; gate gh api x "${A[@]}"; t "gh api $a: refused" refused
done
for a in '--attach f' '--attach=f' '--body x' '--body=x' '--body-file f' '--body-file=f' '--file f' '--from f' '--out f' '--out=f'; do
  read -ra A <<< "$a"; gate gmail-fetch draft-create "${A[@]}"; t "gmail-fetch draft-create $a: refused" refused
done
# gh flag forms pflag reads differently from a split on "=" (r1 finding 1), and destinations, caches and flags outside the
# list (finding 2): every one refused
for a in '-F=body=@/etc/passwd' '-iFbody=@/etc/passwd' '-iF body=@/etc/passwd' '-F' '--field' '--input' '--input -x' \
         '--cache 1h' '--cache=1h' '--verbose' '-p x' '--preview=x' '--hostname=h' '-- x' '-X TRACE' '-XGET' '-X=GET' \
         '-H Host:evil.example' '--header=Authorization:token' '-f novalue' '-F =v' 'x y' 'http://127.0.0.1:8080/private' \
         'https://api.github.com/user' '//evil.example/x' 'repos//x' '../x' 'Repos/x' 'repos/o/r#frag'; do
  read -ra A <<< "$a"; gate gh api "${A[@]}"; t "gh api $a: refused" refused
done
gate gh api;                      t "gh api with no endpoint: refused" refused
# xreview r2 of 536, finding 2: a dot segment, plain or percent-encoded, is refused; an encoded slash inside a segment runs
for a in 'repos/o/r/../x' 'repos/o/r/./x' 'repos/o/r/%2e%2e/x' 'repos/o/r/%2E%2e/x' 'repos/o/r/a%2F..%2Fb' 'repos/o/r/..'; do
  gate gh api "$a"; t "gh api $a (a dot segment): refused" refused
done
gate gh api 'repos/o/r/git/ref/heads/feat%2Fx'; t "gh api with an encoded slash in a segment: runs" argv_is api 'repos/o/r/git/ref/heads/feat%2Fx'
gate gh api user -H $'Accept: x\r\nHost: evil'; t "gh api: a header with a line break: refused" refused
# gmail-fetch's argparse takes an unambiguous prefix (--att = --attach): every prefix of a refused flag is refused too
for a in '--att f' '--atta=f' '--bod x' '--body-f f' '--fil f' '--fr f' '--ou f' '--o=f'; do
  read -ra A <<< "$a"; gate gmail-fetch draft-create "${A[@]}"; t "gmail-fetch draft-create $a (a prefix): refused" refused
done
gate gmail-fetch draft-create --subject s --to a@example.com; t "gmail-fetch draft-create --subject --to: runs" argv_is draft-create --subject s --to a@example.com
# xreview r2 of 536, finding 3: the installed gmail-fetch defines no short option but -h; every short option is refused,
# classified as argparse does (one dash, then not a dash, and no space)
for a in '-o f' '-a f' '-h' '-bx'; do
  read -ra A <<< "$a"; gate gmail-fetch draft-create --subject s --to a@example.com "${A[@]}"; t "gmail-fetch draft-create $a (a short option): refused" refused
done
gate gmail-fetch search '-in:spam from:a@example.com'; t "gmail-fetch search: a query starting with - and holding a space runs" argv_is search '-in:spam from:a@example.com'
# --as
for w in Bad -x 'a b' a/b 'x;y' '' "$(printf 'a%.0s' $(seq 33))" 'é'; do gate --as "$w" gh api user; t "--as '${w:0:12}': refused" refused; done
gate --as;                        t "--as with nothing after it: refused" refused
gate --as lane-a gh;              t "--as then a tool with no verb: refused" refused
# wire formats
unset SSH_ORIGINAL_COMMAND; rm -rf "$STUB_REC"; "$GATE" "${KEYARGS[@]}" < /dev/null > "$TMP/out" 2> "$TMP/err"; RC=$?
t "no SSH_ORIGINAL_COMMAND (with a valid --key): refused for that" bash -c '[ "$0" = 126 ] && grep -q SSH_ORIGINAL_COMMAND "$1"' "$RC" "$TMP/err"
# every case below is a valid call (--as lane-t gh api …) but for its one wire flaw, and its refusal must not be the
# --as one: since --as became required, a case without it was refused for that reason and proved nothing about the wire
P="$(enc --as) $(enc lane-t)"; WA="$(enc gh) $(enc api)"
wire_refused() { refused && ! grep -q -- '--as' "$TMP/err"; }
graw "v1 $P $WA $(enc x)"; t "wire control: the same call, well formed, runs" bash -c '[ "$0" = 0 ]' "$RC"
for w in '' 'v1' "v2 $P $WA $(enc x)" "V1 $P $WA $(enc x)" 'gh api user' "v1 $P $WA !!" "v1 $P $WA Zm9v=x" "v1$(printf '\t')$P $WA" \
         " v1 $P $WA $(enc x)" "v1 $P $WA $(printf 'a\0b' | base64 -w0 | tr '+/' '-_')" "v1 $P $WA $(printf '\377' | base64 -w0 | tr '+/' '-_')" \
         "v1 $P $(printf '%s' gh | base64 -w0 | tr -d =) $(enc api)" "v1 $P $WA YX+p"; do
  graw "$w"; t "wire '${w:0:24}…${w: -12}': refused for the wire, not for --as" wire_refused
done
# --key: the forced command's label, set in authorized_keys
for k in '' '--key' '--key Bad' '--key a/b' '--key lane-k1 extra' '--other x' '--key '"$(printf 'k%.0s' $(seq 33))"; do
  read -ra KEYARGS <<< "$k"; KEYARGS+=(--home "$HOME"); gate gh api user; t "forced command args '${k:0:20}': refused" refused
done
for h in 'tmp/rel' "$TMP/missing-dir"; do
  KEYARGS=(--key lane-k1 --home "$h"); gate gh api user; t "forced command --home '${h: -12}' (not an absolute dir): refused" refused
done
KEYARGS=(--key lane-k1 --home "$HOME")
# the tool's environment is built, never inherited (r1 finding 3): a caller-side HOME, GH_HOST, token or config dir does
# not reach it, and the gate's own config and log stay under the trusted home
HOME=/nonexistent GH_HOST=evil.example GH_TOKEN=caller-tok GH_CONFIG_DIR=/x XDG_CONFIG_HOME=/x gate gh api user   # LD_PRELOAD: refused at start since r2, see the start-up variable cases
t "env: a caller HOME does not move the gate's config (the call runs)" bash -c '[ "$0" = 0 ]' "$RC"
t "env: HOME is the trusted home; GH_HOST, GH_TOKEN, GH_CONFIG_DIR, XDG_CONFIG_HOME, LD_PRELOAD, SSH_ORIGINAL_COMMAND unset" \
  bash -c 'e=$(tr "\0" "\n" < "$0"); grep -qx "HOME=$1" <<< "$e" && ! grep -qE "^(GH_HOST|GH_TOKEN|GH_CONFIG_DIR|XDG_CONFIG_HOME|LD_PRELOAD|SSH_ORIGINAL_COMMAND|SSH_CONNECTION)=" <<< "$e"' "$STUB_REC/fullenv" "$HOME"
t "env: PATH is the fixed list" bash -c 'tr "\0" "\n" < "$0" | grep -qx "PATH=$1/.local/bin:/usr/local/bin:/usr/bin:/bin"' "$STUB_REC/fullenv" "$HOME"
# xreview r2 of 536, finding 1: a variable that changes how a program STARTS (the loader, libc, Python, a shell) must never
# reach the gate. The fix is sshd's (AcceptEnv, PermitUserEnvironment no: a provisioning check); the gate refuses when it
# sees one, and runs as python3 -I, so no PYTHON* variable changes what it imports before that check
genv() {  # genv NAME=VALUE: a valid call with one extra variable in the gate's own environment
  rm -rf "$STUB_REC"; rm -f "$HOME/stub_rc"
  SSH_ORIGINAL_COMMAND="$(wire --as lane-t gh api user)" SSH_CONNECTION="192.0.2.7 50000 192.0.2.1 22" \
    env "$1" timeout 30 "$GATE" "${KEYARGS[@]}" < /dev/null > "$TMP/out" 2> "$TMP/err"; RC=$?
}
for v in LD_PRELOAD=/nonexistent.so LD_LIBRARY_PATH=/nonexistent LD_AUDIT=/nonexistent.so PYTHONPATH=/nonexistent \
         PYTHONHOME=/nonexistent PYTHONSTARTUP=/nonexistent BASH_ENV=/nonexistent ENV=/nonexistent SHELLOPTS=xtrace \
         'BASH_FUNC_x%%=() { :; }' GCONV_PATH=/nonexistent GLIBC_TUNABLES=glibc.malloc.check=3 MALLOC_TRACE=/nonexistent \
         LOCPATH=/nonexistent NLSPATH=/nonexistent HOSTALIASES=/nonexistent LC_ALL=/nonexistent LANG=../x; do
  genv "$v"; t "a start-up variable in the gate's environment (${v%%=*}): refused, named" refused_for "${v%%=*}"
done
genv LC_ALL=C.UTF-8; t "a plain locale value (LC_ALL=C.UTF-8, as sshd's AcceptEnv passes): runs" ran
genv COLORTERM=truecolor; t "COLORTERM (sshd's default AcceptEnv): runs" ran
mkdir -p "$TMP/pyinj"; printf 'open("%s/pyinj/ran", "w").close()\n' "$TMP" > "$TMP/pyinj/sitecustomize.py"
genv PYTHONPATH="$TMP/pyinj"
t "python3 -I: a sitecustomize on PYTHONPATH never runs, and the call is refused" bash -c '[ "$0" = 126 ] && [ ! -e "$1" ]' "$RC" "$TMP/pyinj/ran"
# tools.conf
printf 'gmail-fetch=%s\n' "$TMP/tools/gmail-fetch" > "$CONF"
mkdir -p "$TMP/onpath"; cp "$TMP/tools/stub" "$TMP/onpath/gh"; chmod +x "$TMP/onpath/gh"
PATH="$TMP/onpath:$PATH" gate gh api user; t "tools.conf without the tool: refused, never a PATH lookup" refused
printf 'gh=tools/gh\n' > "$CONF"; gate gh api user; t "tools.conf with a relative path: refused" refused
printf 'gh=%s\n' "$TMP/tools/missing" > "$CONF"; gate gh api user; t "tools.conf path that is missing: refused" refused
printf '#!/bin/sh\n' > "$TMP/tools/noexec"; chmod 644 "$TMP/tools/noexec"
printf 'gh=%s\n' "$TMP/tools/noexec" > "$CONF"; gate gh api user; t "tools.conf path to an existing file that is not executable: refused" refused
printf 'gh=%s\n' "$TMP/tools" > "$CONF"; gate gh api user; t "tools.conf path to a directory: refused" refused
rm -f "$CONF"; gate gh api user; t "no tools.conf: refused" refused
conf_all

# ── 3. the log
rm -rf "$HOME/.local/state/lane-tools-gate"
gate --as lane-b gh api repos/o/r
t "log: one line for an allowed call" bash -c '[ "$(wc -l < "$0")" = 1 ]' "$LOG"
t "log: allowed, who, key, client ip, argv, time" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"allowed\" and .who == \"lane-b\" and .key == \"lane-k1\" and .client == \"192.0.2.7\" and .argv == [\"gh\",\"api\",\"repos/o/r\"] and (.time | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T\"))" >/dev/null' "$LOG"
gate gh auth token
t "log: refused calls are logged too, with a reason" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\" and (.reason | length > 0) and .argv[1] == \"auth\"" >/dev/null' "$LOG"
graw 'v9 junk'
t "log: a bad wire format is logged as refused" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\"" >/dev/null' "$LOG"
NOAS=1 gate gh api user
t "log: a call without --as is logged, who null, key set" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\" and .who == null and .key == \"lane-k1\"" >/dev/null' "$LOG"
KEYARGS=(--home "$HOME"); gate gh api user; KEYARGS=(--key lane-k1 --home "$HOME")
t "log: a forced command without --key is logged, key null" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\" and .key == null" >/dev/null' "$LOG"
# a refused call that names a valid --as keeps it (r1 finding 6): who is null only when the call had no valid --as
gate --as lane-r gh auth token
t "log: a refused verb with a valid --as is logged with that who" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\" and .who == \"lane-r\"" >/dev/null' "$LOG"
mv "$CONF" "$CONF.off"; gate --as lane-s gh api user; mv "$CONF.off" "$CONF"
t "log: a call refused for a missing tools.conf keeps its who" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\" and .who == \"lane-s\"" >/dev/null' "$LOG"
gate --as Bad gh api user
t "log: an invalid --as is logged with who null" bash -c 'tail -n1 "$0" | jq -e ".verdict == \"refused\" and .who == null" >/dev/null' "$LOG"
t "log: every line has who and key, marked caller-claimed and key-bound" bash -c 'jq -se "length > 3 and all(has(\"who\") and has(\"key\") and .trust == {\"who\": \"caller-claimed\", \"key\": \"key-bound\"})" "$0" >/dev/null' "$LOG"
t "log: dir 0700, file 0600" bash -c '[ "$(stat -c %a "$(dirname "$0")")" = 700 ] && [ "$(stat -c %a "$0")" = 600 ]' "$LOG"
gate gh api "$(printf 'x%.0s' $(seq 3000))"
t "log: an item is cut at 2000 chars" bash -c 'tail -n1 "$0" | jq -e ".argv[2] | length == 2000" >/dev/null' "$LOG"
t "log: the tool still got the whole item" bash -c '[ -s "$0" ] && tr "\0" "\n" < "$0" | sed -n 2p | awk "{exit !(length(\$0) == 3000)}"' "$STUB_REC/argv"
# the log is written BEFORE the tool runs: the stub reads the line count at its start
cat > "$TMP/tools/gh" <<'EOF'
#!/usr/bin/env bash
R="$HOME/rec"; mkdir -p "$R"; wc -l < "$HOME/.local/state/lane-tools-gate/calls.log" > "$R/lines_at_start"; printf '%s\0' "$@" > "$R/argv"
EOF
chmod +x "$TMP/tools/gh"; before=$(wc -l < "$LOG")
gate gh api user
t "log: the line is written before the tool runs" bash -c '[ "$(cat "$0")" = "$1" ]' "$STUB_REC/lines_at_start" "$((before + 1))"
cp "$TMP/tools/stub" "$TMP/tools/gh"; chmod +x "$TMP/tools/gh"
rm -f "$LOG"; mkdir -p "$LOG"
gate gh api user;                 t "log cannot be written: refused, tool not run" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"
rmdir "$LOG"
ln -s "$TMP/elsewhere.log" "$LOG"
gate gh api user;                 t "log path is a symlink: refused, nothing written there" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ] && [ ! -e "$2" ]' "$RC" "$STUB_REC" "$TMP/elsewhere.log"
rm -f "$LOG"
# a directory on the way is a symlink (r1 finding 4): every component is opened without following, so nothing lands there
mkdir -p "$TMP/elsewhere-state"; mv "$HOME/.local/state" "$HOME/.local/state.real"; ln -s "$TMP/elsewhere-state" "$HOME/.local/state"
gate gh api user
t "log: a symlinked state dir refuses, nothing written through it" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ] && [ -z "$(ls -A "$2")" ]' "$RC" "$STUB_REC" "$TMP/elsewhere-state"
rm "$HOME/.local/state"; mv "$HOME/.local/state.real" "$HOME/.local/state"
mv "$HOME/.local/state/lane-tools-gate" "$TMP/real-gate-dir"; ln -s "$TMP/elsewhere-state" "$HOME/.local/state/lane-tools-gate"
gate gh api user
t "log: a symlinked log dir refuses, nothing written through it" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ] && [ -z "$(ls -A "$2")" ]' "$RC" "$STUB_REC" "$TMP/elsewhere-state"
rm "$HOME/.local/state/lane-tools-gate"; mv "$TMP/real-gate-dir" "$HOME/.local/state/lane-tools-gate"
# a FIFO where the log is: refused at once (never a hang waiting for a reader)
mkfifo "$LOG.fifo"; mv "$LOG" "$LOG.real"; mv "$LOG.fifo" "$LOG"
gate gh api user
t "log: a FIFO in place of the log refuses at once (126, not a 124 timeout)" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"
rm -f "$LOG"; mv "$LOG.real" "$LOG"

# ── 5. the wrapper, round trip
LANE="$TMP/lane"; mkdir -p "$LANE/bin" "$TMP/sshbin"
for n in gh gmail-fetch plan-chat other; do ln -s "$WRAP" "$LANE/bin/$n"; done
printf 'HOST=lead.example\nKEY=%s\n' "$TMP/key" > "$HOME/.config/lane-tools/client.conf"
cat > "$TMP/sshbin/ssh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$TMP/sshargs"
SSH_ORIGINAL_COMMAND="\${@: -1}" SSH_CONNECTION="192.0.2.9 1 192.0.2.1 22" exec "$GATE" --key lane-k2 --home "$HOME"
EOF
chmod +x "$TMP/sshbin/ssh"
wr() {  # a wrapper call; ASK_WHO=lane-w unless a who variable is set or NOWHO=1
  local n=$1; shift; rm -rf "$STUB_REC" "$TMP/sshargs"; if [ -n "${STUB_RC:-}" ]; then echo "$STUB_RC" > "$HOME/stub_rc"; else rm -f "$HOME/stub_rc"; fi
  if [ -z "${NOWHO:-}" ] && [ -z "${ASK_WHO:-}${GH_PACED_WHO:-}${GMAIL_FETCH_WHO:-}" ]; then local ASK_WHO=lane-w; export ASK_WHO; fi
  PATH="$TMP/sshbin:$PATH" "$LANE/bin/$n" "$@" < "${IN:-/dev/null}" > "$TMP/out" 2> "$TMP/err"; RC=$?
}
wr plan-chat say "${INJ[@]}"
t "wrapper: round trip, argv byte-identical" argv_is say "${INJ[@]}"
t "wrapper: exit 0" bash -c '[ "$0" = 0 ]' "$RC"
t "wrapper: ssh gets -i KEY, BatchMode, IdentitiesOnly, the host" bash -c '[ "$(grep -A1 -x -- -i "$0" | tail -n1)" = "$1" ] && grep -qx BatchMode=yes "$0" && grep -qx IdentitiesOnly=yes "$0" && grep -qx lead.example "$0"' "$TMP/sshargs" "$TMP/key"
IN="$TMP/body" wr gmail-fetch draft-create --subject s
t "wrapper: stdin reaches the tool" cmp -s "$TMP/body" "$STUB_REC/stdin"
GH_PACED_WHO=lane-c ASK_WHO=lane-d wr gh api user
t "wrapper: the first who variable set (ASK_WHO) travels as --as" bash -c '[ "$(head -n1 "$0")" = lane-d ]' "$STUB_REC/env"
GMAIL_FETCH_WHO=lane-e wr plan-chat status
t "wrapper: GMAIL_FETCH_WHO alone travels too" bash -c '[ "$(head -n1 "$0")" = lane-e ]' "$STUB_REC/env"
STUB_RC=5 wr plan-chat inbox
t "wrapper: the tool's exit code comes back" bash -c '[ "$0" = 5 ]' "$RC"
# the wrapper only encodes; the gate alone decides file arguments (r1 finding 1: two parsers drift), so these are
# refused by the gate: exit 126, the tool never runs
wr gh api x -F body=@/etc/passwd
t "wrapper: gh -F k=@path refused by the gate, tool not run" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ] && [ -e "$2" ]' "$RC" "$STUB_REC" "$TMP/sshargs"
wr gh api x -F=body=@/etc/passwd
t "wrapper: gh -F=k=@path refused by the gate, tool not run" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"
wr gh api x --input f
t "wrapper: gh --input path refused by the gate, tool not run" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"
wr gmail-fetch draft-create --attach f
t "wrapper: gmail-fetch --attach refused by the gate, tool not run" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"
wr gmail-fetch draft-create --att=f
t "wrapper: gmail-fetch --att= (a prefix) refused by the gate, tool not run" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"
NOWHO=1 wr gh api user
t "wrapper: no who variable set: refused locally, no ssh" bash -c '[ "$0" = 126 ] && [ ! -e "$1" ] && grep -q ASK_WHO "$2"' "$RC" "$TMP/sshargs" "$TMP/err"
wr plan-chat status
t "wrapper: the call is logged with the key-bound label" bash -c 'tail -n1 "$0" | jq -e ".key == \"lane-k2\" and .who == \"lane-w\"" >/dev/null' "$LOG"
wr other x
t "wrapper: an unknown tool name refused locally, no ssh" bash -c '[ "$0" = 126 ] && [ ! -e "$1" ]' "$RC" "$TMP/sshargs"
wr gh auth token
t "wrapper: gh auth token refused (by the gate)" bash -c '[ "$0" = 126 ] && [ ! -f "$1/argv" ]' "$RC" "$STUB_REC"

# ── 6. claude-pin.sh
R="$TMP/remote"; PB="$TMP/pinbin"; mkdir -p "$R/.local/bin" "$R/.local/share/claude/versions" "$HOME/.local/bin" "$HOME/.local/share/claude/versions" "$PB"
mkver() { printf '#!/usr/bin/env bash\necho "%s (Claude Code)"\n' "$2" > "$1/.local/share/claude/versions/$2"; chmod +x "$1/.local/share/claude/versions/$2"; }
mkver "$HOME" 9.9.9; mkver "$HOME" 9.9.7; mkver "$R" 9.9.8
ln -sfn "$HOME/.local/share/claude/versions/9.9.9" "$HOME/.local/bin/claude"
ln -sfn "$R/.local/share/claude/versions/9.9.8" "$R/.local/bin/claude"
cat > "$PB/ssh" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in -o|-i|-p) shift 2 ;; -*) shift ;; *) break ;; esac; done
echo "\$1" >> "$TMP/pin-hosts"; shift; c="\$*"
# fault seams for claude-pin's failure paths (xreview r2 of 536, findings 4 and 5)
case "\$c" in *readlink*) [ "\${FAKE_READLINK_FAIL:-0}" = 1 ] && exit 255 ;; esac
case "\$c" in *mkdir*.pin.lock*) [ "\${FAKE_PIN_BETWEEN:-0}" = 1 ] && ln -sfn "$R/.local/share/claude/versions/9.9.7" "$R/.local/bin/claude" ;; esac
if [[ "\$c" == *"mv -T"* ]]; then
  n=\$(( \$(cat "$TMP/swaps" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$TMP/swaps"
  [ "\${FAKE_RESTORE_FAIL:-0}" = 1 ] && [ "\$n" -ge 2 ] && exit 1
  HOME="$R" bash -c "\$c"; r=\$?
  [ "\${FAKE_SWAP_LIE:-0}" = 1 ] && [ "\$n" = 1 ] && exit 255
  [ "\${FAKE_TERM_AFTER_SWAP:-0}" = 1 ] && [ "\$n" = 1 ] && kill -TERM "\$PPID"
  exit "\$r"
fi
HOME="$R" bash -c "\$c"
EOF
cat > "$PB/scp" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in -o|-i|-P) shift 2 ;; -*) shift ;; *) break ;; esac; done
cp "\$1" "$R/\${2#*:}"
[ "\${FAKE_CORRUPT:-0}" = 1 ] && printf x >> "$R/\${2#*:}"
exit 0
EOF
cat > "$PB/pgrep" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "-x claude" ] || exit 2
[ "${FAKE_LIVE:-0}" = 1 ]
EOF
chmod +x "$PB/ssh" "$PB/scp" "$PB/pgrep"
pin() { rm -f "$TMP/pin-hosts" "$TMP/swaps"; PATH="$PB:$PATH" bash "$PIN" "$@" > "$TMP/out" 2> "$TMP/err"; RC=$?; }
snap() { (cd "$R" && { find . -printf '%p %l\n'; find . -type f -exec sha256sum {} +; } | sort) > "$1"; }  # names, link targets and contents
snap "$TMP/r0"
FAKE_LIVE=1 pin lane.example
snap "$TMP/r1"
t "claude-pin: a live claude on the target refuses, nothing changed" bash -c '[ "$0" != 0 ] && cmp -s "$1" "$2" && grep -qi "running" "$3"' "$RC" "$TMP/r0" "$TMP/r1" "$TMP/err"
pin lane.example --dry-run
snap "$TMP/r2"
t "claude-pin --dry-run: exit 0, nothing changed" bash -c '[ "$0" = 0 ] && cmp -s "$1" "$2"' "$RC" "$TMP/r0" "$TMP/r2"
t "claude-pin --dry-run: the plan names old and new" grep -q '9\.9\.8.*9\.9\.9' "$TMP/out"
t "claude-pin: the target host comes from the argument" grep -qx 'lane.example' "$TMP/pin-hosts"
ln -sfn "$HOME/.local/share/claude/versions/9.9.7" "$HOME/.local/bin/claude"
pin lane.example --dry-run
t "claude-pin: the version is read from the lead's symlink" grep -q '9\.9\.8.*9\.9\.7' "$TMP/out"
ln -sfn "$HOME/.local/share/claude/versions/9.9.9" "$HOME/.local/bin/claude"
pin lane.example
t "claude-pin: copies the version, links it, reads it back" bash -c '[ "$0" = 0 ] && [ -x "$1/.local/share/claude/versions/9.9.9" ] && [ "$(readlink "$1/.local/bin/claude")" = "$1/.local/share/claude/versions/9.9.9" ] && grep -q "9\.9\.8.*9\.9\.9" "$2"' "$RC" "$R" "$TMP/out"
t "claude-pin: no temp file left on the target" bash -c '! ls -A "$0/.local/share/claude/versions" | grep -q "tmp"' "$R"
ln -sfn "$HOME/.local/share/claude/versions/../versions/9.9.9" "$HOME/.local/bin/claude"
mkdir -p "$HOME/.local/share/claude/odd"; printf '#!/bin/sh\n' > "$HOME/.local/share/claude/odd/x;id"; ln -sfn "$HOME/.local/share/claude/odd/x;id" "$HOME/.local/bin/claude"
pin lane.example --dry-run
t "claude-pin: a version name that is not a plain version refuses" bash -c '[ "$0" != 0 ]' "$RC"
# xreview r1 of 536, finding 5: a file already under the target's versions/<V> is trusted only when its sha256 is the
# lead's; the version read back must be <V>; a lock on the target keeps two pins apart; the version comes from where
# the lead's link RESOLVES (inside versions/), not from its last name
mkver "$HOME" 9.9.9
printf '#!/usr/bin/env bash\necho "9.9.9 (Claude Code)"\n# stale\n' > "$R/.local/share/claude/versions/9.9.9"; chmod +x "$R/.local/share/claude/versions/9.9.9"
ln -sfn "$R/.local/share/claude/versions/9.9.8" "$R/.local/bin/claude"
ln -sfn "$HOME/.local/share/claude/versions/9.9.9" "$HOME/.local/bin/claude"
pin lane.example
t "claude-pin: a stale versions/<V> on the target is replaced by the lead's bytes" bash -c '[ "$0" = 0 ] && cmp -s "$1" "$2"' "$RC" "$HOME/.local/share/claude/versions/9.9.9" "$R/.local/share/claude/versions/9.9.9"
t "claude-pin: no lock left on the target" bash -c '[ ! -e "$0/.local/share/claude/.pin.lock" ]' "$R"
mkdir "$R/.local/share/claude/.pin.lock"; ln -sfn "$R/.local/share/claude/versions/9.9.8" "$R/.local/bin/claude"; snap "$TMP/r3"
pin lane.example
snap "$TMP/r4"
t "claude-pin: a held lock on the target refuses, nothing changed" bash -c '[ "$0" != 0 ] && cmp -s "$1" "$2" && grep -qi "lock" "$3"' "$RC" "$TMP/r3" "$TMP/r4" "$TMP/err"
rmdir "$R/.local/share/claude/.pin.lock"
# a copy whose sha256 is not the lead's (a short or damaged transfer) never goes under the final name
mkver "$HOME" 9.9.4; ln -sfn "$HOME/.local/share/claude/versions/9.9.4" "$HOME/.local/bin/claude"; snap "$TMP/r5"
FAKE_CORRUPT=1 pin lane.example
snap "$TMP/r6"
t "claude-pin: a copy with another sha256 is removed, nothing linked, nothing changed" bash -c '[ "$0" = 1 ] && cmp -s "$1" "$2" && grep -q sha256 "$3"' "$RC" "$TMP/r5" "$TMP/r6" "$TMP/err"
printf '#!/usr/bin/env bash\necho "9.9.5 (Claude Code)"\n' > "$HOME/.local/share/claude/versions/9.9.6"; chmod +x "$HOME/.local/share/claude/versions/9.9.6"
ln -sfn "$HOME/.local/share/claude/versions/9.9.6" "$HOME/.local/bin/claude"
pin lane.example
t "claude-pin: a binary that reads back another version fails, the old link restored" bash -c '[ "$0" = 1 ] && [ "$(readlink "$1/.local/bin/claude")" = "$1/.local/share/claude/versions/9.9.8" ] && grep -q "9\.9\.5" "$2"' "$RC" "$R" "$TMP/err"
# xreview r2 of 536, finding 4: the link to put back is read AFTER the lock: another pin that finished between this
# pin's start and its lock (the seam relinks the target to 9.9.7 just before the lock is taken) is what gets restored
mkver "$R" 9.9.7
FAKE_PIN_BETWEEN=1 pin lane.example
t "claude-pin: the link put back is the one found under the lock (another pin's 9.9.7), not the one seen before it" \
  bash -c '[ "$0" = 1 ] && [ "$(readlink "$1/.local/bin/claude")" = "$1/.local/share/claude/versions/9.9.7" ]' "$RC" "$R"
# finding 5: a failed read of the old link is not "no link"; a swap whose report is lost, a failed restore and an
# interrupt after the swap each end with the old link back (or a plain statement that it is not)
ln -sfn "$R/.local/share/claude/versions/9.9.8" "$R/.local/bin/claude"
ln -sfn "$HOME/.local/share/claude/versions/9.9.9" "$HOME/.local/bin/claude"; snap "$TMP/r7"
FAKE_READLINK_FAIL=1 pin lane.example
snap "$TMP/r8"
t "claude-pin: the old link cannot be read (ssh fails): refused, nothing changed" bash -c '[ "$0" != 0 ] && cmp -s "$1" "$2"' "$RC" "$TMP/r7" "$TMP/r8"
FAKE_SWAP_LIE=1 pin lane.example
t "claude-pin: the swap happened but its report was lost: exit 1, the old link put back" \
  bash -c '[ "$0" = 1 ] && [ "$(readlink "$1/.local/bin/claude")" = "$1/.local/share/claude/versions/9.9.8" ]' "$RC" "$R"
FAKE_TERM_AFTER_SWAP=1 pin lane.example
t "claude-pin: TERM right after the swap: the old link put back, no lock left" \
  bash -c '[ "$0" != 0 ] && [ "$(readlink "$1/.local/bin/claude")" = "$1/.local/share/claude/versions/9.9.8" ] && [ ! -e "$1/.local/share/claude/.pin.lock" ]' "$RC" "$R"
ln -sfn "$HOME/.local/share/claude/versions/9.9.6" "$HOME/.local/bin/claude"
FAKE_RESTORE_FAIL=1 pin lane.example
t "claude-pin: a restore that fails is reported as NOT restored, never as put back" \
  bash -c '[ "$0" = 1 ] && grep -q "COULD NOT" "$1" && ! grep -qi "put back" "$1"' "$RC" "$TMP/err"
ln -sfn "$R/.local/share/claude/versions/9.9.8" "$R/.local/bin/claude"
mkdir -p "$HOME/.local/share/claude/other"; cp "$HOME/.local/share/claude/versions/9.9.9" "$HOME/.local/share/claude/other/9.9.9"
ln -sfn "$HOME/.local/share/claude/other/9.9.9" "$HOME/.local/bin/claude"
pin lane.example --dry-run
t "claude-pin: a lead link that resolves outside versions/ refuses" bash -c '[ "$0" != 0 ]' "$RC"
ln -sfn "../share/claude/versions/9.9.9" "$HOME/.local/bin/claude"
pin lane.example --dry-run
t "claude-pin: a relative lead link that resolves into versions/ works" bash -c '[ "$0" = 0 ] && grep -q "9\.9\.9" "$1"' "$RC" "$TMP/out"
rm -f "$HOME/.local/bin/claude"
pin lane.example --dry-run
t "claude-pin: no claude symlink on the lead refuses" bash -c '[ "$0" != 0 ]' "$RC"
pin
t "claude-pin: no target refuses (usage)" bash -c '[ "$0" != 0 ]' "$RC"

echo "test-lane-tools-gate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
