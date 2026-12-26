#!/usr/bin/env bash
# test-public-request.sh: scripts/public-request.sh proves a request reached the PUBLIC edge, not a local proxy (Flow 211f496b,
# friction row 2026-12-02 20:3x: a plain curl on familiar went through the teamclaude forwarder's HTTPS_PROXY and reported
# remote=127.0.0.1 with http 200). Hermetic: `dig` and `curl` are PATH stubs; nothing reaches the network.
#   pins: every proxy variable cleared (upper and lower case) and --noproxy '*'; the address comes from a PUBLIC resolver (@1.1.1.1
#   by default) and is pinned with --resolve (IPv6 bracketed); http_code, remote_ip, time_total printed; a remote_ip that is
#   loopback, link-local, tailnet (100.64.0.0/10, fd7a:115c:a1e0::/48), RFC1918, ULA or unspecified is refused (exit 1, said);
#   a resolved answer that is itself not public is refused before any request; no answer (3); no connection (4); usage (2);
#   line 11's real request: --header-file F goes to curl as -H @F (the value never in argv), --method, --first-line (one line only).
#   negative controls: 172.32.0.1, 100.128.0.1, 192.169.0.1 and 2606:4700::1 are public and pass.
set -u
S=$(cd "$(dirname "$0")/.." && pwd)/scripts/public-request.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/dig" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB_DIR/dig.args"
case " $* " in
  *" AAAA "*) printf '%b' "${STUB_AAAA-}" ;;
  *) printf '%b' "${STUB_A-}" ;;
esac
EOF
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" > "$STUB_DIR/curl.args"
env | grep -i '_proxy=' > "$STUB_DIR/curl.env"
[ -n "${STUB_CURL_RC-}" ] && exit "$STUB_CURL_RC"
prev=""; for a in "$@"; do [ "$prev" = -o ] && [ "$a" != /dev/null ] && printf '%b' "${STUB_BODY-}" > "$a"; prev=$a; done
printf '%s %s %s' "${STUB_CODE-200}" "${STUB_REMOTE-}" "${STUB_TIME-0.123}"
EOF
chmod +x "$T/bin/dig" "$T/bin/curl"
f=0; n=0
ok(){ n=$((n+1)); echo "  ok: $1"; }; bad(){ n=$((n+1)); echo "  FAIL: $1"; f=1; }
run(){ # host [path]; env STUB_* set by the caller. Leaves rc in $rc, output in $out
  rm -f "$T/curl.args" "$T/curl.env" "$T/dig.args"
  out=$(STUB_DIR=$T PATH="$T/bin:$PATH" bash "$S" "$@" 2>&1); rc=$?
}
want(){ # name, wanted rc, [ERE the output must hold]
  if [ "$rc" = "$2" ] && { [ -z "${3-}" ] || grep -qE -- "$3" <<<"$out"; }; then ok "$1 (rc $rc)"; else bad "$1 (rc $rc, wanted $2${3:+, /$3/}): $out"; fi
}

# --- a public edge passes, and the three fields are printed
STUB_A='52.8.206.22\n' STUB_REMOTE=52.8.206.22 run sign.example.org
want "public IPv4 edge" 0 '^http_code=200 remote_ip=52\.8\.206\.22 time_total=0\.123'
grep -qx -- '--noproxy' "$T/curl.args" && grep -qx -- '\*' "$T/curl.args" && ok "--noproxy '*' passed to curl" || bad "--noproxy '*' missing"
grep -qx -- 'sign.example.org:443:52.8.206.22' "$T/curl.args" && ok "--resolve pins the public answer" || bad "no --resolve pin: $(tr '\n' ' ' < "$T/curl.args")"
grep -qx -- 'https://sign.example.org/' "$T/curl.args" && ok "default path /" || bad "default path"
grep -q '@1\.1\.1\.1' "$T/dig.args" && ok "dig asks a public resolver (@1.1.1.1)" || bad "dig resolver: $(cat "$T/dig.args")"

# --- every proxy variable is cleared before curl runs
HTTPS_PROXY=http://127.0.0.1:3456 https_proxy=http://127.0.0.1:3456 HTTP_PROXY=http://127.0.0.1:3456 http_proxy=http://127.0.0.1:3456 \
ALL_PROXY=socks5://127.0.0.1:1 all_proxy=socks5://127.0.0.1:1 NO_PROXY=x no_proxy=x FTP_PROXY=x ftp_proxy=x \
  STUB_A='52.8.206.22\n' STUB_REMOTE=52.8.206.22 run sign.example.org /status.php
want "proxy env set: still a public edge" 0 'remote_ip=52\.8\.206\.22'
[ ! -s "$T/curl.env" ] && ok "no *_proxy variable reaches curl" || bad "proxy env leaked: $(tr '\n' ' ' < "$T/curl.env")"
grep -qx -- 'https://sign.example.org/status.php' "$T/curl.args" && ok "path passed" || bad "path not passed"

# --- the friction row's own case: the proxy answers, remote_ip is loopback
STUB_A='52.8.206.22\n' STUB_REMOTE=127.0.0.1 run sign.example.org
want "remote 127.0.0.1 refused" 1 'REFUSED.*127\.0\.0\.1.*loopback'
for r in "::1 loopback" "169.254.10.1 link-local" "fe80::1 link-local" "100.100.1.2 tailnet" "100.64.0.1 tailnet" "100.127.255.254 tailnet" \
         "fd7a:115c:a1e0::5 tailnet" "10.20.30.40 private" "172.16.0.1 private" "172.31.255.1 private" "192.168.1.1 private" \
         "fd12:3456::1 private" "0.0.0.0 unspecified" "::ffff:127.0.0.1 loopback"; do
  ip=${r% *}; kind=${r#* }
  STUB_A='52.8.206.22\n' STUB_REMOTE=$ip run sign.example.org
  want "remote $ip refused as $kind" 1 "REFUSED.*$kind"
done
# --- negative controls: public addresses next to the refused ranges pass
for ip in 172.32.0.1 100.128.0.1 192.169.0.1 11.0.0.1 2606:4700::1; do
  STUB_A='52.8.206.22\n' STUB_REMOTE=$ip run sign.example.org
  want "remote $ip (public) passes" 0 "remote_ip=$ip"
done

# --- resolution: a CNAME chain is followed to the address; IPv6 only; -6; no answer; a private public-DNS answer
STUB_A='edge.example.net.\n52.8.206.22\n' STUB_REMOTE=52.8.206.22 run www.example.org
want "CNAME then A: the address is pinned" 0 && grep -qx 'www.example.org:443:52.8.206.22' "$T/curl.args" && ok "pin skips the CNAME line" || bad "pin with CNAME: $(tr '\n' ' ' < "$T/curl.args")"
STUB_A='' STUB_AAAA='2606:4700::6810:84e5\n' STUB_REMOTE=2606:4700::6810:84e5 run v6.example.org
want "no A, an AAAA: IPv6 used" 0 && grep -qx 'v6.example.org:443:\[2606:4700::6810:84e5\]' "$T/curl.args" && ok "IPv6 pin bracketed" || bad "IPv6 pin: $(tr '\n' ' ' < "$T/curl.args")"
STUB_A='52.8.206.22\n' STUB_AAAA='2606:4700::1\n' STUB_REMOTE=2606:4700::1 run -6 both.example.org
want "-6 takes the AAAA" 0 && grep -qx 'both.example.org:443:\[2606:4700::1\]' "$T/curl.args" && ok "-6 pin" || bad "-6 pin"
STUB_A='' STUB_AAAA='' run gone.example.org
want "no public answer" 3 'no public A/AAAA'
[ ! -e "$T/curl.args" ] && ok "no request without an answer" || bad "curl ran without an answer"
STUB_A='10.20.30.1\n' STUB_REMOTE=10.20.30.1 run split.example.org
want "public DNS answers a private address" 1 'REFUSED.*resolves.*10\.20\.30\.1'
[ ! -e "$T/curl.args" ] && ok "no request to a private answer" || bad "curl ran on a private answer"
PUBLIC_REQUEST_RESOLVER=9.9.9.9 STUB_A='52.8.206.22\n' STUB_REMOTE=52.8.206.22 run sign.example.org
grep -q '@9\.9\.9\.9' "$T/dig.args" && ok "PUBLIC_REQUEST_RESOLVER picks the resolver" || bad "resolver override"
PUBLIC_REQUEST_RESOLVER=10.20.30.1 STUB_A='52.8.206.22\n' run sign.example.org
want "a private resolver is refused" 2 'resolver'

# --- line 11's real request: the auth header from a file (never argv), a method, the answer's first line
printf 'Authorization: Bearer stub-not-a-secret\n' > "$T/h"
STUB_A='52.8.206.22\n' STUB_REMOTE=52.8.206.22 run --header-file "$T/h" --method POST --first-line api.example.org /api/v1/x
want "header file, method, first line" 0 'method=POST'
grep -qx -- "@$T/h" "$T/curl.args" && ok "header passed as -H @file" || bad "header file not passed"
! grep -q 'stub-not-a-secret' "$T/curl.args" && ok "the header value is not in argv" || bad "header value in argv"
grep -qx -- 'POST' "$T/curl.args" && ok "-X POST passed" || bad "method not passed"
! grep -q 'stub-not-a-secret' <<<"$out" && ok "the header value is not in the helper's stdout or stderr" || bad "header value echoed: $out"
# under bash -x every command the helper runs is traced to stderr: the trace names the file (@F), never its contents
xout=$(STUB_DIR=$T STUB_A='52.8.206.22\n' STUB_REMOTE=52.8.206.22 PATH="$T/bin:$PATH" bash -x "$S" --header-file "$T/h" api.example.org /api 2>&1); xrc=$?
[ "$xrc" = 0 ] && grep -q -- "@$T/h" <<<"$xout" && ok "bash -x trace ran and shows the file name (control)" || bad "bash -x control: rc $xrc"
! grep -q 'stub-not-a-secret' <<<"$xout" && ok "the header value is not in the bash -x trace" || bad "header value in the bash -x trace"
STUB_A='52.8.206.22\n' STUB_REMOTE=52.8.206.22 STUB_BODY='{"error":"wrong token"}\nsecond line\n' run --first-line api.example.org /api
want "--first-line prints the answer's first line only" 0 '^first_line=\{"error":"wrong token"\}$'
grep -q 'second line' <<<"$out" && bad "second line printed" || ok "only the first line"
run --header-file "$T/missing" api.example.org; want "an unreadable header file" 2 'header file'
run --method 'GET /x' api.example.org; want "a method that is not a word" 2 'method'
run --bogus api.example.org; want "an unknown option" 2 'usage'

# --- no connection; usage
STUB_A='52.8.206.22\n' STUB_CURL_RC=7 run sign.example.org
want "curl cannot connect" 4 'no response'
run; want "no host" 2 'usage'
run https://sign.example.org/; want "a URL instead of a host" 2 'host name'
run 'sign.example.org/x'; want "a host with a slash" 2 'host name'
run sign.example.org status.php; want "a path without a leading /" 2 'path'

echo "public-request: $n checks, $([ "$f" = 0 ] && echo PASS || echo FAIL)"
exit "$f"
