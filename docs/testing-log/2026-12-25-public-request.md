# public-request (Flow 211f496b)

**Suite:** `tests/test-public-request.sh` (57 checks, hermetic: `dig` and `curl` are PATH stubs, nothing reaches the network) for the
new `scripts/public-request.sh [-4|-6] [--method M] [--header-file F] [--first-line] <host> [path]`.

**Pins:** every proxy variable (http/https/all/ftp/no_proxy, upper and lower case) is cleared before curl runs, and `--noproxy '*'`
is passed; the address comes from a public resolver (`@1.1.1.1`, `PUBLIC_REQUEST_RESOLVER` overrides, a private resolver is refused
with 2) and is pinned with `--resolve host:443:addr` (a CNAME line skipped, IPv6 bracketed, AAAA when there is no A, `-6` forces it);
the output line `http_code= remote_ip= time_total= resolved= resolver=`; a remote_ip that is loopback, link-local, tailnet
(100.64.0.0/10, fd7a:115c:a1e0::/48), RFC1918, ULA, unspecified or IPv4-mapped loopback is REFUSED with 1; a public answer that is
itself private is refused before any request; no answer 3; no response 4; usage 2. **Negative controls** next to each refused range
are allowed: 172.32.0.1, 100.128.0.1, 192.169.0.1, 11.0.0.1, 2606:4700::1. Line 11's real request: `--header-file F` reaches curl
as `-H @F` and the header value is never in argv; `--method` is passed as `-X`; `--first-line` prints the answer's first line only. A planted header value is absent from the helper's stdout, stderr and `bash -x` trace (the trace control shows the file name, `@F`).

**Mutants:** `tests/perturb-public-request.sh`, P1–P19, one per rule, all caught (proxy vars kept, no --noproxy, local resolver, no
--resolve, each tailnet range, 172.16/12 narrowed, IPv4-mapped not unwrapped, loopback remote not refused, private answer not refused,
IPv6 pin unbracketed, CNAME taken as the address, private resolver allowed, ULA, IPv4 link-local, the header value in argv, the method dropped, the whole answer printed, the header file echoed).

**Live probe (by hand):** `tests/probe-public-request.sh [host]`. On familiar 2026-12-25 18:06 PST, with the teamclaude forwarder's
proxy variables set: a plain curl to sign.techempower.org reported `200 127.0.0.1` (the friction row's false proof), public-request.sh
in the same shell reported `http_code=200 remote_ip=52.8.206.22` (rc 0). status.realm.watch and plan.realm.watch have no public A at
1.1.1.1 and answer 3, which is right: they are not on the public internet.

**Not covered:** a host on a port other than 443; HTTP/3; whether the public address is the RIGHT edge (only that it is public);
the http_code is printed, not judged.

**Order:** friction row 2026-12-02 20:3x (TOOLING-FRICTION), Flow 211f496b, the lead 12-25 18:0x.
