#!/usr/bin/env bash
# perturb-public-request.sh: tests/test-public-request.sh must go red for each rule of scripts/public-request.sh (Flow 211f496b).
# One mutation per rule on a COPY of the script; by hand, not under run.sh.
set -u
R=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
mk(){ rm -rf "$T/r"; mkdir -p "$T/r/scripts" "$T/r/tests"; cp "$R/scripts/public-request.sh" "$T/r/scripts/"; cp "$R/tests/test-public-request.sh" "$T/r/tests/"; }
mut(){ # name, old text, new text: applied exactly once, or the mutant is reported NOT APPLIED
  mk
  python3 -I -c 'import sys; p, a, b = sys.argv[1:]; s = open(p).read(); sys.exit(3) if s.count(a) != 1 else open(p, "w").write(s.replace(a, b, 1))' \
    "$T/r/scripts/public-request.sh" "$2" "$3" || { echo "  FAIL: $1 NOT APPLIED"; bad=1; return; }
  if bash "$T/r/tests/test-public-request.sh" >/dev/null 2>&1; then echo "  FAIL: $1 survives"; bad=1; else echo "  ok: $1 is caught"; fi
}
mk; bash "$T/r/tests/test-public-request.sh" >/dev/null 2>&1 && echo "  ok: unchanged copy passes" || { echo "  FAIL: unchanged copy fails"; bad=1; }
mut "P1 proxy variables kept"          'do unset "$v"; done' 'do :; done'
mut "P2 no --noproxy"                  "--noproxy '*' --max-time" '--max-time'
mut "P3 local resolver"                '"@$resolver" "$host"' '"$host"'
mut "P4 no --resolve pin"              '--resolve "$host:443:$pin"' ''
mut "P5 100.64/10 not tailnet"         '("tailnet", "100.64.0.0/10"), ' ''
mut "P6 fd7a:115c:a1e0::/48 not tailnet" '("tailnet", "fd7a:115c:a1e0::/48"), ' ''
mut "P7 172.16/12 narrowed to /16"     '"172.16.0.0/12"' '"172.16.0.0/16"'
mut "P8 IPv4-mapped not unwrapped"     'a = a.ipv4_mapped' 'pass'
mut "P9 loopback remote not refused"   'not the public edge of $host" >&2; exit 1' 'not the public edge of $host" >&2; exit 0'
mut "P10 private answer not refused"   'no public edge to prove" >&2; exit 1; }' 'no public edge to prove" >&2; }'
mut "P11 IPv6 pin not bracketed"       'pin="[$addr]"' 'pin="$addr"'
mut "P12 CNAME line taken as address"  '[[ $l =~ ^[0-9]+(\.[0-9]+){3}$ ]]' 'true'
mut "P13 a private resolver allowed"   'not a public resolver" >&2; exit 2; }' 'not a public resolver" >&2; }'
mut "P14 ULA not private"              '("private", "fc00::/7"), ' ''
mut "P15 link-local v4 allowed"        '("link-local", "169.254.0.0/16"), ' ''
mut "P16 header value in argv"         'args+=(-H "@$hfile")' 'args+=(-H "$(cat "$hfile")")'
mut "P19 the helper echoes the header file" '[ -n "$hfile" ] && args+=(-H "@$hfile")' '[ -n "$hfile" ] && args+=(-H "@$hfile") && cat "$hfile" >&2'
mut "P17 method not passed"            '--resolve "$host:443:$pin" -X "$method")' '--resolve "$host:443:$pin")'
mut "P18 first line not cut"           'head -n 1 "$body" |' 'cat "$body" |'
echo "perturb-public-request: $([ "$bad" = 0 ] && echo ALL CAUGHT || echo FAIL)"
exit "$bad"
