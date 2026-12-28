#!/usr/bin/env bash
# public-request.sh [-4|-6] [--method M] [--header-file F] [--first-line] <host> [path]: one HTTPS request that provably reached the host's PUBLIC address, for the deploy checklist's
# "a real request through the public hostname" (realmwatch docs/DEPLOY-CHECKLIST.md line 11). Flow 211f496b, friction row
# 2026-12-02 20:3x: on familiar a plain `curl https://<host>/` rides the teamclaude forwarder's HTTPS_PROXY and reports
# remote=127.0.0.1 with http 200, and the local split DNS may answer a LAN or loopback address: such a request proves the proxy or
# the LAN, not the edge.
#
# What it does:
#   - clears every proxy variable (http_proxy https_proxy all_proxy ftp_proxy no_proxy, upper and lower case) and passes
#     --noproxy '*' as well;
#   - resolves the name through a PUBLIC resolver (dig @1.1.1.1; PUBLIC_REQUEST_RESOLVER=<public IP> overrides), never the local
#     split DNS, follows a CNAME to its address, and pins that address with --resolve host:443:addr (A first, AAAA when there is
#     no A; -4 / -6 force one family);
#   - prints `http_code=N remote_ip=ADDR time_total=S resolved=ADDR resolver=IP method=M` (and `first_line=` with --first-line);
#   - line 11 wants the REAL auth header: --header-file F sends the header lines in F (curl -H @F), so the secret never rides in
#     argv; --method M for a non-GET path;
#   - REFUSES (exit 1, said on stderr) when the remote_ip curl reports, or the public answer itself, is loopback, link-local,
#     tailnet (100.64.0.0/10, fd7a:115c:a1e0::/48), RFC1918, ULA (fc00::/7) or unspecified. Any http_code counts as an edge answer
#     (a 403 from the edge is still the edge); judge it yourself.
# Exit: 0 counted · 1 refused (not the public edge) · 2 usage · 3 no public answer · 4 no response (curl failed).
set -u
for v in http_proxy https_proxy all_proxy ftp_proxy no_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY FTP_PROXY NO_PROXY; do unset "$v"; done

usage(){ echo "usage: public-request.sh [-4|-6] [--method M] [--header-file F] [--first-line] <host> [path]   (path starts with /; default /)" >&2; exit 2; }
fam=""; method=GET; hfile=""; firstline=""
while [ $# -gt 0 ]; do
  case "$1" in
    -4|-6) fam=$1; shift ;;
    --method) [ $# -ge 2 ] || usage; method=$2; shift 2 ;;
    --header-file) [ $# -ge 2 ] || usage; hfile=$2; shift 2 ;;
    --first-line) firstline=1; shift ;;
    --) shift; break ;;
    -*) usage ;;
    *) break ;;
  esac
done
[[ $method =~ ^[A-Z]+$ ]] || { echo "public-request: method '$method' is not an HTTP method" >&2; exit 2; }
# the auth header travels in a FILE (curl -H @FILE), never in argv: line 11 wants "the real auth header", secrets never in argv
if [ -n "$hfile" ] && [ ! -r "$hfile" ]; then echo "public-request: header file '$hfile' is not readable" >&2; exit 2; fi
host=${1-}; path=${2-/}
[ -n "$host" ] || usage
if ! [[ $host =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || [[ $host != *.* ]]; then
  echo "public-request: '$host' is not a host name (no scheme, no slash, no port)" >&2; exit 2
fi
[[ $path == /* ]] || { echo "public-request: path '$path' must start with /" >&2; exit 2; }
resolver=${PUBLIC_REQUEST_RESOLVER:-1.1.1.1}

# kind ADDR -> the reason ADDR is not a public address (loopback, link-local, tailnet, private, unspecified, ...), or nothing
kind(){
  python3 -I - "$1" <<'EOF'
import ipaddress, sys
try:
    a = ipaddress.ip_address(sys.argv[1])
except ValueError:
    print("not an address"); sys.exit()
if getattr(a, "ipv4_mapped", None):
    a = a.ipv4_mapped
nets = [("loopback", "127.0.0.0/8"), ("loopback", "::1/128"), ("link-local", "169.254.0.0/16"), ("link-local", "fe80::/10"),
        ("tailnet", "100.64.0.0/10"), ("tailnet", "fd7a:115c:a1e0::/48"), ("private", "10.0.0.0/8"), ("private", "172.16.0.0/12"),
        ("private", "192.168.0.0/16"), ("private", "fc00::/7"), ("unspecified", "0.0.0.0/8"), ("unspecified", "::/128"),
        ("multicast", "224.0.0.0/4"), ("multicast", "ff00::/8")]
for name, net in nets:
    n = ipaddress.ip_network(net)
    if a.version == n.version and a in n:
        print(name); sys.exit()
EOF
}

command -v dig >/dev/null || { echo "public-request: dig not found (dnsutils / bind9-dnsutils): cannot ask a public resolver" >&2; exit 3; }
r=$(kind "$resolver")
[ -z "$r" ] || { echo "public-request: resolver $resolver is $r, not a public resolver" >&2; exit 2; }

answer(){ # type -> the first address in dig's short answer (CNAME lines skipped)
  dig +short +time=3 +tries=2 "@$resolver" "$host" "$1" 2>/dev/null | while read -r l; do
    if [ "$1" = A ] && [[ $l =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then echo "$l"; break; fi
    if [ "$1" = AAAA ] && [[ $l =~ ^[0-9A-Fa-f:]+$ ]] && [[ $l == *:* ]]; then echo "$l"; break; fi
  done
}
addr=""
[ "$fam" = -6 ] || addr=$(answer A)
[ -n "$addr" ] || [ "$fam" = -4 ] || addr=$(answer AAAA)
want=A/AAAA; [ "$fam" = -4 ] && want=A; [ "$fam" = -6 ] && want=AAAA
[ -n "$addr" ] || { echo "public-request: no public $want for $host from resolver $resolver (not on the public internet, or DNS down)" >&2; exit 3; }
r=$(kind "$addr")
[ -z "$r" ] || { echo "public-request: REFUSED: $host resolves to $addr ($r) at public resolver $resolver: no public edge to prove" >&2; exit 1; }
pin=$addr; [[ $addr == *:* ]] && pin="[$addr]"

body=/dev/null
if [ -n "$firstline" ]; then body=$(mktemp) || exit 2; trap 'rm -f "$body"' EXIT; fi
args=(-sS -o "$body" --noproxy '*' --max-time 20 --resolve "$host:443:$pin" -X "$method")
[ -n "$hfile" ] && args+=(-H "@$hfile")
out=$(curl "${args[@]}" -w '%{http_code} %{remote_ip} %{time_total}' "https://$host$path" 2>/dev/null); rc=$?
read -r code remote ttotal <<<"$out"
if [ "$rc" != 0 ] || [ -z "${remote-}" ]; then
  echo "public-request: no response from https://$host$path via $addr (curl rc $rc)" >&2; exit 4
fi
echo "http_code=$code remote_ip=$remote time_total=$ttotal resolved=$addr resolver=$resolver method=$method"
# the answer's first line (line 11's evidence), cut to 120 characters, control characters dropped
[ -n "$firstline" ] && echo "first_line=$(head -n 1 "$body" | tr -d '\000-\037\177' | cut -c1-120)"
r=$(kind "$remote")
if [ -n "$r" ]; then
  echo "public-request: REFUSED: remote_ip $remote is $r: this request reached a proxy or the LAN, not the public edge of $host" >&2; exit 1
fi
exit 0
